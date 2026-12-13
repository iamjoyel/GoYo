import { beforeEach, describe, expect, it, vi } from 'vitest';
import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { MemoryRouter } from 'react-router-dom';
import { Settings } from './Settings';
import { auth } from '../auth';
import type { AdminSession } from '../auth';

const mocks = vi.hoisted(() => ({
  resetPassword: vi.fn(),
  startLoginEmailChange: vi.fn(),
  verifyLoginEmailCurrent: vi.fn(),
  confirmLoginEmailChange: vi.fn(),
  signOut: vi.fn(),
}));

vi.mock('../api', async importOriginal => {
  const actual = await importOriginal<typeof import('../api')>();
  const { strictApi } = await import('../test/api-mock');
  return { ...actual, api: strictApi(actual.api, mocks) };
});

const SESSION: AdminSession = {
  user_name: 'goyo_admin',
  email: 'admin@goyo.com',
  role: 'Admin',
  token: 'old-token',
};

/** The three password boxes, in the order the panel renders them. */
const boxes = () =>
  Array.from(document.querySelectorAll<HTMLInputElement>('input[type=password]'));

const fill = (values: [string, string, string]) => {
  boxes().forEach((box, i) => fireEvent.change(box, { target: { value: values[i] } }));
};

beforeEach(() => {
  auth.save(SESSION);
  mocks.resetPassword.mockResolvedValue({
    status: 'success', message: 'Password updated', token: 'fresh-token',
  });
  mocks.startLoginEmailChange.mockResolvedValue({
    status: 'code_sent', stage: 'current', new_email: 'new@goyo.com', expires_in_minutes: 10,
  });
  mocks.verifyLoginEmailCurrent.mockResolvedValue({
    status: 'code_sent', stage: 'new', new_email: 'new@goyo.com', expires_in_minutes: 10,
  });
  mocks.confirmLoginEmailChange.mockResolvedValue({
    status: 'ok', email: 'new@goyo.com', signed_out: true,
  });
});

/**
 * Bumping `token_version` is HOW a password change locks out whoever knew the
 * old password, so it necessarily revokes this tab's token too. The backend
 * re-issues one at the new version for exactly that reason; the panel used to
 * throw it away, and the next protected request signed the admin out
 * immediately after they had entered their current password correctly.
 */
describe('changing the password', () => {
  it('stores the token the change hands back', async () => {
    render(<MemoryRouter><Settings /></MemoryRouter>);
    fill(['old-pass', 'new-pass-1', 'new-pass-1']);

    fireEvent.click(screen.getByRole('button', { name: /update password/i }));

    await waitFor(() => expect(mocks.resetPassword).toHaveBeenCalledWith(
      SESSION.email, 'old-pass', 'new-pass-1'));
    await waitFor(() => expect(auth.get()?.token).toBe('fresh-token'));
  });

  it('keeps the rest of the session as it was', async () => {
    render(<MemoryRouter><Settings /></MemoryRouter>);
    fill(['old-pass', 'new-pass-1', 'new-pass-1']);
    fireEvent.click(screen.getByRole('button', { name: /update password/i }));

    await waitFor(() => expect(auth.get()?.token).toBe('fresh-token'));
    expect(auth.get()).toEqual({ ...SESSION, token: 'fresh-token' });
  });

  it('leaves the old token alone when the change is refused', async () => {
    // A wrong current password is a 401 and revokes nothing, so the session
    // this tab is holding is still the live one.
    mocks.resetPassword.mockRejectedValue(new Error('nope'));
    render(<MemoryRouter><Settings /></MemoryRouter>);
    fill(['wrong', 'new-pass-1', 'new-pass-1']);
    fireEvent.click(screen.getByRole('button', { name: /update password/i }));

    await waitFor(() => expect(mocks.resetPassword).toHaveBeenCalled());
    expect(auth.get()?.token).toBe('old-token');
  });

  it('sends nothing when the two new passwords differ', () => {
    render(<MemoryRouter><Settings /></MemoryRouter>);
    fill(['old-pass', 'new-pass-1', 'new-pass-2']);
    fireEvent.click(screen.getByRole('button', { name: /update password/i }));

    expect(mocks.resetPassword).not.toHaveBeenCalled();
    expect(auth.get()?.token).toBe('old-token');
  });
});

