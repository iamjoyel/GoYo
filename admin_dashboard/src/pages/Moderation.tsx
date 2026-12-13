import {
  createContext, useCallback, useContext, useEffect, useMemo, useRef, useState,
} from 'react';
import type { ChangeEvent, CSSProperties, ReactNode } from 'react';
import { useNavigate, useParams, useSearchParams } from 'react-router-dom';
import { ClipboardList, ImageOff, Paperclip, Search, Send, X } from 'lucide-react';
import {
  api, CASE_ACCOUNT_KINDS, CASE_SOLVED, CASE_PRIORITIES, CASE_STATUSES,
  errorMessage, imageUrl,
} from '../api';
import type {
  CaseAccountActionBody, CaseAccountKind, CaseBrief, CaseConversation, CaseDetail,
  CaseEventRow, CaseFieldsPatch, CaseFileMeta, CaseListResponse, CaseMessage,
  CaseMessageBody, CaseNote, CaseOwner, CaseParty, CasePhoto, CasePhotoAction,
  CasePhotoActionBody, CasePriority, CaseQuery, CaseRecord, CaseRow, CaseStatus,
  FeedbackAssignee, ReportCategory, SupportIdentity,
} from '../api';
import { AuthedImage } from '../components/AuthedImage';
import { ConfirmDialog } from '../components/ConfirmDialog';
import { Lightbox } from '../components/Lightbox';
import { LoadError } from '../components/LoadError';
import { Pagination } from '../components/Pagination';
import { usePerms } from '../components/perms-context';
import { useToast } from '../components/toast-context';
import { clampPage } from '../lib/pager';
import { pollWhileVisible } from '../lib/poll';

/**
 * The Moderation Centre: the reports travellers send about each other's spot
 * photos, gathered into cases an admin works through one at a time.
 *
 * This file is the list, and the case that opens beside it at
 * `/moderation/{id}` -- which `App.tsx` points back at this same component so
 * that opening a case never unmounts the queue it was opened from.
 *
 * The case view here is the overview an admin reads -- the reported photo,
 * the spot, the two travellers' records and the evidence that came with the
 * report -- the two conversations beneath it, one per party, and under those
 * the internal notes and the timeline, with the case's own fields -- status,
 * priority, assignee, escalating it and closing it as a duplicate -- in the
 * controls between the evidence and the conversations. The decision about the
 * PHOTO itself sits with the photo, directly under the state badge it reads,
 * and the actions on the owner's ACCOUNT sit under the two travellers'
 * panels, beneath the list of what is already in force on them.
 *
 * The filters mirror `admin_cases` in main.py exactly, because every one of
 * them is validated server-side and a value the route does not know is a 400,
 * not an empty list. Three of them contradict each other and are handled
 * below. Two of them -- the status and the priority -- live in the address
 * rather than in this page's state, because the notification bell links
 * straight to `?status=New` and `?priority=Urgent`.
 *
 * Both halves refresh themselves. The thing to keep in mind when touching
 * anything below is that this panel holds more unsent work than any other in
 * the dashboard -- two message drafts, four note boxes, the words a traveller
 * will be sent, a duration, a case reference -- and a refresh that cost an
 * admin any of it would be worse than being ten seconds stale. See the two
 * polling effects, `CaseHold`, and `loadDetail`'s `refresh`.
 */

/** A value that can be typed in but is not yet a date the server will take. */
const WHOLE_DAY = /^\d{4}-\d{2}-\d{2}$/;

/**
 * How long the open case and the queue go between refreshes.
 *
 * Two admins work this panel at once, so a case moves while somebody is
 * reading it: a colleague takes it, answers the reporter, or decides the
 * photo. The open case is the one being acted on and the one worth asking
 * about often; the queue is a list, and thirty seconds is the figure the
 * Support inbox settled on for the same question.
 */
const CASE_REFRESH_MS = 10_000;
const LIST_REFRESH_MS = 30_000;

/** `'all'` is this page's own word for "send no status at all". */
type StatusFilter = CaseStatus | 'open' | 'all';

/**
 * Every filter except the two the address carries.
 *
 * The status and the priority are deliberately absent: they are read from the
 * query string in render (see `statusAsked`), so there is no second copy of
 * them here to disagree with the link an admin arrived on.
 */
interface Filters {
  unassigned: boolean;
  mine: boolean;
  assignee: string;
  /** A category key. Never its label -- see the select below. */
  category: string;
  dateFrom: string;
  dateTo: string;
  q: string;
}

const EMPTY: Filters = {
  unassigned: false, mine: false, assignee: '',
  category: '', dateFrom: '', dateTo: '', q: '',
};

/**
 * The status and the priority as the address gives them, or no filter at all.
 *
 * These two are in the query string because the notification bell links to
 * `/moderation?status=New` and `/moderation?priority=Urgent`: a link that
 * landed on an unfiltered queue would be a control that looked like it had
 * filtered and had not.
 *
 * A value the route does not know is a 400 and not an empty list, so anything
 * else is ignored here rather than sent -- silently, because a hand-typed
 * address is not a thing to interrupt an admin about. `find` rather than a
 * cast, so an unknown string cannot be typed into a union it is not in, which
 * is exactly how a `?status=Pending` would otherwise reach the route.
 */
const statusAsked = (asked: string | null): StatusFilter =>
  asked === 'open' ? 'open' : (CASE_STATUSES.find(s => s === asked) ?? 'all');

const priorityAsked = (asked: string | null): CasePriority | '' =>
  CASE_PRIORITIES.find(p => p === asked) ?? '';

/**
 * How a change in flight holds the open case's refresh.
 *
 * A context rather than a prop threaded down through `CaseView`: five
 * controls in this file write to the case, they sit two and three components
 * deep, and `usePerms` and `useToast` already reach them this way. The
 * default hands the promise straight back, so a control rendered without this
 * page around it still works.
 */
type Hold = <T>(work: Promise<T>) => Promise<T>;
const CaseHold = createContext<Hold>(work => work);

const timeAgo = (iso: string | null | undefined) => {
  if (!iso) return '—';
  const then = new Date(iso).getTime();
  if (Number.isNaN(then)) return iso;
  const mins = Math.floor((Date.now() - then) / 60000);
  if (mins < 1) return 'just now';
  if (mins < 60) return `${mins}m ago`;
  const hrs = Math.floor(mins / 60);
  if (hrs < 24) return `${hrs}h ago`;
  return `${Math.floor(hrs / 24)}d ago`;
};

/**
 * The status, in the admin's own words.
 *
 * `CaseRow` deliberately carries no `status_label`, and this page deliberately
 * does not reinvent one. The server's `CASE_STATUS_LABELS` is what travellers
 * are told, and it is lossy on purpose: "Action Required" and "Under Review"
 * both read as "Under review" there, because a traveller has no business
 * knowing which side of the case is being waited on. An admin triaging a queue
 * needs exactly that distinction, so the raw status is what this table shows.
 * Anyone tempted to "improve" these into friendlier wording would be deleting
 * information from the one screen that needs it.
 */
const statusBadge = (status: CaseStatus) => {
  if (status === 'Action Required') return 'badge badge-danger';
  if (status === 'Under Review' || status === 'Awaiting More Information') return 'badge badge-warning';
  if (status === 'Resolved') return 'badge badge-success';
  if (status === 'New') return 'badge badge-accent';
  return 'badge badge-neutral';
};

const priorityBadge = (priority: CasePriority) =>
  priority === 'Urgent' ? 'badge badge-danger'
    : priority === 'High' ? 'badge badge-warning'
      : 'badge badge-neutral';

/**
 * What the reported photo's state means, said in the panel's own words.
 *
 * Takes a `string` rather than `CasePhoto['state']` on purpose. The server
 * collapses `moderation_status` through a mapping whose default passes an
 * unrecognised value straight through, so those three members describe
 * today's column and are not a promise about tomorrow's -- and typing the
 * parameter as the union would make the `default` branch unreachable, which
 * is precisely the branch that has to exist. A value nobody mapped reads as
 * one; a blank badge beside a photo somebody is about to decide on would be
 * the worst possible way to say it.
 */
const photoState = (state: string) => {
  switch (state) {
    case 'visible': return { label: 'Visible in the app', badge: 'badge badge-success' };
    case 'held': return { label: 'Held — not in the app', badge: 'badge badge-warning' };
    case 'hidden': return { label: 'Hidden', badge: 'badge badge-danger' };
    default: return { label: `Unknown state (${state})`, badge: 'badge badge-neutral' };
  }
};

/** The muted voice the other pages use for a line about the thing above it. */
const QUIET: CSSProperties = { fontSize: 12, color: 'var(--muted)' };

/** AuthedImage's own tile, so a file whose bytes are gone leaves the grid
 *  even rather than a hole where a thumbnail would have been. */
const GONE_TILE: CSSProperties = {
  width: 140, height: 140, display: 'flex', flexDirection: 'column',
  alignItems: 'center', justifyContent: 'center', gap: 6, padding: 10,
  textAlign: 'center', borderRadius: 'var(--radius-sm)', background: 'var(--surface-3)',
  border: '1px solid var(--border)', fontSize: '0.76rem', lineHeight: 1.3,
  color: 'var(--faint)',
};

/* Stripped back to the picture, as on AuthedImage: the button is here so a
   keyboard can open the viewer, not to frame the image a second time. */
const PICTURE_BUTTON: CSSProperties = {
  padding: 0, border: 'none', background: 'none', cursor: 'pointer',
  display: 'block', lineHeight: 0, marginTop: 6,
};

const THUMB: CSSProperties = {
  width: 180, maxWidth: '100%', borderRadius: 'var(--radius-sm)', display: 'block',
};

const SOLVED: readonly CaseStatus[] = CASE_SOLVED;

/**
 * `SUPPORT_FILES_PER_MESSAGE`, mirrored from the server.
 *
 * The route refuses the fourth attachment with a 400, after the admin has
 * already picked and uploaded it. Knowing the cap here lets the control stop
 * offering instead, which is the difference between "you may attach three"
 * and "that one was wasted".
 */
const FILES_PER_MESSAGE = 3;

/**
 * `CASE_NOTE_MAX`, mirrored from the server.
 *
 * `_case_note_text` refuses a longer note with a 400 -- after the admin has
 * written the whole thing. The box stopping at the cap is the difference
 * between "that is as long as a note goes" and a paragraph lost to a toast.
 */
const NOTE_MAX = 2000;

/**
 * `SUPPORT_MAX_LEN`, mirrored from the server.
 *
 * `_support_text` refuses a longer message with a 400 rather than cutting it,
 * so the box stops where the route does. The same figure the composer below
 * holds, and the same reason.
 */
const MESSAGE_MAX = 2000;

/**
 * The reason's bounds from `_issue_moderation_action`, mirrored.
 *
 * The route answers 422 "Write a reason the person will understand." to
 * anything shorter than ten characters, and that reason is not an internal
 * note -- it is posted to the owner in their conversation about this case. So
 * the minimum is enforced on the page rather than left to the server: the
 * alternative is a paragraph written to a person and lost to a toast.
 */
const REASON_MIN = 10;
const REASON_MAX = 1000;

/**
 * `WARNING_DAYS`, mirrored from the server.
 *
 * A warning with no duration expires after this many days instead of lasting
 * until revoked, which is why the group below says so and sends no `days`
 * with one. See `AccountActions`.
 */
const WARNING_DAYS = 30;

/** `duration_days`' upper bound: past this the route answers 422 "Duration
 *  out of range", and the shortest it takes is one day. */
const DAYS_MAX = 3650;

/** Both conversations, in the order an admin reads them. */
const PARTIES: readonly CaseParty[] = ['reporter', 'owner'];

/** The tabs, named as the panels above them are. */
const PARTY_TAB: Record<CaseParty, string> = { reporter: 'Reporter', owner: "Photo's owner" };

/** The same two inside a sentence: "write to the photo's owner". */
const PARTY_WORD: Record<CaseParty, string> = { reporter: 'reporter', owner: "photo's owner" };

/* The bubbles the Support inbox uses, for the contrast reasons written out
   beside them there: --accent is a mid blue, so white on it is 3.68:1 and
   under AA, and the outgoing bubble takes the near-black page colour
   instead. Repeated as inline styles rather than lifted into a class,
   because `index.css` has no rule for a chat transcript and inventing one
   here would leave two places to keep in step with Support. */
const BUBBLE: CSSProperties = {
  maxWidth: '78%', padding: '9px 13px', borderRadius: 14, fontSize: 13,
};
const OUT_BUBBLE: CSSProperties = { ...BUBBLE, background: 'var(--accent)', color: 'var(--bg)' };
const IN_BUBBLE: CSSProperties = { ...BUBBLE, background: 'var(--surface-3)', color: 'var(--text)' };

/** Centred and quiet: the server's own line, which nobody said. */
const SYSTEM_LINE: CSSProperties = {
  textAlign: 'center', fontSize: 11, color: 'var(--faint)', margin: '8px 0',
};

/** Who wrote it and when, under the words. */
const BUBBLE_FOOT: CSSProperties = { fontSize: 10, opacity: 0.7, marginTop: 4 };

