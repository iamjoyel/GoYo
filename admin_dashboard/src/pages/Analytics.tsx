import { useEffect, useState } from 'react';
import { Search } from 'lucide-react';
import { api, errorMessage } from '../api';
import type { Analytics as AnalyticsData, AuditEntry, DayPoint } from '../api';
import { DonutChart, BarList, AreaChart, Sparkline } from '../components/Charts';
import { LoadError } from '../components/LoadError';
import { pollWhileVisible } from '../lib/poll';
import { serverTime } from '../lib/time';

type Series = 'sessions_by_day' | 'dau_by_day' | 'visits_by_day' | 'active_installs_by_day';
const SERIES_LABEL: Record<Series, string> = {
  sessions_by_day: 'App opens (sessions)',
  dau_by_day: 'Daily active users',
  visits_by_day: 'Places completed',
  active_installs_by_day: 'Active tester devices',
};
/**
 * The buttons used to show the label's first word. That was readable with
 * three series, but the fourth made it ambiguous: "Daily" (active users) and
 * "Active" (tester devices) are different things and neither word says which.
 */
const SERIES_TAB: Record<Series, string> = {
  sessions_by_day: 'Opens',
  dau_by_day: 'Users',
  visits_by_day: 'Places',
  active_installs_by_day: 'Devices',
};

