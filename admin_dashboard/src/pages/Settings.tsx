import { useState } from 'react';
import axios from 'axios';
import { KeyRound, ShieldCheck, LogOut } from 'lucide-react';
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
      // Verify the current password before resetting it
      await api.login(session.email, current);
      await api.resetPassword(session.email, password);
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
            <button className="btn btn-ghost" onClick={() => auth.logout()}>
              <LogOut size={15} /> Log out of admin panel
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
      </div>
    </div>
  );
}
