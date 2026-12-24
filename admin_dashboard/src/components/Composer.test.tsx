import { useState } from 'react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { Composer } from './Composer';
import type { Outgoing } from './Composer';
import { ToastContext } from './toast-context';
import { EMPTY_DRAFT } from '../lib/draft';

const mocks = vi.hoisted(() => ({ savedReplies: vi.fn(), uploadSupportFile: vi.fn() }));
vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  return { ...actual, api: strictApi(actual.api, mocks) };
});

const sender = (key: string, over = {}) => ({
  key, display_name: key, enabled: true, is_default: false, sort_order: 1,
  seeded: false, created_at: '', updated_at: null, ...over,
});
const toasts = { success: vi.fn(), error: vi.fn() };
const onSend = vi.fn<(b: Outgoing) => Promise<unknown>>();
const onBoth = vi.fn<(b: Outgoing) => Promise<unknown>>();
const onNote = vi.fn<(t: string) => Promise<unknown>>();

function Box({ person = 'Mira' }: { person?: string | null }) {
  const [draft, setDraft] = useState(EMPTY_DRAFT);
  return (
    <ToastContext.Provider value={toasts}>
      <Composer draft={draft} edit={setDraft} label="Reply" placeholder="" person={person}
                identities={[sender('team'), sender('support', { is_default: true }), sender('old', { enabled: false })]}
                onSend={onSend} onNote={onNote} onSendAndResolve={onBoth} />
    </ToastContext.Provider>
  );
}
const box = () => screen.getByRole('textbox');
const button = (name: string | RegExp) => screen.getByRole('button', { name });
const picture = (name: string) => new File(['x'], name, { type: 'image/png' });

beforeEach(() => {
  vi.clearAllMocks();
  for (const fn of [onSend, onBoth, onNote]) fn.mockResolvedValue(undefined);
  mocks.uploadSupportFile.mockImplementation((f: File) => Promise.resolve({ file_token: `t-${f.name}` }));
  mocks.savedReplies.mockResolvedValue([
    { id: 1, title: 'Date', text: 'Hi {name}, which date?', sort_order: 1 }]);
});

describe('the reply box', () => {
  it('sends on Ctrl+Enter and never on Enter alone', async () => {
    const press = userEvent.setup();
    render(<Box />);
    await press.type(box(), 'One{Enter}two');
    expect(onSend).not.toHaveBeenCalled();
    await press.keyboard('{Control>}{Enter}{/Control}');
    expect(onSend).toHaveBeenCalledExactlyOnceWith({ identity: 'support', text: 'One\ntwo' });
    await waitFor(() => expect(box()).toHaveValue(''));
  });

  it('goes out under the default name unless another is picked, never a retired one', async () => {
    const press = userEvent.setup();
    render(<Box />);
    expect(screen.queryByRole('option', { name: 'old' })).toBeNull();
    await press.selectOptions(screen.getByLabelText('Send as'), 'team');
    await press.type(box(), 'Hello');
    await press.click(button('Send'));
    expect(onSend).toHaveBeenCalledWith({ identity: 'team', text: 'Hello' });
  });

  it('writes a note to admins only, and keeps the reply being written', async () => {
    const press = userEvent.setup();
    render(<Box />);
    await press.type(box(), 'To them');
    await press.click(button('Note'));
    await press.type(box(), 'Between us');
    await press.keyboard('{Control>}{Enter}{/Control}');
    expect(onNote).toHaveBeenCalledExactlyOnceWith('Between us');
    expect(onSend).not.toHaveBeenCalled();
    await press.click(button('Reply'));
    expect(box()).toHaveValue('To them');
  });

  it('keeps the words and says why when a send is refused', async () => {
    const press = userEvent.setup();
    onSend.mockRejectedValue(new Error('Their account is gone'));
    render(<Box />);
    await press.type(box(), 'Hello');
    await press.click(button('Send'));
    await waitFor(() => expect(toasts.error).toHaveBeenCalled());
    expect(box()).toHaveValue('Hello');
    expect(button('Send')).toBeEnabled();
  });

  it('sends once however fast it is pressed', () => {
    onSend.mockReturnValue(new Promise(() => {}));
    render(<Box />);
    fireEvent.change(box(), { target: { value: 'Hello' } });
    act(() => { button('Send').click(); button('Send').click(); button('Send and resolve').click(); });
    expect(onSend).toHaveBeenCalledTimes(1);
    expect(onBoth).not.toHaveBeenCalled();
  });

  it('puts a saved reply after what is typed, with their name in it', async () => {
    const press = userEvent.setup();
    render(<Box />);
    expect(mocks.savedReplies).not.toHaveBeenCalled();
    await press.type(box(), 'Thanks.');
    await press.click(button('Saved replies'));
    await press.click(await screen.findByRole('button', { name: 'Date' }));
    expect(box()).toHaveValue('Thanks.\n\nHi Mira, which date?');
    // Put in the box, not sent: it is read before it goes.
    expect(onSend).not.toHaveBeenCalled();
  });

  it('greets somebody it has no name for without a blank or a placeholder', async () => {
    const press = userEvent.setup();
    render(<Box person={null} />);
    await press.click(button('Saved replies'));
    await press.click(await screen.findByRole('button', { name: 'Date' }));
    expect(box()).toHaveValue('Hi there, which date?');
  });

  it('attaches pasted pictures, three at most, and sends their tokens', async () => {
    const press = userEvent.setup();
    render(<Box />);
    fireEvent.paste(box(), { clipboardData: {
      files: ['a', 'b', 'c', 'd'].map(n => picture(`${n}.png`)) } });
    expect(await screen.findByText('c.png')).toBeInTheDocument();
    expect(screen.queryByText('d.png')).toBeNull();
    expect(mocks.uploadSupportFile).toHaveBeenCalledTimes(3);
    expect(toasts.error).toHaveBeenCalledWith(expect.stringMatching(/at most 3/));
    await press.click(button('Remove b.png'));
    await press.click(button('Send'));
    expect(onSend).toHaveBeenCalledWith({ identity: 'support', file_tokens: ['t-a.png', 't-c.png'] });
  });

  it('leaves pasted words alone', () => {
    render(<Box />);
    expect(fireEvent.paste(box(), { clipboardData: { files: [] } })).toBe(true);
    expect(mocks.uploadSupportFile).not.toHaveBeenCalled();
  });
});
