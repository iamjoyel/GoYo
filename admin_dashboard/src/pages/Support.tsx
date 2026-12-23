import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import type { ChangeEvent } from 'react';
import {
  ArrowUpRight, CheckCircle2, Megaphone, MessageSquare, Paperclip, RotateCcw, Send,
  StickyNote, X,
} from 'lucide-react';
import { Link } from 'react-router-dom';
import { api, errorMessage, SUPPORT_STATUSES } from '../api';
import type {
  CaseFileMeta, CaseMessageBody, FeedbackAssignee, SupportConversationDetail,
  SupportIdentity, SupportQuery, SupportStatus, SupportThreadDetail,
  SupportThreadSummary,
} from '../api';
import { AuthedImage } from '../components/AuthedImage';
import { Lightbox } from '../components/Lightbox';
import { LoadError } from '../components/LoadError';
import { MessageFiles } from '../components/MessageFiles';
import { usePerms } from '../components/perms-context';
import { useToast } from '../components/toast-context';
import { effectiveRole } from '../lib/permissions';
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

/**
 * `SUPPORT_FILES_PER_MESSAGE`, mirrored from the server exactly as
 * Moderation.tsx mirrors it.
 *
 * The route refuses the fourth attachment with a 400, after the admin has
 * already picked and uploaded it. Knowing the cap here lets the control stop
 * offering instead, which is the difference between "you may attach three"
 * and "that one was wasted".
 */
const FILES_PER_MESSAGE = 3;

/** An uploaded picture waiting for a message to claim its token. */
type Attachment = { token: string; name: string };

/** Which half of the open conversation is on screen: what was said to the
 *  traveller, or what was deliberately never said to them. */
type Pane = 'messages' | 'notes';

/** One line, clipped. The list column is 260px wide and a preview is a
 *  whole message; wrapping it would push four threads off the first screen. */
const ONE_LINE = {
  overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap',
} as const;

/** The two voices the case panel is written in: a quiet label and the value
 *  beside it. Objects rather than classes, because the stylesheet has no rule
 *  for a two-column reading like this one -- and a class with no rule styles
 *  nothing, which is how `.card` came to exist. */
const CASE_LABEL = { fontSize: 11, color: 'var(--faint)' } as const;
const CASE_VALUE = { margin: 0, fontSize: 12, color: 'var(--text)' } as const;

/** What the list is asking the server for; changing any of it refetches. */
type ListQuery = {
  page: number;
  /** "All" is the absence of a status filter, not a status the server knows. */
  status: 'All' | SupportStatus;
  /** An Active Admin's address, or "" for anyone. */
  assignee: string;
  /** Which kinds of conversation the list is scoped to; see `KIND_DEFAULT`. */
  kind: 'all' | 'general' | 'case';
};

/**
 * Both kinds, deliberately.
 *
 * The server's own default is `general`, and for good reason: the inbox from
 * before cases keyed every row by the traveller's address and opened it by
 * address, so a case conversation -- addressed by conversation id, and whose
 * detail is not told an address at all -- was a row that page could not open.
 * Defaulting to `general` kept that panel honest rather than showing it rows
 * it would mis-open.
 *
 * This page now keys its rows by `rowKey` and opens each kind through its own
 * endpoint, so it opts into `all` on purpose: one admin, one inbox, both
 * kinds. Do not "fix" this back to the server's default -- half the queue
 * would silently disappear, and `waiting` and `counts` would follow it down.
 */
const KIND_DEFAULT: ListQuery['kind'] = 'all';

const KIND_OPTIONS: { value: ListQuery['kind']; label: string }[] = [
  { value: 'all', label: 'All conversations' },
  { value: 'general', label: 'General only' },
  { value: 'case', label: 'Cases only' },
];

const asRequest = (query: ListQuery): SupportQuery => ({
  page: query.page,
  page_size: PAGE_SIZE,
  status: query.status === 'All' ? '' : query.status,
  assignee: query.assignee,
  kind: query.kind,
});

/**
 * What identifies a row, now that one traveller can be several.
 *
 * A traveller has a general thread *and* one conversation per case they are a
 * party to, and every one of those rows carries the same `email`. Keyed by
 * address, all of them highlighted together and all of them opened the
 * general thread.
 *
 * Tagged rather than `conversation_id ?? email`: that fallback puts two
 * different namespaces in one string, so it would be correct only until an
 * address looked numeric -- and it reads as if an id and an address were
 * interchangeable, which is the exact confusion this page had.
 */
const generalKey = (email: string) => `general:${email}`;
const convKey = (id: number) => `conv:${id}`;
const rowKey = (t: SupportThreadSummary) =>
  (t.kind === 'case' && t.conversation_id != null
    ? convKey(t.conversation_id) : generalKey(t.email));

/**
 * The open conversation, as one value that knows which kind it is.
 *
 * A discriminated union rather than two nullable states, because two could
 * both be set: a case conversation landing while a general thread was still
 * on screen would leave the pane choosing between them, which is the family
 * of bug the guards in this file already exist to prevent. One slot means the
 * question "what is open" has exactly one answer, and `kind` makes reading
 * the wrong shape a build error rather than a blank pane.
 */
type OpenDetail =
  | { kind: 'general'; detail: SupportThreadDetail }
  | { kind: 'case'; detail: SupportConversationDetail };

/** The row key a loaded detail belongs to, so the pane can refuse one that
 *  arrived for a conversation the admin has already left. */
const detailKey = (open: OpenDetail) =>
  (open.kind === 'general'
    ? generalKey(open.detail.thread.email) : convKey(open.detail.conversation.id));

