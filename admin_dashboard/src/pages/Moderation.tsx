import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { ClipboardList, Search } from 'lucide-react';
import { api, CASE_SOLVED, CASE_PAGE_SIZE, CASE_STATUSES, errorMessage } from '../api';
import type {
  CaseListResponse, CasePriority, CaseQuery, CaseRow, CaseStatus, FeedbackAssignee,
  ReportCategory,
} from '../api';
import { LoadError } from '../components/LoadError';
import { Pagination } from '../components/Pagination';
import { useToast } from '../components/toast-context';
import { clampPage } from '../lib/pager';

/**
 * The Moderation Centre: the reports travellers send about each other's spot
 * photos, gathered into cases an admin works through one at a time.
 *
 * This file is the list. A case opens at `/moderation/{id}`, which `App.tsx`
 * points back at this same component -- the detail view lands in the next
 * change, so for now a row only navigates there.
 *
 * The filters mirror `admin_cases` in main.py exactly, because every one of
 * them is validated server-side and a value the route does not know is a 400,
 * not an empty list. Three of them contradict each other and are handled
 * below.
 */

/** A value that can be typed in but is not yet a date the server will take. */
const WHOLE_DAY = /^\d{4}-\d{2}-\d{2}$/;

/** `'all'` is this page's own word for "send no status at all". */
type StatusFilter = CaseStatus | 'open' | 'all';

interface Filters {
  status: StatusFilter;
  /** The High-priority quick filter; the server takes one priority at a time. */
  high: boolean;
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
  status: 'all', high: false, unassigned: false, mine: false, assignee: '',
  category: '', dateFrom: '', dateTo: '', q: '',
};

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

const SOLVED: readonly CaseStatus[] = CASE_SOLVED;

export function Moderation() {
  const toast = useToast();
  const navigate = useNavigate();
  const [filters, setFilters] = useState<Filters>(EMPTY);
  const [page, setPage] = useState(1);
  /** What is in the search box, before the pause that turns it into a filter. */
  const [typed, setTyped] = useState('');
  const [list, setList] = useState<CaseListResponse | null>(null);
  const [categories, setCategories] = useState<ReportCategory[]>([]);
  const [assignees, setAssignees] = useState<FeedbackAssignee[]>([]);
  const [error, setError] = useState('');
  // Set by the controls that change the query, cleared by the answer: the rows
  // on screen are dimmed while they still belong to the previous filter.
  const [loading, setLoading] = useState(false);
  /** Only the newest request may write: see `load`. */
  const requestSeq = useRef(0);

  const query = useMemo<CaseQuery>(() => {
    // Built key by key rather than spread-and-blank, so a filter that is off
    // is absent from the URL instead of present and empty. The three
    // contradictory ones cannot all be set -- the handlers below see to that.
    const built: CaseQuery = { page };
    if (filters.status !== 'all') built.status = filters.status;
    if (filters.high) built.priority = 'High';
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
  }, [filters, page]);

  /**
   * One load, which only the newest request is allowed to finish.
   *
   * Without the sequence guard the search box races itself: typing "GY-A" and
   * then "GY-AB" leaves two requests in flight, and if the first answers last
   * the table fills with results for a query the admin has already moved past
   * -- with the box showing the newer text, so nothing on screen says why.
   * The same applies to a filter click while a slower one is still out.
   */
  const load = useCallback(() => {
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
        toast.error(errorMessage(err, 'Could not load the cases'));
      });
  }, [query, toast]);

  useEffect(() => { load(); }, [load]);

  // The filter pickers, loaded once. Neither is remembered or toasted on
  // failure, as on Support: an empty picker offers nothing to filter by, which
  // is no claim about the cases either way.
  useEffect(() => {
    let live = true;
    api.reportCategories()
      .then(found => { if (live) setCategories(found); })
      .catch(() => {});
    api.feedbackAssignees()
      .then(found => { if (live) setAssignees(found); })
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
  const openCount = counts
    ? CASE_STATUSES.reduce((n, s) => (SOLVED.includes(s) ? n : n + counts[s]), 0)
    : 0;

  const open = (id: number) => navigate(`/moderation/${id}`);

  return (
    <div>
      <div className="page-header">
        <div>
          <h1>Moderation Centre</h1>
          <p>Reports on travellers' spot photos, gathered into cases to work through.</p>
        </div>
      </div>

      <div className="panel">
        <div className="panel-head" style={{ justifyContent: 'flex-start' }}>
          <div className="seg" role="group" aria-label="Filter by status">
            <button className={filters.status === 'all' ? 'active' : ''}
                    onClick={() => filterBy({ status: 'all' })}>
              All ({allCount})
            </button>
            {/* "Open" is the route's own pseudo-status: every case that is not
                Resolved, Rejected or Closed, in one filter. */}
            <button className={filters.status === 'open' ? 'active' : ''}
                    onClick={() => filterBy({ status: 'open' })}>
              Open ({openCount})
            </button>
            {CASE_STATUSES.map(s => (
              <button key={s} className={filters.status === s ? 'active' : ''}
                      onClick={() => filterBy({ status: s })}>
                {s} ({counts?.[s] ?? 0})
              </button>
            ))}
          </div>
        </div>

        <div className="panel-head" style={{ justifyContent: 'flex-start' }}>
          <div className="seg" role="group" aria-label="Quick filters">
            <button className={filters.high ? 'active' : ''} aria-pressed={filters.high}
                    onClick={() => filterBy({ high: !filters.high })}>
              High priority
            </button>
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

        {error ? <LoadError message={error} onRetry={load} />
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
            <Pagination page={page} pageSize={CASE_PAGE_SIZE} total={list.total}
                        noun="case" onPage={turnPage} />
          </>)}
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
