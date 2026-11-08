import { describe, expect, it, vi } from 'vitest';
import { auth } from './auth';
import type { AdminSession } from './auth';

const SESSION: AdminSession = {
  user_name: 'goyo_admin',
  email: 'admin@goyo.com',
  role: 'Admin',
  token: 'test-token',
};

describe('auth', () => {
  it('round-trips a session through localStorage', () => {
    auth.save(SESSION);
    expect(auth.get()).toEqual(SESSION);
  });

  it('has no session to start with', () => {
    expect(auth.get()).toBeNull();
  });

  it('returns null for corrupt storage rather than throwing', () => {
    // A half-written value, an older shape, a hand-edited devtools entry: the
    // panel has to come up signed out, not crash on its first render.
    localStorage.setItem('admin_session', '{"user_name": "x"');
    expect(() => auth.get()).not.toThrow();
    expect(auth.get()).toBeNull();
  });

  it('clear() leaves nothing behind', () => {
    auth.save(SESSION);
    auth.clear();
    expect(auth.get()).toBeNull();
    expect(localStorage.getItem('admin_session')).toBeNull();
  });

  /**
   * The event is the whole mechanism. `App` holds the session in state and
   * only re-reads it when this fires, so a logout that cleared storage
   * silently would leave the panel rendered and usable until a reload --
   * which is most of what made audit finding A1 possible.
   */
  it('logout() clears the session and announces it', () => {
    auth.save(SESSION);
    const heard = vi.fn();
    window.addEventListener('admin_logout', heard);
    try {
      auth.logout();
    } finally {
      window.removeEventListener('admin_logout', heard);
    }
    expect(auth.get()).toBeNull();
    expect(heard).toHaveBeenCalledTimes(1);
  });
});
