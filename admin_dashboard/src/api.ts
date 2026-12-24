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
  /**
   * The message's own id.
   *
   * Here so a transcript can key its rows by it. The by-address route has
   * always sent one; this type's silence left the page keying by array index,
   * which is only stable while messages are appended -- and a conversation
   * past SUPPORT_MESSAGE_MAX slides its window, so index 0 becomes a
   * different message and a tile keyed by position would go on showing the
   * picture it had already fetched for the old one.
   */
  id: number;
  sender: 'user' | 'support';
  /** The name one of ours went out under; null on a traveller's. */
  sender_name: string | null;
  text: string;
  created_at: string;
  /**
   * What came attached, which the server has always sent.
   *
   * Required rather than optional: `_admin_file` fills this array on every
   * message of this route's answer (main.py:8745), so an absent value is not
   * a thing the server can mean. Optional would have let a transcript skip
   * the strip without saying so -- which is precisely what happened while
   * the field was missing from this type altogether.
   */
  files: CaseFileMeta[];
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
  /**
   * Which kind of conversation this row is, and the only honest way to read
   * the five fields under it.
   *
   * A general thread and a case conversation are not the same record. The
   * first is a traveller's messages with no conversation_id, keyed by their
   * address and decorated by a lazy support_threads row; the second is a
   * support_conversations row about one case. The server returns both from
   * one query, so every field below is null on a general row -- and on a
   * case row `case_id`, `case_ref` and `category_label` can be null too: a
   * conversation's case_id is nullable, a report filed before cases had
   * references carries no reference, and a report whose reason was never
   * recorded resolves to no category.
   *
   * One shape with nullable fields, not a union discriminated on `kind`,
   * because the narrowing a union would buy is only partial: `conversation_id`
   * and `party` are the two fields a case row is guaranteed to carry, so the
   * other three would stay nullable inside the case member and the union
   * would have bought a cast at every call site for very little.
   *
   * This one is **required** while the five below are optional: it is the
   * discriminant, so a row without it is a row no page can place. The other
   * five are only ever meaningful on a case row, which `kind` is what says.
   */
  kind: 'general' | 'case';
  /** How the case routes address this conversation. Null on a general
   *  thread, which is addressed by `email` instead -- so a page showing
   *  both kinds cannot key its rows by address alone; see
   *  `SupportQuery.kind`. */
  conversation_id?: number | null;
  /** Which side of the case is talking: the reporter, or the photo's owner.
   *  Null on a general thread, never on a case row. */
  party?: CaseParty | null;
  /** The case the conversation is about, for the link into the Moderation
   *  Centre. Null on a general thread, and null on a case conversation whose
   *  case is gone. */
  case_id?: number | null;
  /** That case's reference, GY-XXXXXX. Null on a general thread and on a
   *  report filed before cases had references -- render `case_id` as
   *  `#<id>` there, as the server's own `label` does. */
  case_ref?: string | null;
  /** The category the report was filed under, as admins have it now, falling
   *  back to the key if the category is gone. Null on a general thread. */
  category_label?: string | null;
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
  /**
   * The account's internal notes that belong to no case and no
   * conversation. The route has always sent these; this type simply did
   * not say so, which left the Support page reading them through a local
   * widening cast. Empty when the account is gone, since the server has no
   * id to look them up by.
   */
  notes: CaseNote[];
}

/**
 * What the admin bell shows.
 *
 * Every group is optional, and an ABSENT group is the server saying this
 * admin's role could not open the page behind it -- `admin_roles._RULES`
 * grants whole areas, so a Moderator sent to /api/admin/stats collects a
 * 403 and a row promising it would be a row that cannot be clicked. Absent
 * is not zero: zero is a measurement, "you may not ask" is not one, and a
 * bell must never let the two look the same.
 *
 * `since_seen` is likewise optional WITHIN a group: it is missing until this
 * admin has opened the bell at least once, because with no mark the honest
 * answer is that we cannot say -- not zero, and certainly not the whole
 * history announced as news.
 */
export interface AdminAttention {
  /**
   * The one number on the bell: work waiting.
   *
   * Things that clear when an admin does something, never merely by looking
   * at them -- so it does not empty because somebody glanced. Travellers are
   * deliberately outside it: a signup is not a task, and a dot that always
   * shows a number because the app is growing says nothing at all.
   */
  dot: number;
  cases?: { new: number; urgent: number; total: number; since_seen?: number };
  /** Conversations with a traveller waiting for a reply. No `since_seen` on
   *  purpose: unread already means nobody has answered them, and it clears
   *  on the reply rather than on a glance. */
  support?: { unread: number };
  photos?: { waiting: number; since_seen?: number };
  /** Reports about people (the Safety page), not photo cases. Open ones only:
   *  "Under review" is somebody's already. */
  reports?: { open: number; since_seen?: number };
  /** Appeals nobody has decided yet. */
  appeals?: { open: number; since_seen?: number };
  feedback?: { new: number; since_seen?: number };
  deletions?: { pending: number; since_seen?: number };
  /** Only ever a delta: there is no backlog of people having joined. Empty
   *  until the bell has been opened once. */
  travellers?: { since_seen?: number };
  /** When this admin last opened the bell. Shown, never computed from --
   *  the server counts by row id, because the tables behind these figures
   *  disagree about whether a timestamp is local or UTC. */
  seen_at: string | null;
}

