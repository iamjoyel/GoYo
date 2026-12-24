import { useCallback, useEffect, useRef, useState } from 'react';
import type { ReactNode } from 'react';
import {
  Check, CheckCircle2, ClipboardList, Ellipsis, Images, Keyboard, Megaphone, RotateCcw,
  Search, ShieldAlert, Trash2, X,
} from 'lucide-react';
import { useLocation, useNavigate, useParams, useSearchParams } from 'react-router-dom';
import { api, CASE_SOLVED, errorMessage, imageUrl } from '../api';
import type {
  CaseFileMeta, CaseNote, FeedbackAssignee, InboxItem, InboxKind, InboxPage, InboxView,
  PhotoReviewItem, SupportIdentity, SupportStatus, SupportThreadDetail,
} from '../api';
import { AuthedImage } from '../components/AuthedImage';
import { Composer } from '../components/Composer';
import type { Outgoing } from '../components/Composer';
import { ConfirmDialog } from '../components/ConfirmDialog';
import { Lightbox } from '../components/Lightbox';
import { LoadError } from '../components/LoadError';
import { Modal } from '../components/Modal';
import { Pagination } from '../components/Pagination';
import { usePerms } from '../components/perms-context';
import { useToast } from '../components/toast-context';
import { Transcript } from '../components/Transcript';
import { EMPTY_CASE_DRAFTS, EMPTY_DRAFT } from '../lib/draft';
import type { CaseDrafts, Draft, EditDraft } from '../lib/draft';
import { canEnter, effectiveRole } from '../lib/permissions';
import { mediumPath, reasonFor } from '../lib/photoReview';
import { pollWhileVisible } from '../lib/poll';
import { timeAgo, waited, waitedADay } from '../lib/time';
import { OpenCase } from './Moderation';
import { AppealBody, ReportBody } from './Safety';

/**
 * Everything an admin works through, in one place: messages, photo cases,
 * reports about people, appeals and photos the safety check is holding.
 *
 * The list is on the left and the one open item on the right. Finishing an
 * item opens the next. The server decides what is waiting and in what order,
 * and leaves out any kind this admin's role could not open, so nothing here
 * filters or sorts.
 */

const LIST_REFRESH_MS = 30_000;
const MESSAGE_REFRESH_MS = 10_000;
/** After an item is finished the next one slides under the pointer. A second
 *  click meant for the last one must not decide it. */
const SETTLE_MS = 600;

const VIEWS: { key: InboxView; name: string; moderation?: true }[] = [
  { key: 'todo', name: 'To do' },
  { key: 'mine', name: 'Mine' },
  { key: 'messages', name: 'Messages' },
  { key: 'reports', name: 'Reports' },
  { key: 'photos', name: 'Photos', moderation: true },
];

const KIND_NAME: Record<InboxKind, string> = {
  message: 'Message', case: 'Photo report', report: 'Person report',
  appeal: 'Appeal', photo: 'Held photo',
};
const KIND_PLURAL: Record<InboxKind, string> = {
  message: 'messages', case: 'photo reports', report: 'reports about people',
  appeal: 'appeals', photo: 'held photos',
};
const SOURCE: Record<string, string> = {
  nearby: 'From Nearby', nearby_legacy: 'From Nearby (old app)', connect: 'From Connect',
};

const keyOf = (item: { kind: string; id: number }) => `${item.kind}/${item.id}`;

const lineOf = (item: InboxItem) =>
  item.kind === 'report' ? (SOURCE[item.line] ?? item.line)
    : item.kind === 'photo' && item.photo ? reasonFor(item.photo) : item.line;

/** Whether there is room for the list and an item side by side. */
const roomy = () => !window.matchMedia || window.matchMedia('(min-width: 761px)').matches;

const typing = (target: EventTarget | null) =>
  target instanceof HTMLElement
  && (target.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(target.tagName));