/**
 * A loaded case, kept beside the id it was loaded for.
 *
 * There is no `loading` member: wanting a case with no result for it yet IS
 * loading, and a phase only an effect could set would be a setState in an
 * effect body and one more thing able to disagree with the address bar.
 * Comparing the two in render also keeps the previous case off the screen
 * while the next one is in flight -- the pairing of one case's header with
 * another's panels is unreachable rather than raced away.
 */
type Opened =
  | { id: number; phase: 'loaded'; detail: CaseDetail }
  | { id: number; phase: 'failed'; message: string };

export function Moderation() {
  const toast = useToast();
  const navigate = useNavigate();
  const { id: routeId } = useParams();
  const [params, setParams] = useSearchParams();
  // Read in render rather than copied into state. The address is the only
  // copy of these two, so there is nothing to keep in step with it -- and
  // state seeded from the URL would need an effect to re-seed it when the
  // bell linked here again, which is a setState in an effect body and a
  // filter that outlives the link that set it.
  const status = statusAsked(params.get('status'));
  const priority = priorityAsked(params.get('priority'));
  /** Every other filter, which the address does not carry. */
  const [filters, setFilters] = useState<Filters>(EMPTY);
  const [page, setPage] = useState(1);
  /** What is in the search box, before the pause that turns it into a filter. */
  const [typed, setTyped] = useState('');
  const [list, setList] = useState<CaseListResponse | null>(null);
  const [categories, setCategories] = useState<ReportCategory[]>([]);
  const [assignees, setAssignees] = useState<FeedbackAssignee[]>([]);
  /** The sender names a reply may go out under, loaded once for the page
   *  rather than per case: they are the panel's, not a case's. */
  const [identities, setIdentities] = useState<SupportIdentity[]>([]);
  const [error, setError] = useState('');
  // Set by the controls that change the query, cleared by the answer: the rows
  // on screen are dimmed while they still belong to the previous filter.
  const [loading, setLoading] = useState(false);
  /** Only the newest request may write: see `load`. */
  const requestSeq = useRef(0);
  /** How many changes to the open case are in flight; see `CaseHold`. */
  const changing = useRef(0);
  const [opened, setOpened] = useState<Opened | null>(null);
  /**
   * The detail column's own guard, deliberately not the list's.
   *
   * The two races are unrelated -- a filter change and a case being opened
   * are different requests on different endpoints -- and one counter shared
   * between them would let a list answer invalidate a case fetch that was
   * still the current one, and the other way round.
   */
  const detailSeq = useRef(0);

  // `/moderation/abc`, `/moderation/0` and `/moderation/1.5` are addresses no
  // case can have. Resolved here rather than sent: `Number('abc')` is NaN, and
  // a NaN in the path is a 422 from the route -- and, worse, a NaN never
  // compares equal to itself, so a result keyed by it could never be matched
  // to the address that asked for it and the column would spin for good.
  const asked = routeId === undefined ? null : Number(routeId);
  const caseId = asked !== null && Number.isInteger(asked) && asked > 0 ? asked : null;

  const query = useMemo<CaseQuery>(() => {
    // Built key by key rather than spread-and-blank, so a filter that is off
    // is absent from the URL instead of present and empty. The three
    // contradictory ones cannot all be set -- the handlers below see to that.
    const built: CaseQuery = { page };
    if (status !== 'all') built.status = status;
    if (priority) built.priority = priority;
    if (filters.category) built.category = filters.category;
    if (filters.assignee) built.assignee = filters.assignee;
    if (filters.unassigned) built.unassigned = true;
    // No address for `mine`: the route resolves the acting admin from the
    // token, so the panel never has to put one in a query string.
    if (filters.mine) built.mine = true;
    // A half-typed `<input type="date">` is a 400 from the route, not an
    // ignored filter, so only a whole date is ever sent.
    if (WHOLE_DAY.test(filters.dateFrom)) built.date_from = filters.dateFrom;
    if (WHOLE_DAY.test(filters.dateTo)) built.date_to = filters.dateTo;
    if (filters.q) built.q = filters.q;
    return built;
  }, [filters, page, priority, status]);

  /**
   * One load, which only the newest request is allowed to finish.
   *
   * Without the sequence guard the search box races itself: typing "GY-A" and
   * then "GY-AB" leaves two requests in flight, and if the first answers last
   * the table fills with results for a query the admin has already moved past
   * -- with the box showing the newer text, so nothing on screen says why.
   * The same applies to a filter click while a slower one is still out.
   */
  const load = useCallback((refresh = false) => {
    const seq = ++requestSeq.current;
    return api.cases(query)
      .then(res => {
        if (seq !== requestSeq.current) return;
        setList(res);
        setError('');
        setLoading(false);
        // A filter that shrinks the match while the admin sits on page 4 must
        // bring them back rather than keep asking for rows that cannot exist.
        const safe = clampPage(res.page, res.total, res.page_size);
        if (safe !== res.page) setPage(safe);
      })
      .catch(err => {
        if (seq !== requestSeq.current) return;
        setLoading(false);
        // Remembered, not only toasted: the toast fades, and an empty table
        // left behind would state a network failure as a fact about the queue.
        setError(errorMessage(err, 'Could not load the cases'));
        // A refresh says nothing: this list reloads itself every thirty
        // seconds, so one toast per failure would be two a minute for the
        // length of an outage -- the same call the Support inbox makes. The
        // remembered error above is on screen for as long as it is true.
        if (!refresh) toast.error(errorMessage(err, 'Could not load the cases'));
      });
  }, [query, toast]);

  // Refreshed rather than loaded once: a queue an admin leaves open is a
  // queue they expect to be looking at now. The first ask of each query is
  // the loud one; see `load`.
  useEffect(() => {
    let asked = false;
    return pollWhileVisible(() => { load(asked); asked = true; }, LIST_REFRESH_MS);
  }, [load]);

  /**
   * One case, which only the newest request is allowed to finish.
   *
   * An admin clicking down a queue leaves two detail requests in flight, and
   * if the first answers last the column fills with the case they have
   * already moved past. The `id` on the result is not enough by itself:
   * opening case 7, then 8, then 7 again leaves two requests for the SAME
   * case outstanding, and only the counter can tell the stale answer from
   * the fresh one.
   */
  const loadDetail = useCallback((which: number, refresh = false) => {
    const seq = ++detailSeq.current;
    return api.caseDetail(which)
      .then(found => {
        if (seq !== detailSeq.current) return;
        setOpened({ id: which, phase: 'loaded', detail: found });
      })
      .catch(err => {
        if (seq !== detailSeq.current) return;
        // A REFRESH that failed changes nothing on screen. There is a case
        // here already, and replacing it with a load error over one dropped
        // request would state a network failure as a fact about the case --
        // and it would unmount `CaseView`, which is where every unsent word
        // on this panel lives.
        if (refresh) return;
        // Remembered rather than only toasted, as the list's failure is: a
        // column left empty behind a faded toast says the case is empty.
        setOpened({ id: which, phase: 'failed', message: errorMessage(err, 'Could not load this case') });
      });
  }, []);

  /**
   * The open case, refreshed, and never over what the admin is doing.
   *
   * A tick that LANDS is safe by construction: `CaseView` is keyed by
   * `case.id`, which a refresh of the same case cannot change, so React keeps
   * the component and every draft inside it and only the data it renders is
   * replaced. Nothing in there derives a draft from the case.
   *
   * Nothing is asked for while a change is in flight. That change answers
   * with the whole case itself, and a refresh sent before it would answer
   * with the case as it was -- `replaceCase` bumps `detailSeq` so such an
   * answer is dropped either way, but a request that can only be stale is a
   * request not worth making.
   */
  useEffect(() => {
    if (caseId === null) return undefined;
    let asked = false;
    return pollWhileVisible(() => {
      const refresh = asked;
      asked = true;
      if (refresh && changing.current > 0) return;
      loadDetail(caseId, refresh);
    }, CASE_REFRESH_MS);
  }, [caseId, loadDetail]);

  /**
   * One change held, so the refresh above leaves it alone.
   *
   * `finally` rather than `then`: a refused change releases the refresh too,
   * and the control's own `.then` still runs after this one -- a timer cannot
   * fire between two microtasks, so the counter is back at nought before the
   * next tick can read it.
   */
  const hold = useCallback(<T,>(work: Promise<T>): Promise<T> => {
    changing.current += 1;
    return work.finally(() => { changing.current -= 1; });
  }, []);

  /**
   * The case as a change left it, which is the whole case.
   *
   * Every route that changes a case answers with `_admin_case_view`, so the
   * open case is REPLACED rather than patched field by field. A change writes
   * a timeline line as well as the field it was asked for -- and closing a
   * case as a duplicate also sets its status and may post a status line into
   * the reporter's conversation -- so a page that edited its own copy would be
   * stale about the record and about the record of how it got there, which is
   * the half an admin reads to decide what to do next.
   *
   * The detail counter is bumped with it, so a fetch for this same case that
   * is somehow still in flight cannot land on top of an answer we already
   * have. `loadDetail`'s own guard only ignores answers older than the newest
   * REQUEST, and this is not a request.
   */
  const replaceCase = useCallback((fresh: CaseDetail) => {
    detailSeq.current += 1;
    setOpened({ id: fresh.case.id, phase: 'loaded', detail: fresh });
  }, []);

  // The pickers, loaded once. None is remembered or toasted on failure, as on
  // Support: an empty picker offers nothing to choose from, which is no claim
  // about the cases either way. The sender names are here with the filters
  // because they belong to the panel and not to any one case -- fetched inside
  // the case view they would be re-fetched every time an admin opened the next
  // case in a queue.
  useEffect(() => {
    let live = true;
    api.reportCategories()
      .then(found => { if (live) setCategories(found); })
      .catch(() => {});
    api.feedbackAssignees()
      .then(found => { if (live) setAssignees(found); })
      .catch(() => {});
    api.supportIdentities()
      .then(found => { if (live) setIdentities(found); })
      .catch(() => {});
    return () => { live = false; };
  }, []);

  // Typing waits 300 ms before it becomes a query, so a search is one request.
  useEffect(() => {
    const timer = setTimeout(
      () => setFilters(f => (f.q === typed ? f : { ...f, q: typed })),
      300,
    );
    return () => clearTimeout(timer);
  }, [typed]);

  /**
   * The two filters the address carries.
   *
   * A status or priority chosen on the page is written BACK to the address, so
   * a filtered queue is a link an admin can send a colleague and the bell's
   * own links are addresses this page makes itself. `replace` and not a push:
   * four clicks down the status row would otherwise be four entries to walk
   * back out through before Back left the page at all.
   *
   * The search box, the dates, the category, the assignee and the two
   * assignment toggles stay out of it. An address rewritten on every keystroke
   * is the version of this nobody wants, and none of those five is worth
   * sending to anybody: a half-typed reference belongs to whoever typed it.
   */
  const narrow = (patch: { status?: StatusFilter; priority?: CasePriority | '' }) => {
    const next = new URLSearchParams(params);
    // Absent rather than empty: the query string says what is filtered, and
    // `?status=all` is a filter the route has never heard of. Anything else
    // already in there is left alone, including a value `statusAsked`
    // ignored -- the address is what somebody typed, not ours to tidy.
    if (patch.status === 'all') next.delete('status');
    else if (patch.status !== undefined) next.set('status', patch.status);
    if (patch.priority === '') next.delete('priority');
    else if (patch.priority !== undefined) next.set('priority', patch.priority);
    setLoading(true);
    setPage(1);
    setParams(next, { replace: true });
  };

  /** Any filter change starts again at page 1; the old page may not exist. */
  const filterBy = (patch: Partial<Filters>) => {
    setLoading(true);
    setFilters(f => ({ ...f, ...patch }));
    setPage(1);
  };

  // `unassigned`, `mine` and a chosen `assignee` are ANDed server-side, so any
  // two of them together match nothing -- a case cannot be both unassigned and
  // assigned to someone. The empty list that came back said nothing about why,
  // so choosing one of the three clears the other two here.
  const toggleMine = () =>
    filterBy({ mine: !filters.mine, unassigned: false, assignee: '' });
  const toggleUnassigned = () =>
    filterBy({ unassigned: !filters.unassigned, mine: false, assignee: '' });
  const chooseAssignee = (email: string) =>
    filterBy({ assignee: email, unassigned: false, mine: false });

  const turnPage = (next: number) => {
    setLoading(true);
    setPage(next);
  };

  // Whole-table counts, not this page's: the server groups over every case, so
  // these numbers stay put while an admin pages through a filter. A per-page
  // count would make the buttons flicker between pages of the same queue.
  const counts = list?.counts;
  const allCount = counts ? Object.values(counts).reduce((a, b) => a + b, 0) : 0;
  // `?? 0` for the same reason the buttons below carry it: the server does send
  // every status as a key (`counts = {s: 0 for s in CASE_STATUSES}`), but these
  // two lists are mirrors of each other and a mirror can drift -- a status added
  // here before the server has it would make this undefined, and `n + undefined`
  // is NaN. The segment would then read "Open (NaN)" beside six real figures.
  const openCount = counts
    ? CASE_STATUSES.reduce((n, s) => (SOLVED.includes(s) ? n : n + (counts[s] ?? 0)), 0)
    : 0;

  // `which`, not `id`: `id` is the open case's address in this scope. The
  // query string goes with it: the status and the priority live in the
  // address now, so a case opened from a filtered queue that dropped it would
  // leave the queue behind the case reloading unfiltered. A page the bell
  // landed on from outside is not carried -- `load`'s own `clampPage` brings
  // a page that no longer exists back to one that does.
  const search = params.toString();
  const open = (which: number) =>
    navigate(`/moderation/${which}${search ? `?${search}` : ''}`);

  /** A result, and only for the case the address names. */
  const shown = opened?.id === caseId ? opened : null;

  return (
    <div>
      <div className="page-header">
        <div>
          <h1>Moderation Centre</h1>
          <p>Reports on travellers' spot photos, gathered into cases to work through.</p>
        </div>
      </div>

      {/* The case opens *beside* the queue, never instead of it: an admin
          works down a filtered list, and a detail view that replaced it would
          make every case a round trip back through the filters. That is why
          `App.tsx` points both routes at this one component.

          The grid only appears once a case is open. Support's list is a 260px
          column of summaries and lives in this grid permanently; this one is
          an eight-column table, so with nothing selected it keeps the whole
          width rather than being squeezed to make room for a panel whose only
          content would be "pick a case". */}
      <div className={routeId === undefined ? undefined : 'list-detail-cols'}>
        <div className="panel">
          <div className="panel-head" style={{ justifyContent: 'flex-start' }}>
            <div className="seg" role="group" aria-label="Filter by status">
              <button className={status === 'all' ? 'active' : ''}
                      onClick={() => narrow({ status: 'all' })}>
                All ({allCount})
              </button>
              {/* "Open" is the route's own pseudo-status: every case that is not
                  Resolved, Rejected or Closed, in one filter. */}
              <button className={status === 'open' ? 'active' : ''}
                      onClick={() => narrow({ status: 'open' })}>
                Open ({openCount})
              </button>
              {CASE_STATUSES.map(s => (
                <button key={s} className={status === s ? 'active' : ''}
                        onClick={() => narrow({ status: s })}>
                  {s} ({counts?.[s] ?? 0})
                </button>
              ))}
            </div>
          </div>

          <div className="panel-head" style={{ justifyContent: 'flex-start' }}>
            <div className="seg" role="group" aria-label="Quick filters">
              <button className={priority === 'High' ? 'active' : ''}
                      aria-pressed={priority === 'High'}
                      onClick={() => narrow({ priority: priority === 'High' ? '' : 'High' })}>
                High priority
              </button>
              {priority !== '' && priority !== 'High' && (
                /* The bell links to `?priority=Urgent`, and the other three
                   priorities are ones the button above cannot say -- a filter
                   in force with nothing on screen saying so. This appears
                   only for them, and clears like its neighbour. */
                <button className="active" aria-pressed
                        onClick={() => narrow({ priority: '' })}>
                  {priority} priority
                </button>
              )}
              <button className={filters.unassigned ? 'active' : ''} aria-pressed={filters.unassigned}
                      onClick={toggleUnassigned}>
                Unassigned
              </button>
              <button className={filters.mine ? 'active' : ''} aria-pressed={filters.mine}
                      onClick={toggleMine}>
                Mine
              </button>
            </div>
            <div className="input-icon-wrap" style={{ flex: '1 1 200px', minWidth: 170, maxWidth: 300 }}>
              <Search size={15} />
              <input className="input" value={typed} onChange={e => setTyped(e.target.value)}
                     aria-label="Search cases"
                     placeholder="GY-ABC123, #12, account id, or a name…" />
            </div>
            {/* The option's value is the category key, which is what reports
                store and what the route matches; the label is only ever shown. */}
            <select className="input" style={{ width: 190 }} aria-label="Filter by category"
                    value={filters.category} onChange={e => filterBy({ category: e.target.value })}>
              <option value="">Any category</option>
              {categories.map(c => <option key={c.key} value={c.key}>{c.label}</option>)}
            </select>
            <select className="input" style={{ width: 180 }} aria-label="Filter by assignee"
                    value={filters.assignee} onChange={e => chooseAssignee(e.target.value)}>
              <option value="">Any assignee</option>
              {assignees.map(a => (
                <option key={a.email} value={a.email}>{a.user_name} ({a.email})</option>
              ))}
            </select>
            <input className="input" style={{ width: 150 }} type="date" aria-label="Cases from"
                   value={filters.dateFrom} onChange={e => filterBy({ dateFrom: e.target.value })} />
            <input className="input" style={{ width: 150 }} type="date" aria-label="Cases to"
                   value={filters.dateTo} onChange={e => filterBy({ dateTo: e.target.value })} />
          </div>

          {/* Wrapped, not passed: `onRetry` is a click handler, and the event
              it would hand `load` reads as the `refresh` flag -- which would
              make the one ask an admin made by hand the quiet one. */}
          {error ? <LoadError message={error} onRetry={() => load()} />
            : !list ? <div className="spinner" />
            : list.cases.length === 0 ? (
              <div className="empty-state">
                <ClipboardList size={32} />
                <p>No cases match these filters.</p>
              </div>
            ) : (<>
              <div className="table-wrap panel-scroll"
                   style={loading ? { opacity: 0.5 } : undefined} aria-busy={loading}>
                <table>
                  <thead>
                    <tr>
                      <th>Case</th><th>Spot</th><th>Category</th><th>Status</th>
                      <th>Priority</th><th>Assignee</th><th>Updated</th><th>Activity</th>
                    </tr>
                  </thead>
                  <tbody>
                    {list.cases.map(c => <Row key={c.id} row={c} onOpen={open} />)}
                  </tbody>
                </table>
              </div>
              {/* The size the SERVER paged by, not the mirrored constant: the
                  response carries it, `load`'s own clampPage already uses it,
                  and two sources for one number is one that can disagree with
                  the other about how many pages the queue has. */}
              <Pagination page={page} pageSize={list.page_size} total={list.total}
                          noun="case" onPage={turnPage} />
            </>)}
        </div>

        {routeId !== undefined && (
          <section className="panel" aria-label="Open case">
            {caseId === null ? (
              <div className="empty-state">
                <p>"{routeId}" is not a case number.</p>
              </div>
            ) : !shown ? (
              <div className="spinner" />
            ) : shown.phase === 'failed' ? (
              /* Cleared first, so the retry shows the spinner rather than
                 leaving the failure on screen until the answer lands. */
              <LoadError message={shown.message}
                         onRetry={() => { setOpened(null); loadDetail(caseId); }} />
            ) : (
              /* Keyed by the case, so moving to the next one in a queue
                 starts its conversations clean. Without it React keeps this
                 component's state across the swap -- and a half-written
                 message is addressed to the people in one particular case.
                 Carrying it into another is one Send away from telling the
                 wrong travellers something about themselves. */
              <CaseHold.Provider value={hold}>
                <CaseView key={shown.detail.case.id} detail={shown.detail}
                          identities={identities} assignees={assignees}
                          onChanged={replaceCase} onOpen={open} />
              </CaseHold.Provider>
            )}
          </section>
        )}
      </div>
    </div>
  );
}

