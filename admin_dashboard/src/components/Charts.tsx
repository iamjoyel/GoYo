// Lightweight, dependency-free SVG charts for the analytics page. Themed via
// the dashboard's CSS variables; a categorical palette covers multi-series.

import { CHART_COLORS } from './chart-colors';

interface Slice { label: string; value: number }
interface Point { date: string; count: number }

/**
 * Project a series of daily buckets onto an SVG box. Shared by AreaChart and
 * Sparkline so the two can never drift apart in how they place a point.
 */
function project(data: Point[], w: number, h: number, pad: number) {
  const max = Math.max(1, ...data.map(d => d.count));
  const n = data.length;
  const x = (i: number) => pad + (i / Math.max(1, n - 1)) * (w - pad * 2);
  const y = (v: number) => h - pad - (v / max) * (h - pad * 2);
  const line = data
    .map((d, i) => `${i === 0 ? 'M' : 'L'} ${x(i).toFixed(1)} ${y(d.count).toFixed(1)}`)
    .join(' ');
  const total = data.reduce((s, d) => s + d.count, 0);
  return { x, y, max, n, line, total };
}

/**
 * A bare trend line for a metric tile — no axes, labels, gridlines or fill.
 * Monochrome by design: it inherits `currentColor`, so the tile decides the
 * colour rather than the chart introducing one.
 *
 * An all-zero window draws a dimmed flat baseline and no end marker. That is
 * a real measurement of nothing happening, and it must not be dressed up to
 * look like a trend.
 */
export function Sparkline({ data, width = 116, height = 30 }:
  { data: Point[]; width?: number; height?: number }) {
  if (!data?.length) return null;
  const pad = 3;
  const { x, y, line, total, n } = project(data, width, height, pad);
  const empty = total === 0;

  return (
    <svg
      viewBox={`0 0 ${width} ${height}`} width={width} height={height}
      style={{ display: 'block', overflow: 'visible' }}
      role="img" aria-label={`Trend over the last ${n} days`}
    >
      <path
        d={line} fill="none" stroke="currentColor" strokeWidth="1.5"
        strokeLinejoin="round" strokeLinecap="round" opacity={empty ? 0.25 : 0.75}
      />
      {!empty && (
        <circle cx={x(n - 1)} cy={y(data[n - 1].count)} r="2.4" fill="currentColor" />
      )}
    </svg>
  );
}

/** Donut/pie with a side legend. */
export function DonutChart({ data, size = 150 }: { data: Slice[]; size?: number }) {
  const total = data.reduce((s, d) => s + d.value, 0);
  const r = size / 2;
  const stroke = size * 0.26;
  const radius = r - stroke / 2;
  const circ = 2 * Math.PI * radius;
  // Each arc starts where the previous ones ended. Accumulating that with a
  // `let` inside the map mutated a render-scoped variable, which React can
  // re-run or bail out of at will — so the offsets are worked out here, once,
  // and the map below stays a pure transform.
  const arcs = data.reduce<{ len: number; offset: number }[]>((acc, d) => {
    const prev = acc[acc.length - 1];
    const len = total === 0 ? 0 : (d.value / total) * circ;
    acc.push({ len, offset: prev ? prev.offset + prev.len : 0 });
    return acc;
  }, []);

  if (total === 0) {
    return <div className="empty-state" style={{ padding: 24, fontSize: 13 }}>No data yet</div>;
  }

  return (
    <div style={{ display: 'flex', alignItems: 'center', gap: 16, flexWrap: 'wrap' }}>
      <svg width={size} height={size} viewBox={`0 0 ${size} ${size}`} style={{ flexShrink: 0 }}>
        <g transform={`rotate(-90 ${r} ${r})`}>
          {data.map((d, i) => (
            <circle
              key={d.label}
              cx={r} cy={r} r={radius}
              fill="none"
              stroke={CHART_COLORS[i % CHART_COLORS.length]}
              strokeWidth={stroke}
              strokeDasharray={`${arcs[i].len} ${circ - arcs[i].len}`}
              strokeDashoffset={-arcs[i].offset}
            />
          ))}
        </g>
        <text x={r} y={r - 4} textAnchor="middle" fontSize={size * 0.22} fontWeight={800} fill="var(--text)">{total}</text>
        <text x={r} y={r + 14} textAnchor="middle" fontSize={size * 0.09} fill="var(--muted)">total</text>
      </svg>
      <div style={{ display: 'flex', flexDirection: 'column', gap: 6, minWidth: 120 }}>
        {data.map((d, i) => (
          <div key={d.label} style={{ display: 'flex', alignItems: 'center', gap: 8, fontSize: 12.5 }}>
            <span style={{ width: 10, height: 10, borderRadius: 3, background: CHART_COLORS[i % CHART_COLORS.length], flexShrink: 0 }} />
            <span style={{ flex: 1, color: 'var(--text)' }}>{d.label}</span>
            <span style={{ color: 'var(--muted)', fontWeight: 700 }}>{d.value}</span>
          </div>
        ))}
      </div>
    </div>
  );
}

