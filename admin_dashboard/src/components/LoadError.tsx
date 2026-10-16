import { CloudOff, RefreshCw } from 'lucide-react';

/**
 * Shown in place of a list when the list could not be loaded.
 *
 * Every list page used to fall through to its ordinary empty state when the
 * request failed, so an unreachable backend produced "No users match your
 * search." and "No locations yet. Add one to place it on the explorer map." —
 * a network failure stated as a fact about the data, with nothing left on
 * screen once the toast faded. On Locations that invites someone to re-add a
 * place that already exists.
 *
 * An empty list and a failed load are different things and have to look
 * different.
 */
export function LoadError({ message, onRetry }: { message: string; onRetry: () => void }) {
  return (
    <div className="empty-state">
      <CloudOff size={32} style={{ color: 'var(--danger)' }} />
      <p style={{ maxWidth: 420 }}>{message}</p>
      <p style={{ fontSize: '0.78rem', color: 'var(--faint)', marginTop: -4 }}>
        Nothing is missing — this list could not be loaded.
      </p>
      <button className="btn btn-ghost btn-sm" style={{ marginTop: 12 }} onClick={onRetry}>
        <RefreshCw size={14} /> Try again
      </button>
    </div>
  );
}