function Row({ row, onOpen }: { row: CaseRow; onOpen: (id: number) => void }) {
  return (
    <tr
      style={{ cursor: 'pointer' }}
      onClick={e => {
        // The row's own button has already done this when the click was on it,
        // and a click that merely ends a drag over a name somebody is copying
        // is not a request to open anything. The same two guards the Safety
        // and Feedback tables carry, for the same reasons.
        if ((e.target as HTMLElement).closest('button, a, input, select, textarea, label')) return;
        if (window.getSelection()?.toString()) return;
        onOpen(row.id);
      }}
    >
      <td>
        {/* A real control, not a `tabIndex` on the `<tr>`: opening a case is
            the same action a button performs, so it is one -- and a row whose
            only way in was a click on the row could not be opened by keyboard
            at all. That exact finding has been fixed on this panel twice. */}
        <button
          type="button"
          className="link-btn"
          aria-label={`Open case ${row.label}, ${row.category_label}, ${row.status}`}
          onClick={() => onOpen(row.id)}
        >
          {row.label}
        </button>
      </td>
      <td>{row.place_name ?? '—'}</td>
      <td>{row.category_label}</td>
      <td><span className={statusBadge(row.status)}>{row.status}</span></td>
      <td><span className={priorityBadge(row.priority)}>{row.priority}</span></td>
      <td>{row.assignee_email ?? 'Unassigned'}</td>
      <td title={row.updated_at}>{timeAgo(row.updated_at)}</td>
      <td>
        {/* Only what there is: a column of zeroes reads as a column of work. */}
        <div className="row-actions" style={{ justifyContent: 'flex-start' }}>
          {row.evidence > 0 && (
            <span className="badge badge-neutral">{row.evidence} files</span>
          )}
          {row.unread > 0 && (
            <span className="badge badge-warning">{row.unread} unread</span>
          )}
          {row.evidence === 0 && row.unread === 0 && '—'}
        </div>
      </td>
    </tr>
  );
}

/** What the viewer is holding open, if anything. */
type Viewing =
  | { kind: 'photo'; src: string; alt: string }
  | { kind: 'evidence'; file: CaseFileMeta };

/**
 * One case: the reported photo, where it was taken, the two travellers'
 * records, what the reporter sent with the report, and the case's own fields.
 *
 * Nobody's address appears anywhere, and none is in the response to render.
 * A case names the people in it by username and account id -- `CaseAction` is
 * an `Omit<ModerationAction, 'subject_email'>` so that reaching for one is a
 * build error rather than a blank column -- because an admin reading a photo
 * report has no business learning either traveller's address. The assignee's
 * address is an admin's own and is labelled as such.
 */
