import { useEffect, useRef, useState } from 'react';
import { Bell, Menu, LogOut, UserX } from 'lucide-react';
import { useLocation, useNavigate } from 'react-router-dom';
import { api } from '../api';
import type { DeletionRequest } from '../api';
import { auth } from '../auth';

interface TopbarProps {
  toggleSidebar: () => void;
}

const TITLES: Record<string, string> = {
  '/': 'Dashboard',
  '/users': 'User Management',
  '/deletion-requests': 'Deletion Requests',
  '/content': 'Content Manager',
  '/locations': 'Map Locations',
  '/settings': 'Settings',
};

export function Topbar({ toggleSidebar }: TopbarProps) {
  const location = useLocation();
  const navigate = useNavigate();
  const session = auth.get();

  const [pending, setPending] = useState<DeletionRequest[]>([]);
  const [notifOpen, setNotifOpen] = useState(false);
  const [userOpen, setUserOpen] = useState(false);
  const notifRef = useRef<HTMLDivElement>(null);
  const userRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    api.getDeletionRequests()
      .then(reqs => setPending(reqs.filter(r => r.status === 'Pending')))
      .catch(() => setPending([]));
  }, [location.pathname]);

  useEffect(() => {
    const onClick = (e: MouseEvent) => {
      if (notifRef.current && !notifRef.current.contains(e.target as Node)) setNotifOpen(false);
      if (userRef.current && !userRef.current.contains(e.target as Node)) setUserOpen(false);
    };
    document.addEventListener('mousedown', onClick);
    return () => document.removeEventListener('mousedown', onClick);
  }, []);

  const title = TITLES[location.pathname] || 'Dashboard';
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
            {pending.length > 0 && <span className="notif-dot">{pending.length}</span>}
          </button>
          {notifOpen && (
            <div className="dropdown-menu" style={{ minWidth: 300 }}>
              <div className="dropdown-header">
                {pending.length > 0
                  ? `${pending.length} pending deletion request${pending.length > 1 ? 's' : ''}`
                  : 'No new notifications'}
              </div>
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
              <button className="dropdown-item danger" onClick={() => auth.logout()}>
                <LogOut size={16} /> Log out
              </button>
            </div>
          )}
        </div>
      </div>
    </header>
  );
}
