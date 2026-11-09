import { useState } from 'react';
import axios from 'axios';
import { KeyRound, ShieldCheck, LogOut, Mail } from 'lucide-react';
import { api, errorMessage } from '../api';
import { auth } from '../auth';
import { useToast } from '../components/toast-context';

export function Settings() {
  const toast = useToast();
  const session = auth.get();

  const [current, setCurrent] = useState('');
  const [password, setPassword] = useState('');
  const [confirm, setConfirm] = useState('');
  const [saving, setSaving] = useState(false);

  const [loginEmail, setLoginEmail] = useState(session?.email ?? '');
  const [savingEmail, setSavingEmail] = useState(false);

  const changeLoginEmail = async () => {
    if (!session) return;
    const next = loginEmail.trim().toLowerCase();
    if (!next.includes('@') || !next.split('@')[1]?.includes('.')) {
      toast.error('Enter a valid email address');
      return;
    }
    if (next === session.email) {
      toast.error('That is already your login email');
      return;
    }
    setSavingEmail(true);
    try {
      const res = await api.changeLoginEmail(next);
      // The email is the session identity, so re-save with the fresh token.
      auth.save({ user_name: session.user_name, email: res.email, role: session.role, token: res.token });
      toast.success('Login email updated — codes now go to ' + res.email);
    } catch (err) {
      toast.error(errorMessage(err, 'Failed to update login email'));
    } finally {
      setSavingEmail(false);
    }
  };

  const changePassword = async () => {
    if (!session) return;
    if (!current || !password || !confirm) {
      toast.error('All fields are required');
      return;
    }
    if (password.length < 6) {
      toast.error('New password must be at least 6 characters');
      return;
    }
    if (password !== confirm) {
      toast.error('New passwords do not match');
      return;
    }
    setSaving(true);
    try {
      // The backend verifies `current` against the stored hash and 401s if it
      // is wrong. Verifying by calling login() first, as this used to, spent an
      // attempt from the 8-per-5-minutes failure budget on every typo.
      const res = await api.resetPassword(session.email, current, password);
      // The change revoked the old token, so this tab is holding a dead one
      // until the replacement is stored. Without this the very next protected
      // request 401s and the interceptor signs the admin out -- immediately
      // after they entered their current password correctly, which reads as
      // the change having failed. The login-email change beside this one has
      // always re-saved its token; this path was simply missed.
      auth.save({ ...session, token: res.token });
      toast.success('Password updated successfully');
      setCurrent('');
      setPassword('');
      setConfirm('');
    } catch (err) {
      if (axios.isAxiosError(err) && err.response?.status === 401) {
        toast.error('Current password is incorrect');
      } else {
        toast.error(errorMessage(err, 'Failed to update password'));
      }
    } finally {
      setSaving(false);
    }
  };

  return (
    <div>
      <div className="page-header">
        <div>
          <h1>Settings</h1>
          <p>Manage your admin account and security.</p>
        </div>
      </div>

      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(320px, 1fr))', gap: 16, maxWidth: 900 }}>
        <div className="panel">
          <div className="panel-head">
            <h2 style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
              <ShieldCheck size={18} style={{ color: 'var(--success)' }} /> Account
            </h2>
          </div>
          <div className="panel-body">
            <div style={{ display: 'flex', alignItems: 'center', gap: 14, marginBottom: 20 }}>
              <div className="avatar" style={{ width: 52, height: 52, fontSize: '1.2rem' }}>
                {(session?.user_name || 'A').charAt(0).toUpperCase()}
              </div>
              <div>
                <div style={{ fontWeight: 700, fontSize: '1rem' }}>{session?.user_name}</div>
                <div style={{ color: 'var(--muted)', fontSize: '0.85rem' }}>{session?.email}</div>
              </div>
            </div>
            <div className="field">
              <label>Role</label>
              <div><span className="badge badge-accent">{session?.role}</span></div>
            </div>
            {/* "everywhere", not "of admin panel": signing out revokes the
                session server-side by bumping the account's token version,
                which ends every session it has — a second dashboard, and the
                GoYo app if this address is signed in there. A token carries
                no device identity, so it cannot be narrower than that, and
                the label should not imply it is. */}
            <button className="btn btn-ghost" onClick={() => api.signOut()}>
              <LogOut size={15} /> Log out everywhere
            </button>
          </div>
        </div>

        <div className="panel">
          <div className="panel-head">
            <h2 style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
              <KeyRound size={18} style={{ color: 'var(--accent-hover)' }} /> Change password
            </h2>
          </div>
          <div className="panel-body">
            <div className="field">
              <label>Current password</label>
              <input
                type="password"
                className="input"
                value={current}
                onChange={e => setCurrent(e.target.value)}
                autoComplete="current-password"
              />
            </div>
            <div className="field">
              <label>New password</label>
              <input
                type="password"
                className="input"
                value={password}
                onChange={e => setPassword(e.target.value)}
                autoComplete="new-password"
              />
            </div>
            <div className="field">
              <label>Confirm new password</label>
              <input
                type="password"
                className="input"
                value={confirm}
                onChange={e => setConfirm(e.target.value)}
                autoComplete="new-password"
              />
            </div>
            <button className="btn btn-primary" style={{ width: '100%' }} onClick={changePassword} disabled={saving}>
              {saving ? 'Updating…' : 'Update password'}
            </button>
          </div>
        </div>

        <div className="panel">
          <div className="panel-head">
            <h2 style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
              <Mail size={18} style={{ color: 'var(--accent-hover)' }} /> Login email
            </h2>
          </div>
          <div className="panel-body">
            <p style={{ color: 'var(--muted)', fontSize: '0.85rem', marginBottom: 14 }}>
              The address you sign in with — sign-in codes are emailed here.
            </p>
            <div className="field">
              <label>Email address</label>
              <input
                type="email"
                className="input"
                value={loginEmail}
                onChange={e => setLoginEmail(e.target.value)}
                autoComplete="email"
              />
            </div>
            <button className="btn btn-primary" style={{ width: '100%' }} onClick={changeLoginEmail} disabled={savingEmail}>
              {savingEmail ? 'Updating…' : 'Update login email'}
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}
