import { useEffect, useState } from 'react';
import { Radio, Users as UsersIcon, UserX, MapPin } from 'lucide-react';
import { useNavigate } from 'react-router-dom';
import { api } from '../api';
import type { StatsResponse } from '../api';

// Order matches the backend stats array: Online / Users / Locations / Deletions.
const ICONS = [<Radio size={20} />, <UsersIcon size={20} />, <MapPin size={20} />, <UserX size={20} />];
const COLORS = ['var(--success)', 'var(--accent-hover)', 'var(--warning)', 'var(--danger)'];
const TINTS = ['var(--success-tint)', 'var(--accent-tint)', 'var(--warning-tint)', 'var(--danger-tint)'];

export function Dashboard() {
  const [data, setData] = useState<StatsResponse | null>(null);
  const [error, setError] = useState('');
  const navigate = useNavigate();

  useEffect(() => {
    let active = true;
    const load = () =>
      api.getStats()
        .then(d => { if (active) { setData(d); setError(''); } })
        .catch(() => { if (active) setError('Could not load dashboard data. Is the backend running?'); });
    load();
    // Poll so the dashboard stays live (online count, users, etc.).
    const timer = setInterval(load, 15000);
    return () => { active = false; clearInterval(timer); };
  }, []);

  if (error) return <div className="panel"><div className="empty-state">{error}</div></div>;
  if (!data) return <div className="spinner" />;

  const ov = data.overview || {};
  const activeUserPct = ov.total_users ? Math.round((ov.active_users / ov.total_users) * 100) : 0;
  const activeHlPct = ov.total_highlights ? Math.round((ov.active_highlights / ov.total_highlights) * 100) : 0;
  const online24Pct = ov.total_users ? Math.round(((ov.active_24h || 0) / ov.total_users) * 100) : 0;

  return (
    <div>
      <style>{`
        @keyframes goyo-pulse { 0%,100% { opacity: 1; transform: scale(1); } 50% { opacity: .45; transform: scale(.82); } }
        .live-dot { width: 9px; height: 9px; border-radius: 50%; background: var(--success); display: inline-block; animation: goyo-pulse 1.6s ease-in-out infinite; box-shadow: 0 0 0 3px var(--success-tint); }
      `}</style>
      <div className="page-header" style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap' }}>
        <div>
          <h1>Dashboard</h1>
          <p>Live overview of the GoYo platform.</p>
        </div>
        <div style={{ display: 'flex', alignItems: 'center', gap: 8, padding: '8px 14px', borderRadius: 999, background: 'var(--success-tint)', color: 'var(--success)', fontWeight: 700, fontSize: 13 }}>
          <span className="live-dot" />
          {ov.online_now || 0} online now
        </div>
      </div>

      <div className="stat-grid">
        {data.stats.map((stat, i) => (
          <div key={stat.label} className="stat-card">
            <div className="stat-icon" style={{ color: COLORS[i], background: TINTS[i] }}>
              {ICONS[i]}
            </div>
            <div>
              <div className="stat-value">{stat.value}</div>
              <div className="stat-label">{stat.label}</div>
            </div>
          </div>
        ))}
      </div>

      <div style={{ display: 'grid', gridTemplateColumns: 'minmax(0, 2fr) minmax(260px, 1fr)', gap: 16 }} className="dash-cols">
        <div className="panel">
          <div className="panel-head">
            <h2>Recent Signups</h2>
            <button className="btn btn-ghost btn-sm" onClick={() => navigate('/users')}>View all</button>
          </div>
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>User</th>
                  <th>Status</th>
                  <th>Role</th>
                  <th>Joined</th>
                </tr>
              </thead>
              <tbody>
                {data.recentUsers.map(user => (
                  <tr key={user.id}>
                    <td>
                      <div className="cell-user">
                        <div className="avatar sm">{(user.user_name || '?').charAt(0).toUpperCase()}</div>
                        <div>
                          <span className="name">{user.user_name}</span>
                          <span className="email">{user.email}</span>
                        </div>
                      </div>
                    </td>
                    <td>
                      <span className={`badge ${
                        user.status === 'Active' ? 'badge-success' :
                        user.status === 'Suspended' ? 'badge-danger' : 'badge-warning'
                      }`}>
                        {user.status}
                      </span>
                    </td>
                    <td>{user.role}</td>
                    <td style={{ color: 'var(--muted)' }}>{user.joined}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>

        <div className="panel">
          <div className="panel-head"><h2>Platform Health</h2></div>
          <div className="panel-body">
            <div className="meter">
              <div className="meter-top">
                <span><span className="live-dot" style={{ marginRight: 6 }} />Online now</span>
                <span>{ov.online_now || 0} / {ov.total_users}</span>
              </div>
              <div className="meter-bar">
                <div className="meter-fill" style={{ width: `${ov.total_users ? Math.round(((ov.online_now || 0) / ov.total_users) * 100) : 0}%`, background: 'var(--success)' }} />
              </div>
            </div>
            <div className="meter">
              <div className="meter-top">
                <span>Active (24h)</span>
                <span>{ov.active_24h || 0} / {ov.total_users}</span>
              </div>
              <div className="meter-bar">
                <div className="meter-fill" style={{ width: `${online24Pct}%`, background: 'var(--accent-hover)' }} />
              </div>
            </div>
            <div className="meter">
              <div className="meter-top">
                <span>Active users</span>
                <span>{ov.active_users} / {ov.total_users}</span>
              </div>
              <div className="meter-bar">
                <div className="meter-fill" style={{ width: `${activeUserPct}%`, background: 'var(--success)' }} />
              </div>
            </div>
            <div className="meter">
              <div className="meter-top">
                <span>Live highlights</span>
                <span>{ov.active_highlights} / {ov.total_highlights}</span>
              </div>
              <div className="meter-bar">
                <div className="meter-fill" style={{ width: `${activeHlPct}%` }} />
              </div>
            </div>
            <div className="meter" style={{ marginBottom: 0 }}>
              <div className="meter-top">
                <span>Place categories</span>
                <span>{ov.total_categories}</span>
              </div>
              <div className="meter-bar">
                <div className="meter-fill" style={{ width: '100%', background: 'var(--warning)' }} />
              </div>
            </div>

            <div style={{ marginTop: 24, display: 'flex', flexDirection: 'column', gap: 8 }}>
              <button className="btn btn-ghost btn-sm" onClick={() => navigate('/locations')}>Manage locations</button>
              <button className="btn btn-ghost btn-sm" onClick={() => navigate('/content')}>Edit home content</button>
              <button className="btn btn-ghost btn-sm" onClick={() => navigate('/deletion-requests')}>Review deletions</button>
            </div>
          </div>
        </div>
      </div>
    </div>
  );
}
