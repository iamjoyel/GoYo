import { useEffect, useRef, useState } from 'react';
import {
  AlertTriangle, Bell, Images, Inbox, Menu, LogOut, MessageSquare, Scale, ShieldAlert,
  UserPlus, UserX,
} from 'lucide-react';
import { useLocation, useNavigate } from 'react-router-dom';
import { api } from '../api';
import type { AdminAttention } from '../api';
import { auth } from '../auth';
import { titleFor } from '../nav';
import { pollWhileVisible } from '../lib/poll';
import { serverTime } from '../lib/time';

interface TopbarProps {
  toggleSidebar: () => void;
}

/** A minute. Short enough that a case arriving while an admin reads one page
 *  reaches them, long enough that a tab left open is not a load. The poller
 *  itself stops entirely while the tab is hidden. */
const POLL_MS = 60_000;

/** "since 14:20" / "since 21 Dec" -- what the watermark rows are measured
 *  from, in the admin's own clock. Cosmetic: the counts themselves come from
 *  row ids, because the tables behind them disagree about local and UTC. */
function sinceLabel(iso: string | null): string | null {
  if (!iso) return null;
  const when = serverTime(iso);
  if (Number.isNaN(when.getTime())) return null;
  const sameDay = when.toDateString() === new Date().toDateString();
  return sameDay
    ? when.toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' })
    : when.toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
}

/** `n new` once the bell has been opened and something has arrived since;
 *  nothing at all before that, because with no mark there is no answer. */
function newSuffix(since: number | undefined): string {
  return since ? ` \u00b7 ${since} new` : '';
}

