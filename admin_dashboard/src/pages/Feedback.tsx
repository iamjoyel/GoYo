import { useCallback, useEffect, useMemo, useState } from 'react';
import { Copy, Inbox } from 'lucide-react';
import { api, errorMessage } from '../api';
import type { FeedbackItem, FeedbackKind, FeedbackStatus } from '../api';
import { useToast } from '../components/toast-context';
import { LoadError } from '../components/LoadError';

const STATUSES: FeedbackStatus[] = ['New', 'Planned', 'Fixed', "Won't fix"];

const KIND_BADGE: Record<FeedbackKind, string> = {
  bug: 'badge-danger',
  idea: 'badge-accent',
  praise: 'badge-success',
  other: 'badge-neutral',
};

type Patch = Partial<Pick<FeedbackItem, 'status' | 'fixed_in' | 'admin_note'>>;

/** "12 Sep" for an ISO timestamp; the full date and time sit in the tooltip. */
const shortDate = (iso: string) => {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return iso || '—';
  return d.toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
};

/** One line of a release note: whitespace collapsed, capped at 80 characters. */
const oneLine = (text: string) => {
  const flat = text.replace(/\s+/g, ' ').trim();
  return flat.length > 80 ? `${flat.slice(0, 80).trimEnd()}…` : flat;
};

/**
 * A text cell that saves when it loses focus, and only if the text changed.
 * Uncontrolled and keyed on the saved value by the caller, so a successful
 * save remounts it with the new value; a failed one puts the old text back.
 */
function BlurInput({ value, placeholder, width, onSave }: {
  value: string | null;
  placeholder: string;
  width: number;
  onSave: (next: string) => Promise<boolean>;
}) {
  return (
    <input
      className="input"
      style={{ width, padding: '6px 10px' }}
      defaultValue={value ?? ''}
      placeholder={placeholder}
      onKeyDown={e => { if (e.key === 'Enter') e.currentTarget.blur(); }}
      onBlur={e => {
        const el = e.currentTarget;
        const next = el.value.trim();
        if (next === (value ?? '')) return;
        // "" clears the field; null would tell the server to leave it alone.
        onSave(next).then(ok => { if (!ok) el.value = value ?? ''; });
      }}
    />
  );
}

/**
 * Tester feedback.
 *
 * The app's Send feedback form lands here during the closed test. Each item
 * gets a status, and a fix is marked with the build it shipped in, so the
 * release notes for that build can be read straight off this page.
 */