function CaseView({ detail, identities, assignees, onChanged, onOpen }: {
  detail: CaseDetail;
  identities: SupportIdentity[];
  /** Today's active admins, loaded once for the page: the same list the
   *  queue's assignee filter offers, rather than a second fetch per case. */
  assignees: FeedbackAssignee[];
  /** Handed a change's answer, which is the whole case. */
  onChanged: (fresh: CaseDetail) => void;
  onOpen: (which: number) => void;
}) {
  const [viewing, setViewing] = useState<Viewing | null>(null);
  const {
    case: record, photo, place, reporter, owner, evidence, conversations, events, notes,
    duplicates, related,
  } = detail;

  // A public URL, so a plain <img> is the right thing -- and `imageUrl` is
  // what makes it safe: an absolute URL pointing anywhere but one of our own
  // origins comes back undefined rather than making the admin's browser fetch
  // from a stranger (audit 2026-11-07, A10). AuthedImage is for the evidence
  // below, whose bytes sit behind this admin's own credentials.
  const photoSrc = photo ? imageUrl(photo.image_url) : undefined;
  const photoAlt = `Reported photo at ${place ? place.name : 'a spot that is gone'}`;
  // Read once: narrowing `record.duplicate_of` does not survive into the
  // click handler below, and a `!` there would be a lie waiting to happen.
  const duplicateOf = record.duplicate_of;

  return (
    <>
      <div className="panel-head">
        <div style={{ minWidth: 0 }}>
          <h2>{record.case_ref ?? record.label}</h2>
          <span style={QUIET}>{record.category_label}</span>
        </div>
        {/* The raw status, for the reason the table gives: `status_label` is
            what the traveller is told and is lossy on purpose. */}
        <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
          <span className={statusBadge(record.status)}>{record.status}</span>
          <span className={priorityBadge(record.priority)}>{record.priority}</span>
        </div>
      </div>

      <div className="panel-body">
        <div style={{ ...QUIET, display: 'flex', gap: 14, flexWrap: 'wrap' }}>
          <span title={record.created_at}>Opened {timeAgo(record.created_at)}</span>
          <span title={record.updated_at}>Last change {timeAgo(record.updated_at)}</span>
          {/* An ADMIN's address, and said so. It is the only address a case
              carries, and the picker that changes it is below. */}
          <span>
            {record.assignee_email ? `Assigned to ${record.assignee_email}` : 'Unassigned'}
          </span>
        </div>

        {duplicateOf && (
          <p style={QUIET}>
            This case is a duplicate of{' '}
            <button type="button" className="link-btn" onClick={() => onOpen(duplicateOf.id)}>
              {duplicateOf.label}
            </button>.
          </p>
        )}

        <div className="pair-cols" style={{ marginTop: 14 }}>
          <div>
            <div className="metric-label">Reported photo</div>
            {!photo ? (
              /* The `visit_photos` row is gone -- removed by an earlier case,
                 or with the spot. Said in words: an <img> with no src would
                 leave a broken frame where the thing being judged should be,
                 and an admin would read that as a panel at fault. */
              <p style={QUIET}>
                <ImageOff size={14} style={{ verticalAlign: -2, marginRight: 6 }} />
                This photo has been deleted, so there is nothing left to look at.
              </p>
            ) : !photoSrc ? (
              /* `imageUrl` refused the stored path: not one of our origins. */
              <p style={QUIET}>This photo is not stored anywhere this panel may load it from.</p>
            ) : (
              <button
                type="button"
                style={PICTURE_BUTTON}
                onClick={() => setViewing({ kind: 'photo', src: photoSrc, alt: photoAlt })}
              >
                <img src={photoSrc} alt={photoAlt} style={THUMB} />
              </button>
            )}
            {photo && (
              <div style={{ marginTop: 8 }}>
                <span className={photoState(photo.state).badge}>
                  {photoState(photo.state).label}
                </span>
              </div>
            )}
          </div>

          <div>
            <div className="metric-label">Spot</div>
            <p style={{ margin: '2px 0 12px' }}>
              {place
                ? `${place.name} · ${place.status}`
                : 'The spot this photo was taken at is gone.'}
            </p>
            <div className="metric-label">What the reporter wrote</div>
            <p style={{ margin: '2px 0 0', whiteSpace: 'pre-wrap' }}>
              {record.description?.trim()
                ? record.description
                /* An app build that sent the category alone, not an empty
                   complaint: the distinction decides whether an admin goes
                   looking for words that were never written. */
                : 'They filed the category and nothing else.'}
            </p>
          </div>
        </div>

        {/* Under the photo and the badge it reads, not down with the case's
            own fields. Which of these buttons exists is decided by the state
            printed just above -- Restore appears for a hidden photo and for
            nothing else -- and an admin reading a decision two panels away
            from the badge it follows would be judging a state they can no
            longer see. */}
        <PhotoDecision caseId={record.id} photo={photo} onChanged={onChanged} />

        <div className="pair-cols" style={{ marginTop: 16 }}>
          {reporter ? (
            /* Reports filed against reports upheld: a reporter with ten
               filed and none upheld is a different proposition from one on
               their first, and that is the whole reason this panel exists. */
            <Party
              title="Reporter" name={reporter.name} id={reporter.id} status={reporter.status}
              figures={[['Reports filed', reporter.reports_made],
                        ['Upheld', reporter.reports_upheld]]}
            />
          ) : (
            <Gone title="Reporter" />
          )}
          {owner ? (
            <Party
              title="Photo's owner" name={owner.name} id={owner.id} status={owner.status}
              figures={[['Photos', owner.photos], ['Other cases', owner.past_cases]]}
            >
              {owner.actions.length > 0 && (
                <div style={{ marginTop: 8 }}>
                  <div className="metric-label">Still in force</div>
                  {owner.actions.map(action => (
                    <div key={action.id} style={QUIET} title={action.created_at}>
                      {action.kind} · {timeAgo(action.created_at)}
                    </div>
                  ))}
                </div>
              )}
            </Party>
          ) : (
            <Gone title="Photo's owner" />
          )}
        </div>

        {/* Directly under the owner's panel and the restrictions it lists:
            what is already in force on this person is what decides whether
            another is warranted, so the two are read together. */}
        <AccountActions caseId={record.id} owner={owner} onChanged={onChanged} />

        <div style={{ marginTop: 16 }}>
          <div className="metric-label">Evidence the reporter sent</div>
          {evidence.length === 0 ? (
            <p style={{ ...QUIET, marginTop: 4 }}>They sent no files.</p>
          ) : (
            /* Offers, not pictures, and never `eager`. Asking for a
               traveller's file writes an `evidence_viewed` line onto this
               case's timeline -- per admin, per file, per hour -- so a grid
               that fetched on render would stamp a line for every file the
               instant the case was opened, before anybody had looked at
               anything, and "this admin viewed this evidence" would stop
               meaning anything at all. AuthedImage enforces it; this only has
               to leave it alone. */
            <div style={{ display: 'flex', flexWrap: 'wrap', gap: 10, marginTop: 6 }}>
              {evidence.map(item => (item.deleted ? (
                /* The row outlives the bytes so the timeline can still say a
                   file was here. Asking for them is a 410, so there is
                   nothing to offer -- a tile whose only possible answer is a
                   failure is worse than saying what happened. */
                <div key={item.ref} style={GONE_TILE}>
                  <ImageOff size={18} />
                  <span>Deleted a week after the case was solved</span>
                </div>
              ) : (
                <AuthedImage
                  key={item.ref}
                  ref_={item.ref}
                  alt={`Evidence file ${item.ref}`}
                  sensitive={record.sensitive}
                  onClick={() => setViewing({ kind: 'evidence', file: item })}
                />
              )))}
            </div>
          )}
        </div>

        {/* Between what there is to read and what there is to say: an admin
            reads the photo, the spot, the two travellers and the evidence,
            then decides where the case stands, and only then writes to
            anybody. Putting these above the photo would push the thing being
            judged below the controls that judge it. */}
        <CaseControls record={record} assignees={assignees} onChanged={onChanged} />

        <Conversations
          caseId={record.id}
          sensitive={record.sensitive}
          conversations={conversations}
          /* The travellers' own names, which a message does not carry: the
             case knows them by username, and an account named by an address
             has none -- and no address of theirs is printed here anyway. */
          names={{ reporter: reporter?.name ?? null, owner: owner?.name ?? null }}
          identities={identities}
          /* The same viewer the evidence grid opens, and the same `evidence`
             shape: a picture on a case message is evidence too, and a second
             Lightbox would be a second place to get the object URL's
             lifecycle right. */
          onView={item => setViewing({ kind: 'evidence', file: item })}
        />

        <Notes caseId={record.id} notes={notes} />

        <Timeline events={events} />

        {duplicates.length > 0 && (
          <Briefs title="Closed as duplicates of this" items={duplicates} onOpen={onOpen} />
        )}
        {related.length > 0 && (
          /* Other cases on the same photo that nobody has linked either way:
             the one list here that is a question for the admin rather than a
             record of an answer. */
          <Briefs title="Other cases on this photo" items={related} onOpen={onOpen} />
        )}
      </div>

      <Lightbox
        isOpen={viewing !== null}
        onClose={() => setViewing(null)}
        title={viewing?.kind === 'evidence'
          ? `Evidence on ${record.label}`
          : `Reported photo on ${record.label}`}
        caption={viewing?.kind === 'evidence' ? viewing.file.ref : place?.name}
      >
        {viewing?.kind === 'photo' ? (
          <img src={viewing.src} alt={viewing.alt} />
        ) : viewing?.kind === 'evidence' ? (
          /* `eager` here, which the grid above must never be: this opens only
             from a tile the admin has already activated, so the timeline line
             is written and the server's per-hour dedup means re-reading the
             bytes adds nothing to it. The alternative is lifting the blob out
             of AuthedImage, and then two components own the lifecycle of one
             object URL. */
          <AuthedImage
            ref_={viewing.file.ref}
            alt={`Evidence file ${viewing.file.ref}`}
            eager
            sensitive={record.sensitive}
          />
        ) : null}
      </Lightbox>
    </>
  );
}

/**
 * What each photo decision is called, and what it does to the photo.
 *
 * The sentences are the route's own docstring put into the panel's voice, and
 * they are here because none of this is guessable from the button: "keep"
 * closing every report on the photo is the half that makes it the way to
 * approve a HELD photo, and "hide" leaving it visible to its own owner is the
 * half that stops an admin thinking it was deleted.
 */
const PHOTO_BUTTON: Record<CasePhotoAction, {
  label: string; busy: string; says: string;
}> = {
  keep: {
    label: 'Keep', busy: 'Keeping…',
    says: 'Keep shows it to everyone and closes every report on it — it is also '
      + 'how a held photo is approved.',
  },
  hide: {
    label: 'Hide', busy: 'Hiding…',
    says: 'Hide takes it off the wall while the case is worked; its owner still '
      + 'sees it, marked as waiting.',
  },
  restore: {
    label: 'Restore', busy: 'Restoring…',
    says: 'Restore puts back a photo a hide took down.',
  },
  remove: {
    label: 'Remove', busy: 'Removing…',
    says: 'Remove deletes it for good, and nothing can put it back.',
  },
};

/**
 * Keep, hide, restore or remove the photo the case is about.
 *
 * Which buttons exist is the whole of this component, because three of the
 * four are refusals in the wrong state and the panel's job is to offer
 * neither. `restore` is a 409 on anything but a `hidden` photo -- "Only a
 * hidden photo can be restored" -- because restore undoes a HIDE: a photo the
 * safety check or its report count is HOLDING is approved with `keep`, which
 * also closes every report on it. So Restore appears for a hidden photo and
 * for nothing else, Keep appears whenever there is a photo at all, and Hide
 * is left off a photo that is already hidden -- a button whose only effect is
 * to repeat the state it is in is a round trip and a timeline line for
 * nothing.
 *
 * `state` is NOT a closed union, whatever its three members suggest: the
 * server collapses `moderation_status` through a mapping whose default passes
 * an unrecognised value straight through, so a value nobody mapped may arrive
 * here. The tests above do exactly that. Hence the rules read as "is it
 * hidden" and never as "which of the three is it" -- on an unknown state the
 * decision falls back to Keep and Hide, which is what the route would accept,
 * rather than to a Restore it would refuse.
 *
 * One note box and one message box for the whole group, not a pair per
 * button: the body carries at most one `note` and one `owner_message`, and
 * only one of the four decisions is ever taken, so four pairs would be three
 * that cannot possibly be sent and an admin hunting for which pair belonged
 * to the button they meant. `CaseControls` shares one note across its four
 * controls for the same reason.
 *
 * Nothing is optimistic: the route answers the whole `_admin_case_view` and
 * `onChanged` replaces the case with it, badge and timeline together.
 */
function PhotoDecision({ caseId, photo, onChanged }: {
  caseId: number;
  /** Null once the photo is gone, which is every action's 409. */
  photo: CasePhoto | null;
  onChanged: (fresh: CaseDetail) => void;
}) {
  const toast = useToast();
  const { can } = usePerms();
  const hold = useContext(CaseHold);
  /** Which decision is in flight, so only the button that was pressed says
   *  it is working while all of them are held. */
  const [deciding, setDeciding] = useState<CasePhotoAction | null>(null);
  const [note, setNote] = useState('');
  /** What the owner is told, which is the one thing here they ever see. */
  const [told, setTold] = useState('');
  /** Whether Remove has been asked and not yet answered. */
  const [confirming, setConfirming] = useState(false);

  // Both trimmed as the route trims: `_case_note_text` and `_support_text`
  // treat whitespace as nothing said, so a key is only sent when it carries
  // words -- and a key the route can see is a key it acts on. An empty
  // `owner_message` that survived to the body would be a conversation opened
  // with the owner to say nothing.
  const words = note.trim();
  const said = told.trim();
  const working = deciding !== null;

  // Every action on a photo that is gone is the 409 "This photo has already
  // been removed". Said rather than left blank: the panel above explains the
  // picture is missing, and a decision group that simply vanished would read
  // as a panel that failed to draw its buttons.
  if (!photo) {
    return (
      <p style={{ ...QUIET, marginTop: 18 }}>
        The photo is gone, so there is nothing left to decide about it.
      </p>
    );
  }

  // The route is behind `require_perm("photo.moderate")`, so a Support
  // Agent's button could only ever be answered with a 403 -- they work cases
  // and do not decide photos. Said in the words the two refusals below it
  // use, and separately from them: deciding a photo, managing a case and
  // writing to a traveller are three permissions, and a role may hold any
  // one without the others.
  if (!can('photo.moderate')) {
    return (
      <p style={{ ...QUIET, marginTop: 18 }}>
        Your admin role may look at this photo but not decide what happens to it.
      </p>
    );
  }

  const hidden = photo.state === 'hidden';
  const offered: CasePhotoAction[] = ['keep'];
  if (!hidden) offered.push('hide');
  if (hidden) offered.push('restore');
  // The route checks `photo.remove` a second time inside itself and answers
  // 403, so this is a permission of its own and not part of moderating.
  if (can('photo.remove')) offered.push('remove');

  /** One decision, and the whole case back. */
  const decide = (action: CasePhotoAction) => {
    // Built key by key rather than spread with values that may be empty, for
    // the reason given on `words` above.
    const body: CasePhotoActionBody = { action };
    if (words) body.note = words;
    if (said) body.owner_message = said;
    setDeciding(action);
    // Held: the answer is the whole case, and a refresh must not race it.
    hold(api.casePhotoAction(caseId, body))
      .then(fresh => {
        setDeciding(null);
        setNote('');
        setTold('');
        onChanged(fresh);
      })
      .catch(err => {
        setDeciding(null);
        // The server's own words, and not a thing on screen moved. Both 409s
        // here are information rather than faults -- another case removed the
        // photo first, or the owner's account is gone -- and the message stays
        // in the box, which is the only copy of what the admin wrote.
        toast.error(errorMessage(err, 'Could not decide this photo'));
      });
  };

  return (
    <div style={{ marginTop: 16 }}>
      <div className="metric-label">Decide this photo</div>
      <p style={{ ...QUIET, margin: '4px 0 0' }}>
        {offered.map(action => PHOTO_BUTTON[action].says).join(' ')}
      </p>

      <div style={{ display: 'flex', gap: 10, flexWrap: 'wrap', marginTop: 8 }}>
        {offered.map(action => (
          <button
            key={action}
            type="button"
            className={action === 'remove' ? 'btn btn-danger' : 'btn btn-ghost'}
            disabled={working}
            // Remove is the one irreversible action on this page, so it is
            // asked for twice; the rest are a state this same group can put
            // back, and a confirmation on each would train the habit of
            // clicking through the one that matters.
            onClick={() => (action === 'remove' ? setConfirming(true) : decide(action))}
          >
            {deciding === action ? PHOTO_BUTTON[action].busy : PHOTO_BUTTON[action].label}
          </button>
        ))}
      </div>

      <div style={{ display: 'flex', gap: 10, flexWrap: 'wrap', marginTop: 10 }}>
        <Field name="Note on this decision">
          {/* The cap the route applies, so a note is not lost to a 400 after
              it has been written. Held while a decision is out: it belongs to
              THAT decision, and words typed meanwhile would be cleared with
              it. */}
          <textarea className="input" rows={2} maxLength={NOTE_MAX}
                    style={{ width: 280 }} disabled={working}
                    placeholder="Optional — why, for the other admins…"
                    value={note} onChange={e => setNote(e.target.value)} />
        </Field>
        <Field name="What the photo's owner is told">
          {/* The only box on this group a traveller ever reads. It goes into
              the owner's own conversation about this case, which the route
              opens if this is the first thing said to them -- and if their
              account is gone, that is a 409 rather than a message lost. */}
          <textarea className="input" rows={2} maxLength={MESSAGE_MAX}
                    style={{ width: 280 }} disabled={working}
                    placeholder="Optional — sent to them in this case…"
                    value={told} onChange={e => setTold(e.target.value)} />
        </Field>
      </div>

      <ConfirmDialog
        isOpen={confirming}
        title="Remove this photo for good?"
        message={'Removing deletes the photo and its file. It cannot be undone, '
          + 'and no admin and no appeal can put it back.'
          + (said ? ' The owner is sent what you wrote.' : '')}
        confirmLabel="Remove for good"
        onConfirm={() => { setConfirming(false); decide('remove'); }}
        onCancel={() => setConfirming(false)}
      />
    </div>
  );
}

