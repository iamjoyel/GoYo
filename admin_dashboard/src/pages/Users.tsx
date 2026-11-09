import { useCallback, useEffect, useMemo, useState } from 'react';
import { Search, ShieldCheck, ShieldOff, Trash2, UserPlus, ChevronDown, CalendarDays } from 'lucide-react';
import { api, errorMessage } from '../api';
import type { AdminUser } from '../api';
import { Modal } from '../components/Modal';
import { ConfirmDialog } from '../components/ConfirmDialog';
import { useToast } from '../components/toast-context';
import { LoadError } from '../components/LoadError';
import { auth } from '../auth';

const PAGE_SIZE = 8;
const STATUS_FILTERS = ['All', 'Active', 'Suspended', 'Pending'];
const ROLES = ['User', 'Host', 'Admin'];

export function Users() {
  const toast = useToast();
  const session = auth.get();

  const [users, setUsers] = useState<AdminUser[]>([]);
  const [loading, setLoading] = useState(true);
  const [query, setQuery] = useState('');
  const [statusFilter, setStatusFilter] = useState('All');
  const [page, setPage] = useState(1);
  const [roleMenuFor, setRoleMenuFor] = useState<number | null>(null);
  const [deleteTarget, setDeleteTarget] = useState<AdminUser | null>(null);
  const [roleTarget, setRoleTarget] = useState<{ user: AdminUser; role: string } | null>(null);
  // A date-of-birth correction, asked for in Help. The stored date is never
  // shown here (the rows carry none); support types the corrected one.
  const [dobTarget, setDobTarget] = useState<AdminUser | null>(null);
  const [dobValue, setDobValue] = useState('');

  const [addOpen, setAddOpen] = useState(false);
  const [addForm, setAddForm] = useState({ user_name: '', email: '', password: '' });
  const [saving, setSaving] = useState(false);
  const [loadError, setLoadError] = useState('');

  const fetchUsers = useCallback(() => {
    // No setState before the request: this runs straight from an effect, and
    // a synchronous set there cascades renders (react-hooks/set-state-in-effect).
    // Both outcomes settle the flag in their own callback instead.
    api.getUsers()
      .then(list => { setUsers(list); setLoadError(''); })
      .catch(err => {
        // Remembered, not just toasted: the toast fades and the page would
        // then claim there are no users when the list simply never arrived.
        setLoadError(errorMessage(err, 'Failed to load users'));
        toast.error(errorMessage(err, 'Failed to load users'));
      })
      .finally(() => setLoading(false));
  }, [toast]);

  useEffect(fetchUsers, [fetchUsers]);

  const filtered = useMemo(() => {
    const q = query.trim().toLowerCase();
    return users.filter(u => {
      if (statusFilter !== 'All' && u.status !== statusFilter) return false;
      if (q && !u.user_name.toLowerCase().includes(q) && !u.email.toLowerCase().includes(q)) return false;
      return true;
    });
  }, [users, query, statusFilter]);

  const pageCount = Math.max(1, Math.ceil(filtered.length / PAGE_SIZE));
  const safePage = Math.min(page, pageCount);
  const pageRows = filtered.slice((safePage - 1) * PAGE_SIZE, safePage * PAGE_SIZE);

  const toggleStatus = (user: AdminUser) => {
    const next = user.status === 'Suspended' ? 'Active' : 'Suspended';
    api.updateUserStatus(user.id, next)
      .then(() => {
        toast.success(`${user.user_name} is now ${next.toLowerCase()}`);
        fetchUsers();
      })
      .catch(err => toast.error(errorMessage(err)));
  };

  // Admin on either side of the change is the one role move with consequences
  // beyond this row -- it hands over, or takes away, every screen in this
  // panel, from moderation to deletion requests. `User <-> Host` stays a
  // single click on purpose: a confirmation people meet on every harmless
  // change is one they learn to click through, including this one.
  const changeRole = (user: AdminUser, role: string) => {
    setRoleMenuFor(null);
    if (role === user.role) return;
    if (role === 'Admin' || user.role === 'Admin') {
      setRoleTarget({ user, role });
      return;
    }
    applyRole(user, role);
  };

  const applyRole = (user: AdminUser, role: string) => {
    api.updateUserRole(user.id, role)
      .then(() => {
        toast.success(`${user.user_name} is now a ${role}`);
        fetchUsers();
      })
      .catch(err => toast.error(errorMessage(err)));
  };

  const confirmDelete = () => {
    if (!deleteTarget) return;
    api.deleteUser(deleteTarget.id)
      .then(() => {
        toast.success(`Deleted ${deleteTarget.user_name}`);
        setDeleteTarget(null);
        fetchUsers();
      })
      .catch(err => {
        toast.error(errorMessage(err));
        setDeleteTarget(null);
      });
  };

  const saveDob = () => {
    if (!dobTarget || !dobValue) return;
    const target = dobTarget;
    setSaving(true);
    api.correctUserDob(target.id, dobValue)
      .then(() => {
        toast.success(`Date of birth corrected for ${target.user_name}`);
        setDobTarget(null);
        setDobValue('');
      })
      .catch(err => toast.error(errorMessage(err)))
      .finally(() => setSaving(false));
  };

  const createUser = () => {
    if (!addForm.user_name || !addForm.email || !addForm.password) {
      toast.error('All fields are required');
      return;
    }
    setSaving(true);
    api.register(addForm.user_name, addForm.email, addForm.password)
      .then(() => {
        toast.success(`User ${addForm.user_name} created`);
        setAddOpen(false);
        setAddForm({ user_name: '', email: '', password: '' });
        fetchUsers();
      })
      .catch(err => toast.error(errorMessage(err)))
      .finally(() => setSaving(false));
  };

  return (
    <div>
      <div className="page-header">
        <div>
          <h1>User Management</h1>
          <p>View, search, and manage user accounts, roles, and access.</p>
        </div>
        <div className="page-actions">
          <button className="btn btn-primary" onClick={() => setAddOpen(true)}>
            <UserPlus size={16} /> Add user
          </button>
        </div>
      </div>

      <div className="panel">
        <div className="panel-head" style={{ flexWrap: 'wrap' }}>
          <div className="input-icon-wrap" style={{ flex: 1, minWidth: 220, maxWidth: 360 }}>
            <Search size={16} />
            <input
              className="input"
              placeholder="Search by name or email…"
              value={query}
              onChange={e => { setQuery(e.target.value); setPage(1); }}
            />
          </div>
          <div className="seg">
            {STATUS_FILTERS.map(s => (
              <button
                key={s}
                className={statusFilter === s ? 'active' : ''}
                onClick={() => { setStatusFilter(s); setPage(1); }}
              >
                {s}
              </button>
            ))}
          </div>
        </div>

        {loading ? (
          <div className="spinner" />
        ) : loadError ? (
          <LoadError message={loadError} onRetry={() => { setLoading(true); fetchUsers(); }} />
        ) : pageRows.length === 0 ? (
          <div className="empty-state">No users match your search.</div>
        ) : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>User</th>
                  <th>Role</th>
                  <th>Status</th>
                  <th>Joined</th>
                  <th style={{ textAlign: 'right' }}>Actions</th>
                </tr>
              </thead>
              <tbody>
                {pageRows.map(user => {
                  const isSelf = user.email === session?.email;
                  return (
                    <tr key={user.id}>
                      <td>
                        <div className="cell-user">
                          <div className="avatar sm">{user.user_name.charAt(0).toUpperCase()}</div>
                          <div>
                            <span className="name">{user.user_name}{isSelf && <span className="badge badge-accent" style={{ marginLeft: 8 }}>You</span>}</span>
                            <span className="email">{user.email}</span>
                          </div>
                        </div>
                      </td>
                      <td>
                        <div className="dropdown">
                          <button
                            className="btn btn-ghost btn-sm"
                            onClick={() => setRoleMenuFor(roleMenuFor === user.id ? null : user.id)}
                            disabled={isSelf}
                          >
                            {user.role} <ChevronDown size={14} />
                          </button>
                          {roleMenuFor === user.id && (
                            <div className="dropdown-menu" style={{ minWidth: 140, left: 0, right: 'auto' }}>
                              {ROLES.map(r => {
                                // The gate wants Admin AND Active, so the backend
                                // refuses promoting an account that is not Active
                                // (audit A9/R2). Offering it anyway would walk
                                // someone through a confirmation to reach a 400.
                                const blocked = r === 'Admin' && user.status !== 'Active';
                                return (
                                  <button
                                    key={r}
                                    className="dropdown-item"
                                    disabled={blocked}
                                    title={blocked
                                      ? `Activate the account first — it is ${user.status}`
                                      : undefined}
                                    style={blocked ? { opacity: 0.4, cursor: 'not-allowed' } : undefined}
                                    onClick={() => changeRole(user, r)}
                                  >
                                    {r} {r === user.role && '✓'}
                                  </button>
                                );
                              })}
                            </div>
                          )}
                        </div>
                      </td>
                      <td>
                        <span className={`badge ${
                          user.status === 'Active' ? 'badge-success' :
                          user.status === 'Suspended' ? 'badge-danger' : 'badge-warning'
                        }`}>
                          {user.status}
                        </span>
                      </td>
                      <td style={{ color: 'var(--muted)' }}>{user.joined}</td>
                      <td>
                        <div className="row-actions">
                          <button
                            className="icon-btn"
                            title={user.status === 'Suspended' ? 'Reactivate account' : 'Suspend account'}
                            onClick={() => toggleStatus(user)}
                            disabled={user.role === 'Admin'}
                            style={user.role === 'Admin' ? { opacity: 0.3, cursor: 'not-allowed' } : undefined}
                          >
                            {user.status === 'Suspended' ? <ShieldCheck size={16} /> : <ShieldOff size={16} />}
                          </button>
                          <button
                            className="icon-btn"
                            title="Correct date of birth"
                            aria-label="Correct date of birth"
                            onClick={() => { setDobValue(''); setDobTarget(user); }}
                          >
                            <CalendarDays size={16} />
                          </button>
                          <button
                            className="icon-btn danger"
                            title="Delete user"
                            onClick={() => setDeleteTarget(user)}
                            disabled={user.role === 'Admin'}
                            style={user.role === 'Admin' ? { opacity: 0.3, cursor: 'not-allowed' } : undefined}
                          >
                            <Trash2 size={16} />
                          </button>
                        </div>
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}

        {/* Hidden on a failed load: the count is unknown, not zero. */}
        {!loadError && <div className="pagination">
          <span>
            {/* "Showing 0–0 of 0 users" and "1–1 of 1 users" both read badly;
                the range is only meaningful once there is more than one. */}
            {filtered.length === 0
              ? 'No users to show'
              : filtered.length === 1
                ? '1 user'
                : `Showing ${(safePage - 1) * PAGE_SIZE + 1}–${Math.min(safePage * PAGE_SIZE, filtered.length)} of ${filtered.length} users`}
          </span>
          <div className="pages">
            <button className="btn btn-ghost btn-sm" disabled={safePage <= 1} onClick={() => setPage(p => p - 1)}>
              Previous
            </button>
            <button className="btn btn-ghost btn-sm" disabled={safePage >= pageCount} onClick={() => setPage(p => p + 1)}>
              Next
            </button>
          </div>
        </div>}
      </div>

      <Modal
        isOpen={addOpen}
        onClose={() => setAddOpen(false)}
        title="Add user"
        footer={
          <>
            <button className="btn btn-ghost" onClick={() => setAddOpen(false)}>Cancel</button>
            <button className="btn btn-primary" onClick={createUser} disabled={saving}>
              {saving ? 'Creating…' : 'Create user'}
            </button>
          </>
        }
      >
        <div className="field">
          <label>Username</label>
          <input className="input" value={addForm.user_name} onChange={e => setAddForm({ ...addForm, user_name: e.target.value })} placeholder="jane_doe" />
        </div>
        <div className="field">
          <label>Email</label>
          <input className="input" type="email" value={addForm.email} onChange={e => setAddForm({ ...addForm, email: e.target.value })} placeholder="jane@example.com" />
        </div>
        <div className="field" style={{ marginBottom: 0 }}>
          <label>Password</label>
          <input className="input" type="password" value={addForm.password} onChange={e => setAddForm({ ...addForm, password: e.target.value })} placeholder="Minimum 6 characters" />
        </div>
      </Modal>

      <Modal
        isOpen={dobTarget !== null}
        onClose={() => setDobTarget(null)}
        title="Correct date of birth"
        footer={
          <>
            <button className="btn btn-ghost" onClick={() => setDobTarget(null)}>Cancel</button>
            <button className="btn btn-primary" onClick={saveDob} disabled={saving || !dobValue}>
              {saving ? 'Saving…' : 'Save date'}
            </button>
          </>
        }
      >
        <p style={{ marginTop: 0, color: 'var(--muted)' }}>
          For {dobTarget?.user_name} ({dobTarget?.email}). Use the date from their request in
          Support. It must make them at least 13; under 18 closes Connect to them.
        </p>
        <div className="field" style={{ marginBottom: 0 }}>
          <label htmlFor="dob-correction">Corrected date of birth</label>
          <input id="dob-correction" className="input" type="date" value={dobValue}
            max={new Date().toISOString().slice(0, 10)}
            onChange={e => setDobValue(e.target.value)} />
        </div>
      </Modal>

      <ConfirmDialog
        isOpen={deleteTarget !== null}
        title="Delete user"
        message={`Permanently delete ${deleteTarget?.user_name} (${deleteTarget?.email})? Their saved places will also be removed. This cannot be undone.`}
        confirmLabel="Delete user"
        onConfirm={confirmDelete}
        onCancel={() => setDeleteTarget(null)}
      />

      <ConfirmDialog
        isOpen={roleTarget !== null}
        title={roleTarget?.role === 'Admin' ? 'Give admin access' : 'Remove admin access'}
        message={!roleTarget ? '' : roleTarget.role === 'Admin'
          ? `Make ${roleTarget.user.user_name} (${roleTarget.user.email}) an admin? They will be able to read and change everything in this panel, including moderation decisions and deletion requests. The account has to be Active, and they sign in with a code emailed to that address.`
          : `Take admin access away from ${roleTarget.user.user_name} (${roleTarget.user.email}) and make them a ${roleTarget.role}? Their access ends straight away — the next screen they open here will refuse them.`}
        confirmLabel={roleTarget?.role === 'Admin' ? 'Give admin access' : 'Remove access'}
        onConfirm={() => {
          const asked = roleTarget;
          setRoleTarget(null);
          if (asked) applyRole(asked.user, asked.role);
        }}
        onCancel={() => setRoleTarget(null)}
      />
    </div>
  );
}
