import { useCallback, useEffect, useId, useRef, useState } from 'react';
import { useLocation } from 'react-router-dom';
import { createPortal } from 'react-dom';
import { Eye, Gavel, Scale, Search, ShieldAlert, ShieldCheck, Undo2 } from 'lucide-react';
import {
  ACTION_KINDS, api, errorMessage, imageUrl, SAFETY_REASONS, SAFETY_SOURCES, SAFETY_STATUSES,
} from '../api';
import type {
  ActionKind, GroupAction, ModerationAction, ModerationAppeal, SafetyEvidenceItem, SafetyGroup,
  SafetyQuery, SafetyReport, SafetyReportDetail, SafetyReportList, SafetyStatus,
} from '../api';
import { auth } from '../auth';
import { ConfirmDialog } from '../components/ConfirmDialog';
import { LoadError } from '../components/LoadError';
import { Modal } from '../components/Modal';
import { usePerms } from '../components/perms-context';
import { useToast } from '../components/toast-context';
import { lastPageOf } from '../lib/pager';
import { serverTime, timeAgo } from '../lib/time';

/**
 * Safety: the one queue for every report, and the decisions taken on them.
 *
 * Three tabs for the three things a moderator does -- read reports, decide
 * appeals, review the actions in force. The page keeps the backend's split
 * between an allegation (a report), an automated indicator (a signal count)
 * and a confirmed violation (an action): nothing here turns a report into a
 * restriction without someone choosing an action and writing a reason the
 * person will read.
 *
 * Evidence is the one place GoYo holds the words of an offline conversation.
 * The detail shows only its metadata. Reading it takes a written reason,
 * every view is recorded in the audit log, and the text is rendered as plain
 * text -- never as HTML, never as a link.
 */

const PAGE_SIZE = 25;

const dateOnly = (iso: string | null | undefined) =>
  iso ? serverTime(iso).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' }) : 'until revoked';

const SOURCE_LABEL: Record<string, string> = {
  nearby: 'Nearby', nearby_legacy: 'Nearby (old app)', connect: 'Connect',
};

const KIND_LABEL: Record<ActionKind, string> = {
  warning: 'Warning',
  nearby_restricted: 'Nearby restricted',
  connect_restricted: 'Connect restricted',
  suspended: 'Suspended',
  photos_restricted: 'Photo uploads restricted',
};

/** What each kind does, in the words the form shows before it is issued. */
const KIND_EFFECT: Record<ActionKind, string> = {
  warning: 'A record they can see. Nothing is stopped.',
  nearby_restricted: 'No new Nearby certificate and no linking from Nearby.',
  connect_restricted: 'No likes, intros or messages on Connect, and hidden from others. They can still read.',
  suspended: 'Signed out everywhere and unable to sign in.',
  photos_restricted: 'No new or replaced spot photos. Evidence and support attachments still work, so they can answer the case this came from.',
};

const statusBadge = (s: SafetyStatus) =>
  s === 'Actioned' ? 'badge badge-danger' : s === 'Dismissed' ? 'badge badge-neutral'
    : s === 'Under review' ? 'badge badge-warning' : 'badge badge-accent';

/** What a report about a group is about. The other contexts are words already. */
const CONTEXT_LABEL: Record<string, string> = {
  group_message: 'Group message', group_name: 'Group name', group_photo: 'Group photo',
};

/**
 * Evidence the server took from what it had stored itself, so nobody could put
 * words in another person's mouth. The other kinds are words already.
 */
const SERVER_READ: Record<string, string> = {
  group_message: 'Group message',
  group_message_edited: 'Group message, as last edited',
  group_name: 'Group name',
  group_photo: 'Group photo',
  shared_trip: 'Shared trip',
};
/** A message whose key was damaged: the evidence says that, not what it said. */
const UNOPENED = 'group_message_unopened';
const evidenceLabel = (kind: string) =>
  kind === UNOPENED ? 'Group message that could not be opened' : SERVER_READ[kind] ?? kind;

/** Why a report names no account. A key is only ever part of a Nearby one. */
const nobodyNamed = (r: SafetyReport) => {
  if (r.reported_key) return 'No account found for this key';
  if (r.context === 'group_name') {
    return 'Nobody to name: whoever chose this name was erased, or GoYo had reset it';
  }
  return r.group_id != null
    ? 'The account this is about has been erased' : 'No account is linked to this report';
};

/** What the evidence view can honestly say about one item's signature. */
const signatureLabel = (e: SafetyEvidenceItem) => {
  if (e.kind === UNOPENED) return 'not signed: the server could not open it';
  if (e.kind in SERVER_READ) return "not signed: read by the server itself, not the reporter's copy";
  if (e.kind === 'legacy_text' || e.kind === 'quote') return "not signed: the reporter's own copy";
  if (!e.readable || e.text === null) return 'signature could not be checked';
  return e.sig_recheck ? 'signature checked again: valid' : 'signature not valid';
};

const TABS = ['reports', 'appeals', 'actions'] as const;
type Tab = (typeof TABS)[number];

export default function Safety() {
  // Keyed on the visit, as on the Feedback page: following a bell link while
  // already here opens the queue it named, not the tab and filters left open.
  const { key, search } = useLocation();
  const asked = new URLSearchParams(search).get('tab');
  return <SafetyTabs key={key} initial={TABS.find(t => t === asked) ?? 'reports'} />;
}

function SafetyTabs({ initial }: { initial: Tab }) {
  const [tab, setTab] = useState<Tab>(initial);
  return (
    <div>
      <div className="page-header">
        <div>
          <h1>Safety records</h1>
          <p>Every report about a person, every appeal, and the actions in force.</p>
        </div>
        <div className="seg">
          <button className={tab === 'reports' ? 'active' : ''} onClick={() => setTab('reports')}>Reports</button>
          <button className={tab === 'appeals' ? 'active' : ''} onClick={() => setTab('appeals')}>Appeals</button>
          <button className={tab === 'actions' ? 'active' : ''} onClick={() => setTab('actions')}>Actions</button>
        </div>
      </div>
      {tab === 'reports' && <ReportsTab />}
      {tab === 'appeals' && <AppealsTab />}
      {tab === 'actions' && <ActionsTab />}
    </div>
  );
}

// ── Reports ──────────────────────────────────────────────────────────────────

