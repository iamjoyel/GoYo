import { useCallback, useEffect, useMemo, useState } from 'react';
import { Search, ShieldCheck, ShieldAlert, Medal, UserPlus, Wallet } from 'lucide-react';
import { api, errorMessage } from '../api';
import type { CoinsResponse } from '../api';
import { useToast } from '../components/toast-context';

const EMPTY: CoinsResponse = {
  coins: [], vault: 0, total_minted: 0, vault_verified: true,
  awaiting_count: 0, signup_grant: 100,
};

/** The GoYo coin: a gold coin with a location pin in the middle. */
function GoldCoin({ size = 22 }: { size?: number }) {
  return (
    <svg width={size} height={size} viewBox="0 0 48 48" aria-label="GoYo coin">
      <defs>
        <radialGradient id="goldFace" cx="35%" cy="30%" r="80%">
          <stop offset="0%" stopColor="#FFE9A8" />
          <stop offset="55%" stopColor="#F5B301" />
          <stop offset="100%" stopColor="#C98B00" />
        </radialGradient>
      </defs>
      {/* coin body + rim */}
      <circle cx="24" cy="24" r="22" fill="url(#goldFace)" stroke="#8A5E00" strokeWidth="2" />
      <circle cx="24" cy="24" r="17" fill="none" stroke="#8A5E00" strokeWidth="1.4" opacity="0.55" />
      {/* location pin in the middle */}
      <path
        d="M24 13c-4.4 0-8 3.5-8 7.9 0 5.4 6.8 12.3 7.6 13.1a0.6 0.6 0 0 0 0.8 0c0.8-0.8 7.6-7.7 7.6-13.1 0-4.4-3.6-7.9-8-7.9z"
        fill="#8A5E00"
      />
      <circle cx="24" cy="20.6" r="3.1" fill="#FFE9A8" />
      {/* specular highlight */}
      <ellipse cx="16.5" cy="13.5" rx="6" ry="3.4" fill="#FFFFFF" opacity="0.35"
        transform="rotate(-28 16.5 13.5)" />
    </svg>
  );
}