export type InboxKind = 'message' | 'case' | 'report' | 'appeal' | 'photo';
export type InboxView = 'todo' | 'mine' | 'messages' | 'reports' | 'photos';

/** One piece of work, whichever table it lives in. */
export interface InboxItem {
  kind: InboxKind;
  id: number;
  title: string;
  /** The latest words, the reason, or where it came from, by kind. */
  line: string;
  status: string;
  /** With its zone. When the wait began, or the last change once in hand. */
  since: string | null;
  urgent: boolean;
  /** Somebody is owed an answer or a decision. False once it is in hand. */
  waiting: boolean;
  assignee_email: string | null;
  unread?: number;
  /** Cases: the reference a traveller would quote. */
  ref?: string;
  /** Messages: the address the thread is kept under. */
  email?: string;
  appeal?: ModerationAppeal;
  photo?: PhotoReviewItem;
}

export interface InboxPage {
  items: InboxItem[];
  total: number;
  page: number;
  page_size: number;
  /** The whole To do count, whatever is being shown. The bell's is the same. */
  todo: number;
}

export interface InboxQuery {
  view: InboxView;
  state?: 'open' | 'done';
  kind?: InboxKind;
  q?: string;
  page?: number;
}

/** An answer kept ready. `{name}` is filled in before it is sent. */
export interface SavedReply { id: number; title: string; text: string; sort_order: number }

