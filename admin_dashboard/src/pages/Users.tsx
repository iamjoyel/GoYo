import { useCallback, useEffect, useRef, useState } from 'react';
import { Search, ShieldCheck, ShieldOff, Trash2, UserPlus, ChevronDown, CalendarDays } from 'lucide-react';
import { api, errorMessage } from '../api';
import type { AdminUser } from '../api';
import { Modal } from '../components/Modal';
import { ConfirmDialog } from '../components/ConfirmDialog';
import { useToast } from '../components/toast-context';
import { LoadError } from '../components/LoadError';
import { Pagination } from '../components/Pagination';
import { clampPage } from '../lib/pager';
import { usePerms } from '../components/perms-context';
import { ADMIN_ROLES, ROLE_LABELS, effectiveRole } from '../lib/permissions';
import { auth } from '../auth';

const PAGE_SIZE = 8;
const STATUS_FILTERS = ['All', 'Active', 'Suspended', 'Pending'];
const ROLES = ['User', 'Host', 'Admin'];

export function Users() {
  const toast = useToast();
  const session = auth.get();
  // Only `roles.manage` decides whether the panel-role picker is drawn at
  // all; the server checks the same permission on the route regardless.
  const { can } = usePerms();

  const [users, setUsers] = useState<AdminUser[]>([]);   // the page on screen
  const [total, setTotal] = useState(0);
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
  /** Only the newest request may write: a slow answer is for an older search. */
  const requestSeq = useRef(0);

  const fetchUsers = useCallback(() => {
    // No setState before the request: this runs straight from an effect, and
    // a synchronous set there cascades renders (react-hooks/set-state-in-effect).
    // Both outcomes settle the flag in their own callback instead.
    const seq = ++requestSeq.current;
    api.getUsers({
      page, page_size: PAGE_SIZE, q: query.trim(),
      status: statusFilter === 'All' ? '' : statusFilter,
    })
      .then(found => {
        if (seq !== requestSeq.current) return;
        setUsers(found.users);
        setTotal(found.total);
        setLoadError('');
        // Deleting the last account on the last page leaves that page empty.
        setPage(p => clampPage(p, found.total, PAGE_SIZE));
      })
      .catch(err => {
        if (seq !== requestSeq.current) return;
        // Remembered, not just toasted: the toast fades and the page would
        // then claim there are no users when the list simply never arrived.
        setLoadError(errorMessage(err, 'Failed to load users'));
        toast.error(errorMessage(err, 'Failed to load users'));
      })
      .finally(() => { if (seq === requestSeq.current) setLoading(false); });
  }, [page, query, statusFilter, toast]);

  // Typing waits for a pause before asking, as the Feedback search does.
  useEffect(() => {
    const debounce = setTimeout(fetchUsers, query ? 300 : 0);
    return () => clearTimeout(debounce);
  }, [fetchUsers, query]);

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

  /**
   * Set an Admin's PANEL role -- `admin_role`, the second and separate role
   * from `applyRole`'s account role above.
   *
   * No confirmation, and no checks of our own. The refusals that matter here
   * (your own row, the last Super Admin, an account that is not an Admin)
   * belong to the server, which is the only place that can count the
   * remaining Super Admins with their rows locked; re-deciding any of them
   * here would mean two answers that can disagree. So this asks, and then
   * reports whatever came back.
   *
   * On success the row is replaced by the one the server returned, rather
   * than being set to the value that was picked: what is on screen is then
   * what is stored. On failure nothing is touched at all -- the select is
   * driven from this state, so an untouched state re-renders it unchanged,
   * which is why nothing is set optimistically in the first place.
   */
  const changeAdminRole = (user: AdminUser, adminRole: string) => {
    api.setAdminRole(user.id, adminRole)
      .then(updated => {
        setUsers(rows => rows.map(row => (row.id === updated.id ? updated : row)));
        toast.success(`${updated.user_name} is now a ${ROLE_LABELS[effectiveRole(updated.admin_role)]}`);
      })
      .catch(err => toast.error(errorMessage(err, 'Could not change the panel role')));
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
        ) : users.length === 0 ? (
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
                {users.map(user => {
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
                        {/*
                          The panel role, under the account role and only
                          ever on an Admin -- it is what `admin_role` means,
                          and on anyone else the server answers "Make this
                          account an Admin first". Hidden without
                          `roles.manage` because a Read-only or Support Agent
                          admin would be 403'd on the route: a control that
                          can only fail is worse than no control.
                        */}
                        {user.role === 'Admin' && can('roles.manage') && (
                          <select
                            className="input"
                            style={{ width: 150, padding: '6px 10px', marginTop: 6,
                                     ...(isSelf ? { opacity: 0.5, cursor: 'not-allowed' } : {}) }}
                            aria-label={`Panel role for ${user.email}`}
                            // Shown but disabled on your own row, the way the
                            // rest of this page treats self-actions. The server
                            // refuses it ("You can't change your own role"), so
                            // an enabled control here could only ever fail --
                            // and hiding it outright would leave a Super Admin
                            // unable to see the role they are acting with.
                            disabled={isSelf}
                            title={isSelf ? "You can't change your own role" : undefined}
                            // `effectiveRole`, not the raw column: an Admin
                            // stored as null is a grandfathered Super Admin,
                            // and an empty select would read as "no role".
                            value={effectiveRole(user.admin_role)}
                            onChange={e => changeAdminRole(user, e.target.value)}
                          >
                            {ADMIN_ROLES.map(r => (
                              <option key={r} value={r}>{ROLE_LABELS[r]}</option>
                            ))}
                          </select>
                        )}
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
        {!loadError && (
          <Pagination page={page} pageSize={PAGE_SIZE} total={total} noun="user" onPage={setPage} />
        )}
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
          ? `Make ${roleTarget.user.user_name} (${roleTarget.user.email}) an admin? They start as a Read-only Admin: they can sign in here and look, and nothing more. A Super Admin gives them a role from this page when they need to do more than that. The account has to be Active, and they sign in with a code emailed to that address.`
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