export function Inbox() {
  const navigate = useNavigate();
  const toast = useToast();
  const { role } = usePerms();
  const { kind: openKind, id: openId } = useParams();
  const [params] = useSearchParams();

  // Read from the address and kept nowhere else, so a bell link, a refresh and
  // the Back button all mean what they say.
  const view = VIEWS.find(v => v.key === params.get('view'))?.key ?? 'todo';
  const state = params.get('state') === 'done' ? 'done' : 'open';
  const askedKind = params.get('kind') ?? '';
  const only = askedKind in KIND_NAME ? askedKind as InboxKind : undefined;

  const [typed, setTyped] = useState('');
  const [q, setQ] = useState('');
  const [page, setPage] = useState(1);
  const [list, setList] = useState<InboxPage | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(false);
  const requestSeq = useRef(0);

  // A bell link promises a list, so it starts one: a search or a page left
  // over from before would hide what it was about.
  const location = useLocation();
  const linked = (location.state as { fresh?: boolean } | null)?.fresh ? location.key : null;
  const [followed, setFollowed] = useState(linked);
  if (linked !== null && linked !== followed) {
    setFollowed(linked);
    setTyped('');
    setQ('');
    setPage(1);
  }

  const [identities, setIdentities] = useState<SupportIdentity[]>([]);
  const [assignees, setAssignees] = useState<FeedbackAssignee[]>([]);
  const [notice, setNotice] = useState(false);
  const [keys, setKeys] = useState(false);
  /** The last thing finished, for as long as nothing else has been. */
  const [finished, setFinished] = useState<{ said: string; item: InboxItem; reopen: boolean } | null>(null);
  /** Unsent replies, by thread and by case, so moving between items is safe. */
  const [drafts, setDrafts] = useState<Record<string, Draft>>({});
  const [caseDrafts, setCaseDrafts] = useState<Record<number, CaseDrafts>>({});
  /** Every item a list has shown: answering a message takes it off To do, and
   *  it must not close under the admin who is still reading it. */
  const [seen, setSeen] = useState<Record<string, InboxItem>>({});
  const settledAt = useRef(0);
  const pane = useRef<HTMLElement>(null);
  const search = useRef<HTMLInputElement>(null);

  const openKey = openKind && openId ? `${openKind}/${openId}` : null;
  const items = list?.items ?? [];
  const listed = items.find(item => keyOf(item) === openKey);
  const open = listed ?? (openKey ? seen[openKey] : undefined) ?? null;

  /** Go to an item, or to none, keeping the filters. */
  const go = useCallback((item: InboxItem | null, replace = false) => {
    const query = params.toString();
    navigate(`/inbox${item ? `/${keyOf(item)}` : ''}${query ? `?${query}` : ''}`, { replace });
  }, [navigate, params]);

  const load = useCallback(() => {
    const seq = ++requestSeq.current;
    return api.inbox({ view, state, kind: only, q, page })
      .then(found => {
        if (seq !== requestSeq.current) return null;
        setList(found);
        setSeen(was => ({
          ...was, ...Object.fromEntries(found.items.map(item => [keyOf(item), item])),
        }));
        setError('');
        setLoading(false);
        // The last item of the last page was finished, here or by a colleague.
        if (found.items.length === 0 && found.page > 1) setPage(found.page - 1);
        return found;
      })
      .catch((err): null => {
        if (seq !== requestSeq.current) return null;
        setLoading(false);
        // Said for as long as it is true, over whatever was last loaded: an
        // empty list left behind would read as nothing waiting.
        setError(errorMessage(err, 'Could not load the inbox'));
        return null;
      });
  }, [view, state, only, q, page]);

  useEffect(() => pollWhileVisible(load, LIST_REFRESH_MS), [load]);

  // Neither is remembered as an error: an empty picker makes no claim.
  useEffect(() => {
    let live = true;
    api.supportIdentities().then(found => { if (live) setIdentities(found); }).catch(() => {});
    api.feedbackAssignees().then(found => { if (live) setAssignees(found); }).catch(() => {});
    return () => { live = false; };
  }, []);

  useEffect(() => {
    if (typed === q) return undefined;
    const timer = setTimeout(() => { setQ(typed); setPage(1); setLoading(true); }, 300);
    return () => clearTimeout(timer);
  }, [typed, q]);

  // Something is always open where there is room for it. `replace`, so Back
  // leaves the page instead of landing here to be sent forward again.
  const first = items[0];
  useEffect(() => {
    if (!openKey && first && roomy()) go(first, true);
  }, [openKey, first, go]);

  const show = (next: { view?: InboxView; state?: 'open' | 'done'; kind?: InboxKind }) => {
    const query = new URLSearchParams();
    const wanted = { view, state, ...next };
    if (wanted.view !== 'todo') query.set('view', wanted.view);
    if (wanted.state === 'done') query.set('state', 'done');
    if (next.kind) query.set('kind', next.kind);
    setPage(1);
    // Emptied only when something else is coming to fill it. The same filters
    // again are a request to look again.
    if (wanted.view !== view || wanted.state !== state || next.kind !== only) setList(null);
    else void load();
    navigate(`/inbox${query.size > 0 ? `?${query}` : ''}`);
  };

  /** One item is done with: say so, and move to the one after it. */
  const finish = (item: InboxItem, said: string, reopen = false) => {
    const at = items.findIndex(other => keyOf(other) === keyOf(item));
    const next = items[at + 1] ?? items[at - 1] ?? null;
    settledAt.current = Date.now();
    setFinished({ said, item, reopen });
    // Out of the list now rather than when the answer lands, so the effect
    // above can never send the admin back to what they have just finished.
    setList(was => was && {
      ...was, items: was.items.filter(other => keyOf(other) !== keyOf(item)),
    });
    // What cannot be reopened must not come back by the Back button either,
    // still offering its decision.
    if (!reopen) {
      setSeen(was => Object.fromEntries(
        Object.entries(was).filter(([key]) => key !== keyOf(item))));
    }
    // Only if they are still on it: a slow answer must not pull somebody off
    // the item they have since opened.
    if (openKey === keyOf(item)) go(next && roomy() ? next : null, true);
    void load();
  };

  // Answers are slow and admins are not: by the time one lands, the item open,
  // the filters and the list may all have changed, or the page been left. So
  // whoever finishes an item is given the newest `finish`, never the one from
  // when the button was pressed.
  const newestFinish = useRef<typeof finish | null>(null);
  useEffect(() => {
    newestFinish.current = finish;
    return () => { newestFinish.current = null; };
  });
  const done: typeof finish = (...what) => newestFinish.current?.(...what);

  const step = (by: 1 | -1) => {
    const at = items.findIndex(item => keyOf(item) === openKey);
    const next = items[at + by];
    if (next) go(next, true);
  };

  /**
   * The shortcuts press the pane's own buttons rather than doing the work
   * again, so a key can never do what the button beside it is not offering.
   */
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.ctrlKey || e.metaKey || e.altKey || e.isComposing) return;
      if (typing(e.target) || document.querySelector('.modal-overlay')) return;
      const press = (selector: string) =>
        pane.current?.querySelector<HTMLButtonElement>(selector)?.click();
      switch (e.key.toLowerCase()) {
        case 'j': step(1); break;
        case 'k': step(-1); break;
        case 'e': if (!e.repeat) press('[data-resolve]'); break;
        case 'r':
        case 'n':
          press(`[data-compose="${e.key.toLowerCase() === 'n' ? 'note' : 'reply'}"]`);
          pane.current?.querySelector<HTMLTextAreaElement>('[data-composer]')?.focus();
          break;
        case '/': search.current?.focus(); break;
        case '?': setKeys(true); break;
        default: return;
      }
      e.preventDefault();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  });

  // `role !== null` first: it is null until /me answers, and an unknown role
  // reads as Super Admin. A button that reaches every traveller must not
  // appear and then be taken away. There is no permission key for it.
  const superAdmin = role !== null && effectiveRole(role) === 'super_admin';
  const moderates = canEnter(role, 'moderation');

  const reopen = () => {
    const last = finished;
    if (!last) return;
    setFinished(null);
    if (last.item.email) {
      api.updateSupportThread(last.item.email, { status: 'Open' })
        .then(() => { go(last.item); void load(); })
        .catch(err => toast.error(errorMessage(err, 'Could not reopen this conversation')));
    } else go(last.item);
  };

  const draftKey = open ? keyOf(open) : '';
  const editDraft: EditDraft = patch => setDrafts(all => ({
    ...all, [draftKey]: patch(all[draftKey] ?? EMPTY_DRAFT),
  }));

  const caseId = openKind === 'case' && /^[1-9]\d*$/.test(openId ?? '') ? Number(openId) : null;
  const reportId = openKind === 'report' && /^[1-9]\d*$/.test(openId ?? '') ? Number(openId) : null;

  let detail: ReactNode;
  if (caseId !== null) {
    detail = (
      <OpenCase key={caseId} caseId={caseId} identities={identities} assignees={assignees} compact
                kept={{
                  drafts: caseDrafts[caseId] ?? EMPTY_CASE_DRAFTS,
                  edit: patch => setCaseDrafts(all => ({
                    ...all, [caseId]: patch(all[caseId] ?? EMPTY_CASE_DRAFTS),
                  })),
                }}
                onOpen={which => navigate(`/inbox/case/${which}${params.size > 0 ? `?${params}` : ''}`)}
                onWork={() => void load()}
                onChanged={fresh => {
                  const solved = (CASE_SOLVED as readonly string[]).includes(fresh.case.status);
                  // Only a case this list was offering as unsolved is finished
                  // by being solved; one opened from Finished is only edited.
                  if (solved && open && state === 'open') {
                    done(open, `${fresh.case.label} is ${fresh.case.status.toLowerCase()}`, true);
                  }
                }} />
    );
  } else if (reportId !== null) {
    detail = (
      <div className="item-pane" key={openKey}>
        <div className="item-head">
          <div className="item-title">
            <h2>{open?.title ?? `Report #${reportId}`}</h2>
            <div className="item-facts"><span>Report #{reportId}</span>{open && <span>{lineOf(open)}</span>}</div>
          </div>
        </div>
        <div className="item-body">
          <ReportBody id={reportId} onChanged={status => {
            if (open && state === 'open' && (status === 'Actioned' || status === 'Dismissed')) {
              done(open, `Report #${reportId} ${status.toLowerCase()}`, true);
            } else void load();
          }} />
        </div>
      </div>
    );
  } else if (open?.kind === 'message' && open.email) {
    detail = (
      <MessagePane key={openKey} email={open.email} identities={identities}
                   assignees={assignees} draft={drafts[draftKey] ?? EMPTY_DRAFT} edit={editDraft}
                   onChanged={() => void load()}
                   onResolved={() => done(open, `${open.title} is resolved`, true)} />
    );
  } else if (open?.kind === 'appeal' && open.appeal) {
    detail = (
      <div className="item-pane" key={openKey}>
        <div className="item-head">
          <div className="item-title">
            <h2>{open.title}</h2>
            <div className="item-facts"><span>Appeal #{open.id}</span><span>{timeAgo(open.since)}</span></div>
          </div>
        </div>
        <div className="item-body">
          <AppealBody appeal={open.appeal} onDecided={() => done(open, 'Appeal decided')} />
        </div>
      </div>
    );
  } else if (open?.kind === 'photo' && open.photo) {
    detail = <HeldPhoto key={openKey} photo={open.photo} onDecided={said => done(open, said)} />;
  } else if (openKey && !list && !error) {
    detail = <div className="spinner" />;
  } else {
    detail = (
      <div className="empty-state">
        {openKey ? (
          /* A link to something since finished, or a thread that has left this
             list. Said, because an empty pane reads as a page that broke. */
          <p>This is no longer waiting here. Search for it, or look in Finished.</p>
        ) : list && items.length === 0 ? <p>Nothing to open.</p> : <p>Pick something from the list.</p>}
      </div>
    );
  }

  const tabs = VIEWS.filter(tab => !tab.moderation || moderates);

  return (
    <div className={`inbox ${openKey ? 'has-item' : ''}`}>
      <section className="inbox-list" aria-label="Inbox">
        <div className="inbox-top">
          <h1>Inbox</h1>
          <MoreMenu superAdmin={superAdmin} moderates={moderates}
                    onNotice={() => setNotice(true)} onKeys={() => setKeys(true)}
                    onGo={path => navigate(path)} />
        </div>
        <div className="input-icon-wrap inbox-search">
          <Search size={15} />
          <input ref={search} className="input" type="search" aria-label="Search the inbox"
                 placeholder="Name, case number or place" value={typed} maxLength={100}
                 onChange={e => setTyped(e.target.value)}
                 onKeyDown={e => { if (e.key === 'Escape') e.currentTarget.blur(); }} />
        </div>
        <div className="inbox-tabs" role="group" aria-label="Show">
          {tabs.map(tab => (
            <button key={tab.key} type="button" aria-pressed={view === tab.key}
                    className={view === tab.key ? 'active' : ''}
                    onClick={() => show({ view: tab.key, state: 'open' })}>
              {tab.name}
              {tab.key === 'todo' && list !== null && list.todo > 0 && <span>{list.todo}</span>}
            </button>
          ))}
        </div>
        {(view !== 'todo' || only || state === 'done') && (
          <div className="inbox-filter">
            {view !== 'photos' && (
              <div className="seg" role="group" aria-label="Progress">
                <button type="button" aria-pressed={state === 'open'} className={state === 'open' ? 'active' : ''}
                        onClick={() => show({ state: 'open', kind: only })}>Open</button>
                <button type="button" aria-pressed={state === 'done'} className={state === 'done' ? 'active' : ''}
                        onClick={() => show({ state: 'done', kind: only })}>Finished</button>
              </div>
            )}
            {only && (
              <span className="chip">
                Only {KIND_PLURAL[only]}
                <button type="button" aria-label="Show every kind" onClick={() => show({})}>
                  <X size={13} />
                </button>
              </span>
            )}
          </div>
        )}
        {finished && (
          <div className="inbox-done" role="status">
            <CheckCircle2 size={15} />
            <span>{finished.said}</span>
            {finished.reopen && (
              <button type="button" className="link-btn" onClick={reopen}>
                {finished.item.email ? 'Reopen' : 'Go back to it'}
              </button>
            )}
          </div>
        )}
        <div className="inbox-items" aria-busy={loading} style={loading ? { opacity: 0.5 } : undefined}>
          {error && <LoadError message={error} onRetry={() => { setError(''); void load(); }} />}
          {!list ? !error && <div className="spinner" />
            : items.length === 0 ? !error && (
              <div className="empty-state">
                <p>{q ? `Nothing matches \u201c${q}\u201d.`
                  : state === 'done' ? 'Nothing finished yet.' : 'All done. Nothing is waiting.'}</p>
              </div>
            ) : items.map(item => (
              <Row key={keyOf(item)} item={item} open={keyOf(item) === openKey}
                   assignees={assignees} onOpen={() => go(item, openKey !== null && roomy())} />
            ))}
        </div>
        {list && list.total > list.page_size && (
          <Pagination page={page} pageSize={list.page_size} total={list.total} noun="item"
                      onPage={next => { setLoading(true); setPage(next); }} />
        )}
      </section>

      <section ref={pane} className="inbox-item" aria-label="Open item"
               onClickCapture={e => {
                 if (Date.now() - settledAt.current > SETTLE_MS) return;
                 e.preventDefault();
                 e.stopPropagation();
               }}>
        <button type="button" className="btn btn-ghost btn-sm inbox-back" onClick={() => go(null)}>
          Back to the list
        </button>
        {detail}
      </section>

      {notice && <NoticeDialog onClose={() => setNotice(false)} />}
      <Modal isOpen={keys} title="Keyboard shortcuts" onClose={() => setKeys(false)} closeOnEscape>
        <dl className="keys">
          <dt><kbd>J</kbd> <kbd>K</kbd></dt><dd>Next and previous item</dd>
          <dt><kbd>R</kbd></dt><dd>Reply</dd>
          <dt><kbd>N</kbd></dt><dd>Write a note</dd>
          <dt><kbd>E</kbd></dt><dd>Resolve or reopen</dd>
          <dt><kbd>Ctrl</kbd> <kbd>Enter</kbd></dt><dd>Send what you wrote</dd>
          <dt><kbd>/</kbd></dt><dd>Search</dd>
        </dl>
      </Modal>
    </div>
  );
}

