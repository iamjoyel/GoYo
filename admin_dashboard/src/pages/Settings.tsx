import { useState } from 'react';
import type { FormEvent } from 'react';
import axios from 'axios';
import { KeyRound, ShieldCheck, LogOut, Mail, SlidersHorizontal } from 'lucide-react';
import { Link } from 'react-router-dom';
import { api, errorMessage } from '../api';
import { auth } from '../auth';
import type { AdminSession } from '../auth';
import { Modal } from '../components/Modal';
import { useToast } from '../components/toast-context';

type EmailStage = 'address' | 'current' | 'new' | 'done';

/**
 * Moving the login address, one mailbox at a time.
 *
 * This was a text box and a button: one call on the dashboard session moved
 * the address sign-in codes go to, so anyone holding the session could point
 * them at a mailbox of their own and stay in after the session ran out. Now a
 * code from the CURRENT mailbox comes first, then one from the NEW mailbox,
 * and only that last step changes anything. It also ends every session of the
 * account, so the dialog finishes on a step that signs this tab out rather
 * than pretending the tab is still signed in.
 *
 * Errors stay inside the dialog (role="alert"), beside the box they are about.
 * A wrong code is a 400, which the response interceptor leaves alone, and the
 * stored session is never touched before the last step.
 */
function LoginEmailDialog({ session, isOpen, onClose }: {
  session: AdminSession;
  isOpen: boolean;
  onClose: () => void;
}) {
  const [stage, setStage] = useState<EmailStage>('address');
  const [newEmail, setNewEmail] = useState('');
  const [code, setCode] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  const startOver = () => {
    setStage('address');
    setCode('');
    setError('');
  };

  const close = () => {
    // Not mid-request: the answer would land on a closed dialog, and a confirm
    // that lands there has already signed every session out. The calls carry
    // a timeout, so this can never leave the dialog stuck open.
    if (busy) return;
    // Once it is done every session is over: there is no tab to go back to.
    if (stage === 'done') {
      auth.logout();
      return;
    }
    startOver();
    setNewEmail('');
    onClose();
  };

  const run = async (step: () => Promise<void>) => {
    setBusy(true);
    setError('');
    try {
      await step();
    } catch (err) {
      setError(errorMessage(err, 'Something went wrong. Try again.'));
    } finally {
      setBusy(false);
    }
  };

  const next = () => {
    if (busy) return;
    if (stage === 'address') {
      const typed = newEmail.trim().toLowerCase();
      if (!typed.includes('@') || !typed.split('@')[1]?.includes('.')) {
        setError('Enter a valid email address');
        return;
      }
      if (typed === session.email.toLowerCase()) {
        setError('That is already your sign-in address');
        return;
      }
      void run(async () => {
        const res = await api.startLoginEmailChange(typed);
        setNewEmail(res.new_email);
        setCode('');
        setStage('current');
      });
    } else if (stage === 'current') {
      void run(async () => {
        await api.verifyLoginEmailCurrent(newEmail, code.trim());
        setCode('');
        setStage('new');
      });
    } else if (stage === 'new') {
      void run(async () => {
        await api.confirmLoginEmailChange(newEmail, code.trim());
        setCode('');
        setStage('done');
      });
    } else {
      auth.logout();
    }
  };

  const submit = (e: FormEvent) => {
    e.preventDefault();
    next();
  };

  const codeTo = stage === 'current' ? session.email : newEmail;
  const primary = {
    address: busy ? 'Sending…' : 'Email a code',
    current: busy ? 'Checking…' : 'Verify',
    new: busy ? 'Changing…' : 'Confirm and sign out',
    done: 'Sign in again',
  }[stage];

  return (
    <Modal
      isOpen={isOpen}
      onClose={close}
      title="Change login email"
      footer={
        <>
          {stage === 'current' || stage === 'new' ? (
            <button className="btn btn-ghost" onClick={startOver} disabled={busy}>Start over</button>
          ) : stage === 'address' ? (
            <button className="btn btn-ghost" onClick={close} disabled={busy}>Cancel</button>
          ) : null}
          <button className="btn btn-primary" onClick={next} disabled={busy}>{primary}</button>
        </>
      }
    >
      <form onSubmit={submit} noValidate>
        {stage === 'address' && (
          <>
            <p style={{ color: 'var(--muted)', fontSize: '0.85rem', marginBottom: 14 }}>
              A code goes to {session.email} first, then one to the new address.
              Nothing changes until both are entered.
            </p>
            <div className="field">
              <label htmlFor="login-email-new">New email address</label>
              <input
                id="login-email-new"
                type="email"
                className="input"
                value={newEmail}
                onChange={e => setNewEmail(e.target.value)}
                autoComplete="email"
              />
            </div>
          </>
        )}
        {(stage === 'current' || stage === 'new') && (
          <>
            <p style={{ color: 'var(--muted)', fontSize: '0.85rem', marginBottom: 14 }}>
              {stage === 'current'
                ? `To confirm it is you, enter the 6-digit code emailed to ${session.email}. The email names ${newEmail} as the new address.`
                : `Now enter the code emailed to ${newEmail}. Confirming signs you out everywhere, including here.`}
            </p>
            <div className="field" key={stage}>
              <label htmlFor="login-email-code">Code sent to {codeTo}</label>
              <input
                id="login-email-code"
                className="input"
                value={code}
                onChange={e => setCode(e.target.value)}
                inputMode="numeric"
                autoComplete="one-time-code"
                maxLength={6}
              />
            </div>
          </>
        )}
        {stage === 'done' && (
          <>
            <p style={{ marginBottom: 10 }}>
              Your sign-in address is now {newEmail}. Every session was signed out, this one included.
            </p>
            <p style={{ color: 'var(--muted)', fontSize: '0.85rem' }}>Sign in again with {newEmail}.</p>
          </>
        )}
        {error && (
          <p role="alert" style={{ color: 'var(--danger)', fontSize: '0.85rem', marginTop: 10 }}>
            {error}
          </p>
        )}
      </form>
    </Modal>
  );
}


