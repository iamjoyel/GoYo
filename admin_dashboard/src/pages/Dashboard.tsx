import { useEffect, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { api } from '../api';
import type { StatsResponse } from '../api';
import { Sparkline } from '../components/Charts';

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
  const onlinePct = ov.total_users ? Math.round(((ov.online_now || 0) / ov.total_users) * 100) : 0;

  return (
    <div>
      <div className="page-header">
        <div>
          <h1>Dashboard</h1>
          <p>Live overview of the GoYo platform.</p>
        </div>
      </div>

      {/* One number leads — who is here right now — and the rest support it.
          The first entry of the backend's stats array is that same figure, so
          the secondaries start at index 1. */}
      <div className="metric-row">
        <div className="metric metric-hero">
          <div className="metric-label">Online now</div>
          <div className="metric-value">{ov.online_now || 0}</div>
          <div className="metric-trend"><Sparkline data={data.active_by_day || []} /></div>
          <div className="metric-note">{ov.active_24h || 0} active in last 24h · 14-day trend</div>
        </div>
        {data.stats.slice(1).map(stat => (
          <div key={stat.label} className="metric">
            <div className="metric-label">{stat.label}</div>
            <div className="metric-value">{stat.value}</div>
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
                <span>Online now</span>
                <span>{ov.online_now || 0} / {ov.total_users}</span>
              </div>
              <div className="meter-bar">
                <div className="meter-fill" style={{ width: `${onlinePct}%` }} />
              </div>
            </div>
            <div className="meter">
              <div className="meter-top">
                <span>Active (24h)</span>
                <span>{ov.active_24h || 0} / {ov.total_users}</span>
              </div>
              <div className="meter-bar">
                <div className="meter-fill" style={{ width: `${online24Pct}%` }} />
              </div>
            </div>
            <div className="meter">
              <div className="meter-top">
                <span>Active users</span>
                <span>{ov.active_users} / {ov.total_users}</span>
              </div>
              <div className="meter-bar">
                <div className="meter-fill" style={{ width: `${activeUserPct}%` }} />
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
                <div className="meter-fill" style={{ width: '100%' }} />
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
