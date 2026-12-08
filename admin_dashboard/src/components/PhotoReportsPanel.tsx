import { useEffect, useRef, useState } from 'react';
import { MessageSquareReply } from 'lucide-react';
import { api, errorMessage, imageUrl } from '../api';
import type { PhotoReport, PhotoReportList } from '../api';
import { LoadError } from './LoadError';
import { Modal } from './Modal';
import { clampPage, lastPageOf } from '../lib/pager';
import { outcomeFor, REPLY_MAX, reporterFor } from '../lib/photoReview';
import { thumbPath } from '../lib/visitPhotos';
import { useToast } from './toast-context';

const muted = { fontSize: '0.75rem', color: 'var(--muted)' } as const;
const thumb = {
  width: 72, height: 72, flex: '0 0 72px', borderRadius: 'var(--radius-sm)', background: 'var(--surface-3)',
} as const;

/** The reported photo, or a blank saying it is gone. */
function Thumb({ report }: { report: PhotoReport }) {
  const [useOriginal, setUseOriginal] = useState(false);
  const full = imageUrl(report.image_url);
  if (!report.image_url || !full) {
    return (
      <div style={{ ...thumb, ...muted, display: 'grid', placeItems: 'center', textAlign: 'center' }}>
        Photo gone
      </div>
    );
  }
  return (
    <a href={full} target="_blank" rel="noreferrer" aria-label={`Open the photo in report #${report.id} full size`}>
      <img
        src={imageUrl(useOriginal ? report.image_url : thumbPath(report.image_url))}
        alt={`Photo in report #${report.id}`}
        loading="lazy"
        onError={() => { if (!useOriginal) setUseOriginal(true); }}
        style={{ ...thumb, objectFit: 'cover', display: 'block' }}
      />
    </a>
  );
}

/**
 * What travellers reported about spot photos, and the place to answer each of
 * them (owner request, 2026-12-03). A report stays here after its photo is
 * gone, so the person who sent it can still be told. A reply goes to that one
 * traveller's notification bell; they are shown by name, never by address.
 */