/** Every filter the thread list understands; all of them optional. */
export interface SupportQuery {
  page?: number;
  page_size?: number;
  status?: string;
  assignee?: string;
  /**
   * general, case or all; anything else is a 400.
   *
   * The server's default is **general**, and it stays that way for older
   * clients: the inbox from before cases keyed its rows by the traveller's
   * address and opened them by address, so a case row -- addressed by
   * conversation id, and whose detail carries no address at all -- was a row
   * that page could not open.
   *
   * The Support page now asks for `all` deliberately, because it can key a
   * row by conversation id and open either kind; see KIND_DEFAULT in
   * pages/Support.tsx for the whole argument. `waiting` and `counts` are
   * counted over whatever scope was asked for, on purpose, so the header's
   * numbers and the list always agree about which conversations are being
   * counted -- which also means a zero under a narrowed scope is not a
   * claim that nobody has asked anything.
   */
  kind?: 'general' | 'case' | 'all';
  /** One case's reference; upper-cased server-side. It implies
   *  `kind: 'all'`, because narrowing to one case's conversations and then
   *  keeping only general threads is empty by construction -- so the server
   *  widens the scope rather than answer with nothing. */
  case_ref?: string;
  /** Free text over the traveller's address and username, plus a case
   *  reference as an exact match. */
  q?: string;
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

/**
 * A case conversation's own record, as the Support inbox opens it.
 *
 * The first six fields are the row the Moderation Centre shows -- one server
 * helper builds both -- which is why this is `CaseConversation` minus its
 * messages (they arrive beside it, see below) rather than a second
 * declaration of the same fields that could drift from it. The case types it
 * leans on are declared further down this file.
 *
 * What the inbox adds is who the conversation is with, and there the server
 * is careful: a case names a traveller by account id and username, so this
 * carries `user_id` and `user_name` and **never their address** -- unlike the
 * general thread sitting beside it in the same list, where the address is the
 * key and replying to it is the point.
 */
export interface SupportConversationRecord extends Omit<CaseConversation, 'messages'> {
  /** The reporter's conversation or the photo owner's. They are separate
   *  rows so that neither traveller can ever see the other's words. */
  party: CaseParty;
  /** The account the conversation belongs to. Not nullable: the column is
   *  NOT NULL and cascades, so a conversation without an account is a
   *  conversation that no longer exists. */
  user_id: number;
  /** Their username, or null for an account named by an address (older ones
   *  were, and no admin surface shows a traveller's address). */
  user_name: string | null;
  /** The account's status, or null when there is no account row left to ask.
   *  Worth rendering: a traveller who has just been suspended cannot read
   *  the reply an admin is typing to them. */
  user_status: string | null;
}

/**
 * The case a conversation is about, as this detail carries it.
 *
 * Ten fields of `CaseRecord`, and deliberately not `CaseRecord` itself: the
 * inbox is sent no description, no traveller-facing status wording, no
 * timestamps, no outcome and nothing about duplicates, because it renders a
 * header that links into the Moderation Centre instead of being the Centre.
 * Written as a Pick of that type so the two can never disagree about what a
 * `status` or a `priority` may say, and so a page that reaches for a field
 * this response was never sent is a build error rather than a blank line.
 *
 * `sensitive` is here because the inbox now draws the evidence a traveller
 * sent, and a tile reported as explicit has to say so before it is fetched.
 * It cannot be worked out on this side: the only other field that comes
 * close is `category_label`, which an admin may rename on Moderation setup,
 * while the server's own test is the raw reason key.
 */
export type SupportConversationCase = Pick<CaseRecord,
  'id' | 'case_ref' | 'label' | 'category_label' | 'status' | 'solved'
  | 'priority' | 'assignee_email' | 'place_name' | 'sensitive'>;

/** One case conversation as the inbox opens it. */
export interface SupportConversationDetail {
  conversation: SupportConversationRecord;
  /** Null when there is no case to show: a conversation's `case_id` is
   *  nullable, and the report it names can have been deleted under it. */
  case: SupportConversationCase | null;
  /** The last stretch of the conversation, oldest first -- the server caps
   *  how much history it sends, exactly as the Centre's copy does. */
  messages: CaseMessage[];
  /** Internal notes, never shown to a traveller: the case's when the
   *  conversation has a case, so the Centre and the inbox show one set
   *  between them, and the conversation's own when it has none. */
  notes: CaseNote[];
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
  /** The group chat it is about, or that it was said in. Absent from a server
   *  that has no groups yet. */
  group_id?: number | null;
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
  /** Null when it is not about a group; absent from a server without groups. */
  group?: SafetyGroup | null;
}

/** A reported group as it is now, not as it was reported. Once it is `erased`
 *  nothing else is known of it, and the rest is null. Otherwise a null name
 *  means that the name and photo are kept from this admin's role. */
export interface SafetyGroup {
  name: string | null;
  photo_url: string | null;
  people: number | null;
  closed: boolean | null;
  erased: boolean;
}

/** What a moderator can do to a reported group: the last word of each route. */
export type GroupAction = 'reset-name' | 'reset-photo' | 'close';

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

// ── Cases: the Moderation Centre ─────────────────────────────────────────────
// A case is a photo report an admin works (main.py, "Admin: the Moderation
// Centre"). The split above still holds -- a report is an allegation, only a
// ModerationAction restricts anyone -- and a case is the record of handling
// one. Every route behind these types is an admin's: they carry account ids
// and usernames, and never a traveller's address.
//
// Nothing here happens by itself. A field changes because an admin changed
// it, every change is a line on the case's timeline, and anything a traveller
// is told is a support message an admin sent.

export const CASE_STATUSES = ['New', 'Under Review', 'Awaiting More Information',
  'Action Required', 'Resolved', 'Rejected', 'Closed'] as const;
export type CaseStatus = (typeof CASE_STATUSES)[number];
/**
 * The three statuses that end a case.
 *
 * A row's own `solved` is the server's answer to the same question, computed
 * through the same list, so a row never needs checking against this one; it
 * is here for the filters, which have to offer the open statuses apart from
 * the closed ones.
 */
export const CASE_SOLVED = ['Resolved', 'Rejected', 'Closed'] as const satisfies readonly CaseStatus[];
export const CASE_PRIORITIES = ['Low', 'Normal', 'High', 'Urgent'] as const;
export type CasePriority = (typeof CASE_PRIORITIES)[number];
/** Who a case's two conversations belong to. They never see each other's. */
export type CaseParty = 'reporter' | 'owner';

/**
 * What a photo action leaves the photo in, mirroring the server's own mapping
 * rather than a list of action names, so a button can say what it will do
 * before it is pressed. `remove` is the odd one: it deletes the photo for
 * good, so "removed" is a value no row ever comes back holding.
 */
export const CASE_PHOTO_ACTIONS = {
  keep: 'approved', hide: 'hidden', restore: 'approved', remove: 'removed',
} as const;
export type CasePhotoAction = keyof typeof CASE_PHOTO_ACTIONS;

/**
 * The four actions a case can take against the photo's owner.
 *
 * A subset of ActionKind, and checked as one: an action issued from a case is
 * an ordinary ModerationAction and shows up on the Safety page beside the
 * ones issued there. Nothing weaker than a warning belongs here, and nothing
 * about Nearby does -- a photo case is no evidence about someone's conduct on
 * a mesh.
 */
export const CASE_ACCOUNT_KINDS = ['warning', 'photos_restricted', 'connect_restricted',
  'suspended'] as const satisfies readonly ActionKind[];
export type CaseAccountKind = (typeof CASE_ACCOUNT_KINDS)[number];

/**
 * A moderation action as a case shows it: everything but the address.
 *
 * `subject_email` is popped from the response on purpose (main.py's
 * `_case_action_item`). A case names the people in it by account id and
 * username, because an admin reading a photo report has no business learning
 * either traveller's address -- and the Safety page, where an address is the
 * subject of the work, still carries it. Expressed as an Omit so a page that
 * reaches for the field is a build error rather than a blank column: the
 * privacy rule then lives in the type system and not only in this comment.
 */
export type CaseAction = Omit<ModerationAction, 'subject_email'>;

/**
 * One row of the case list.
 *
 * `label` is what the timeline, the audit log and every message about this
 * case call it, so a row and its history read alike. `evidence` and `unread`
 * are counts the list joins in, not the files or messages themselves: those
 * arrive with `caseDetail()` for the case actually opened.
 *
 * `status` is the admin's word for where the case stands, straight off
 * CASE_STATUSES. The list deliberately does not carry the traveller's
 * wording -- see `CaseRecord.status_label`.
 */
export interface CaseRow {
  id: number;
  /** GY-XXXXXX, or null on a report filed before cases had references. */
  case_ref: string | null;
  /** The reference, or `#<id>` when there is none. */
  label: string;
  /** The category key the report was filed under; a key is never renamed. */
  reason: string;
  /** That category's label as admins have it now, or the key if it is gone. */
  category_label: string;
  status: CaseStatus;
  solved: boolean;
  priority: CasePriority;
  /** An admin's address -- who is handling this -- or null while nobody is. */
  assignee_email: string | null;
  created_at: string;
  updated_at: string;
  /** Copied onto the report when it was filed, so it outlives the spot. */
  place_name: string | null;
  /** The reported photo; null once it was removed, or if the report predates
   *  the photo going. The report itself is a record and survives either. */
  image_url: string | null;
  reporter_id: number;
  /** Their username, or null for an account named by an address: older
   *  accounts were, and no admin surface shows a traveller's address. */
  reporter_name: string | null;
  /** Whose photo it was, through the same COALESCE the filters use: the
   *  admin-only column, falling back to the photo's uploader. */
  owner_id: number | null;
  owner_name: string | null;
  /** Files the reporter sent with the report, nothing an admin attached. */
  evidence: number;
  /** Messages from either traveller that no admin has opened yet. */
  unread: number;
}

export interface CaseListResponse {
  cases: CaseRow[];
  /** Cases matching the filters, not rows in `cases` -- that is one page. */
  total: number;
  page: number;
  page_size: number;
  /** Cases per status across the whole table, not this page, so the status
   *  buttons keep their numbers while an admin pages through a filter. Every
   *  status is present, zero included. */
  counts: Record<CaseStatus, number>;
}

/** Every filter the case list understands; all of them optional. */
export interface CaseQuery {
  /** One of CASE_STATUSES, or "open" for every case that is not solved. */
  status?: CaseStatus | 'open';
  priority?: CasePriority;
  /** A category key, never its label. */
  category?: string;
  /** An admin's address. */
  assignee?: string;
  /** Left `undefined` rather than `false` when off: `false` serialises to
   *  "false", which the server does read as off, but sending a filter to say
   *  it is not filtering is noise in the URL and in the logs. */
  unassigned?: boolean;
  /** Assigned to whoever is signed in -- resolved server-side from the token,
   *  so the panel never has to put an address in the query string. */
  mine?: boolean;
  /** YYYY-MM-DD, inclusive at both ends; anything else is a 400. */
  date_from?: string;
  date_to?: string;
  /** A case reference, `#<id>`, an account id, or words in the spot's name or
   *  either traveller's username. */
  q?: string;
  /** No page size: the server's CASE_PAGE_SIZE is the only page there is. */
  page?: number;
}

/**
 * The case itself, as the detail response carries it.
 *
 * Everything the list row has, plus the reporter's own words, how it ended,
 * and what it is a duplicate of.
 */
export interface CaseRecord {
  id: number;
  case_ref: string | null;
  label: string;
  reason: string;
  category_label: string;
  /** What the reporter wrote; null on a report from an app build that sent
   *  the reason alone. */
  description: string | null;
  status: CaseStatus;
  /**
   * The traveller's wording for the same status, and theirs alone.
   *
   * It is lossy by design: "Action Required" and "Under Review" both read as
   * "Under review" (an admin having to act is, to the reporter, still being
   * looked at), and "Rejected" reads as "Reviewed - no action taken". The
   * Centre shows `status`. Nothing admin-facing may show this instead, or two
   * genuinely different queues would render as one.
   */
  status_label: string;
  solved: boolean;
  priority: CasePriority;
  assignee_email: string | null;
  created_at: string;
  updated_at: string;
  solved_at: string | null;
  /** What became of the photo: "kept", "removed" or "replaced", once that was
   *  decided. Null while it is still open. */
  outcome: string | null;
  place_name: string | null;
  /** The reasons whose evidence the panel blurs until an admin clicks it.
   *  An admin should choose to look at a photo reported as explicit. */
  sensitive: boolean;
  duplicate_of: CaseBrief | null;
}

/** The reported photo. Null on the case once the photo is gone. */
export interface CasePhoto {
  id: number;
  image_url: string | null;
  /**
   * The raw `visit_photos` column: null, "approved", "pending" or "hidden".
   * It is what the safety check and the photo actions write, and it is the
   * wrong thing to render -- "pending" means two different stories (the
   * model was unsure, or reports are holding it) and null means nothing at
   * all was ever recorded.
   */
  moderation_status: string | null;
  /** The column collapsed to what the panel actually shows. An unrecognised
   *  column value passes straight through, so render a fallback rather than
   *  assume these three are all a future server can send. */
  state: 'visible' | 'held' | 'hidden';
  created_at: string;
}

/** The spot the photo was taken at, if it still exists. */
export interface CasePlace {
  id: number;
  name: string;
  status: string;
}

/**
 * Who reported, with the only history worth judging a report by: how many
 * they have filed and how many were upheld. A reporter with ten reports and
 * none upheld is a different proposition from one with their first.
 */
export interface CaseReporter {
  id: number;
  /** Their username, or null for an account named by an address. */
  name: string | null;
  status: string;
  reports_made: number;
  /** The photo went, or an admin resolved the case. A report from before
   *  cases counts only if its photo went. */
  reports_upheld: number;
}

/** Whose photo it is, and what has already been decided about them. */
export interface CaseOwner {
  id: number;
  name: string | null;
  status: string;
  photos: number;
  /** Cases about this owner's photos, this one excluded. */
  past_cases: number;
  /** The restrictions on them that are still in force. */
  actions: CaseAction[];
}

/**
 * A file as it is listed: metadata only.
 *
 * `ref` is the only name a file has outside the database, and the bytes come
 * from `supportFileBlob(ref)` -- there is no URL that renders one. A file's
 * bytes are deleted a week after its case is solved, and the row stays with
 * `deleted` set so the timeline can still say a file was there; asking for
 * those bytes is a 410, not a 404.
 */
export interface CaseFileMeta {
  ref: string;
  uploader: 'traveller' | 'admin';
  content_type: string | null;
  bytes: number;
  width: number | null;
  height: number | null;
  created_at: string;
  deleted: boolean;
}

/**
 * One message in a case conversation, as an admin sees it.
 *
 * Richer than the app's `SupportMessage` in the two ways that matter to
 * admins: `author_email` is which of us wrote it, which the app is never
 * told, and `kind` tells an admin's words apart from a status line the
 * server posted when the case moved on.
 */
export interface CaseMessage {
  id: number;
  sender: 'user' | 'support';
  /** The sender name it went out under; null on a traveller's own message,
   *  and on a support message from before sender names, which reads as the
   *  default. */
  identity: string | null;
  /** That name resolved for display, falling back to "GoYo Chat Support". */
  sender_name: string | null;
  /** The admin who wrote it. Internal: the app is never sent this. */
  author_email: string | null;
  kind: 'text' | 'status';
  text: string;
  created_at: string;
  /** Read by the other side. On a traveller's message, that an admin has
   *  opened the conversation -- which is what the list's `unread` counts. */
  read: boolean;
  files: CaseFileMeta[];
}

/**
 * One party's conversation about the case, with the last stretch of it.
 *
 * `status` and `assignee_email` are this conversation's own, not the case's:
 * a case can be solved with the owner's conversation still open.
 */
export interface CaseConversation {
  id: number;
  /** The reference the traveller's app knows this conversation by. */
  ref: string;
  status: SupportStatus;
  /** An admin's address, or null while nobody has taken it. */
  assignee_email: string | null;
  created_at: string;
  resolved_at: string | null;
  /** The most recent messages, oldest first, not the whole conversation. */
  messages: CaseMessage[];
}

/** A private note between admins. Never in any app response, ever. */
export interface CaseNote {
  id: number;
  author_email: string;
  text: string;
  created_at: string;
}

/**
 * One line of the case's timeline, oldest first.
 *
 * The audit log answers "what did this admin do today"; this answers "how did
 * this case get here", which is why it carries no id of its own -- a line is
 * never addressed, only read in order.
 */
export interface CaseEventRow {
  at: string;
  /** An admin's address, or "reporter", "owner" or "system". */
  actor: string;
  /** created, status, priority, assigned, escalated, photo_hide,
   *  evidence_viewed and the rest; a plain string, so a line written by a
   *  newer server still renders. */
  event: string;
  from: string | null;
  to: string | null;
  /** The admin's internal note on this change. Never shown to a traveller. */
  note: string | null;
  detail: string | null;
}

/** Just enough of another case to link to it. */
export interface CaseBrief {
  id: number;
  case_ref: string | null;
  label: string;
  status: CaseStatus;
  created_at: string;
}

/**
 * Everything the Centre shows about one case.
 *
 * `conversations` has an entry for every party whether or not one exists:
 * the reporter's is made with the report, the owner's only when an admin
 * first writes to them, and until then the value is null rather than the key
 * being absent. A page can therefore read `conversations.owner` and get
 * "there is nothing to show" instead of `undefined`.
 */
export interface CaseDetail {
  case: CaseRecord;
  photo: CasePhoto | null;
  place: CasePlace | null;
  reporter: CaseReporter | null;
  owner: CaseOwner | null;
  /** What the reporter sent with the report: their files that no message
   *  claimed. An admin's attachments are on the messages. */
  evidence: CaseFileMeta[];
  conversations: Record<CaseParty, CaseConversation | null>;
  events: CaseEventRow[];
  notes: CaseNote[];
  /** Restrictions issued from this case. */
  actions: CaseAction[];
  /** Cases closed as duplicates of this one. */
  duplicates: CaseBrief[];
  /** Other open cases about the same photo, not linked either way. */
  related: CaseBrief[];
}

/**
 * Status, priority and assignee: a field left out is left alone, and
 * `assignee_email: null` clears it. `note` is the internal note recorded
 * against the change, and goes on the first of them.
 */
export interface CaseFieldsPatch {
  status?: CaseStatus;
  priority?: CasePriority;
  /** An active admin's address, which the server validates; null unassigns. */
  assignee_email?: string | null;
  note?: string;
  /**
   * Never, on this branch, and the `never` is load-bearing -- see `CasePatch`.
   * Without it TypeScript accepts `{status, escalate}` against this member,
   * because a union's excess-property check counts a key present in ANY
   * member as known.
   */
  escalate?: never;
}

/** Urgent and Action Required in one step, and the one thing it does. */
export interface CaseEscalatePatch {
  escalate: true;
  note?: string;
  /** Never, for the reason given on `CaseFieldsPatch.escalate`. */
  status?: never;
  priority?: never;
  assignee_email?: never;
}

/**
 * What `updateCase` may send.
 *
 * A union, not one wide optional shape, because the server refuses
 * `escalate` sent with a status or a priority ("Escalating sets the status
 * and priority by itself") -- escalating is a shortcut for a particular pair
 * of values, so sending either alongside it is a contradiction, not a
 * refinement. This turns that 400 into a build error at the ordinary call
 * shape, `api.updateCase(id, { ... })`.
 *
 * A plain union of the two shapes does NOT achieve that, which is worth
 * knowing before anyone tidies the `never`s away: TypeScript's
 * excess-property check against a union treats a key present in any member
 * as known, so `{status: 'Closed', escalate: true}` is assignable to the
 * fields branch -- every field there is optional -- and nothing is flagged.
 * Each branch therefore declares the other's keys as `never`, so a mixed
 * literal matches neither. This was measured, not assumed.
 *
 * The cost: a caller assembling a patch across several lines cannot start
 * from `CasePatch` and assign fields into it, since the union is not
 * narrowed yet. Such a caller names `CaseFieldsPatch` instead, which is
 * exported for exactly that, and the escalate button sends its literal.
 */
export type CasePatch = CaseFieldsPatch | CaseEscalatePatch;

export interface CasePhotoActionBody {
  action: CasePhotoAction;
  /** The internal note on the timeline line this writes. */
  note?: string;
  /** Sent to the photo's owner in their conversation about this case, which
   *  is made if this is the first thing said to them. Left out, they are told
   *  nothing -- which is right for `keep`, and a choice for the rest. */
  owner_message?: string;
}

export interface CaseAccountActionBody {
  kind: CaseAccountKind;
  /** How long it lasts; omitted, it does not expire. */
  days?: number | null;
  /** Required: the reason the person is shown. It is the action's `reason`
   *  and it is also posted to them in their conversation about this case, so
   *  it is written to be read by the person it is about. */
  message: string;
  /** The internal note, which is not. */
  note?: string;
}

export interface CaseMessageBody {
  party: CaseParty;
  /** A SupportIdentity key that is switched on; omitted, the default sender. */
  identity?: string;
  text?: string;
  /** Tokens from `uploadSupportFile`. A message needs words or a file. */
  file_tokens?: string[];
}

/** What an upload hands back: the token a message then claims. */
export interface CaseFileUpload {
  file_token: string;
  width: number | null;
  height: number | null;
  bytes: number;
}

/**
 * A reason a photo can be reported, as admins have it now.
 *
 * `key` is what app builds send and what every report stores, so it is made
 * once from the first label and never changed after -- the six that shipped
 * are seeded and `seeded` marks them. Relabelling is the supported edit;
 * disabling is how a category stops being offered, since reports keep
 * pointing at it. `hides_photo` means enough reports of this kind hold the
 * photo until an admin looks, which is a hold on the photo and never a
 * penalty on its owner.
 */
export interface ReportCategory {
  key: string;
  label: string;
  enabled: boolean;
  hides_photo: boolean;
  default_priority: CasePriority;
  sort_order: number;
  /** One of the six that shipped. */
  seeded: boolean;
  created_at: string;
  updated_at: string | null;
}

/**
 * A name support messages can go out under.
 *
 * Also never deleted: every message keeps the key it was sent under, so a
 * deleted sender would leave old messages unattributable. Switching one off
 * retires it instead. Two senders never share a display name -- a traveller
 * could not tell them apart -- and the default is the one that cannot be
 * switched off until another takes its place.
 */
export interface SupportIdentity {
  key: string;
  display_name: string;
  enabled: boolean;
  is_default: boolean;
  sort_order: number;
  seeded: boolean;
  created_at: string;
  updated_at: string | null;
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
  // No photo-reports calls here any more. A report IS a case, so the panel
  // reads them through `cases` above; the server's /api/admin/photo-reports
  // routes stay for app builds from before cases, which is why there is
  // nothing to add back here.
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
  supportReply: (email: string, body: Omit<CaseMessageBody, 'party'>) =>
    axios.post<{ status: string }>(`${ADMIN}/support/reply`, { email, text: '', ...body })
      .then(res => res.data),
  inbox: (query: InboxQuery) =>
    axios.get<InboxPage>(`${ADMIN}/inbox${queryString(query)}`).then(res => res.data),
  savedReplies: () =>
    axios.get<{ replies: SavedReply[] }>(`${ADMIN}/saved-replies`).then(res => res.data.replies),
  addSavedReply: (body: { title: string; text: string }) =>
    axios.post<{ reply: SavedReply }>(`${ADMIN}/saved-replies`, body).then(res => res.data.reply),
  updateSavedReply: (id: number, body: Partial<Omit<SavedReply, 'id'>>) =>
    axios.patch<{ reply: SavedReply }>(`${ADMIN}/saved-replies/${id}`, body).then(res => res.data.reply),
  deleteSavedReply: (id: number) =>
    axios.delete(`${ADMIN}/saved-replies/${id}`).then(() => undefined),

