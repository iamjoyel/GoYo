import axios from 'axios';
import { auth } from './auth';
import type { AdminPermission } from './lib/permissions';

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

/**
 * The origins an image may be served from.
 *
 * Everything the panel shows was uploaded through POST /api/admin/upload and
 * stored as a backend-relative `/uploads/<key>` path, which the API 302s to
 * the media bucket — so these two are the only origins a real picture ever
 * comes from. VITE_MEDIA_ORIGIN is there for a deployment that moves the
 * bucket; it is not normally set.
 */
const MEDIA_ORIGINS = [
  API_ORIGIN,
  (import.meta.env.VITE_MEDIA_ORIGIN as string | undefined) ||
    'https://media.goyonders.com',
].map(origin => {
  try {
    return new URL(origin).origin;
  } catch {
    return origin;
  }
});

/**
 * Resolve a stored image path (e.g. /uploads/x.jpg) to a URL worth rendering.
 *
 * An absolute URL passes through only when it points at one of our own
 * origins. It used to pass through whatever the field happened to hold, and
 * the deployed CSP allowed `img-src https:`, so any absolute URL that reached
 * a row — a hand-edited record, a restored backup, the seed block's
 * picsum.photos links — made the admin's browser fetch from a third party,
 * and told that third party an admin had opened the page (audit 2026-11-07,
 * A10). Anything else returns `undefined`, the same answer a missing path
 * gets: React then leaves the attribute off entirely, so the <img> shows its
 * alt text and no request is made. (`''` would do the same, but React 19
 * warns about an empty src on every render, and it is right to.)
 */
export const imageUrl = (path?: string | null): string | undefined => {
  if (!path) return undefined;
  if (!/^https?:\/\//i.test(path)) {
    // Backend-relative, the shape save_upload_image returns.
    return `${API_ORIGIN}${path.startsWith('/') ? path : `/${path}`}`;
  }
  try {
    const url = new URL(path);
    return MEDIA_ORIGINS.includes(url.origin) ? url.href : undefined;
  } catch {
    return undefined;
  }
};

export interface SupportMessage {
  sender: 'user' | 'support';
  text: string;
  created_at: string;
}

export type SupportStatus = 'Open' | 'Resolved';
export const SUPPORT_STATUSES: SupportStatus[] = ['Open', 'Resolved'];

/**
 * One row of the thread list.
 *
 * Deliberately carries **no messages**. The list used to return every message
 * ever sent, in every conversation, to a page that polls -- so the response
 * grew with total message volume. Messages now come from `supportThread()`,
 * for the one conversation actually opened.
 *
 * `email` is the *traveller's* address. Unlike the Feedback surface, Support
 * legitimately holds it: replying to them is the point of the page.
 * `assignee_email` below is an *admin's* address -- who is handling this.
 */
export interface SupportThreadSummary {
  email: string;
  user_name: string;
  /** Questions from this traveller still awaiting a reply. */
  unread: number;
  last_at: string;
  /** The newest message's text, for the list row. */
  preview: string;
  status: SupportStatus;
  assignee_email: string | null;
}

/**
 * A thread's own record. Rows are created lazily and never backfilled: a
 * conversation nobody has resolved or assigned has no row at all, and the
 * backend reports it as Open and unassigned rather than inventing one.
 */
export interface SupportThreadRecord {
  /** The traveller's address, which is also the thread's key. */
  email: string;
  /** Their name, or the address again once the account is gone -- support
   *  conversations outlive accounts, and the server falls back the same way
   *  the list does. */
  user_name: string;
  status: SupportStatus;
  /** An Active Admin's address, or null while nobody has taken it. */
  assignee_email: string | null;
  resolved_at: string | null;
  updated_at: string | null;
}

/** One conversation: its record, plus the messages the list no longer carries. */
export interface SupportThreadDetail {
  thread: SupportThreadRecord;
  messages: SupportMessage[];
}

/** Every filter the thread list understands; all of them optional. */
export interface SupportQuery {
  page?: number;
  page_size?: number;
  status?: string;
  assignee?: string;
}

export interface SupportListResponse {
  threads: SupportThreadSummary[];
  /** Threads matching the filters, not rows in `threads` -- that is one page. */
  total: number;
  page: number;
  page_size: number;
  /** Conversations awaiting a reply across the whole table, not this page. */
  waiting: number;
  /** Threads per status, also whole-table, for the filter segment. */
  counts: Record<string, number>;
}