export function PhotoReportsPanel() {
  const toast = useToast();
  const [needsReply, setNeedsReply] = useState(true);
  const [page, setPage] = useState(1);
  const [attempt, setAttempt] = useState(0);
  // What is on screen, and the question it answers: the other filter's list is
  // never drawn under this one's heading.
  const query = `${needsReply}:${page}`;
  const [loaded, setLoaded] = useState<{ query: string; data: PhotoReportList } | null>(null);
  const [failed, setFailed] = useState<{ query: string; message: string } | null>(null);
  const loadSeq = useRef(0);
  const [target, setTarget] = useState<PhotoReport | null>(null);
  // The draft, and whose it is: a dialog closed by a stray click outside it
  // opens again with the words still there.
  const [text, setText] = useState('');
  const [draftFor, setDraftFor] = useState<number | null>(null);
  const [sending, setSending] = useState(false);
  const [settling, setSettling] = useState<ReadonlySet<number>>(new Set());
  const box = useRef<HTMLTextAreaElement>(null);

  // Modal focuses its first control, the Close button, where a space would
  // close it. Runs after Modal's own effect, so the box has the last word.
  useEffect(() => { if (target) box.current?.focus(); }, [target]);

  useEffect(() => {
    const seq = ++loadSeq.current;
    api.getPhotoReports(needsReply, page).then(
      data => {
        if (seq !== loadSeq.current) return;
        // The last report on a later page was just answered: step back.
        if (data.reports.length === 0 && page > 1) {
          // Always an earlier one: the total can still count what has gone.
          setPage(clampPage(page - 1, data.total, data.page_size));
          return;
        }
        setLoaded({ query, data });
        setFailed(null);
      },
      (err: unknown) => {
        if (seq !== loadSeq.current) return;
        // Held, not toasted: an empty list would read as "no reports".
        setFailed({ query, message: errorMessage(err, 'Could not load the reports') });
      },
    );
  }, [needsReply, page, query, attempt]);

  const reload = () => setAttempt(a => a + 1);
  const data = loaded?.query === query ? loaded.data : null;
  const loadError = failed?.query === query ? failed.message : '';
  const show = (next: boolean) => { setNeedsReply(next); setPage(1); };

  const open = (report: PhotoReport) => {
    if (report.id !== draftFor) setText('');
    setDraftFor(report.id);
    setTarget(report);
  };
  const trimmed = text.trim();
  const tooLong = trimmed.length > REPLY_MAX;

  const send = () => {
    if (!target || !trimmed || tooLong || sending) return;
    setSending(true);
    api.replyToPhotoReport(target.id, trimmed)
      .then(() => {
        toast.success('Reply sent');
        setTarget(null);
        reload();
      })
      // The dialog stays open with the text in it, to try again.
      .catch(err => toast.error(errorMessage(err, 'Could not send the reply')))
      .finally(() => setSending(false));
  };

  const settle = (report: PhotoReport) => {
    setSettling(s => new Set(s).add(report.id));
    api.settlePhotoReport(report.id)
      .then(reload)
      .catch(err => toast.error(errorMessage(err, 'Could not update the report')))
      .finally(() => setSettling(s => {
        const next = new Set(s);
        next.delete(report.id);
        return next;
      }));
  };

  const pages = data ? lastPageOf(data.total, data.page_size) : 1;

  return (
    <div className="card">
      <div style={{ display: 'flex', flexWrap: 'wrap', alignItems: 'center', gap: 10, justifyContent: 'space-between' }}>
        <p style={{ ...muted, margin: 0, maxWidth: 520 }}>
          What travellers reported about photos, with their reason. A reply goes to that traveller only.
        </p>
        <div className="seg" role="group" aria-label="Which reports">
          <button className={needsReply ? 'active' : ''} aria-pressed={needsReply} onClick={() => show(true)}>Needs a reply</button>
          <button className={needsReply ? '' : 'active'} aria-pressed={!needsReply} onClick={() => show(false)}>All reports</button>
        </div>
      </div>

      {loadError ? (
        <LoadError message={loadError} onRetry={() => { setFailed(null); reload(); }} />
      ) : data === null ? (
        <div className="spinner" />
      ) : data.reports.length === 0 ? (
        <div style={{ ...muted, marginTop: 14, padding: '10px 12px', background: 'var(--surface-3)', borderRadius: 'var(--radius-sm)' }}>
          {needsReply ? 'Every report has been answered.' : 'No reports yet.'}
        </div>
      ) : (
        <ul style={{ listStyle: 'none', margin: '14px 0 0', padding: 0, display: 'flex', flexDirection: 'column', gap: 14 }}>
          {data.reports.map(report => (
            <li key={report.id} data-report={report.id} style={{ display: 'flex', gap: 12, alignItems: 'flex-start' }}>
              <Thumb key={report.image_url ?? 'gone'} report={report} />
              <div style={{ flex: 1, minWidth: 0 }}>
                <strong style={{ fontSize: '0.9rem' }}>{report.reason_label}</strong>
                <div style={muted}>
                  {report.place_name ?? 'A spot since deleted'} · reported by {reporterFor(report)}
                  {report.created_at ? ` · ${report.created_at.slice(0, 10)}` : ''} · {outcomeFor(report)}
                </div>
                {report.reply !== null && (
                  <p style={{ margin: '6px 0 0', fontSize: '0.85rem', whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
                    <span style={muted}>Replied{report.replied_at ? ` ${report.replied_at.slice(0, 10)}` : ''}: </span>
                    {report.reply}
                  </p>
                )}
              </div>
              {report.reply === null && (
                <div style={{ display: 'flex', flexWrap: 'wrap', justifyContent: 'flex-end', gap: 8 }}>
                  {!report.settled && (
                    <button className="btn btn-ghost btn-sm" disabled={settling.has(report.id)}
                      aria-label={`No reply needed for report #${report.id}`} onClick={() => settle(report)}>
                      No reply needed
                    </button>
                  )}
                  <button className="btn btn-secondary btn-sm" aria-label={`Reply to report #${report.id}`} onClick={() => open(report)}>
                    <MessageSquareReply size={14} /> Reply
                  </button>
                </div>
              )}
            </li>
          ))}
        </ul>
      )}

      {data !== null && pages > 1 && (
        <div style={{ display: 'flex', alignItems: 'center', gap: 10, marginTop: 14 }}>
          <button className="btn btn-ghost btn-sm" disabled={page <= 1} onClick={() => setPage(p => p - 1)}>Previous</button>
          <span style={muted}>Page {page} of {pages} · {data.total} reports</span>
          <button className="btn btn-ghost btn-sm" disabled={page >= pages} onClick={() => setPage(p => p + 1)}>Next</button>
        </div>
      )}

      <Modal
        isOpen={target !== null}
        onClose={() => { if (!sending) setTarget(null); }}
        title={target ? `Reply to ${reporterFor(target)}` : 'Reply'}
        footer={
          <>
            <button className="btn btn-ghost" disabled={sending} onClick={() => setTarget(null)}>Cancel</button>
            <button className="btn btn-primary" disabled={sending || !trimmed || tooLong} onClick={send}>
              {sending ? 'Sending…' : 'Send reply'}
            </button>
          </>
        }
      >
        {target && (
          <div className="field">
            <label htmlFor="photo-report-reply">
              They reported “{target.reason_label}”{target.place_name ? ` at ${target.place_name}` : ''}. Your reply:
            </label>
            <textarea
              id="photo-report-reply" ref={box} className="input" rows={5} value={text}
              aria-describedby="photo-report-reply-count" aria-invalid={tooLong}
              onChange={e => setText(e.target.value)}
            />
            <span id="photo-report-reply-count" style={{ ...muted, color: tooLong ? 'var(--danger)' : muted.color }}>
              {trimmed.length} of {REPLY_MAX} characters. It appears in their GoYo notifications and can be sent once.
            </span>
          </div>
        )}
      </Modal>
    </div>
  );
}
