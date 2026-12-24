import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  ChevronDown, ChevronRight, ChevronUp, Copy, Download, Inbox, Lightbulb, Search,
} from 'lucide-react';
import { api, blobErrorMessage, errorMessage, FEEDBACK_PRIORITIES, FEEDBACK_SEVERITIES } from '../api';
import type {
  FeedbackAssignee, FeedbackDetail, FeedbackEvent, FeedbackFacets, FeedbackItem, FeedbackKind,
  FeedbackQuery, FeedbackStatus,
} from '../api';
import { useLocation } from 'react-router-dom';
import { ConfirmDialog } from '../components/ConfirmDialog';
import { useToast } from '../components/toast-context';
import { LoadError } from '../components/LoadError';
import { Modal } from '../components/Modal';
import { lastPageOf } from '../lib/pager';
import { serverTime } from '../lib/time';

const STATUSES: FeedbackStatus[] = ['New', 'Planned', 'Fixed', "Won't fix"];

// The server clamps page_size to 1..100 (FEEDBACK_PAGE_SIZE_MAX in main.py),
// and there is deliberately no "all": the panel holds one page, never the
// table. 50 mirrors FEEDBACK_PAGE_SIZE_DEFAULT.
const PAGE_SIZES = [25, 50, 100];
const DEFAULT_PAGE_SIZE = 50;

const KIND_BADGE: Record<FeedbackKind, string> = {
  bug: 'badge-danger',
  idea: 'badge-accent',
  praise: 'badge-success',
  other: 'badge-neutral',
};
// The kinds the app can send, taken off the badge map rather than typed out
// again beside it, where the two could drift.
const KINDS = Object.keys(KIND_BADGE) as FeedbackKind[];

// Only the levels that should pull the eye get a colour; Normal and Minor are
// not news, and an unset level is "—" in --faint rather than a level.
const PRIORITY_COLOR: Record<string, string> = { Urgent: 'var(--danger)', High: 'var(--warning)' };
const SEVERITY_COLOR: Record<string, string> = { Critical: 'var(--danger)', Major: 'var(--warning)' };

type Patch = Partial<Pick<FeedbackItem,
  'status' | 'fixed_in' | 'admin_note' | 'priority' | 'severity' | 'assignee_email' | 'resolution'>>;
/** What the bulk bar can set across a selection; mirrors api.bulkFeedback. */
type BulkPatch = Partial<Pick<FeedbackItem, 'status' | 'priority' | 'assignee_email'>>;

// Over this many rows the bulk bar asks first: one click on the header
// checkbox selects a hundred rows, and a bulk change has no single undo.
const BULK_CONFIRM_OVER = 20;
/** The assignee picker's "nobody", which cannot be "" -- for every other
 *  field "" means clear it, but for assignee the server reads an explicit
 *  null, and a second blank-valued <option> would not fire a change. */
const UNASSIGN = '__unassign__';

/**
 * The filter bar in its cleared state. "" is "any", not a search for "":
 * api.feedback leaves empty values out of the query string altogether, so the
 * server never receives a filter it would have to tell apart from no filter.
 */
const NO_FILTERS = {
  q: '', kind: '', priority: '', severity: '', platform: '', app_version: '',
  device_model: '', screen: '', assignee: '', from: '', to: '',
};
type FilterKey = keyof typeof NO_FILTERS;
const FILTER_KEYS = Object.keys(NO_FILTERS) as FilterKey[];

/** The selects whose options are whatever is in the data: a device list
 *  cannot be written down in advance, so the server sends these as `facets`,
 *  counted over the whole table so a chosen value never removes its own
 *  alternatives and leaves no way back to "any". */
const FACET_FILTERS: { key: keyof FeedbackFacets; any: string }[] = [
  { key: 'platform', any: 'Any platform' },
  { key: 'app_version', any: 'Any version' },
  { key: 'device_model', any: 'Any device' },
  { key: 'screen', any: 'Any screen' },
];
const NO_FACETS: FeedbackFacets = { platform: [], app_version: [], device_model: [], screen: [] };

/** The columns with a sortable header, each one in the server's `sort`
 *  allow-list (_FEEDBACK_SORTS in main.py). */
type SortKey = 'id' | 'created_at' | 'kind' | 'priority' | 'severity' | 'app_version' | 'status';
// id rather than created_at, mirroring FEEDBACK_SORT_DEFAULT: insertion order
// is the one "newest first" that a missing or out-of-order timestamp cannot
// contradict. Clicking Date asks for the stamp itself.
const DEFAULT_SORT: SortKey = 'id';

/** What the table is asking the server for; changing any of it refetches. */
type ListQuery = {
  page: number;
  page_size: number;
  /** "All" is the absence of a status filter, not a status the server knows. */
  status: 'All' | FeedbackStatus;
  sort: SortKey;
  order: 'asc' | 'desc';
} & Record<FilterKey, string>;

/** One shared empty selection, so clearing one that is already empty is a
 *  no-op to React rather than another render. */
const NO_SELECTION: ReadonlySet<number> = new Set();

const asRequest = (query: ListQuery): FeedbackQuery => ({
  ...query,
  status: query.status === 'All' ? '' : query.status,
});

/** `values` with `current` in it even when the server did not offer it. A
 *  select showing blank while that value filters the list is the worse of the
 *  two, and it happens to an assignee who has since been suspended and to a
 *  facet value past the server's 200-per-filter cap. */
const withCurrent = (values: string[], current: string) =>
  current && !values.includes(current) ? [current, ...values] : values;

/** "12 Sep" for an ISO timestamp; the full date and time sit in the tooltip. */
const shortDate = (iso: string) => {
  const d = serverTime(iso);
  if (Number.isNaN(d.getTime())) return iso || '—';
  return d.toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
};

/** The whole stamp, for the places where the table's "12 Sep" cannot tell two
 *  things apart — an event log, or a tooltip over a duration. */
const fullDate = (iso: string | null) => {
  if (!iso) return '—';
  const d = serverTime(iso);
  if (Number.isNaN(d.getTime())) return iso;
  return d.toLocaleString(undefined, {
    day: 'numeric', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit',
  });
};

/**
 * A measured span, in the largest two units that say anything about it.
 *
 * Anything under a minute reads "<1m" rather than "0m": the stamp exists, so
 * a measurement was taken, and a zero would read as no time having passed.
 * The same expression catches a negative span from a clock that disagreed
 * with the server's, which is a bad stamp rather than a trip into the past.
 */
const spanLabel = (ms: number) => {
  if (ms < 60_000) return '<1m';
  const days = Math.floor(ms / 86_400_000);
  const hours = Math.floor((ms % 86_400_000) / 3_600_000);
  const minutes = Math.floor((ms % 3_600_000) / 60_000);
  if (days) return hours ? `${days}d ${hours}h` : `${days}d`;
  if (hours) return minutes ? `${hours}h ${minutes}m` : `${hours}h`;
  return `${minutes}m`;
};

/** One line of a release note: whitespace collapsed, capped at 80 characters. */
const oneLine = (text: string) => {
  const flat = text.replace(/\s+/g, ' ').trim();
  return flat.length > 80 ? `${flat.slice(0, 80).trimEnd()}…` : flat;
};

