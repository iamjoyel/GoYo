import { useCallback, useEffect, useMemo, useState } from 'react';
import { Megaphone, MessageSquare, Send } from 'lucide-react';
import { api, errorMessage, type SupportThread } from '../api';
import { useToast } from '../components/toast-context';

/** Time-ago for an ISO timestamp, matching the other admin pages. */
const timeAgo = (iso: string) => {
  if (!iso) return '—';
  const then = new Date(iso).getTime();
  if (Number.isNaN(then)) return iso;
  const mins = Math.floor((Date.now() - then) / 60000);
  if (mins < 1) return 'just now';
  if (mins < 60) return `${mins}m ago`;
  const hrs = Math.floor(mins / 60);
  if (hrs < 24) return `${hrs}h ago`;
  return `${Math.floor(hrs / 24)}d ago`;
};

/**
 * Support inbox.
 *
 * The app's Get help screen promises a reply, so this is the other half of
 * that promise: one thread per traveller, unanswered ones first, and a reply
 * box that marks their questions answered when it sends.
 */
export default function Support() {
  const toast = useToast();
  const [threads, setThreads] = useState<SupportThread[]>([]);
  const [waiting, setWaiting] = useState(0);
  const [selected, setSelected] = useState<string | null>(null);
  const [reply, setReply] = useState('');
  const [loading, setLoading] = useState(true);
  const [sending, setSending] = useState(false);

  // Broadcast notice — pinned in the app's notification centre until the
  // traveller clears it, so it is the channel for things people must not miss.
  const [noticeTitle, setNoticeTitle] = useState('');
  const [noticeBody, setNoticeBody] = useState('');
  const [noticeTo, setNoticeTo] = useState('');
  const [noticeSending, setNoticeSending] = useState(false);

  const sendNotice = async () => {
    const title = noticeTitle.trim();
    if (!title) return;
    // This reaches every traveller at once and cannot be recalled, so it asks
    // first — a broadcast sent by a slipped click has no undo.
    const who = noticeTo.trim() ? noticeTo.trim() : 'EVERY traveller';
    if (!window.confirm(`Send "${title}" to ${who}?`)) return;
    setNoticeSending(true);
    try {
      const res = await api.sendNotice(title, noticeBody.trim(), noticeTo.trim());
      toast.success(`Notice sent to ${res.recipients} traveller(s)`);
      setNoticeTitle('');
      setNoticeBody('');
      setNoticeTo('');
    } catch (err) {
      toast.error(errorMessage(err, 'Could not send the notice'));
    } finally {
      setNoticeSending(false);
    }
  };

  // Promise chain rather than async/await, so the state updates land in a
  // callback instead of synchronously in whatever called this — the same shape
  // the other pages use, and what react-hooks/set-state-in-effect asks for.
  const load = useCallback(() => {
    api.supportThreads()
      .then(data => {
        setThreads(data.threads);
        setWaiting(data.waiting);
        setSelected(prev => prev ?? data.threads[0]?.email ?? null);
      })
      .catch(err => toast.error(errorMessage(err, 'Could not load support threads')))
      .finally(() => setLoading(false));
  }, [toast]);

  useEffect(() => {
    load();
    // Someone waiting on an answer should not depend on the admin refreshing.
    const timer = setInterval(load, 30000);
    return () => clearInterval(timer);
  }, [load]);

  // Unanswered first, then most recently active.
  const ordered = useMemo(
    () =>
      [...threads].sort(
        (a, b) =>
          (b.unread > 0 ? 1 : 0) - (a.unread > 0 ? 1 : 0) ||
          b.last_at.localeCompare(a.last_at),
      ),
    [threads],
  );
  const active = ordered.find(t => t.email === selected) ?? null;

  const send = async () => {
    const text = reply.trim();
    if (!text || !active || sending) return;
    setSending(true);
    try {
      await api.supportReply(active.email, text);
      setReply('');
      toast.success('Reply sent');
      await load();
    } catch (err) {
      toast.error(errorMessage(err, 'Could not send the reply'));
    } finally {
      setSending(false);
    }
  };

  return (
    // No wrapper .page here: Layout already renders one, and nesting them
    // applied the gutter twice — most visible on a phone, where it was eating
    // 32px of a 375px screen. The header class is .page-header like every
    // other page; .page-head was never defined and styled nothing.
    <div>
      <div className="page-header">
        <div>
        <h1>
          <MessageSquare size={20} style={{ verticalAlign: -3, marginRight: 8 }} />
          Support
        </h1>
        <p>
          {waiting === 0
            ? 'No questions waiting for a reply.'
            : `${waiting} conversation${waiting === 1 ? '' : 's'} waiting for a reply.`}
        </p>
        </div>
      </div>

      <div className="panel" style={{ marginBottom: 16 }}>
        <div className="panel-head">
          <h2>
            <Megaphone size={16} style={{ verticalAlign: -3, marginRight: 7 }} />
            Send a notice
          </h2>
          <span style={{ fontSize: 12, color: 'var(--muted)' }}>
            Stays pinned in the app until the traveller clears it
          </span>
        </div>
        <div className="panel-body" style={{ display: 'grid', gap: 8 }}>
          <input
            className="input"
            value={noticeTitle}
            onChange={e => setNoticeTitle(e.target.value)}
            placeholder="Title — e.g. Scheduled maintenance on Sunday"
            maxLength={120}
          />
          <textarea
            className="input"
            value={noticeBody}
            onChange={e => setNoticeBody(e.target.value)}
            placeholder="Details (optional)"
            rows={2}
            maxLength={600}
          />
          <div style={{ display: 'flex', gap: 8 }}>
            <input
              className="input"
              type="email"
              value={noticeTo}
              onChange={e => setNoticeTo(e.target.value)}
              placeholder="One traveller's email — leave blank to send to everyone"
            />
            <button className="btn btn-primary" onClick={sendNotice}
                    disabled={noticeSending || !noticeTitle.trim()}>
              {noticeSending ? 'Sending…' : 'Send notice'}
            </button>
          </div>
        </div>
      </div>

      {loading ? (
        <div className="empty-state" style={{ padding: 32 }}>Loading…</div>
      ) : ordered.length === 0 ? (
        <div className="empty-state" style={{ padding: 32 }}>
          No one has asked anything yet.
        </div>
      ) : (
        <div className="list-detail-cols">
          {/* Thread list */}
          <div className="panel panel-scroll">
            {ordered.map(t => (
              <button
                key={t.email}
                onClick={() => setSelected(t.email)}
                style={{
                  display: 'block', width: '100%', textAlign: 'left',
                  padding: '12px 14px', border: 'none', cursor: 'pointer',
                  // A <button> does not inherit the page's colour: it falls
                  // back to the UA default, which is black. Without this the
                  // thread names were black on the near-black panel — 1.15:1,
                  // i.e. invisible — and this list is how the page is
                  // navigated. The fallbacks below were also wrong: neither
                  // --panel-hover nor the teal exist as tokens here.
                  color: 'var(--text)',
                  font: 'inherit',
                  borderLeft: t.email === selected
                    ? '3px solid var(--accent)' : '3px solid transparent',
                  background: t.email === selected
                    ? 'var(--surface-3)' : 'transparent',
                }}
              >
                <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8 }}>
                  <strong style={{ fontSize: 13 }}>{t.user_name}</strong>
                  {t.unread > 0 && (
                    <span className="badge badge-danger" style={{ fontSize: 10 }}>
                      {t.unread}
                    </span>
                  )}
                </div>
                <div style={{ fontSize: 11, color: 'var(--muted)' }}>
                  {timeAgo(t.last_at)}
                </div>
              </button>
            ))}
          </div>

          {/* Conversation */}
          <div className="panel">
            {!active ? (
              <div className="empty-state" style={{ padding: 24 }}>
                Pick a conversation.
              </div>
            ) : (
              <>
                <div className="panel-head">
                  <h2>{active.user_name}</h2>
                  <span style={{ fontSize: 12, color: 'var(--muted)' }}>{active.email}</span>
                </div>
                <div className="panel-body panel-scroll-sm">
                  {active.messages.map((m, i) => (
                    <div
                      key={i}
                      style={{
                        display: 'flex',
                        justifyContent: m.sender === 'support' ? 'flex-end' : 'flex-start',
                        marginBottom: 8,
                      }}
                    >
                      <div
                        style={{
                          maxWidth: '78%', padding: '9px 13px', borderRadius: 14,
                          fontSize: 13, whiteSpace: 'pre-wrap',
                          // The dark teal text was picked for the #14b8a6
                          // fallback, but --accent is defined (and blue), so
                          // the fallback never applied and the real pairing
                          // was 3.8:1 at 13px. --accent is a mid blue: white
                          // on it is 3.68:1, still under AA, so the outgoing
                          // bubble takes the near-black page colour instead
                          // (5.25:1). --panel-hover is not a token either;
                          // --surface-3 is the panel's own raised surface.
                          background: m.sender === 'support'
                            ? 'var(--accent)' : 'var(--surface-3)',
                          color: m.sender === 'support' ? 'var(--bg)' : 'var(--text)',
                        }}
                      >
                        {m.text}
                        <div style={{ fontSize: 10, opacity: 0.7, marginTop: 4 }}>
                          {timeAgo(m.created_at)}
                        </div>
                      </div>
                    </div>
                  ))}
                </div>
                <div style={{ display: 'flex', gap: 8, padding: 12, borderTop: '1px solid var(--border,#e5e7eb)' }}>
                  <textarea
                    className="input"
                    value={reply}
                    onChange={e => setReply(e.target.value)}
                    placeholder="Write a reply…"
                    rows={2}
                    maxLength={2000}
                  />
                  <button className="btn btn-primary" onClick={send} disabled={sending || !reply.trim()}>
                    <Send size={15} style={{ verticalAlign: -2, marginRight: 6 }} />
                    {sending ? 'Sending…' : 'Send'}
                  </button>
                </div>
              </>
            )}
          </div>
        </div>
      )}
    </div>
  );
}
