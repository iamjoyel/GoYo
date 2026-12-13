import { useEffect, useRef, useState } from 'react';
import { Link } from 'react-router-dom';
import { Check, Trash2 } from 'lucide-react';
import { api, errorMessage, imageUrl } from '../api';
import type { PhotoReviewItem } from '../api';
import { mediumPath, reasonFor } from '../lib/photoReview';
import { ConfirmDialog } from '../components/ConfirmDialog';
import { LoadError } from '../components/LoadError';
import { useToast } from '../components/toast-context';

const muted = { fontSize: '0.75rem', color: 'var(--muted)' } as const;

function Photo({ item }: { item: PhotoReviewItem }) {
  const [useOriginal, setUseOriginal] = useState(false);
  const src = useOriginal ? item.image_url : mediumPath(item.image_url);
  return (
    <img
      src={imageUrl(src)}
      alt={`Traveller photo #${item.id} at ${item.place_name ?? `place #${item.place_id}`}`}
      loading="lazy"
      onError={() => { if (!useOriginal) setUseOriginal(true); }}
      style={{ width: '100%', aspectRatio: '4 / 3', objectFit: 'cover', borderRadius: 'var(--radius-sm)', display: 'block', background: 'var(--surface-3)' }}
    />
  );
}

/**
 * Traveller photos waiting for an admin (owner request, 2026-11-27): those
 * the photo safety check held because it was unsure or could not run, and
 * those travellers reported (violence and gore above all, which the check
 * does not cover). Approve shows a photo to everyone and clears its reports;
 * Reject deletes it and erases its files. No traveller address is shown.
 */
function PhotoQueue() {
  const toast = useToast();
  const [items, setItems] = useState<PhotoReviewItem[] | null>(null);
  const [loadError, setLoadError] = useState('');
  const [attempt, setAttempt] = useState(0);
  /** Which load may write: a late answer never overwrites a newer one. */
  const loadSeq = useRef(0);
  const [target, setTarget] = useState<PhotoReviewItem | null>(null);
  const [busy, setBusy] = useState<ReadonlySet<number>>(new Set());

  useEffect(() => {
    const seq = ++loadSeq.current;
    api.getPhotoReview().then(
      list => {
        if (seq !== loadSeq.current) return;
        setItems(list);
        setLoadError('');
      },
      (err: unknown) => {
        if (seq !== loadSeq.current) return;
        // Held, not toasted: an empty queue after a failed load would read
        // as "nothing to review".
        setLoadError(errorMessage(err, 'Could not load the photos waiting for review'));
      },
    );
  }, [attempt]);

  const reload = () => setAttempt(a => a + 1);

  const settle = (item: PhotoReviewItem, run: () => Promise<unknown>, done: string, failed: string) => {
    setBusy(b => new Set(b).add(item.id));
    run()
      .then(() => {
        toast.success(done);
        reload();
      })
      .catch(err => toast.error(errorMessage(err, failed)))
      .finally(() => setBusy(b => {
        const next = new Set(b);
        next.delete(item.id);
        return next;
      }));
  };

  const approve = (item: PhotoReviewItem) =>
    settle(item, () => api.approveReviewedPhoto(item.id), 'Photo approved',
      'Could not approve the photo');

  const confirmReject = () => {
    const item = target;
    if (!item) return;
    setTarget(null);
    settle(item, () => api.rejectReviewedPhoto(item.id), 'Photo rejected and deleted',
      'Could not reject the photo');
  };

  return (
    <div className="panel">
      {/* `.panel-head` already lays its children out in a row with a gap, so
          only the justification is set here: its default pushes the two ends
          apart, which would strand the count against the far edge instead of
          leaving it beside the heading it counts. */}
      <div className="panel-head" style={{ justifyContent: 'flex-start' }}>
        <h3 style={{ margin: 0 }}>Waiting for review</h3>
        {items && !loadError && <span style={muted} data-testid="review-count">{items.length}</span>}
      </div>
      <div className="panel-body">
        <p style={{ ...muted, margin: '6px 0 14px' }}>
          Traveller photos the automatic check was unsure about, could not check, or that travellers reported.
          Held photos are hidden from everyone but their owner until you approve them.
        </p>
        {loadError ? (
          <LoadError message={loadError} onRetry={() => { setLoadError(''); reload(); }} />
        ) : items === null ? (
          <div className="spinner" />
        ) : items.length === 0 ? (
          <div style={{ ...muted, padding: '10px 12px', background: 'var(--surface-3)', borderRadius: 'var(--radius-sm)' }}>
            Nothing waiting for review.
          </div>
        ) : (
          <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(220px, 1fr))', gap: 14 }}>
            {items.map(item => {
              const full = imageUrl(item.image_url);
              const working = busy.has(item.id);
              const where = item.place_name ?? `place #${item.place_id}`;
              return (
                <li key={item.id} data-photo style={{ display: 'flex', flexDirection: 'column', gap: 6 }}>
                  {full ? (
                    <a href={full} target="_blank" rel="noreferrer"
                      aria-label={`Open traveller photo #${item.id} at ${where} full size`}>
                      <Photo key={item.image_url} item={item} />
                    </a>
                  ) : <Photo key={item.image_url} item={item} />}
                  <strong style={{ fontSize: '0.85rem' }}>{reasonFor(item)}</strong>
                  <span style={muted}>
                    {where} · #{item.id} · {item.user_id != null ? `account ${item.user_id}` : 'no account'}
                    {item.created_at ? ` · ${item.created_at.slice(0, 10)}` : ''}
                    {item.pending ? ' · hidden' : ' · visible'}
                  </span>
                  <div style={{ display: 'flex', gap: 8 }}>
                    {/* btn-success, not the btn-secondary this carried:
                        there is no .btn-secondary rule in the stylesheet, so
                        Approve has been rendering as a bare .btn -- less
                        weight than the ghost Reject beside it, on the
                        affirmative one of the two. The same fault as the
                        .card classes this page was carrying. */}
                    <button
                      className="btn btn-success btn-sm"
                      aria-label={`Approve photo #${item.id}`}
                      disabled={working}
                      onClick={() => approve(item)}
                    >
                      <Check size={14} /> Approve
                    </button>
                    <button
                      className="btn btn-ghost btn-sm"
                      aria-label={`Reject photo #${item.id}`}
                      disabled={working}
                      onClick={() => setTarget(item)}
                    >
                      <Trash2 size={14} /> Reject
                    </button>
                  </div>
                </li>
              );
            })}
          </ul>
        )}
      </div>

      <ConfirmDialog
        isOpen={target !== null}
        title="Reject traveller photo"
        message={target ? `Reject photo #${target.id}? It is deleted from the app and its files are erased. This cannot be undone.` : ''}
        confirmLabel="Reject"
        onConfirm={confirmReject}
        onCancel={() => setTarget(null)}
      />
    </div>
  );
}

/** The photos waiting for a decision. */
export function PhotoReview() {
  return (
    <div>
      <div className="page-header">
        <div>
          <h1>Photo review</h1>
          <p>Traveller photos waiting for a decision.</p>
          {/* Reports used to be a flat list on this page, one row per report
              with no way to see the reporter and the owner together. The
              Centre gathers every report about a photo into one case, with
              both sides' panels, the evidence, the conversations, a timeline
              and the moderation actions, so the link points there rather
              than leaving an admin to guess where the reports went. */}
          <p style={muted}>
            Reports on travellers' photos are worked as cases in the{' '}
            <Link to="/moderation">Moderation Centre</Link>.
          </p>
        </div>
      </div>
      <PhotoQueue />
    </div>
  );
}
