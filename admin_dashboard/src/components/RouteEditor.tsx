import { Suspense, lazy, useMemo, useRef, useState } from 'react';
import type { ChangeEvent } from 'react';
import axios from 'axios';
import { Upload } from 'lucide-react';
import { api, errorMessage } from '../api';
import type { HikingRoute, RouteSource, RouteSummary, RouteTerrain, TrailPoint, Trailhead } from '../api';
import { formatDistance, formatDuration, parseGpx, parsePasted } from '../lib/trailPoints';
import { Modal } from './Modal';
import { useToast } from './toast-context';
import type { RouteMapProps } from './RouteMap';

// Lazy so Leaflet (and its CSS) is fetched when a route editor opens, not
// with the dashboard. The type import above is erased and pulls nothing in.
const RouteMap = lazy(() => import('./RouteMap'));

type LatLon = RouteMapProps['path'][number];

// The backend refuses more than this many points per request; checking here
// gives the admin a sentence instead of a refusal, and saves uploading
// megabytes the server would only throw away.
const MAX_POINTS = 20000;

const TABS = [
  { id: 'osm', label: 'OpenStreetMap' },
  { id: 'gpx', label: 'GPX' },
  { id: 'paste', label: 'Paste' },
  { id: 'draw', label: 'Draw' },
] as const;
type Tab = (typeof TABS)[number]['id'];

const TERRAINS: { value: RouteTerrain; label: string }[] = [
  { value: 'normal', label: 'Normal' },
  { value: 'rough', label: 'Rough' },
  { value: 'very_rough', label: 'Very rough' },
];

/** The points behind the preview on screen, and where they came from. */
interface PathInput {
  source: RouteSource;
  points: TrailPoint[];
}

/**
 * The server's own words for a refused route.
 *
 * FastAPI answers a validation failure with `detail` as a list of
 * `{loc, msg}`, which the shared `errorMessage` cannot read, so a bad point
 * used to reach the admin as "Request failed with status code 422".
 */
function readableError(err: unknown, fallback: string): string {
  if (axios.isAxiosError(err) && err.response?.status === 422) {
    const detail: unknown = err.response.data?.detail;
    if (Array.isArray(detail)) {
      const lines = detail.slice(0, 3).map((d: { loc?: unknown[]; msg?: unknown }) => {
        const loc = (d.loc ?? []).filter(part => part !== 'body');
        // ['points', 1, 0] is the second point's latitude: name the point
        // the way the admin counts, from 1.
        const where = loc[0] === 'points' && typeof loc[1] === 'number' ? `point ${loc[1] + 1}` : loc.join(' ');
        const msg = String(d.msg ?? '').replace(/^Value error, /, '');
        return where ? `${where}: ${msg}` : msg;
      });
      if (lines.length) return `The server refused this route. ${lines.join('; ')}`;
    }
  }
  return errorMessage(err, fallback);
}

const toLatLon = (points: TrailPoint[]): LatLon[] => points.map(([lat, lon]) => [lat, lon]);

interface RouteEditorProps {
  trailhead: Trailhead;
  /** The spot's own coordinates, for its marker. Never edited here. */
  spot: { latitude: number; longitude: number };
  /** The route being edited, or null to add one. */
  route: HikingRoute | null;
  onClose: () => void;
  onSaved: (route: HikingRoute) => void;
}

/**
 * Adds or edits one hiking route on a trailhead.
 *
 * Nothing is stored until Save: every tab only previews, and Save sends
 * exactly the points behind the preview on screen, never a re-read of the
 * paste box or the drawing, which may have changed since.
 */
