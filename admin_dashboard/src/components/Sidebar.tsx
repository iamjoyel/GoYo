import { Fragment } from 'react';
import { LogOut, X } from 'lucide-react';
import { NavLink } from 'react-router-dom';
import { api } from '../api';
import { auth } from '../auth';
import { NAV, NAV_GROUPS } from '../nav';

interface SidebarProps {
  isOpen: boolean;
  onClose: () => void;
}

export function Sidebar({ isOpen, onClose }: SidebarProps) {
  const session = auth.get();
  const initial = (session?.user_name || 'A').charAt(0).toUpperCase();

  return (
    <aside className={`sidebar ${isOpen ? 'open' : ''}`}>
      <div className="sidebar-brand">
        <div className="brand-mark">G</div>
        <div style={{ flex: 1 }}>
          <div className="brand-name">GoYo</div>
          <div className="brand-sub">Admin Panel</div>
        </div>
        <button className="icon-btn sidebar-close" onClick={onClose} aria-label="Close menu">
          <X size={18} />
        </button>
      </div>

      <nav className="sidebar-nav">
        {/* A keyed Fragment, not a wrapper element: .sidebar-nav is a flex
            column with a 2px gap, and wrapping each group in a div would make
            the group the flex child and collapse the gap between its items. */}
        {NAV_GROUPS.map(group => (
          <Fragment key={group}>
            <div className="nav-section">{group}</div>
            {NAV.filter(item => item.group === group).map(item => (
              <NavLink
                key={item.path}
                to={item.path}
                onClick={onClose}
                // `end` on the index route only, or "/" would stay highlighted
                // on every page, since every path starts with it.
                end={item.path === '/'}
                className={({ isActive }) => `nav-item ${isActive ? 'active' : ''}`}
              >
                {item.icon}
                <span>{item.name}</span>
              </NavLink>
            ))}
          </Fragment>
        ))}
      </nav>

      <div className="sidebar-footer">
        <div className="sidebar-user">
          <div className="avatar sm">{initial}</div>
          <div style={{ minWidth: 0 }}>
            <div style={{ fontWeight: 600, fontSize: '0.83rem', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
              {session?.user_name || 'Admin'}
            </div>
            <div style={{ fontSize: '0.72rem', color: 'var(--faint)' }}>{session?.role || 'Admin'}</div>
          </div>
        </div>
        <button className="nav-item" onClick={() => api.signOut()}>
          <LogOut size={18} />
          <span>Log out</span>
        </button>
      </div>
    </aside>
  );
}
