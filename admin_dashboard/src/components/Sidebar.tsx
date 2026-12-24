import { Fragment } from 'react';
import { LogOut, X } from 'lucide-react';
import { NavLink } from 'react-router-dom';
import { api } from '../api';
import { auth } from '../auth';
import { NAV_GROUPS, navFor } from '../nav';
import { usePerms } from './perms-context';

interface SidebarProps {
  isOpen: boolean;
  onClose: () => void;
}

export function Sidebar({ isOpen, onClose }: SidebarProps) {
  const session = auth.get();
  const initial = (session?.user_name || 'A').charAt(0).toUpperCase();
  // See `navFor`: a null role (no answer from /me yet) deliberately shows the
  // whole nav rather than nothing, because almost every admin is a
  // grandfathered Super Admin.
  const { role } = usePerms();
  const visible = navFor(role);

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
        {NAV_GROUPS.map(group => {
          const items = visible.filter(item => item.group === group);
          // Nothing left in the group, nothing printed. A heading on its own
          // -- which is what Overview and System become for a Moderator --
          // reads as a sidebar that failed to load rather than one that is
          // deliberately short.
          if (items.length === 0) return null;
          return (
            <Fragment key={group}>
              <div className="nav-section">{group}</div>
              {items.map(item => (
                <NavLink
                  key={item.path}
                  to={item.path}
                  onClick={onClose}
                  // `end` where another entry's path starts with this one's, or
                  // both would be highlighted: "/" is under every page, and
                  // Inbox setup is under Settings.
                  end={visible.some(other => other !== item
                    && other.path.startsWith(item.path === '/' ? '/' : `${item.path}/`))}
                  className={({ isActive }) => `nav-item ${isActive ? 'active' : ''}`}
                >
                  {item.icon}
                  <span>{item.name}</span>
                </NavLink>
              ))}
            </Fragment>
          );
        })}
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