function Row({ item, open, assignees, onOpen }: {
  item: InboxItem; open: boolean; assignees: FeedbackAssignee[]; onOpen: () => void;
}) {
  const row = useRef<HTMLButtonElement>(null);
  useEffect(() => { if (open) row.current?.scrollIntoView?.({ block: 'nearest' }); }, [open]);
  const who = item.assignee_email
    && (assignees.find(a => a.email === item.assignee_email)?.user_name || item.assignee_email);
  return (
    <button ref={row} type="button" className={`inbox-row ${open ? 'open' : ''}`}
            aria-current={open || undefined} onClick={onOpen}>
      <span className="inbox-row-top">
        <strong>{item.title}</strong>
        <time className={item.waiting && waitedADay(item.since) ? 'late' : ''}
              title={item.waiting ? 'How long it has waited' : 'Last change'}>
          {waited(item.since)}
        </time>
      </span>
      <span className="inbox-row-line">{lineOf(item)}</span>
      <span className="inbox-row-facts">
        {item.urgent && <span className="urgent">Urgent</span>}
        <span>{item.ref ?? KIND_NAME[item.kind]}</span>
        {!item.waiting && <span>{item.status}</span>}
        {!!item.unread && item.kind === 'case' && <span>{item.unread} unread</span>}
        {who && <span>{who}</span>}
      </span>
    </button>
  );
}

