import { useCallback, useEffect, useRef, useState } from 'react';
import { Search } from 'lucide-react';
import { api, errorMessage } from '../api';
import type { CoinsResponse } from '../api';
import { useToast } from '../components/toast-context';
import { LoadError } from '../components/LoadError';
import { Pagination } from '../components/Pagination';

const PAGE_SIZE = 50;

const EMPTY: CoinsResponse = {
  coins: [], total: 0, in_wallets: 0, tampered: 0, vault: 0, total_minted: 0, vault_verified: true,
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
  const [page, setPage] = useState(1);
  const [loadError, setLoadError] = useState('');
  /** Only the newest request may write: a slow answer is for an older search. */
  const requestSeq = useRef(0);

  const fetchCoins = useCallback(() => {
    const seq = ++requestSeq.current;
    api.getCoins({ page, page_size: PAGE_SIZE, q: query.trim() })
      .then(d => { if (seq === requestSeq.current) { setData(d); setLoadError(''); } })
      .catch(err => {
        if (seq !== requestSeq.current) return;
        // Kept in state: an unreachable backend would otherwise show a vault
        // of 0 and "No wallets yet", which reads as a real ledger reading.
        setLoadError(errorMessage(err, 'Failed to load coins'));
        toast.error(errorMessage(err, 'Failed to load coins'));
      })
      .finally(() => { if (seq === requestSeq.current) setLoading(false); });
  }, [page, query, toast]);

  // Typing waits for a pause before asking, as the Feedback search does.
  useEffect(() => {
    const debounce = setTimeout(fetchCoins, query ? 300 : 0);
    return () => clearTimeout(debounce);
  }, [fetchCoins, query]);

  const tampered = data.tampered + (data.vault_verified ? 0 : 1);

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
          marginBottom: 16, padding: '12px 16px',
          borderRadius: 'var(--radius-sm)',
          border: '1px solid var(--border-strong)',
          borderLeft: '3px solid var(--warning)',
          fontSize: '0.86rem',
        }}>
          <strong>{data.awaiting_count}</strong> payout{data.awaiting_count === 1 ? '' : 's'} pending —
          no coins available in the vault. <strong>Create an account or refer a friend to
          generate coins.</strong>
        </div>
      )}

      {/* The vault balance leads — it is the number that decides whether a
          payout can happen at all. The rest are context for it. */}
      <div className="metric-row">
        <div className="metric metric-hero">
          <div className="metric-value">{data.vault.toLocaleString()}</div>
          <div className="metric-label" style={{ display: 'flex', alignItems: 'center', gap: 7 }}>
            <GoldCoin size={15} /> Main vault
          </div>
          <div className="metric-note">of {data.total_minted.toLocaleString()} minted lifetime</div>
        </div>
        <div className="metric">
          <div className="metric-value">{data.in_wallets.toLocaleString()}</div>
          <div className="metric-label">In traveller wallets</div>
        </div>
        <div className="metric">
          <div className={`metric-value${data.awaiting_count > 0 ? ' metric-warn' : ''}`}>
            {data.awaiting_count}
          </div>
          <div className="metric-label">Pending payouts</div>
        </div>
        <div className="metric">
          <div className={`metric-value${tampered > 0 ? ' metric-alert' : ''}`}>{tampered}</div>
          <div className="metric-label">Tampered seals</div>
        </div>
      </div>

      <div className="panel">
        <div className="panel-head">
          <h2>Traveller wallets</h2>
          <div className="input-icon-wrap" style={{ width: 260, maxWidth: '50%' }}>
            <Search size={15} />
            <input className="input" placeholder="Search travellers…" value={query} onChange={e => { setQuery(e.target.value); setPage(1); }} />
          </div>
        </div>

        {loading ? (
          <div className="spinner" />
        ) : loadError ? (
          <LoadError message={loadError} onRetry={() => { setLoading(true); fetchCoins(); }} />
        ) : data.coins.length === 0 ? (
          <div className="empty-state">
            <GoldCoin size={32} />
            <p>{query.trim() ? 'No travellers match your search.' : 'No wallets yet.'}</p>
          </div>
        ) : (
          // Keyed, so each page starts from its top.
          <div className="panel-scroll" key={page}>
          {data.coins.map(item => (
            <div key={item.email} className="list-row">
              {/* Plain rank numerals — the medals were three more colours
                  saying what the number beside them already said. */}
              <div style={{
                width: 34, textAlign: 'center', fontWeight: 700,
                color: 'var(--faint)', fontVariantNumeric: 'tabular-nums',
              }}>
                {item.rank}
              </div>
              <div className="grow" style={{ marginLeft: 6 }}>
                <div className="title" style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                  {item.user_name}
                  {item.awaiting_coins && <span className="badge badge-warning">pending</span>}
                  {item.status === 'Deleted' && <span className="badge badge-neutral">deleted</span>}
                  {!item.verified && <span className="badge badge-danger">tampered</span>}
                </div>
                <div className="sub">{item.email} · {item.level} level{item.level === 1 ? '' : 's'} paid</div>
              </div>
              {/* The coin stays as the brand cue; the figure reads in the same
                  weight as every other number in the panel. */}
              <div className="metric-value" style={{
                fontSize: '1rem', display: 'flex', alignItems: 'center', gap: 7,
              }}>
                <GoldCoin size={18} /> {item.coins.toLocaleString()}
              </div>
            </div>
          ))}
          </div>
        )}
        {!loading && !loadError && (
          <Pagination page={page} pageSize={PAGE_SIZE} total={data.total} noun="wallet" onPage={setPage} />
        )}
      </div>
    </div>
  );
}
