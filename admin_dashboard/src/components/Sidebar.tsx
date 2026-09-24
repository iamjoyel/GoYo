import {
  MessageSquare, LayoutDashboard, BarChart3, Users, UserX, FileText, MapPin, Settings, LogOut, X, Coins, Inbox } from 'lucide-react';
import { NavLink } from 'react-router-dom';
import { auth } from '../auth';

interface SidebarProps {
  isOpen: boolean;
  onClose: () => void;
}

const mainNav = [
  { name: 'Dashboard', icon: <LayoutDashboard size={18} />, path: '/' },
  { name: 'Analytics', icon: <BarChart3 size={18} />, path: '/analytics' },
  { name: 'Users', icon: <Users size={18} />, path: '/users' },
  { name: 'GoYo Coins', icon: <Coins size={18} />, path: '/coins' },
  { name: 'Deletion Requests', icon: <UserX size={18} />, path: '/deletion-requests' },
];

const contentNav = [
  { name: 'Content Manager', icon: <FileText size={18} />, path: '/content' },
  { name: 'Locations', icon: <MapPin size={18} />, path: '/locations' },
  { name: 'Support', icon: <MessageSquare size={18} />, path: '/support' },
  { name: 'Feedback', icon: <Inbox size={18} />, path: '/feedback' },
];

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
        <div className="nav-section">Overview</div>
        {mainNav.map(item => (
          <NavLink
            key={item.path}
            to={item.path}
            onClick={onClose}
            className={({ isActive }) => `nav-item ${isActive ? 'active' : ''}`}
          >
            {item.icon}
            <span>{item.name}</span>
          </NavLink>
        ))}

        <div className="nav-section">Content</div>
        {contentNav.map(item => (
          <NavLink
            key={item.path}
            to={item.path}
            onClick={onClose}
            className={({ isActive }) => `nav-item ${isActive ? 'active' : ''}`}
          >
            {item.icon}
            <span>{item.name}</span>
          </NavLink>
        ))}

        <div className="nav-section">System</div>
        <NavLink
          to="/settings"
          onClick={onClose}
          className={({ isActive }) => `nav-item ${isActive ? 'active' : ''}`}
        >
          <Settings size={18} />
          <span>Settings</span>
        </NavLink>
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
        <button className="nav-item" onClick={() => auth.logout()}>
          <LogOut size={18} />
          <span>Log out</span>
        </button>
      </div>
    </aside>
  );
}
