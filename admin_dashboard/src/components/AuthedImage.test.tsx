import { beforeEach, describe, expect, it, vi } from 'vitest';
import { StrictMode } from 'react';
import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { AuthedImage } from './AuthedImage';

/**
 * strictApi, not a spread of the real `api`: anything this file forgot to stub
 * fails loudly instead of sending a real GET /api/admin/support/files/... at
 * whatever is listening on localhost:8000 -- which for this component would
 * also mean writing `evidence_viewed` rows into a developer's own case
 * timeline, the exact thing it exists to avoid.
 */
const mocks = vi.hoisted(() => ({ supportFileBlob: vi.fn() }));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  return { ...actual, api: strictApi(actual.api, mocks) };
});

const BYTES = new Blob(['not really a jpeg'], { type: 'image/jpeg' });
const ONE = 'blob:goyo/one';
const TWO = 'blob:goyo/two';

/*
 * jsdom implements neither half of the object-URL pair, so both are replaced
 * outright rather than spied on. That is not only a shim to stop a crash: the
 * pair is the test's only window onto the blob lifecycle. `revokeObjectURL`
 * being called with the string `createObjectURL` handed back is the whole
 * proof that a view an admin leaves open does not hoard every picture it ever
 * decoded, and there is nothing else in the DOM that would show it.
 */
const createObjectURL = vi.fn(() => ONE);
const revokeObjectURL = vi.fn();

/** An axios rejection shaped the way the real interceptor hands one on. */
const refusal = (status: number, detail: string) => Object.assign(
  new Error(`Request failed with status code ${status}`),
  { isAxiosError: true, response: { status, data: { detail } } });

/** A promise the test settles by hand, to catch the component mid-fetch. */
function deferred<T>() {
  let resolve!: (value: T) => void;
  const promise = new Promise<T>(r => { resolve = r; });
  return { promise, resolve };
}

const SHOW = 'Show photo';

beforeEach(() => {
  mocks.supportFileBlob.mockReset();
  mocks.supportFileBlob.mockResolvedValue(BYTES);
  createObjectURL.mockReset();
  createObjectURL.mockReturnValue(ONE);
  revokeObjectURL.mockReset();
  URL.createObjectURL = createObjectURL;
  URL.revokeObjectURL = revokeObjectURL;
});