export function Settings() {
  const toast = useToast();
  const session = auth.get();

  const [current, setCurrent] = useState('');
  const [password, setPassword] = useState('');
  const [confirm, setConfirm] = useState('');
  const [saving, setSaving] = useState(false);

  const [changingEmail, setChangingEmail] = useState(false);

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
      // the change having failed. (The login-email change beside this one
      // returns no token on purpose: it signs every session out.)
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
              <label>Current address</label>
              <div style={{ fontWeight: 600 }}>{session?.email}</div>
            </div>
            <button className="btn btn-primary" style={{ width: '100%' }} onClick={() => setChangingEmail(true)} disabled={!session}>
              Change login email
            </button>
          </div>
        </div>

        <div className="panel">
          <div className="panel-head">
            <h2 style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
              <SlidersHorizontal size={18} style={{ color: 'var(--accent-hover)' }} /> Moderation setup
            </h2>
          </div>
          <div className="panel-body">
            <p style={{ color: 'var(--muted)', fontSize: '0.85rem', marginBottom: 14 }}>
              The reasons a traveller can report a photo, and the names support messages go out
              under. Changing either needs a Super Admin; every admin may read them.
            </p>
            {/* A router Link, not a plain anchor: an href here would be a
                full document navigation, which in this single-page panel
                means tearing down the whole app and re-fetching /me, the
                nav and every open page's data to move between two screens
                that are already loaded. */}
            {/* textDecoration, because nothing in the stylesheet strips a
                link's underline and `.btn` was written for buttons. */}
            <Link
              className="btn btn-primary"
              style={{ width: '100%', textDecoration: 'none' }}
              to="/settings/moderation"
            >
              Open moderation setup
            </Link>
          </div>
        </div>
      </div>
      {session && (
        <LoginEmailDialog session={session} isOpen={changingEmail} onClose={() => setChangingEmail(false)} />
      )}
    </div>
  );
}
