import { useEffect, useState } from 'react';
import { Users as UsersIcon, UserX, MapPin, Plane } from 'lucide-react';
import { useNavigate } from 'react-router-dom';
import { api } from '../api';
import type { StatsResponse } from '../api';

const ICONS = [<UsersIcon size={20} />, <UserX size={20} />, <MapPin size={20} />, <Plane size={20} />];
const COLORS = ['var(--accent-hover)', 'var(--danger)', 'var(--success)', 'var(--warning)'];
const TINTS = ['var(--accent-tint)', 'var(--danger-tint)', 'var(--success-tint)', 'var(--warning-tint)'];

export function Dashboard() {
  const [data, setData] = useState<StatsResponse | null>(null);
  const [error, setError] = useState('');
  const navigate = useNavigate();

  useEffect(() => {
    api.getStats()
      .then(setData)
      .catch(() => setError('Could not load dashboard data. Is the backend running?'));
  }, []);

  if (error) return <div className="panel"><div className="empty-state">{error}</div></div>;
  if (!data) return <div className="spinner" />;

  const ov = data.overview || {};
  const activeUserPct = ov.total_users ? Math.round((ov.active_users / ov.total_users) * 100) : 0;
  const activeHlPct = ov.total_highlights ? Math.round((ov.active_highlights / ov.total_highlights) * 100) : 0;

  return (
    <div>
      <div className="page-header">
        <div>
          <h1>Dashboard</h1>
          <p>Live overview of the GoYo platform.</p>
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