function MoreMenu({ superAdmin, moderates, onNotice, onKeys, onGo }: {
  superAdmin: boolean; moderates: boolean;
  onNotice: () => void; onKeys: () => void; onGo: (path: string) => void;
}) {
  const [open, setOpen] = useState(false);
  const box = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return undefined;
    const away = (e: MouseEvent) => { if (!box.current?.contains(e.target as Node)) setOpen(false); };
    document.addEventListener('mousedown', away);
    return () => document.removeEventListener('mousedown', away);
  }, [open]);
  const entry = (icon: ReactNode, name: string, run: () => void) => (
    <button type="button" className="dropdown-item" onClick={() => { setOpen(false); run(); }}>
      {icon} {name}
    </button>
  );
  return (
    <div className="dropdown" ref={box} onKeyDown={e => { if (e.key === 'Escape') setOpen(false); }}>
      <button type="button" className="icon-btn" aria-label="More" aria-expanded={open}
              onClick={() => setOpen(was => !was)}>
        <Ellipsis size={18} />
      </button>
      {open && (
        <div className="dropdown-menu">
          {superAdmin && entry(<Megaphone size={16} />, 'Send a notice', onNotice)}
          {entry(<ClipboardList size={16} />, 'All photo cases', () => onGo('/moderation'))}
          {moderates && entry(<ShieldAlert size={16} />, 'Safety records', () => onGo('/safety'))}
          {entry(<Keyboard size={16} />, 'Keyboard shortcuts', onKeys)}
        </div>
      )}
    </div>
  );
}