/**
 * What each action on the account is called, what it does, and what the
 * question before it asks.
 *
 * `effect` is the Safety page's `KIND_EFFECT` in this panel's voice, and it is
 * said twice on purpose -- once beside the button and once in the
 * confirmation -- because the two are read at different moments: the first
 * while an admin is deciding which of these a case deserves, the second with
 * their hand already on it. `confirm` never repeats the button's own name
 * (`Suspend` opens the question, `Suspend the account` answers it), so a
 * misdirected click cannot land on the same word twice.
 */
const ACCOUNT_ACTION: Record<CaseAccountKind, {
  label: string; busy: string; title: string; confirm: string; effect: string;
}> = {
  warning: {
    label: 'Warn', busy: 'Warning…',
    title: "Warn the photo's owner?",
    confirm: 'Warn them',
    effect: 'A warning stops nothing — it is a record they can see.',
  },
  photos_restricted: {
    label: 'Restrict photos', busy: 'Restricting photos…',
    title: 'Restrict their spot photos?',
    confirm: 'Restrict their photos',
    effect: 'They cannot add or replace a spot photo. Evidence and support '
      + 'attachments still work, so they can still answer this case.',
  },
  connect_restricted: {
    label: 'Restrict Connect', busy: 'Restricting Connect…',
    title: 'Restrict them on Connect?',
    confirm: 'Restrict their Connect',
    effect: 'No likes, intros or messages on Connect, and they are hidden from '
      + 'others. They can still read.',
  },
  suspended: {
    label: 'Suspend', busy: 'Suspending…',
    title: 'Suspend this account?',
    confirm: 'Suspend the account',
    effect: 'They are signed out everywhere and cannot sign in.',
  },
};

/**
 * A warning, either restriction, or a suspension on the photo's owner.
 *
 * Under the two travellers' panels rather than with the photo decision,
 * because the owner's panel directly above lists what is ALREADY in force on
 * them -- and "has this person been warned once already" is the whole of what
 * decides between a warning and a restriction. Reading that list and then
 * scrolling past the evidence and the conversations to act on it would be
 * deciding from memory.
 *
 * The message is the point of the group and the reason it is shaped like
 * this. `_issue_moderation_action` requires 10-1000 characters and the route
 * then POSTS those words to the owner in their conversation about this case,
 * so the box is above the buttons rather than beside them: nothing here can
 * be taken until the admin has written to the person it lands on. The note is
 * the internal one, and the two are labelled so that neither can be mistaken
 * for the other.
 *
 * `days` goes with the three restrictions and NOT with a warning. The server
 * reads `duration_days or WARNING_DAYS` for a warning, so a number typed here
 * would not be ignored -- it would quietly move the date a record lapses on
 * while stopping nothing, which is a duration with no meaning for an admin to
 * weigh. A warning's length is therefore the server's, said on screen and in
 * the question, and the box applies to the other three.
 *
 * Every one of these goes through a confirmation, which is where this group
 * parts from `PhotoDecision`: there only `remove` asks, because the other
 * three are states the same group can put back. Nothing here can be put back
 * by this page at all -- an action is revoked on the Safety page, and the
 * message to the person has already been sent either way.
 *
 * Nothing is optimistic: the route answers the whole `_admin_case_view`, with
 * the owner's live actions on it, and `onChanged` replaces the case with it.
 */
function AccountActions({ caseId, owner, onChanged }: {
  caseId: number;
  /** Null once the account is gone, which is the route's own 409. */
  owner: CaseOwner | null;
  onChanged: (fresh: CaseDetail) => void;
}) {
  const toast = useToast();
  const { can } = usePerms();
  const hold = useContext(CaseHold);
  /** Which action is in flight, so only the button that was pressed says it
   *  is working while all of them are held. */
  const [acting, setActing] = useState<CaseAccountKind | null>(null);
  /** Which one has been asked for and not yet answered. */
  const [asking, setAsking] = useState<CaseAccountKind | null>(null);
  /** The reason, which is the one thing here the owner reads. */
  const [reason, setReason] = useState('');
  const [note, setNote] = useState('');
  /** Kept as what was typed, not a number: an empty box is "until revoked",
   *  and `Number('')` is 0, which the route refuses. */
  const [days, setDays] = useState('');

  // Both trimmed as the route trims: it strips the reason before measuring it,
  // and `_case_note_text` treats whitespace as nothing said.
  const said = reason.trim();
  const words = note.trim();
  const duration = days.trim() === '' ? null : Number(days);
  // The route's own range, so a duration is not lost to a 422 after the
  // message has been written. The input only takes digits, so 0 and anything
  // past ten years are what is left to catch.
  const durationOk = duration === null
    || (Number.isInteger(duration) && duration >= 1 && duration <= DAYS_MAX);
  const working = acting !== null;
  const ready = said.length >= REASON_MIN && durationOk;

  // The account is gone, which every one of these is the 409 "The photo's
  // owner can no longer be found" for. Said rather than left blank: the panel
  // above says the account no longer exists, and a group of controls that
  // simply vanished would read as a panel that failed to draw them.
  if (!owner) {
    return (
      <p style={{ ...QUIET, marginTop: 18 }}>
        There is no account left to act on.
      </p>
    );
  }

  // The route is behind `require_perm("account.restrict")`, so a Support
  // Agent's button could only ever be answered with a 403 -- they work cases
  // and do not restrict anybody. Said in the words the refusals above it use,
  // and separately from them: deciding a photo, managing a case, writing to a
  // traveller and acting on an account are four permissions, and a role may
  // hold any of them without the others.
  if (!can('account.restrict')) {
    return (
      <p style={{ ...QUIET, marginTop: 18 }}>
        Your admin role may read this case but not act on the owner's account.
      </p>
    );
  }

  // `_issue_moderation_action` checks `account.suspend` itself and answers
  // 403, so suspension is a permission of its own: a Moderator is offered the
  // other three and not a button that could only refuse.
  const offered: CaseAccountKind[] = CASE_ACCOUNT_KINDS.filter(
    kind => kind !== 'suspended' || can('account.suspend'));

  // As the panels above name them: a username and an account id, and never an
  // address. The confirmation has to say who this lands on, and this is the
  // only way a case knows them.
  const whom = owner.name ? `${owner.name} (account ${owner.id})` : `account ${owner.id}`;

  /** How long it lasts, in the words the question needs. */
  const lasts = (kind: CaseAccountKind) => {
    if (kind === 'warning') {
      return `It lapses by itself after ${WARNING_DAYS} days, whatever the days box holds.`;
    }
    if (duration === null) return 'It lasts until an admin revokes it.';
    return `It lasts ${duration} day${duration === 1 ? '' : 's'}.`;
  };

  /** One action, and the whole case back. */
  const take = (kind: CaseAccountKind) => {
    // Built key by key rather than spread with values that may be empty: a key
    // the route can see is a key it acts on, and `days` is left off a warning
    // for the reason given above.
    const body: CaseAccountActionBody = { kind, message: said };
    if (words) body.note = words;
    if (duration !== null && kind !== 'warning') body.days = duration;
    setActing(kind);
    // Held, as the photo decision is: the answer is the whole case.
    hold(api.caseAccountAction(caseId, body))
      .then(fresh => {
        setActing(null);
        setReason('');
        setNote('');
        setDays('');
        onChanged(fresh);
      })
      .catch(err => {
        setActing(null);
        // The server's own words, and not a thing on screen moved. The 409 is
        // information rather than a fault -- the account went while the case
        // was open -- and the reason stays in the box, which is the only copy
        // of words written for a person to read.
        toast.error(errorMessage(err, 'Could not act on this account'));
      });
  };

  return (
    <div style={{ marginTop: 18 }}>
      <div className="metric-label">Act on the owner's account</div>
      <p style={{ ...QUIET, margin: '4px 0 0' }}>
        The reason below is sent to the owner, in their own conversation about
        this case, and it is what the action tells them — so write it to them,
        not about them. The note is internal, like the ones further down.
      </p>
      {/* One line per action rather than the four run together: an admin is
          choosing between them, and `PhotoDecision`'s joined paragraph reads
          as one decision because there only one of its four is ever taken. */}
      <ul style={{ ...QUIET, margin: '6px 0 0', paddingLeft: 18 }}>
        {offered.map(kind => (
          <li key={kind}>
            <strong style={{ fontWeight: 600 }}>{ACCOUNT_ACTION[kind].label}</strong>
            {' — '}{ACCOUNT_ACTION[kind].effect}
          </li>
        ))}
      </ul>

      <div style={{ display: 'flex', gap: 10, flexWrap: 'wrap', marginTop: 10 }}>
        <Field name="The reason the owner is shown">
          {/* The cap the route applies, so words are not lost to a 422 after
              they have been written. Held while an action is out: these words
              belong to THAT action, and they are cleared with it. */}
          <textarea className="input" rows={3} maxLength={REASON_MAX}
                    style={{ width: 320 }} disabled={working}
                    placeholder="Required — they read this…"
                    value={reason} onChange={e => setReason(e.target.value)} />
        </Field>
        <Field name="Note on this action">
          <textarea className="input" rows={3} maxLength={NOTE_MAX}
                    style={{ width: 280 }} disabled={working}
                    placeholder="Optional — why, for the other admins…"
                    value={note} onChange={e => setNote(e.target.value)} />
        </Field>
        {/* The aside is OUTSIDE the `Field`, deliberately: `Field` names a
            control by wrapping it in a `<label>`, so a second line in there
            would become part of the name the box answers to. */}
        <div style={{ display: 'grid', gap: 4, alignContent: 'start' }}>
          <Field name="Days it lasts">
            {/* Digits only, as on the Safety page: a typed letter would reach
                `Number` and arrive as a NaN the route reads as no duration. */}
            <input className="input" style={{ width: 130 }} inputMode="numeric"
                   disabled={working} placeholder="Until revoked"
                   value={days}
                   onChange={e => setDays(e.target.value.replace(/[^0-9]/g, ''))} />
          </Field>
          <span style={{ ...QUIET, maxWidth: 130 }}>
            Empty lasts until revoked. Not used by a warning.
          </span>
        </div>
      </div>

      {/* Why the buttons are held, said where the buttons are. A control that
          is simply disabled is a page that will not say what it wants. */}
      {said.length < REASON_MIN && (
        <p style={{ ...QUIET, margin: '8px 0 0' }}>
          Write the reason first — at least 10 characters, because the owner is
          sent it and it is the only explanation they get.
        </p>
      )}
      {!durationOk && (
        <p style={{ ...QUIET, margin: '8px 0 0' }}>
          Days has to be a whole number from 1 to {DAYS_MAX}, or empty to last
          until an admin revokes it.
        </p>
      )}

      <div style={{ display: 'flex', gap: 10, flexWrap: 'wrap', marginTop: 8 }}>
        {offered.map(kind => (
          <button
            key={kind}
            type="button"
            className={kind === 'suspended' ? 'btn btn-danger' : 'btn btn-ghost'}
            disabled={working || !ready}
            // Every one of them asks first. These land on a person and send
            // them words about it, and this page can undo none of it.
            onClick={() => setAsking(kind)}
          >
            {acting === kind ? ACCOUNT_ACTION[kind].busy : ACCOUNT_ACTION[kind].label}
          </button>
        ))}
      </div>

      {/* Rendered only while one is asked for, so the question can name that
          action rather than carry a kind of its own to fall back on. */}
      {asking !== null && (
        <ConfirmDialog
          isOpen
          title={ACCOUNT_ACTION[asking].title}
          message={`${ACCOUNT_ACTION[asking].effect} It lands on ${whom}. `
            + `${lasts(asking)} They are sent the words you wrote, in their `
            + 'conversation about this case.'}
          confirmLabel={ACCOUNT_ACTION[asking].confirm}
          // A warning stops nothing, so its button is not the danger red the
          // three that do are.
          danger={asking !== 'warning'}
          onConfirm={() => { setAsking(null); take(asking); }}
          onCancel={() => setAsking(null)}
        />
      )}
    </div>
  );
}

