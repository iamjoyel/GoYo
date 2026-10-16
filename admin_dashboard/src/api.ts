import axios from 'axios';
import { auth } from './auth';

// Backend origin. The production build sets VITE_API_ORIGIN (e.g.
// https://api.goyonders.com); falls back to the local dev backend when unset.
export const API_ORIGIN =
  (import.meta.env.VITE_API_ORIGIN as string | undefined) || 'http://localhost:8000';
const ADMIN = `${API_ORIGIN}/api/admin`;

// Every admin call carries the session's Bearer token — the backend now
// rejects /api/admin/* without it. A 401 means the token expired or the
// account lost admin rights: drop the session and show the login screen.
axios.interceptors.request.use(config => {
  const token = auth.get()?.token;
  if (token && config.url?.startsWith(API_ORIGIN)) {
    config.headers.Authorization = `Bearer ${token}`;
  }
  return config;
});
axios.interceptors.response.use(
  res => res,
  err => {
    if (
      axios.isAxiosError(err) &&
      err.response?.status === 401 &&
      err.config?.url?.includes('/api/admin')
    ) {
      auth.logout();
    }
    return Promise.reject(err);
  },
);

/** Resolve a backend-relative image path (e.g. /uploads/x.jpg) to a full URL. */
export const imageUrl = (path?: string | null) => {
  if (!path) return '';
  return path.startsWith('http') ? path : `${API_ORIGIN}${path}`;
};

export interface SupportMessage {
  sender: 'user' | 'support';
  text: string;
  created_at: string;
}

export interface SupportThread {
  email: string;
  user_name: string;
  messages: SupportMessage[];
  /** Questions from this traveller still awaiting a reply. */
  unread: number;
  last_at: string;
}

export interface SupportThreads {
  threads: SupportThread[];
  waiting: number;
}

export type FeedbackKind = 'bug' | 'idea' | 'praise' | 'other';
export type FeedbackStatus = 'New' | 'Planned' | 'Fixed' | "Won't fix";

export interface FeedbackItem {
  id: number;
  kind: FeedbackKind;
  text: string;
  /** The app screen the feedback was sent from, if known. */
  screen: string | null;
  app_version: string;
  platform: string;
  os_version: string;
  device_model: string;
  /** False when sent by a guest -- there is no account to follow up with. */
  from_account: boolean;
  created_at: string;
  status: FeedbackStatus;
  /** The app version the fix shipped in, if any. */
  fixed_in: string | null;
  admin_note: string | null;
}

export interface FeedbackResponse {
  items: FeedbackItem[];
  counts: Record<string, number>;
}

export interface AdminUser {
  id: number;
  user_name: string;
  email: string;
  role: string;
  status: string;
  joined: string;
  profile_image_url?: string | null;
  /** Only present on the /api/auth/login response. */
  token?: string | null;
}

export interface Highlight {
  id: number;
  title: string;
  active: boolean;
  image_url?: string | null;
  // Highlights are picked from the added spots; tapping one in the app
  // opens this place on the Explore map.
  place_id?: number | null;
}

export interface Destination {
  id: number;
  title: string;
  price: string;
  image_url?: string | null;
}

export interface HomeConfig {
  hero_title: string;
  hero_subtitle: string;
  hero_image?: string;
  categories: string[];
  // Top Destinations source: 'manual' (curated below) or 'auto' (the app
  // shows each traveller the top 5 rated spots in their own country).
  dest_mode?: 'manual' | 'auto';
}

export interface Category {
  id: number;
  name: string;
  icon_name: string;
  default_spending_minutes?: number;
  points?: number;
}

export interface Place {
  id: number;
  latitude: number;
  longitude: number;
  place_name: string;
  image_url?: string | null;
  description?: string | null;
  rating: number;
  num_ratings: number;
  // Review workflow: user submissions arrive 'pending'; approving makes
  // them public, rejecting hides them and voids their completion points.
  status?: 'approved' | 'pending' | 'rejected';
  rejection_reason?: string | null;
  created_by?: string | null;
  is_paid?: boolean;
  // Opening hours (all optional). Times are "HH:MM" 24-hour strings;
  // is_24_hours overrides them with "Open 24 hours".
  opening_time?: string | null;
  closing_time?: string | null;
  is_24_hours?: boolean;
  // Optional admin seed baseline for the average rating (e.g. 4.5 from 122).
  seed_rating?: number;
  seed_count?: number;
  categories: Category[];
}