/** Column names as the event log writes them, said the way an admin would. */
const EVENT_FIELDS: Record<string, string> = {
  assignee_email: 'assignee', admin_note: 'note', fixed_in: 'fixed in',
};

/** "changed status from New to Fixed". A null end is the field being set for
 *  the first time or cleared, which are different sentences to a change. */
const eventLine = (e: FeedbackEvent) => {
  const field = EVENT_FIELDS[e.field] ?? e.field;
  if (!e.from_value) return `set ${field} to ${e.to_value ?? '—'}`;
  if (!e.to_value) return `cleared ${field} (was ${e.from_value})`;
  return `changed ${field} from ${e.from_value} to ${e.to_value}`;
};

const pad2 = (n: number) => String(n).padStart(2, '0');

/** What the export is saved as. Built here rather than read off the response:
 *  the backend's CORS configuration does not expose Content-Disposition, so
 *  the browser hides that header from this origin. Mirrors the server's name. */
const exportFileName = () => {
  const d = new Date();
  return `goyo-feedback-${d.getFullYear()}${pad2(d.getMonth() + 1)}${pad2(d.getDate())}.csv`;
};



/**
 * A text cell that saves when it loses focus, and only if the text changed.
 * Uncontrolled and keyed on the saved value by the caller, so a successful
 * save remounts it with the new value; a failed one puts the old text back.
 */
function BlurInput({ value, placeholder, width, rows, id, onSave }: {
  value: string | null;
  placeholder: string;
  width: number | string;
  /** Renders a textarea instead, for the fields that hold a sentence. */
  rows?: number;
  /** What a visible <label htmlFor> points at; the table's cells have none. */
  id?: string;
  onSave: (next: string) => Promise<boolean>;
}) {
  const style = { width, padding: '6px 10px' };
  const commit = (el: HTMLInputElement | HTMLTextAreaElement) => {
    const next = el.value.trim();
    if (next === (value ?? '')) return;
    // "" clears the field; null would tell the server to leave it alone.
    onSave(next).then(ok => { if (!ok) el.value = value ?? ''; });
  };
  if (rows) {
    return (
      <textarea
        className="input"
        style={style}
        rows={rows}
        id={id}
        defaultValue={value ?? ''}
        placeholder={placeholder}
        onBlur={e => commit(e.currentTarget)}
      />
    );
  }
  return (
    <input
      className="input"
      style={style}
      id={id}
      defaultValue={value ?? ''}
      placeholder={placeholder}
      onKeyDown={e => { if (e.key === 'Enter') e.currentTarget.blur(); }}
      onBlur={e => commit(e.currentTarget)}
    />
  );
}

/**
 * A column header that re-asks the server for the match sorted its way.
 *
 * Nothing here reorders `items`: that array is one page of the match, so
 * sorting it in the browser would only shuffle the fifty rows already on
 * screen and claim to have sorted the other four thousand.
 */
function SortHeader({ label, column, by, sort, order, onSort }: {
  label: string;
  column: SortKey;
  /** What to call the column in the tooltip, where the heading covers more
   *  than the one column being sorted on. */
  by?: string;
  sort: SortKey;
  order: 'asc' | 'desc';
  onSort: (column: SortKey) => void;
}) {
  const active = sort === column;
  return (
    <th aria-sort={active ? (order === 'asc' ? 'ascending' : 'descending') : 'none'}>
      <button
        type="button"
        title={`Sort by ${by ?? label.toLowerCase()}`}
        onClick={() => onSort(column)}
        style={{
          display: 'inline-flex', alignItems: 'center', gap: 3, cursor: 'pointer',
          background: 'none', border: 'none', padding: 0,
          // A <button> takes none of the header's type from it: not the font,
          // not the colour, and -- because the UA stylesheet sets it to none
          // on form controls -- not the uppercasing either, which left these
          // five headers in sentence case beside five uppercase ones.
          font: 'inherit',
          textTransform: 'inherit',
          letterSpacing: 'inherit',
          color: active ? 'var(--text)' : 'var(--faint)',
        }}
      >
        {label}
        {active && (order === 'asc' ? <ChevronUp size={13} /> : <ChevronDown size={13} />)}
      </button>
    </th>
  );
}

/** A triage level, or an em dash: nothing has been set, which is not "Low". */
function LevelCell({ value, colors }: { value: string | null; colors: Record<string, string> }) {
  return (
    <td style={{
      whiteSpace: 'nowrap',
      color: value ? colors[value] ?? 'var(--muted)' : 'var(--faint)',
    }}>
      {value || '—'}
    </td>
  );
}

/**
 * How long something took, or an em dash.
 *
 * A missing stamp is the *absence of a measurement*, not a measurement of
 * zero: nobody has answered this report yet. Rendering it as "0h" would claim
 * every untouched row was answered the instant it arrived — the exact
 * inversion of the truth, and the reason the column shows "—" instead.
 */
function SlaCell({ from, to, none }: { from: string; to: string | null; none: string }) {
  const ms = to ? new Date(to).getTime() - new Date(from).getTime() : Number.NaN;
  const measured = !Number.isNaN(ms);
  return (
    <td
      style={{ whiteSpace: 'nowrap', color: measured ? 'var(--muted)' : 'var(--faint)' }}
      title={measured ? fullDate(to) : none}
    >
      {measured ? spanLabel(ms) : '—'}
    </td>
  );
}

/** A heading inside the detail sheet. `.metric-label` is the stylesheet's
 *  token for exactly this voice — small caps, tracked, --faint — so the sheet
 *  borrows it rather than defining a second one that could drift from it. */
const Section = ({ children }: { children: string }) => (
  <h3 className="metric-label" style={{ marginBottom: 10 }}>{children}</h3>
);

/** The facts about a report that nobody can edit: where it came from. */
function Facts({ rows }: { rows: [string, string][] }) {
  return (
    <dl style={{
      display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(140px, 1fr))',
      gap: '12px 14px', margin: '0 0 22px',
    }}>
      {rows.map(([label, value]) => (
        <div key={label}>
          <dt className="metric-label">{label}</dt>
          <dd style={{ margin: 0, color: 'var(--text)', wordBreak: 'break-word' }}>{value}</dd>
        </div>
      ))}
    </dl>
  );
}

/**
 * One report in full, over the list it came from.
 *
 * A centred sheet rather than a side panel: every other focused task in this
 * dashboard dims the page and arrives this way (see components/Modal), and a
 * second convention for the same kind of interruption would only make the
 * panel harder to predict. It leaves the way it came, and both Escape and the
 * backdrop dismiss it, so an opened row is never a trap.
 *
 * Every edit here goes through the list's own save(), so the optimistic write
 * and its revert-on-failure are the ones already in use below the sheet —
 * which is also what keeps the row behind it in step.
 */
