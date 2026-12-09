import { beforeEach, describe, expect, it, vi } from 'vitest';
import { act, render, screen } from '@testing-library/react';
import App from './App';
import { auth } from './auth';
import type { AdminSession } from './auth';
import type { AdminMe } from './api';

const ME: AdminMe = {
  email: 'admin@goyo.com',
  user_name: 'goyo_admin',
  admin_role: 'super_admin',
  role_label: 'Super Admin',
  permissions: [
    'case.view', 'case.manage', 'case.message', 'evidence.view',
    'photo.moderate', 'photo.remove', 'account.restrict', 'account.suspend',
    'settings.moderation', 'roles.manage',
  ],
};

/**
 * Everything the signed-in tree asks for on mount.
 *
 * The Dashboard wants stats; a promise that never settles leaves it on its
 * spinner, which is what we want, because these tests are about *which* of
 * the two trees App chooses rather than anything inside either one. Topbar
 * wants the deletion queue -- easy to miss, and leaving it out is what made
 * this suite send real requests to localhost:8000. PermissionsProvider wants
 * /me, and it is the same class of mistake: it sits above the router, so it
 * fetches for every one of these tests whether they care about permissions or
 * not. A settled Super Admin rather than another hanging promise, because
 * these tests assert on rendered nav links and that is the normal path.
 *
 * `ME` is read inside the stub, not passed into this factory: vi.hoisted runs
 * before the module body, so naming it any earlier than call time would be a
 * reference to a const that does not exist yet.
 */
const mocks = vi.hoisted(() => ({
  getStats: () => new Promise(() => {}),
  getDeletionRequests: () => Promise.resolve([]),
  // A vi.fn rather than a plain arrow, so a test can assert it was NOT
  // called: that is the only way to pin which branch the provider wraps.
  adminMe: vi.fn(),
}));

vi.mock('./api', async importOriginal => {
  const actual = await importOriginal<typeof import('./api')>();
  const { strictApi } = await import('./test/api-mock');
  // strictApi, not `{ ...actual.api, ...mocks }`: anything this file forgets
  // to stub must fail here rather than quietly reach the network.
  return { ...actual, api: strictApi(actual.api, mocks) };
});

const SESSION: AdminSession = {
  user_name: 'goyo_admin',
  email: 'admin@goyo.com',
  role: 'Admin',
  token: 'test-token',
};

describe('the session guard', () => {
  beforeEach(() => {
    mocks.adminMe.mockReset();
    mocks.adminMe.mockResolvedValue(ME);
  });

  it('shows the sign-in form when there is no session', () => {
    render(<App />);
    expect(screen.getByRole('button', { name: /send sign-in code/i })).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: /users/i })).not.toBeInTheDocument();
  });

  /**
   * PermissionsProvider wraps the signed-in branch only, and this is what
   * holds it there. Wrapping both branches would have the sign-in screen ask
   * /api/admin/me with no token: the server answers 401, and api.ts's response
   * interceptor answers a 401 with auth.logout() -- a sign-out event raised
   * against a screen that is already signed out. Nothing else in this suite
   * would notice, because /me is stubbed for the signed-in tests anyway.
   */
  it('does not ask who we are before anyone has signed in', () => {
    render(<App />);
    expect(mocks.adminMe).not.toHaveBeenCalled();
  });

  it('shows the panel when a session is stored', () => {
    auth.save(SESSION);
    render(<App />);
    expect(screen.getByRole('link', { name: /users/i })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /send sign-in code/i })).not.toBeInTheDocument();
  });

  /**
   * The path audit finding A1 was about. Every Log out button now calls
   * `api.signOut()`, which revokes server-side and ends with `auth.logout()`
   * -- and `auth.logout()` reaches the UI only through this event. If App
   * ever stops listening, the panel stays on screen and fully usable after a
   * sign-out, which is exactly the bug that was fixed.
   */
  it('drops back to the sign-in form when a logout is announced', () => {
    auth.save(SESSION);
    render(<App />);
    expect(screen.getByRole('link', { name: /users/i })).toBeInTheDocument();

    act(() => {
      auth.logout();
    });

    expect(screen.getByRole('button', { name: /send sign-in code/i })).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: /users/i })).not.toBeInTheDocument();
  });

  it('a session written after mount does not sneak the panel in on its own', () => {
    // Storage is not reactive; only the login flow's onLogin callback or the
    // logout event move App between its two trees. Worth pinning: a future
    // "just read localStorage on every render" would make a tampered entry
    // enough to render the shell.
    render(<App />);
    act(() => {
      auth.save(SESSION);
    });
    expect(screen.getByRole('button', { name: /send sign-in code/i })).toBeInTheDocument();
  });
});