export function Coins() {
  const toast = useToast();
  const [data, setData] = useState<CoinsResponse>(EMPTY);
  const [loading, setLoading] = useState(true);
  const [query, setQuery] = useState('');

  const fetchCoins = useCallback(() => {
    api.getCoins()
      .then(setData)
      .catch(err => toast.error(errorMessage(err, 'Failed to load coins')))
      .finally(() => setLoading(false));
  }, [toast]);

  useEffect(fetchCoins, [fetchCoins]);

  const rows = data.coins;
  const filtered = useMemo(() => {
    const q = query.trim().toLowerCase();
    if (!q) return rows;
    return rows.filter(r =>
      r.user_name.toLowerCase().includes(q) || r.email.toLowerCase().includes(q));
  }, [rows, query]);

  const inWallets = useMemo(() => rows.reduce((s, r) => s + r.coins, 0), [rows]);
  const tampered = useMemo(
    () => rows.filter(r => !r.verified).length + (data.vault_verified ? 0 : 1),
    [rows, data.vault_verified]);

  const rankColor = (rank: number) =>
    rank === 1 ? '#F5B301' : rank === 2 ? '#9AA3B2' : rank === 3 ? '#CD7F32' : 'var(--muted)';

  return (
    <div>
      <div className="page-header">
        <div>
          <h1 style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
            <GoldCoin size={28} /> GoYo Coins
          </h1>
          <p>
            {data.signup_grant} coins mint into the main vault per account created;
            travellers earn 5 per level from the vault. Hidden from users — sealed server-side.
          </p>
        </div>
      </div>

      {/* Vault empty + travellers waiting: how new coins get generated. */}
      {data.awaiting_count > 0 && (
        <div style={{
          display: 'flex', alignItems: 'center', gap: 10, marginBottom: 16,
          padding: '12px 16px', borderRadius: 10,
          background: 'rgba(245,179,1,0.12)', border: '1px solid rgba(245,179,1,0.4)',
        }}>
          <UserPlus size={18} style={{ color: '#F5B301', flexShrink: 0 }} />
          <div style={{ fontSize: '0.86rem' }}>
            <strong>{data.awaiting_count}</strong> payout{data.awaiting_count === 1 ? '' : 's'} pending —
            no coins available in the vault. <strong>Create an account or refer a friend to
            generate coins.</strong>
          </div>
        </div>
      )}

      {/* Summary tiles */}
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(190px, 1fr))', gap: 14, marginBottom: 18 }}>
        <div className="panel" style={{ padding: 16, display: 'flex', alignItems: 'center', gap: 12 }}>
          <div style={{ width: 44, height: 44, borderRadius: 12, display: 'grid', placeItems: 'center', background: 'rgba(245,179,1,0.14)' }}>
            <GoldCoin size={30} />
          </div>
          <div>
            <div style={{ fontSize: '1.4rem', fontWeight: 800 }}>{data.vault.toLocaleString()}</div>
            <div style={{ fontSize: '0.8rem', color: 'var(--muted)' }}>
              Main vault (of {data.total_minted.toLocaleString()} minted)
            </div>
          </div>
        </div>
        <div className="panel" style={{ padding: 16, display: 'flex', alignItems: 'center', gap: 12 }}>
          <div style={{ width: 44, height: 44, borderRadius: 12, display: 'grid', placeItems: 'center', background: 'rgba(34,197,94,0.14)' }}>
            <Wallet size={22} style={{ color: '#22C55E' }} />
          </div>
          <div>
            <div style={{ fontSize: '1.4rem', fontWeight: 800 }}>{inWallets.toLocaleString()}</div>
            <div style={{ fontSize: '0.8rem', color: 'var(--muted)' }}>In traveller wallets</div>
          </div>
        </div>
        <div className="panel" style={{ padding: 16, display: 'flex', alignItems: 'center', gap: 12 }}>
          <div style={{ width: 44, height: 44, borderRadius: 12, display: 'grid', placeItems: 'center', background: data.awaiting_count > 0 ? 'rgba(245,179,1,0.14)' : 'rgba(99,102,241,0.14)' }}>
            <UserPlus size={22} style={{ color: data.awaiting_count > 0 ? '#F5B301' : 'var(--accent, #6366F1)' }} />
          </div>
          <div>
            <div style={{ fontSize: '1.4rem', fontWeight: 800 }}>{data.awaiting_count}</div>
            <div style={{ fontSize: '0.8rem', color: 'var(--muted)' }}>Pending payouts</div>
          </div>
        </div>
        <div className="panel" style={{ padding: 16, display: 'flex', alignItems: 'center', gap: 12 }}>
          <div style={{ width: 44, height: 44, borderRadius: 12, display: 'grid', placeItems: 'center', background: tampered > 0 ? 'rgba(220,38,38,0.14)' : 'rgba(34,197,94,0.14)' }}>
            {tampered > 0
              ? <ShieldAlert size={22} style={{ color: 'var(--danger)' }} />
              : <ShieldCheck size={22} style={{ color: '#22C55E' }} />}
          </div>
          <div>
            <div style={{ fontSize: '1.4rem', fontWeight: 800 }}>{tampered}</div>
            <div style={{ fontSize: '0.8rem', color: 'var(--muted)' }}>Tampered seals</div>
          </div>
        </div>
      </div>

      <div className="panel">
        <div className="panel-head">
          <h2>Traveller wallets</h2>
          <div className="input-icon-wrap" style={{ width: 260, maxWidth: '50%' }}>
            <Search size={15} />
            <input className="input" placeholder="Search travellers…" value={query} onChange={e => setQuery(e.target.value)} />
          </div>
        </div>

        {loading ? (
          <div className="spinner" />
        ) : filtered.length === 0 ? (
          <div className="empty-state">
            <GoldCoin size={32} />
            <p>{rows.length === 0 ? 'No wallets yet.' : 'No travellers match your search.'}</p>
          </div>
        ) : (
          filtered.map(item => (
            <div key={item.email} className="list-row">
              <div style={{ width: 34, textAlign: 'center', fontWeight: 800, color: rankColor(item.rank) }}>
                {item.rank <= 3 ? <Medal size={18} style={{ color: rankColor(item.rank) }} /> : `#${item.rank}`}
              </div>
              <div className="grow" style={{ marginLeft: 6 }}>
                <div className="title" style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                  {item.user_name}
                  {item.awaiting_coins && (
                    <span className="badge" style={{ background: 'var(--warning, #F5B301)', color: '#000', fontSize: '0.68rem' }}>
                      pending
                    </span>
                  )}
                  {item.status === 'Deleted' && (
                    <span className="badge" style={{ background: 'var(--muted)', color: '#fff', fontSize: '0.68rem' }}>
                      deleted
                    </span>
                  )}
                  {!item.verified && (
                    <span className="badge" style={{ background: 'var(--danger)', color: '#fff', fontSize: '0.68rem' }}>
                      tampered
                    </span>
                  )}
                </div>
                <div className="sub">{item.email} · {item.level} level{item.level === 1 ? '' : 's'} paid</div>
              </div>
              <div style={{ display: 'flex', alignItems: 'center', gap: 7, fontWeight: 800, color: '#F5B301' }}>
                <GoldCoin size={18} /> {item.coins.toLocaleString()}
              </div>
            </div>
          ))
        )}
      </div>
    </div>
  );
}