export type FeedbackKind = 'bug' | 'idea' | 'praise' | 'other';
export type FeedbackStatus = 'New' | 'Planned' | 'Fixed' | "Won't fix";
export type FeedbackPriority = 'Low' | 'Normal' | 'High' | 'Urgent';
export type FeedbackSeverity = 'Cosmetic' | 'Minor' | 'Major' | 'Critical';
export const FEEDBACK_PRIORITIES: FeedbackPriority[] = ['Low', 'Normal', 'High', 'Urgent'];
export const FEEDBACK_SEVERITIES: FeedbackSeverity[] = ['Cosmetic', 'Minor', 'Major', 'Critical'];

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
  // Triage fields, all null until an admin sets one. Typed as plain strings
  // rather than the unions above so an unrecognised value from an older or
  // newer backend still parses; the unions are for the pickers.
  priority: string | null;
  severity: string | null;
  assignee_email: string | null;
  /** What was actually done about it, in the admin's words. */
  resolution: string | null;
  // SLA timestamps (ISO). Null means *not measured* -- every row that predates
  // these columns has none -- so it must render as "—" and never as 0.
  first_response_at: string | null;
  resolved_at: string | null;
  updated_at: string | null;
  // Pseudonymous device id, and the only identifier for grouping or history:
  // no feedback response carries the tester's email. Nullable, and the app's
  // submit schema defaults it to "", so neither means a device -- "unknown
  // device" has no history and must not be grouped with the next one.
  install_id: string | null;
}

/** Every filter the list endpoint understands; all of them optional. */
export interface FeedbackQuery {
  page?: number;
  page_size?: number;
  q?: string;
  status?: string;
  kind?: string;
  priority?: string;
  severity?: string;
  platform?: string;
  app_version?: string;
  device_model?: string;
  screen?: string;
  assignee?: string;
  from?: string;
  to?: string;
  sort?: string;
  order?: 'asc' | 'desc';
}

/** The values actually present in the data, for the filter selects. */
export interface FeedbackFacets {
  platform: string[];
  app_version: string[];
  device_model: string[];
  screen: string[];
}

export interface FeedbackResponse {
  items: FeedbackItem[];
  counts: Record<string, number>;
  /** Rows matching the filters, not rows in `items` -- `items` is one page. */
  total: number;
  page: number;
  page_size: number;
  facets: FeedbackFacets;
}

// ── Safety: reports, moderation actions, appeals ─────────────────────────────
// Three kinds of record, kept apart on purpose (see main.py "Secure Nearby &
// safety"): a report is an allegation, a signal is something a rule noticed,
// an action is a decision. Only actions restrict anyone.

export type SafetyStatus = 'Open' | 'Under review' | 'Actioned' | 'Dismissed';
export const SAFETY_STATUSES: SafetyStatus[] = ['Open', 'Under review', 'Actioned', 'Dismissed'];
export const SAFETY_REASONS = ['harassment', 'spam', 'impersonation', 'suspicious', 'threats', 'other'] as const;
export const SAFETY_SOURCES = ['nearby', 'nearby_legacy', 'connect'] as const;
// Five, in the server's order (main.py's ACTION_KINDS). photos_restricted
// arrived with the Moderation Centre and is issued from a case as well as
// from here, so this list has to carry it or such an action renders as a
// blank in every table that looks a kind up by name.
export type ActionKind = 'warning' | 'nearby_restricted' | 'connect_restricted' | 'suspended'
  | 'photos_restricted';
export const ACTION_KINDS: ActionKind[] = ['warning', 'nearby_restricted', 'connect_restricted',
  'suspended', 'photos_restricted'];

/**
 * One row of the queue. `reporter` arrives masked (`a***@domain`): enough to
 * tell reporters apart, not to name them. The reported account is shown in
 * full because judging it is the job.
 */
export interface SafetyReport {
  id: number;
  created_at: string;
  source: string;
  reason: string;
  context: string | null;
  status: SafetyStatus;
  assigned_to: string | null;
  reporter: string;
  reported_email: string | null;
  reported_key: string | null;
  evidence_count: number;
  evidence_verified: boolean;
  note?: string | null;
  captured_at?: string;
  resolution?: string | null;
  resolved_at?: string | null;
}

/** Evidence as listed: metadata only. The words need viewEvidence(). */
export interface SafetyEvidenceMeta {
  id: number;
  kind: string;
  sent_at: string | null;
  sig_valid: boolean;
  recipient_bound: boolean;
}

export interface SafetyEvidenceItem extends SafetyEvidenceMeta {
  text: string | null;
  readable: boolean;
  /** The signature checked again on this view, not read from a column. */
  sig_recheck: boolean;
}

export interface ModerationAction {
  id: number;
  subject_email: string;
  kind: ActionKind;
  category: string;
  reason: string;
  internal_note: string | null;
  report_ids: number[];
  actor: string;
  created_at: string;
  expires_at: string | null;
  revoked_at: string | null;
  revoked_by: string | null;
  revoke_reason: string | null;
  live: boolean;
}