export interface PlacePayload {
  place_name: string;
  latitude: number;
  longitude: number;
  description?: string | null;
  image_url?: string | null;
  is_paid: boolean;
  opening_time?: string | null;
  closing_time?: string | null;
  is_24_hours: boolean;
  seed_rating?: number | null;
  seed_count?: number | null;
  category_ids: number[];
}

export interface PlaceHourEntry {
  weekday: number;        // 0=Monday ... 6=Sunday
  opens?: string | null;  // "HH:MM", or null when this day has no window
  // May be <= opens -- that's a legitimate overnight window (e.g. a bar open
  // 22:00-02:00, closing after midnight), not a data-entry mistake. The
  // backend deliberately never rejects or swaps this, so don't add that here.
  closes?: string | null;
  closed: boolean;
}

export interface PlaceHours {
  last_admission_minutes?: number | null;
  hours: PlaceHourEntry[]; // always exactly 7 entries, one per weekday
}

export interface DeletionRequest {
  id: number;
  user: string;
  email: string;
  reason: string;
  date: string;
  status: string;
}

export interface CoinRow {
  rank: number;
  user_name: string;
  email: string;
  coins: number;           // wallet balance (earned from levels)
  level: number;           // levels paid out so far
  status: string;
  awaiting_coins: boolean; // payout pending — the vault was empty
  verified: boolean;
  updated_at: string | null;
}

export interface CoinsResponse {
  coins: CoinRow[];
  vault: number;           // available coins in the main vault (admin-only)
  total_minted: number;    // lifetime supply (100 per account created)
  vault_verified: boolean;
  awaiting_count: number;
  signup_grant: number;
}

export interface StatsResponse {
  stats: { label: string; value: string }[];
  overview: {
    active_users: number;
    total_users: number;
    online_now: number;
    active_24h: number;
    active_highlights: number;
    total_highlights: number;
    total_categories: number;
    total_destinations: number;
  };
  /**
   * 14-day daily-active trend behind the dashboard sparkline. Distinct users
   * per day, built by the backend the same way the analytics endpoint builds
   * `dau_by_day`, so the two pages always agree for a given day.
   */
  active_by_day: DayPoint[];
  recentUsers: AdminUser[];
}

export interface Slice { label: string; value: number }
export interface DayPoint { date: string; count: number }
export interface AuditEntry {
  id: number; time: string; actor: string; action: string;
  target?: string | null; detail?: string | null; ip?: string | null; severity: string;
}
export interface Analytics {
  kpis: {
    sessions_today: number; dau_today: number; visits_today: number;
    total_users: number; total_places: number; issues_total: number;
  };
  sessions_by_day: DayPoint[];
  dau_by_day: DayPoint[];
  visits_by_day: DayPoint[];
  // Distinct release-build installs that sent any telemetry that day --
  // guests included, installs with telemetry switched off not.
  active_installs_by_day: DayPoint[];
  users_by_role: Slice[];
  users_by_status: Slice[];
  places_by_status: Slice[];
  places_by_category: Slice[];
  devices: Slice[];
  connect: { profiles: number; matches: number; messages: number; reports: number };
  issues: { reporter: string; reported: string; reason: string; date: string; status: string; source?: string }[];
  client?: {
    devices: number; crashes: number; crash_free_devices: number;
    active_installs_7d: number;
    avg_start_ms: number; avg_api_ms: number; api_error_rate: number;
    top_crashes: { name: string; count: number }[];
    signin_failures: number;
    signin_failed_devices: number;
    top_signin_failures: { name: string; count: number }[];
    slowest_calls: { name: string; avg_ms: number }[];
    versions: { label: string; value: number }[];
  };
  performance: {
    uptime_seconds: number; requests: number; errors: number; error_rate: number;
    avg_latency_ms: number; requests_per_min: number; requests_by_hour: { hour: string; count: number }[];
  };
  security: {
    auth_denied_24h: number; admin_login_failed_24h: number; critical_events_24h: number;
    /** Connect + mesh reports filed in the last 24h, matching its neighbours. */
    user_reports_24h: number;
  };
}