/** A traveller's general thread. */
function MessagePane({
  email, identities, assignees, draft, edit, onChanged, onResolved,
}: {
  email: string;
  identities: SupportIdentity[];
  assignees: FeedbackAssignee[];
  draft: Draft;
  edit: EditDraft;
  onChanged: () => void;
  onResolved: () => void;
}) {
  const toast = useToast();
  const { can } = usePerms();
  const [detail, setDetail] = useState<SupportThreadDetail | null>(null);
  const [error, setError] = useState('');
  const [saving, setSaving] = useState(false);
  const [viewing, setViewing] = useState<CaseFileMeta | null>(null);
  const [added, setAdded] = useState<CaseNote[]>([]);
  const seq = useRef(0);
  const talk = useRef<HTMLDivElement>(null);

  const load = useCallback((refresh: boolean) => {
    const mine = ++seq.current;
    return api.supportThread(email)
      .then(found => {
        if (mine !== seq.current) return;
        setDetail(found);
        setError('');
      })
      .catch(err => {
        // A refresh that failed leaves the conversation on screen.
        if (mine === seq.current && !refresh) {
          setError(errorMessage(err, 'Could not load this conversation'));
        }
      });
  }, [email]);

  useEffect(() => {
    let asked = false;
    return pollWhileVisible(() => { void load(asked); asked = true; }, MESSAGE_REFRESH_MS);
  }, [load]);

  // To the newest message, when there is a new one and not on every refresh:
  // an admin reading further up must be left where they are.
  const newest = detail?.messages.at(-1)?.id;
  useEffect(() => {
    if (newest !== undefined && talk.current) talk.current.scrollTop = talk.current.scrollHeight;
  }, [newest]);

  if (error) return <LoadError message={error} onRetry={() => { setError(''); void load(false); }} />;
  if (!detail) return <div className="spinner" />;

  const { thread } = detail;
  const resolved = thread.status === 'Resolved';
  // From the conversation itself: the list's copy is from before a reply.
  const unread = detail.messages.find(said => said.sender === 'user' && !said.read);
  const known = new Set(detail.notes.map(note => note.id));
  const notes = [...detail.notes, ...added.filter(note => !known.has(note.id))];

  const patch = (change: { status?: SupportStatus; assignee_email?: string | null }) => {
    setSaving(true);
    // Resolving settles what is on screen and nothing that came in since.
    const settled = change.status === 'Resolved' && newest !== undefined ? { read_to: newest } : {};
    return api.updateSupportThread(email, { ...change, ...settled })
      .then(fresh => {
        // Past any refresh already on its way, which would show it as it was.
        seq.current += 1;
        setDetail(was => was && { ...was, thread: fresh });
        if (change.status === 'Resolved') onResolved(); else onChanged();
      })
      .catch(err => toast.error(errorMessage(err, 'Could not update this conversation')))
      .finally(() => setSaving(false));
  };

  const send = (body: Outgoing) => api.supportReply(email, body);
  // The admin assigned may have been suspended since. A picker showing nobody
  // would be saying something untrue.
  const held = thread.assignee_email;
  const options = held && !assignees.some(a => a.email === held)
    ? [{ email: held, user_name: held }, ...assignees] : assignees;

  return (
    <div className="item-pane">
      <div className="item-head">
        <div className="item-title">
          <h2>{thread.user_name}</h2>
          <div className="item-facts">
            <span>{thread.email}</span>
            <span>{unread ? `Waiting ${waited(unread.created_at)}` : thread.status}</span>
          </div>
        </div>
        {can('case.manage') && (<>
          <select className="input" aria-label="Assign this conversation" disabled={saving}
                  value={held ?? ''}
                  onChange={e => void patch({ assignee_email: e.target.value || null })}>
            <option value="">Unassigned</option>
            {options.map(a => <option key={a.email} value={a.email}>{a.user_name || a.email}</option>)}
          </select>
          {/* Written to again after it was resolved: it waits, and can be read
              and left resolved. */}
          {resolved && unread && (
            <button type="button" className="btn btn-ghost btn-sm" disabled={saving} data-resolve=""
                    onClick={() => void patch({ status: 'Resolved' })}>
              <CheckCircle2 size={15} /> Mark as read
            </button>
          )}
          <button type="button" className="btn btn-ghost btn-sm" disabled={saving}
                  data-resolve={resolved && unread ? undefined : ''}
                  onClick={() => void patch({ status: resolved ? 'Open' : 'Resolved' })}>
            {resolved ? <><RotateCcw size={15} /> Reopen</> : <><CheckCircle2 size={15} /> Resolve</>}
          </button>
        </>)}
      </div>
      <div className="item-talk" ref={talk}>
        {detail.messages.length === 0 && <p className="quiet">No messages in this conversation.</p>}
        <Transcript messages={detail.messages} notes={notes} traveller={thread.user_name}
                    sensitive={false} onView={setViewing} />
      </div>
      {can('case.message') ? (
        <Composer
          draft={draft} edit={edit} label="Reply" placeholder={`Reply to ${thread.user_name}\u2026`}
          person={thread.user_name.includes('@') ? null : thread.user_name}
          identities={identities}
          onSend={body => send(body).then(() => { void load(true); onChanged(); })}
          onSendAndResolve={can('case.manage')
            // The reply has gone by the time resolving can fail, so that
            // failure is told on its own and must not offer the words again.
            ? body => send(body).then(() => { void load(true); void patch({ status: 'Resolved' }); })
            : undefined}
          onNote={text => api.addGeneralNote(email, text)
            .then(made => setAdded(was => [...was, made]))}
        />
      ) : (
        <p className="quiet">Your admin role may read this conversation but not write to it.</p>
      )}
      {/* `eager`, which a tile must never be: this opens only from a tile the
          admin has already activated. */}
      <Lightbox isOpen={viewing !== null} onClose={() => setViewing(null)}
                title="Attachment" caption={viewing?.ref}>
        {viewing && <AuthedImage ref_={viewing.ref} alt={`Attachment ${viewing.ref}`} eager />}
      </Lightbox>
    </div>
  );
}