/** What axios rejects with for an HTTP error carrying the backend's `{detail}`. */
const httpError = (status: number, detail: string) =>
  Object.assign(new Error(`Request failed with status code ${status}`), {
    isAxiosError: true,
    response: { status, data: { detail } },
  });
const http400 = (detail: string) => httpError(400, detail);

/** The backend's one answer to an address that is tied up, on every path. */
const ADDRESS_UNAVAILABLE = "This email can't be used for an account yet. Contact support.";

const dialog = () => screen.getByRole('dialog');

const openChange = () => {
  fireEvent.click(screen.getByRole('button', { name: /change login email/i }));
};

const typeInto = (label: RegExp, value: string) => {
  fireEvent.change(within(dialog()).getByLabelText(label), { target: { value } });
};

const press = (name: RegExp) => {
  fireEvent.click(within(dialog()).getByRole('button', { name }));
};

/** Through the first two steps, to the code mailed to the new address. */
const reachNewAddressStep = async () => {
  render(<MemoryRouter><Settings /></MemoryRouter>);
  openChange();
  typeInto(/new email address/i, 'new@goyo.com');
  press(/email a code/i);
  await within(dialog()).findByLabelText(/code sent to admin@goyo\.com/i);
  typeInto(/code sent to admin@goyo\.com/i, '111111');
  press(/^verify$/i);
  await within(dialog()).findByLabelText(/code sent to new@goyo\.com/i);
};

/**
 * Moving the login used to be one call on the dashboard session alone, so
 * anyone holding the session could point future sign-in codes at a mailbox of
 * their own. It now needs a code from the current mailbox and then one from
 * the new mailbox, and it ends every session, this tab's included.
 */