  // The same inbox's case conversations. Addressed by conversation id and not
  // by the traveller's address: one traveller can have several, and the
  // detail below is not told their address at all.
  conversationDetail: (id: number) =>
    axios.get<SupportConversationDetail>(`${ADMIN}/support/conversations/${id}`)
      .then(res => res.data),
  // Resolve/reopen and assign one case conversation, on the general thread's
  // PATCH rules: a field left out is left alone, `assignee_email: null`
  // unassigns, and an assignee who is not an active admin is a 400 before the
  // row is touched. There is nothing to unwrap here, unlike
  // updateSupportThread -- the route answers with the whole conversation
  // view, the same shape the GET returns. The case keeps its own status
  // (updateCase), which moves its conversations when it is solved or
  // reopened, so a page that patched this and kept its copy of the case
  // would be stale about which of the two it is looking at.
  updateConversation: (
    id: number,
    patch: Partial<Pick<SupportConversationRecord, 'status' | 'assignee_email'>>,
  ) =>
    axios.patch<SupportConversationDetail>(`${ADMIN}/support/conversations/${id}`, patch)
      .then(res => res.data),
  // A reply into one case conversation: the same message sendCaseMessage
  // posts from the Centre, minus `party`, which the conversation has already
  // settled. Words or a file -- an empty message is a 400 -- and the answer
  // is the message alone, since the conversation it landed in is the one that
  // was asked for.
  sendConversationMessage: (id: number, body: Omit<CaseMessageBody, 'party'>) =>
    axios.post<{ message: CaseMessage }>(`${ADMIN}/support/conversations/${id}/messages`, body)
      .then(res => res.data.message),
  // An internal note on a case conversation. It is kept against the *case*,
  // so the Moderation Centre shows it too; addCaseNote writes the same note
  // from the other side.
  addConversationNote: (id: number, text: string) =>
    axios.post<{ note: CaseNote }>(`${ADMIN}/support/conversations/${id}/notes`, { text })
      .then(res => res.data.note),
  // An internal note on a traveller's general thread, which has no
  // conversation id to be addressed by -- so the address is a path segment
  // here and has to be encoded, exactly as supportThread's is: a "+" or "#"
  // in a local part would otherwise change which route is hit. The server
  // stores it against the account id it resolves the address to, because an
  // address can move to another account and a note must not follow it.
  addGeneralNote: (email: string, text: string) =>
    axios.post<{ note: CaseNote }>(`${ADMIN}/support/notes/${encodeURIComponent(email)}`,
      { text }).then(res => res.data.note),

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
  // Always for a report about that very group. `shown` is the name or photo_url
  // that goes, as it was on the screen: the server refuses if it is another by
  // now. `changed` is false when there was nothing left to do.
  moderateGroup: (
    groupId: number, action: GroupAction, body: { report_id: number; reason: string; shown?: string },
  ) =>
    axios.post<{ changed: boolean; group: SafetyGroup }>(`${ADMIN}/safety/groups/${groupId}/${action}`, body)
      .then(res => res.data),
  appeals: (query: { status?: string; page?: number; page_size?: number } = {}) =>
    axios.get<Paged<ModerationAppeal>>(`${ADMIN}/safety/appeals${queryString(query)}`).then(res => res.data),
  decideAppeal: (id: number, body: { status: 'Upheld' | 'Overturned'; decision_note: string }) =>
    axios.patch<{ status: string; same_admin: boolean }>(`${ADMIN}/safety/appeals/${id}`, body)
      .then(res => res.data),