export const api = {
  // Auth
  login: (email: string, password: string) =>
    axios.post<AdminUser>(`${API_ORIGIN}/api/auth/login`, { email, password }).then(res => res.data),
  register: (user_name: string, email: string, password: string) =>
    axios.post<AdminUser>(`${API_ORIGIN}/api/auth/register`, { user_name, email, password }).then(res => res.data),
  // Changing your own password. current_password is proof the session holder
  // knows the password being replaced -- the backend verifies it there rather
  // than here, so a stolen admin tab cannot rotate the password on its own.
  resetPassword: (email: string, current_password: string, new_password: string) =>
    axios
      .post(`${API_ORIGIN}/api/auth/reset-password`, { email, current_password, new_password })
      .then(res => res.data),
  // Email-code sign-in
  requestCode: (email: string) =>
    axios.post<{ status: string; message: string }>(`${API_ORIGIN}/api/auth/request-code`, { email }).then(res => res.data),
  verifyCode: (email: string, code: string) =>
    axios.post<AdminUser>(`${API_ORIGIN}/api/auth/verify-code`, { email, code }).then(res => res.data),
  changeLoginEmail: (new_email: string) =>
    axios.put<{ status: string; email: string; token: string }>(`${ADMIN}/login-email`, { new_email }).then(res => res.data),

  // Dashboard
  getStats: () => axios.get<StatsResponse>(`${ADMIN}/stats`).then(res => res.data),
  getAnalytics: () => axios.get<Analytics>(`${ADMIN}/analytics`).then(res => res.data),
  // Filtering is done by the backend, not in the browser: the panel only holds
  // the newest page, so a local search would say "no matches" for an actor who
  // simply hasn't acted recently.
  getAudit: (limit = 100, filters: { q?: string; action?: string } = {}) => {
    const params = new URLSearchParams({ limit: String(limit) });
    if (filters.q?.trim()) params.set('q', filters.q.trim());
    if (filters.action) params.set('action', filters.action);
    return axios.get<AuditEntry[]>(`${ADMIN}/audit?${params}`).then(res => res.data);
  },
  getAuditActions: () => axios.get<string[]>(`${ADMIN}/audit/actions`).then(res => res.data),

  // GoYo coins (sealed ledger — admin-only view)
  getCoins: () => axios.get<CoinsResponse>(`${ADMIN}/coins`).then(res => res.data),

  // Users
  getUsers: () => axios.get<AdminUser[]>(`${ADMIN}/users`).then(res => res.data),
  updateUserStatus: (id: number, status: string) =>
    axios.put<AdminUser>(`${ADMIN}/users/${id}/status`, { status }).then(res => res.data),
  updateUserRole: (id: number, role: string) =>
    axios.put<AdminUser>(`${ADMIN}/users/${id}/role`, { role }).then(res => res.data),
  deleteUser: (id: number) => axios.delete(`${ADMIN}/users/${id}`).then(res => res.data),

  // Deletion requests
  getDeletionRequests: () => axios.get<DeletionRequest[]>(`${ADMIN}/deletion-requests`).then(res => res.data),
  updateDeletionRequestStatus: (id: number, status: string) =>
    axios.put(`${ADMIN}/deletion-requests/${id}/status?status=${status}`).then(res => res.data),

  // Highlights
  getHighlights: () => axios.get<Highlight[]>(`${ADMIN}/content/highlights`).then(res => res.data),
  toggleHighlight: (id: number) => axios.post(`${ADMIN}/content/highlights/${id}/toggle`).then(res => res.data),
  createHighlight: (data: Partial<Highlight>) => axios.post<Highlight>(`${ADMIN}/content/highlights`, data).then(res => res.data),
  updateHighlight: (id: number, data: Partial<Highlight>) =>
    axios.put<Highlight>(`${ADMIN}/content/highlights/${id}`, data).then(res => res.data),
  deleteHighlight: (id: number) => axios.delete(`${ADMIN}/content/highlights/${id}`).then(res => res.data),

  // Home config
  getConfig: () => axios.get<HomeConfig>(`${ADMIN}/content/config`).then(res => res.data),
  saveConfig: (data: HomeConfig) => axios.put(`${ADMIN}/content/config`, data).then(res => res.data),

  // Destinations
  getDestinations: () => axios.get<Destination[]>(`${ADMIN}/content/destinations`).then(res => res.data),
  createDestination: (data: Partial<Destination>) =>
    axios.post<Destination>(`${ADMIN}/content/destinations`, data).then(res => res.data),
  updateDestination: (id: number, data: Partial<Destination>) =>
    axios.put<Destination>(`${ADMIN}/content/destinations/${id}`, data).then(res => res.data),
  deleteDestination: (id: number) => axios.delete(`${ADMIN}/content/destinations/${id}`).then(res => res.data),

  // Places & categories
  getPlaces: () => axios.get<Place[]>(`${ADMIN}/places`).then(res => res.data),
  createPlace: (data: PlacePayload) => axios.post<Place>(`${ADMIN}/places`, data).then(res => res.data),
  updatePlace: (id: number, data: PlacePayload) => axios.put<Place>(`${ADMIN}/places/${id}`, data).then(res => res.data),
  reviewPlace: (id: number, status: 'approved' | 'rejected' | 'pending', rejection_reason?: string) =>
    axios.put<Place>(`${ADMIN}/places/${id}/status`, { status, rejection_reason }).then(res => res.data),
  deletePlace: (id: number) => axios.delete(`${ADMIN}/places/${id}`).then(res => res.data),
  // Per-weekday hours (takes precedence over opening_time/closing_time/
  // is_24_hours above, which stay as the fallback for days with no row
  // here). Both endpoints always return exactly 7 entries, one per weekday.
  getPlaceHours: (placeId: number) => axios.get<PlaceHours>(`${ADMIN}/places/${placeId}/hours`).then(res => res.data),
  savePlaceHours: (placeId: number, data: PlaceHours) =>
    axios.put<PlaceHours>(`${ADMIN}/places/${placeId}/hours`, data).then(res => res.data),
  // Admin-only, uncached — the panel edits categories and must see them fresh.
  getCategories: () => axios.get<Category[]>(`${ADMIN}/categories`).then(res => res.data),
  createCategory: (data: { name: string; icon_name?: string; default_spending_minutes?: number; points?: number }) =>
    axios.post<Category>(`${ADMIN}/categories`, data).then(res => res.data),
  updateCategory: (id: number, data: { name?: string; icon_name?: string; default_spending_minutes?: number; points?: number }) =>
    axios.put<Category>(`${ADMIN}/categories/${id}`, data).then(res => res.data),
  deleteCategory: (id: number) =>
    axios.delete<{ status: string; unlinked_places: number }>(`${ADMIN}/categories/${id}`).then(res => res.data),

  // Support conversations
  supportThreads: () =>
    axios.get<SupportThreads>(`${ADMIN}/support`).then(res => res.data),
  supportReply: (email: string, text: string) =>
    axios.post<{ status: string }>(`${ADMIN}/support/reply`, { email, text }).then(res => res.data),

  // Closed-test feedback sent from the app's feedback form
  feedback: () =>
    axios.get<FeedbackResponse>(`${ADMIN}/feedback`).then(res => res.data),
  updateFeedback: (id: number, patch: Partial<Pick<FeedbackItem, 'status' | 'fixed_in' | 'admin_note'>>) =>
    axios.patch<{ item: FeedbackItem }>(`${ADMIN}/feedback/${id}`, patch).then(res => res.data.item),

  // Notices pushed into the app's notification centre. Unlike a match or a
  // message these are pinned: they survive being viewed and only leave when
  // the traveller clears their notifications.
  sendNotice: (title: string, body: string, email?: string) =>
    axios.post<{ status: string; recipients: number }>(
      `${ADMIN}/notices`, { title, body, email: email ?? '' }
    ).then(res => res.data),

  // Uploads
  uploadImage: (file: File) => {
    const formData = new FormData();
    formData.append('file', file);
    return axios.post<{ url: string }>(`${ADMIN}/upload`, formData).then(res => res.data);
  },
};

/** True when the request never reached the server (down, offline, CORS, DNS). */
export const isOffline = (err: unknown) =>
  axios.isAxiosError(err) && !err.response;

/** Extract a readable message from an unknown (usually axios) error. */
export const errorMessage = (err: unknown, fallback = 'Something went wrong') => {
  if (axios.isAxiosError(err)) {
    const detail = err.response?.data?.detail;
    if (typeof detail === 'string') return detail;
    // A request that never got a response used to surface axios's own
    // "Network Error", which tells an admin nothing about what to do.
    if (!err.response) return 'Could not reach the server. It may be down, or your connection dropped.';
    return err.message || fallback;
  }
  if (err instanceof Error) return err.message;
  return fallback;
};