/** Horizontal bars, good for small labelled categories (devices, activity). */
export function BarList({ data, color = CHART_COLORS[1] }: { data: Slice[]; color?: string }) {
  const max = Math.max(1, ...data.map(d => d.value));
  if (!data.length) return <div className="empty-state" style={{ padding: 20, fontSize: 13 }}>No data yet</div>;
  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
      {/* The label track gives way before the bar does: a fixed 110px left
          barely a third of a phone screen for the bar itself. */}
      {data.map(d => (
        <div key={d.label} style={{ display: 'grid', gridTemplateColumns: 'minmax(64px, 110px) minmax(0, 1fr) 36px', alignItems: 'center', gap: 10, fontSize: 12.5 }}>
          <span style={{ color: 'var(--text)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }} title={d.label}>{d.label}</span>
          {/* --bg-elev is not a token in this stylesheet, so this always fell
              through to the literal. --surface-3 is the real raised surface. */}
          <span style={{ background: 'var(--surface-3)', borderRadius: 6, height: 10, overflow: 'hidden' }}>
            <span style={{ display: 'block', height: '100%', width: `${(d.value / max) * 100}%`, background: color, borderRadius: 6 }} />
          </span>
          <span style={{ color: 'var(--muted)', fontWeight: 700, textAlign: 'right' }}>{d.value}</span>
        </div>
      ))}
    </div>
  );
}

/** Area+line chart over a series of daily buckets. */
export function AreaChart({ data, color = CHART_COLORS[0], height = 160 }:
  { data: Point[]; color?: string; height?: number }) {
  const w = 560, h = height, pad = 24;
  const { x, y, max, n, line, total: totalOverWindow } = project(data, w, h, pad);
  const area = `${line} L ${x(n - 1).toFixed(1)} ${h - pad} L ${x(0).toFixed(1)} ${h - pad} Z`;
  const fmt = (s: string) => { const p = s.slice(5); return p.replace('-', '/'); };

  return (
    <div style={{ width: '100%', overflowX: 'auto' }}>
      <svg viewBox={`0 0 ${w} ${h}`} width="100%" style={{ minWidth: 420, display: 'block' }} preserveAspectRatio="xMidYMid meet">
        <defs>
          <linearGradient id="areaFill" x1="0" y1="0" x2="0" y2="1">
            <stop offset="0%" stopColor={color} stopOpacity="0.32" />
            <stop offset="100%" stopColor={color} stopOpacity="0" />
          </linearGradient>
        </defs>
        {[0.25, 0.5, 0.75].map(f => (
          <line key={f} x1={pad} x2={w - pad} y1={pad + f * (h - pad * 2)} y2={pad + f * (h - pad * 2)} stroke="var(--border, rgba(255,255,255,0.08))" strokeWidth="1" />
        ))}
        {totalOverWindow > 0 && <path d={area} fill="url(#areaFill)" />}
        {totalOverWindow > 0 && <path d={line} fill="none" stroke={color} strokeWidth="2.5" strokeLinejoin="round" strokeLinecap="round" />}
        {data.map((d, i) => d.count > 0 && (
          <circle key={i} cx={x(i)} cy={y(d.count)} r="3" fill={color} />
        ))}
        <text x={pad} y={h - 6} fontSize="10" fill="var(--muted)">{fmt(data[0]?.date || '')}</text>
        <text x={w - pad} y={h - 6} fontSize="10" fill="var(--muted)" textAnchor="end">{fmt(data[n - 1]?.date || '')}</text>
        <text x={w - pad} y={pad - 8} fontSize="11" fill="var(--muted)" textAnchor="end">peak {max}</text>
        {totalOverWindow === 0 && <text x={w / 2} y={h / 2} fontSize="13" fill="var(--muted)" textAnchor="middle">No activity in this window yet</text>}
      </svg>
    </div>
  );
}