/** A case's reference for a chip. Null on a report filed before cases had
 *  references, so it falls back to `#<id>` exactly as the server's own `label`
 *  does -- and says so plainly when the case itself is gone, rather than
 *  rendering a chip with nothing in it. */
const caseRefLabel = (ref: string | null | undefined, id: number | null | undefined) =>
  ref || (id != null ? `#${id}` : 'No case reference');

/** Likewise for the category: a report whose reason was never recorded
 *  resolves to no category at all. */
const categoryLabel = (label: string | null | undefined) => label || 'No category';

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
  const { can, role } = usePerms();

  /**
   * The broadcast notice is a Super Admin's alone, and this gate is
   * ROLE-based rather than permission-based because there is no permission
   * for it: the notice predates roles, so `/api/admin/notices` matches no
   * pattern in any role's `_RULES` entry in admin_roles.py. AccessGuard
   * therefore refuses the POST outright for a Moderator and a Support Agent,
   * and a Read-only admin is allowed GETs alone, so it is refused there too
   * -- only a Super Admin can send one, and with the recipient blank it
   * reaches EVERY traveller.
   *
   * Do not replace this with a `can(...)` call. There is no key for one to
   * read, so every role would be refused, including the one role that can
   * actually send. The sidebar now shows /support to Moderators and Support
   * Agents -- correctly, they work cases -- which is exactly why the gate is
   * needed: without it they see a broadcast button that can only 403.
   *
   * `role !== null` first, and that is not belt-and-braces: `role` is null
   * until /me answers, and `effectiveRole(null)` is 'super_admin' by design
   * (every admin from before roles is a grandfathered Super Admin). Without the
   * null test this gate is OPEN on the first paint for every role, so a
   * Moderator watched a broadcast composer appear and then be taken away --
   * shown-then-withdrawn, which perms-context.ts argues against for exactly
   * this kind of control. It chose shown-first for NAVIGATION only, where
   * hiding the whole sidebar for a moment would be worse. An action that
   * reaches every traveller is not that case.
   */
  const superAdmin = role !== null && effectiveRole(role) === 'super_admin';

  const [query, setQuery] = useState<ListQuery>({
    page: 1, status: 'All', assignee: '', kind: KIND_DEFAULT,
  });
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

  // The open conversation: the row it was opened from, its payload, and
  // whichever of the two arrived first.
  //
  // The *row* is the state and the key is derived from it, rather than storing
  // the key and hunting the row back out of `threads`: a key alone cannot say
  // which endpoint to re-ask, and the poll replaces every row object every 30
  // seconds, so a lookup would miss the moment a conversation dropped off the
  // page. Only the row's identity is read from it; its status and assignee
  // come from the detail, which is the fresher of the two.
  const [openRow, setOpenRow] = useState<SupportThreadSummary | null>(null);
  const selected = openRow ? rowKey(openRow) : null;
  const [detail, setDetail] = useState<OpenDetail | null>(null);
  const [detailError, setDetailError] = useState('');
  const [reply, setReply] = useState('');
  const [sending, setSending] = useState(false);
  const [saving, setSaving] = useState(false);
  // What the reply will carry besides words, and only a case conversation can
  // carry any -- see the composer for why. One slot, cleared when the open
  // conversation moves, exactly as `reply` is: pictures picked for one
  // traveller must not ride out on a message to the next.
  const [files, setFiles] = useState<Attachment[]>([]);
  const [attaching, setAttaching] = useState(false);
  /*
   * The attachment opened full size, from either transcript.
   *
   * A 140px tile is enough to see that a picture is there and not enough to
   * judge what is in it, which is the whole reason an admin opens the
   * conversation. Held as the file rather than a boolean so the viewer names
   * the ref it is showing, and null when nothing is open.
   */
  const [viewing, setViewing] = useState<CaseFileMeta | null>(null);
  // Messages or notes. Reset when a conversation opens, so landing on the
  // Notes half of one conversation cannot put an admin on the Notes half of
  // the next without their asking.
  const [pane, setPane] = useState<Pane>('messages');
  const [note, setNote] = useState('');
  const [noting, setNoting] = useState(false);
  // The names a message can go out under, and whichever of them the admin
  // picked. Both are only ever read by the case composer: `api.supportReply`
  // sends no identity at all.
  const [identities, setIdentities] = useState<SupportIdentity[]>([]);
  const [picked, setPicked] = useState('');

  // Only the newest list request may write to the list. With a 30-second poll
  // running behind every filter change, a slow answer for one filter landing
  // after a fast answer for the next would leave threads on screen that the
  // chips above them say are filtered out.
  const requestSeq = useRef(0);
  // The row key the conversation pane is showing, readable from a response
  // asked for before the selection moved on — and the flag that keeps the poll
  // from pulling the admin onto a different conversation. A key and not an
  // address: three of a traveller's rows share one address, so an address
  // could no longer tell "still open" from "moved to their other one".
  const openKey = useRef<string | null>(null);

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
   *
   * Which endpoint depends on the row: a general thread is addressed by the
   * traveller's address, a case conversation by its id. Reading `kind` is the
   * only honest way to choose, which is why the server sends it.
   */
  const loadDetail = useCallback((row: SupportThreadSummary) => {
    const key = rowKey(row);
    setDetailError('');
    const request: Promise<OpenDetail> = row.kind === 'case' && row.conversation_id != null
      ? api.conversationDetail(row.conversation_id)
        .then(data => ({ kind: 'case', detail: data }))
      : api.supportThread(row.email).then(data => ({ kind: 'general', detail: data }));
    request
      .then(open => { if (openKey.current === key) setDetail(open); })
      .catch(err => {
        // Only for the conversation still open: a slow answer for one the
        // admin has already moved off would otherwise report its failure
        // over the one they are reading.
        if (openKey.current !== key) return;
        setDetailError(errorMessage(err, 'Could not load this conversation'));
      });
  }, []);

  /** Open a conversation — one selection, one request. */
  const openThread = useCallback((row: SupportThreadSummary) => {
    // The ONE place the open conversation moves. `openKey` exists only
    // because an async callback cannot read current state, so it has to
    // mirror `selected` exactly -- and it used to be reassigned by
    // loadDetail as well, which is how a refresh for a conversation the
    // admin had already left could make itself "the open one" again.
    openKey.current = rowKey(row);
    setOpenRow(row);
    // Cleared rather than left in place, so the pane cannot show the previous
    // traveller's messages under the new one's name for a moment.
    setDetail(null);
    setReply('');
    // Everything else the composer was holding goes with the draft, for the
    // same reason: an attachment or a half-typed note belongs to the
    // conversation it was written against and to no other.
    setFiles([]);
    setNote('');
    setPane('messages');
    loadDetail(row);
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
        if (!openKey.current && data.threads.length > 0) openThread(data.threads[0]);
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

  // Fetched once, beside the assignees and for the same reason: a small
  // settings list the controls are built from, and not remembered or toasted
  // when it fails -- an empty picker offers no name, which is no claim about
  // the conversations. A message that names none goes out under the server's
  // own default, so a failed fetch costs the choice and not the reply.
  useEffect(() => {
    let live = true;
    api.supportIdentities()
      .then(list => { if (live) setIdentities(list); })
      .catch(() => {});
    return () => { live = false; };
  }, []);

  // Only the names that are switched on: `_usable_identity` answers 400 for a
  // retired one, so offering it would be offering a message that cannot send.
  const senders = identities.filter(item => item.enabled);
  // Resolved in render rather than written into state by an effect -- which
  // react-hooks/set-state-in-effect refuses, and which would be a second
  // thing able to disagree with the list. The default is the one the admins
  // marked, which is also what the server falls back to when a message names
  // no sender; any enabled name if none is marked, so the select always shows
  // the name the message will really go out under instead of a blank the
  // server quietly decides for us.
  const defaultSender = senders.find(item => item.is_default) ?? senders[0];
  const identity = senders.some(item => item.key === picked)
    ? picked : (defaultSender?.key ?? '');

  /**
   * Write back into whichever kind of conversation is open.
   *
   * The two kinds are addressed differently and the difference is not
   * cosmetic: `supportReply` posts to an *address*, so sending it with a case
   * conversation open would not fail -- it would quietly land in that
   * traveller's general thread, under a case the message answers. The branch
   * below is what keeps the two apart, and the guards around it make the
   * wrong one unreachable rather than merely unlikely.
   */
  const send = async () => {
    const text = reply.trim();
    // Captured, not read again after the await: this is who the reply was
    // written for, and it stays the recipient even if the admin moves on
    // while it is in flight.
    const row = openRow;
    const attached = files;
    if (!row || sending || attaching) return;
    // The route's own "Message is empty"/"Reply is empty", said before the
    // round trip: neither words nor a picture is nothing to send.
    if (!text && attached.length === 0) return;
    // A case row carrying no conversation id names nothing to send to, and it
    // must NOT fall through to the general branch -- see the note above for
    // what that would quietly do with the traveller's address.
    const conversation = row.kind === 'case' ? row.conversation_id ?? null : null;
    if (row.kind === 'case' && conversation == null) return;
    const key = rowKey(row);
    setSending(true);
    try {
      if (conversation != null) {
        // Built key by key: the route takes words, pictures or both, and an
        // empty `text` or `file_tokens` would say something the admin did
        // not. No `party` either -- that is the one field `CaseMessageBody`
        // drops here, because the conversation has already settled whose it
        // is, and sending one would be a second answer to a settled question.
        const body: Omit<CaseMessageBody, 'party'> = {};
        if (identity) body.identity = identity;
        if (text) body.text = text;
        if (attached.length > 0) body.file_tokens = attached.map(item => item.token);
        await api.sendConversationMessage(conversation, body);
      } else {
        // `api.supportReply` sends an address and words and nothing else,
        // which is why this kind of row renders neither a sender picker nor
        // an attach control; see the composer.
        await api.supportReply(row.email, text);
      }
      toast.success('Reply sent');
      // Only if that conversation is still the one on screen. Clearing the
      // box and reloading the transcript unconditionally meant a reply sent
      // to one traveller wiped a half-typed answer to another and pulled
      // their transcript out from under them -- leaving the pane showing one
      // conversation while the reply box was still addressed to the other.
      //
      // Re-asked rather than appended, in both branches: the conversation
      // route answers with the message alone (the conversation it landed in
      // is the one that was asked for), so the detail GET is the only thing
      // that can say what the stored transcript now reads.
      if (openKey.current === key) {
        setReply('');
        setFiles([]);
        loadDetail(row);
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

  /** Upload what was picked and hold the tokens until a message claims them.
   *  Case conversations only -- `api.supportReply` has nowhere to put them. */
  const attach = (event: ChangeEvent<HTMLInputElement>) => {
    const chosen = [...(event.target.files ?? [])];
    // Cleared so that picking the same picture again still fires a change.
    event.target.value = '';
    const room = FILES_PER_MESSAGE - files.length;
    if (chosen.length > room) {
      toast.error(`A message carries at most ${FILES_PER_MESSAGE} pictures.`);
    }
    const take = chosen.slice(0, room);
    if (take.length === 0) return;
    const key = openKey.current;
    setAttaching(true);
    // All or none, as the Centre's composer does it: a part-failed batch
    // would leave an admin guessing which of their pictures is attached. A
    // token nothing claims is swept after a day, readable by nobody.
    Promise.all(take.map(picture =>
      api.uploadSupportFile(picture)
        .then(up => ({ token: up.file_token, name: picture.name }))))
      .then(ups => {
        setAttaching(false);
        // Onto the conversation they were picked for and no other: an upload
        // landing after the admin moved on would otherwise attach their
        // pictures to somebody else's message.
        if (openKey.current !== key) return;
        setFiles(was => [...was, ...ups].slice(0, FILES_PER_MESSAGE));
      })
      .catch(err => {
        setAttaching(false);
        toast.error(errorMessage(err, 'Could not attach that picture'));
      });
  };

  /**
   * Record an internal note, which no traveller is ever shown.
   *
   * Two routes, because a general thread has no conversation id to be
   * addressed by. The general one is keyed server-side by the ACCOUNT the
   * address resolves to -- an address can move to another account and a note
   * must not follow it -- so a thread whose account is gone answers 404 "No
   * account with that address". That is information, not a failure to retry:
   * it is reported in the server's words and what the admin wrote is left
   * exactly where it is, because nothing they could retype would fix it.
   */
  const addNote = () => {
    const text = note.trim();
    const row = openRow;
    if (!text || !row || noting) return;
    const conversation = row.kind === 'case' ? row.conversation_id ?? null : null;
    if (row.kind === 'case' && conversation == null) return;
    const key = rowKey(row);
    setNoting(true);
    const request = conversation != null
      ? api.addConversationNote(conversation, text)
      : api.addGeneralNote(row.email, text);
    request
      .then(() => {
        toast.success('Note added');
        // Re-asked rather than appended, so the list is the server's: a case
        // conversation's notes belong to the case, which means the Centre
        // can have added one since this pane loaded.
        if (openKey.current === key) {
          setNote('');
          loadDetail(row);
        }
      })
      .catch(err => toast.error(errorMessage(err, 'Could not add that note')))
      .finally(() => setNoting(false));
  };

  /**
   * Resolve, reopen or assign the open conversation.
   *
   * The server decides what a thread now says: the record it answers with
   * goes straight into the pane. The list is re-asked rather than patched,
   * because `counts`, `total` and which threads still match the filter all
   * move with a status change, and the response is the only honest source for
   * the whole-table figures.
   *
   * Which record is being changed depends on the row, and getting it wrong
   * is the quiet kind of bug: `updateSupportThread` is keyed by the
   * traveller's ADDRESS, so with a case conversation open it would not 404 --
   * it would resolve or reassign that traveller's *general thread* and report
   * success, leaving the conversation the admin was looking at untouched. A
   * case conversation has its own status and its own assignee, and
   * `updateConversation(id, …)` is the only route that moves them.
   */
  const patchThread = (
    patch: { status?: SupportStatus; assignee_email?: string | null },
    done: string,
  ) => {
    const row = openRow;
    if (!row || saving) return;
    const key = rowKey(row);
    if (row.kind === 'case') {
      const conversation = row.conversation_id;
      // Nothing to address, and deliberately no fallback to the address-keyed
      // route below: see the note above for what that would do.
      if (conversation == null) return;
      setSaving(true);
      api.updateConversation(conversation, patch)
        .then(view => {
          // The whole conversation view, taken as it comes rather than
          // merged into this page's copy: that is what the route answers
          // with, and the case keeps a status of its own that moves its
          // conversations when it is solved or reopened -- so a copy with
          // one field written over it would be stale about the rest.
          if (openKey.current === key) setDetail({ kind: 'case', detail: view });
          toast.success(done);
          load();
        })
        .catch(err => toast.error(errorMessage(err, 'Could not update this conversation')))
        .finally(() => setSaving(false));
      return;
    }
    setSaving(true);
    api.updateSupportThread(row.email, patch)
      .then(thread => {
        setDetail(prev => (prev && prev.kind === 'general' && openKey.current === key
          ? { kind: 'general', detail: { ...prev.detail, thread } } : prev));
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
  //
  // With one exception, and it is the kind filter: the server counts `counts`
  // over the same scope it filters by, so under "Cases only" a zero sum means
  // there are no case conversations -- not that nobody has ever asked
  // anything. Only "All conversations" is counted over the whole table.
  const emptyMessage = allCount === 0 && query.kind === 'all'
    ? 'No one has asked anything yet.'
    : query.assignee || query.kind !== 'all'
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
  const open = detail && detailKey(detail) === selected ? detail : null;
  const openDetail = open?.kind === 'general' ? open.detail : null;
  const openCase = open?.kind === 'case' ? open.detail : null;
  const thread = openDetail?.thread ?? null;
  const resolved = thread?.status === 'Resolved';
  // This conversation's own status, which is not the case's: a case can be
  // solved with one party's conversation still open.
  const caseResolved = openCase?.conversation.status === 'Resolved';

  /**
   * The case the open conversation belongs to, as a reading and nothing else.
   *
   * A conversation keeps a status and an assignee, and so does the case
   * behind it; they move apart on purpose, because resolving the reporter's
   * conversation says nothing about whether the report has been decided. Both
   * are now on one screen, so every line here names the CASE out loud and the
   * badge in the header beside it names the conversation: two unattributed
   * "Resolved"/"Under Review" badges read as a contradiction about one thing
   * rather than the truth about two, which is the misreading this panel
   * exists to prevent -- not one more place to make it.
   *
   * Read-only, deliberately. Moving a case's status, priority or assignee
   * belongs to the Moderation Centre, which has the photo, the timeline and
   * both parties beside the controls; a second set of them here would be two
   * screens able to disagree about one case, with an admin trusting whichever
   * they happened to open. The link is the whole of the affordance, and
   * everything the panel reads comes from the nine fields
   * `SupportConversationCase` carries -- nothing else is sent here.
   */
  const casePanel = openCase ? (
    <div
      role="group"
      aria-label="The case this conversation belongs to"
      style={{
        margin: '10px 14px 0', padding: '10px 12px', borderRadius: 10,
        background: 'var(--surface-3)',
      }}
    >
      {!openCase.case ? (
        /* `case` is null when the report was deleted under the conversation.
           A panel of dashes would read as "nobody has set any of this" rather
           than "there is nothing left to set", and a link built from an id we
           do not have is /moderation/null -- a dead end wearing a working
           link's label. */
        <span style={{ fontSize: 12, color: 'var(--muted)' }}>
          The report behind this conversation has been deleted, so there is no
          case left to open.
        </span>
      ) : (
        <>
          <dl style={{
            display: 'grid', gridTemplateColumns: 'auto 1fr', gap: '3px 10px', margin: 0,
          }}>
            <dt style={CASE_LABEL}>Case status</dt>
            <dd style={CASE_VALUE}>{openCase.case.status}</dd>
            <dt style={CASE_LABEL}>Case priority</dt>
            <dd style={CASE_VALUE}>{openCase.case.priority}</dd>
            <dt style={CASE_LABEL}>Case assigned to</dt>
            <dd style={CASE_VALUE}>
              {/* "Nobody yet" rather than a blank: an empty line claims
                  nothing, and somebody reading one would take it for a name
                  that had not loaded. The name comes through the same map the
                  pickers use, so an admin reads a person and not an address
                  wherever a name exists for one. */}
              {openCase.case.assignee_email
                ? assigneeNames.get(openCase.case.assignee_email)
                  ?? openCase.case.assignee_email
                : 'Nobody yet'}
            </dd>
            <dt style={CASE_LABEL}>Spot</dt>
            <dd style={CASE_VALUE}>
              {/* Copied onto the report when it was filed, so it outlives the
                  spot -- and null for a report filed with no spot at all. */}
              {openCase.case.place_name || 'No spot recorded'}
            </dd>
          </dl>
          {/* Named for where it goes, because that is the point of it: the
              Centre is the only place a case can actually be worked. The
              reference goes through `caseRefLabel`, the same helper the chips
              above use -- a report filed before references existed reads
              "#<id>" there and must read it here too, rather than through a
              second fallback that could drift from the first. */}
          <Link
            to={`/moderation/${openCase.case.id}`}
            style={{ display: 'inline-block', marginTop: 7, fontSize: 12 }}
          >
            {/* An arrow and not ExternalLink's box: this stays inside the
                panel, and the icon is the only thing on the line that could
                suggest it opens somewhere else. */}
            <ArrowUpRight size={13} style={{ verticalAlign: -2, marginRight: 5 }} />
            Open {caseRefLabel(openCase.case.case_ref, openCase.case.id)} in the
            {' '}Moderation Centre
          </Link>
        </>
      )}
    </div>
  ) : null;

  // Writing to a traveller and recording a note are the same permission, and
  // it is the one the routes behind both require (`case.message`). A
  // Read-only admin may read a case conversation, so the composer says why it
  // is not there rather than leaving a gap where a control should be.
  const mayWrite = can('case.message');
  // And moving a conversation's status or its assignee is case.manage, on
  // both kinds: PATCH on a conversation and PATCH by address both require
  // it.
  const mayManage = can('case.manage');
  const showNotes = mayWrite && pane === 'notes';
  // Neither words nor a picture is nothing to send, and a send or an upload
  // in flight is not a moment to start another.
  const sendable = !sending && !attaching && (reply.trim().length > 0 || files.length > 0);
  const roomForMore = files.length < FILES_PER_MESSAGE;

  /** The notes the open conversation has. Both kinds of answer carry the
   *  field, so an empty list means there are none rather than that we were
   *  not told; null here only means nothing is open yet. */
  const notes = openCase ? openCase.notes : (openDetail ? openDetail.notes : null);

  /**
   * Messages or notes, for whichever conversation is open.
   *
   * Rendered only for an admin who may write a note: a strip whose second tab
   * leads to a box the route answers 403 to is a worse pane than one tab.
   */
  // Indented to the panel's own 14px gutter, with air above it: the strip
  // sits between a conversation's header and its body, and flush against the
  // header it reads as part of it.
  const tabStrip = mayWrite ? (
    <div
      className="seg"
      role="group"
      aria-label="Conversation view"
      style={{ margin: '10px 14px 2px' }}
    >
      <button
        type="button"
        aria-pressed={pane === 'messages'}
        className={pane === 'messages' ? 'active' : ''}
        onClick={() => setPane('messages')}
      >
        Messages
      </button>
      <button
        type="button"
        aria-pressed={pane === 'notes'}
        className={pane === 'notes' ? 'active' : ''}
        onClick={() => setPane('notes')}
      >
        Notes
      </button>
    </div>
  ) : null;

  /** The notes half: what admins said to each other about this traveller,
   *  and the box that adds to it. */
  const notesPane = (
    <>
      <div className="panel-body panel-scroll-sm">
        {notes === null || notes.length === 0 ? (
          <div className="empty-state" style={{ padding: 16 }}>
            Nothing has been noted on this conversation.
          </div>
        ) : notes.map(item => (
          /* No bubble treatment, deliberately: a note is not something
             anybody said to the traveller, and shaping it like the outgoing
             messages above would invite reading it as one. */
          <div
            key={item.id}
            style={{
              padding: '9px 11px', borderRadius: 10, marginBottom: 8,
              background: 'var(--surface-3)', color: 'var(--text)',
            }}
          >
            <div style={{ fontSize: 13, whiteSpace: 'pre-wrap' }}>{item.text}</div>
            {/* An admin's address, not a traveller's -- the same kind of
                address the assignee picker beside this pane already shows. */}
            <div style={{ fontSize: 10, color: 'var(--faint)', marginTop: 4 }}>
              {[item.author_email, timeAgo(item.created_at)].filter(Boolean).join(' · ')}
            </div>
          </div>
        ))}
      </div>
      <div style={{
        display: 'grid', gap: 8, padding: 12, borderTop: '1px solid var(--border,#e5e7eb)',
      }}>
        <textarea
          className="input"
          aria-label="Internal note"
          placeholder="A note only admins can see…"
          rows={2}
          maxLength={2000}
          value={note}
          onChange={e => setNote(e.target.value)}
        />
        <div style={{ display: 'flex', alignItems: 'center', gap: 10, flexWrap: 'wrap' }}>
          <button
            className="btn btn-ghost btn-sm"
            onClick={addNote}
            disabled={noting || !note.trim()}
          >
            <StickyNote size={14} style={{ verticalAlign: -2, marginRight: 6 }} />
            {noting ? 'Adding…' : 'Add note'}
          </button>
          <span style={{ fontSize: 11, color: 'var(--muted)' }}>
            Never shown to the traveller.
          </span>
        </div>
      </div>
    </>
  );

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

      {/* Super Admins alone -- see `superAdmin` above for the whole argument,
          and why it cannot be a `can(...)` check. Hidden rather than
          disabled: a disabled broadcast composer would still be telling a
          Moderator that reaching every traveller is part of their job. */}
      {superAdmin && (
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
      )}

      <div className="list-detail-cols">
        {/* Thread list */}
        <div className="panel">
          {/* The assignee filter sits directly over the list it narrows, and
              narrows it server-side. Nothing here filters `threads`, which is
              one page — doing that would hide threads from the page while
              leaving every other matching conversation just as unreachable.
              The bar stays put through a loading or failed state, so the
              filter doing the narrowing is always the one on screen. */}
          <div className="panel-head" style={{ padding: '12px 14px', display: 'grid', gap: 8 }}>
            {/* Which kinds of conversation the list is scoped to. It goes to
                the server like every other filter: a page that kept all the
                rows and hid some of them would be hiding this page's rows
                while leaving every other matching conversation just as
                unreachable, and `waiting` and `counts` would still be
                counting both kinds. */}
            <select
              className="input"
              style={{ width: '100%' }}
              aria-label="Filter by kind"
              value={query.kind}
              onChange={e => filterBy({ kind: e.target.value as ListQuery['kind'] })}
            >
              {KIND_OPTIONS.map(o => (
                <option key={o.value} value={o.value}>{o.label}</option>
              ))}
            </select>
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
                  key={rowKey(t)}
                  type="button"
                  onClick={() => openThread(t)}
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
                    // The row key, not the address: a traveller's general
                    // thread and each of their case conversations all carry
                    // the same address, so comparing it highlighted all
                    // three at once and opened one of them for all three.
                    borderLeft: rowKey(t) === selected
                      ? '3px solid var(--accent)' : '3px solid transparent',
                    background: rowKey(t) === selected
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
                  {/* What kind of row this is, said in the two things that
                      actually distinguish one case conversation from another:
                      the reference an admin can search for, and what it was
                      reported under. A general thread shows neither, so the
                      presence of the chips is itself the distinction at a
                      glance. Both values are nullable even on a case row --
                      see caseRefLabel and categoryLabel for what they say
                      then, which is never a chip with nothing in it. */}
                  {t.kind === 'case' && (
                    <div style={{
                      display: 'flex', gap: 5, marginTop: 4, flexWrap: 'wrap',
                    }}>
                      <span className="badge badge-neutral" style={{ fontSize: 10 }}>
                        {caseRefLabel(t.case_ref, t.case_id)}
                      </span>
                      <span className="badge badge-neutral" style={{ fontSize: 10 }}>
                        {categoryLabel(t.category_label)}
                      </span>
                    </div>
                  )}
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
            <LoadError
              message={detailError}
              onRetry={() => { if (openRow) loadDetail(openRow); }}
            />
          ) : openCase ? (
            /* A case conversation. Everything on it is addressed by the
               conversation's id -- see `send` and `patchThread` for what the
               address-keyed routes beside them would quietly do instead. */
            <>
              <div className="panel-head">
                <div style={{ minWidth: 0 }}>
                  <h2 style={ONE_LINE}>
                    {/* Null for an account that was named by an address, and
                        there is no address here to fall back to -- a case
                        names a traveller by account id and username, and this
                        payload is deliberately not sent one. */}
                    {openCase.conversation.user_name || 'This traveller'}
                  </h2>
                  {/* What identifies the conversation in place of an address:
                      the case it is about, what it was reported under, and
                      which side of it is talking. The two parties have
                      separate conversations so that neither can ever see the
                      other's words, so which one this is matters. */}
                  <div style={{
                    display: 'flex', gap: 5, marginTop: 4, flexWrap: 'wrap',
                  }}>
                    <span className="badge badge-neutral">
                      {caseRefLabel(openCase.case?.case_ref, openCase.case?.id)}
                    </span>
                    <span className="badge badge-neutral">
                      {categoryLabel(openCase.case?.category_label)}
                    </span>
                    <span className="badge badge-neutral">
                      {openCase.conversation.party === 'owner' ? 'Photo owner' : 'Reporter'}
                    </span>
                  </div>
                </div>
                {/* This conversation's own status and assignee, changed
                    through its own route. Gated on `case.manage`, which is
                    what that PATCH requires: a Read-only admin may read a
                    case conversation, and a Resolve they cannot send is a
                    button that can only 403. */}
                <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
                  {/* Prefixed, now that the case's own status is on the same
                      screen: this badge and the panel below it can honestly
                      read "Resolved" and "Under Review" at once, and an
                      unlabelled badge between them would invite reading
                      either for the other. The Resolve beside it moves THIS
                      status and no other. */}
                  <span className="badge badge-neutral">
                    Conversation: {openCase.conversation.status}
                  </span>
                  {can('case.manage') && (
                    <>
                      <select
                        className="input"
                        style={{ width: 150 }}
                        aria-label="Assign this conversation"
                        disabled={saving}
                        value={openCase.conversation.assignee_email ?? ''}
                        onChange={e => {
                          const next = e.target.value;
                          patchThread(
                            // null, not "": the server reads an explicit
                            // null as "nobody", the same rule the general
                            // thread's picker beside this one follows.
                            { assignee_email: next || null },
                            next ? `Assigned to ${assigneeNames.get(next) ?? next}` : 'Unassigned',
                          );
                        }}
                      >
                        <option value="">Nobody</option>
                        {assigneeOptions(openCase.conversation.assignee_email ?? '').map(email => (
                          <option key={email} value={email}>
                            {assigneeNames.get(email) ?? email}
                          </option>
                        ))}
                      </select>
                      {/* Resolving does not close the composer: a traveller
                          can be written to again afterwards, and the server
                          keeps the two apart -- a message never changes a
                          conversation's status. */}
                      <button
                        className="btn btn-ghost btn-sm"
                        disabled={saving}
                        onClick={() => patchThread(
                          { status: caseResolved ? 'Open' : 'Resolved' },
                          caseResolved ? 'Reopened' : 'Marked resolved',
                        )}
                      >
                        {caseResolved
                          ? <><RotateCcw size={15} /> Reopen</>
                          : <><CheckCircle2 size={15} /> Resolve</>}
                      </button>
                    </>
                  )}
                </div>
              </div>
              {casePanel}
              {tabStrip}
              {showNotes ? notesPane : (
              <>
              <div className="panel-body panel-scroll-sm">
                {openCase.messages.length === 0 ? (
                  <div className="empty-state" style={{ padding: 16 }}>
                    No messages in this conversation.
                  </div>
                ) : openCase.messages.map(m => (m.kind === 'status' ? (
                  /* Not anybody's words: a line the server posted when the
                     case moved on. Centred and quiet, so it cannot be read
                     as something an admin said to the traveller. */
                  <div
                    key={m.id}
                    style={{
                      textAlign: 'center', fontSize: 11, color: 'var(--faint)',
                      margin: '8px 0',
                    }}
                  >
                    {m.text}
                  </div>
                ) : (
                  <div
                    key={m.id}
                    style={{
                      display: 'flex',
                      justifyContent: m.sender === 'support' ? 'flex-end' : 'flex-start',
                      marginBottom: 8,
                    }}
                  >
                    {/* The same two treatments the general transcript uses,
                        for the same contrast reasons spelled out there. */}
                    <div
                      style={{
                        maxWidth: '78%', padding: '9px 13px', borderRadius: 14,
                        fontSize: 13, whiteSpace: 'pre-wrap',
                        background: m.sender === 'support'
                          ? 'var(--accent)' : 'var(--surface-3)',
                        color: m.sender === 'support' ? 'var(--bg)' : 'var(--text)',
                      }}
                    >
                      {m.text}
                      {/* `sensitive` false, and not a guess: this response
                          carries no such flag (SupportConversationCase is a
                          Pick that leaves it out), and the only thing here
                          that could stand in for it is `category_label` --
                          a label an admin can rename on Moderation setup,
                          where the server's own test is the raw reason key.
                          Reading the warning off a renameable word would put
                          it on the wrong files the day somebody renames one.
                          The case panel above still names the category. */}
                      <MessageFiles files={m.files} sensitive={false}
                                    spaced={Boolean(m.text)} onView={setViewing} />
                      <div style={{ fontSize: 10, opacity: 0.7, marginTop: 4 }}>
                        {[m.sender === 'support' ? m.sender_name : null, timeAgo(m.created_at)]
                          .filter(Boolean).join(' · ')}
                      </div>
                    </div>
                  </div>
                )))}
              </div>
              {!mayWrite ? (
                /* A Read-only admin may read a case conversation. A composer
                   here would be a control the route can only answer 403 to,
                   so it says why rather than leaving a gap -- the same
                   wording the Moderation Centre's composer uses, because it
                   is the same rule. */
                <div style={{
                  padding: 12, borderTop: '1px solid var(--border,#e5e7eb)',
                  fontSize: 12, color: 'var(--muted)',
                }}>
                  Your admin role may read this conversation but not write to it.
                </div>
              ) : (
                <div style={{
                  display: 'grid', gap: 8, padding: 12,
                  borderTop: '1px solid var(--border,#e5e7eb)',
                }}>
                  <textarea
                    className="input"
                    value={reply}
                    onChange={e => setReply(e.target.value)}
                    placeholder="Write a reply…"
                    rows={2}
                    maxLength={2000}
                  />
                  {files.length > 0 && (
                    <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
                      {files.map(item => (
                        <span key={item.token} className="chip">
                          {item.name}
                          <button
                            type="button"
                            aria-label={`Remove ${item.name}`}
                            onClick={() => setFiles(was =>
                              was.filter(held => held.token !== item.token))}
                          >
                            <X size={13} />
                          </button>
                        </span>
                      ))}
                    </div>
                  )}
                  <div style={{
                    display: 'flex', alignItems: 'center', gap: 10, flexWrap: 'wrap',
                  }}>
                    {/* The sender name, and only on this kind of row: see
                        the general thread's composer below for why it has
                        none. Hidden rather than empty when the identities
                        have not landed -- a select with no options is a
                        choice that cannot be made. */}
                    {senders.length > 0 && (
                      <select
                        className="input"
                        style={{ width: 190 }}
                        aria-label="Send as"
                        value={identity}
                        onChange={e => setPicked(e.target.value)}
                      >
                        {senders.map(item => (
                          <option key={item.key} value={item.key}>{item.display_name}</option>
                        ))}
                      </select>
                    )}
                    {roomForMore ? (
                      /* Narrowed: `.file-drop` is a full-width drop zone and
                         this one sits in a row of controls. */
                      <label className="file-drop" style={{ padding: '8px 12px' }}>
                        <Paperclip size={14} style={{ verticalAlign: -2, marginRight: 6 }} />
                        {attaching
                          ? 'Attaching…'
                          : `Attach a picture (${files.length} of ${FILES_PER_MESSAGE})`}
                        <input type="file" accept="image/*" multiple
                               disabled={attaching} onChange={attach} />
                      </label>
                    ) : (
                      <span style={{ fontSize: 11, color: 'var(--muted)' }}>
                        {FILES_PER_MESSAGE} pictures — the most a message can carry.
                      </span>
                    )}
                    <button className="btn btn-primary" onClick={send} disabled={!sendable}>
                      <Send size={15} style={{ verticalAlign: -2, marginRight: 6 }} />
                      {sending ? 'Sending…' : 'Send'}
                    </button>
                  </div>
                </div>
              )}
              </>
              )}
            </>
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
                  {/* Behind case.manage, which is what PATCH
                      /api/admin/support/{email} requires. A Read-only admin
                      may read this thread, so without the gate they were shown
                      an assignee picker and a Resolve that could only answer
                      403 -- the same fault the notice composer had. */}
                  {mayManage && (<>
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
                  </>)}
                </div>
              </div>
              {tabStrip}
              {showNotes ? notesPane : (
              <>
              <div className="panel-body panel-scroll-sm">
                {openDetail.messages.length === 0 ? (
                  /* Reachable, and not a failed load: a conversation whose
                     messages were purged keeps the thread record the list is
                     showing, so it can still be opened. */
                  <div className="empty-state" style={{ padding: 16 }}>
                    No messages in this conversation.
                  </div>
                ) : openDetail.messages.map(m => (
                  /* Keyed by the message's own id, not its position. A tile
                     holds the bytes it fetched for as long as it stays
                     mounted, so a key that is really "the nth message" would
                     hand a remounted row somebody else's picture the moment
                     the server's window slid. */
                  <div
                    key={m.id}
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
                      {/* No case, so nothing to be sensitive about: a
                          general thread is not filed under a report reason. */}
                      <MessageFiles files={m.files} sensitive={false}
                                    spaced={Boolean(m.text)} onView={setViewing} />
                      <div style={{ fontSize: 10, opacity: 0.7, marginTop: 4 }}>
                        {timeAgo(m.created_at)}
                      </div>
                    </div>
                  </div>
                ))}
              </div>
              {/* No sender picker and no attach control, and not disabled
                  ones either: `api.supportReply` posts an address and words
                  and nothing else, so there is no wire here for either --
                  whatever the route itself would accept. A disabled select
                  would claim the reply goes out under a name this page chose,
                  when the server picks its own default; a dead paperclip
                  would promise an attachment that cannot be sent. The line
                  below says what will happen instead. Give `api.supportReply`
                  the two fields and this composer can grow both. */}
              {!mayWrite ? (
                /* POST /api/admin/support/reply wants case.message, so a
                   Read-only admin was being offered a box whose Send could
                   only fail. Same wording as the case pane's. */
                <div style={{ padding: 12, fontSize: 12, color: 'var(--muted)' }}>
                  Your admin role may read this conversation but not write to it.
                </div>
              ) : (<>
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
              <div style={{ padding: '0 12px 12px', fontSize: 11, color: 'var(--muted)' }}>
                Goes out under the default sender name, with no picture.
              </div>
              </>)}
              </>
              )}
            </>
          )}
        </div>
      </div>

      {/* `eager`, which the tiles must never be: this opens only from a tile
          the admin has already activated, so the `evidence_viewed` line is
          written and the server's per-hour dedup means re-reading the bytes
          adds nothing to it. The alternative is lifting the blob out of
          AuthedImage, and then two components own one object URL's life. */}
      <Lightbox
        isOpen={viewing !== null}
        onClose={() => setViewing(null)}
        title="Attachment"
        caption={viewing?.ref}
      >
        {viewing !== null && (
          <AuthedImage ref_={viewing.ref} alt={`Attachment ${viewing.ref}`} eager />
        )}
      </Lightbox>
    </div>
  );
}