export function Topbar({ toggleSidebar }: TopbarProps) {
  const location = useLocation();
  const navigate = useNavigate();
  const session = auth.get();

  /*
   * One request for every figure, and the last good answer kept.
   *
   * `null` means nothing has arrived yet, which draws no dot -- NOT a zero.
   * A failed poll leaves the previous answer in place and writes nothing:
   * the bell may only ever show a number the server actually gave us, and
   * "all clear" is the one thing an unmeasured count must never say.
   */
  const [attention, setAttention] = useState<AdminAttention | null>(null);
  // The last open got no answer. Said only when there is nothing older to show.
  const [failed, setFailed] = useState(false);
  const [notifOpen, setNotifOpen] = useState(false);
  const [userOpen, setUserOpen] = useState(false);
  const notifRef = useRef<HTMLDivElement>(null);
  const userRef = useRef<HTMLDivElement>(null);

  /*
   * Polled, and re-read when the admin moves between pages -- acting on one
   * page changes what another would show. `pollWhileVisible` stops while the
   * tab is hidden and refreshes the moment it comes back, so a dashboard
   * left open behind other windows is not asking all day.
   *
   * Not while the bell is open. Opening it has already moved the mark, so a
   * poll would answer "nothing new" and wipe the figures off the screen while
   * they are being read -- including one already on its way, hence `live`.
   * Closing starts the polling again, with a read straight away.
   */
  useEffect(() => {
    if (notifOpen) return;
    let live = true;
    const stop = pollWhileVisible(() => {
      api.attention()
        .then(next => { if (live) setAttention(next); })
        .catch(() => { /* keep the last good one */ });
    }, POLL_MS);
    return () => { live = false; stop(); };
  }, [location.pathname, notifOpen]);

  useEffect(() => {
    const onClick = (e: MouseEvent) => {
      if (notifRef.current && !notifRef.current.contains(e.target as Node)) setNotifOpen(false);
      if (userRef.current && !userRef.current.contains(e.target as Node)) setUserOpen(false);
    };
    document.addEventListener('mousedown', onClick);
    return () => document.removeEventListener('mousedown', onClick);
  }, []);

  /*
   * Opening the bell is what marks it read, and the same round trip answers
   * what has arrived since the look before -- which a second call could not,
   * the mark having moved.
   *
   * Closing marks nothing.
   */
  const toggleNotifications = () => {
    const opening = !notifOpen;
    setNotifOpen(opening);
    if (opening) {
      setFailed(false);
      api.attentionSeen().then(setAttention).catch(() => setFailed(true));
    }
  };

  const dot = attention?.dot ?? 0;
  const since = sinceLabel(attention?.seen_at ?? null);
  const title = titleFor(location.pathname);
  const initial = (session?.user_name || 'A').charAt(0).toUpperCase();

  /** One row of the panel: an icon, a sentence, and where it goes. */
  const row = (key: string, icon: React.ReactNode, body: React.ReactNode,
               to: string) => (
    <button
      key={key}
      className="dropdown-item"
      // `fresh`: see Inbox. The list must be the one the sentence promised.
      onClick={() => { setNotifOpen(false); navigate(to, { state: { fresh: true } }); }}
    >
      {icon}
      <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
        {body}
      </span>
    </button>
  );

  /*
   * Only what there is something to say about. A count of zero is left out
   * rather than greyed: the rows itemise the dot, so a row the dot did not
   * count has no business here -- and "0 new cases" is indistinguishable
   * from the request having failed, which must say nothing at all.
   *
   * Each link carries the filter its sentence promised, so the page opens on
   * the rows the row was about rather than on the whole table.
   */
  const rows: React.ReactNode[] = [];
  const a = attention;
  if (a?.cases?.new) {
    rows.push(row('cases-new',
      <Inbox size={16} style={{ color: 'var(--accent-hover)', flexShrink: 0 }} />,
      <><strong>{a.cases.new}</strong> new case{a.cases.new > 1 ? 's' : ''} to triage
        {newSuffix(a.cases.since_seen)}</>,
      '/inbox?kind=case'));
  }
  if (a?.cases?.urgent) {
    rows.push(row('cases-urgent',
      <AlertTriangle size={16} style={{ color: 'var(--danger)', flexShrink: 0 }} />,
      <><strong>{a.cases.urgent}</strong> urgent case
        {a.cases.urgent > 1 ? 's' : ''} unsolved</>,
      '/inbox?kind=case'));
  }
  if (a?.reports?.open) {
    rows.push(row('reports',
      <ShieldAlert size={16} style={{ color: 'var(--danger)', flexShrink: 0 }} />,
      <><strong>{a.reports.open}</strong> safety report
        {a.reports.open > 1 ? 's' : ''} to review
        {newSuffix(a.reports.since_seen)}</>,
      '/inbox?kind=report'));
  }
  if (a?.appeals?.open) {
    rows.push(row('appeals',
      <Scale size={16} style={{ color: 'var(--warning)', flexShrink: 0 }} />,
      <><strong>{a.appeals.open}</strong> appeal
        {a.appeals.open > 1 ? 's' : ''} to decide
        {newSuffix(a.appeals.since_seen)}</>,
      '/inbox?kind=appeal'));
  }
  if (a?.support?.unread) {
    rows.push(row('support',
      <MessageSquare size={16} style={{ color: 'var(--accent-hover)', flexShrink: 0 }} />,
      <><strong>{a.support.unread}</strong> traveller
        {a.support.unread > 1 ? 's' : ''} waiting for a reply</>,
      '/inbox'));
  }
  if (a?.photos?.waiting) {
    rows.push(row('photos',
      <Images size={16} style={{ color: 'var(--warning)', flexShrink: 0 }} />,
      <><strong>{a.photos.waiting}</strong> photo
        {a.photos.waiting > 1 ? 's' : ''} waiting for review
        {newSuffix(a.photos.since_seen)}</>,
      '/inbox?view=photos'));
  }
  if (a?.feedback?.new) {
    rows.push(row('feedback',
      <Inbox size={16} style={{ color: 'var(--accent-hover)', flexShrink: 0 }} />,
      <><strong>{a.feedback.new}</strong> new feedback
        {newSuffix(a.feedback.since_seen)}</>,
      '/feedback?status=New'));
  }
  if (a?.deletions?.pending) {
    rows.push(row('deletions',
      <UserX size={16} style={{ color: 'var(--warning)', flexShrink: 0 }} />,
      <><strong>{a.deletions.pending}</strong> account deletion
        {a.deletions.pending > 1 ? 's' : ''} to review
        {newSuffix(a.deletions.since_seen)}</>,
      '/deletion-requests'));
  }
  /*
   * Last, and never part of the dot. People joining is news, not work: it is
   * here because an admin wants to know, and out of the dot because a bell
   * that always shows a number tells them nothing.
   */
  if (a?.travellers?.since_seen) {
    rows.push(row('travellers',
      <UserPlus size={16} style={{ color: 'var(--muted)', flexShrink: 0 }} />,
      <><strong>{a.travellers.since_seen}</strong> traveller
        {a.travellers.since_seen > 1 ? 's' : ''} joined
        {since ? ` since ${since}` : ''}</>,
      '/users'));
  }

  return (
    <header className="topbar">
      <div style={{ display: 'flex', alignItems: 'center', gap: 12 }}>
        <button className="icon-btn menu-btn" onClick={toggleSidebar} aria-label="Open menu">
          <Menu size={20} />
        </button>
        <span className="topbar-title">{title}</span>
      </div>

      <div className="topbar-right">
        <div className="dropdown" ref={notifRef}>
          <button className="icon-btn" onClick={toggleNotifications} aria-label="Notifications">
            <Bell size={18} />
            {dot > 0 && <span className="notif-dot">{dot}</span>}
          </button>
          {notifOpen && (
            <div className="dropdown-menu" style={{ minWidth: 300 }}>
              {/*
                * The header counts what the dot counts, and names nothing
                * the rows do not. Saying "no new notifications" above three
                * urgent cases is how this went wrong when deletions were
                * its only source.
                */}
              <div className="dropdown-header">
                {!attention
                  ? (failed ? 'Could not check what is waiting' : 'Checking\u2026')
                  : dot > 0
                    ? `${dot} item${dot > 1 ? 's' : ''} wanting attention`
                    : 'Nothing is waiting'}
              </div>
              {rows}
              {attention && rows.length === 0 && (
                <div className="dropdown-item" style={{ color: 'var(--muted)' }}>
                  You are all caught up.
                </div>
              )}
            </div>
          )}
        </div>

        <div className="dropdown" ref={userRef}>
          <button
            className="icon-btn"
            style={{ width: 'auto', gap: 10, padding: '0 6px' }}
            onClick={() => setUserOpen(o => !o)}
            aria-label="Account menu"
          >
            <span className="avatar sm">{initial}</span>
          </button>
          {userOpen && (
            <div className="dropdown-menu">
              <div className="dropdown-header">
                {session?.user_name || 'Admin'}
                <div style={{ fontWeight: 400 }}>{session?.email}</div>
              </div>
              <div className="dropdown-sep" />
              <button className="dropdown-item" onClick={() => { setUserOpen(false); navigate('/settings'); }}>
                Account settings
              </button>
              <button className="dropdown-item danger" onClick={() => api.signOut()}>
                <LogOut size={16} /> Log out
              </button>
            </div>
          )}
        </div>
      </div>
    </header>
  );
}
