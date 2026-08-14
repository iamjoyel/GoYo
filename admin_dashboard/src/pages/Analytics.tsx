import { useEffect, useState } from 'react';
import { Activity, Users, MapPin, Flag, Gauge, ShieldAlert, Clock } from 'lucide-react';
import { api } from '../api';
import type { Analytics as AnalyticsData, AuditEntry } from '../api';
import { DonutChart, BarList, AreaChart } from '../components/Charts';
import { CHART_COLORS } from '../components/chart-colors';

type Series = 'sessions_by_day' | 'dau_by_day' | 'visits_by_day';
const SERIES_LABEL: Record<Series, string> = {
  sessions_by_day: 'App opens (sessions)',
  dau_by_day: 'Daily active users',
  visits_by_day: 'Places completed',
};

function fmtUptime(s: number) {
  const d = Math.floor(s / 86400), h = Math.floor((s % 86400) / 3600), m = Math.floor((s % 3600) / 60);
  return d ? `${d}d ${h}h` : h ? `${h}h ${m}m` : `${m}m`;
}
function sevColor(sev: string) {
  return sev === 'critical' ? 'var(--danger)' : sev === 'warning' ? 'var(--warning)' : 'var(--muted)';
}
function timeAgo(iso: string) {
  const t = new Date(iso).getTime();
  if (isNaN(t)) return iso;
  const s = Math.floor((Date.now() - t) / 1000);
  if (s < 60) return `${s}s ago`;
  if (s < 3600) return `${Math.floor(s / 60)}m ago`;
  if (s < 86400) return `${Math.floor(s / 3600)}h ago`;
  return `${Math.floor(s / 86400)}d ago`;
}

