import { useEffect, useId, useRef, useState } from 'react';
import { Edit2, Plus, Star, Trash2 } from 'lucide-react';
import { api, errorMessage } from '../api';
import type { HikingRoute, Trailhead } from '../api';
import { distanceM, formatDistance, formatDuration } from '../lib/trailPoints';
import { ConfirmDialog } from './ConfirmDialog';
import { LoadError } from './LoadError';
import { RouteEditor } from './RouteEditor';
import { useToast } from './toast-context';

interface TrailheadForm {
  id?: number;
  name: string;
  description: string;
  latitude: string;
  longitude: string;
}

const EMPTY_FORM: TrailheadForm = { name: '', description: '', latitude: '', longitude: '' };

// Number('') is 0, which would quietly put a blank coordinate on the equator.
const toNumber = (raw: string) => (raw.trim() === '' ? NaN : Number(raw));

/** "+120 m climb", or "climb unknown" when no heights were found: never "+0 m". */
const climbLabel = (gain: number | null) =>
  gain != null && Number.isFinite(gain) ? `+${Math.round(gain)} m climb` : 'climb unknown';

const timeLabel = (min: number | null) =>
  min != null && Number.isFinite(min) ? formatDuration(min) : 'time unknown — no elevation data';

// A route is stored as the path it was drawn on, so moving its trailhead (or
// the spot) afterwards leaves a line that starts or ends somewhere else, with
// a distance and time measured for that other walk. Re-summarising cannot fix
// it: the path itself is wrong. So the panel says so, and the admin replaces
// the path. 75 m clears GPS-logged GPX ends and an OSM import's snap to the
// nearest mapped path.
const DRIFT_M = 75;

const driftNotes = (r: HikingRoute, th: Trailhead, spot: { latitude: number; longitude: number }) => {
  const first = r.path[0];
  const last = r.path[r.path.length - 1];
  if (!first || !last) return [];
  const notes: string[] = [];
  const start = distanceM([first[0], first[1]], [th.latitude, th.longitude]);
  const end = distanceM([last[0], last[1]], [spot.latitude, spot.longitude]);
  if (start > DRIFT_M) notes.push(`Starts ${formatDistance(start)} from this trailhead`);
  if (end > DRIFT_M) notes.push(`Ends ${formatDistance(end)} from the spot`);
  return notes;
};

type DeleteTarget ={ kind: 'trailhead'; trailhead: Trailhead } | { kind: 'route'; route: HikingRoute };

const box = {
  padding: '10px 12px',
  background: 'var(--surface-3)',
  borderRadius: 'var(--radius-sm)',
  marginBottom: 8,
} as const;
const muted = { fontSize: '0.75rem', color: 'var(--muted)' } as const;

/**
 * A spot's trailheads (where walkers start) and the hiking routes from each.
 *
 * Every change here goes to the trailhead and route endpoints, which never
 * touch the place's own coordinates: check-in stays at the spot, and `spot`
 * is passed down only to draw its marker.
 */