export interface SafetySubject {
  reports_total: number;
  distinct_reporters_30d: number;
  distinct_reporters_90d: number;
  verified_evidence: number;
  signals: Record<string, number>;
  actions: ModerationAction[];
  open_appeals: number;
}

export interface SafetyReportDetail {
  report: SafetyReport;
  evidence: SafetyEvidenceMeta[];
  subject: SafetySubject;
}

export interface SafetyReportList {
  items: SafetyReport[];
  total: number;
  page: number;
  page_size: number;
  counts: Record<SafetyStatus, number>;
}

export interface SafetyQuery {
  status?: string;
  source?: string;
  reason?: string;
  verified?: string;
  q?: string;
  page?: number;
  page_size?: number;
}

export interface ModerationAppeal {
  id: number;
  user_email: string;
  text: string;
  status: 'Open' | 'Upheld' | 'Overturned';
  created_at: string;
  decided_by: string | null;
  decided_at: string | null;
  decision_note: string | null;
  action: ModerationAction | null;
}

export interface Paged<T> {
  items: T[];
  total: number;
  page: number;
  page_size: number;
}

export interface IssueActionBody {
  subject_email: string;
  kind: ActionKind;
  category: string;
  reason: string;
  internal_note?: string;
  duration_days?: number | null;
  report_ids?: number[];
}

/** One recorded field change, newest last. */
export interface FeedbackEvent {
  id: number;
  at: string;
  actor: string;
  field: string;
  from_value: string | null;
  to_value: string | null;
}

export interface FeedbackDetail {
  item: FeedbackItem;
  events: FeedbackEvent[];
  /** Everything else sent from the same install, so repeat reports show up. */
  install_history: FeedbackItem[];
  // Computed from kind, severity and how many reports share the install or
  // screen. Only a suggestion: item.priority wins whenever it is set.
  suggested_priority: string;
}

/** An Active Admin who can be assigned an item. */
export interface FeedbackAssignee {
  email: string;
  user_name: string;
}

/**
 * Who `/api/admin/me` says we are: the signed-in admin, their resolved role,
 * and the list of things that role may do. The panel asks once on load and
 * then hides the controls the server would refuse.
 *
 * `admin_role` is a plain `string`, and never null, for two separate reasons.
 *
 * Never null, because the server resolves it before sending: the route runs
 * the stored column through `admin_roles.effective()`, so an admin from
 * before roles existed -- `users.admin_role` still NULL in the table --
 * arrives here as `"super_admin"`. The raw, nullable column is what the
 * Users list carries on its own rows; it is not what /me carries.
 *
 * `string` rather than `AdminRole`, because a build that meets a newer server
 * naming a role it has never heard of must not assert that string into
 * `AdminRole` and then trust it. Callers pass it through `effectiveRole()`
 * from `./lib/permissions`, which drops an unknown role to `read_only` -- the
 * least a role can be -- instead of taking it at its word.
 */
export interface AdminMe {
  email: string;
  user_name: string;
  /** The resolved role, never null -- see the comment above. */
  admin_role: string;
  /** How that role is written for an admin to read; mirrored in ROLE_LABELS. */
  role_label: string;
  permissions: AdminPermission[];
}

export interface AdminUser {
  id: number;
  user_name: string;
  email: string;
  role: string;
  status: string;
  /** Nullable in the backend's own table, so not every account has one. */
  joined: string | null;
  /**
   * The Admin's panel role (admin_roles), or null. Null on a non-Admin, and
   * null on an Admin means Super Admin -- one from before roles existed, whom
   * the server grandfathers rather than lock out.
   *
   * Optional, not a required `string | null`, because this type is shared by
   * two unrelated response models. `AdminUserRow` (the Users list, and the
   * PUT .../role and .../admin-role answers) always carries the field;
   * `/api/auth/verify-code` answers with `UserSchema`, which has no such
   * field at all -- the same reason `profile_image_url` and `token` above are
   * optional. Marking it required would have the panel claim a null role for
   * a response that simply never mentions roles. Read it through
   * `effectiveRole()`, which treats absent and null alike.
   */
  admin_role?: string | null;
  /** Only present on the /api/auth/verify-code response. */
  profile_image_url?: string | null;
  /** Only present on the /api/auth/verify-code response. */
  token?: string | null;
}