/** A photo the safety check would not pass by itself. Nobody but its owner
 *  sees it until it is approved. */
function HeldPhoto({ photo, onDecided }: { photo: PhotoReviewItem; onDecided: (said: string) => void }) {
  const toast = useToast();
  const { can } = usePerms();
  const [original, setOriginal] = useState(false);
  const [busy, setBusy] = useState(false);
  const [confirming, setConfirming] = useState(false);
  const where = photo.place_name ?? `Place #${photo.place_id}`;
  const src = imageUrl(original ? photo.image_url : mediumPath(photo.image_url));

  const decide = (work: Promise<unknown>, said: string) => {
    setBusy(true);
    work.then(() => onDecided(said))
      .catch(err => { setBusy(false); toast.error(errorMessage(err, 'Could not decide this photo')); });
  };

  return (
    <div className="item-pane">
      <div className="item-head">
        <div className="item-title">
          <h2>{where}</h2>
          <div className="item-facts">
            <span>{reasonFor(photo)}</span>
            <span>{photo.user_id != null ? `Account ${photo.user_id}` : 'No account'}</span>
            <span>Uploaded {timeAgo(photo.created_at)}</span>
          </div>
        </div>
        {can('photo.moderate') && (
          <button type="button" className="btn btn-success btn-sm" disabled={busy}
                  onClick={() => decide(api.approveReviewedPhoto(photo.id), `Photo at ${where} approved`)}>
            <Check size={15} /> Approve
          </button>
        )}
        {can('photo.remove') && (
          <button type="button" className="btn btn-danger btn-sm" disabled={busy}
                  onClick={() => setConfirming(true)}>
            <Trash2 size={15} /> Reject
          </button>
        )}
      </div>
      <div className="item-body">
        {src ? (
          <img className="held-photo" src={src} alt={`Traveller photo at ${where}`}
               onError={() => setOriginal(true)} />
        ) : (
          <p className="quiet"><Images size={15} /> This photo is not stored anywhere this panel may load it from.</p>
        )}
        <p className="quiet">Only its owner can see this photo until you approve it.</p>
        {!can('photo.moderate') && (
          <p className="quiet">Your admin role may look at this photo but not decide what happens to it.</p>
        )}
      </div>
      <ConfirmDialog
        isOpen={confirming} title="Reject this photo?"
        message="It is deleted from the app and its files are erased. This cannot be undone."
        confirmLabel="Reject and delete"
        onConfirm={() => { setConfirming(false); decide(api.rejectReviewedPhoto(photo.id), `Photo at ${where} rejected`); }}
        onCancel={() => setConfirming(false)}
      />
    </div>
  );
}

