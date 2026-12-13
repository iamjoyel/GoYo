import { useEffect, useRef, useState } from 'react';
import { AlertTriangle, Bell, Inbox, Menu, LogOut, UserX } from 'lucide-react';
import { useLocation, useNavigate } from 'react-router-dom';
import { api } from '../api';
import type { DeletionRequest } from '../api';
import { auth } from '../auth';
import { titleFor } from '../nav';
import { usePerms } from './perms-context';

interface TopbarProps {
  toggleSidebar: () => void;
}

export function Topbar({ toggleSidebar }: TopbarProps) {
  const location = useLocation();
  const navigate = useNavigate();
  const session = auth.get();

  const { can } = usePerms();

  const [pending, setPending] = useState<DeletionRequest[]>([]);
  // What GET /api/admin/cases/attention answered: new cases, unsolved urgent
  // ones, and the two counted once. All over the whole table. Zeros until it
  // answers -- and zeros again if it fails, because the bell may only ever
  // show a number the server actually gave us.
  const [cases, setCases] = useState<{ new: number; urgent: number; total?: number }>(
    { new: 0, urgent: 0, total: 0 },
  );
  const [notifOpen, setNotifOpen] = useState(false);
  const [userOpen, setUserOpen] = useState(false);
  const notifRef = useRef<HTMLDivElement>(null);
  const userRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    api.getDeletionRequests()
      .then(reqs => setPending(reqs.filter(r => r.status === 'Pending')))
      .catch(() => setPending([]));
  }, [location.pathname]);

  /*
   * Beside the deletion queue rather than with it. Two requests, two pieces
   * of state, two catches: one failing cannot touch the other's count. A
   * single effect awaiting both together would let a dead cases route blank
   * the deletion queue, and a bell reading zero is read as "all clear" --
   * the worst thing an unmeasured count can say.
   *
   * Gated on case.view because the route is behind require_perm("case.view"):
   * for an admin without it the request can only collect a 403, so there is
   * nothing to fire. Every role this build knows has it except an unknown
   * one, so in practice this only spares that case.
   */
  const canSeeCases = can('case.view');
  useEffect(() => {
    if (!canSeeCases) return;
    api.caseAttention()
      .then(setCases)
      .catch(() => setCases({ new: 0, urgent: 0 }));
  }, [location.pathname, canSeeCases]);

  useEffect(() => {
    const onClick = (e: MouseEvent) => {
      if (notifRef.current && !notifRef.current.contains(e.target as Node)) setNotifOpen(false);
      if (userRef.current && !userRef.current.contains(e.target as Node)) setUserOpen(false);
    };
    document.addEventListener('mousedown', onClick);
    return () => document.removeEventListener('mousedown', onClick);
  }, []);

  /*
   * One dot, one number: everything wanting attention, whichever source it
   * came from.
   *
   * `total` rather than `new + urgent`, because those two OVERLAP. The route
   * counts `new` by status and `urgent` by priority-and-not-solved, and "New"
   * is not a solved status -- so one case that is New and Urgent at once is in
   * both, and the sum counted it twice. That is reachable from the panel
   * itself: a report reason's default priority is set on Moderation setup, and
   * at Urgent every report filed under it opens New and Urgent together.
   *
   * The sum is the fallback for a panel deployed ahead of the backend, where
   * `total` is absent. It is the figure this had before, so such a panel is no
   * worse than it was -- and it overstates rather than understates, which is
   * the right way round for a bell: "all clear" is the one thing an unmeasured
   * count must never say.
   */
  const wanting = cases.total ?? cases.new + cases.urgent;
  const attention = pending.length + wanting;
  const title = titleFor(location.pathname);
  const initial = (session?.user_name || 'A').charAt(0).toUpperCase();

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
          <button className="icon-btn" onClick={() => setNotifOpen(o => !o)} aria-label="Notifications">
            <Bell size={18} />
            {attention > 0 && <span className="notif-dot">{attention}</span>}
          </button>
          {notifOpen && (
            <div className="dropdown-menu" style={{ minWidth: 300 }}>
              {/*
                * The header counts what the dot counts. Naming one source
                * only -- as it did when deletions were the one source --
                * would have it say "No new notifications" above a bell
                * showing three urgent cases. Each row below says what it is.
                */}
              <div className="dropdown-header">
                {attention > 0
                  ? `${attention} item${attention > 1 ? 's' : ''} wanting attention`
                  : 'No new notifications'}
              </div>
              {/*
                * A count of zero is left out rather than greyed: the rows are
                * the dot's itemisation, so a row the dot did not count has no
                * business here -- and "0 new cases" is indistinguishable from
                * the fetch having failed, which must say nothing at all.
                *
                * Both links carry the filter the Moderation Centre reads from
                * the query string, so the page opens on the cases the row
                * promised rather than on the whole table.
                */}
              {cases.new > 0 && (
                <button
                  className="dropdown-item"
                  onClick={() => { setNotifOpen(false); navigate('/moderation?status=New'); }}
                >
                  <Inbox size={16} style={{ color: 'var(--accent-hover)', flexShrink: 0 }} />
                  <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                    <strong>{cases.new}</strong> new case{cases.new > 1 ? 's' : ''} to triage
                  </span>
                </button>
              )}
              {cases.urgent > 0 && (
                <button
                  className="dropdown-item"
                  onClick={() => { setNotifOpen(false); navigate('/moderation?priority=Urgent'); }}
                >
                  <AlertTriangle size={16} style={{ color: 'var(--danger)', flexShrink: 0 }} />
                  <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                    <strong>{cases.urgent}</strong> urgent case{cases.urgent > 1 ? 's' : ''} unsolved
                  </span>
                </button>
              )}
              {pending.slice(0, 5).map(req => (
                <button
                  key={req.id}
                  className="dropdown-item"
                  onClick={() => { setNotifOpen(false); navigate('/deletion-requests'); }}
                >
                  <UserX size={16} style={{ color: 'var(--warning)', flexShrink: 0 }} />
                  <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                    <strong>{req.user}</strong> requested account deletion
                  </span>
                </button>
              ))}
              {pending.length > 0 && (
                <>
                  <div className="dropdown-sep" />
                  <button
                    className="dropdown-item"
                    style={{ justifyContent: 'center', color: 'var(--accent-hover)', fontWeight: 600 }}
                    onClick={() => { setNotifOpen(false); navigate('/deletion-requests'); }}
                  >
                    Review all requests
                  </button>
                </>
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