describe('AuthedImage', () => {
  /*
   * The most important test in this file. Fetching a traveller's file writes
   * an `evidence_viewed` line onto the case timeline, deduplicated per admin
   * per file per hour -- so a grid that fetched on mount would stamp a line
   * for every piece of evidence on a case the moment it was opened, and "this
   * admin looked at this evidence" would stop meaning anything. If this test
   * ever goes green by itself because someone made the component eager, the
   * audit trail has quietly become fiction.
   */
  it('does not ask the server for the bytes until the tile is activated', async () => {
    render(<AuthedImage ref_="file-1" alt="Evidence 1" />);

    expect(await screen.findByRole('button', { name: SHOW })).toBeInTheDocument();
    expect(mocks.supportFileBlob).not.toHaveBeenCalled();
    expect(createObjectURL).not.toHaveBeenCalled();
    expect(screen.queryByAltText('Evidence 1')).toBeNull();
  });

  it('fetches once when the tile is activated and then shows the picture', async () => {
    const press = userEvent.setup();
    render(<AuthedImage ref_="file-1" alt="Evidence 1" />);

    await press.click(screen.getByRole('button', { name: SHOW }));

    const img = await screen.findByAltText('Evidence 1');
    expect(img).toHaveAttribute('src', ONE);
    expect(mocks.supportFileBlob).toHaveBeenCalledTimes(1);
    expect(mocks.supportFileBlob).toHaveBeenCalledWith('file-1');
    expect(createObjectURL).toHaveBeenCalledWith(BYTES);
    expect(screen.queryByRole('button', { name: SHOW })).toBeNull();
  });

  it('shows a spinner while the bytes are on their way', async () => {
    const gate = deferred<Blob>();
    mocks.supportFileBlob.mockReturnValue(gate.promise);
    const press = userEvent.setup();
    const { container } = render(<AuthedImage ref_="file-1" alt="Evidence 1" />);

    await press.click(screen.getByRole('button', { name: SHOW }));

    expect(container.querySelector('.spinner')).not.toBeNull();

    gate.resolve(BYTES);

    expect(await screen.findByAltText('Evidence 1')).toBeInTheDocument();
    expect(container.querySelector('.spinner')).toBeNull();
  });

  /*
   * `eager` is only ever set for a file this admin's own side uploaded, which
   * needs no evidence.view and writes no timeline line -- so there is nothing
   * to protect and a placeholder would just be a click in the way.
   */
  it('loads on mount when eager, with nothing to activate', async () => {
    render(<AuthedImage ref_="file-1" alt="Attachment" eager />);

    expect(await screen.findByAltText('Attachment')).toHaveAttribute('src', ONE);
    expect(mocks.supportFileBlob).toHaveBeenCalledTimes(1);
    expect(screen.queryByRole('button')).toBeNull();
  });

  it('says a reported file is explicit on the tile, before anything is fetched', () => {
    const view = render(<AuthedImage ref_="file-1" alt="Evidence 1" />);
    const ordinary = screen.getByRole('button').textContent;
    view.unmount();

    render(<AuthedImage ref_="file-1" alt="Evidence 1" sensitive />);

    const reported = screen.getByRole('button', { name: /reported as explicit/i });
    expect(reported.textContent).not.toBe(ordinary);
    expect(mocks.supportFileBlob).not.toHaveBeenCalled();
  });

  it('fetches once across re-renders of the same ref', async () => {
    const press = userEvent.setup();
    const view = render(<AuthedImage ref_="file-1" alt="Evidence 1" />);
    await press.click(screen.getByRole('button', { name: SHOW }));
    await screen.findByAltText('Evidence 1');

    view.rerender(<AuthedImage ref_="file-1" alt="Evidence 1" />);
    view.rerender(<AuthedImage ref_="file-1" alt="Evidence 1" sensitive />);

    expect(await screen.findByAltText('Evidence 1')).toHaveAttribute('src', ONE);
    expect(mocks.supportFileBlob).toHaveBeenCalledTimes(1);
    expect(createObjectURL).toHaveBeenCalledTimes(1);
  });

  /*
   * A re-render is not the only way a second fetch can creep in: an effect
   * re-runs whenever its deps change, and StrictMode remounts every effect
   * once in dev on purpose. Each extra run is another billed request and
   * another audited read of a traveller's evidence, so the request is kept
   * beside the ref it was made for and reused. The second half of this
   * matters just as much: the first run's cleanup discards its own answer as
   * stale, so a version that merely skipped the second fetch would leave the
   * tile spinning forever in dev.
   */
  it("fetches once through StrictMode's double-invoked effects", async () => {
    render(<StrictMode><AuthedImage ref_="file-1" alt="Attachment" eager /></StrictMode>);

    expect(await screen.findByAltText('Attachment')).toHaveAttribute('src', ONE);
    expect(mocks.supportFileBlob).toHaveBeenCalledTimes(1);
  });

  it('does not fetch again when a ref it already loaded comes back', async () => {
    const press = userEvent.setup();
    const view = render(<AuthedImage ref_="file-1" alt="Evidence 1" />);
    await press.click(screen.getByRole('button', { name: SHOW }));
    await screen.findByAltText('Evidence 1');

    view.rerender(<AuthedImage ref_="file-2" alt="Evidence 2" />);
    await screen.findByRole('button', { name: SHOW });
    view.rerender(<AuthedImage ref_="file-1" alt="Evidence 1" />);

    expect(await screen.findByAltText('Evidence 1')).toBeInTheDocument();
    expect(mocks.supportFileBlob).toHaveBeenCalledTimes(1);
  });

  it('revokes the object URL on unmount', async () => {
    const view = render(<AuthedImage ref_="file-1" alt="Attachment" eager />);
    await screen.findByAltText('Attachment');
    expect(revokeObjectURL).not.toHaveBeenCalled();

    view.unmount();

    expect(revokeObjectURL).toHaveBeenCalledWith(ONE);
  });

  it('revokes the old URL and waits to be asked again when the ref changes', async () => {
    const press = userEvent.setup();
    const view = render(<AuthedImage ref_="file-1" alt="Evidence 1" />);
    await press.click(screen.getByRole('button', { name: SHOW }));
    await screen.findByAltText('Evidence 1');
    createObjectURL.mockReturnValue(TWO);

    view.rerender(<AuthedImage ref_="file-2" alt="Evidence 2" />);

    expect(revokeObjectURL).toHaveBeenCalledWith(ONE);
    expect(await screen.findByRole('button', { name: SHOW })).toBeInTheDocument();
    expect(screen.queryByAltText('Evidence 1')).toBeNull();
    expect(mocks.supportFileBlob).toHaveBeenCalledTimes(1);
  });

  /*
   * 403 and 410 are not two flavours of "it broke": one says this admin's
   * role is not allowed to see a traveller's evidence at all, the other says
   * the bytes are gone for everyone and no role will bring them back. An
   * admin reading the tile does completely different things with those two
   * facts, so the component states them separately.
   */
  it('names the role refusal on a 403', async () => {
    mocks.supportFileBlob.mockRejectedValue(refusal(403, "Your admin role can't do this"));
    render(<AuthedImage ref_="file-1" alt="Evidence 1" eager />);

    const message = await screen.findByText(/role/i);
    expect(message.textContent).toMatch(/evidence/i);
    expect(screen.queryByAltText('Evidence 1')).toBeNull();
  });

  it('says the file was deleted after its case was solved on a 410', async () => {
    mocks.supportFileBlob.mockRejectedValue(refusal(410, 'Deleted after its case was solved'));
    render(<AuthedImage ref_="file-1" alt="Evidence 1" eager />);

    // /week/i on purpose: the server's own detail is 'Deleted after its
    // case was solved', so asserting only that would pass just as well on
    // the generic fallback and stop pinning the explicit 410 branch.
    const message = await screen.findByText(/deleted/i);
    expect(message.textContent).toMatch(/solved/i);
    expect(message.textContent).toMatch(/week/i);
  });

  it("falls back to the server's own message on any other failure", async () => {
    mocks.supportFileBlob.mockRejectedValue(refusal(404, 'File not found'));
    render(<AuthedImage ref_="file-1" alt="Evidence 1" eager />);

    expect(await screen.findByText('File not found')).toBeInTheDocument();
  });

  /**
   * A dropped request is not a verdict, and before this the tile had no way
   * back: `pending` cached the rejected promise, the effect's deps had not
   * changed, and the failed branch rendered no control -- so one blip left a
   * dead square until the whole case view remounted, which also discards both
   * message drafts and every note box on the page.
   */
  it('offers a failed tile again, and really re-asks', async () => {
    const press = userEvent.setup();
    mocks.supportFileBlob.mockRejectedValueOnce(refusal(502, 'Bad gateway'));
    render(<AuthedImage ref_="file-1" alt="Evidence 1" />);

    await press.click(screen.getByRole('button', { name: SHOW }));
    const again = await screen.findByRole('button', { name: /try again/i });
    expect(again.textContent).toMatch(/Bad gateway/);
    expect(mocks.supportFileBlob).toHaveBeenCalledTimes(1);

    // The second attempt is a real request, not the first rejection read back.
    await press.click(again);
    await press.click(await screen.findByRole('button', { name: SHOW }));
    expect(await screen.findByAltText('Evidence 1')).toBeInTheDocument();
    expect(mocks.supportFileBlob).toHaveBeenCalledTimes(2);
  });

  /**
   * The two finals stay final on an ACTIVATED tile too, which is what pins the
   * message checks rather than the `eager` half of the same test: another
   * admin might open this file, but this one never will, and a "try again"
   * that can only refuse again would be a control that lies.
   */
  it('does not offer a retry on a 403 or a 410', async () => {
    const press = userEvent.setup();
    mocks.supportFileBlob.mockRejectedValue(refusal(403, "Your admin role can't do this"));
    const view = render(<AuthedImage ref_="file-1" alt="Evidence 1" />);

    await press.click(screen.getByRole('button', { name: SHOW }));
    await screen.findByText(/evidence/i);
    expect(screen.queryByRole('button')).toBeNull();

    mocks.supportFileBlob.mockRejectedValue(refusal(410, 'Deleted after its case was solved'));
    view.rerender(<AuthedImage ref_="file-2" alt="Evidence 2" />);
    await press.click(screen.getByRole('button', { name: SHOW }));
    await screen.findByText(/week/i);
    expect(screen.queryByRole('button')).toBeNull();
  });

  /*
   * A real <button>, not a clickable <div>: the tile is the only way to see a
   * piece of evidence, so it has to be reachable without a mouse.
   */
  it('is a button Enter activates from the keyboard', async () => {
    const press = userEvent.setup();
    render(<AuthedImage ref_="file-1" alt="Evidence 1" />);

    await press.tab();
    expect(screen.getByRole('button', { name: SHOW })).toHaveFocus();
    await press.keyboard('{Enter}');

    expect(await screen.findByAltText('Evidence 1')).toBeInTheDocument();
    expect(mocks.supportFileBlob).toHaveBeenCalledTimes(1);
  });

  it('calls onClick when the loaded picture is clicked', async () => {
    const onClick = vi.fn();
    const press = userEvent.setup();
    render(<AuthedImage ref_="file-1" alt="Evidence 1" eager onClick={onClick} />);

    await press.click(await screen.findByAltText('Evidence 1'));

    expect(onClick).toHaveBeenCalledTimes(1);
  });
});