/** A notice in the app's notification centre, for one traveller or for all. */
function NoticeDialog({ onClose }: { onClose: () => void }) {
  const toast = useToast();
  const [to, setTo] = useState('');
  const [title, setTitle] = useState('');
  const [body, setBody] = useState('');
  const [asking, setAsking] = useState(false);
  const [busy, setBusy] = useState(false);
  const who = to.trim();

  const send = () => {
    setAsking(false);
    setBusy(true);
    api.sendNotice(title.trim(), body.trim(), who)
      .then(res => {
        toast.success(`Notice sent to ${res.recipients} traveller${res.recipients === 1 ? '' : 's'}`);
        onClose();
      })
      .catch(err => { setBusy(false); toast.error(errorMessage(err, 'Could not send the notice')); });
  };

  return (
    <Modal isOpen title="Send a notice" onClose={() => { if (!busy) onClose(); }}
           footer={<>
             <button type="button" className="btn btn-ghost" disabled={busy} onClick={onClose}>Cancel</button>
             <button type="button" className="btn btn-primary" disabled={busy || !title.trim()}
                     onClick={() => setAsking(true)}>{busy ? 'Sending\u2026' : 'Send\u2026'}</button>
           </>}>
      <p className="quiet">It stays pinned in the app until the traveller clears it.</p>
      <div className="field">
        <label htmlFor="notice-to">Traveller&rsquo;s email. Leave empty to send to everyone</label>
        <input id="notice-to" className="input" type="email" value={to} disabled={busy}
               onChange={e => setTo(e.target.value)} />
      </div>
      <div className="field">
        <label htmlFor="notice-title">Title</label>
        <input id="notice-title" className="input" value={title} maxLength={120} disabled={busy}
               onChange={e => setTitle(e.target.value)} />
      </div>
      <div className="field">
        <label htmlFor="notice-body">Message</label>
        <textarea id="notice-body" className="input" rows={3} value={body} maxLength={600} disabled={busy}
                  onChange={e => setBody(e.target.value)} />
      </div>
      <ConfirmDialog
        isOpen={asking} title={who ? 'Send this notice?' : 'Send this to every traveller?'}
        message={`\u201c${title.trim()}\u201d goes to ${who || 'EVERY traveller'}. It cannot be taken back.`}
        confirmLabel={who ? 'Send notice' : 'Send to everyone'}
        onConfirm={send} onCancel={() => setAsking(false)}
      />
    </Modal>
  );
}