export function TrailheadsPanel({ placeId, spot }: { placeId: number; spot: { latitude: number; longitude: number } }) {
  const toast = useToast();
  const ids = useId();
  // Each list remembers which place it belongs to, so a list for the place
  // shown before can never be drawn (or edited) under this one.
  const [loaded, setLoaded] = useState<{ placeId: number; list: Trailhead[] } | null>(null);
  const [failed, setFailed] = useState<{ placeId: number; message: string } | null>(null);
  const [attempt, setAttempt] = useState(0);
  /**
   * Which trailheads request may write. The weekly-hours editor's guard:
   * open place A, then B before A answers, and A's late answer must not land
   * in B's panel, where the next edit would act on A's trailheads.
   */
  const loadSeq = useRef(0);

  const [form, setForm] = useState<TrailheadForm | null>(null);
  const [formError, setFormError] = useState('');
  const [savingForm, setSavingForm] = useState(false);
  const [deleteTarget, setDeleteTarget] = useState<DeleteTarget | null>(null);
  const [editor, setEditor] = useState<{ trailhead: Trailhead; route: HikingRoute | null } | null>(null);

  useEffect(() => {
    const seq = ++loadSeq.current;
    api.getTrailheads(placeId).then(
      list => {
        if (seq !== loadSeq.current) return;
        setLoaded({ placeId, list });
        setFailed(null);
      },
      (err: unknown) => {
        if (seq !== loadSeq.current) return;
        // Held, not toasted: an empty panel after a failed load would read
        // as "no trailheads" and invite adding them all again.
        setFailed({ placeId, message: errorMessage(err, 'Could not load the trailheads') });
      },
    );
  }, [placeId, attempt]);

  const reload = () => setAttempt(a => a + 1);
  const list = loaded?.placeId === placeId ? loaded.list : null;
  const loadError = failed?.placeId === placeId ? failed.message : '';

  const saveForm = () => {
    if (!form) return;
    const name = form.name.trim();
    const latitude = toNumber(form.latitude);
    const longitude = toNumber(form.longitude);
    // Written as "inside the range", because NaN fails every comparison and
    // would sail through an "outside the range" check.
    if (!name) { setFormError('Give the trailhead a name.'); return; }
    if (!(Number.isFinite(latitude) && latitude >= -90 && latitude <= 90)) {
      setFormError('Latitude must be a number from -90 to 90.');
      return;
    }
    if (!(Number.isFinite(longitude) && longitude >= -180 && longitude <= 180)) {
      setFormError('Longitude must be a number from -180 to 180.');
      return;
    }
    const description = form.description.trim() || null;
    setFormError('');
    setSavingForm(true);
    const req = form.id
      ? api.updateTrailhead(form.id, { name, description, latitude, longitude })
      // The backend recommends a spot's first trailhead by itself.
      : api.createTrailhead(placeId, { name, description, latitude, longitude, is_recommended: false });
    req
      .then(() => {
        toast.success(form.id ? 'Trailhead updated' : 'Trailhead added');
        setForm(null);
        reload();
      })
      .catch(err => setFormError(errorMessage(err, 'Could not save the trailhead')))
      .finally(() => setSavingForm(false));
  };

  const recommend = (th: Trailhead) => {
    api.updateTrailhead(th.id, { is_recommended: true })
      .then(() => reload())
      .catch(err => toast.error(errorMessage(err, 'Could not recommend the trailhead')));
  };

  const makePrimary = (route: HikingRoute) => {
    api.updateRoute(route.id, { is_primary: true })
      .then(() => reload())
      .catch(err => toast.error(errorMessage(err, 'Could not change the main route')));
  };

  const confirmDelete = () => {
    const target = deleteTarget;
    if (!target) return;
    setDeleteTarget(null);
    const req = target.kind === 'trailhead' ? api.deleteTrailhead(target.trailhead.id) : api.deleteRoute(target.route.id);
    req
      .then(() => {
        toast.success(target.kind === 'trailhead' ? 'Trailhead deleted' : 'Route deleted');
        reload();
      })
      .catch(err => toast.error(errorMessage(err, 'Could not delete')));
  };

  const deleteMessage = (() => {
    if (!deleteTarget) return '';
    if (deleteTarget.kind === 'route') return `Delete the route "${deleteTarget.route.name}"? This cannot be undone.`;
    const n = deleteTarget.trailhead.routes.length;
    const routes = n === 0 ? 'It has no routes.' : `Its ${n} route${n === 1 ? '' : 's'} will be deleted with it.`;
    return `Delete the trailhead "${deleteTarget.trailhead.name}"? ${routes} This cannot be undone.`;
  })();

  const field = (key: keyof Omit<TrailheadForm, 'id'>, label: string, ariaLabel: string, extra: object = {}) => (
    <div style={{ flex: 1, minWidth: 0 }}>
      <label htmlFor={`${ids}-${key}`} style={{ ...muted, display: 'block', marginBottom: 4 }}>{label}</label>
      <input id={`${ids}-${key}`} aria-label={ariaLabel} className="input" value={form?.[key] ?? ''}
        onChange={e => setForm(f => (f ? { ...f, [key]: e.target.value } : f))} {...extra} />
    </div>
  );

  const renderForm = () => form && (
    <div style={{ ...box, border: '1px solid var(--border-strong)' }}>
      <div style={{ marginBottom: 8 }}>{field('name', 'Name', 'Trailhead name', { maxLength: 120, placeholder: 'e.g. North car park' })}</div>
      <div style={{ marginBottom: 8 }}>
        <label htmlFor={`${ids}-description`} style={{ ...muted, display: 'block', marginBottom: 4 }}>Description (optional)</label>
        <textarea id={`${ids}-description`} className="input" rows={2} maxLength={600} value={form.description}
          onChange={e => setForm(f => (f ? { ...f, description: e.target.value } : f))}
          placeholder="Parking, facilities, how to find the start" />
      </div>
      <div style={{ display: 'flex', gap: 8, marginBottom: 8 }}>
        {field('latitude', 'Latitude', 'Trailhead latitude', { type: 'number', step: '0.0000001', placeholder: '55.9444321' })}
        {field('longitude', 'Longitude', 'Trailhead longitude', { type: 'number', step: '0.0000001', placeholder: '-3.1883749' })}
      </div>
      {formError && <div role="alert" style={{ fontSize: '0.8rem', color: 'var(--danger)', marginBottom: 8 }}>{formError}</div>}
      <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
        <button className="btn btn-ghost btn-sm" onClick={() => { setForm(null); setFormError(''); }}>Cancel</button>
        <button className="btn btn-ghost btn-sm" onClick={saveForm} disabled={savingForm}>
          {savingForm ? 'Saving…' : 'Save trailhead'}
        </button>
      </div>
    </div>
  );

  const renderRoute = (th: Trailhead) => (r: HikingRoute) => {
    const notes = driftNotes(r, th, spot);
    return (
    <div key={r.id}>
    <div data-route style={{ display: 'flex', alignItems: 'center', gap: 8, padding: '4px 0', fontSize: '0.8rem' }}>
      <button
        className="icon-btn"
        aria-label={r.is_primary ? `${r.name} is the main route` : `Make ${r.name} the main route`}
        aria-pressed={r.is_primary}
        onClick={() => { if (!r.is_primary) makePrimary(r); }}
      >
        <Star size={14} fill={r.is_primary ? 'currentColor' : 'none'} style={{ color: r.is_primary ? 'var(--warning)' : 'var(--faint)' }} />
      </button>
      <span style={{ fontWeight: 600 }}>{r.name}</span>
      <span style={{ color: 'var(--muted)' }}>
        {formatDistance(r.distance_m)} · {climbLabel(r.elevation_gain_m)} · {timeLabel(r.duration_min)}
      </span>
      <span style={{ marginLeft: 'auto', display: 'flex', gap: 4 }}>
        <button className="icon-btn" aria-label={`Edit route ${r.name}`}
          onClick={() => { const th = list?.find(t => t.id === r.trailhead_id); if (th) setEditor({ trailhead: th, route: r }); }}>
          <Edit2 size={14} />
        </button>
        <button className="icon-btn danger" aria-label={`Delete route ${r.name}`}
          onClick={() => setDeleteTarget({ kind: 'route', route: r })}>
          <Trash2 size={14} />
        </button>
      </span>
    </div>
    {notes.length > 0 && (
      <div style={{ ...muted, color: 'var(--warning)', margin: '0 0 4px 30px' }}>
        {notes.join(' · ')}. Edit the route and replace its path.
      </div>
    )}
    </div>
    );
  };

  return (
    <div className="field">
      <h4 style={{ fontSize: '0.8rem', fontWeight: 600, color: 'var(--muted)', marginBottom: 6 }}>Trailheads</h4>
      <span style={{ ...muted, display: 'block', marginBottom: 10 }}>
        Where walkers start, and the routes from there to the spot. The recommended trailhead is shown first.
      </span>
      {loadError ? (
        // Nothing to add or edit while the real list is unknown.
        <LoadError message={loadError} onRetry={() => { setFailed(null); reload(); }} />
      ) : list === null ? (
        <div className="spinner" />
      ) : (
        <>
          {list.length === 0 && !form && (
            <div style={{ ...box, ...muted }}>No trailheads yet. Add the car park or gate where walkers start.</div>
          )}
          {list.map(th => (form?.id === th.id ? <div key={th.id}>{renderForm()}</div> : (
            <div key={th.id} data-trailhead style={box}>
              <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                <input type="radio" name={`${ids}-recommended`} checked={th.is_recommended}
                  aria-label={`Recommend ${th.name}`} onChange={() => recommend(th)} />
                <span style={{ fontWeight: 600, fontSize: '0.86rem' }}>{th.name}</span>
                {th.is_recommended && <span className="badge badge-success">Recommended</span>}
                <span style={{ marginLeft: 'auto', display: 'flex', gap: 4 }}>
                  <button className="icon-btn" aria-label={`Edit trailhead ${th.name}`}
                    onClick={() => {
                      setFormError('');
                      setForm({
                        id: th.id,
                        name: th.name,
                        description: th.description ?? '',
                        latitude: String(th.latitude),
                        longitude: String(th.longitude),
                      });
                    }}>
                    <Edit2 size={14} />
                  </button>
                  <button className="icon-btn danger" aria-label={`Delete trailhead ${th.name}`}
                    onClick={() => setDeleteTarget({ kind: 'trailhead', trailhead: th })}>
                    <Trash2 size={14} />
                  </button>
                </span>
              </div>
              <div style={{ ...muted, margin: '2px 0 6px 24px' }}>
                {th.latitude}, {th.longitude}{th.description ? ` · ${th.description}` : ''}
              </div>
              <div style={{ marginLeft: 16 }}>
                {th.routes.length === 0 && <div style={{ ...muted, padding: '4px 0' }}>No routes yet.</div>}
                {th.routes.map(renderRoute(th))}
                <button className="btn btn-ghost btn-sm" style={{ marginTop: 4 }}
                  onClick={() => setEditor({ trailhead: th, route: null })}>
                  <Plus size={14} /> Add route
                </button>
              </div>
            </div>
          )))}
          {form && !form.id && renderForm()}
          {!form && (
            <button className="btn btn-ghost" onClick={() => { setFormError(''); setForm(EMPTY_FORM); }}>
              <Plus size={15} /> Add trailhead
            </button>
          )}
        </>
      )}

      {editor && (
        <RouteEditor
          trailhead={editor.trailhead}
          spot={spot}
          route={editor.route}
          onClose={() => setEditor(null)}
          onSaved={() => { setEditor(null); reload(); }}
        />
      )}

      <ConfirmDialog
        isOpen={deleteTarget !== null}
        title={deleteTarget?.kind === 'route' ? 'Delete route' : 'Delete trailhead'}
        message={deleteMessage}
        confirmLabel="Delete"
        onConfirm={confirmDelete}
        onCancel={() => setDeleteTarget(null)}
      />
    </div>
  );
}