/** Which change is in flight, if any. Named so that only the control that
 *  was used says it is working. */
type Changing = 'fields' | 'escalate' | 'duplicate' | null;

/** One label-and-control pair, so each select is named on screen as well as
 *  to a screen reader -- a `<label>` around it, which is what associates the
 *  two without an id this component would have to invent. */
function Field({ name, children }: { name: string; children: ReactNode }) {
  return (
    <label style={{ display: 'grid', gap: 4 }}>
      <span className="metric-label">{name}</span>
      {children}
    </label>
  );
}

/**
 * The case's own fields: status, priority, assignee, escalating it, and
 * closing it as a duplicate of another case.
 *
 * Nothing here is optimistic. Each control sends the change and waits, and
 * the values on screen are read straight off `record` -- which is the case
 * the SERVER last described, because `onChanged` replaces it with every
 * answer. A select that moved itself and then failed would leave an admin
 * reading a status the case is not in and deciding the next thing on the
 * strength of it.
 *
 * The whole group needs `case.manage`. The route is behind
 * `require_perm("case.manage")`, so a Read-only admin's select could only
 * ever be answered with a 403; it says why instead, in the words the
 * composer above uses for its own refusal. The two refusals are separate on
 * purpose -- messaging a traveller is `case.message`, and a Moderator may
 * well have one permission and not the other, so neither line may be read as
 * covering both.
 */
function CaseControls({ record, assignees, onChanged }: {
  record: CaseRecord;
  assignees: FeedbackAssignee[];
  onChanged: (fresh: CaseDetail) => void;
}) {
  const toast = useToast();
  const { can } = usePerms();
  const hold = useContext(CaseHold);
  const [changing, setChanging] = useState<Changing>(null);
  /** The internal note recorded against whichever change is made next. */
  const [note, setNote] = useState('');
  /** The other case, as the admin would read its reference out. */
  const [reference, setReference] = useState('');

  // Both mirror the route, which trims before it decides: `_case_note_text`
  // treats whitespace as no note, and `_case_id_from` strips before it tries
  // to resolve anything.
  const words = note.trim();
  const named = reference.trim();
  const working = changing !== null;

  /**
   * One change, and the whole case back.
   *
   * Every control is held while any one of them is in flight, not just the
   * one that was used: two answers racing would each replace the whole case
   * and the later one would win by luck, so the admin would be looking at
   * whichever change happened to be slower.
   */
  const change = (
    which: Changing, send: () => Promise<CaseDetail>, failed: string, clear: () => void,
  ) => {
    setChanging(which);
    // Held for all three of them: each answers with the whole case.
    hold(send())
      .then(fresh => {
        setChanging(null);
        clear();
        onChanged(fresh);
      })
      .catch(err => {
        setChanging(null);
        // The server's own words, and not a thing on screen moved. "Assignee
        // must be an active admin" and "No case with that reference" are both
        // things an admin acts on rather than retries; `failed` is only the
        // fallback for a failure that carried no words of its own.
        toast.error(errorMessage(err, failed));
      });
  };

  /**
   * Status, priority or assignee, with the note riding along.
   *
   * The note goes on the FIRST change in the patch, which is the server's
   * rule and the reason each control sends one field: a select that sent all
   * three would attach the note to whichever of them the route happened to
   * apply first.
   */
  const changeFields = (field: CaseFieldsPatch) => {
    // Copied and then added to, rather than spread with a `note` that may be
    // undefined: a key the route can see is a key it acts on, and leaving one
    // out is how this body says "leave that field alone".
    const patch: CaseFieldsPatch = { ...field };
    if (words) patch.note = words;
    change('fields', () => api.updateCase(record.id, patch),
           'Could not change this case', () => setNote(''));
  };

  /**
   * Urgent and Action Required in one step -- set by the SERVER, not here.
   *
   * The body is `{escalate: true}` and at most a note, and that is not a
   * style choice: the route answers 400 ("Escalating sets the status and
   * priority by itself") to `escalate` sent with either of them, because
   * escalating IS that pair of values and naming them alongside is a
   * contradiction rather than a confirmation. `CasePatch` declares each
   * branch's keys `never` on the other so that a helpful
   * `{escalate: true, priority: 'Urgent'}` is a build error here instead of
   * a refusal an admin reads as a broken button. Two literals rather than one
   * assembled object for the same reason: an object built up line by line
   * could not be checked against the union at all.
   */
  const escalate = () =>
    change(
      'escalate',
      () => api.updateCase(record.id, words ? { escalate: true, note: words }
                                            : { escalate: true }),
      'Could not escalate this case',
      () => setNote(''),
    );

  /**
   * Close this case as a duplicate of the one an admin named.
   *
   * The reference goes as it was typed: `_case_id_from` reads `GY-XXXXXX`,
   * `#12` and a bare id, and which of the three an admin has in front of them
   * is not this box's business. Nothing is checked here beyond the box being
   * empty -- a reference nobody holds is a 404 and a case named as a
   * duplicate of itself a 400, and both are refusals the server owns, with
   * words of its own that are better than any guess made here. The note is
   * deliberately NOT sent and NOT cleared: this route takes none, so clearing
   * it would throw away a note the admin still means to record.
   */
  const markDuplicate = () =>
    change('duplicate', () => api.markCaseDuplicate(record.id, named),
           'Could not mark this case a duplicate', () => setReference(''));

  if (!can('case.manage')) {
    return (
      <p style={{ ...QUIET, marginTop: 18 }}>
        Your admin role may read this case but not change it.
      </p>
    );
  }

  // The assignee the case already has, when the picker does not offer them.
  // `feedbackAssignees` lists today's ACTIVE admins, so a case assigned to
  // one who has since been deactivated would otherwise show whoever happens
  // to be first in the list -- a colleague's address printed against a case
  // that is not theirs. Named as what it is instead; the route would refuse
  // it as a new value, which is right, and re-picking the value a select
  // already holds fires no change anyway.
  const held = record.assignee_email;
  const retired = held !== null && !assignees.some(item => item.email === held) ? held : null;

  return (
    <div style={{ marginTop: 18 }}>
      <div className="metric-label">Change this case</div>
      <p style={{ ...QUIET, margin: '4px 0 0' }}>
        Each change is a line on the timeline below, and the note goes on it.
        The note is internal, like the ones further down — a traveller is only
        ever told something by a message somebody wrote them.
      </p>

      <div style={{ display: 'flex', gap: 10, flexWrap: 'wrap', marginTop: 8 }}>
        <Field name="Status">
          {/* Cast because `<select>` hands back a plain string: the options
              are CASE_STATUSES and nothing else can be chosen, and the route
              validates the value again regardless. */}
          <select className="input" style={{ width: 200 }} disabled={working}
                  value={record.status}
                  onChange={e => changeFields({ status: e.target.value as CaseStatus })}>
            {CASE_STATUSES.map(s => <option key={s} value={s}>{s}</option>)}
          </select>
        </Field>
        <Field name="Priority">
          <select className="input" style={{ width: 130 }} disabled={working}
                  value={record.priority}
                  onChange={e => changeFields({ priority: e.target.value as CasePriority })}>
            {CASE_PRIORITIES.map(p => <option key={p} value={p}>{p}</option>)}
          </select>
        </Field>
        <Field name="Assignee">
          <select
            className="input" style={{ width: 230 }} disabled={working} value={held ?? ''}
            onChange={e => changeFields({
              // '' is this select's own word for nobody, and the body has to
              // say it as an explicit `null`. The route decides what to touch
              // by `"assignee_email" in data.model_fields_set`, so a key left
              // out means "leave the assignee alone" -- which is the one
              // thing this option must never do, and exactly what sending
              // `undefined` would amount to once axios had dropped it.
              assignee_email: e.target.value === '' ? null : e.target.value,
            })}
          >
            <option value="">Nobody</option>
            {assignees.map(item => (
              <option key={item.email} value={item.email}>
                {item.user_name} ({item.email})
              </option>
            ))}
            {retired && <option value={retired}>{retired} (no longer an admin)</option>}
          </select>
        </Field>
      </div>

      <div style={{
        display: 'flex', gap: 10, flexWrap: 'wrap', alignItems: 'flex-end', marginTop: 10,
      }}>
        <Field name="Note on this change">
          {/* The same cap the route applies, so a note is not lost to a 400
              after it has been written. Held with the rest while a change is
              in flight: the note belongs to THAT change, and words typed
              while it was out would be cleared along with it. */}
          <textarea className="input" rows={2} maxLength={NOTE_MAX}
                    style={{ width: 280 }} disabled={working}
                    placeholder="Optional — why, for the other admins…"
                    value={note} onChange={e => setNote(e.target.value)} />
        </Field>
        <button type="button" className="btn btn-ghost" disabled={working} onClick={escalate}>
          {changing === 'escalate' ? 'Escalating…' : 'Escalate'}
        </button>
      </div>

      <div style={{ marginTop: 14 }}>
        <div className="metric-label">Close as a duplicate</div>
        <p style={{ ...QUIET, margin: '4px 0 0' }}>
          Name the case this one repeats — GY-ABC123, #12 or its id. Closing it
          this way records the link on both cases.
        </p>
        <div style={{ display: 'flex', gap: 10, flexWrap: 'wrap', marginTop: 6 }}>
          <input className="input" style={{ width: 180 }} disabled={working}
                 aria-label="Duplicate of case" placeholder="GY-ABC123"
                 value={reference} onChange={e => setReference(e.target.value)} />
          <button type="button" className="btn btn-ghost"
                  disabled={working || named.length === 0} onClick={markDuplicate}>
            {changing === 'duplicate' ? 'Marking…' : 'Mark duplicate'}
          </button>
        </div>
      </div>
    </div>
  );
}

/** A picture uploaded and waiting for the message that will claim it. */
interface Attached {
  /** From `uploadSupportFile`; a token nothing claims is swept after a day. */
  token: string;
  name: string;
}

/** One party's composer. */
interface Draft {
  text: string;
  files: Attached[];
}

/**
 * What this page has sent into one party's conversation, and which
 * conversation it landed in.
 *
 * Kept beside `CaseDetail.conversations` rather than folded into it. The
 * send answers the message plus `{id, ref}` and nothing else -- not the
 * conversation's status, when it was opened, or whether it is resolved -- so
 * a `CaseConversation` assembled here would be three invented fields printed
 * as fact. This holds exactly what the server said. It is also how the
 * owner's side stops being null without re-fetching the case: the first
 * message creates that conversation and the reply names it, and re-reading
 * the whole case to learn a reference we have just been handed would also
 * throw away the other party's transcript and the admin's other draft.
 */
interface Started {
  conversation: { id: number; ref: string };
  messages: CaseMessage[];
}

const EMPTY_DRAFTS: Record<CaseParty, Draft> = {
  reporter: { text: '', files: [] },
  owner: { text: '', files: [] },
};

/**
 * The reporter's conversation and the photo owner's, one at a time.
 *
 * The two exist separately on the server so that neither traveller can ever
 * see a word of the other's, and the drafts are kept per party here for the
 * same reason: a shared box would leave words written for the reporter
 * sitting in front of the owner's transcript, one Send away from handing one
 * traveller what was said about the other.
 */
