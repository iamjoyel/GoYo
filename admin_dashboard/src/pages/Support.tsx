import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { CheckCircle2, Megaphone, MessageSquare, RotateCcw, Send } from 'lucide-react';
import { api, errorMessage, SUPPORT_STATUSES } from '../api';
import type {
  FeedbackAssignee, SupportQuery, SupportStatus, SupportThreadDetail, SupportThreadSummary,
} from '../api';
import { LoadError } from '../components/LoadError';
import { useToast } from '../components/toast-context';
import { lastPageOf } from '../lib/pager';

/** Time-ago for an ISO timestamp, matching the other admin pages. */
const timeAgo = (iso: string) => {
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

// The server clamps page_size to 1..100 (SUPPORT_PAGE_SIZE_MAX in main.py),
// and 25 mirrors SUPPORT_PAGE_SIZE_DEFAULT. There is deliberately no "all":
// the column holds one page, never the table.
const PAGE_SIZE = 25;

/** One line, clipped. The list column is 260px wide and a preview is a
 *  whole message; wrapping it would push four threads off the first screen. */
const ONE_LINE = {
  overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap',
} as const;

/** What the list is asking the server for; changing any of it refetches. */
type ListQuery = {
  page: number;
  /** "All" is the absence of a status filter, not a status the server knows. */
  status: 'All' | SupportStatus;
  /** An Active Admin's address, or "" for anyone. */
  assignee: string;
};

const asRequest = (query: ListQuery): SupportQuery => ({
  page: query.page,
  page_size: PAGE_SIZE,
  status: query.status === 'All' ? '' : query.status,
  assignee: query.assignee,
});

/**
 * Support inbox.
 *
 * The app's Get help screen promises a reply, so this is the other half of
 * that promise: one thread per traveller, and a reply box that marks their
 * questions answered when it sends.
 *
 * The database does the filtering, counting and paging. This page holds one
 * page of thread *summaries* — no messages at all — and asks again whenever
 * the query changes; a transcript arrives from its own endpoint when a
 * conversation is opened. `total` is the size of the current match and
 * `counts` is the whole table, which is why the segment chips can read higher
 * than the list below them without either being wrong.
 */
export default function Support() {
  const toast = useToast();
  const [query, setQuery] = useState<ListQuery>({ page: 1, status: 'All', assignee: '' });
  const [threads, setThreads] = useState<SupportThreadSummary[]>([]);
  /** Whole-table, for the chips — never a count of what is on screen. */
  const [counts, setCounts] = useState<Record<string, number>>({});
  const [waiting, setWaiting] = useState(0);
  // Page, size and match size as the server reported them *for the threads now
  // on screen*, rather than read back off `query`, so the range under the list
  // can never describe a different page to the one it sits under.
  const [shown, setShown] = useState({ page: 1, page_size: PAGE_SIZE, total: 0 });
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState('');
  // The same Active-Admin list the Feedback board assigns from: one endpoint
  // for it, reused here rather than written a second time.
  const [assignees, setAssignees] = useState<FeedbackAssignee[]>([]);

  // The open conversation: its address, its payload, and whichever of the two
  // arrived first.
  const [selected, setSelected] = useState<string | null>(null);
  const [detail, setDetail] = useState<SupportThreadDetail | null>(null);
  const [detailError, setDetailError] = useState('');
  const [reply, setReply] = useState('');
  const [sending, setSending] = useState(false);
  const [saving, setSaving] = useState(false);

  // Only the newest list request may write to the list. With a 30-second poll
  // running behind every filter change, a slow answer for one filter landing
  // after a fast answer for the next would leave threads on screen that the
  // chips above them say are filtered out.
  const requestSeq = useRef(0);
  // The address the conversation pane is showing, readable from a response
  // asked for before the selection moved on — and the flag that keeps the poll
  // from pulling the admin onto a different thread.
  const openEmail = useRef<string | null>(null);

  // Broadcast notice — pinned in the app's notification centre until the
  // traveller clears it, so it is the channel for things people must not miss.
  const [noticeTitle, setNoticeTitle] = useState('');
  const [noticeBody, setNoticeBody] = useState('');
  const [noticeTo, setNoticeTo] = useState('');
  const [noticeSending, setNoticeSending] = useState(false);

  const sendNotice = async () => {
    const title = noticeTitle.trim();
    if (!title) return;
    // This reaches every traveller at once and cannot be recalled, so it asks
    // first — a broadcast sent by a slipped click has no undo.
    const who = noticeTo.trim() ? noticeTo.trim() : 'EVERY traveller';
    if (!window.confirm(`Send "${title}" to ${who}?`)) return;
    setNoticeSending(true);
    try {
      const res = await api.sendNotice(title, noticeBody.trim(), noticeTo.trim());
      toast.success(`Notice sent to ${res.recipients} traveller(s)`);
      setNoticeTitle('');
      setNoticeBody('');
      setNoticeTo('');
    } catch (err) {
      toast.error(errorMessage(err, 'Could not send the notice'));
    } finally {
      setNoticeSending(false);
    }
  };

  /**
   * One conversation, fetched once, when it is opened.
   *
   * The list deliberately carries no messages, so this is the only thing that
   * loads a transcript — and it loads exactly the one being read. Fetching
   * the conversations the list is merely *showing* would put back the load
   * this rebuild exists to remove.
   */
  const loadDetail = useCallback((email: string) => {
    setDetailError('');
    api.supportThread(email)
      .then(data => { if (openEmail.current === email) setDetail(data); })
      .catch(err => {
        // Only for the conversation still open: a slow answer for one the
        // admin has already moved off would otherwise report its failure
        // over the one they are reading.
        if (openEmail.current !== email) return;
        setDetailError(errorMessage(err, 'Could not load this conversation'));
      });
  }, []);

  /** Open a conversation — one selection, one request. */
  const openThread = useCallback((email: string) => {
    // The ONE place the open conversation moves. `openEmail` exists only
    // because an async callback cannot read current state, so it has to
    // mirror `selected` exactly -- and it used to be reassigned by
    // loadDetail as well, which is how a refresh for a conversation the
    // admin had already left could make itself "the open one" again.
    openEmail.current = email;
    setSelected(email);
    // Cleared rather than left in place, so the pane cannot show the previous
    // traveller's messages under the new one's name for a moment.
    setDetail(null);
    setReply('');
    loadDetail(email);
  }, [loadDetail]);

  // Promise chain rather than async/await, so the state updates land in a
  // callback instead of synchronously in whatever called this — the same shape
  // the other pages use, and what react-hooks/set-state-in-effect asks for.
  const load = useCallback(() => {
    const seq = requestSeq.current + 1;
    requestSeq.current = seq;
    api.supportThreads(asRequest(query))
      .then(data => {
        if (seq !== requestSeq.current) return;
        setThreads(data.threads);
        // Assigned, never added to: `counts` is the server's whole-table
        // figure and supersedes whatever the chips were showing.
        setCounts(data.counts);
        setWaiting(data.waiting);
        setShown({ page: data.page, page_size: data.page_size, total: data.total });
        setLoadError('');
        // Only while nothing is open: the page's main surface should not start
        // empty, but a poll must never pull the admin off the conversation
        // they are in the middle of reading.
        if (!openEmail.current && data.threads.length > 0) openThread(data.threads[0].email);
        // Resolving the last thread of the last page under a status filter
        // leaves the browser asking for a page past the end of the match,
        // which the server answers honestly with no rows. Ask for the last
        // page that does exist rather than showing an empty list over a
        // total of 60.
        const lastPage = lastPageOf(data.total, data.page_size);
        if (data.page > lastPage) setQuery(q => ({ ...q, page: lastPage }));
      })
      .catch(err => {
        if (seq !== requestSeq.current) return;
        // Remembered rather than toasted: this list reloads every 30 seconds,
        // so one toast per failure would be two a minute for the length of an
        // outage. The panel says so for as long as it is true instead — and it
        // has to say something, or a request that never arrived reads as "no
        // one has asked anything yet".
        setLoadError(errorMessage(err, 'Could not load support threads'));
      })
      .finally(() => { if (seq === requestSeq.current) setLoading(false); });
  }, [query, openThread]);

  useEffect(() => {
    load();
    // Someone waiting on an answer should not depend on the admin refreshing.
    // The list alone polls: the open conversation is re-asked for when
    // something actually changes it, which is a reply or a resolve.
    const timer = setInterval(load, 30000);
    return () => clearInterval(timer);
  }, [load]);

  // Not remembered and not toasted, unlike the list: an empty picker offers
  // nobody to assign to, which is no claim about the conversations either way.
  useEffect(() => {
    let live = true;
    api.feedbackAssignees()
      .then(list => { if (live) setAssignees(list); })
      .catch(() => {});
    return () => { live = false; };
  }, []);

  const send = async () => {
    const text = reply.trim();
    // Captured, not read again after the await: this is who the reply was
    // written for, and it stays the recipient even if the admin moves on
    // while it is in flight.
    const to = selected;
    if (!text || !to || sending) return;
    setSending(true);
    try {
      await api.supportReply(to, text);
      toast.success('Reply sent');
      // Only if that conversation is still the one on screen. Clearing the
      // box and reloading the transcript unconditionally meant a reply sent
      // to one traveller wiped a half-typed answer to another and pulled
      // their transcript out from under them -- leaving the pane showing one
      // conversation while the reply box was still addressed to the other.
      if (openEmail.current === to) {
        setReply('');
        loadDetail(to);
      }
      // Always: a reply clears this thread's unread count and the `waiting`
      // figure in the header, whichever conversation is now open.
      load();
    } catch (err) {
      toast.error(errorMessage(err, 'Could not send the reply'));
    } finally {
      setSending(false);
    }
  };

  /**
   * Resolve, reopen or assign the open conversation.
   *
   * The server decides what a thread now says: the record it answers with
   * goes straight into the pane. The list is re-asked rather than patched,
   * because `counts`, `total` and which threads still match the filter all
   * move with a status change, and the response is the only honest source for
   * the whole-table figures.
   */
  const patchThread = (
    patch: { status?: SupportStatus; assignee_email?: string | null },
    done: string,
  ) => {
    if (!selected || saving) return;
    setSaving(true);
    api.updateSupportThread(selected, patch)
      .then(thread => {
        setDetail(prev => (prev && openEmail.current === selected ? { ...prev, thread } : prev));
        toast.success(done);
        load();
      })
      .catch(err => toast.error(errorMessage(err, 'Could not update this conversation')))
      .finally(() => setSaving(false));
  };

  /** A narrower match makes the page you were on meaningless: page 3 of a
   *  filter that now has one page is an empty list over a total of 60. */
  const filterBy = (patch: Partial<ListQuery>) => setQuery(q => ({ ...q, ...patch, page: 1 }));

  const assigneeNames = useMemo(
    () => new Map(assignees.map(a => [a.email, a.user_name || a.email])),
    [assignees],
  );

  /** The picker's addresses, with `current` among them even when the server
   *  did not offer it — which is what happens to an admin suspended since
   *  they were assigned. A select showing blank while somebody is assigned is
   *  the worse of the two. */
  const assigneeOptions = (current: string) => {
    const emails = [...assigneeNames.keys()];
    return current && !emails.includes(current) ? [current, ...emails] : emails;
  };

  const allCount = Object.values(counts).reduce((sum, n) => sum + n, 0);
  const pageCount = lastPageOf(shown.total, shown.page_size);

  // The server echoes back the page it was ASKED for and never clamps it
  // down, so between a match shrinking and the clamp in load() landing,
  // `shown.page` can point past the end — and the raw arithmetic then reads
  // "Showing 26–7 of 7", a range whose start is past its end. Everything the
  // footer says is said about the page that actually exists.
  const shownPage = Math.min(shown.page, pageCount);

  // "Showing 0–0 of 0" states a range that does not exist and "1–1 of 1" reads
  // badly, the same two cases Users.tsx spells out.
  const rangeLabel = shown.total === 0
    ? 'No conversations to show'
    : shown.total === 1
      ? '1 conversation'
      : `Showing ${(shownPage - 1) * shown.page_size + 1}–${
          Math.min(shownPage * shown.page_size, shown.total)} of ${shown.total} conversations`;

  // "No one has asked anything yet" is a claim about the whole table, so it
  // comes from the whole-table counts; a zero `total` only means this filter
  // matched nothing.
  const emptyMessage = allCount === 0
    ? 'No one has asked anything yet.'
    : query.assignee
      ? 'No conversations match these filters.'
      : query.status === 'All'
        ? 'No conversations match this filter.'
        : `No ${query.status.toLowerCase()} conversations.`;

  /**
   * The loaded conversation, and only when it is the one `selected` names.
   *
   * The transcript and the reply box now come from the same state, so the
   * pane cannot show one traveller's messages above a box addressed to
   * another -- the pairing the guards above make unlikely, this makes
   * impossible. A mismatch renders the spinner until the right one lands.
   */
  const openDetail = detail && detail.thread.email === selected ? detail : null;
  const thread = openDetail?.thread ?? null;
  const resolved = thread?.status === 'Resolved';

  return (
    // No wrapper .page here: Layout already renders one, and nesting them
    // applied the gutter twice — most visible on a phone, where it was eating
    // 32px of a 375px screen. The header class is .page-header like every
    // other page; .page-head was never defined and styled nothing.
    <div>
      <div className="page-header">
        <div>
        <h1>
          <MessageSquare size={20} style={{ verticalAlign: -3, marginRight: 8 }} />
          Support
        </h1>
        <p>
          {waiting === 0
            ? 'No questions waiting for a reply.'
            : `${waiting} conversation${waiting === 1 ? '' : 's'} waiting for a reply.`}
        </p>
        </div>
        {/* Whole-table counts on purpose, so these read the same however the
            list is filtered or paged. The chip sends a status to the server
            and the database narrows the match; "All" sends none. */}
        <div className="seg">
          <button
            className={query.status === 'All' ? 'active' : ''}
            onClick={() => filterBy({ status: 'All' })}
          >
            All ({allCount})
          </button>
          {SUPPORT_STATUSES.map(s => (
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

      <div className="panel" style={{ marginBottom: 16 }}>
        <div className="panel-head">
          <h2>
            <Megaphone size={16} style={{ verticalAlign: -3, marginRight: 7 }} />
            Send a notice
          </h2>
          <span style={{ fontSize: 12, color: 'var(--muted)' }}>
            Stays pinned in the app until the traveller clears it
          </span>
        </div>
        <div className="panel-body" style={{ display: 'grid', gap: 8 }}>
          <input
            className="input"
            value={noticeTitle}
            onChange={e => setNoticeTitle(e.target.value)}
            placeholder="Title — e.g. Scheduled maintenance on Sunday"
            maxLength={120}
          />
          <textarea
            className="input"
            value={noticeBody}
            onChange={e => setNoticeBody(e.target.value)}
            placeholder="Details (optional)"
            rows={2}
            maxLength={600}
          />
          <div style={{ display: 'flex', gap: 8 }}>
            <input
              className="input"
              type="email"
              value={noticeTo}
              onChange={e => setNoticeTo(e.target.value)}
              placeholder="One traveller's email — leave blank to send to everyone"
            />
            <button className="btn btn-primary" onClick={sendNotice}
                    disabled={noticeSending || !noticeTitle.trim()}>
              {noticeSending ? 'Sending…' : 'Send notice'}
            </button>
          </div>
        </div>
      </div>

      <div className="list-detail-cols">
        {/* Thread list */}
        <div className="panel">
          {/* The assignee filter sits directly over the list it narrows, and
              narrows it server-side. Nothing here filters `threads`, which is
              one page — doing that would hide threads from the page while
              leaving every other matching conversation just as unreachable.
              The bar stays put through a loading or failed state, so the
              filter doing the narrowing is always the one on screen. */}
          <div className="panel-head" style={{ padding: '12px 14px' }}>
            <select
              className="input"
              style={{ width: '100%' }}
              aria-label="Filter by assignee"
              value={query.assignee}
              onChange={e => filterBy({ assignee: e.target.value })}
            >
              <option value="">Any assignee</option>
              {assigneeOptions(query.assignee).map(email => (
                <option key={email} value={email}>{assigneeNames.get(email) ?? email}</option>
              ))}
            </select>
          </div>

          {loading ? (
            <div className="spinner" />
          ) : loadError ? (
            <LoadError message={loadError} onRetry={() => { setLoading(true); load(); }} />
          ) : threads.length === 0 ? (
            <div className="empty-state" style={{ padding: '32px 16px' }}>{emptyMessage}</div>
          ) : (
            /* The scroll cap is on the threads alone rather than the panel, so
               the footer under them stays reachable without scrolling past a
               full page of conversations to find it. */
            <div className="panel-scroll">
              {threads.map(t => (
                <button
                  key={t.email}
                  type="button"
                  onClick={() => openThread(t.email)}
                  style={{
                    display: 'block', width: '100%', textAlign: 'left',
                    padding: '12px 14px', border: 'none', cursor: 'pointer',
                    // A <button> does not inherit the page's colour: it falls
                    // back to the UA default, which is black. Without this the
                    // thread names were black on the near-black panel — 1.15:1,
                    // i.e. invisible — and this list is how the page is
                    // navigated. The fallbacks below were also wrong: neither
                    // --panel-hover nor the teal exist as tokens here.
                    color: 'var(--text)',
                    font: 'inherit',
                    borderLeft: t.email === selected
                      ? '3px solid var(--accent)' : '3px solid transparent',
                    background: t.email === selected
                      ? 'var(--surface-3)' : 'transparent',
                  }}
                >
                  <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8 }}>
                    <strong style={{ fontSize: 13, minWidth: 0, ...ONE_LINE }}>
                      {t.user_name}
                    </strong>
                    {t.unread > 0 && (
                      <span className="badge badge-danger" style={{ fontSize: 10, flexShrink: 0 }}>
                        {t.unread}
                      </span>
                    )}
                  </div>
                  {/* The newest message, one line of it. This is what the list
                      carries now instead of the conversation it came from. */}
                  {t.preview && (
                    <div style={{ fontSize: 12, color: 'var(--muted)', marginTop: 2, ...ONE_LINE }}>
                      {t.preview}
                    </div>
                  )}
                  <div style={{
                    display: 'flex', justifyContent: 'space-between', gap: 8,
                    fontSize: 11, color: 'var(--faint)', marginTop: 2,
                  }}>
                    <span style={{ flexShrink: 0 }}>{timeAgo(t.last_at)}</span>
                    {/* Whether it is finished and who has it — the two things
                        the thread record adds, said in the quietest voice the
                        stylesheet has, because the name above is what the
                        list is scanned for. */}
                    <span style={{ minWidth: 0, ...ONE_LINE }}>
                      {[
                        t.status === 'Resolved' ? 'Resolved' : '',
                        t.assignee_email
                          ? assigneeNames.get(t.assignee_email) ?? t.assignee_email : '',
                      ].filter(Boolean).join(' · ')}
                    </span>
                  </div>
                </button>
              ))}
            </div>
          )}

          {/* Hidden on a failed load, as Users.tsx hides its own: after a
              failure the count is unknown, not zero. The wording follows that
              footer too, down to the 0-row and 1-row cases. */}
          {!loadError && (
            <div className="pagination">
              <span>{rangeLabel}</span>
              <div className="pages">
                {/* Both the disabled state and the step come from the page
                    the server last reported, never from the pending `query`.
                    Reading one from each made a second click before the first
                    answer arrived step twice: Next, Next on two pages asked
                    for page 3, got an empty list, and bounced back off the
                    clamp. Stepping from `shownPage` makes that second click
                    idempotent instead. */}
                <button
                  className="btn btn-ghost btn-sm"
                  disabled={shownPage <= 1}
                  onClick={() => setQuery(q => ({ ...q, page: shownPage - 1 }))}
                >
                  Previous
                </button>
                <button
                  className="btn btn-ghost btn-sm"
                  disabled={shownPage >= pageCount}
                  onClick={() => setQuery(q => ({ ...q, page: shownPage + 1 }))}
                >
                  Next
                </button>
              </div>
            </div>
          )}
        </div>

        {/* Conversation */}
        <div className="panel">
          {loading && !selected ? (
            <div className="spinner" />
          ) : !selected ? (
            <div className="empty-state" style={{ padding: 24 }}>
              Pick a conversation.
            </div>
          ) : detailError ? (
            <LoadError message={detailError} onRetry={() => loadDetail(selected)} />
          ) : !openDetail || !thread ? (
            <div className="spinner" />
          ) : (
            <>
              <div className="panel-head">
                <div style={{ minWidth: 0 }}>
                  <h2 style={ONE_LINE}>{thread.user_name}</h2>
                  {/* The traveller's own address, and it belongs here: unlike
                      the Feedback board, writing back to them is the whole
                      point of this page. */}
                  <span style={{
                    display: 'block', fontSize: 12, color: 'var(--muted)',
                    wordBreak: 'break-all',
                  }}>
                    {thread.email}
                  </span>
                </div>
                {/* Both controls sit on the conversation they change rather
                    than over the list, so which thread a click will affect is
                    never in question. */}
                <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
                  <span className="badge badge-neutral">{thread.status}</span>
                  <select
                    className="input"
                    style={{ width: 150 }}
                    aria-label="Assign this conversation"
                    disabled={saving}
                    value={thread.assignee_email ?? ''}
                    onChange={e => {
                      const next = e.target.value;
                      patchThread(
                        // null, not "": the server reads an explicit null as
                        // "nobody", the same rule the Feedback picker follows.
                        { assignee_email: next || null },
                        next ? `Assigned to ${assigneeNames.get(next) ?? next}` : 'Unassigned',
                      );
                    }}
                  >
                    <option value="">Nobody</option>
                    {assigneeOptions(thread.assignee_email ?? '').map(email => (
                      <option key={email} value={email}>{assigneeNames.get(email) ?? email}</option>
                    ))}
                  </select>
                  {/* Resolving does not close the reply box: a thread can be
                      answered again after it is finished, and the server
                      keeps the two apart — a reply never changes status. */}
                  <button
                    className="btn btn-ghost btn-sm"
                    disabled={saving}
                    onClick={() => patchThread(
                      { status: resolved ? 'Open' : 'Resolved' },
                      resolved ? 'Reopened' : 'Marked resolved',
                    )}
                  >
                    {resolved
                      ? <><RotateCcw size={15} /> Reopen</>
                      : <><CheckCircle2 size={15} /> Resolve</>}
                  </button>
                </div>
              </div>
              <div className="panel-body panel-scroll-sm">
                {openDetail.messages.length === 0 ? (
                  /* Reachable, and not a failed load: a conversation whose
                     messages were purged keeps the thread record the list is
                     showing, so it can still be opened. */
                  <div className="empty-state" style={{ padding: 16 }}>
                    No messages in this conversation.
                  </div>
                ) : openDetail.messages.map((m, i) => (
                  <div
                    key={i}
                    style={{
                      display: 'flex',
                      justifyContent: m.sender === 'support' ? 'flex-end' : 'flex-start',
                      marginBottom: 8,
                    }}
                  >
                    <div
                      style={{
                        maxWidth: '78%', padding: '9px 13px', borderRadius: 14,
                        fontSize: 13, whiteSpace: 'pre-wrap',
                        // The dark teal text was picked for the #14b8a6
                        // fallback, but --accent is defined (and blue), so
                        // the fallback never applied and the real pairing
                        // was 3.8:1 at 13px. --accent is a mid blue: white
                        // on it is 3.68:1, still under AA, so the outgoing
                        // bubble takes the near-black page colour instead
                        // (5.25:1). --panel-hover is not a token either;
                        // --surface-3 is the panel's own raised surface.
                        background: m.sender === 'support'
                          ? 'var(--accent)' : 'var(--surface-3)',
                        color: m.sender === 'support' ? 'var(--bg)' : 'var(--text)',
                      }}
                    >
                      {m.text}
                      <div style={{ fontSize: 10, opacity: 0.7, marginTop: 4 }}>
                        {timeAgo(m.created_at)}
                      </div>
                    </div>
                  </div>
                ))}
              </div>
              <div style={{ display: 'flex', gap: 8, padding: 12, borderTop: '1px solid var(--border,#e5e7eb)' }}>
                <textarea
                  className="input"
                  value={reply}
                  onChange={e => setReply(e.target.value)}
                  placeholder="Write a reply…"
                  rows={2}
                  maxLength={2000}
                />
                <button className="btn btn-primary" onClick={send} disabled={sending || !reply.trim()}>
                  <Send size={15} style={{ verticalAlign: -2, marginRight: 6 }} />
                  {sending ? 'Sending…' : 'Send'}
                </button>
              </div>
            </>
          )}
        </div>
      </div>
    </div>
  );
}