export interface AdminUserPage {
  users: AdminUser[];
  total: number;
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
  // Does a place in this category sprawl? Widens the check-in ring from 150 m
  // to 200 m. A flag on the row, so renaming the category cannot break it.
  large_area?: boolean;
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
  // Optional so a backend that predates trailheads still type-checks here;
  // missing reads as off.
  trailheads_enabled?: boolean;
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
  // The backend updates with exclude_unset, so leaving this out changes nothing.
  trailheads_enabled?: boolean;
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

// [lat, lon, elevation]. Elevation is null when the source had none; a route
// is never given a made-up height.
export type TrailPoint = [number, number, number | null];
export type RouteSource = 'osm' | 'gpx' | 'pasted' | 'drawn';
export type RouteTerrain = 'normal' | 'rough' | 'very_rough';

export interface HikingRoute {
  id: number;
  trailhead_id: number;
  name: string;
  source: RouteSource;
  terrain: RouteTerrain;
  is_primary: boolean;
  sort_order: number;
  path: TrailPoint[];
  distance_m: number;
  // Null when no heights could be found, and the time with it: an unknown
  // climb is not a flat walk, so never show these as 0.
  elevation_gain_m: number | null;
  duration_min: number | null;
}

export interface Trailhead {
  id: number;
  place_id: number;
  name: string;
  description: string | null;
  latitude: number;
  longitude: number;
  is_recommended: boolean;
  sort_order: number;
  routes: HikingRoute[];
}

/** A traveller's photo of a spot they completed. No address: user_id only. */
export interface VisitPhoto {
  id: number;
  image_url: string;
  created_at: string | null;
  user_id: number | null;
}

/** A traveller photo waiting for an admin: held by the photo safety check
 *  (unsure, or it could not run) or reported by travellers. */
export interface PhotoReviewItem {
  id: number;
  place_id: number;
  place_name: string | null;
  image_url: string;
  created_at: string | null;
  user_id: number | null;
  /** Hidden from everyone but its owner until approved. */
  pending: boolean;
  /** The server check's verdict: safe | uncertain | unchecked. */
  verdict: string | null;
  /** What the app's own check said, when it was unsure. */
  client: string | null;
  /** Which checks held it: sexual (the NSFW model unsure), violence and
   *  nudity (the server's CLIP check, when switched on). */
  flags: string[];
  scores: Record<string, number> | null;
  /** Reports still open on it, and what they said. */
  reports: number;
  report_reasons?: { reason: string; count: number }[];
}

/** One traveller's report about someone else's spot photo. */
export interface PhotoReport {
  id: number;
  reason: string;
  reason_label: string;
  created_at: string | null;
  /** How it ended: kept | removed | replaced; null while undecided. */
  outcome: string | null;
  /** Null once the photo is gone; the report itself stays. */
  photo_id: number | null;
  image_url: string | null;
  place_name: string | null;
  reporter_id: number;
  reporter_name: string | null;
  reply: string | null;
  replied_at: string | null;
  /** Answered, or marked as needing no answer. */
  settled: boolean;
}

export interface PhotoReportList {
  reports: PhotoReport[];
  total: number;
  /** Reports still to be answered, whichever list was asked for. */
  waiting: number;
  page: number;
  page_size: number;
}

export interface TrailheadPayload {
  name: string;
  description?: string | null;
  latitude: number;
  longitude: number;
  is_recommended: boolean;
}

export interface RoutePayload {
  name: string;
  source: RouteSource;
  terrain: RouteTerrain;
  points: TrailPoint[];
  is_primary: boolean;
}

/** What a preview returns: the simplified path and its stats, nothing stored. */
export interface RouteSummary {
  path: TrailPoint[];
  distance_m: number;
  elevation_gain_m: number | null;
  duration_min: number | null;
  terrain: RouteTerrain;
  // Where the heights came from, e.g. the GPX itself or the terrain dataset;
  // null when there are none.
  elevation_source: string | null;
}

// The OSM import names why it found nothing ("No mapped footpath reaches the
// spot") rather than guessing a path.
// `points` is the found path before simplifying: what the preview measured,
// and so what Save sends, or the stored distance would come out shorter.
export type OsmPreview = (RouteSummary & { points?: TrailPoint[] }) | { reason: string };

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

/** One page of a list; `q` searches all of it, not just the page. */
export interface PageQuery {
  page: number;
  page_size: number;
  q: string;
}

interface CoinTotals {
  total: number;           // wallets matching the search
  in_wallets: number;      // coins in every wallet
  tampered: number;        // wallets with a broken seal
}

export interface CoinsResponse extends CoinTotals {
  coins: CoinRow[];        // the page asked for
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

// Shared by the feedback list call, the CSV link and the support thread list,
// so an export always carries exactly the filters on screen. Unset and blank
// values are left out rather than sent empty, which the backend would have to
// tell apart from a filter. Takes any query object rather than one surface's
// shape -- the serialisation is identical for all of them, and a second copy
// is how the two would drift.
const queryString = (query: object) => {
  const params = new URLSearchParams();
  for (const [key, value] of Object.entries(query)) {
    if (value === undefined || value === null) continue;
    const text = String(value).trim();
    if (text) params.set(key, text);
  }
  // Includes the "?" so an empty query yields a bare path. A trailing "?" is
  // a different string to caches, logs and ETag comparisons, for no filter.
  const serialised = params.toString();
  return serialised ? `?${serialised}` : '';
};

export const api = {
  // Auth
  // Adding a user is an admin act: the route sits under /api/admin, so the
  // interceptor above attaches the session token. It used to be the public
  // /api/auth/register, which let anyone claim an address before its owner did.
  register: (user_name: string, email: string, password: string) =>
    axios.post<AdminUser>(`${ADMIN}/users`, { user_name, email, password }).then(res => res.data),
  // Changing your own password. current_password is proof the session holder
  // knows the password being replaced -- the backend verifies it there rather
  // than here, so a stolen admin tab cannot rotate the password on its own.
  /**
   * Change the password -- and hand back the token that replaces the one it
   * just revoked.
   *
   * Bumping `token_version` is HOW a password change locks out whoever had
   * the old password, so it necessarily kills this tab's token too; the
   * backend re-issues one at the new version (carrying `amr` and
   * `auth_time`) precisely so the tab that made the change stays signed in.
   * Typed, because that token went unsaved for want of anything in the
   * signature saying it was there to save.
   */
  resetPassword: (email: string, current_password: string, new_password: string) =>
    axios
      .post<{ status: string; message: string; token: string }>(
        `${API_ORIGIN}/api/auth/reset-password`,
        { email, current_password, new_password },
      )
      .then(res => res.data),
  // Email-code sign-in
  requestCode: (email: string) =>
    axios.post<{ status: string; message: string }>(`${API_ORIGIN}/api/auth/request-code`, { email }).then(res => res.data),
  verifyCode: (email: string, code: string) =>
    axios.post<AdminUser>(`${API_ORIGIN}/api/auth/verify-code`, { email, code }).then(res => res.data),
  /**
   * Sign out properly: revoke the session on the server, then drop it here.
   *
   * `auth.logout()` on its own only clears localStorage, so the token stayed
   * valid for the rest of its 12 hours and anyone who had lifted it kept
   * admin access (audit 2026-11-07, A1). The backend route exists for exactly
   * this reason — its docstring was written when the phone app had the same
   * bug — and the panel simply never called it.
   *
   * The local teardown runs in `finally`: a failed revoke must not strand the
   * admin signed in on this machine. The server-side session then lives out
   * its 12 hours, which is the old behaviour, not a new failure.
   *
   * Deliberately NOT wired into the 401 interceptor below, which keeps
   * calling `auth.logout()`: revoking with a token the server has already
   * refused would fire a pointless request, and a 401 on that request would
   * re-enter the interceptor.
   */
  signOut: async () => {
    try {
      // An explicit timeout, because axios waits forever by default. The
      // `finally` below only runs once this settles, so a connection that is
      // accepted and then never answered -- a stalled worker, a captive
      // portal -- would otherwise leave Log out doing visibly nothing, with
      // no way out. Five seconds is far more than a token-version bump needs,
      // and on timeout the catch runs and the local teardown still happens.
      await axios.post(`${API_ORIGIN}/api/auth/logout`, {}, { timeout: 5000 });
    } catch {
      // Already expired, revoked, or the network is down — signing out of
      // this browser is still the right outcome.
    } finally {
      auth.logout();
    }
  },
  /**
   * Moving the login address takes both mailboxes, never the session alone:
   * start mails a code to the CURRENT address, verifying it mails a second
   * code to the NEW one, and confirming that switches the address. Every call
   * names the same `new_email`, because the backend binds each code to it.
   *
   * Confirming ends every session of the account, this tab's included, and
   * hands back NO token -- unlike the password change beside it, there is
   * nothing to save. The admin signs in again at the new address.
   *
   * A timeout on each, because the dialog will not close while one is in
   * flight; 30 s covers the backend's own 15 s wait on the mail provider.
   */
  startLoginEmailChange: (new_email: string) =>
    axios.post<LoginEmailCodeSent>(`${ADMIN}/login-email/start`, { new_email }, { timeout: 30000 }).then(res => res.data),
  verifyLoginEmailCurrent: (new_email: string, code: string) =>
    axios.post<LoginEmailCodeSent>(`${ADMIN}/login-email/verify-current`, { new_email, code }, { timeout: 30000 }).then(res => res.data),
  confirmLoginEmailChange: (new_email: string, code: string) =>
    axios.post<{ status: 'ok'; email: string; signed_out: true }>(`${ADMIN}/login-email/confirm`, { new_email, code }, { timeout: 30000 }).then(res => res.data),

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
  getCoins: (params: PageQuery) => axios
    .get<Omit<CoinsResponse, keyof CoinTotals> & Partial<CoinTotals>>(`${ADMIN}/coins`, { params })
    .then(({ data }): CoinsResponse => ({
      // A server from before pages sends every wallet and none of these.
      total: data.coins.length,
      in_wallets: data.coins.reduce((sum, r) => sum + r.coins, 0),
      tampered: data.coins.filter(r => !r.verified).length,
      ...data,
    })),

  // Who we are, and what our role lets us do. Asked once on load so the
  // panel can leave out the controls the server would answer with 403 --
  // which it does on every request regardless. This is for the buttons, not
  // for security.
  adminMe: () => axios.get<AdminMe>(`${ADMIN}/me`).then(res => res.data),

  // Users
  getUsers: (params: PageQuery & { status: string }) =>
    axios.get<AdminUserPage | AdminUser[]>(`${ADMIN}/users`, { params })
      // A server from before pages sends a plain list of every account.
      .then(({ data }) => (Array.isArray(data) ? { users: data, total: data.length } : data)),
  updateUserStatus: (id: number, status: string) =>
    axios.put<AdminUser>(`${ADMIN}/users/${id}/status`, { status }).then(res => res.data),
  updateUserRole: (id: number, role: string) =>
    axios.put<AdminUser>(`${ADMIN}/users/${id}/role`, { role }).then(res => res.data),
  // The Admin's panel role, which is a different thing from `role` above.
  // The rules are the server's and only the server's: it refuses an unknown
  // role, an account that is not an Admin, your own row, and any change that
  // would leave no Super Admin -- that last one needs the rows locked while
  // it counts, which no caller can do. The updated row comes back, so the
  // list can show what was actually stored rather than what was asked for.
  setAdminRole: (id: number, admin_role: string) =>
    axios.put<AdminUser>(`${ADMIN}/users/${id}/admin-role`, { admin_role }).then(res => res.data),
  // Support's correction after a request in Help; the answer carries no date.
  correctUserDob: (id: number, dob: string) =>
    axios.put<AdminUser>(`${ADMIN}/users/${id}/dob`, { dob }).then(res => res.data),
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
  // Traveller (visit) photos of a spot, newest first, on any spot status.
  getVisitPhotos: (placeId: number) =>
    axios.get<VisitPhoto[]>(`${ADMIN}/places/${placeId}/photos`).then(res => res.data),
  deleteVisitPhoto: (placeId: number, photoId: number) =>
    axios.delete<{ status: string; id: number }>(`${ADMIN}/places/${placeId}/photos/${photoId}`)
      .then(res => res.data),
  // The photo review queue: held by the safety check, or reported.
  getPhotoReview: () =>
    axios.get<PhotoReviewItem[]>(`${ADMIN}/photo-review`).then(res => res.data),
  approveReviewedPhoto: (photoId: number) =>
    axios.post<{ status: string; id: number }>(`${ADMIN}/photo-review/${photoId}/approve`)
      .then(res => res.data),
  getPhotoReports: (needsReply: boolean, page: number) =>
    axios.get<PhotoReportList>(`${ADMIN}/photo-reports`, { params: { needs_reply: needsReply, page } })
      .then(res => res.data),
  settlePhotoReport: (reportId: number) =>
    axios.post<{ status: string; id: number }>(`${ADMIN}/photo-reports/${reportId}/settle`)
      .then(res => res.data),
  replyToPhotoReport: (reportId: number, text: string) =>
    axios.post<{ status: string; id: number }>(`${ADMIN}/photo-reports/${reportId}/reply`, { text })
      .then(res => res.data),
  rejectReviewedPhoto: (photoId: number) =>
    axios.post<{ status: string; id: number }>(`${ADMIN}/photo-review/${photoId}/reject`)
      .then(res => res.data),
  // Trailheads and their hiking routes. None of these ever moves the place's
  // own coordinates: check-in stays at the spot.
  getTrailheads: (placeId: number) =>
    axios.get<Trailhead[]>(`${ADMIN}/places/${placeId}/trailheads`).then(res => res.data),
  createTrailhead: (placeId: number, data: TrailheadPayload) =>
    axios.post<Trailhead>(`${ADMIN}/places/${placeId}/trailheads`, data).then(res => res.data),
  // Partial on purpose: the backend writes exactly the fields sent.
  updateTrailhead: (id: number, data: Partial<TrailheadPayload>) =>
    axios.put<Trailhead>(`${ADMIN}/trailheads/${id}`, data).then(res => res.data),
  deleteTrailhead: (id: number) => axios.delete(`${ADMIN}/trailheads/${id}`).then(res => res.data),
  createRoute: (trailheadId: number, data: RoutePayload) =>
    axios.post<HikingRoute>(`${ADMIN}/trailheads/${trailheadId}/routes`, data).then(res => res.data),
  updateRoute: (id: number, data: Partial<RoutePayload>) =>
    axios.put<HikingRoute>(`${ADMIN}/routes/${id}`, data).then(res => res.data),
  deleteRoute: (id: number) => axios.delete(`${ADMIN}/routes/${id}`).then(res => res.data),
  // Both previews are stateless: nothing is saved until createRoute.
  previewRoute: (data: { points: TrailPoint[]; terrain: RouteTerrain }) =>
    axios.post<RouteSummary>(`${ADMIN}/routes/preview`, data).then(res => res.data),
  previewOsmRoute: (trailheadId: number) =>
    axios.post<OsmPreview>(`${ADMIN}/trailheads/${trailheadId}/routes/osm-preview`).then(res => res.data),
  // Admin-only, uncached — the panel edits categories and must see them fresh.
  getCategories: () => axios.get<Category[]>(`${ADMIN}/categories`).then(res => res.data),
  createCategory: (data: { name: string; icon_name?: string; default_spending_minutes?: number; points?: number; large_area?: boolean }) =>
    axios.post<Category>(`${ADMIN}/categories`, data).then(res => res.data),
  updateCategory: (id: number, data: { name?: string; icon_name?: string; default_spending_minutes?: number; points?: number; large_area?: boolean }) =>
    axios.put<Category>(`${ADMIN}/categories/${id}`, data).then(res => res.data),
  deleteCategory: (id: number) =>
    axios.delete<{ status: string; unlinked_places: number }>(`${ADMIN}/categories/${id}`).then(res => res.data),

  // Support conversations. The list is one page of summaries and carries no
  // messages at all; a conversation's messages arrive from supportThread()
  // when that conversation is opened.
  supportThreads: (query: SupportQuery = {}) =>
    axios.get<SupportListResponse>(`${ADMIN}/support${queryString(query)}`).then(res => res.data),
  // The traveller's address is a path segment here, so it has to be encoded:
  // a "+" or "#" in a local part would otherwise change which route is hit.
  supportThread: (email: string) =>
    axios.get<SupportThreadDetail>(`${ADMIN}/support/${encodeURIComponent(email)}`).then(res => res.data),
  // Resolve/reopen and assign. `assignee_email` is an Active Admin's address
  // (validated server-side), not the traveller's; null unassigns.
  updateSupportThread: (
    email: string,
    patch: Partial<Pick<SupportThreadRecord, 'status' | 'assignee_email'>>,
  ) =>
    axios
      // The server wraps the record in `{thread}`, exactly as the detail GET
      // does, so the two responses stay one shape; unwrapped here so callers
      // hold a record either way.
      .patch<{ thread: SupportThreadRecord }>(`${ADMIN}/support/${encodeURIComponent(email)}`, patch)
      .then(res => res.data.thread),
  supportReply: (email: string, text: string) =>
    axios.post<{ status: string }>(`${ADMIN}/support/reply`, { email, text }).then(res => res.data),

  // Closed-test feedback sent from the app's feedback form. Filtering, sorting
  // and paging are the server's job -- the panel holds one page. The query is
  // optional so the page can keep calling feedback() until it is rebuilt.
  feedback: (query: FeedbackQuery = {}) =>
    axios.get<FeedbackResponse>(`${ADMIN}/feedback${queryString(query)}`).then(res => res.data),
  feedbackDetail: (id: number) =>
    axios.get<FeedbackDetail>(`${ADMIN}/feedback/${id}`).then(res => res.data),
  updateFeedback: (
    id: number,
    patch: Partial<Pick<FeedbackItem,
      'status' | 'fixed_in' | 'admin_note' | 'priority' | 'severity' | 'assignee_email' | 'resolution'>>,
  ) =>
    axios.patch<{ item: FeedbackItem }>(`${ADMIN}/feedback/${id}`, patch).then(res => res.data.item),
  // One patch across many ids; the server caps how many. Returns how many rows
  // it actually changed, which can be fewer than ids.length.
  bulkFeedback: (
    ids: number[],
    patch: Partial<Pick<FeedbackItem, 'status' | 'priority' | 'assignee_email'>>,
  ) =>
    axios.post<{ updated: number }>(`${ADMIN}/feedback/bulk`, { ids, patch }).then(res => res.data),
  feedbackAssignees: () =>
    axios.get<FeedbackAssignee[]>(`${ADMIN}/feedback/assignees`).then(res => res.data),
  // Builds the URL; it is NOT usable as a plain <a href>. An href carries no
  // Authorization header, and AccessGuard rejects /api/admin/* without one, so
  // a link would simply 401. The caller fetches this URL through axios (which
  // the request interceptor does attach the token to) and saves the blob. A
  // token in the query string was the alternative and was rejected: it would
  // put a 30-day admin credential into browser history, access logs and
  // Referer headers.
  feedbackExportUrl: (query: FeedbackQuery = {}) =>
    `${ADMIN}/feedback/export.csv${queryString(query)}`,
  /**
   * The export as a Blob, with the Bearer token attached by the interceptor.
   * Paging is dropped deliberately: an export is the whole match, not the page
   * you happen to be looking at.
   */
  feedbackExportBlob: (query: FeedbackQuery = {}) =>
    axios
      .get(api.feedbackExportUrl({ ...query, page: undefined, page_size: undefined }),
           { responseType: 'blob' })
      .then(res => res.data as Blob),

  // Notices pushed into the app's notification centre. Unlike a match or a
  // message these are pinned: they survive being viewed and only leave when
  // the traveller clears their notifications.
  sendNotice: (title: string, body: string, email?: string) =>
    axios.post<{ status: string; recipients: number }>(
      `${ADMIN}/notices`, { title, body, email: email ?? '' }
    ).then(res => res.data),

  // Safety queue. Evidence words come only from viewEvidence(): a POST with a
  // written reason, recorded in the audit log -- never a GET a browser could
  // prefetch or cache.
  safetyReports: (query: SafetyQuery = {}) =>
    axios.get<SafetyReportList>(`${ADMIN}/safety/reports${queryString(query)}`).then(res => res.data),
  safetyReport: (id: number) =>
    axios.get<SafetyReportDetail>(`${ADMIN}/safety/reports/${id}`).then(res => res.data),
  updateSafetyReport: (id: number, patch: { status?: SafetyStatus; assigned_to?: string; resolution?: string }) =>
    axios.patch<{ report: SafetyReport }>(`${ADMIN}/safety/reports/${id}`, patch).then(res => res.data.report),
  viewEvidence: (reportId: number, reason: string) =>
    axios.post<{ items: SafetyEvidenceItem[] }>(`${ADMIN}/safety/evidence/${reportId}/view`, { reason })
      .then(res => res.data.items),
  moderationActions: (query: { subject?: string; live?: string; page?: number; page_size?: number } = {}) =>
    axios.get<Paged<ModerationAction>>(`${ADMIN}/safety/actions${queryString(query)}`).then(res => res.data),
  issueAction: (body: IssueActionBody) =>
    axios.post<{ action: ModerationAction }>(`${ADMIN}/safety/actions`, body).then(res => res.data.action),
  revokeAction: (id: number, reason: string) =>
    axios.post<{ action: ModerationAction }>(`${ADMIN}/safety/actions/${id}/revoke`, { reason })
      .then(res => res.data.action),
  appeals: (query: { status?: string; page?: number; page_size?: number } = {}) =>
    axios.get<Paged<ModerationAppeal>>(`${ADMIN}/safety/appeals${queryString(query)}`).then(res => res.data),
  decideAppeal: (id: number, body: { status: 'Upheld' | 'Overturned'; decision_note: string }) =>
    axios.patch<{ status: string; same_admin: boolean }>(`${ADMIN}/safety/appeals/${id}`, body)
      .then(res => res.data),

  // Uploads
  uploadImage: (file: File) => {
    const formData = new FormData();
    formData.append('file', file);
    return axios.post<{ url: string }>(`${ADMIN}/upload`, formData).then(res => res.data);
  },
};

/**
 * `errorMessage` for a request made with `responseType: 'blob'`.
 *
 * A blob request gets a Blob back on failure too, so the server's `{detail}`
 * envelope is inside it and `errorMessage` alone would only ever say
 * "Request failed with status code 400".
 */
export const blobErrorMessage = async (err: unknown, fallback: string) => {
  const body = axios.isAxiosError(err) ? err.response?.data : null;
  if (body instanceof Blob) {
    try {
      const detail = JSON.parse(await body.text())?.detail;
      if (typeof detail === 'string') return detail;
    } catch { /* not the JSON error envelope — fall back to the usual read */ }
  }
  return errorMessage(err, fallback);
};

/** A login-email step that mailed a code: `stage` says which mailbox it went to. */
export interface LoginEmailCodeSent {
  status: 'code_sent';
  stage: 'current' | 'new';
  new_email: string;
  expires_in_minutes: number;
}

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