function fmtUptime(s: number) {
  const d = Math.floor(s / 86400), h = Math.floor((s % 86400) / 3600), m = Math.floor((s % 3600) / 60);
  return d ? `${d}d ${h}h` : h ? `${h}h ${m}m` : `${m}m`;
}
function sevColor(sev: string) {
  return sev === 'critical' ? 'var(--danger)' : sev === 'warning' ? 'var(--warning)' : 'var(--muted)';
}
function timeAgo(iso: string) {
  const t = serverTime(iso).getTime();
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
  const [auditActions, setAuditActions] = useState<string[]>([]);
  const [auditQuery, setAuditQuery] = useState('');
  const [auditAction, setAuditAction] = useState('');
  const [error, setError] = useState('');
  // Both audit requests used to discard their failure, so an outage drew "No
  // audit events yet." and an empty action filter -- a failed request stated
  // as a fact about the log. Bumping `auditNonce` is what the retry button
  // does; the effect below already owns the request and its `active` guard.
  const [auditError, setAuditError] = useState('');
  const [actionsError, setActionsError] = useState(false);
  const [auditNonce, setAuditNonce] = useState(0);
  // Which filter the rows on screen actually answer. A failed load leaves the
  // previous result in place, and if the filter has moved on since, those rows
  // are not merely stale -- they are the answer to a different question, with
  // the new filter still showing in the controls above them.
  const [shownFor, setShownFor] = useState('');
  const [series, setSeries] = useState<Series>('sessions_by_day');

  useEffect(() => {
    let active = true;
    const load = () => {
      api.getAnalytics().then(d => { if (active) { setData(d); setError(''); } })
        .catch(() => { if (active) setError('Could not load analytics. Is the backend running?'); });
    };
    const stop = pollWhileVisible(load, 20000); // keep the daily report live
    return () => { active = false; stop(); };
  }, []);

  // The dropdown is built from the actions actually present in the log, so a
  // new _audit() call site appears here without anyone maintaining a list.
  useEffect(() => {
    let active = true;
    api.getAuditActions().then(
      a => { if (active) { setAuditActions(a); setActionsError(false); } },
      () => { if (active) setActionsError(true); },
    );
    return () => { active = false; };
  }, [auditNonce]);

  // The audit fetch is separate because it carries the filters, and the server
  // does the filtering — see api.getAudit. Typing waits for a pause before
  // asking; the poll then keeps the filtered view as live as the rest.
  useEffect(() => {
    let active = true;
    const load = () => {
      api.getAudit(60, { q: auditQuery, action: auditAction })
        .then(
          a => {
            if (!active) return;
            setAudit(a);
            setAuditError('');
            setShownFor(`${auditQuery}\u0000${auditAction}`);
          },
          // Remembered, not swallowed. The rows already on screen are left
          // alone, so one failed 20-second refresh does not blank a log that
          // did load -- it only stops the table claiming to be current.
          (err: unknown) => {
            if (active) setAuditError(errorMessage(err, 'Could not load the audit log'));
          },
        );
    };
    const debounce = setTimeout(load, auditQuery ? 300 : 0);
    const timer = setInterval(() => { if (!document.hidden) load(); }, 20000);
    return () => { active = false; clearTimeout(debounce); clearInterval(timer); };
  }, [auditQuery, auditAction, auditNonce]);

  if (error) return <div className="panel"><div className="empty-state">{error}</div></div>;
  if (!data) return <div className="spinner" />;

  const k = data.kpis;
  const p = data.performance;
  // Sessions today leads; the rest support it. Each carries its own 14-day
  // trend where one exists — issues have no series, so they get no line
  // rather than a flat one implying we measured a trend of nothing.
  const secondary: { label: string; value: number; trend?: DayPoint[] }[] = [
    { label: 'Active users today', value: k.dau_today, trend: data.dau_by_day },
    { label: 'Places completed', value: k.visits_today, trend: data.visits_by_day },
    // Guests included, unlike active users: counted by install, not account.
    { label: 'Active devices (7 days)', value: data.client?.active_installs_7d ?? 0,
      trend: data.active_installs_by_day },
    { label: 'Issues reported', value: k.issues_total },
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
      <div className="metric-row">
        <div className="metric metric-hero">
          <div className="metric-value">{k.sessions_today}</div>
          <div className="metric-label">Sessions today</div>
          <div className="metric-trend"><Sparkline data={data.sessions_by_day || []} /></div>
          <div className="metric-note">App opens, last 14 days</div>
        </div>
        {secondary.map(s => (
          <div key={s.label} className="metric">
            <div className="metric-value">{s.value}</div>
            <div className="metric-label">{s.label}</div>
            {s.trend && (
              <div className="metric-trend"><Sparkline data={s.trend} width={96} height={24} /></div>
            )}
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
                {SERIES_TAB[s]}
              </button>
            ))}
          </div>
        </div>
        <div className="panel-body">
          <div style={{ fontSize: 12.5, color: 'var(--muted)', marginBottom: 4 }}>
            {SERIES_LABEL[series]}
            {series === 'active_installs_by_day' &&
              ' — installs with crash reporting on, so a floor, not a total'}
          </div>
          {/* One colour for all three series — the label above already says
              which one is showing, so switching hue only added noise. */}
          <AreaChart data={data[series] || []} />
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
          ]} />
        </div></div>
      </div>

      {/* Performance + Security */}
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(300px, 1fr))', gap: 16, marginBottom: 16 }}>
        <div className="panel">
          <div className="panel-head"><h2>Performance (this server)</h2></div>
          <div className="panel-body">
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(120px, 1fr))', gap: 12 }}>
              <Metric label="Requests served" value={p.requests.toLocaleString()} />
              <Metric label="Requests / min" value={String(p.requests_per_min)} />
              <Metric label="Avg latency" value={`${p.avg_latency_ms} ms`} />
              <Metric label="Error rate" value={`${p.error_rate}%`} tone={p.error_rate > 5 ? 'bad' : 'good'} />
              <Metric label="Errors total" value={String(p.errors)} />
              <Metric label="Uptime" value={fmtUptime(p.uptime_seconds)} />
            </div>
          </div>
        </div>
        <div className="panel">
          <div className="panel-head"><h2>Security (last 24h)</h2></div>
          <div className="panel-body">
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(120px, 1fr))', gap: 12 }}>
              <Metric label="Failed admin logins" value={String(data.security.admin_login_failed_24h)} tone={data.security.admin_login_failed_24h > 0 ? 'warn' : 'good'} />
              <Metric label="Blocked admin calls" value={String(data.security.auth_denied_24h)} tone={data.security.auth_denied_24h > 0 ? 'warn' : 'good'} />
              <Metric label="Critical events" value={String(data.security.critical_events_24h)} tone={data.security.critical_events_24h > 0 ? 'bad' : 'good'} />
              {/* 24h like the three beside it. It used to read the lifetime
                  Connect total under an "Open" label, so it never went down. */}
              <Metric label="User reports (24h)" value={String(data.security.user_reports_24h ?? 0)} />
            </div>
          </div>
        </div>
      </div>

      {/* App health on real devices — from the in-app diagnostics reporter.
          Release builds only; debug runs are excluded server-side. */}
      {data.client && (
        <div className="panel" style={{ marginBottom: 16 }}>
          <div className="panel-head">
            <h2>App health on devices (last 7 days)</h2>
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

            <div className="pair-cols">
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
        <div className="table-wrap panel-scroll">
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
        <div className="panel-head" style={{ flexWrap: 'wrap', gap: 10 }}>
          <h2>Audit log</h2>
          <div style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
            <div className="input-icon-wrap" style={{ width: 210 }}>
              <Search size={15} />
              <input
                className="input"
                placeholder="Search actor or target…"
                value={auditQuery}
                onChange={e => setAuditQuery(e.target.value)}
              />
            </div>
            <select
              className="input"
              style={{ width: 190 }}
              value={auditAction}
              onChange={e => setAuditAction(e.target.value)}
            >
              {/* Says so when the list itself failed, rather than offering an
                  empty dropdown that reads as "nothing has been done here". */}
              <option value="">{actionsError ? 'All actions (list unavailable)' : 'All actions'}</option>
              {auditActions.map(a => <option key={a} value={a}>{a}</option>)}
            </select>
            {(auditQuery || auditAction) && (
              <button
                className="btn btn-ghost btn-sm"
                onClick={() => { setAuditQuery(''); setAuditAction(''); }}
              >
                Clear
              </button>
            )}
          </div>
        </div>
        {/* Stale rather than current, and said out loud: the poll keeps this
            table live, so silence during an outage would present the last
            rows that loaded as the latest ones there are. */}
        {auditError && audit.length > 0 && (
          <p style={{ margin: '0 16px 8px', fontSize: '0.78rem', color: 'var(--danger)' }}>
            {shownFor === `${auditQuery}\u0000${auditAction}`
              ? 'Could not refresh — these are the last rows that loaded.'
              : 'Could not load this filter — the rows below answer the previous one, not this.'}
          </p>
        )}
        <div className="table-wrap panel-scroll">
          {auditError && audit.length === 0
            ? <LoadError message={auditError} onRetry={() => setAuditNonce(n => n + 1)} />
            : audit.length === 0
            ? <div className="empty-state" style={{ padding: 24 }}>
                {/* An audit log must never let "nothing matched your filter"
                    read as "this person did nothing" -- and must not let a
                    request that failed read as either of them, which is what
                    it did before the error above this was kept. */}
                {auditQuery || auditAction
                  ? 'No audit events match this filter.'
                  : 'No audit events yet.'}
              </div>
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

/**
 * A small secondary figure. `tone` only ever colours a number that reports a
 * problem — "good" is deliberately not a colour, because a healthy reading is
 * the expected case and does not need to announce itself.
 */
function Metric({ label, value, tone }: { label: string; value: string; tone?: 'good' | 'bad' | 'warn' }) {
  const alert = tone === 'bad' ? ' metric-alert' : tone === 'warn' ? ' metric-warn' : '';
  return (
    <div style={{ padding: '2px 0' }}>
      <div className={`metric-value${alert}`} style={{ fontSize: '1.25rem' }}>{value}</div>
      <div className="metric-label" style={{ marginTop: 4 }}>{label}</div>
    </div>
  );
}