  // The Moderation Centre. The list is one page of rows and carries no files
  // or messages at all; a case's evidence, conversations, timeline and notes
  // arrive from caseDetail() for the case actually opened. Every mutation
  // below answers with the whole case again rather than the field it
  // changed, because each one writes a timeline line and may post a message
  // to a traveller -- so a page that patched a field and kept its old copy
  // would be stale in two places at once.
  cases: (query: CaseQuery = {}) =>
    axios.get<CaseListResponse>(`${ADMIN}/cases${queryString(query)}`).then(res => res.data),
  caseDetail: (id: number) =>
    axios.get<CaseDetail>(`${ADMIN}/cases/${id}`).then(res => res.data),
  // What the bell counts. `new` is a reserved word as an identifier but a
  // perfectly ordinary property name, and it is the server's key, so it stays
  // as it is: renaming it here would put a translation step between two
  // shapes that are otherwise the same one.
  // `total` is the pair counted ONCE, and it is what the bell's dot needs:
  // `new` and `urgent` OVERLAP, because "New" is not a solved status, so a
  // case that is New and Urgent at the same time is in both -- and a reason's
  // default priority can be set to Urgent from Moderation setup, which opens
  // every report under it exactly that way. Optional, so a panel deployed
  // ahead of the backend falls back to the sum rather than to nothing; see
  // Topbar.
  caseAttention: () =>
    axios.get<{ new: number; urgent: number; total?: number }>(`${ADMIN}/cases/attention`)
      .then(res => res.data),
  /**
   * Everything wanting this admin's attention, in one request.
   *
   * Replaces the bell's old pair -- `caseAttention` and
   * `getDeletionRequests`, the second of which returned the WHOLE table, one
   * object per request ever made and every address with it, so the browser
   * could count the Pending ones. The bell fires on every navigation and now
   * polls as well, so that is the wrong shape twice over.
   */
  attention: () =>
    axios.get<AdminAttention>(`${ADMIN}/attention`).then(res => res.data),
  /**
   * Mark this admin's bell read, and answer what has arrived since the look
   * before this one.
   *
   * One round trip rather than a POST and then a GET: once the mark has
   * moved, a GET can only say that nothing is new.
   */
  attentionSeen: () =>
    axios.post<AdminAttention>(`${ADMIN}/attention/seen`).then(res => res.data),
  // See CasePatch: escalating cannot be combined with a status or a priority.
  updateCase: (id: number, patch: CasePatch) =>
    axios.patch<CaseDetail>(`${ADMIN}/cases/${id}`, patch).then(res => res.data),
  // An internal note adds a row and a timeline line, nothing else, so this is
  // the one case call that answers with just what it made.
  addCaseNote: (id: number, text: string) =>
    axios.post<{ note: CaseNote }>(`${ADMIN}/cases/${id}/notes`, { text }).then(res => res.data.note),
  // Keep, hide, restore or remove the reported photo. `remove` deletes it for
  // good and needs photo.remove on top of photo.moderate, so a role without
  // it gets a 403 from a button the page should not have offered.
  casePhotoAction: (id: number, body: CasePhotoActionBody) =>
    axios.post<CaseDetail>(`${ADMIN}/cases/${id}/photo`, body).then(res => res.data),
  // A restriction on the photo's owner, issued from this case. `suspended`
  // needs account.suspend as well.
  caseAccountAction: (id: number, body: CaseAccountActionBody) =>
    axios.post<CaseDetail>(`${ADMIN}/cases/${id}/account-action`, body).then(res => res.data),
  // `of` names the other case the way an admin would read it out: GY-XXXXXX,
  // "#<id>" or a bare id. Resolved server-side, so the panel never has to
  // look a reference up before it can link two cases.
  markCaseDuplicate: (id: number, of: string) =>
    axios.post<CaseDetail>(`${ADMIN}/cases/${id}/duplicate`, { of }).then(res => res.data),
  // Writes to one party only. The reply comes back as the message plus the
  // conversation it landed in, which is how a page learns the id and ref of
  // an owner conversation this message has just brought into existence.
  sendCaseMessage: (id: number, body: CaseMessageBody) =>
    axios.post<{ message: CaseMessage; conversation: { id: number; ref: string } }>(
      `${ADMIN}/cases/${id}/messages`, body,
    ).then(res => res.data),
  /**
   * An image an admin will attach to a message.
   *
   * Multipart, under the field name the route's own parameter is called:
   * anything else reaches FastAPI as a body with no file in it. The upload is
   * unclaimed and readable by no traveller until `sendCaseMessage` sends the
   * token on; a token nothing claims is swept after a day.
   */
  uploadSupportFile: (file: File) => {
    const formData = new FormData();
    formData.append('file', file);
    return axios.post<CaseFileUpload>(`${ADMIN}/support/files`, formData).then(res => res.data);
  },
  /**
   * A case file's bytes, as a Blob.
   *
   * These bytes are `private, no-store` and sit behind case.view -- and
   * behind evidence.view as well when a traveller sent them, with each
   * admin's first look in an hour written onto the case's timeline. So there
   * is no URL an `<img src>` could load: the browser would send no
   * Authorization header and AccessGuard would answer 401. The caller fetches
   * through axios, where the request interceptor attaches the session token,
   * and renders the result through `URL.createObjectURL` -- revoking it when
   * the view closes, or the tab holds every evidence photo an admin opened.
   * A 410 means the file's bytes were deleted a week after its case was
   * solved; the row, and the timeline line about it, remain.
   */
  supportFileBlob: (ref: string) =>
    axios
      .get(`${ADMIN}/support/files/${encodeURIComponent(ref)}`, { responseType: 'blob' })
      .then(res => res.data as Blob),