export function RouteEditor({ trailhead, spot, route, onClose, onSaved }: RouteEditorProps) {
  const toast = useToast();
  const [tab, setTab] = useState<Tab>('osm');
  const [name, setName] = useState(route?.name ?? '');
  const [terrain, setTerrain] = useState<RouteTerrain>(route?.terrain ?? 'normal');
  // An existing route starts from its saved path and stats, so it can be
  // renamed or re-timed without being re-imported.
  const [input, setInput] = useState<PathInput | null>(
    route ? { source: route.source, points: route.path } : null,
  );
  const [preview, setPreview] = useState<RouteSummary | null>(
    route
      ? {
          path: route.path,
          distance_m: route.distance_m,
          elevation_gain_m: route.elevation_gain_m,
          duration_min: route.duration_min,
          terrain: route.terrain,
          elevation_source: null,
        }
      : null,
  );
  /**
   * Whether Save sends points. Only a new path, or heights found for a route
   * that had none: a rename or a terrain change must not resend the saved
   * (already simplified) path, because the backend would measure it again
   * and the distance would drift on every edit. Terrain alone is re-timed
   * from the stored distance and climb.
   */
  const [sendPoints, setSendPoints] = useState(route === null);
  const [busy, setBusy] = useState(false);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const [osmReason, setOsmReason] = useState('');
  const [pasteText, setPasteText] = useState('');
  const [draft, setDraft] = useState<TrailPoint[]>([]);
  // Bumped by every preview, so a slow answer (say, for the terrain picked
  // before the last one) cannot replace a newer one.
  const previewSeq = useRef(0);

  const previewPath = useMemo(() => toLatLon(preview?.path ?? []), [preview]);
  const draftPath = useMemo(() => toLatLon(draft), [draft]);

  const runPreview = (next: PathInput, withTerrain: RouteTerrain, opts: { fresh?: boolean; retry?: boolean } = {}) => {
    const seq = ++previewSeq.current;
    setBusy(true);
    setError('');
    setOsmReason('');
    api.previewRoute({ points: next.points, terrain: withTerrain })
      .then(res => {
        if (seq !== previewSeq.current) return;
        setInput(next);
        setPreview(res);
        // A retry that still found no heights must not resend the path: the
        // save would then store "unknown" over a climb the server has.
        if (opts.fresh || (opts.retry && Number.isFinite(res.elevation_gain_m))) setSendPoints(true);
      })
      .catch(err => {
        if (seq !== previewSeq.current) return;
        setError(readableError(err, 'Could not preview this route'));
      })
      .finally(() => { if (seq === previewSeq.current) setBusy(false); });
  };

  const previewNew = (source: RouteSource, points: TrailPoint[]) => {
    if (!(points.length <= MAX_POINTS)) {
      setError(
        `This route has ${points.length.toLocaleString('en-GB')} points, and a route can take at most ` +
        '20,000. Export a shorter or simplified track and try again.',
      );
      return;
    }
    runPreview({ source, points }, terrain, { fresh: true });
  };

  const findOsm = () => {
    const seq = ++previewSeq.current;
    setBusy(true);
    setError('');
    setOsmReason('');
    api.previewOsmRoute(trailhead.id)
      .then(res => {
        if (seq !== previewSeq.current) return;
        // A named reason is not a failure to hide: it is why no path was
        // guessed, and the admin's cue to use another tab.
        if ('reason' in res) { setOsmReason(res.reason); return; }
        // The full path the preview measured; `path` is the simplified line
        // for drawing, and saving it would store a shorter distance.
        setInput({ source: 'osm', points: res.points ?? res.path });
        setPreview(res);
        // The roughness comes from the mapped paths' own tags.
        setTerrain(res.terrain);
        setSendPoints(true);
      })
      .catch(err => {
        if (seq !== previewSeq.current) return;
        setError(readableError(err, 'Could not reach OpenStreetMap'));
      })
      .finally(() => { if (seq === previewSeq.current) setBusy(false); });
  };

  const onGpx = async (e: ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    // Cleared so choosing the same file again (after fixing it) still fires.
    e.target.value = '';
    if (!file) return;
    let points: TrailPoint[];
    try {
      points = parseGpx(await file.text());
    } catch (err) {
      setError(errorMessage(err, 'This GPX file could not be read.'));
      return;
    }
    previewNew('gpx', points);
  };

  const onPaste = () => {
    let points: TrailPoint[];
    try {
      points = parsePasted(pasteText);
    } catch (err) {
      setError(errorMessage(err, 'These coordinates could not be read.'));
      return;
    }
    previewNew('pasted', points);
  };

  const changeTerrain = (next: RouteTerrain) => {
    setTerrain(next);
    if (input) runPreview(input, next);
  };

  const save = () => {
    if (!input || !preview) return;
    const trimmed = name.trim();
    setSaving(true);
    setError('');
    const req = route
      // A new path carries its source with it: a GPX laid over an OSM import
      // is a GPX route now, and the list says where each line came from.
      ? api.updateRoute(route.id, { name: trimmed, terrain, ...(sendPoints ? { points: input.points, source: input.source } : {}) })
      : api.createRoute(trailhead.id, { name: trimmed, source: input.source, terrain, points: input.points, is_primary: false });
    req
      .then(saved => {
        toast.success(route ? 'Route updated' : 'Route added');
        onSaved(saved);
      })
      .catch(err => setError(readableError(err, 'Could not save the route')))
      .finally(() => setSaving(false));
  };

  const gain = preview?.elevation_gain_m;
  const minutes = preview?.duration_min;
  const hasGain = gain != null && Number.isFinite(gain);
  const canSave = !!input && !!preview && name.trim() !== '' && !busy && !saving;

  const hint = { fontSize: '0.78rem', color: 'var(--muted)', display: 'block', marginBottom: 10 } as const;

  return (
    <Modal
      isOpen
      onClose={onClose}
      width={760}
      title={route ? `Edit route from ${trailhead.name}` : `Add a route from ${trailhead.name}`}
      footer={
        <>
          <button className="btn btn-ghost" onClick={onClose}>Cancel</button>
          <button className="btn btn-primary" onClick={save} disabled={!canSave}>
            {saving ? 'Saving…' : 'Save route'}
          </button>
        </>
      }
    >
      <div className="field">
        <label htmlFor="route-name">Route name</label>
        <input id="route-name" className="input" maxLength={120} value={name}
          onChange={e => setName(e.target.value)} placeholder="e.g. Ridge path" />
      </div>

      <div className="field">
        <label>{route ? 'Replace the path (optional)' : 'Path'}</label>
        <div className="seg" style={{ marginBottom: 12 }}>
          {TABS.map(t => (
            <button key={t.id} type="button" className={tab === t.id ? 'active' : ''} onClick={() => setTab(t.id)}>
              {t.label}
            </button>
          ))}
        </div>

        {tab === 'osm' && (
          <div>
            <span style={hint}>
              Follows mapped footpaths from the trailhead to the spot. Check the line on the map before saving.
            </span>
            <button className="btn btn-ghost" onClick={findOsm} disabled={busy}>Find a path on OpenStreetMap</button>
            {osmReason && (
              <div style={{ marginTop: 10, padding: '10px 12px', background: 'var(--warning-tint)', borderRadius: 'var(--radius-sm)', fontSize: '0.82rem' }}>
                <span>{osmReason}</span>
              </div>
            )}
          </div>
        )}

        {tab === 'gpx' && (
          <div>
            <span style={hint}>
              Read here in the browser; only the points are sent. Heights in the file are used when every point has one.
            </span>
            <label className="file-drop">
              <Upload size={15} style={{ verticalAlign: '-2px', marginRight: 6 }} />
              Choose a GPX file
              <input type="file" accept=".gpx,application/gpx+xml,application/xml,text/xml" onChange={onGpx} />
            </label>
          </div>
        )}

        {tab === 'paste' && (
          <div>
            <label htmlFor="route-paste" style={hint}>
              Coordinates: one "latitude, longitude" per line, or a GeoJSON LineString.
            </label>
            <textarea id="route-paste" className="input" rows={5} value={pasteText}
              onChange={e => setPasteText(e.target.value)} placeholder={'55.9486, -3.1999\n55.9490, -3.1950'} />
            <button className="btn btn-ghost" style={{ marginTop: 8 }} onClick={onPaste} disabled={busy || !pasteText.trim()}>
              Preview pasted route
            </button>
          </div>
        )}

        {tab === 'draw' && (
          <div style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
            <span style={{ ...hint, marginBottom: 0, flexBasis: '100%' }}>
              Click the map to add points, from the trailhead to the spot.
            </span>
            <span style={{ fontSize: '0.8rem', color: 'var(--muted)' }}>
              {draft.length} point{draft.length === 1 ? '' : 's'}
            </span>
            <button className="btn btn-ghost btn-sm" onClick={() => setDraft(d => d.slice(0, -1))} disabled={draft.length === 0}>Undo</button>
            <button className="btn btn-ghost btn-sm" onClick={() => setDraft([])} disabled={draft.length === 0}>Clear</button>
            <button className="btn btn-ghost btn-sm" style={{ marginLeft: 'auto' }} onClick={() => previewNew('drawn', draft)}
              disabled={busy || draft.length < 2}>
              Preview drawn route
            </button>
          </div>
        )}
      </div>

      <Suspense fallback={<div className="spinner" />}>
        <RouteMap
          trailhead={[trailhead.latitude, trailhead.longitude]}
          spot={[spot.latitude, spot.longitude]}
          path={previewPath}
          draft={tab === 'draw' ? draftPath : undefined}
          onMapClick={tab === 'draw' ? (lat, lon) => setDraft(d => [...d, [lat, lon, null]]) : undefined}
        />
      </Suspense>

      {error && (
        <div role="alert" style={{ marginTop: 12, padding: '10px 12px', background: 'var(--danger-tint)', borderRadius: 'var(--radius-sm)', fontSize: '0.82rem', color: 'var(--text)' }}>
          {error}
        </div>
      )}

      <div style={{ display: 'flex', gap: 16, alignItems: 'center', flexWrap: 'wrap', marginTop: 12, fontSize: '0.86rem' }}>
        {busy ? (
          <span style={{ color: 'var(--muted)' }}>Working out the route…</span>
        ) : preview ? (
          <>
            <span style={{ fontWeight: 600 }}>{formatDistance(preview.distance_m)}</span>
            {/* Unknown is said as unknown: a missing climb is not a flat walk,
                and no stat here ever reads 0 for "we could not tell". */}
            <span>{hasGain ? `+${Math.round(gain)} m climb` : 'climb unknown'}</span>
            <span>
              {minutes != null && Number.isFinite(minutes) ? formatDuration(minutes) : 'time unknown — no elevation data'}
            </span>
            {hasGain ? (
              preview.elevation_source === 'gpx' ? <span style={{ color: 'var(--muted)' }}>Elevation from GPX</span>
                : preview.elevation_source === 'dem' ? <span style={{ color: 'var(--muted)' }}>Elevation from terrain data</span>
                : null
            ) : (
              <>
                <span style={{ color: 'var(--warning)' }}>Elevation unavailable</span>
                <button className="btn btn-ghost btn-sm" onClick={() => input && runPreview(input, terrain, { retry: true })}>
                  Retry elevation
                </button>
              </>
            )}
          </>
        ) : (
          <span style={{ color: 'var(--muted)' }}>No path yet. Pick one of the ways above to preview it.</span>
        )}
        <label style={{ display: 'flex', alignItems: 'center', gap: 8, marginLeft: 'auto', fontSize: '0.8rem', color: 'var(--muted)' }}>
          Terrain
          <select className="input" style={{ width: 'auto' }} value={terrain}
            onChange={e => changeTerrain(e.target.value as RouteTerrain)}>
            {TERRAINS.map(t => <option key={t.value} value={t.value}>{t.label}</option>)}
          </select>
        </label>
      </div>
    </Modal>
  );
}
