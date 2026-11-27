import { beforeEach, describe, expect, it, vi } from 'vitest';
import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { TravellerPhotosPanel } from './TravellerPhotosPanel';
import { thumbPath } from '../lib/visitPhotos';
import { ToastProvider } from './Toast';
import type { VisitPhoto } from '../api';

const mocks = vi.hoisted(() => ({
  getVisitPhotos: vi.fn(),
  deleteVisitPhoto: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  return { ...actual, api: strictApi(actual.api, mocks) };
});

const photo = (id: number, image_url: string, over: Partial<VisitPhoto> = {}): VisitPhoto => ({
  id,
  image_url,
  created_at: '2026-11-20T10:00:00',
  user_id: 40 + id,
  ...over,
});

const STILL = photo(12, '/uploads/aaaa-1111.jpg');
const GIF = photo(11, '/uploads/bbbb-2222.gif', { user_id: null });

/** A promise the test settles by hand, to order two loads. */
function deferred<T>() {
  let resolve!: (v: T) => void;
  const promise = new Promise<T>(r => { resolve = r; });
  return { promise, resolve };
}

const renderPanel = (placeId = 1) =>
  render(<ToastProvider><TravellerPhotosPanel placeId={placeId} /></ToastProvider>);

const tile = async (id: number) => {
  const img = await screen.findByAltText(`Traveller photo #${id}`);
  return img.closest<HTMLElement>('[data-photo]')!;
};

beforeEach(() => {
  mocks.getVisitPhotos.mockReset();
  mocks.deleteVisitPhoto.mockReset();
  mocks.getVisitPhotos.mockResolvedValue([STILL, GIF]);
  mocks.deleteVisitPhoto.mockResolvedValue({ status: 'deleted', id: STILL.id });
});

describe('thumbPath', () => {
  it('names the _th.webp variant of a still upload and leaves a GIF alone', () => {
    expect(thumbPath('/uploads/aaaa-1111.jpg')).toBe('/uploads/aaaa-1111_th.webp');
    expect(thumbPath('/uploads/aaaa-1111.PNG')).toBe('/uploads/aaaa-1111_th.webp');
    expect(thumbPath('/uploads/aaaa-1111.webp')).toBe('/uploads/aaaa-1111_th.webp');
    expect(thumbPath('/uploads/bbbb-2222.gif')).toBe('/uploads/bbbb-2222.gif');
    expect(thumbPath('https://elsewhere.example/x.jpg')).toBe('https://elsewhere.example/x.jpg');
  });
});

describe('TravellerPhotosPanel', () => {
  it('lists the photos with thumbnails, account ids and dates, never an address', async () => {
    renderPanel();

    const still = await tile(STILL.id);
    const img = within(still).getByAltText('Traveller photo #12') as HTMLImageElement;
    expect(img.src).toMatch(/\/uploads\/aaaa-1111_th\.webp$/);
    expect(within(still).getByText(/#12 · account 52 · 2026-11-20/)).toBeInTheDocument();
    expect(within(still).getByRole('link', { name: /traveller photo #12/i }))
      .toHaveAttribute('href', expect.stringMatching(/\/uploads\/aaaa-1111\.jpg$/));

    const gif = await tile(GIF.id);
    expect((within(gif).getByAltText('Traveller photo #11') as HTMLImageElement).src)
      .toMatch(/\/uploads\/bbbb-2222\.gif$/);
    expect(within(gif).getByText(/no account/)).toBeInTheDocument();

    expect(screen.queryByText(/@/)).not.toBeInTheDocument();
    expect(mocks.getVisitPhotos).toHaveBeenCalledWith(1);
  });

  it('falls back to the original when the thumbnail is missing', async () => {
    renderPanel();
    const img = (await screen.findByAltText('Traveller photo #12')) as HTMLImageElement;
    fireEvent.error(img);
    await waitFor(() => expect(img.src).toMatch(/\/uploads\/aaaa-1111\.jpg$/));
  });

  it('says so when the spot has no photos', async () => {
    mocks.getVisitPhotos.mockResolvedValue([]);
    renderPanel();
    expect(await screen.findByText('No traveller photos yet.')).toBeInTheDocument();
  });

  it('deletes only after the confirmation, then reloads and toasts outside the panel', async () => {
    const press = userEvent.setup();
    const { container } = renderPanel();
    const still = await tile(STILL.id);

    const del = within(still).getByRole('button', { name: 'Delete photo #12' });
    expect(del).toHaveTextContent('Delete');
    await press.click(del);
    const dialog = screen.getByRole('dialog');
    expect(dialog).toHaveTextContent('Delete photo #12?');
    expect(mocks.deleteVisitPhoto).not.toHaveBeenCalled();

    mocks.getVisitPhotos.mockResolvedValue([GIF]);
    await press.click(within(dialog).getByRole('button', { name: 'Delete' }));

    await waitFor(() => expect(mocks.deleteVisitPhoto).toHaveBeenCalledWith(1, 12));
    const toast = await screen.findByText('Photo deleted');
    expect(container.contains(toast)).toBe(false);   // portalled to <body>
    await waitFor(() => expect(screen.queryByAltText('Traveller photo #12')).not.toBeInTheDocument());
    expect(screen.getByAltText('Traveller photo #11')).toBeInTheDocument();
    expect(mocks.getVisitPhotos).toHaveBeenCalledTimes(2);
  });

  it('one delete finishing does not re-enable another still in flight', async () => {
    const a = deferred<unknown>();
    const b = deferred<unknown>();
    mocks.deleteVisitPhoto.mockImplementation((_p: number, id: number) => (id === 12 ? a.promise : b.promise));
    const press = userEvent.setup();
    renderPanel();
    for (const id of [12, 11]) {
      await press.click(within(await tile(id)).getByRole('button', { name: `Delete photo #${id}` }));
      await press.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'Delete' }));
    }
    expect(screen.getByRole('button', { name: 'Deleting photo #12' })).toBeDisabled();
    expect(screen.getByRole('button', { name: 'Deleting photo #11' })).toBeDisabled();

    a.resolve({ status: 'deleted', id: 12 });
    await screen.findByText('Photo deleted');
    expect(screen.getByRole('button', { name: 'Deleting photo #11' })).toBeDisabled();
    b.resolve({ status: 'deleted', id: 11 });
  });

  it('a replaced file gets its own thumbnail, not the old fallback', async () => {
    const press = userEvent.setup();
    renderPanel();
    const img = (await screen.findByAltText('Traveller photo #12')) as HTMLImageElement;
    fireEvent.error(img);
    await waitFor(() => expect(img.src).toMatch(/aaaa-1111\.jpg$/));

    // The owner replaced the file (same id); a delete of the other photo reloads.
    mocks.getVisitPhotos.mockResolvedValue([{ ...STILL, image_url: '/uploads/dddd-4444.jpg' }]);
    mocks.deleteVisitPhoto.mockResolvedValue({ status: 'deleted', id: 11 });
    await press.click(within(await tile(GIF.id)).getByRole('button', { name: 'Delete photo #11' }));
    await press.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'Delete' }));
    await waitFor(() => expect((screen.getByAltText('Traveller photo #12') as HTMLImageElement).src)
      .toMatch(/dddd-4444_th\.webp$/));
  });

  it('cancelling the confirmation deletes nothing', async () => {
    const press = userEvent.setup();
    renderPanel();
    await press.click(within(await tile(STILL.id)).getByRole('button', { name: 'Delete photo #12' }));
    await press.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'Cancel' }));
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    expect(mocks.deleteVisitPhoto).not.toHaveBeenCalled();
    expect(screen.getByAltText('Traveller photo #12')).toBeInTheDocument();
  });

  it('a failed delete keeps the photo and says why', async () => {
    mocks.deleteVisitPhoto.mockRejectedValue(new Error('network down'));
    const press = userEvent.setup();
    renderPanel();
    await press.click(within(await tile(STILL.id)).getByRole('button', { name: 'Delete photo #12' }));
    await press.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'Delete' }));
    expect(await screen.findByText(/network down|Could not delete the photo/)).toBeInTheDocument();
    expect(screen.getByAltText('Traveller photo #12')).toBeInTheDocument();
  });

  it('shows a failed load as an error with a retry, never as no photos', async () => {
    mocks.getVisitPhotos.mockRejectedValueOnce(new Error('network down'));
    const press = userEvent.setup();
    renderPanel();

    expect(await screen.findByText(/network down|Could not load the traveller photos/)).toBeInTheDocument();
    expect(screen.queryByText('No traveller photos yet.')).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /^Delete/ })).not.toBeInTheDocument();

    await press.click(screen.getByRole('button', { name: /try again/i }));
    expect(await screen.findByAltText('Traveller photo #12')).toBeInTheDocument();
  });

  it('every control is reachable by keyboard', async () => {
    const press = userEvent.setup();
    renderPanel();
    await tile(STILL.id);
    const order = [
      screen.getByRole('link', { name: /traveller photo #12/i }),
      screen.getByRole('button', { name: 'Delete photo #12' }),
      screen.getByRole('link', { name: /traveller photo #11/i }),
      screen.getByRole('button', { name: 'Delete photo #11' }),
    ];
    for (const el of order) {
      await press.tab();
      expect(el).toHaveFocus();
    }
    await press.keyboard('{Enter}');
    expect(screen.getByRole('dialog')).toHaveTextContent('Delete photo #11?');
  });

  it('a late load for the previous spot never shows under the new one', async () => {
    const first = deferred<VisitPhoto[]>();
    const second = deferred<VisitPhoto[]>();
    mocks.getVisitPhotos.mockImplementation((id: number) => (id === 1 ? first.promise : second.promise));
    const { rerender } = renderPanel(1);
    rerender(<ToastProvider><TravellerPhotosPanel placeId={2} /></ToastProvider>);

    second.resolve([photo(30, '/uploads/cccc-3333.png')]);
    expect(await screen.findByAltText('Traveller photo #30')).toBeInTheDocument();
    first.resolve([STILL]);
    await new Promise(r => setTimeout(r, 0));
    expect(screen.queryByAltText('Traveller photo #12')).not.toBeInTheDocument();
    expect(screen.getByAltText('Traveller photo #30')).toBeInTheDocument();
  });
});
