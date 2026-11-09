import { beforeEach, describe, expect, it, vi } from 'vitest';
import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import { Settings } from './Settings';
import { auth } from '../auth';
import type { AdminSession } from '../auth';

const mocks = vi.hoisted(() => ({
  resetPassword: vi.fn(),
  changeLoginEmail: vi.fn(),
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
  mocks.changeLoginEmail.mockResolvedValue({
    status: 'success', email: 'new@goyo.com', token: 'email-token',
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
    render(<Settings />);
    fill(['old-pass', 'new-pass-1', 'new-pass-1']);

    fireEvent.click(screen.getByRole('button', { name: /update password/i }));

    await waitFor(() => expect(mocks.resetPassword).toHaveBeenCalledWith(
      SESSION.email, 'old-pass', 'new-pass-1'));
    await waitFor(() => expect(auth.get()?.token).toBe('fresh-token'));
  });

  it('keeps the rest of the session as it was', async () => {
    render(<Settings />);
    fill(['old-pass', 'new-pass-1', 'new-pass-1']);
    fireEvent.click(screen.getByRole('button', { name: /update password/i }));

    await waitFor(() => expect(auth.get()?.token).toBe('fresh-token'));
    expect(auth.get()).toEqual({ ...SESSION, token: 'fresh-token' });
  });

  it('leaves the old token alone when the change is refused', async () => {
    // A wrong current password is a 401 and revokes nothing, so the session
    // this tab is holding is still the live one.
    mocks.resetPassword.mockRejectedValue(new Error('nope'));
    render(<Settings />);
    fill(['wrong', 'new-pass-1', 'new-pass-1']);
    fireEvent.click(screen.getByRole('button', { name: /update password/i }));

    await waitFor(() => expect(mocks.resetPassword).toHaveBeenCalled());
    expect(auth.get()?.token).toBe('old-token');
  });

  it('sends nothing when the two new passwords differ', () => {
    render(<Settings />);
    fill(['old-pass', 'new-pass-1', 'new-pass-2']);
    fireEvent.click(screen.getByRole('button', { name: /update password/i }));

    expect(mocks.resetPassword).not.toHaveBeenCalled();
    expect(auth.get()?.token).toBe('old-token');
  });
});

describe('changing the login email', () => {
  it('still stores its own replacement token', async () => {
    // This path always did; the test is here so the pair cannot drift again.
    render(<Settings />);
    const emailBox = screen.getByDisplayValue(SESSION.email);
    fireEvent.change(emailBox, { target: { value: 'new@goyo.com' } });

    fireEvent.click(screen.getByRole('button', { name: /update login email/i }));

    await waitFor(() => expect(auth.get()?.token).toBe('email-token'));
    expect(auth.get()?.email).toBe('new@goyo.com');
  });
});