function DetailDrawer({ id, detail, error, assigneeNames, onClose, onOpen, onRetry, onSave }: {
  id: number;
  detail: FeedbackDetail | null;
  error: string;
  assigneeNames: Map<string, string>;
  onClose: () => void;
  onOpen: (id: number) => void;
  onRetry: () => void;
  onSave: (item: FeedbackItem, patch: Patch) => Promise<boolean>;
}) {
  const item = detail?.item;

  // The three BlurInputs further down -- Fixed in, Resolution, Internal note --
  // are uncontrolled and commit on blur, so dismissing the sheet while one of
  // them still had focus dropped whatever had been typed, with no toast and no
  // trace. Escape did it, and so did the X and the backdrop. Blurring first
  // lets the field save itself through the same onSave the list below uses,
  // and only then does the sheet close.
  const close = () => {
    const el = document.activeElement;
    if (el instanceof HTMLElement) el.blur();
    onClose();
  };

  // This sheet used to hand-roll the overlay and its own Escape listener, and
  // the copy drifted from the original: Modal ignores Escape during an IME
  // composition, ignores it while a field has focus, and answers it only on
  // the topmost overlay -- so Escape in the bulk-confirm dialog that renders
  // over this sheet closes that dialog alone. The copy guarded none of the
  // three. Using the component is what stops the two diverging again.
  // `width` is Modal's own prop for exactly this: 720 rather than the
  // stylesheet's 480, because the sheet carries two columns of triage
  // controls plus a history, and `.modal` still caps it at the viewport.
  return (
    <Modal isOpen title={`Feedback #${id}`} onClose={close} width={720} closeOnEscape>
          {error ? (
            <LoadError message={error} onRetry={onRetry} />
          ) : !item || !detail ? (
            <div className="spinner" />
          ) : (<>
            <div style={{
              display: 'flex', flexWrap: 'wrap', alignItems: 'center',
              gap: 8, marginBottom: 10, fontSize: '0.82rem', color: 'var(--faint)',
            }}>
              <span className={`badge ${KIND_BADGE[item.kind] ?? 'badge-neutral'}`}>{item.kind}</span>
              <span style={{ color: 'var(--muted)' }}>
                {item.screen ? `on ${item.screen}` : 'no screen recorded'}
              </span>
              <span>· {fullDate(item.created_at)}</span>
            </div>
            <p style={{
              whiteSpace: 'pre-wrap', wordBreak: 'break-word', color: 'var(--text)',
              background: 'var(--surface-3)', border: '1px solid var(--border)',
              borderRadius: 'var(--radius-sm)', padding: '12px 14px', margin: '0 0 22px',
            }}>
              {item.text}
            </p>

            <Section>Triage</Section>
            <div style={{
              display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(170px, 1fr))',
              columnGap: 14,
            }}>
              <div className="field">
                <label htmlFor="detail-status">Status</label>
                <select
                  id="detail-status"
                  className="input"
                  value={item.status}
                  onChange={e => onSave(item, { status: e.target.value as FeedbackStatus })}
                >
                  {STATUSES.map(s => <option key={s} value={s}>{s}</option>)}
                </select>
              </div>
              <div className="field">
                <label htmlFor="detail-priority">Priority</label>
                <select
                  id="detail-priority"
                  className="input"
                  value={item.priority ?? ''}
                  onChange={e => onSave(item, { priority: e.target.value })}
                >
                  <option value="">Not set</option>
                  {withCurrent(FEEDBACK_PRIORITIES, item.priority ?? '')
                    .map(p => <option key={p} value={p}>{p}</option>)}
                </select>
                {/* Advice, and deliberately not shaped like a value: plain
                    faint text beside the control rather than a pre-selected
                    option, so nothing on screen can be mistaken for a
                    decision somebody made. A stored priority always wins —
                    the server computes this on every read and never writes
                    it. */}
                <div style={{
                  display: 'flex', alignItems: 'center', flexWrap: 'wrap', gap: 5,
                  marginTop: 6, fontSize: '0.76rem', color: 'var(--faint)',
                }}>
                  <Lightbulb size={12} />
                  Suggested {detail.suggested_priority}
                  {item.priority !== detail.suggested_priority && (
                    <button
                      type="button"
                      className="link-btn"
                      style={{ fontSize: '0.76rem', color: 'var(--accent-hover)' }}
                      onClick={() => onSave(item, { priority: detail.suggested_priority })}
                    >
                      Use this
                    </button>
                  )}
                </div>
              </div>
              <div className="field">
                <label htmlFor="detail-severity">Severity</label>
                <select
                  id="detail-severity"
                  className="input"
                  value={item.severity ?? ''}
                  onChange={e => onSave(item, { severity: e.target.value })}
                >
                  <option value="">Not set</option>
                  {withCurrent(FEEDBACK_SEVERITIES, item.severity ?? '')
                    .map(s => <option key={s} value={s}>{s}</option>)}
                </select>
              </div>
              <div className="field">
                <label htmlFor="detail-assignee">Assignee</label>
                {/* Here "" is a real option somebody can pick, so it can mean
                    "nobody" directly — unlike the bulk bar, whose blank entry
                    is the placeholder and so needs UNASSIGN. */}
                <select
                  id="detail-assignee"
                  className="input"
                  value={item.assignee_email ?? ''}
                  onChange={e => onSave(item, { assignee_email: e.target.value || null })}
                >
                  <option value="">Nobody</option>
                  {withCurrent([...assigneeNames.keys()], item.assignee_email ?? '').map(email => (
                    <option key={email} value={email}>{assigneeNames.get(email) ?? email}</option>
                  ))}
                </select>
              </div>
              <div className="field">
                <label htmlFor="detail-fixed">Fixed in</label>
                <BlurInput
                  key={`detail-fixed-${item.id}-${item.fixed_in ?? ''}`}
                  value={item.fixed_in}
                  placeholder="1.0.0+40"
                  width="100%"
                  id="detail-fixed"
                  onSave={next => onSave(item, { fixed_in: next })}
                />
              </div>
            </div>
            <div className="field">
              <label htmlFor="detail-resolution">Resolution</label>
              <BlurInput
                key={`detail-resolution-${item.id}-${item.resolution ?? ''}`}
                value={item.resolution}
                placeholder="What was actually done about it"
                width="100%"
                rows={2}
                id="detail-resolution"
                onSave={next => onSave(item, { resolution: next })}
              />
            </div>
            <div className="field" style={{ marginBottom: 22 }}>
              <label htmlFor="detail-note">Internal note</label>
              <BlurInput
                key={`detail-note-${item.id}-${item.admin_note ?? ''}`}
                value={item.admin_note}
                placeholder="Only ever seen here"
                width="100%"
                rows={2}
                id="detail-note"
                onSave={next => onSave(item, { admin_note: next })}
              />
            </div>

            <Section>Device and app</Section>
            {/* No address, here or anywhere else on this page: feedback is
                pseudonymous by design and the backend sends `from_account` as
                a plain boolean, with install_id as the only identifier. */}
            <Facts rows={[
              ['Platform', item.platform || '—'],
              ['OS version', item.os_version || '—'],
              ['Device', item.device_model || '—'],
              ['App version', item.app_version || '—'],
              ['Sent by', item.from_account ? 'Account' : 'Guest'],
              ['Install', item.install_id?.trim() || 'unknown'],
            ]} />

            <Section>History</Section>
            {/* Oldest first, as the server returns them: this reads as the
                story of the item rather than a feed. */}
            {detail.events.length === 0 ? (
              <p style={{ color: 'var(--muted)', margin: '0 0 22px' }}>
                Nothing has been changed on this item yet.
              </p>
            ) : (
              <ol style={{ listStyle: 'none', margin: '0 0 22px', display: 'grid', gap: 8 }}>
                {detail.events.map(e => (
                  <li
                    key={e.id}
                    style={{
                      display: 'flex', flexWrap: 'wrap', gap: '2px 10px',
                      justifyContent: 'space-between', fontSize: '0.85rem',
                    }}
                  >
                    <span style={{ color: 'var(--text)' }}>
                      <strong style={{ fontWeight: 600 }}>{e.actor}</strong> {eventLine(e)}
                    </span>
                    <span style={{ color: 'var(--faint)', fontSize: '0.78rem', whiteSpace: 'nowrap' }}>
                      {fullDate(e.at)}
                    </span>
                  </li>
                ))}
              </ol>
            )}

            <Section>Other feedback from this install</Section>
            {detail.install_history.length === 0 ? (
              /* Empty is the ordinary case, not a failure: most installs send
                 once, and a report with no install_id has no history by
                 design rather than a history that could not be loaded. */
              <p style={{ color: 'var(--muted)', margin: 0 }}>
                No other feedback from this install.
              </p>
            ) : (
              <div style={{
                border: '1px solid var(--border)', borderRadius: 'var(--radius-sm)',
                overflow: 'hidden',
              }}>
                {detail.install_history.map((h, i) => (
                  <button
                    key={h.id}
                    type="button"
                    className="list-row"
                    onClick={() => onOpen(h.id)}
                    style={{
                      width: '100%', textAlign: 'left', cursor: 'pointer',
                      background: 'none', font: 'inherit',
                      // A <button> inherits none of the row's type or colour,
                      // and `border: none` would take .list-row's rule with
                      // it, so both are spelled out. The last row drops its
                      // rule rather than doubling the container's edge.
                      color: 'var(--text)',
                      border: 'none',
                      borderBottom: i === detail.install_history.length - 1
                        ? 'none' : '1px solid var(--border)',
                      padding: '10px 14px',
                    }}
                  >
                    <span className="grow">
                      <span className="title" style={{ display: 'block' }}>{oneLine(h.text)}</span>
                      <span className="sub">{h.kind} · {shortDate(h.created_at)} · {h.status}</span>
                    </span>
                    <ChevronRight size={15} style={{ color: 'var(--faint)', flexShrink: 0 }} />
                  </button>
                ))}
              </div>
            )}
          </>)}
    </Modal>
  );
}