function Conversations({ caseId, sensitive, conversations, names, identities, onView }: {
  caseId: number;
  /** Reported as explicit or hateful: the tiles say so before they load. */
  sensitive: boolean;
  conversations: Record<CaseParty, CaseConversation | null>;
  names: Record<CaseParty, string | null>;
  identities: SupportIdentity[];
  onView: (file: CaseFileMeta) => void;
}) {
  const toast = useToast();
  const { can } = usePerms();
  const hold = useContext(CaseHold);
  const [party, setParty] = useState<CaseParty>('reporter');
  const [sent, setSent] = useState<Partial<Record<CaseParty, Started>>>({});
  const [drafts, setDrafts] = useState<Record<CaseParty, Draft>>(EMPTY_DRAFTS);
  /** The sender name an admin chose, or '' while they have chosen none. */
  const [picked, setPicked] = useState('');
  const [sending, setSending] = useState(false);
  const [attaching, setAttaching] = useState(false);

  const draft = drafts[party];
  const edit = (patch: (was: Draft) => Draft) =>
    setDrafts(all => ({ ...all, [party]: patch(all[party]) }));

  // Only the names that are switched on: `_usable_identity` answers 400 for a
  // retired one, so offering it would be offering a message that cannot send.
  const usable = identities.filter(item => item.enabled);
  // Resolved in render rather than written into state by an effect, which
  // would be a setState in an effect body and a second thing able to disagree
  // with the list. The default is the one the admins marked `is_default`,
  // which is also what the server falls back to when a message names no
  // sender; any enabled name if none is marked, so that the select always
  // shows the name the message will actually go out under instead of a blank
  // the server quietly decides for us.
  const fallback = usable.find(item => item.is_default) ?? usable[0];
  const identity = usable.some(item => item.key === picked) ? picked : (fallback?.key ?? '');

  const conv = conversations[party];
  const started = sent[party];
  // The loaded stretch of the transcript, then whatever we have added to it
  // that it does not already carry. The case refreshes every ten seconds, so
  // it comes back holding a message this page sent moments ago -- and both
  // halves would then hold one message, printed twice under one React key.
  const loaded = conv?.messages ?? [];
  const already = new Set(loaded.map(item => item.id));
  const messages = [
    ...loaded, ...(started?.messages ?? []).filter(item => !already.has(item.id)),
  ];
  const ref = conv?.ref ?? started?.conversation.ref;
  const exists = conv !== null || started !== undefined;
  const full = draft.files.length >= FILES_PER_MESSAGE;
  // Mirrors the route's own "Message is empty": neither words nor a picture is
  // a 400, so the control says so before the round trip.
  const sendable = !sending && !attaching
    && (draft.text.trim().length > 0 || draft.files.length > 0);

  const attach = (event: ChangeEvent<HTMLInputElement>) => {
    const chosen = [...(event.target.files ?? [])];
    // Cleared so that picking the same picture again still fires a change.
    event.target.value = '';
    const room = FILES_PER_MESSAGE - draft.files.length;
    if (chosen.length > room) {
      toast.error(`A message carries at most ${FILES_PER_MESSAGE} pictures.`);
    }
    const take = chosen.slice(0, room);
    if (take.length === 0) return;
    setAttaching(true);
    // All or none: a part-failed batch would leave an admin guessing which of
    // their pictures is attached. The tokens of any that did upload are swept
    // after a day, unclaimed and readable by nobody.
    Promise.all(take.map(picture =>
      api.uploadSupportFile(picture).then(up => ({ token: up.file_token, name: picture.name }))))
      .then(ups => {
        setAttaching(false);
        edit(was => ({ ...was, files: [...was.files, ...ups].slice(0, FILES_PER_MESSAGE) }));
      })
      .catch(err => {
        setAttaching(false);
        toast.error(errorMessage(err, 'Could not attach that picture'));
      });
  };

  const send = () => {
    // Built key by key: the route takes a message with words, with pictures,
    // or with both, and an empty `text` or `file_tokens` says something the
    // admin did not.
    const body: CaseMessageBody = { party };
    if (identity) body.identity = identity;
    const words = draft.text.trim();
    if (words) body.text = words;
    if (draft.files.length > 0) body.file_tokens = draft.files.map(item => item.token);
    const to = party;
    setSending(true);
    // Held, though the answer is one message rather than the case: the send
    // writes a timeline line and may open a conversation, and a refresh that
    // crossed it would describe a case the message had not reached yet. The
    // upload above is NOT held -- it changes nothing about the case, and a
    // picture can take a while.
    hold(api.sendCaseMessage(caseId, body))
      .then(answer => {
        setSending(false);
        setSent(all => ({
          ...all,
          [to]: {
            conversation: answer.conversation,
            messages: [...(all[to]?.messages ?? []), answer.message],
          },
        }));
        setDrafts(all => ({ ...all, [to]: { text: '', files: [] } }));
      })
      .catch(err => {
        setSending(false);
        // The server's own words, and the draft left exactly as it was typed.
        // A 409 here means the traveller's account is gone: that is something
        // an admin acts on, not a failure to retry, and clearing the box
        // would throw away the only copy of what they had written.
        toast.error(errorMessage(err, 'Could not send this message'));
      });
  };

  return (
    <div style={{ marginTop: 18 }}>
      <div className="seg" role="group" aria-label="Conversation">
        {PARTIES.map(which => (
          <button key={which} type="button" aria-pressed={party === which}
                  className={party === which ? 'active' : ''}
                  onClick={() => setParty(which)}>
            {PARTY_TAB[which]}
          </button>
        ))}
      </div>
      {/* The reference the traveller's app quotes, which is the half of the
          conversation's identity worth showing an admin. */}
      {ref && <div style={{ ...QUIET, marginTop: 6 }}>Conversation {ref}</div>}

      <div className="panel-scroll-sm" style={{ marginTop: 10 }}>
        {!exists ? (
          /* Not an error and not an empty transcript. The owner's
             conversation is made by the first message, so until then the key
             is there with a null value -- and a blank panel would read as a
             conversation whose messages had gone missing. */
          <p style={QUIET}>
            There is no conversation with the {PARTY_WORD[party]} yet —
            the first message starts one.
          </p>
        ) : messages.length === 0 ? (
          <p style={QUIET}>Nothing has been said in this conversation yet.</p>
        ) : messages.map(item => (
          <Entry key={item.id} message={item} traveller={names[party]}
                 sensitive={sensitive} onView={onView} />
        ))}
      </div>

      {!can('case.message') ? (
        /* A Read-only admin may read a case. Offering them a composer would
           be offering a control the route can only answer with 403, so it
           says why instead of leaving a gap. */
        <p style={{ ...QUIET, marginTop: 10 }}>
          Your admin role may read this conversation but not write to it.
        </p>
      ) : (
        <div style={{ marginTop: 10, display: 'flex', flexDirection: 'column', gap: 8 }}>
          <textarea
            className="input"
            rows={3}
            maxLength={2000}
            aria-label={`Message to the ${PARTY_WORD[party]}`}
            placeholder={`Write to the ${PARTY_WORD[party]}…`}
            value={draft.text}
            onChange={e => edit(was => ({ ...was, text: e.target.value }))}
          />
          {draft.files.length > 0 && (
            <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
              {draft.files.map(item => (
                <span key={item.token} className="chip">
                  {item.name}
                  <button type="button" aria-label={`Remove ${item.name}`}
                          onClick={() => edit(was => ({
                            ...was, files: was.files.filter(f => f.token !== item.token),
                          }))}>
                    <X size={13} />
                  </button>
                </span>
              ))}
            </div>
          )}
          <div style={{ display: 'flex', alignItems: 'center', gap: 10, flexWrap: 'wrap' }}>
            <select className="input" style={{ width: 190 }} aria-label="Send as"
                    value={identity} onChange={e => setPicked(e.target.value)}>
              {usable.map(item => (
                <option key={item.key} value={item.key}>{item.display_name}</option>
              ))}
            </select>
            {full ? (
              <span style={QUIET}>
                {FILES_PER_MESSAGE} pictures — the most a message can carry.
              </span>
            ) : (
              /* Narrowed: `.file-drop` is a full-width drop zone, and this
                 one sits in a row of controls. */
              <label className="file-drop" style={{ padding: '8px 12px' }}>
                <Paperclip size={14} style={{ verticalAlign: -2, marginRight: 6 }} />
                {attaching
                  ? 'Attaching…'
                  : `Attach a picture (${draft.files.length} of ${FILES_PER_MESSAGE})`}
                <input type="file" accept="image/*" multiple
                       disabled={attaching} onChange={attach} />
              </label>
            )}
            <button type="button" className="btn btn-primary" disabled={!sendable} onClick={send}>
              <Send size={15} style={{ verticalAlign: -2, marginRight: 6 }} />
              {sending ? 'Sending…' : 'Send'}
            </button>
          </div>
        </div>
      )}
    </div>
  );
}

/** One line of a transcript: somebody's message, or the server's own. */
function Entry({ message, traveller, sensitive, onView }: {
  message: CaseMessage;
  /** The traveller's username, when the case knows one. */
  traveller: string | null;
  sensitive: boolean;
  onView: (file: CaseFileMeta) => void;
}) {
  if (message.kind === 'status') {
    /* Not anybody's words: the line the server posts when the case moves on.
       Centred and quiet, the treatment the Support inbox gives it, because
       as a reply bubble it would read as GoYo having said this to the
       traveller -- and attributing it to a sender name would say an admin
       typed it. */
    return (
      <div data-kind="status" style={SYSTEM_LINE} title={message.created_at}>
        {message.text}
      </div>
    );
  }

  const mine = message.sender === 'support';
  // A traveller's message carries no name of its own; the case knows them by
  // username, and an account named by an address has none -- so a neutral
  // word rather than the address, which this panel never prints.
  const from = mine
    ? (message.sender_name ?? 'GoYo Chat Support')
    : (traveller ?? 'The traveller');

  return (
    <div
      data-kind="text"
      style={{
        display: 'flex', justifyContent: mine ? 'flex-end' : 'flex-start', marginBottom: 8,
      }}
    >
      <div style={mine ? OUT_BUBBLE : IN_BUBBLE}>
        {message.text && <div style={{ whiteSpace: 'pre-wrap' }}>{message.text}</div>}
        {message.files.length > 0 && (
          <div style={{
            display: 'flex', flexWrap: 'wrap', gap: 8, marginTop: message.text ? 8 : 0,
          }}>
            {message.files.map(item => (item.deleted ? (
              <div key={item.ref} style={GONE_TILE}>
                <ImageOff size={18} />
                <span>Deleted a week after the case was solved</span>
              </div>
            ) : (
              /* `eager` for our own attachment and never for theirs, which is
                 AuthedImage's own rule. Ours needs no evidence.view and
                 writes no timeline line, so holding it back would only be a
                 click in the way; asking for a traveller's file writes an
                 `evidence_viewed` line per admin, per file, per hour, so a
                 transcript that eagerly loaded ten of their photos would
                 stamp ten lines the instant the case was opened and "this
                 admin viewed this evidence" would stop meaning anything. */
              <AuthedImage
                key={item.ref}
                ref_={item.ref}
                alt={`Attachment ${item.ref}`}
                eager={item.uploader === 'admin'}
                sensitive={sensitive}
                onClick={() => onView(item)}
              />
            )))}
          </div>
        )}
        <div style={BUBBLE_FOOT} title={message.created_at}>
          {from} · {timeAgo(message.created_at)}
        </div>
      </div>
    </div>
  );
}

/** One traveller as a case knows them: a username, an account id, and the
 *  two figures worth weighing them by. Never an address. */
function Party({ title, name, id, status, figures, children }: {
  title: string;
  name: string | null;
  id: number;
  status: string;
  figures: [string, number][];
  children?: ReactNode;
}) {
  return (
    <div>
      <div className="metric-label">{title}</div>
      {/* An account named by an address has no username; the id is the only
          other name it has here, and the id is what every other admin screen
          will find it by. */}
      <p style={{ margin: '2px 0 0' }}>{name ?? `Account ${id}`}</p>
      <span style={QUIET}>Account {id} · {status}</span>
      <div style={{ display: 'flex', gap: 18, marginTop: 8 }}>
        {figures.map(([label, figure]) => (
          <div key={label}>
            <div className="metric-label">{label}</div>
            <div>{figure}</div>
          </div>
        ))}
      </div>
      {children}
    </div>
  );
}

/** The account is gone. Said plainly, because a panel of blanks and zeroes
 *  would read as a traveller with no history rather than no traveller. */
function Gone({ title }: { title: string }) {
  return (
    <div>
      <div className="metric-label">{title}</div>
      <p style={{ ...QUIET, margin: '2px 0 0' }}>That account no longer exists.</p>
    </div>
  );
}

/** A short list of other cases, each one a way into it. */
function Briefs({ title, items, onOpen }: {
  title: string; items: CaseBrief[]; onOpen: (which: number) => void;
}) {
  return (
    <div style={{ marginTop: 16 }}>
      <div className="metric-label">{title}</div>
      {items.map(brief => (
        <div key={brief.id} style={{ marginTop: 4 }}>
          <button type="button" className="link-btn" onClick={() => onOpen(brief.id)}>
            {brief.label}
          </button>
          <span style={QUIET}> · {brief.status} · {timeAgo(brief.created_at)}</span>
        </div>
      ))}
    </div>
  );
}

/**
 * What admins have written to each other about this case.
 *
 * Internal, always, and said so on screen: the message composer that DOES
 * reach a traveller is a few lines up the same panel, and the difference
 * between the two boxes is one wrong click and a traveller reading an admin's
 * working notes about them.
 */
