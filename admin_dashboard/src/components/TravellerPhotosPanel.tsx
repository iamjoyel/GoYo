import { useEffect, useRef, useState } from 'react';
import { Trash2 } from 'lucide-react';
import { api, errorMessage, imageUrl } from '../api';
import type { VisitPhoto } from '../api';
import { ConfirmDialog } from './ConfirmDialog';
import { LoadError } from './LoadError';
import { thumbPath } from '../lib/visitPhotos';
import { useToast } from './toast-context';

const muted = { fontSize: '0.75rem', color: 'var(--muted)' } as const;

/** The thumbnail, falling back to the original if its variant is missing. */
function Thumb({ photo }: { photo: VisitPhoto }) {
  const [useOriginal, setUseOriginal] = useState(false);
  const src = useOriginal ? photo.image_url : thumbPath(photo.image_url);
  return (
    <img
      src={imageUrl(src)}
      alt={`Traveller photo #${photo.id}`}
      loading="lazy"
      onError={() => { if (!useOriginal) setUseOriginal(true); }}
      style={{ width: '100%', aspectRatio: '1 / 1', objectFit: 'cover', borderRadius: 'var(--radius-sm)', display: 'block', background: 'var(--surface-3)' }}
    />
  );
}

/**
 * The photos travellers added to this spot after completing it, with a
 * Delete on each. Deleting one goes through the same path as the traveller's
 * own delete: the row goes and its files are queued for erasure. The list
 * carries an account id, never an address.
 */
export function TravellerPhotosPanel({ placeId }: { placeId: number }) {
  const toast = useToast();
  // Each list remembers which spot it belongs to, so the previous spot's
  // photos are never drawn (or deleted) under this one.
  const [loaded, setLoaded] = useState<{ placeId: number; list: VisitPhoto[] } | null>(null);
  const [failed, setFailed] = useState<{ placeId: number; message: string } | null>(null);
  const [attempt, setAttempt] = useState(0);
  /** Which load may write: the weekly-hours editor's `hoursSeq` guard. */
  const loadSeq = useRef(0);
  const [target, setTarget] = useState<VisitPhoto | null>(null);
  // Every delete still in flight: one finishing must not re-enable another.
  const [deleting, setDeleting] = useState<ReadonlySet<number>>(new Set());

  useEffect(() => {
    const seq = ++loadSeq.current;
    api.getVisitPhotos(placeId).then(
      list => {
        if (seq !== loadSeq.current) return;
        setLoaded({ placeId, list });
        setFailed(null);
      },
      (err: unknown) => {
        if (seq !== loadSeq.current) return;
        // Held, not toasted: an empty panel after a failed load would read
        // as "no photos".
        setFailed({ placeId, message: errorMessage(err, 'Could not load the traveller photos') });
      },
    );
  }, [placeId, attempt]);

  const reload = () => setAttempt(a => a + 1);
  const list = loaded?.placeId === placeId ? loaded.list : null;
  const loadError = failed?.placeId === placeId ? failed.message : '';

  const confirmDelete = () => {
    const photo = target;
    if (!photo) return;
    setTarget(null);
    setDeleting(d => new Set(d).add(photo.id));
    api.deleteVisitPhoto(placeId, photo.id)
      .then(() => {
        toast.success('Photo deleted');
        reload();
      })
      .catch(err => toast.error(errorMessage(err, 'Could not delete the photo')))
      .finally(() => setDeleting(d => {
        const next = new Set(d);
        next.delete(photo.id);
        return next;
      }));
  };

  return (
    <div className="field" style={{ marginTop: 16 }}>
      <h4 style={{ fontSize: '0.8rem', fontWeight: 600, color: 'var(--muted)', marginBottom: 6 }}>Traveller photos</h4>
      <span style={{ ...muted, display: 'block', marginBottom: 10 }}>
        Photos travellers added after completing this spot. Deleting one removes it from the app and erases its files.
      </span>
      {loadError ? (
        // Nothing to delete while the real list is unknown.
        <LoadError message={loadError} onRetry={() => { setFailed(null); reload(); }} />
      ) : list === null ? (
        <div className="spinner" />
      ) : list.length === 0 ? (
        <div style={{ ...muted, padding: '10px 12px', background: 'var(--surface-3)', borderRadius: 'var(--radius-sm)' }}>
          No traveller photos yet.
        </div>
      ) : (
        <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(110px, 1fr))', gap: 10 }}>
          {list.map(photo => {
            const full = imageUrl(photo.image_url);
            const busy = deleting.has(photo.id);
            return (
            <li key={photo.id} data-photo style={{ display: 'flex', flexDirection: 'column', gap: 4 }}>
              {/* Keyed by the file: a replaced photo keeps its id, and must
                  not inherit the old file's fallback. A file imageUrl refuses
                  gets no link, which would be a dead stop for the keyboard. */}
              {full ? (
                <a href={full} target="_blank" rel="noreferrer"
                  aria-label={`Open traveller photo #${photo.id} full size`}>
                  <Thumb key={photo.image_url} photo={photo} />
                </a>
              ) : <Thumb key={photo.image_url} photo={photo} />}
              <span style={muted}>
                #{photo.id} · {photo.user_id != null ? `account ${photo.user_id}` : 'no account'}
                {photo.created_at ? ` · ${photo.created_at.slice(0, 10)}` : ''}
              </span>
              <button
                className="btn btn-ghost btn-sm"
                aria-label={`${busy ? 'Deleting' : 'Delete'} photo #${photo.id}`}
                disabled={busy}
                onClick={() => setTarget(photo)}
              >
                <Trash2 size={14} /> {busy ? 'Deleting…' : 'Delete'}
              </button>
            </li>
            );
          })}
        </ul>
      )}

      <ConfirmDialog
        isOpen={target !== null}
        title="Delete traveller photo"
        message={target ? `Delete photo #${target.id}? It disappears from the app and its files are erased. This cannot be undone.` : ''}
        confirmLabel="Delete"
        onConfirm={confirmDelete}
        onCancel={() => setTarget(null)}
      />
    </div>
  );
}