  // Report categories and sender names. Read by every admin, since the case
  // and support pages render them; written by Super Admins alone. Nothing
  // here is ever deleted -- reports keep a category's key and messages keep a
  // sender's -- so there is no delete call to add later: `enabled: false`
  // retires one, and the six seeded category keys are relabelled, never
  // renamed.
  reportCategories: () =>
    axios.get<{ categories: ReportCategory[] }>(`${ADMIN}/report-categories`)
      .then(res => res.data.categories),
  // The key is derived server-side from this first label, and that is the
  // only time it is ever set.
  addReportCategory: (body: {
    label: string; hides_photo?: boolean; default_priority?: CasePriority; enabled?: boolean;
  }) =>
    axios.post<{ category: ReportCategory }>(`${ADMIN}/report-categories`, body)
      .then(res => res.data.category),
  // Everything a category has except its key. Switching the last enabled one
  // off is a 400: travellers would have no way left to report a photo.
  updateReportCategory: (key: string, patch: {
    label?: string; hides_photo?: boolean; default_priority?: CasePriority;
    enabled?: boolean; sort_order?: number;
  }) =>
    axios.patch<{ category: ReportCategory }>(
      `${ADMIN}/report-categories/${encodeURIComponent(key)}`, patch,
    ).then(res => res.data.category),
  supportIdentities: () =>
    axios.get<{ identities: SupportIdentity[] }>(`${ADMIN}/support-identities`)
      .then(res => res.data.identities),
  // A new sender starts switched on and is not the default; the display name
  // is all there is to give, and a name another sender already uses is a 409.
  addSupportIdentity: (display_name: string) =>
    axios.post<{ identity: SupportIdentity }>(`${ADMIN}/support-identities`, { display_name })
      .then(res => res.data.identity),
  // The default sender cannot be switched off or stop being the default:
  // another one becomes it instead, and that one has to be switched on first.
  updateSupportIdentity: (key: string, patch: {
    display_name?: string; enabled?: boolean; is_default?: boolean; sort_order?: number;
  }) =>
    axios.patch<{ identity: SupportIdentity }>(
      `${ADMIN}/support-identities/${encodeURIComponent(key)}`, patch,
    ).then(res => res.data.identity),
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
