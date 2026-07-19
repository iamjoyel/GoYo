export interface AdminSession {
  user_name: string;
  email: string;
  role: string;
  /** Bearer token for /api/admin/* — issued by the backend at login. */
  token: string;
}

const KEY = 'admin_session';

export const auth = {
  save(session: AdminSession) {
    localStorage.setItem(KEY, JSON.stringify(session));
  },
  get(): AdminSession | null {
    const raw = localStorage.getItem(KEY);
    if (!raw) return null;
    try {
      return JSON.parse(raw) as AdminSession;
    } catch {
      return null;
    }
  },
  clear() {
    localStorage.removeItem(KEY);
  },
  logout() {
    auth.clear();
    window.dispatchEvent(new Event('admin_logout'));
  },
};
