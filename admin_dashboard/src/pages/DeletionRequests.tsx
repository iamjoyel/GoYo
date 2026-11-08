import { useCallback, useEffect, useMemo, useState } from 'react';
import { CheckCircle, XCircle, Inbox } from 'lucide-react';
import { api, errorMessage } from '../api';
import type { DeletionRequest } from '../api';
import { useToast } from '../components/toast-context';
import { LoadError } from '../components/LoadError';
import { ConfirmDialog } from '../components/ConfirmDialog';

const FILTERS = ['All', 'Pending', 'Approved', 'Rejected'];

export function DeletionRequests() {
  const toast = useToast();
  const [requests, setRequests] = useState<DeletionRequest[]>([]);
  const [loading, setLoading] = useState(true);
  const [filter, setFilter] = useState('All');
  const [loadError, setLoadError] = useState('');
  const [approveTarget, setApproveTarget] = useState<DeletionRequest | null>(null);
  // Reject was the one button on the card that acted on a single click, and it
  // refuses an erasure request: the person is told no and has to ask again.
  // Approve has always asked; this is the same question on the other button.
  const [rejectTarget, setRejectTarget] = useState<DeletionRequest | null>(null);

  const fetchRequests = useCallback(() => {
    api.getDeletionRequests()
      .then(list => { setRequests(list); setLoadError(''); })
      .catch(err => {
        // A deletion queue that looks empty because the request failed is the
        // worst version of this bug: these have a legal clock on them.
        setLoadError(errorMessage(err, 'Failed to load requests'));
        toast.error(errorMessage(err, 'Failed to load requests'));
      })
      .finally(() => setLoading(false));
  }, [toast]);

  useEffect(fetchRequests, [fetchRequests]);

  const visible = useMemo(
    () => (filter === 'All' ? requests : requests.filter(r => r.status === filter)),
    [requests, filter]
  );

  const setStatus = (id: number, status: string) => {
    api.updateDeletionRequestStatus(id, status)
      .then(() => {
        toast.success(`Request ${status.toLowerCase()}`);
        fetchRequests();
      })
      .catch(err => toast.error(errorMessage(err)));
  };

  return (
    <div>
      <div className="page-header">
        <div>
          <h1>Deletion Requests</h1>
          <p>Review and process user requests to delete their accounts and data.</p>
        </div>
        <div className="seg">
          {FILTERS.map(f => (
            <button key={f} className={filter === f ? 'active' : ''} onClick={() => setFilter(f)}>
              {f}
            </button>
          ))}
        </div>
      </div>

      {loading ? (
        <div className="spinner" />
      ) : loadError ? (
        <div className="panel">
          <LoadError message={loadError} onRetry={() => { setLoading(true); fetchRequests(); }} />
        </div>
      ) : visible.length === 0 ? (
        <div className="panel">
          <div className="empty-state">
            <Inbox size={32} />
            <p>No {filter === 'All' ? '' : filter.toLowerCase() + ' '}deletion requests.</p>
          </div>
        </div>
      ) : (
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(320px, 1fr))', gap: 16 }}>
          {visible.map(req => (
            <div key={req.id} className="panel" style={{ display: 'flex', flexDirection: 'column' }}>
              <div className="panel-body" style={{ flex: 1 }}>
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'flex-start', marginBottom: 14 }}>
                  <div className="cell-user">
                    <div className="avatar sm">{(req.user || '?').charAt(0).toUpperCase()}</div>
                    <div>
                      <span className="name" style={{ fontWeight: 600 }}>{req.user}</span>
                      <span className="email" style={{ display: 'block', fontSize: '0.8rem', color: 'var(--muted)' }}>{req.email}</span>
                    </div>
                  </div>
                  <span className={`badge ${
                    req.status === 'Pending' ? 'badge-warning' :
                    req.status === 'Approved' ? 'badge-success' : 'badge-danger'
                  }`}>
                    {req.status}
                  </span>
                </div>

                <div style={{
                  background: 'var(--surface-2)',
                  border: '1px solid var(--border)',
                  borderRadius: 'var(--radius-sm)',
                  padding: '10px 12px',
                  fontSize: '0.85rem',
                  marginBottom: 10,
                }}>
                  <span style={{ color: 'var(--faint)', fontWeight: 600, fontSize: '0.72rem', textTransform: 'uppercase', letterSpacing: '0.06em', display: 'block', marginBottom: 4 }}>
                    Reason
                  </span>
                  {req.reason}
                </div>
                <div style={{ fontSize: '0.78rem', color: 'var(--faint)' }}>Requested on {req.date}</div>
              </div>

              {req.status === 'Pending' && (
                <div style={{ display: 'flex', gap: 10, padding: '0 20px 20px' }}>
                  <button className="btn btn-ghost" style={{ flex: 1 }} onClick={() => setRejectTarget(req)}>
                    <XCircle size={15} /> Reject
                  </button>
                  <button className="btn btn-danger" style={{ flex: 1 }} onClick={() => setApproveTarget(req)}>
                    <CheckCircle size={15} /> Approve
                  </button>
                </div>
              )}
            </div>
          ))}
        </div>
      )}

      <ConfirmDialog
        isOpen={approveTarget !== null}
        title="Approve deletion request"
        message={`Approve the deletion request for ${approveTarget?.user} (${approveTarget?.email})? Remember to also remove the account from User Management.`}
        confirmLabel="Approve"
        onConfirm={() => {
          if (approveTarget) setStatus(approveTarget.id, 'Approved');
          setApproveTarget(null);
        }}
        onCancel={() => setApproveTarget(null)}
      />

      <ConfirmDialog
        isOpen={rejectTarget !== null}
        title="Reject deletion request"
        message={`Reject ${rejectTarget?.user}'s request to delete their account (${rejectTarget?.email})? They are refused and would have to ask again. These requests carry a legal clock.`}
        confirmLabel="Reject request"
        onConfirm={() => {
          if (rejectTarget) setStatus(rejectTarget.id, 'Rejected');
          setRejectTarget(null);
        }}
        onCancel={() => setRejectTarget(null)}
      />
    </div>
  );
}