export function Analytics() {
  const [data, setData] = useState<AnalyticsData | null>(null);
  const [audit, setAudit] = useState<AuditEntry[]>([]);
  const [error, setError] = useState('');
  const [series, setSeries] = useState<Series>('sessions_by_day');

  useEffect(() => {
    let active = true;
    const load = () => {
      api.getAnalytics().then(d => { if (active) { setData(d); setError(''); } })
        .catch(() => { if (active) setError('Could not load analytics. Is the backend running?'); });
      api.getAudit(60).then(a => { if (active) setAudit(a); }).catch(() => {});
    };
    load();
    const timer = setInterval(load, 20000); // keep the daily report live
    return () => { active = false; clearInterval(timer); };
  }, []);

  if (error) return <div className="panel"><div className="empty-state">{error}</div></div>;
  if (!data) return <div className="spinner" />;

  const k = data.kpis;
  const p = data.performance;
  const kpis = [
    { icon: <Activity size={20} />, label: 'Sessions today', value: k.sessions_today, color: CHART_COLORS[0] },
    { icon: <Users size={20} />, label: 'Active users today', value: k.dau_today, color: CHART_COLORS[1] },
    { icon: <MapPin size={20} />, label: 'Places completed today', value: k.visits_today, color: CHART_COLORS[5] },
    { icon: <Flag size={20} />, label: 'Issues reported', value: k.issues_total, color: CHART_COLORS[3] },
  ];

  return (
    <div>
      <div className="page-header">
        <div>
          <h1>Analytics &amp; Reports</h1>
          <p>Daily report from live app data — usage, engagement, performance and security. Auto-refreshes.</p>
        </div>
      </div>

      {/* KPI row */}
      <div className="stat-grid">
        {kpis.map(s => (
          <div key={s.label} className="stat-card">
            <div className="stat-icon" style={{ color: s.color, background: 'rgba(255,255,255,0.04)' }}>{s.icon}</div>
            <div><div className="stat-value">{s.value}</div><div className="stat-label">{s.label}</div></div>
          </div>
        ))}
      </div>

      {/* Activity trend (switchable series) */}
      <div className="panel" style={{ marginBottom: 16 }}>
        <div className="panel-head">
          <h2>Activity — last 14 days</h2>
          <div style={{ display: 'flex', gap: 6 }}>
            {(Object.keys(SERIES_LABEL) as Series[]).map(s => (
              <button key={s} onClick={() => setSeries(s)}
                className={`btn btn-sm ${series === s ? 'btn-primary' : 'btn-ghost'}`}>
                {SERIES_LABEL[s].split(' ')[0]}
              </button>
            ))}
          </div>
        </div>
        <div className="panel-body">
          <div style={{ fontSize: 12.5, color: 'var(--muted)', marginBottom: 4 }}>{SERIES_LABEL[series]}</div>
          <AreaChart data={data[series]} color={series === 'visits_by_day' ? CHART_COLORS[5] : series === 'dau_by_day' ? CHART_COLORS[1] : CHART_COLORS[0]} />
        </div>
      </div>

      {/* Breakdowns */}
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(300px, 1fr))', gap: 16, marginBottom: 16 }}>
        <div className="panel"><div className="panel-head"><h2>Users by role</h2></div><div className="panel-body"><DonutChart data={data.users_by_role} /></div></div>
        <div className="panel"><div className="panel-head"><h2>Users by status</h2></div><div className="panel-body"><DonutChart data={data.users_by_status} /></div></div>
        <div className="panel"><div className="panel-head"><h2>Places by category</h2></div><div className="panel-body"><DonutChart data={data.places_by_category} /></div></div>
        <div className="panel"><div className="panel-head"><h2>Places by review status</h2></div><div className="panel-body"><DonutChart data={data.places_by_status} /></div></div>
        <div className="panel"><div className="panel-head"><h2>Top devices</h2></div><div className="panel-body"><BarList data={data.devices} /></div></div>
        <div className="panel"><div className="panel-head"><h2>Connect activity</h2></div><div className="panel-body">
          <BarList data={[
            { label: 'Profiles', value: data.connect.profiles },
            { label: 'Matches', value: data.connect.matches },
            { label: 'Messages', value: data.connect.messages },
            { label: 'Reports', value: data.connect.reports },
          ]} color={CHART_COLORS[4]} />
        </div></div>
      </div>

      {/* Performance + Security */}
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(300px, 1fr))', gap: 16, marginBottom: 16 }}>
        <div className="panel">
          <div className="panel-head"><h2><Gauge size={16} style={{ verticalAlign: -2, marginRight: 6 }} />Performance (this server)</h2></div>
          <div className="panel-body">
            <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 12 }}>
              <Metric label="Requests served" value={p.requests.toLocaleString()} />
              <Metric label="Requests / min" value={String(p.requests_per_min)} />
              <Metric label="Avg latency" value={`${p.avg_latency_ms} ms`} />
              <Metric label="Error rate" value={`${p.error_rate}%`} tone={p.error_rate > 5 ? 'bad' : 'good'} />
              <Metric label="Errors total" value={String(p.errors)} />
              <Metric label="Uptime" value={fmtUptime(p.uptime_seconds)} icon={<Clock size={13} />} />
            </div>
          </div>
        </div>
        <div className="panel">
          <div className="panel-head"><h2><ShieldAlert size={16} style={{ verticalAlign: -2, marginRight: 6 }} />Security (last 24h)</h2></div>
          <div className="panel-body">
            <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 12 }}>
              <Metric label="Failed admin logins" value={String(data.security.admin_login_failed_24h)} tone={data.security.admin_login_failed_24h > 0 ? 'warn' : 'good'} />
              <Metric label="Blocked admin calls" value={String(data.security.auth_denied_24h)} tone={data.security.auth_denied_24h > 0 ? 'warn' : 'good'} />
              <Metric label="Critical events" value={String(data.security.critical_events_24h)} tone={data.security.critical_events_24h > 0 ? 'bad' : 'good'} />
              <Metric label="Open user reports" value={String(data.connect.reports)} />
            </div>
          </div>
        </div>
      </div>

      {/* App health on real devices — from the in-app diagnostics reporter.
          Release builds only; debug runs are excluded server-side. */}
      {data.client && (
        <div className="panel" style={{ marginBottom: 16 }}>
          <div className="panel-head">
            <h2><Gauge size={16} style={{ verticalAlign: -2, marginRight: 6 }} />App health on devices (last 7 days)</h2>
          </div>
          <div className="panel-body">
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit,minmax(150px,1fr))', gap: 12, marginBottom: 16 }}>
              <Metric label="Devices reporting" value={String(data.client.devices)} />
              <Metric label="Crash-free devices" value={String(data.client.crash_free_devices)}
                tone={data.client.crashes > 0 ? 'warn' : 'good'} />
              <Metric label="Crashes" value={String(data.client.crashes)}
                tone={data.client.crashes > 0 ? 'bad' : 'good'} />
              <Metric label="Avg cold start" value={`${data.client.avg_start_ms} ms`} />
              <Metric label="Avg API call" value={`${data.client.avg_api_ms} ms`} />
              <Metric label="API error rate" value={`${data.client.api_error_rate}%`}
                tone={data.client.api_error_rate > 5 ? 'bad' : 'good'} />
              {/* Sign-in failures are tracked apart from crashes: they are
                  usually a config problem on our side, not an app bug. */}
              <Metric label="Sign-in failures" value={String(data.client.signin_failures)}
                tone={data.client.signin_failures > 0 ? 'bad' : 'good'} />
            </div>
            {/* Its own block, not folded into crashes — a sign-in that cannot
                complete locks users out entirely and needs its own signal. */}
            {data.client.signin_failures > 0 && (
              <div style={{ marginBottom: 16, padding: 12, borderRadius: 8,
                            border: '1px solid var(--danger, #e5484d)' }}>
                <h3 style={{ fontSize: 13, margin: '0 0 4px' }}>
                  Sign-in failures — {data.client.signin_failures} on {data.client.signin_failed_devices} device(s)
                </h3>
                <p style={{ fontSize: 11.5, color: 'var(--muted)', margin: '0 0 8px' }}>
                  Usually a configuration problem, not an app bug.
                  UNREGISTERED_ON_API_CONSOLE means the release certificate
                  isn't registered as an Android OAuth client.
                </p>
                {data.client.top_signin_failures.map((c, i) => (
                  <div key={i} style={{ display: 'flex', justifyContent: 'space-between', fontSize: 13, padding: '3px 0' }}>
                    <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{c.name}</span>
                    <strong style={{ marginLeft: 8 }}>{c.count}</strong>
                  </div>
                ))}
              </div>
            )}

            <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 16 }}>
              <div>
                <h3 style={{ fontSize: 13, margin: '0 0 8px' }}>Top crashes</h3>
                {data.client.top_crashes.length === 0
                  ? <div style={{ color: 'var(--muted)', fontSize: 13 }}>No crashes reported.</div>
                  : data.client.top_crashes.map((c, i) => (
                    <div key={i} style={{ display: 'flex', justifyContent: 'space-between', fontSize: 13, padding: '4px 0' }}>
                      <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{c.name}</span>
                      <strong style={{ marginLeft: 8 }}>{c.count}</strong>
                    </div>
                  ))}
              </div>
              <div>
                <h3 style={{ fontSize: 13, margin: '0 0 8px' }}>Slowest API calls</h3>
                {data.client.slowest_calls.length === 0
                  ? <div style={{ color: 'var(--muted)', fontSize: 13 }}>No data yet.</div>
                  : data.client.slowest_calls.map((c, i) => (
                    <div key={i} style={{ display: 'flex', justifyContent: 'space-between', fontSize: 13, padding: '4px 0' }}>
                      <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{c.name}</span>
                      <strong style={{ marginLeft: 8 }}>{c.avg_ms} ms</strong>
                    </div>
                  ))}
              </div>
            </div>
          </div>
        </div>
      )}

      {/* Issues reported */}
      <div className="panel" style={{ marginBottom: 16 }}>
        <div className="panel-head"><h2>Issues reported by users</h2></div>
        <div className="table-wrap">
          {data.issues.length === 0
            ? <div className="empty-state" style={{ padding: 24 }}>No user reports.</div>
            : <table>
              <thead><tr><th>Source</th><th>Reporter</th><th>Reported</th><th>Reason</th><th>Status</th><th>When</th></tr></thead>
              <tbody>
                {data.issues.map((r, i) => (
                  <tr key={i}>
                    {/* Offline Nearby reports name a mesh node id, not an
                        account — the source column keeps that legible. */}
                    <td><span className="badge">{r.source ?? 'Connect'}</span></td>
                    <td style={{ color: 'var(--muted)' }}>{r.reporter}</td>
                    <td>{r.reported}</td>
                    <td>{r.reason}</td>
                    <td><span className="badge badge-warning">{r.status}</span></td>
                    <td style={{ color: 'var(--muted)' }}>{timeAgo(r.date)}</td>
                  </tr>
                ))}
              </tbody>
            </table>}
        </div>
      </div>

      {/* Audit log */}
      <div className="panel">
        <div className="panel-head"><h2>Audit log</h2></div>
        <div className="table-wrap">
          {audit.length === 0
            ? <div className="empty-state" style={{ padding: 24 }}>No audit events yet.</div>
            : <table>
              <thead><tr><th>Severity</th><th>Action</th><th>Actor</th><th>Target</th><th>When</th></tr></thead>
              <tbody>
                {audit.map(a => (
                  <tr key={a.id}>
                    <td><span style={{ display: 'inline-flex', alignItems: 'center', gap: 6, color: sevColor(a.severity), fontWeight: 700, fontSize: 12 }}>
                      <span style={{ width: 7, height: 7, borderRadius: '50%', background: sevColor(a.severity) }} />{a.severity}
                    </span></td>
                    <td style={{ fontFamily: 'monospace', fontSize: 12.5 }}>{a.action}</td>
                    <td style={{ color: 'var(--muted)' }}>{a.actor}</td>
                    <td>{a.target || '—'}{a.detail ? <span style={{ color: 'var(--muted)' }}> · {a.detail}</span> : null}</td>
                    <td style={{ color: 'var(--muted)' }}>{timeAgo(a.time)}</td>
                  </tr>
                ))}
              </tbody>
            </table>}
        </div>
      </div>
    </div>
  );
}

function Metric({ label, value, tone, icon }: { label: string; value: string; tone?: 'good' | 'bad' | 'warn'; icon?: React.ReactNode }) {
  const color = tone === 'bad' ? 'var(--danger)' : tone === 'warn' ? 'var(--warning)' : tone === 'good' ? 'var(--success)' : 'var(--text)';
  return (
    <div style={{ padding: '10px 12px', borderRadius: 12, background: 'rgba(255,255,255,0.03)' }}>
      <div style={{ fontSize: 18, fontWeight: 800, color, display: 'flex', alignItems: 'center', gap: 6 }}>{icon}{value}</div>
      <div style={{ fontSize: 11.5, color: 'var(--muted)', marginTop: 2 }}>{label}</div>
    </div>
  );
}
