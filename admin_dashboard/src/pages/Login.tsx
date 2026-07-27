import { useState } from 'react';
import type { FormEvent } from 'react';
import { Lock, Mail, KeyRound, ArrowLeft } from 'lucide-react';
import { api, errorMessage } from '../api';
import { auth } from '../auth';
import type { AdminUser } from '../api';

interface LoginProps {
  onLogin: () => void;
}

export default function Login({ onLogin }: LoginProps) {
  const [mode, setMode] = useState<'code' | 'password'>('code');
  const [step, setStep] = useState<'email' | 'code'>('email');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [code, setCode] = useState('');
  const [error, setError] = useState('');
  const [info, setInfo] = useState('');
  const [loading, setLoading] = useState(false);

  const enter = (user: AdminUser) => {
    if (user.role !== 'Admin') {
      setError('This account does not have admin access.');
      return;
    }
    auth.save({
      user_name: user.user_name,
      email: user.email,
      role: user.role,
      token: user.token ?? '',
    });
    onLogin();
  };

  const doSendCode = async () => {
    setError(''); setInfo(''); setLoading(true);
    try {
      await api.requestCode(email);
      setStep('code');
      setInfo(`If ${email} can sign in, a 6-digit code is on its way. It expires in 10 minutes.`);
    } catch (err) {
      setError(errorMessage(err, 'Could not send a code. Is the backend reachable?'));
    } finally {
      setLoading(false);
    }
  };

  const sendCode = (e: FormEvent) => {
    e.preventDefault();
    doSendCode();
  };

  const verify = async (e: FormEvent) => {
    e.preventDefault();
    setError(''); setLoading(true);
    try {
      enter(await api.verifyCode(email, code.trim()));
    } catch (err) {
      setError(errorMessage(err, 'Invalid or expired code.'));
    } finally {
      setLoading(false);
    }
  };

  const passwordLogin = async (e: FormEvent) => {
    e.preventDefault();
    setError(''); setLoading(true);
    try {
      enter(await api.login(email, password));
    } catch (err) {
      setError(errorMessage(err, 'Network error. Make sure the backend is running.'));
    } finally {
      setLoading(false);
    }
  };

  const resetToEmail = () => {
    setStep('email'); setCode(''); setError(''); setInfo('');
  };

  return (
    <div className="login-wrap">
      <div className="login-card">
        <div className="login-brand">
          <div className="brand-mark">G</div>
          <div>
            <div className="brand-name">GoYo Admin</div>
            <div className="brand-sub">Control Panel</div>
          </div>
        </div>

        <h1 style={{ marginBottom: 6 }}>Welcome back</h1>
        <p style={{ fontSize: '0.875rem', marginBottom: 24 }}>
          {mode === 'code'
            ? (step === 'email'
                ? 'Enter your admin email and we’ll send you a sign-in code.'
                : 'Enter the 6-digit code we emailed you.')
            : 'Sign in with your admin password.'}
        </p>

        {error && <div className="login-error">{error}</div>}
        {info && !error && (
          <div className="login-error" style={{ background: 'rgba(16,185,129,0.12)', color: 'var(--success)', borderColor: 'rgba(16,185,129,0.35)' }}>
            {info}
          </div>
        )}

        {/* ── Email-code flow ── */}
        {mode === 'code' && step === 'email' && (
          <form onSubmit={sendCode}>
            <div className="field">
              <label htmlFor="email">Admin email</label>
              <div className="input-icon-wrap">
                <Mail size={16} />
                <input
                  id="email" type="email" className="input" value={email}
                  onChange={e => setEmail(e.target.value)}
                  placeholder="admin@goyo.com" autoComplete="username" required
                />
              </div>
            </div>
            <button type="submit" className="btn btn-primary" style={{ width: '100%', marginTop: 8 }} disabled={loading}>
              {loading ? 'Sending code…' : 'Send sign-in code'}
            </button>
          </form>
        )}

        {mode === 'code' && step === 'code' && (
          <form onSubmit={verify}>
            <div className="field">
              <label htmlFor="code">Sign-in code</label>
              <div className="input-icon-wrap">
                <KeyRound size={16} />
                <input
                  id="code" type="text" inputMode="numeric" className="input" value={code}
                  onChange={e => setCode(e.target.value.replace(/\D/g, '').slice(0, 6))}
                  placeholder="123456" autoComplete="one-time-code"
                  style={{ letterSpacing: '0.35em', fontWeight: 700 }} required
                />
              </div>
            </div>
            <button type="submit" className="btn btn-primary" style={{ width: '100%', marginTop: 8 }} disabled={loading || code.length < 6}>
              {loading ? 'Verifying…' : 'Verify & sign in'}
            </button>
            <div style={{ display: 'flex', justifyContent: 'space-between', marginTop: 14 }}>
              <button type="button" className="link-btn" onClick={resetToEmail}>
                <ArrowLeft size={13} /> Change email
              </button>
              <button type="button" className="link-btn" onClick={doSendCode} disabled={loading}>
                Resend code
              </button>
            </div>
          </form>
        )}

        {/* ── Password fallback ── */}
        {mode === 'password' && (
          <form onSubmit={passwordLogin}>
            <div className="field">
              <label htmlFor="email">Email</label>
              <div className="input-icon-wrap">
                <Mail size={16} />
                <input
                  id="email" type="email" className="input" value={email}
                  onChange={e => setEmail(e.target.value)}
                  placeholder="admin@goyo.com" autoComplete="username" required
                />
              </div>
            </div>
            <div className="field">
              <label htmlFor="password">Password</label>
              <div className="input-icon-wrap">
                <Lock size={16} />
                <input
                  id="password" type="password" className="input" value={password}
                  onChange={e => setPassword(e.target.value)}
                  placeholder="••••••••" autoComplete="current-password" required
                />
              </div>
            </div>
            <button type="submit" className="btn btn-primary" style={{ width: '100%', marginTop: 8 }} disabled={loading}>
              {loading ? 'Signing in…' : 'Sign in'}
            </button>
          </form>
        )}

        {/* ── Mode toggle ── */}
        <div style={{ textAlign: 'center', marginTop: 20, fontSize: '0.85rem' }}>
          {mode === 'code' ? (
            <button type="button" className="link-btn" onClick={() => { setMode('password'); setError(''); setInfo(''); }}>
              Use password instead
            </button>
          ) : (
            <button type="button" className="link-btn" onClick={() => { setMode('code'); setStep('email'); setError(''); setInfo(''); }}>
              Sign in with an email code
            </button>
          )}
        </div>
      </div>
    </div>
  );
}