/**
 * Tester feedback.
 *
 * The app's Send feedback form lands here during the closed test. Each item
 * gets a status, and a fix is marked with the build it shipped in, so the
 * release notes for that build can be read straight off this page.
 *
 * The database does the filtering, counting and paging: this page holds one
 * page of rows and asks again whenever the query changes. `total` is the size
 * of the current match; `counts` is the whole table, which is why the segment
 * chips can read higher than the list below them without either being wrong.
 */
export function Feedback() {
  // Keyed on the visit, so following the bell's link while already on this
  // page opens the rows it promised instead of keeping the old filters.
  const { key, search } = useLocation();
  const asked = new URLSearchParams(search).get('status');
  return <FeedbackBoard key={key} initialStatus={STATUSES.find(s => s === asked) ?? 'All'} />;
}

function FeedbackBoard({ initialStatus }: { initialStatus: ListQuery['status'] }) {
  const toast = useToast();
  const [items, setItems] = useState<FeedbackItem[]>([]);
  const [counts, setCounts] = useState<Record<string, number>>({});
  const [loading, setLoading] = useState(true);
  const [query, setQuery] = useState<ListQuery>({
    ...NO_FILTERS,
    page: 1, page_size: DEFAULT_PAGE_SIZE, status: initialStatus,
    sort: DEFAULT_SORT, order: 'desc',
  });
  // The filter vocabulary and the assignee picker, both from the server: the
  // devices and screens in the data cannot be hard-coded, and the assignees
  // are whichever admin accounts are active today.
  const [facets, setFacets] = useState<FeedbackFacets>(NO_FACETS);
  const [assignees, setAssignees] = useState<FeedbackAssignee[]>([]);
  // Ids ticked on the page now on screen, and only those: a selection that
  // outlived a page or filter change would be acting on rows nobody can see.
  const [selected, setSelected] = useState<ReadonlySet<number>>(NO_SELECTION);
  const [bulkBusy, setBulkBusy] = useState(false);
  const [confirmBulk, setConfirmBulk] = useState<{ patch: BulkPatch; label: string } | null>(null);
  // Only the newest list request may write to the table: a slow answer for
  // one filter landing after a fast answer for the next would leave rows on
  // screen that the filter bar above them says are filtered out.
  const requestSeq = useRef(0);
  // Page, size and match size as the server reported them *for the rows now on
  // screen*, rather than read back off `query`, so the range under the table
  // can never describe a different page to the one it sits under.
  const [shown, setShown] = useState({
    page: 1, page_size: DEFAULT_PAGE_SIZE, total: 0,
  });
  const [version, setVersion] = useState('');
  const [loadError, setLoadError] = useState('');
  // Release notes are built from every Fixed row, which is a different
  // question to "what is on this page", so they get their own bounded request
  // instead of being assembled out of whichever fixes the current page holds.
  const [fixed, setFixed] = useState<FeedbackItem[]>([]);
  const [fixedTotal, setFixedTotal] = useState(0);
  const [notesError, setNotesError] = useState('');
  // The open row, its detail payload, and whichever of the two arrived first.
  const [detailId, setDetailId] = useState<number | null>(null);
  const [detail, setDetail] = useState<FeedbackDetail | null>(null);
  const [detailError, setDetailError] = useState('');
  // The same id as the state above, readable from a response that was asked
  // for before the sheet closed or moved on. Without it, a slow answer for a
  // row nobody is looking at any more would reopen the sheet on top of them.
  const openId = useRef<number | null>(null);
  const [exporting, setExporting] = useState(false);

  const load = useCallback(() => {
    const seq = requestSeq.current + 1;
    requestSeq.current = seq;
    api.feedback(asRequest(query))
      .then(data => {
        if (seq !== requestSeq.current) return;
        setItems(data.items);
        // Assigned, never added to: counts is the server's whole-table figure
        // and supersedes any optimistic bumpCounts made before this request,
        // so a refetch after a status change cannot count it twice.
        setCounts(data.counts);
        setFacets(data.facets);
        setShown({ page: data.page, page_size: data.page_size, total: data.total });
        setLoadError('');
        // A selected row this response does not contain can no longer be
        // unticked by the person looking at the page, so it is dropped rather
        // than left in a count with nothing checked behind it.
        setSelected(prev => {
          if (prev.size === 0) return prev;
          const onPage = new Set(data.items.map(i => i.id));
          const kept = [...prev].filter(id => onPage.has(id));
          return kept.length === prev.size ? prev : new Set(kept);
        });
        // Moving the last row of the last page out of the filter leaves the
        // browser asking for a page past the end of the match, which the
        // server answers honestly with no rows. Ask for the last page that
        // does exist rather than showing an empty table over a total of 240.
        const lastPage = lastPageOf(data.total, data.page_size);
        if (data.page > lastPage) setQuery(q => ({ ...q, page: lastPage }));
      })
      .catch(err => {
        if (seq !== requestSeq.current) return;
        // Remembered so the page does not claim "No feedback yet." when the
        // request simply failed.
        setLoadError(errorMessage(err, 'Could not load feedback'));
        toast.error(errorMessage(err, 'Could not load feedback'));
      })
      .finally(() => { if (seq === requestSeq.current) setLoading(false); });
  }, [query, toast]);

  // Typing waits for a pause before asking, the same 300 ms the audit-log
  // search in Analytics uses; every other change asks straight away.
  useEffect(() => {
    const debounce = setTimeout(load, query.q ? 300 : 0);
    return () => clearTimeout(debounce);
  }, [load, query.q]);

  // Not remembered and not toasted, unlike the list: an empty picker offers
  // nobody to assign to, which is no claim about the data either way.
  useEffect(() => {
    let active = true;
    api.feedbackAssignees()
      .then(list => { if (active) setAssignees(list); })
      .catch(() => {});
    return () => { active = false; };
  }, []);

  // Not toasted: when the backend is unreachable the list request has already
  // said so, and the same outage does not need two toasts. The message is
  // remembered instead, so the panel cannot show "Mark items Fixed with a
  // build number" — an empty set — for a request that never arrived.
  const loadNotes = useCallback(() => {
    api.feedback({ status: 'Fixed', page_size: Math.max(...PAGE_SIZES) })
      .then(data => {
        setFixed(data.items);
        setFixedTotal(data.total);
        setNotesError('');
      })
      .catch(err => setNotesError(errorMessage(err, 'Could not load the fixed items')));
  }, []);

  useEffect(loadNotes, [loadNotes]);

  // One request per opened row rather than reusing the list's copy: the
  // history, the install's other reports and the suggested priority are not
  // in the list payload, and a sheet showing four of its six sections would
  // be worse than one that takes a moment to fill.
  const loadDetail = useCallback((id: number) => {
    setDetailError('');
    api.feedbackDetail(id)
      .then(data => { if (openId.current === id) setDetail(data); })
      .catch(err => {
        if (openId.current !== id) return;
        setDetailError(errorMessage(err, 'Could not load this item'));
      });
  }, []);

  const openDetail = useCallback((id: number) => {
    openId.current = id;
    setDetailId(id);
    // Cleared rather than left in place, so the sheet cannot show the
    // previous row's message under the new row's number for a moment.
    setDetail(null);
    loadDetail(id);
  }, [loadDetail]);

  const closeDetail = useCallback(() => {
    openId.current = null;
    setDetailId(null);
    setDetail(null);
    setDetailError('');
  }, []);

  const bumpCounts = (from: FeedbackStatus, to: FeedbackStatus) =>
    setCounts(prev => ({ ...prev, [from]: (prev[from] ?? 1) - 1, [to]: (prev[to] ?? 0) + 1 }));

  /** The open sheet holds its own copy of the row, so an edit made in either
   *  place has to move both — patched rather than refetched, so the control
   *  somebody just used does not flick back to its old value and forward. */
  const patchDetail = (id: number, patch: Patch) =>
    setDetail(prev => (prev && prev.item.id === id
      ? { ...prev, item: { ...prev.item, ...patch } } : prev));

  /**
   * Applies the change at once, then saves it. On failure only the fields this
   * call touched are put back, so a concurrent edit to another field survives.
   */
  const save = (item: FeedbackItem, patch: Patch): Promise<boolean> => {
    const before: Patch = {};
    for (const key of Object.keys(patch) as (keyof Patch)[]) {
      (before as Record<string, unknown>)[key] = item[key];
    }
    const statusMove = patch.status && patch.status !== item.status
      ? { from: item.status, to: patch.status } : null;

    setItems(prev => prev.map(i => (i.id === item.id ? { ...i, ...patch } : i)));
    patchDetail(item.id, patch);
    if (statusMove) bumpCounts(statusMove.from, statusMove.to);

    return api.updateFeedback(item.id, patch)
      .then(saved => {
        setItems(prev => prev.map(i => (i.id === item.id ? saved : i)));
        setDetail(prev => (prev && prev.item.id === item.id ? { ...prev, item: saved } : prev));
        // The server writes one event per field that moved and the PATCH
        // answers with the row alone, so the sheet's history is re-asked for
        // rather than guessed at. Only while that row is the open one.
        if (openId.current === item.id) loadDetail(item.id);
        // Release notes are built from Fixed rows alone, so they go stale when
        // a row enters or leaves Fixed, or a Fixed row's build number changes.
        if (patch.status === 'Fixed' || item.status === 'Fixed') loadNotes();
        // Under a status filter the row has just left the match, so this page
        // is a row short and `total` is stale. Safe to reload: the response
        // replaces counts outright, superseding the bump above.
        if (statusMove && query.status !== 'All') load();
        return true;
      })
      .catch(err => {
        setItems(prev => prev.map(i => (i.id === item.id ? { ...i, ...before } : i)));
        patchDetail(item.id, before);
        if (statusMove) bumpCounts(statusMove.to, statusMove.from);
        toast.error(errorMessage(err, 'Could not save the change'));
        return false;
      });
  };

  /**
   * Every change to what the server is asked for goes through here, because
   * every one of them replaces the rows on screen — and the selection, whose
   * ids are about to stop being visible, goes with them.
   */
  const update = (patch: Partial<ListQuery>) => {
    setSelected(NO_SELECTION);
    setQuery(q => ({ ...q, ...patch }));
  };

  // A narrower match makes the page you were on meaningless: page 5 of a
  // filter that now has two pages is an empty table over a total of 60.
  const filterBy = (patch: Partial<ListQuery>) => update({ ...patch, page: 1 });

  const sortBy = (column: SortKey) => update({
    sort: column,
    // Clicking the active column flips it; a new column starts descending,
    // which for a date, a priority or a severity is the interesting end.
    order: query.sort === column && query.order === 'desc' ? 'asc' : 'desc',
    page: 1,
  });

  const pageIds = items.map(i => i.id);
  // Only ever the rows on screen — see the prune in load().
  const allOnPage = pageIds.length > 0 && pageIds.every(id => selected.has(id));
  const someOnPage = pageIds.some(id => selected.has(id));

  const toggleRow = (id: number) => setSelected(prev => {
    const next = new Set(prev);
    if (!next.delete(id)) next.add(id);
    return next;
  });

  /** One request for the whole selection, never one per row. */
  const runBulk = (patch: BulkPatch, label: string) => {
    const ids = [...selected];
    setBulkBusy(true);
    api.bulkFeedback(ids, patch)
      .then(({ updated }) => {
        // `updated` counts the rows that actually moved and can legitimately
        // be fewer than were selected: the server skips a row that already
        // held the value, and one that has been deleted since the page loaded.
        toast.success(updated === ids.length
          ? `Set ${label} on ${updated} ${updated === 1 ? 'item' : 'items'}`
          : `Set ${label} on ${updated} of ${ids.length} — the rest already had it or are gone`);
        setSelected(NO_SELECTION);
        // Refetched rather than patched in: the status counts, the total and
        // which rows still match all move, and the response is the only
        // honest source for the whole-table counts.
        load();
        // Release notes are built from Fixed rows alone, so a bulk status
        // change can have taken rows into or out of them.
        if (patch.status) loadNotes();
      })
      .catch(err => toast.error(errorMessage(err, 'Could not apply the change')))
      .finally(() => setBulkBusy(false));
  };

  const askBulk = (patch: BulkPatch, label: string) => {
    if (selected.size > BULK_CONFIRM_OVER) {
      setConfirmBulk({ patch, label });
      return;
    }
    runBulk(patch, label);
  };

  /**
   * The whole filtered match as a CSV file.
   *
   * Fetched as a blob and saved from an object URL rather than opened as an
   * <a href>: a link carries no Authorization header, and AccessGuard rejects
   * every /api/admin/* request without one, so it would download a 401 page.
   * Putting the token in the query string instead was considered and rejected
   * — it would leave a 30-day admin credential in browser history, access
   * logs and Referer headers.
   *
   * api.feedbackExportBlob drops the paging on the way out. An export is the
   * match, not the fifty rows that happen to be on screen; the sort is kept,
   * so the file arrives in the order the table was showing.
   */
  const exportCsv = () => {
    setExporting(true);
    api.feedbackExportBlob(asRequest(query))
      .then(blob => {
        const href = URL.createObjectURL(blob);
        const link = document.createElement('a');
        link.href = href;
        link.download = exportFileName();
        link.click();
        // Revoked, or the blob stays in memory for the life of the document.
        URL.revokeObjectURL(href);
        toast.success('Export downloaded');
      })
      .catch(err => blobErrorMessage(err, 'Could not export the feedback').then(toast.error))
      .finally(() => setExporting(false));
  };

  // Recomputed from the rows rather than taken from the server, so a build
  // number typed a moment ago is offered straight away.
  const versions = useMemo(
    () =>
      [...new Set(
        fixed
          .filter(i => i.fixed_in)
          .map(i => i.fixed_in as string),
      )].sort((a, b) => b.localeCompare(a, undefined, { numeric: true })),
    [fixed],
  );
  const selectedVersion = versions.includes(version) ? version : versions[0] ?? '';

  const notes = useMemo(() => {
    const lines = fixed
      .filter(i => i.fixed_in === selectedVersion)
      .map(i => `• ${oneLine(i.text)}`);
    return `Based on tester feedback:\n${lines.join('\n')}`;
  }, [fixed, selectedVersion]);

  const copyNotes = () => {
    navigator.clipboard.writeText(notes)
      .then(() => toast.success('Copied'))
      .catch(() => toast.error('Could not copy to the clipboard'));
  };

  const assigneeNames = useMemo(
    () => new Map(assignees.map(a => [a.email, a.user_name || a.email])),
    [assignees],
  );

  const hasFilter = FILTER_KEYS.some(key => query[key] !== '');
  // The status segment counts too: a Clear that left the list narrowed to
  // Fixed would be claiming to have cleared something it had not.
  const anyFilter = hasFilter || query.status !== 'All';

  const allCount = Object.values(counts).reduce((sum, n) => sum + n, 0);
  const pageCount = lastPageOf(shown.total, shown.page_size);

  // "Showing 0–0 of 0" states a range that does not exist and "1–1 of 1" reads
  // badly, the same two cases Users.tsx spells out.
  const rangeLabel = shown.total === 0
    ? 'No feedback to show'
    : shown.total === 1
      ? '1 item'
      : `Showing ${(shown.page - 1) * shown.page_size + 1}–${
          Math.min(shown.page * shown.page_size, shown.total)} of ${shown.total} items`;

  // "No feedback yet" is a claim about the table, so it comes from the
  // whole-table counts; a zero `total` only means this filter matched nothing.
  const emptyMessage = allCount === 0
    ? 'No feedback yet.'
    : hasFilter
      ? 'No feedback matches these filters.'
      : query.status === 'All'
        ? 'No feedback matches this filter.'
        : `No feedback marked ${query.status}.`;

  return (
    <div>
      <div className="page-header">
        <div>
          <h1>Tester feedback</h1>
          <p>Sent from the app's Send feedback form. Set a status on each; mark fixes with the build they shipped in.</p>
        </div>
        {/* Counts are whole-table on purpose, so these read the same however
            the list is filtered or paged. The chip sends the status to the
            server; "All" sends none. */}
        <div className="seg">
          <button
            className={query.status === 'All' ? 'active' : ''}
            onClick={() => filterBy({ status: 'All' })}
          >
            All ({allCount})
          </button>
          {STATUSES.map(s => (
            <button
              key={s}
              className={query.status === s ? 'active' : ''}
              onClick={() => filterBy({ status: s })}
            >
              {s} ({counts[s] ?? 0})
            </button>
          ))}
        </div>
      </div>

      <div className="panel">
        {/* Every control here only changes the query and asks again: the
            database does the filtering. Nothing filters `items`, which is one
            page — doing that would hide rows from the page while leaving the
            thousands of other matching rows just as unreachable. The bar
            stays put through a failed load, so the filter that is narrowing
            the list is always the one on screen. */}
        <div className="panel-head" style={{ justifyContent: 'flex-start' }}>
          <div className="input-icon-wrap" style={{ flex: '1 1 180px', minWidth: 160, maxWidth: 300 }}>
            <Search size={15} />
            <input
              className="input"
              placeholder="Search feedback or screen…"
              value={query.q}
              onChange={e => filterBy({ q: e.target.value })}
            />
          </div>
          <select
            className="input"
            style={{ width: 128 }}
            aria-label="Filter by kind"
            value={query.kind}
            onChange={e => filterBy({ kind: e.target.value })}
          >
            <option value="">Any kind</option>
            {withCurrent(KINDS, query.kind).map(k => <option key={k} value={k}>{k}</option>)}
          </select>
          <select
            className="input"
            style={{ width: 128 }}
            aria-label="Filter by priority"
            value={query.priority}
            onChange={e => filterBy({ priority: e.target.value })}
          >
            <option value="">Any priority</option>
            {withCurrent(FEEDBACK_PRIORITIES, query.priority)
              .map(p => <option key={p} value={p}>{p}</option>)}
          </select>
          <select
            className="input"
            style={{ width: 134 }}
            aria-label="Filter by severity"
            value={query.severity}
            onChange={e => filterBy({ severity: e.target.value })}
          >
            <option value="">Any severity</option>
            {withCurrent(FEEDBACK_SEVERITIES, query.severity)
              .map(s => <option key={s} value={s}>{s}</option>)}
          </select>
          <select
            className="input"
            style={{ width: 150 }}
            aria-label="Filter by assignee"
            value={query.assignee}
            onChange={e => filterBy({ assignee: e.target.value })}
          >
            <option value="">Anyone</option>
            {withCurrent([...assigneeNames.keys()], query.assignee).map(email => (
              <option key={email} value={email}>{assigneeNames.get(email) ?? email}</option>
            ))}
          </select>
          {FACET_FILTERS.map(f => (
            <select
              key={f.key}
              className="input"
              style={{ width: 140 }}
              aria-label={`Filter by ${f.key.replace(/_/g, ' ')}`}
              value={query[f.key]}
              onChange={e => filterBy({ [f.key]: e.target.value })}
            >
              <option value="">{f.any}</option>
              {withCurrent(facets[f.key], query[f.key])
                .map(v => <option key={v} value={v}>{v}</option>)}
            </select>
          ))}
          {/* Each bound is a plain date; the server covers the whole of the
              closing day, so "to 1 May" includes 1 May. */}
          <div style={{ display: 'flex', flexWrap: 'wrap', alignItems: 'center', gap: 6 }}>
            <input
              className="input"
              type="date"
              style={{ width: 140, colorScheme: 'dark' }}
              aria-label="From date"
              title="Sent on or after"
              value={query.from}
              max={query.to || undefined}
              onChange={e => filterBy({ from: e.target.value })}
            />
            <span style={{ color: 'var(--faint)', fontSize: '0.8rem' }}>to</span>
            <input
              className="input"
              type="date"
              style={{ width: 140, colorScheme: 'dark' }}
              aria-label="To date"
              title="Sent on or before"
              value={query.to}
              min={query.from || undefined}
              onChange={e => filterBy({ to: e.target.value })}
            />
          </div>
          {anyFilter && (
            <button
              className="btn btn-ghost btn-sm"
              onClick={() => filterBy({ ...NO_FILTERS, status: 'All' })}
            >
              Clear filters
            </button>
          )}
          {/* Last in the bar rather than up beside the heading, because what
              it exports is whatever the controls to its left select. */}
          <button
            className="btn btn-ghost btn-sm"
            style={{ marginLeft: 'auto' }}
            disabled={exporting}
            onClick={exportCsv}
            title={anyFilter
              ? 'Download every row matching these filters, not just this page'
              : 'Download every row, not just this page'}
          >
            <Download size={15} /> {exporting ? 'Exporting…' : 'Export CSV'}
          </button>
        </div>

        {selected.size > 0 && (
          /* One request for the whole selection — see api.bulkFeedback. The
             count says "on this page" because that is all the header checkbox
             can reach: a selection cannot span pages, since the ids would no
             longer be on screen to untick. */
          <div style={{
            display: 'flex', flexWrap: 'wrap', gap: 8, alignItems: 'center',
            padding: '12px 20px', borderBottom: '1px solid var(--border)',
            background: 'var(--accent-tint)',
          }}>
            <strong style={{ fontSize: '0.85rem' }}>
              {selected.size} selected on this page
            </strong>
            <select
              className="input"
              style={{ width: 142 }}
              aria-label="Set a status on the selected rows"
              disabled={bulkBusy}
              value=""
              onChange={e => {
                const next = e.target.value;
                if (next) askBulk({ status: next as FeedbackStatus }, `status ${next}`);
              }}
            >
              <option value="">Set status…</option>
              {STATUSES.map(s => <option key={s} value={s}>{s}</option>)}
            </select>
            <select
              className="input"
              style={{ width: 142 }}
              aria-label="Set a priority on the selected rows"
              disabled={bulkBusy}
              value=""
              onChange={e => {
                const next = e.target.value;
                if (next) askBulk({ priority: next }, `priority ${next}`);
              }}
            >
              <option value="">Set priority…</option>
              {FEEDBACK_PRIORITIES.map(p => <option key={p} value={p}>{p}</option>)}
            </select>
            <select
              className="input"
              style={{ width: 160 }}
              aria-label="Assign the selected rows"
              disabled={bulkBusy}
              value=""
              onChange={e => {
                const next = e.target.value;
                if (!next) return;
                // null, not "": for every other field "" clears it, but the
                // assignee picker's "nobody" is an explicit null server-side.
                if (next === UNASSIGN) askBulk({ assignee_email: null }, 'no assignee');
                else askBulk({ assignee_email: next }, `assignee ${assigneeNames.get(next) ?? next}`);
              }}
            >
              <option value="">Assign to…</option>
              {assignees.map(a => (
                <option key={a.email} value={a.email}>{a.user_name || a.email}</option>
              ))}
              <option value={UNASSIGN}>Nobody</option>
            </select>
            <button
              className="btn btn-ghost btn-sm"
              disabled={bulkBusy}
              onClick={() => setSelected(NO_SELECTION)}
            >
              Clear selection
            </button>
          </div>
        )}

        {loading ? (
          <div className="spinner" />
        ) : loadError ? (
          <LoadError message={loadError} onRetry={() => { setLoading(true); load(); }} />
        ) : (<>
          {items.length === 0 ? (
            <div className="empty-state">
              <Inbox size={32} />
              <p>{emptyMessage}</p>
            </div>
          ) : (
            /* Capped like the audit and issues tables: a hundred-row page is
               still taller than the viewport and would push Release notes off
               the screen. */
            <div className="table-wrap panel-scroll">
              <table>
                <thead>
                  <tr>
                    <th style={{ width: 34, paddingRight: 0 }}>
                      <input
                        type="checkbox"
                        checked={allOnPage}
                        // Mixed is its own state: with three of fifty rows
                        // ticked, an empty box invites a click that selects
                        // all fifty and a full one invites the opposite.
                        ref={el => { if (el) el.indeterminate = !allOnPage && someOnPage; }}
                        onChange={() => setSelected(allOnPage ? NO_SELECTION : new Set(pageIds))}
                        aria-label={`Select the ${items.length} rows on this page`}
                        title={`Select all ${items.length} on this page (not the whole table)`}
                        style={{ accentColor: 'var(--accent)', cursor: 'pointer', width: 15, height: 15 }}
                      />
                    </th>
                    <SortHeader label="Date" column="created_at" sort={query.sort} order={query.order} onSort={sortBy} />
                    <SortHeader label="Kind" column="kind" sort={query.sort} order={query.order} onSort={sortBy} />
                    <th>Feedback</th>
                    <SortHeader label="Priority" column="priority" sort={query.sort} order={query.order} onSort={sortBy} />
                    <SortHeader label="Severity" column="severity" sort={query.sort} order={query.order} onSort={sortBy} />
                    <SortHeader label="Version · device" column="app_version" by="app version" sort={query.sort} order={query.order} onSort={sortBy} />
                    <th>From</th>
                    <SortHeader label="Status" column="status" sort={query.sort} order={query.order} onSort={sortBy} />
                    {/* Plain headers: neither stamp is in the server's sort
                        allow-list (_FEEDBACK_SORTS), and sorting one page of
                        them here would claim to have ordered the rest. */}
                    <th title="From the report arriving to the first admin change">Response</th>
                    <th title="From the report arriving to it reaching Fixed or Won't fix">Resolution</th>
                    <th>Fixed in</th>
                    <th>Note</th>
                  </tr>
                </thead>
                <tbody>
                  {items.map(item => (
                    <tr
                      key={item.id}
                      style={{ cursor: 'pointer' }}
                      onClick={e => {
                        // The checkbox and the inline status, build and note
                        // controls are the row's own UI: a click on one of
                        // those is an edit, not a request to open the row.
                        if ((e.target as HTMLElement).closest('input, select, textarea, button, a, label')) return;
                        // Nor is finishing a drag over the message a request
                        // to open it: the widest column on this page is text
                        // people copy out of, and that gesture ends in a
                        // click on the row like any other.
                        if (window.getSelection()?.toString()) return;
                        openDetail(item.id);
                      }}
                    >
                      <td style={{ paddingRight: 0 }}>
                        <input
                          type="checkbox"
                          checked={selected.has(item.id)}
                          onChange={() => toggleRow(item.id)}
                          aria-label={`Select feedback #${item.id}`}
                          style={{ accentColor: 'var(--accent)', cursor: 'pointer', width: 15, height: 15 }}
                        />
                      </td>
                      <td style={{ whiteSpace: 'nowrap' }}>
                        {/* The row opens on a click anywhere in it, which a
                            keyboard cannot do; this is the same action as a
                            real control, so there is one focus stop per row
                            rather than a tabIndex on the <tr> itself. Kept in
                            --muted: fifty accent-coloured dates would shout
                            over the feedback they are dated. */}
                        <button
                          type="button"
                          className="link-btn"
                          style={{ color: 'var(--muted)', fontWeight: 400 }}
                          aria-label={`Open feedback #${item.id}, ${shortDate(item.created_at)}`}
                          title={item.created_at}
                          onClick={() => openDetail(item.id)}
                        >
                          {shortDate(item.created_at)}
                        </button>
                      </td>
                      <td>
                        <span className={`badge ${KIND_BADGE[item.kind] ?? 'badge-neutral'}`}>{item.kind}</span>
                      </td>
                      <td style={{ minWidth: 260, maxWidth: 420, whiteSpace: 'pre-wrap', wordBreak: 'break-word' }}>
                        {item.text}
                        {item.screen && (
                          <div style={{ fontSize: '0.75rem', color: 'var(--faint)', marginTop: 4 }}>
                            on {item.screen}
                          </div>
                        )}
                      </td>
                      <LevelCell value={item.priority} colors={PRIORITY_COLOR} />
                      <LevelCell value={item.severity} colors={SEVERITY_COLOR} />
                      <td style={{ whiteSpace: 'nowrap' }}>
                        {item.app_version} · {item.device_model}
                        <div style={{ fontSize: '0.75rem', color: 'var(--muted)' }}>
                          {item.platform} {item.os_version}
                        </div>
                      </td>
                      <td style={{ color: 'var(--muted)' }}>{item.from_account ? 'Account' : 'Guest'}</td>
                      <td>
                        <select
                          className="input"
                          style={{ width: 120, padding: '6px 10px' }}
                          value={item.status}
                          onChange={e => save(item, { status: e.target.value as FeedbackStatus })}
                        >
                          {STATUSES.map(s => <option key={s} value={s}>{s}</option>)}
                        </select>
                      </td>
                      <SlaCell
                        from={item.created_at}
                        to={item.first_response_at}
                        none="Nobody has responded to this yet"
                      />
                      <SlaCell
                        from={item.created_at}
                        to={item.resolved_at}
                        none="Not resolved yet"
                      />
                      <td>
                        <BlurInput
                          key={`fixed-${item.id}-${item.fixed_in ?? ''}`}
                          value={item.fixed_in}
                          placeholder="1.0.0+40"
                          width={110}
                          onSave={next => save(item, { fixed_in: next })}
                        />
                      </td>
                      <td>
                        <BlurInput
                          key={`note-${item.id}-${item.admin_note ?? ''}`}
                          value={item.admin_note}
                          placeholder="Note"
                          width={180}
                          onSave={next => save(item, { admin_note: next })}
                        />
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}

          {/* Footer markup follows Users.tsx so the two tables agree. It is
              inside this branch rather than beside it for the reason Users
              hides it on a failed load: after a failure the count is unknown,
              not zero. */}
          <div className="pagination">
            <span>{rangeLabel}</span>
            <div className="pages">
              <label style={{ display: 'flex', alignItems: 'center', gap: 6, marginRight: 6 }}>
                Per page
                <select
                  className="input"
                  style={{ width: 76, padding: '4px 8px' }}
                  value={query.page_size}
                  onChange={e => filterBy({ page_size: Number(e.target.value) })}
                >
                  {PAGE_SIZES.map(n => <option key={n} value={n}>{n}</option>)}
                </select>
              </label>
              {/* Both the disabled state and the step come from the page the
                  server last reported, never from the pending `query` — the same
                  fix Support.tsx carries, where this was found first. Reading
                  one from each made a second click before the first answer
                  arrived step twice: Next, Next on a two-page list asked for
                  page 3, got an empty table and bounced back off the clamp.
                  Stepping from `shown` makes that second click idempotent. */}
              <button
                className="btn btn-ghost btn-sm"
                disabled={shown.page <= 1}
                onClick={() => update({ page: shown.page - 1 })}
              >
                Previous
              </button>
              <button
                className="btn btn-ghost btn-sm"
                disabled={shown.page >= pageCount}
                onClick={() => update({ page: shown.page + 1 })}
              >
                Next
              </button>
            </div>
          </div>
        </>)}
      </div>

      <div className="panel" style={{ marginTop: 16 }}>
        <div className="panel-head">
          <h2>Release notes</h2>
          {versions.length > 0 && (
            <select
              className="input"
              style={{ width: 160 }}
              value={selectedVersion}
              onChange={e => setVersion(e.target.value)}
            >
              {versions.map(v => <option key={v} value={v}>{v}</option>)}
            </select>
          )}
        </div>
        <div className="panel-body">
          {notesError ? (
            <LoadError message={notesError} onRetry={loadNotes} />
          ) : versions.length === 0 ? (
            <p style={{ color: 'var(--muted)', margin: 0 }}>
              Mark items Fixed with a build number to build release notes.
            </p>
          ) : (
            <div style={{ display: 'grid', gap: 8 }}>
              <textarea className="input" readOnly rows={6} value={notes} />
              {/* One page of fixes is as much as the list endpoint will give,
                  so say so rather than let a short note look complete. */}
              {fixedTotal > fixed.length && (
                <p style={{ color: 'var(--muted)', fontSize: '0.78rem', margin: 0 }}>
                  Built from the {fixed.length} most recent fixes of {fixedTotal}.
                </p>
              )}
              <div>
                <button className="btn btn-primary" onClick={copyNotes}>
                  <Copy size={15} /> Copy
                </button>
              </div>
            </div>
          )}
        </div>
      </div>

      {detailId !== null && (
        <DetailDrawer
          id={detailId}
          detail={detail}
          error={detailError}
          assigneeNames={assigneeNames}
          onClose={closeDetail}
          onOpen={openDetail}
          onRetry={() => loadDetail(detailId)}
          onSave={save}
        />
      )}

      {/* Asked only past BULK_CONFIRM_OVER rows: confirming every three-row
          change would train people to click through this one too. */}
      <ConfirmDialog
        isOpen={confirmBulk !== null}
        title="Apply to the whole selection?"
        message={confirmBulk
          ? `Set ${confirmBulk.label} on ${selected.size} items? A bulk change has no single undo.`
          : ''}
        confirmLabel="Apply"
        danger={false}
        onConfirm={() => {
          const asked = confirmBulk;
          setConfirmBulk(null);
          if (asked) runBulk(asked.patch, asked.label);
        }}
        onCancel={() => setConfirmBulk(null)}
      />
    </div>
  );
}