describe('changing the login email', () => {
  it('proves both mailboxes in order, each bound to the same new address', async () => {
    await reachNewAddressStep();
    expect(mocks.startLoginEmailChange).toHaveBeenCalledWith('new@goyo.com');
    expect(mocks.verifyLoginEmailCurrent).toHaveBeenCalledWith('new@goyo.com', '111111');
    expect(mocks.confirmLoginEmailChange).not.toHaveBeenCalled();

    typeInto(/code sent to new@goyo\.com/i, '222222');
    press(/confirm and sign out/i);
    await waitFor(() =>
      expect(mocks.confirmLoginEmailChange).toHaveBeenCalledWith('new@goyo.com', '222222'));
  });

  it('keeps the session exactly as it was until the last step', async () => {
    await reachNewAddressStep();
    expect(auth.get()).toEqual(SESSION);
  });

  it('signs this tab out once the change is done, saving no token', async () => {
    const loggedOut = vi.fn();
    window.addEventListener('admin_logout', loggedOut);
    try {
      await reachNewAddressStep();
      typeInto(/code sent to new@goyo\.com/i, '222222');
      press(/confirm and sign out/i);

      await within(dialog()).findByText(/sign in again with new@goyo\.com/i);
      press(/sign in again/i);
      expect(auth.get()).toBeNull();
      expect(loggedOut).toHaveBeenCalled();
    } finally {
      window.removeEventListener('admin_logout', loggedOut);
    }
  });

  it('shows a wrong code in the dialog and stays on that step', async () => {
    mocks.verifyLoginEmailCurrent.mockRejectedValue(http400('That code is wrong or has expired.'));
    render(<MemoryRouter><Settings /></MemoryRouter>);
    openChange();
    typeInto(/new email address/i, 'new@goyo.com');
    press(/email a code/i);
    await within(dialog()).findByLabelText(/code sent to admin@goyo\.com/i);
    typeInto(/code sent to admin@goyo\.com/i, '999999');
    press(/^verify$/i);

    expect(await within(dialog()).findByRole('alert')).toHaveTextContent(/wrong or has expired/i);
    expect(within(dialog()).getByLabelText(/code sent to admin@goyo\.com/i)).toBeInTheDocument();
    expect(mocks.confirmLoginEmailChange).not.toHaveBeenCalled();
    expect(auth.get()).toEqual(SESSION);
  });

  it('shows a refused address in the dialog and sends no code', async () => {
    mocks.startLoginEmailChange.mockRejectedValue(httpError(409, ADDRESS_UNAVAILABLE));
    render(<MemoryRouter><Settings /></MemoryRouter>);
    openChange();
    typeInto(/new email address/i, 'taken@goyo.com');
    press(/email a code/i);

    expect(await within(dialog()).findByRole('alert')).toHaveTextContent(/can't be used/i);
    expect(within(dialog()).getByLabelText(/new email address/i)).toBeInTheDocument();
    expect(mocks.verifyLoginEmailCurrent).not.toHaveBeenCalled();
  });

  it('shows an address tied up at the last step, keeping the session and the step', async () => {
    // 409, not 401: the panel signs out only on a 401, and nothing changed.
    mocks.confirmLoginEmailChange.mockRejectedValue(httpError(409, ADDRESS_UNAVAILABLE));
    const loggedOut = vi.fn();
    window.addEventListener('admin_logout', loggedOut);
    try {
      await reachNewAddressStep();
      typeInto(/code sent to new@goyo\.com/i, '222222');
      press(/confirm and sign out/i);

      expect(await within(dialog()).findByRole('alert')).toHaveTextContent(/can't be used for an account yet/i);
      expect(within(dialog()).getByLabelText(/code sent to new@goyo\.com/i)).toBeInTheDocument();
      expect(within(dialog()).getByRole('button', { name: /start over/i })).toBeEnabled();
      expect(auth.get()).toEqual(SESSION);
      expect(loggedOut).not.toHaveBeenCalled();
    } finally {
      window.removeEventListener('admin_logout', loggedOut);
    }
  });

  it('cannot be closed while a step is in flight', async () => {
    // Closing used to hide the dialog while the request carried on, so a
    // confirm landing afterwards revoked every session with nothing on screen
    // to say so.
    let finish: (v: unknown) => void = () => {};
    mocks.verifyLoginEmailCurrent.mockReturnValue(new Promise(resolve => { finish = resolve; }));
    render(<MemoryRouter><Settings /></MemoryRouter>);
    openChange();
    typeInto(/new email address/i, 'new@goyo.com');
    press(/email a code/i);
    await within(dialog()).findByLabelText(/code sent to admin@goyo\.com/i);
    typeInto(/code sent to admin@goyo\.com/i, '111111');
    press(/^verify$/i);

    press(/close/i);
    expect(screen.getByRole('dialog')).toBeInTheDocument();

    finish({ status: 'code_sent', stage: 'new', new_email: 'new@goyo.com', expires_in_minutes: 10 });
    expect(await within(dialog()).findByLabelText(/code sent to new@goyo\.com/i)).toBeInTheDocument();
  });

  it.each([
    ['not an address', 'nope'],
    ['the current address', 'Admin@goyo.com'],
  ])('sends nothing for %s', (_why, typed) => {
    render(<MemoryRouter><Settings /></MemoryRouter>);
    openChange();
    typeInto(/new email address/i, typed);
    press(/email a code/i);

    expect(mocks.startLoginEmailChange).not.toHaveBeenCalled();
    expect(within(dialog()).getByRole('alert')).toBeInTheDocument();
  });
});

/**
 * The two moderation lists live on their own page, and this card is the way
 * to it. A router Link and not an href: a plain anchor would be a full
 * document navigation, which in a single-page panel means tearing the whole
 * app down and re-fetching /me and every open page's data to cross between
 * two screens already loaded.
 */
describe('the way to the moderation lists', () => {
  it('links to the moderation setup page without reloading the panel', () => {
    render(<MemoryRouter><Settings /></MemoryRouter>);

    const link = screen.getByRole('link', { name: /open moderation setup/i });
    expect(link).toHaveAttribute('href', '/settings/moderation');
    // react-router renders a Link as an anchor too, so the href alone proves
    // nothing about which it is. What distinguishes them is that a Link
    // handles the click itself: it calls preventDefault and the browser never
    // navigates. A plain anchor leaves the event alone.
    const click = new MouseEvent('click', { bubbles: true, cancelable: true, button: 0 });
    link.dispatchEvent(click);
    expect(click.defaultPrevented).toBe(true);
  });

  it('says who may change these lists', () => {
    render(<MemoryRouter><Settings /></MemoryRouter>);
    expect(screen.getByText(/needs a Super Admin/i)).toBeInTheDocument();
  });
});