type ReportQuery = Required<Pick<SafetyQuery, 'page' | 'source' | 'reason' | 'verified' | 'q'>> & {
  status: 'All' | SafetyStatus;
};

function ReportsTab() {
  const toast = useToast();
  const [query, setQuery] = useState<ReportQuery>({
    page: 1, status: 'Open', source: '', reason: '', verified: '', q: '',
  });
  const [typed, setTyped] = useState('');
  const [list, setList] = useState<SafetyReportList | null>(null);
  const [error, setError] = useState('');
  // Set by the controls that change the query, cleared by the answer: the
  // rows on screen are dimmed while they belong to the previous filter.
  const [loading, setLoading] = useState(false);
  const [openId, setOpenId] = useState<number | null>(null);
  // Always the same one: given a new one, the report would listen for Escape
  // anew, after a dialog that is open over it, and close along with that.
  const closeReport = useCallback(() => setOpenId(null), []);
  // A slower, older response must never overwrite a newer one.
  const requestSeq = useRef(0);

  // State is only ever set from the answer, never synchronously in the effect
  // that calls this: the error clears when a load succeeds, not when it starts.
  const load = useCallback(() => {
    const seq = ++requestSeq.current;
    return api.safetyReports({
      ...query, status: query.status === 'All' ? '' : query.status, page_size: PAGE_SIZE,
    })
      .then(res => {
        if (seq !== requestSeq.current) return;
        setList(res);
        setError('');
        setLoading(false);
        // Closing the last case on the last page leaves that page empty. Ask
        // for the page that does exist rather than drawing "No reports" over
        // a total that is not zero (the same clamp as Support and Feedback).
        const lastPage = lastPageOf(res.total, res.page_size);
        if (res.page > lastPage) setQuery(q => ({ ...q, page: lastPage }));
      })
      .catch(err => {
        if (seq !== requestSeq.current) return;
        setLoading(false);
        setError(errorMessage(err, 'Could not load reports'));
        toast.error(errorMessage(err, 'Could not load reports'));
      });
  }, [query, toast]);

  useEffect(() => { load(); }, [load]);

  // Typing waits 300 ms before it becomes a query, so a search is one request.
  useEffect(() => {
    const t = setTimeout(() => setQuery(q => (q.q === typed ? q : { ...q, q: typed, page: 1 })), 300);
    return () => clearTimeout(t);
  }, [typed]);

  const filterBy = (patch: Partial<ReportQuery>) => {
    setLoading(true);
    setQuery(q => ({ ...q, ...patch, page: 1 }));
  };
  const turnPage = (delta: number) => {
    setLoading(true);
    setQuery(q => ({ ...q, page: q.page + delta }));
  };
  const counts = list?.counts;
  const allCount = counts ? Object.values(counts).reduce((a, b) => a + b, 0) : 0;
  const pageCount = list ? lastPageOf(list.total, PAGE_SIZE) : 1;

  return (
    <div className="panel">
      <div className="panel-head" style={{ justifyContent: 'flex-start', flexWrap: 'wrap', gap: 8 }}>
        <div className="seg">
          <button className={query.status === 'All' ? 'active' : ''} onClick={() => filterBy({ status: 'All' })}>
            All ({allCount})
          </button>
          {SAFETY_STATUSES.map(s => (
            <button key={s} className={query.status === s ? 'active' : ''} onClick={() => filterBy({ status: s })}>
              {s} ({counts?.[s] ?? 0})
            </button>
          ))}
        </div>
        <div className="input-icon-wrap" style={{ flex: '1 1 180px', minWidth: 160, maxWidth: 280 }}>
          <Search size={15} />
          <input className="input" placeholder="Email or key prefix…" value={typed}
                 onChange={e => setTyped(e.target.value)} />
        </div>
        <select className="input" style={{ width: 150 }} aria-label="Filter by source"
                value={query.source} onChange={e => filterBy({ source: e.target.value })}>
          <option value="">Any source</option>
          {SAFETY_SOURCES.map(s => <option key={s} value={s}>{SOURCE_LABEL[s]}</option>)}
        </select>
        <select className="input" style={{ width: 140 }} aria-label="Filter by reason"
                value={query.reason} onChange={e => filterBy({ reason: e.target.value })}>
          <option value="">Any reason</option>
          {SAFETY_REASONS.map(r => <option key={r} value={r}>{r}</option>)}
        </select>
        <select className="input" style={{ width: 150 }} aria-label="Filter by evidence"
                value={query.verified} onChange={e => filterBy({ verified: e.target.value })}>
          <option value="">Any evidence</option>
          <option value="true">Verified evidence</option>
          <option value="false">Unverified</option>
        </select>
      </div>

      {error ? <LoadError message={error} onRetry={load} />
        : !list ? <div className="spinner" />
        : list.items.length === 0 ? (
          <div className="empty-state"><ShieldCheck size={32} /><p>No reports match.</p></div>
        ) : (<>
          <div className="table-wrap panel-scroll" style={loading ? { opacity: 0.5 } : undefined} aria-busy={loading}>
            <table>
              <thead>
                <tr>
                  <th>Filed</th><th>Source</th><th>Reason</th><th>Reporter</th>
                  <th>About</th><th>Evidence</th><th>Status</th><th>Assignee</th>
                </tr>
              </thead>
              <tbody>
                {list.items.map(r => (
                  <tr
                    key={r.id}
                    style={{ cursor: 'pointer' }}
                    onClick={e => {
                      // The row's own button is a real control: a click on it
                      // has already done this, and a click that merely ends a
                      // drag over an address somebody is copying is not a
                      // request to open anything. Same two guards the Feedback
                      // table carries, for the same reasons.
                      if ((e.target as HTMLElement).closest('button, a, input, select, textarea, label')) return;
                      if (window.getSelection()?.toString()) return;
                      setOpenId(r.id);
                    }}
                  >
                    <td>
                      {/* Opening a report was a click on the row and nothing
                          else, so a keyboard could not do it at all. One focus
                          stop per row rather than a tabIndex on the <tr>: this
                          is the same action as a real control, so it is one --
                          exactly how the Feedback table solves it. */}
                      <button
                        type="button"
                        className="link-btn"
                        style={{ color: 'var(--muted)', fontWeight: 400 }}
                        aria-label={`Open report #${r.id}, filed ${timeAgo(r.created_at)}`}
                        title={r.created_at}
                        onClick={() => setOpenId(r.id)}
                      >
                        {timeAgo(r.created_at)}
                      </button>
                    </td>
                    <td>{SOURCE_LABEL[r.source] ?? r.source}</td>
                    <td>{r.reason}</td>
                    <td>{r.reporter}</td>
                    <td>
                      {r.reported_email ?? (r.reported_key
                        ? <span title={r.reported_key}>key {r.reported_key.slice(0, 8)}…</span>
                        : 'No account')}
                    </td>
                    <td>
                      {r.evidence_verified
                        ? <span className="badge badge-success">Verified</span>
                        : r.evidence_count > 0
                          ? (
                            <span className="badge badge-neutral">
                              {r.evidence_count} {r.group_id != null ? 'from the server' : 'unverified'}
                            </span>
                          )
                          : <span className="badge badge-neutral">None</span>}
                    </td>
                    <td><span className={statusBadge(r.status)}>{r.status}</span></td>
                    <td>{r.assigned_to ?? '—'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <div className="pagination">
            <span>{list.total} report{list.total === 1 ? '' : 's'}</span>
            <div className="pages">
              <button className="btn btn-ghost btn-sm" disabled={list.page <= 1}
                      onClick={() => turnPage(-1)}>Previous</button>
              <button className="btn btn-ghost btn-sm" disabled={list.page >= pageCount}
                      onClick={() => turnPage(1)}>Next</button>
            </div>
          </div>
        </>)}
      {openId !== null && (
        <ReportDetail id={openId} onClose={closeReport} onChanged={load} />
      )}
    </div>
  );
}

function ReportDetail({ id, onClose, onChanged }: { id: number; onClose: () => void; onChanged: () => void }) {
  return (
    <Modal isOpen title={`Report #${id}`} onClose={onClose} width={720} closeOnEscape>
      <ReportBody id={id} onChanged={onChanged} />
    </Modal>
  );
}

/** One report about a person: in the dialog above, and as the Inbox's pane. */
export function ReportBody({ id, onChanged }: {
  id: number;
  /** After a change was saved, with the status it left the report in. */
  onChanged: (status: SafetyStatus | undefined) => void;
}) {
  const toast = useToast();
  const [detail, setDetail] = useState<SafetyReportDetail | null>(null);
  const [error, setError] = useState('');
  const [evidence, setEvidence] = useState<SafetyEvidenceItem[] | null>(null);
  const [viewReason, setViewReason] = useState('');
  const [busy, setBusy] = useState(false);
  // A save and an action can each reload this; the later answer must win. One
  // that fails takes nothing away: neither what is on the screen, with a dialog
  // that may be open over it, nor an earlier answer that is still to come.
  const requestSeq = useRef(0);
  const shownSeq = useRef(0);
  // How often something was done to the group: a load that began before the
  // last time knows the rest of the report, but not the group.
  const groupSeq = useRef(0);

  const show = useCallback((d: SafetyReportDetail, seq: number, asOf: number) => {
    if (seq < shownSeq.current) return;
    shownSeq.current = seq;
    setDetail(old => (old && asOf !== groupSeq.current ? { ...d, group: old.group } : d));
    setError('');
  }, []);
  const load = useCallback(() => {
    const seq = ++requestSeq.current;
    const asOf = groupSeq.current;
    return api.safetyReport(id)
      .then(d => { show(d, seq, asOf); return d.report.status; })
      .catch((err): undefined => {
        if (seq > shownSeq.current) setError(errorMessage(err, 'Could not load the report'));
      });
  }, [id, show]);
  useEffect(() => { load(); }, [load]);

  const save = async (patch: { status?: SafetyStatus; assigned_to?: string; resolution?: string }) => {
    setBusy(true);
    try {
      await api.updateSafetyReport(id, patch);
      toast.success('Saved');
      onChanged(await load());
    } catch (err) {
      toast.error(errorMessage(err, 'Could not save the change'));
    } finally { setBusy(false); }
  };

  const groupChanged = (group: SafetyGroup) => {
    groupSeq.current += 1;
    setDetail(d => d && { ...d, group });
  };
  // Something done to the group failed, perhaps because it is closed or gone,
  // or only the answer was lost. If this fails as well the report stays as it
  // is, with what was typed into it.
  const lookAgain = () => {
    const seq = ++requestSeq.current;
    const asOf = groupSeq.current;
    api.safetyReport(id).then(d => show(d, seq, asOf), () => {});
  };

  const readEvidence = async () => {
    setBusy(true);
    try {
      setEvidence(await api.viewEvidence(id, viewReason.trim()));
    } catch (err) {
      toast.error(errorMessage(err, 'Could not open the evidence'));
    } finally { setBusy(false); }
  };

  const r = detail?.report;
  return (
    <>
      {error && <LoadError message={error} onRetry={load} />}
      {!detail || !r ? !error && <div className="spinner" />
        : (<>
          <div className="grid-2">
            <div>
              <div className="metric-label">Allegation</div>
              <p style={{ margin: '4px 0' }}>
                <strong>{r.reason}</strong> · {SOURCE_LABEL[r.source] ?? r.source}
                {r.context ? ` · ${CONTEXT_LABEL[r.context] ?? r.context}` : ''}
              </p>
              <p style={{ margin: '4px 0', color: 'var(--muted)' }}>
                Reporter {r.reporter} · seen {timeAgo(r.captured_at)} · filed {timeAgo(r.created_at)}
              </p>
              {r.note && <p style={{ whiteSpace: 'pre-wrap', margin: '8px 0' }}>{r.note}</p>}
            </div>
            <div>
              <div className="metric-label">About</div>
              <p style={{ margin: '4px 0' }}>{r.reported_email ?? nobodyNamed(r)}</p>
              {r.reported_key && <p style={{ margin: '4px 0', fontFamily: 'monospace', fontSize: '0.75rem', wordBreak: 'break-all' }}>{r.reported_key}</p>}
            </div>
          </div>

          {(r.reported_email || r.reported_key) && <SubjectPanel detail={detail} />}
          {detail.group && r.group_id != null && (
            <GroupPanel reportId={r.id} groupId={r.group_id} group={detail.group}
                        onChanged={groupChanged} onFailed={lookAgain} />
          )}

          <div className="field" style={{ marginTop: 16 }}>
            <div className="metric-label">Evidence ({detail.evidence.length})</div>
            {detail.evidence.length === 0 ? <p style={{ color: 'var(--muted)' }}>No messages were attached.</p> : (
              <ul style={{ listStyle: 'none', padding: 0, margin: '6px 0' }}>
                {detail.evidence.map(e => (
                  <li key={e.id} style={{ display: 'flex', gap: 8, alignItems: 'center', margin: '4px 0' }}>
                    <span>{evidenceLabel(e.kind)}</span>
                    <span style={{ color: 'var(--muted)' }}>{timeAgo(e.sent_at)}</span>
                    <span className={e.sig_valid ? 'badge badge-success' : 'badge badge-neutral'}>
                      {e.sig_valid ? 'Signed by the reported key'
                        : e.kind === UNOPENED ? 'Could not be opened'
                          : e.kind in SERVER_READ ? 'Read by the server' : 'Not signed'}
                    </span>
                    {e.sig_valid && (
                      <span className={e.recipient_bound ? 'badge badge-success' : 'badge badge-warning'}>
                        {e.recipient_bound ? 'Sent to the reporter' : 'Recipient not proven'}
                      </span>
                    )}
                  </li>
                ))}
              </ul>
            )}
          </div>

          {detail.evidence.length > 0 && (evidence ? (
            <div className="panel" style={{ margin: '8px 0 16px', padding: 12 }}>
              <p style={{ fontSize: '0.78rem', color: 'var(--faint)', marginTop: 0 }}>
                This view is recorded in the audit log. Links in these messages are shown as text and never opened.
              </p>
              {evidence.map(e => (
                <div key={e.id} style={{ margin: '8px 0' }}>
                  <div style={{ fontSize: '0.75rem', color: 'var(--muted)' }}>
                    {evidenceLabel(e.kind)} · {timeAgo(e.sent_at)} · {signatureLabel(e)}
                  </div>
                  {/* Plain text only: React escapes it, and nothing here is ever linkified. */}
                  {e.kind === 'group_photo' && e.readable && e.text ? (
                    <GroupPhoto path={e.text} alt="Reported group photo" />
                  ) : (
                    <p style={{ whiteSpace: 'pre-wrap', wordBreak: 'break-word', margin: '2px 0' }}>
                      {e.readable ? (e.text ?? '(no text)') : '(could not be decrypted)'}
                    </p>
                  )}
                </div>
              ))}
            </div>
          ) : (
            <div className="field" style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
              <input className="input" style={{ flex: 1 }} value={viewReason} maxLength={300}
                     placeholder="Why you need to read these messages (recorded)"
                     onChange={e => setViewReason(e.target.value)} />
              <button className="btn btn-ghost btn-sm" disabled={busy || viewReason.trim().length < 10}
                      onClick={readEvidence}>
                <Eye size={14} /> View evidence
              </button>
            </div>
          ))}

          <TriageControls report={r} busy={busy} onSave={save} />
          <IssueActionForm report={r} onIssued={async () => onChanged(await load())} />
        </>)}
    </>
  );
}

function SubjectPanel({ detail }: { detail: SafetyReportDetail }) {
  const s = detail.subject;
  const signals = Object.entries(s.signals);
  return (
    <div className="panel" style={{ margin: '16px 0', padding: 12 }}>
      <div className="metric-label">This person, so far</div>
      <p style={{ margin: '6px 0' }}>
        {s.reports_total} report{s.reports_total === 1 ? '' : 's'} ·{' '}
        {s.distinct_reporters_30d} different reporter{s.distinct_reporters_30d === 1 ? '' : 's'} in 30 days
        ({s.distinct_reporters_90d} in 90) · {s.verified_evidence} verified message{s.verified_evidence === 1 ? '' : 's'}
        {s.open_appeals > 0 ? ` · ${s.open_appeals} open appeal${s.open_appeals === 1 ? '' : 's'}` : ''}
      </p>
      {signals.length > 0 && (
        <p style={{ margin: '6px 0', color: 'var(--muted)' }}>
          Automated signals (counts, not verdicts): {signals.map(([k, v]) => `${k} ${v}`).join(' · ')}
        </p>
      )}
      {s.actions.length > 0 && (
        <ul style={{ margin: '6px 0', paddingLeft: 18 }}>
          {s.actions.map(a => (
            <li key={a.id}>
              {KIND_LABEL[a.kind]} · {a.category} · {timeAgo(a.created_at)}
              {a.live ? ` · in force ${a.expires_at ? `until ${dateOnly(a.expires_at)}` : 'until revoked'}` : ' · ended'}
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}

/** A group's photo, or why there is none to see. */
function GroupPhoto({ path, alt }: { path: string; alt: string }) {
  const [failed, setFailed] = useState(false);
  const src = imageUrl(path);
  if (!src || failed) {
    return (
      <p style={{ margin: '4px 0', color: 'var(--muted)' }}>
        {src ? 'This photo no longer loads. It may have been replaced or deleted since.'
          : 'This photo is not stored anywhere this panel may load it from.'}
      </p>
    );
  }
  return (
    <img src={src} alt={alt} onError={() => setFailed(true)}
         style={{ display: 'block', maxWidth: '100%', maxHeight: 240, margin: '6px 0', borderRadius: 'var(--radius-sm)' }} />
  );
}

const GROUP_ACTIONS: GroupAction[] = ['reset-name', 'reset-photo', 'close'];

/** GROUP_RESET_NAME on the server. */
const GROUP_RESET_NAME = 'Group';

const GROUP_ACTION: Record<GroupAction, {
  label: string; title: string; effect: string; confirm: string; busy: string; done: string;
}> = {
  'reset-name': {
    label: 'Reset name…', title: "Reset this group's name?",
    effect: `The group is called “${GROUP_RESET_NAME}” until one of its admins names it again. `
      + 'Its members read that GoYo did it, not who or why.',
    confirm: 'Reset name', busy: 'Resetting…', done: 'Name reset',
  },
  'reset-photo': {
    label: 'Reset photo…', title: "Reset this group's photo?",
    effect: 'The photo comes off and its file is deleted, so a report about it can no longer show it. '
      + 'This cannot be undone. The admins of the group can set another. '
      + 'Its members read that GoYo did it, not who or why.',
    confirm: 'Reset photo', busy: 'Resetting…', done: 'Photo reset',
  },
  close: {
    label: 'Close group…', title: 'Close this group?',
    effect: 'Nobody can open this group any more, and it is erased after 30 days with its messages and photo. '
      + 'This cannot be undone.',
    confirm: 'Close group', busy: 'Closing…', done: 'Group closed',
  },
};

/** Why a button has nothing to do. */
const GROUP_HELD = {
  closed: 'This group is closed. Nobody can open it, and it is erased 30 days after it was closed.',
  'reset-name': `The name is already “${GROUP_RESET_NAME}”.`,
  'reset-photo': 'This group has no photo.',
};

/**
 * The group a report is about, as it is now, and what can be done to it. What
 * was reported is in the evidence, and may be gone from here by now.
 */
function GroupPanel({ reportId, groupId, group, onChanged, onFailed }: {
  reportId: number; groupId: number; group: SafetyGroup;
  onChanged: (group: SafetyGroup) => void; onFailed: () => void;
}) {
  const toast = useToast();
  const { can } = usePerms();
  const ids = useId();
  const [asking, setAsking] = useState<GroupAction | null>(null);
  // What the dialog was opened to take off. Whatever it became meanwhile is
  // behind the dialog, and nobody has looked at it.
  const [shown, setShown] = useState<string>();
  const [reason, setReason] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  // The dialog gives the focus back to the button that opened it. When that
  // one has nothing to do any more, or is gone, it comes here instead.
  const panel = useRef<HTMLDivElement>(null);
  const wasAsking = useRef(false);
  useEffect(() => {
    if (wasAsking.current && asking === null && document.activeElement === document.body) {
      panel.current?.focus();
    }
    wasAsking.current = asking !== null;
  }, [asking]);

  const held = (action: GroupAction) => {
    if (group.closed) return 'closed';
    if (action === 'reset-name' && group.name === GROUP_RESET_NAME) return action;
    if (action === 'reset-photo' && !group.photo_url) return action;
    return null;
  };
  const reasonsHeld = [...new Set(GROUP_ACTIONS.map(held))].filter(why => why !== null);

  const said = reason.trim();
  const act = async () => {
    if (!asking || busy) return;
    setBusy(true); setError('');
    try {
      const answer = await api.moderateGroup(groupId, asking, { report_id: reportId, reason: said, shown });
      toast.success(answer.changed ? GROUP_ACTION[asking].done : 'Nothing was left to do. The group is shown as it is now.');
      onChanged(answer.group);
      setAsking(null);
    } catch (err) {
      setError(errorMessage(err, 'Could not change the group'));
      onFailed();
    } finally { setBusy(false); }
  };

  return (
    <div ref={panel} className="panel" role="group" aria-label="Group" tabIndex={-1}
         style={{ margin: '16px 0', padding: 12 }}>
      <div className="metric-label">Group, as it is now</div>
      {group.erased ? (
        <p style={{ margin: '6px 0', color: 'var(--muted)' }}>
          This group no longer exists. Its name, photo and messages have been erased.
        </p>
      ) : (<>
        <p style={{ margin: '6px 0', wordBreak: 'break-word' }}>
          {group.name === null
            ? 'Its name and photo are only shown to admins who may view evidence'
            : <strong>{group.name}</strong>}
          {group.people !== null && ` · ${group.people} ${group.people === 1 ? 'person' : 'people'}`}
          {group.closed && <>{' '}<span className="badge badge-neutral">Closed</span></>}
        </p>
        {group.photo_url && <GroupPhoto key={group.photo_url} path={group.photo_url} alt="The group's photo now" />}
        {!can('account.restrict') ? (
          <p style={{ margin: '6px 0', color: 'var(--muted)' }}>
            Your admin role may read this report but not act on the group.
          </p>
        ) : (<>
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', margin: '8px 0' }}>
            {GROUP_ACTIONS.map(action => {
              const why = held(action);
              return (
                <button key={action} type="button" disabled={why !== null}
                        className={action === 'close' ? 'btn btn-danger btn-sm' : 'btn btn-ghost btn-sm'}
                        aria-describedby={why ? `${ids}-${why}` : undefined}
                        onClick={() => {
                          setAsking(action); setReason(''); setError('');
                          setShown((action === 'reset-name' ? group.name
                            : action === 'reset-photo' ? group.photo_url : null) ?? undefined);
                        }}>
                  {GROUP_ACTION[action].label}
                </button>
              );
            })}
          </div>
          {reasonsHeld.map(why => (
            <p key={why} id={`${ids}-${why}`} style={{ fontSize: '0.78rem', color: 'var(--faint)', margin: '4px 0' }}>
              {GROUP_HELD[why]}
            </p>
          ))}
        </>)}
      </>)}
      {/* Outside the branches above: a refusal can be because the group is
          gone, and has to stay to be read. It cannot be put away while it
          runs, or the answer would have nowhere to go. */}
      {asking && (
        <Modal isOpen title={GROUP_ACTION[asking].title} onClose={() => { if (!busy) setAsking(null); }} closeOnEscape
               footer={<>
                 <button className="btn btn-ghost btn-sm" disabled={busy} onClick={() => setAsking(null)}>Cancel</button>
                 {/* Not disabled while it runs, which would drop the focus out
                     of the dialog: act() ignores a second click. */}
                 <button className="btn btn-danger btn-sm" disabled={said.length < 10} aria-disabled={busy} onClick={act}>
                   {busy ? GROUP_ACTION[asking].busy : GROUP_ACTION[asking].confirm}
                 </button>
               </>}>
          <p>{GROUP_ACTION[asking].effect}</p>
          <div className="field" style={{ marginTop: 12 }}>
            <label htmlFor={`${ids}-reason`}>Reason (at least 10 characters)</label>
            <textarea id={`${ids}-reason`} className="input" rows={3} value={reason} maxLength={1000}
                      readOnly={busy} aria-describedby={`${ids}-hint`} onChange={e => setReason(e.target.value)} />
            <p id={`${ids}-hint`} style={{ fontSize: '0.78rem', color: 'var(--faint)', marginTop: 6 }}>
              It goes into the audit log, so write no personal details or message text in it. The group never sees it.
            </p>
          </div>
          {error && <p role="alert" style={{ color: 'var(--danger)', fontSize: '0.85rem', marginTop: 10 }}>{error}</p>}
        </Modal>
      )}
    </div>
  );
}

function TriageControls({ report, busy, onSave }: {
  report: SafetyReport; busy: boolean;
  onSave: (patch: { status?: SafetyStatus; assigned_to?: string; resolution?: string }) => Promise<void>;
}) {
  const me = auth.get()?.email ?? '';
  return (
    <div className="field">
      <div className="metric-label">Triage</div>
      <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center', marginTop: 6 }}>
        <select className="input" style={{ width: 160 }} aria-label="Status" value={report.status} disabled={busy}
                onChange={e => onSave({ status: e.target.value as SafetyStatus })}>
          {SAFETY_STATUSES.map(s => <option key={s} value={s}>{s}</option>)}
        </select>
        <button className="btn btn-ghost btn-sm" disabled={busy || report.assigned_to === me}
                onClick={() => onSave({ assigned_to: me })}>Assign to me</button>
        {/* Keyed on the value the server holds, so a successful save remounts
            the field showing what was actually stored, and a failed one leaves
            the typed text in place to retry. The note used to be seeded from
            the first render and never re-synced, so a trimmed or truncated
            value — or another admin's edit arriving on the refetch — stayed
            hidden behind the text that had been typed. Same device as the
            BlurInput on the Feedback sheet. */}
        <input className="input" key={`resolution-${report.id}-${report.resolution ?? ''}`}
               style={{ flex: 1, minWidth: 200 }} defaultValue={report.resolution ?? ''} maxLength={1000}
               placeholder="Resolution note (internal)"
               onBlur={e => {
                 const next = e.currentTarget.value;
                 if (next !== (report.resolution ?? '')) onSave({ resolution: next });
               }} />
      </div>
      {report.resolved_at && (
        <p style={{ fontSize: '0.78rem', color: 'var(--faint)' }}>
          Closed {timeAgo(report.resolved_at)}. Its evidence is deleted automatically: 90 days after closing,
          or after any linked action and its 30-day appeal window, at most a year.
        </p>
      )}
    </div>
  );
}

function IssueActionForm({ report, onIssued }: { report: SafetyReport; onIssued: () => Promise<void> }) {
  const toast = useToast();
  const [kind, setKind] = useState<ActionKind>('warning');
  const [reason, setReason] = useState('');
  const [note, setNote] = useState('');
  const [days, setDays] = useState('30');
  const [confirmSuspend, setConfirmSuspend] = useState(false);
  const [busy, setBusy] = useState(false);
  // A certificate lasts 14 days, so that is the longest an offline phone can
  // go on looking "verified" after a Nearby restriction. Fixed when the form
  // opens rather than recomputed on every render.
  const [certBy] = useState(() => new Date(Date.now() + 14 * 86400000));

  if (!report.reported_email) {
    return (
      <p style={{ color: 'var(--muted)' }}>
        {report.reported_key ? 'No account is linked to this key' : 'There is no account to act on'}, so no action can
        be taken. The report stays as a record.
      </p>
    );
  }
  const duration = days.trim() === '' ? null : Number(days);
  const durationOk = duration === null || (Number.isInteger(duration) && duration >= 1 && duration <= 3650);

  const issue = async () => {
    setBusy(true);
    try {
      await api.issueAction({
        subject_email: report.reported_email!, kind, category: report.reason, reason: reason.trim(),
        internal_note: note.trim(), duration_days: duration, report_ids: [report.id],
      });
      toast.success(`${KIND_LABEL[kind]} issued`);
      setReason(''); setNote(''); setConfirmSuspend(false);
      await onIssued();
    } catch (err) {
      toast.error(errorMessage(err, 'Could not issue the action'));
    } finally { setBusy(false); }
  };

  return (
    <div className="panel" style={{ padding: 12 }}>
      <div className="metric-label"><Gavel size={14} style={{ verticalAlign: -2 }} /> Take action on {report.reported_email}</div>
      <div style={{ display: 'flex', gap: 8, margin: '8px 0', flexWrap: 'wrap' }}>
        <select className="input" style={{ width: 190 }} aria-label="Action" value={kind}
                onChange={e => { setKind(e.target.value as ActionKind); setConfirmSuspend(false); }}>
          {ACTION_KINDS.map(k => <option key={k} value={k}>{KIND_LABEL[k]}</option>)}
        </select>
        <label style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
          Days
          <input className="input" style={{ width: 80 }} value={days} inputMode="numeric"
                 placeholder="∞" onChange={e => setDays(e.target.value.replace(/[^0-9]/g, ''))} />
        </label>
      </div>
      <p style={{ margin: '4px 0', color: 'var(--muted)' }}>{KIND_EFFECT[kind]}</p>
      <textarea className="input" rows={2} value={reason} maxLength={1000}
                placeholder="Reason shown to the person (at least 10 characters)"
                onChange={e => setReason(e.target.value)} />
      <textarea className="input" rows={2} value={note} maxLength={2000} style={{ marginTop: 8 }}
                placeholder="Internal note (never shown to them)" onChange={e => setNote(e.target.value)} />
      {/* Only these two stop new Nearby certificates (_nearby_eligible), so
          only they can say anything about other phones. */}
      {(kind === 'nearby_restricted' || kind === 'suspended') && (
        <p style={{ fontSize: '0.78rem', color: 'var(--faint)' }}>
          Takes effect when their phone next connects; other phones stop trusting their Nearby certificate
          by {dateOnly(certBy.toISOString())} at the latest. A phone that stays offline cannot be reached sooner.
        </p>
      )}
      {/* Suspending asks again in its own dialog. Confirming in place, on the
          same button, let a double-click suspend an account in one gesture. */}
      <button className={kind === 'suspended' ? 'btn btn-danger btn-sm' : 'btn btn-primary btn-sm'}
              disabled={busy || reason.trim().length < 10 || !durationOk}
              onClick={() => (kind === 'suspended' ? setConfirmSuspend(true) : issue())}>
        {kind === 'suspended'
          ? <><ShieldAlert size={14} /> Suspend…</>
          : `Issue ${KIND_LABEL[kind].toLowerCase()}`}
      </button>
      {/* Portalled to <body>: inside the case dialog, whose overlay's backdrop
          filter is the containing block for anything fixed, it drew trapped
          in that box instead of over the page. */}
      {createPortal(
        <ConfirmDialog
          isOpen={confirmSuspend}
          title="Suspend this account?"
          message={`${report.reported_email} will be signed out everywhere and unable to sign in `
            + (duration === null ? 'until the suspension is revoked.' : `for ${duration} day${duration === 1 ? '' : 's'}.`)
            + ' They will see the reason you wrote.'}
          confirmLabel="Suspend"
          onCancel={() => setConfirmSuspend(false)}
          onConfirm={() => { setConfirmSuspend(false); issue(); }}
        />,
        document.body,
      )}
    </div>
  );
}

// ── Appeals ──────────────────────────────────────────────────────────────────

function AppealsTab() {
  const toast = useToast();
  const [status, setStatus] = useState<'Open' | 'Upheld' | 'Overturned' | ''>('Open');
  const [rows, setRows] = useState<ModerationAppeal[] | null>(null);
  const [total, setTotal] = useState(0);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<ModerationAppeal | null>(null);
  const requestSeq = useRef(0);

  const load = useCallback(() => {
    const seq = ++requestSeq.current;
    return api.appeals({ status, page_size: 100 })
      .then(res => {
        if (seq === requestSeq.current) { setRows(res.items); setTotal(res.total); setError(''); }
      })
      .catch(err => {
        if (seq === requestSeq.current) setError(errorMessage(err, 'Could not load appeals'));
      });
  }, [status]);
  useEffect(() => { load(); }, [load]);

  return (
    <div className="panel">
      <div className="panel-head" style={{ justifyContent: 'flex-start' }}>
        <div className="seg">
          {(['Open', 'Upheld', 'Overturned', ''] as const).map(s => (
            <button key={s || 'all'} className={status === s ? 'active' : ''} onClick={() => setStatus(s)}>
              {s || 'All'}
            </button>
          ))}
        </div>
      </div>
      {error ? <LoadError message={error} onRetry={load} />
        : !rows ? <div className="spinner" />
        : rows.length === 0 ? <div className="empty-state"><Scale size={32} /><p>No appeals here.</p></div>
        : (
          <div className="table-wrap panel-scroll">
            <table>
              <thead><tr><th>Filed</th><th>Person</th><th>Action</th><th>Status</th><th>Decided by</th></tr></thead>
              <tbody>
                {rows.map(a => (
                  <tr
                    key={a.id}
                    style={{ cursor: 'pointer' }}
                    onClick={e => {
                      // The row's own button is a real control: a click on it
                      // has already done this, and a click that merely ends a
                      // drag over an address somebody is copying is not a
                      // request to open anything. Same two guards the Feedback
                      // table carries, for the same reasons.
                      if ((e.target as HTMLElement).closest('button, a, input, select, textarea, label')) return;
                      if (window.getSelection()?.toString()) return;
                      setOpen(a);
                    }}
                  >
                    <td>
                      {/* Same as the reports table above: appeals were mouse
                          only too, and a decision that cannot be reached from
                          the keyboard cannot be reached by everyone. */}
                      <button
                        type="button"
                        className="link-btn"
                        style={{ color: 'var(--muted)', fontWeight: 400 }}
                        aria-label={`Open appeal #${a.id}, filed ${timeAgo(a.created_at)}`}
                        title={a.created_at}
                        onClick={() => setOpen(a)}
                      >
                        {timeAgo(a.created_at)}
                      </button>
                    </td>
                    <td>{a.user_email}</td>
                    <td>{a.action ? `${KIND_LABEL[a.action.kind]} · ${a.action.category}` : '—'}</td>
                    <td><span className={a.status === 'Open' ? 'badge badge-warning' : 'badge badge-neutral'}>{a.status}</span></td>
                    <td>{a.decided_by ?? '—'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      {rows && rows.length < total && (
        <div className="pagination"><span>Showing the newest {rows.length} of {total}</span></div>
      )}
      {open && (
        <AppealDecision appeal={open} onClose={() => setOpen(null)}
                        onDecided={async () => { setOpen(null); await load(); toast.success('Decision saved'); }} />
      )}
    </div>
  );
}

function AppealDecision({ appeal, onClose, onDecided }: {
  appeal: ModerationAppeal; onClose: () => void; onDecided: () => Promise<void>;
}) {
  return (
    <Modal isOpen title={`Appeal #${appeal.id}`} onClose={onClose} width={640} closeOnEscape>
      <AppealBody appeal={appeal} onDecided={onDecided} />
    </Modal>
  );
}

/** One appeal: in the dialog above, and as the Inbox's pane. */
export function AppealBody({ appeal, onDecided }: {
  appeal: ModerationAppeal; onDecided: () => Promise<void> | void;
}) {
  const toast = useToast();
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  // "A decision is final; each action can be appealed once" -- which the sheet
  // says two lines under these buttons, and until now said beside two controls
  // that acted on a single click.
  const [confirming, setConfirming] = useState<'Upheld' | 'Overturned' | null>(null);
  const selfReview = !!appeal.action
    && appeal.action.actor.toLowerCase() === (auth.get()?.email ?? '').toLowerCase();

  const decide = async (status: 'Upheld' | 'Overturned') => {
    setBusy(true);
    try {
      await api.decideAppeal(appeal.id, { status, decision_note: note.trim() });
      await onDecided();
    } catch (err) {
      toast.error(errorMessage(err, 'Could not save the decision'));
    } finally { setBusy(false); }
  };

  const a = appeal.action;
  return (
    <>
      {a && (
        <div className="panel" style={{ padding: 12, marginBottom: 12 }}>
          <div className="metric-label">The action</div>
          <p style={{ margin: '4px 0' }}><strong>{KIND_LABEL[a.kind]}</strong> · {a.category} · issued by {a.actor} {timeAgo(a.created_at)}</p>
          <p style={{ margin: '4px 0', whiteSpace: 'pre-wrap' }}>Shown to them: {a.reason}</p>
          {a.internal_note && <p style={{ margin: '4px 0', color: 'var(--muted)', whiteSpace: 'pre-wrap' }}>Internal: {a.internal_note}</p>}
        </div>
      )}
      <div className="metric-label">Their appeal</div>
      <p style={{ whiteSpace: 'pre-wrap', wordBreak: 'break-word' }}>{appeal.text}</p>
      {appeal.status !== 'Open' ? (
        <p style={{ color: 'var(--muted)' }}>
          {appeal.status} by {appeal.decided_by} {timeAgo(appeal.decided_at)}: {appeal.decision_note}
        </p>
      ) : (<>
        {selfReview && (
          <p className="badge badge-warning" style={{ display: 'inline-flex', margin: '4px 0 8px' }}>
            You issued this action — a second reviewer is fairer.
          </p>
        )}
        <textarea className="input" rows={3} value={note} maxLength={1000}
                  placeholder="Decision note — they will read this" onChange={e => setNote(e.target.value)} />
        <div style={{ display: 'flex', gap: 8, marginTop: 8 }}>
          <button className="btn btn-success btn-sm" disabled={busy || !note.trim()} onClick={() => setConfirming('Overturned')}>
            <Undo2 size={14} /> Overturn and lift the action
          </button>
          <button className="btn btn-ghost btn-sm" disabled={busy || !note.trim()} onClick={() => setConfirming('Upheld')}>
            Uphold
          </button>
        </div>
        <p style={{ fontSize: '0.78rem', color: 'var(--faint)' }}>A decision is final; each action can be appealed once.</p>
      </>)}
      {/* Rendered over the appeal sheet rather than beside it: Modal lets only
          the topmost overlay answer Escape, so Escape here dismisses this
          question and leaves the decision note behind it untouched. */}
      <ConfirmDialog
        isOpen={confirming !== null}
        title={confirming === 'Overturned' ? 'Overturn this action?' : 'Uphold this action?'}
        message={confirming === 'Overturned'
          ? `The action is lifted now, and they are shown your note: “${note.trim()}”. A decision is final — this appeal cannot be reopened.`
          : `The action stays in force, and they are shown your note: “${note.trim()}”. A decision is final — this appeal cannot be reopened.`}
        confirmLabel={confirming === 'Overturned' ? 'Overturn and lift' : 'Uphold'}
        danger={confirming === 'Upheld'}
        onConfirm={() => {
          const asked = confirming;
          setConfirming(null);
          if (asked) decide(asked);
        }}
        onCancel={() => setConfirming(null)}
      />
    </>
  );
}

// ── Actions ──────────────────────────────────────────────────────────────────

function ActionsTab() {
  const toast = useToast();
  const [live, setLive] = useState<'true' | 'false' | ''>('true');
  const [subject, setSubject] = useState('');
  const [typed, setTyped] = useState('');
  const [rows, setRows] = useState<ModerationAction[] | null>(null);
  const [total, setTotal] = useState(0);
  const [error, setError] = useState('');
  const [revoking, setRevoking] = useState<ModerationAction | null>(null);
  const [why, setWhy] = useState('');
  const [busy, setBusy] = useState(false);
  const requestSeq = useRef(0);

  const load = useCallback(() => {
    const seq = ++requestSeq.current;
    return api.moderationActions({ live, subject, page_size: 100 })
      .then(res => {
        if (seq === requestSeq.current) { setRows(res.items); setTotal(res.total); setError(''); }
      })
      .catch(err => {
        if (seq === requestSeq.current) setError(errorMessage(err, 'Could not load actions'));
      });
  }, [live, subject]);
  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    const t = setTimeout(() => setSubject(typed.trim()), 300);
    return () => clearTimeout(t);
  }, [typed]);

  const revoke = async () => {
    if (!revoking || busy) return;
    setBusy(true);
    try {
      await api.revokeAction(revoking.id, why.trim());
      toast.success('Action revoked');
      setRevoking(null); setWhy('');
      await load();
    } catch (err) {
      toast.error(errorMessage(err, 'Could not revoke'));
    } finally { setBusy(false); }
  };

  return (
    <div className="panel">
      <div className="panel-head" style={{ justifyContent: 'flex-start', gap: 8 }}>
        <div className="seg">
          <button className={live === 'true' ? 'active' : ''} onClick={() => setLive('true')}>In force</button>
          <button className={live === 'false' ? 'active' : ''} onClick={() => setLive('false')}>Ended</button>
          <button className={live === '' ? 'active' : ''} onClick={() => setLive('')}>All</button>
        </div>
        <div className="input-icon-wrap" style={{ flex: '1 1 180px', maxWidth: 300 }}>
          <Search size={15} />
          <input className="input" placeholder="Exact email…" value={typed} onChange={e => setTyped(e.target.value)} />
        </div>
      </div>
      {error ? <LoadError message={error} onRetry={load} />
        : !rows ? <div className="spinner" />
        : rows.length === 0 ? <div className="empty-state"><ShieldCheck size={32} /><p>No actions here.</p></div>
        : (
          <div className="table-wrap panel-scroll">
            <table>
              <thead><tr><th>Issued</th><th>Person</th><th>Action</th><th>Ends</th><th>By</th><th></th></tr></thead>
              <tbody>
                {rows.map(a => (
                  <tr key={a.id}>
                    <td>{timeAgo(a.created_at)}</td>
                    <td>{a.subject_email}</td>
                    <td>{KIND_LABEL[a.kind]} · {a.category}</td>
                    <td>{a.revoked_at ? `revoked ${timeAgo(a.revoked_at)}` : dateOnly(a.expires_at)}</td>
                    <td>{a.actor}</td>
                    <td className="row-actions">
                      {a.live && (
                        <button className="btn btn-ghost btn-sm" onClick={() => { setRevoking(a); setWhy(''); }}>
                          Revoke
                        </button>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      {rows && rows.length < total && (
        <div className="pagination"><span>Showing the newest {rows.length} of {total} — narrow by email to see the rest</span></div>
      )}
      {revoking && (
        <Modal isOpen title={`Revoke ${KIND_LABEL[revoking.kind].toLowerCase()}?`} onClose={() => setRevoking(null)} closeOnEscape
               footer={<>
                 <button className="btn btn-ghost btn-sm" onClick={() => setRevoking(null)}>Cancel</button>
                 <button className="btn btn-danger btn-sm" disabled={busy || !why.trim()} onClick={revoke}>Revoke</button>
               </>}>
          <p>{revoking.subject_email} · {revoking.category}</p>
          {revoking.kind === 'suspended' && (
            <p style={{ color: 'var(--muted)' }}>Their account becomes Active again unless another suspension is in force.</p>
          )}
          <textarea className="input" rows={2} value={why} placeholder="Why (recorded)" onChange={e => setWhy(e.target.value)} />
        </Modal>
      )}
    </div>
  );
}
