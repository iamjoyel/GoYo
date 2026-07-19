import { useState } from 'react';
import type { FormEvent } from 'react';
import { Lock, Mail } from 'lucide-react';
import { api, errorMessage } from '../api';
import { auth } from '../auth';

interface LoginProps {
  onLogin: () => void;
}

export default function Login({ onLogin }: LoginProps) {
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(false);

  const handleSubmit = async (e: FormEvent) => {
    e.preventDefault();
    setError('');
    setLoading(true);
    try {
      const user = await api.login(email, password);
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
    } catch (err) {
      setError(errorMessage(err, 'Network error. Make sure the backend is running.'));
    } finally {
      setLoading(false);
    }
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
        <p style={{ fontSize: '0.875rem', marginBottom: 24 }}>Sign in with your admin account to continue.</p>

        {error && <div className="login-error">{error}</div>}

        <form onSubmit={handleSubmit}>
          <div className="field">
            <label htmlFor="email">Email</label>
            <div className="input-icon-wrap">
              <Mail size={16} />
              <input
                id="email"
                type="email"
                className="input"
                value={email}
                onChange={e => setEmail(e.target.value)}
                placeholder="admin@goyo.com"
                autoComplete="username"
                required
              />
            </div>
          </div>
          <div className="field">
            <label htmlFor="password">Password</label>
            <div className="input-icon-wrap">
              <Lock size={16} />
              <input
                id="password"
                type="password"
                className="input"
                value={password}
                onChange={e => setPassword(e.target.value)}
                placeholder="••••••••"
                autoComplete="current-password"
                required
              />
            </div>
          </div>
          <button type="submit" className="btn btn-primary" style={{ width: '100%', marginTop: 8 }} disabled={loading}>
            {loading ? 'Signing in…' : 'Sign in'}
          </button>
        </form>
      </div>
    </div>
  );
}