function Notes({ caseId, notes }: { caseId: number; notes: CaseNote[] }) {
  const toast = useToast();
  const { can } = usePerms();
  const hold = useContext(CaseHold);
  /** What this page has added, kept beside what came with the case. */
  const [added, setAdded] = useState<CaseNote[]>([]);
  const [text, setText] = useState('');
  const [saving, setSaving] = useState(false);

  // What came with the case, then what we have added that it does not
  // already carry: the refresh catches up with a note this page appended, and
  // both halves holding it would print it twice under one React key.
  const already = new Set(notes.map(item => item.id));
  const all = [...notes, ...added.filter(item => !already.has(item.id))];
  // Mirrors the route's own "Note is empty", which trims before it decides.
  const words = text.trim();

  const add = () => {
    setSaving(true);
    // Held, as the message send is, and for the same reason: a note is a
    // write to the case and leaves a line on its timeline.
    hold(api.addCaseNote(caseId, words))
      .then(made => {
        setSaving(false);
        // Appended, not re-fetched. This is the one case mutation that does
        // not answer with the whole case -- it sends `{note}` alone -- and
        // asking for the case again to learn what we have just been handed
        // would throw away both composers' drafts and whichever party's
        // transcript was open.
        setAdded(was => [...was, made]);
        setText('');
      })
      .catch(err => {
        setSaving(false);
        // The words stay in the box: they are the only copy of them.
        toast.error(errorMessage(err, 'Could not add that note'));
      });
  };

  return (
    <div style={{ marginTop: 18 }}>
      <div className="metric-label">Internal notes</div>
      <p style={{ ...QUIET, margin: '4px 0 0' }}>
        For admins only — never shown to a traveller. The composer above is the
        one that writes to them.
      </p>

      {all.length === 0 ? (
        <p style={{ ...QUIET, marginTop: 8 }}>No notes on this case yet.</p>
      ) : (
        <div className="panel-scroll-sm" style={{ marginTop: 8 }}>
          {all.map(item => (
            <div key={item.id} style={{ marginBottom: 10 }}>
              <div style={{ fontSize: 13, whiteSpace: 'pre-wrap' }}>{item.text}</div>
              {/* An ADMIN's address, as the assignee's is. A note carries no
                  other name of its author. */}
              <span style={QUIET} title={item.created_at}>
                {item.author_email} · {timeAgo(item.created_at)}
              </span>
            </div>
          ))}
        </div>
      )}

      {/* The server wants case.message for a note, the same permission as a
          message to a traveller, so a Read-only admin's box could only ever be
          answered with a 403. Nothing is said in its place: the composer above
          has already told them their role is read-only, and saying it twice on
          one screen is noise. */}
      {can('case.message') && (
        <div style={{
          marginTop: 10, display: 'flex', flexDirection: 'column',
          gap: 8, alignItems: 'flex-start',
        }}>
          <textarea
            className="input"
            rows={2}
            maxLength={NOTE_MAX}
            aria-label="Internal note"
            placeholder="A note for the other admins…"
            value={text}
            onChange={e => setText(e.target.value)}
          />
          <button type="button" className="btn btn-ghost"
                  disabled={saving || words.length === 0} onClick={add}>
            {saving ? 'Adding…' : 'Add note'}
          </button>
        </div>
      )}
    </div>
  );
}

/**
 * Who did it, in the panel's own words.
 *
 * `actor` is not always an admin. The server writes "reporter" and "owner"
 * for the travellers' own actions -- a report filed, an appeal -- and
 * "system" for the ones nobody took: a photo held by its report count, the
 * evidence swept a week after the case was solved. Describing any of those
 * three as an admin would put a colleague's name on something no colleague
 * did. Anything else IS an admin's address, which is one of ours and the only
 * kind of address this panel prints.
 */
const ACTOR_WORD: Record<string, string> = {
  reporter: 'The reporter',
  owner: "The photo's owner",
  system: 'GoYo itself',
};

/**
 * The four photo decisions, keyed by the ACTION rather than the event name.
 *
 * None of those four names exists as a string anywhere on the server:
 * `_case_event(db, report, actor, f"photo_{data.action}", ...)` (main.py:14682)
 * builds each one from the request, so a lookup table assembled by grepping
 * main.py for literals finds none of them -- and they are every decision an
 * admin makes about the photo the case is about. `CASE_PHOTO_ACTIONS` beside
 * that line is the list these keys mirror.
 */
const PHOTO_DECISION: Record<string, string> = {
  keep: 'kept the reported photo as it is',
  hide: 'hid the reported photo',
  restore: 'restored the reported photo',
  remove: 'removed the reported photo for good',
};

/**
 * A `detail` fit to print, or nothing.
 *
 * `detail` is prose on nearly every line -- "7 days", "5 reports",
 * "priority Normal → Urgent" -- but `created` carries
 * `pyjson.dumps({"files": N})` (main.py:13750), and nothing stops a kind
 * added later from carrying a structure of its own. A value that is plainly
 * one is held back rather than shown to an admin as raw JSON; `createdFiles`
 * below is how the one we know about is read instead.
 */
const prose = (detail: string | null) =>
  !detail || detail.startsWith('{') || detail.startsWith('[') ? null : detail;

/** The same, as the parenthesis three of the lines below end with. */
const aside = (detail: string | null) => {
  const said = prose(detail);
  return said ? ` (${said})` : '';
};

/**
 * How many files came with the report, out of `created`'s JSON `detail`.
 *
 * Parsed defensively on purpose: the member is absent when the reporter
 * attached nothing, the string may not be JSON at all on an older line, and a
 * throw in here would take the whole case view down with it. Anything that is
 * not a plain positive count reads as "no files were mentioned" -- a NaN or
 * an Infinity would otherwise sail through a `> 0` test and be printed.
 */
const createdFiles = (detail: string | null): number | null => {
  if (!detail) return null;
  try {
    const parsed: unknown = JSON.parse(detail);
    if (parsed !== null && typeof parsed === 'object' && 'files' in parsed) {
      const files = (parsed as { files: unknown }).files;
      if (typeof files === 'number' && Number.isInteger(files) && files > 0) return files;
    }
  } catch {
    return null;
  }
  return null;
};

/** The party a `message` line was addressed to, named as the tabs name it. */
const partyWord = (party: string | null) =>
  party === 'reporter' || party === 'owner' ? PARTY_WORD[party] : (party ?? 'traveller');

/** Whatever a line we have no sentence for still knows about itself. */
const knownOf = (e: CaseEventRow) => {
  const bits: string[] = [];
  if (e.from && e.to) bits.push(`${e.from} → ${e.to}`);
  else if (e.to) bits.push(e.to);
  else if (e.from) bits.push(`was ${e.from}`);
  const extra = prose(e.detail);
  if (extra) bits.push(extra);
  return bits.join(' · ');
};

/**
 * One line of the timeline, as the sentence that follows the actor's name.
 *
 * Every kind main.py writes today is worded here, and anything else falls
 * through to the last line of the function -- which is the point of the
 * default, not an oversight. `event` is a plain string in the response
 * because the server is free to add a kind, and a case older than this panel
 * may already hold one; an unrecognised name has to read as a change nobody
 * has worded yet, naming itself and whatever it came with, rather than as an
 * empty row in the record of how a case was decided.
 *
 * `from`, `to`, `note` and `detail` mean something different on nearly every
 * kind -- `status` is from→to, `assigned` puts the PREVIOUS assignee in
 * `from`, `duplicate` puts the other case's label in `to`, `message` puts the
 * sender name in `detail`, `evidence_viewed` puts a file reference in `to` --
 * so there is no generic sentence to factor these into. Read main.py's
 * `_case_event(` calls before changing any of them.
 */
const eventLine = (e: CaseEventRow): string => {
  switch (e.event) {
    case 'created': {
      const files = createdFiles(e.detail);
      return files === null
        ? 'reported this photo'
        : `reported this photo, with ${files} ${files === 1 ? 'file' : 'files'}`;
    }
    case 'status':
      return e.from
        ? `moved the case from ${e.from} to ${e.to ?? '—'}`
        : `set the status to ${e.to ?? '—'}`;
    case 'escalated':
      // `detail` here is already a sentence fragment: "priority Normal → Urgent".
      return `escalated the case to ${e.to ?? 'Action Required'}${aside(e.detail)}`;
    case 'priority':
      return `changed the priority from ${e.from ?? '—'} to ${e.to ?? '—'}`;
    case 'assigned':
      // Either end can be empty: nobody had it, or nobody has it now.
      if (!e.to) return `took the case off ${e.from ?? 'its assignee'}`;
      return e.from
        ? `moved the case from ${e.from} to ${e.to}`
        : `assigned the case to ${e.to}`;
    case 'message': {
      // `to` is the party, and `detail` the sender name it went out under.
      const sender = prose(e.detail);
      return `wrote to the ${partyWord(e.to)}${sender ? ` as ${sender}` : ''}`;
    }
    case 'note_added':
      // The words are in `notes` above, against the case rather than the line.
      return 'added an internal note';
    case 'account_action':
      return `acted on the photo owner's account: ${e.to ?? 'a restriction'}`
        + aside(e.detail);
    case 'duplicate':
      return `closed this case as a duplicate of ${e.to ?? 'another case'}`;
    case 'duplicate_added':
      // The mirror of the line above, written onto the OTHER case.
      return `closed ${e.to ?? 'another case'} as a duplicate of this one`;
    case 'evidence_viewed':
      // The audit line the whole no-eager-fetch rule exists to keep
      // meaningful: who looked at which of a traveller's files, and when.
      return `looked at evidence file ${e.to ?? '(none named)'}`;
    case 'evidence_deleted':
      return "deleted this case's evidence a week after it was solved"
        + aside(e.detail);
    case 'photo_held': {
      // NOT one of the four decisions below, and matched here before the
      // `photo_` prefix can claim it: this is the report count passing
      // VISIT_PHOTO_REPORTS_TO_HIDE with no admin involved. "held" is not a
      // member of CASE_PHOTO_ACTIONS, so the two families cannot collide --
      // but only as long as this case stays above that fallthrough.
      const why = prose(e.detail);
      return `held the reported photo${why ? ` after ${why}` : ''}`;
    }
    case 'appeal_filed':
      return `appealed the ${e.to ?? 'action'} on their account`;
    default:
      break;
  }
  // The dynamic family: four names built from the action, plus whatever a
  // fifth action the server grows would be called.
  if (e.event.startsWith('photo_')) {
    const action = e.event.slice('photo_'.length);
    return (PHOTO_DECISION[action] ?? `took the "${action}" decision on the reported photo`)
      + (e.from && e.to ? ` (${e.from} → ${e.to})` : '');
  }
  const known = knownOf(e);
  return `recorded "${e.event}"${known ? ` — ${known}` : ''}`;
};

/**
 * How this case got to where it is, oldest first, as the server sends it.
 *
 * `CaseEventRow` carries no id -- the server sends none deliberately, because
 * a line is never addressed, only read in order -- so these are keyed by
 * position. That is safe for this one list and would not be for a table: it
 * only ever grows at the end, nothing reorders it, and no line holds state of
 * its own that could follow the wrong row.
 */
function Timeline({ events }: { events: CaseEventRow[] }) {
  return (
    <div style={{ marginTop: 18 }}>
      <div className="metric-label">How this case got here</div>
      {events.length === 0 ? (
        /* A case that has had nothing done to it, not a timeline that failed
           to load: the difference decides whether an admin goes looking. */
        <p style={{ ...QUIET, marginTop: 4 }}>Nothing has happened on this case yet.</p>
      ) : (
        <ol className="panel-scroll-sm"
            style={{ listStyle: 'none', margin: '8px 0 0', padding: 0,
                     display: 'grid', gap: 8 }}>
          {events.map((e, at) => (
            <li key={`${e.at}-${e.event}-${at}`} data-event={e.event}
                style={{ display: 'flex', flexWrap: 'wrap', gap: '2px 10px',
                         justifyContent: 'space-between' }}>
              <span style={{ fontSize: 13 }}>
                {/* The actor and the sentence are separate elements so that a
                    kind nobody worded shows as a line with nothing said in
                    it, which the tests can see. A sentence welded to the name
                    would hide an empty one behind an address. */}
                <strong style={{ fontWeight: 600 }}>{ACTOR_WORD[e.actor] ?? e.actor}</strong>{' '}
                <span data-said="">{eventLine(e)}</span>
              </span>
              <span style={{ ...QUIET, whiteSpace: 'nowrap' }} title={e.at}>
                {timeAgo(e.at)}
              </span>
              {e.note && (
                /* The internal note an admin recorded against this change,
                   which the route keeps on the line rather than in `notes`.
                   As internal as those: never shown to a traveller. */
                <div style={{ ...QUIET, flexBasis: '100%', whiteSpace: 'pre-wrap' }}>
                  “{e.note}”
                </div>
              )}
            </li>
          ))}
        </ol>
      )}
    </div>
  );
}