export function Feedback() {
  const toast = useToast();
  const [items, setItems] = useState<FeedbackItem[]>([]);
  const [counts, setCounts] = useState<Record<string, number>>({});
  const [loading, setLoading] = useState(true);
  const [filter, setFilter] = useState<'All' | FeedbackStatus>('All');
  const [version, setVersion] = useState('');
  const [loadError, setLoadError] = useState('');

  const load = useCallback(() => {
    api.feedback()
      .then(data => {
        setItems(data.items);
        setCounts(data.counts);
        setLoadError('');
      })
      .catch(err => {
        // Remembered so the page does not claim "No feedback yet." when the
        // request simply failed.
        setLoadError(errorMessage(err, 'Could not load feedback'));
        toast.error(errorMessage(err, 'Could not load feedback'));
      })
      .finally(() => setLoading(false));
  }, [toast]);

  useEffect(load, [load]);

  const bumpCounts = (from: FeedbackStatus, to: FeedbackStatus) =>
    setCounts(prev => ({ ...prev, [from]: (prev[from] ?? 1) - 1, [to]: (prev[to] ?? 0) + 1 }));

  /**
   * Applies the change at once, then saves it. On failure only the fields this
   * call touched are put back, so a concurrent edit to another field survives.
   */
  const save = (item: FeedbackItem, patch: Patch): Promise<boolean> => {
    const before: Patch = {};
    for (const key of Object.keys(patch) as (keyof Patch)[]) {
      (before as Record<string, unknown>)[key] = item[key];
    }
    const statusMove = patch.status && patch.status !== item.status
      ? { from: item.status, to: patch.status } : null;

    setItems(prev => prev.map(i => (i.id === item.id ? { ...i, ...patch } : i)));
    if (statusMove) bumpCounts(statusMove.from, statusMove.to);

    return api.updateFeedback(item.id, patch)
      .then(saved => {
        setItems(prev => prev.map(i => (i.id === item.id ? saved : i)));
        return true;
      })
      .catch(err => {
        setItems(prev => prev.map(i => (i.id === item.id ? { ...i, ...before } : i)));
        if (statusMove) bumpCounts(statusMove.to, statusMove.from);
        toast.error(errorMessage(err, 'Could not save the change'));
        return false;
      });
  };

  const visible = useMemo(
    () => (filter === 'All' ? items : items.filter(i => i.status === filter)),
    [items, filter],
  );

  // Recomputed from the items rather than taken from the server, so a build
  // number typed a moment ago is offered straight away.
  const versions = useMemo(
    () =>
      [...new Set(
        items
          .filter(i => i.status === 'Fixed' && i.fixed_in)
          .map(i => i.fixed_in as string),
      )].sort((a, b) => b.localeCompare(a, undefined, { numeric: true })),
    [items],
  );
  const selectedVersion = versions.includes(version) ? version : versions[0] ?? '';

  const notes = useMemo(() => {
    const lines = items
      .filter(i => i.status === 'Fixed' && i.fixed_in === selectedVersion)
      .map(i => `• ${oneLine(i.text)}`);
    return `Based on tester feedback:\n${lines.join('\n')}`;
  }, [items, selectedVersion]);

  const copyNotes = () => {
    navigator.clipboard.writeText(notes)
      .then(() => toast.success('Copied'))
      .catch(() => toast.error('Could not copy to the clipboard'));
  };

  const total = Object.values(counts).reduce((sum, n) => sum + n, 0);

  return (
    <div>
      <div className="page-header">
        <div>
          <h1>Tester feedback</h1>
          <p>Sent from the app's Send feedback form. Set a status on each; mark fixes with the build they shipped in.</p>
        </div>
        <div className="seg">
          <button className={filter === 'All' ? 'active' : ''} onClick={() => setFilter('All')}>
            All ({total})
          </button>
          {STATUSES.map(s => (
            <button key={s} className={filter === s ? 'active' : ''} onClick={() => setFilter(s)}>
              {s} ({counts[s] ?? 0})
            </button>
          ))}
        </div>
      </div>

      {loading ? (
        <div className="spinner" />
      ) : loadError ? (
        <div className="panel">
          <LoadError message={loadError} onRetry={() => { setLoading(true); load(); }} />
        </div>
      ) : visible.length === 0 ? (
        <div className="panel">
          <div className="empty-state">
            <Inbox size={32} />
            <p>{filter === 'All' ? 'No feedback yet.' : `No feedback marked ${filter}.`}</p>
          </div>
        </div>
      ) : (
        <div className="panel">
          {/* Capped like the audit and issues tables: without it the list
              grows without limit and pushes Release notes off the page. */}
          <div className="table-wrap panel-scroll">
            <table>
              <thead>
                <tr>
                  <th>Date</th>
                  <th>Kind</th>
                  <th>Feedback</th>
                  <th>Version · device</th>
                  <th>From</th>
                  <th>Status</th>
                  <th>Fixed in</th>
                  <th>Note</th>
                </tr>
              </thead>
              <tbody>
                {visible.map(item => (
                  <tr key={item.id}>
                    <td style={{ color: 'var(--muted)', whiteSpace: 'nowrap' }} title={item.created_at}>
                      {shortDate(item.created_at)}
                    </td>
                    <td>
                      <span className={`badge ${KIND_BADGE[item.kind] ?? 'badge-neutral'}`}>{item.kind}</span>
                    </td>
                    <td style={{ minWidth: 260, maxWidth: 420, whiteSpace: 'pre-wrap', wordBreak: 'break-word' }}>
                      {item.text}
                      {item.screen && (
                        <div style={{ fontSize: '0.75rem', color: 'var(--faint)', marginTop: 4 }}>
                          on {item.screen}
                        </div>
                      )}
                    </td>
                    <td style={{ whiteSpace: 'nowrap' }}>
                      {item.app_version} · {item.device_model}
                      <div style={{ fontSize: '0.75rem', color: 'var(--muted)' }}>
                        {item.platform} {item.os_version}
                      </div>
                    </td>
                    <td style={{ color: 'var(--muted)' }}>{item.from_account ? 'Account' : 'Guest'}</td>
                    <td>
                      <select
                        className="input"
                        style={{ width: 120, padding: '6px 10px' }}
                        value={item.status}
                        onChange={e => save(item, { status: e.target.value as FeedbackStatus })}
                      >
                        {STATUSES.map(s => <option key={s} value={s}>{s}</option>)}
                      </select>
                    </td>
                    <td>
                      <BlurInput
                        key={`fixed-${item.id}-${item.fixed_in ?? ''}`}
                        value={item.fixed_in}
                        placeholder="1.0.0+40"
                        width={110}
                        onSave={next => save(item, { fixed_in: next })}
                      />
                    </td>
                    <td>
                      <BlurInput
                        key={`note-${item.id}-${item.admin_note ?? ''}`}
                        value={item.admin_note}
                        placeholder="Note"
                        width={180}
                        onSave={next => save(item, { admin_note: next })}
                      />
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}

      <div className="panel" style={{ marginTop: 16 }}>
        <div className="panel-head">
          <h2>Release notes</h2>
          {versions.length > 0 && (
            <select
              className="input"
              style={{ width: 160 }}
              value={selectedVersion}
              onChange={e => setVersion(e.target.value)}
            >
              {versions.map(v => <option key={v} value={v}>{v}</option>)}
            </select>
          )}
        </div>
        <div className="panel-body">
          {versions.length === 0 ? (
            <p style={{ color: 'var(--muted)', margin: 0 }}>
              Mark items Fixed with a build number to build release notes.
            </p>
          ) : (
            <div style={{ display: 'grid', gap: 8 }}>
              <textarea className="input" readOnly rows={6} value={notes} />
              <div>
                <button className="btn btn-primary" onClick={copyNotes}>
                  <Copy size={15} /> Copy
                </button>
              </div>
            </div>
          )}
        </div>
      </div>
    </div>
  );
}
