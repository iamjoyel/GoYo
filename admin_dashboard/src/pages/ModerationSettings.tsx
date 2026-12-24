import { useEffect, useRef, useState } from 'react';
import type { CSSProperties } from 'react';
import { Flag, MessageSquareText, MessagesSquare, Trash2 } from 'lucide-react';
import { api, CASE_PRIORITIES, errorMessage } from '../api';
import type { CasePriority, ReportCategory, SavedReply, SupportIdentity } from '../api';
import { ConfirmDialog } from '../components/ConfirmDialog';
import { LoadError } from '../components/LoadError';
import { usePerms } from '../components/perms-context';
import { useToast } from '../components/toast-context';

const QUIET: CSSProperties = { fontSize: 12, color: 'var(--muted)' };
const CELL_NOTE: CSSProperties = { ...QUIET, whiteSpace: 'nowrap' };

/**
 * The two lists the case-support feature reads but had no screen for: the
 * reasons a traveller can report a photo, and the names support messages go
 * out under. Both were seeded in code and could only be changed with SQL.
 *
 * Nothing here is optimistic. Every control sends its change and waits, and
 * what is on screen afterwards is the row the SERVER described in its answer.
 * A checkbox that moved itself and then failed would leave an admin reading a
 * list the server does not hold -- and on this screen that means believing a
 * reason is still offered to travellers when it is not.
 *
 * Nothing is ever deleted either, which is why there is no delete control
 * anywhere below: every photo report stores its category's `key` as the
 * report's `reason`, and every support message stores its sender's key. A
 * deleted row would leave old reports and old messages pointing at nothing,
 * so `enabled: false` retires one instead and the row stays to explain the
 * history.
 */
export function ModerationSettings() {
  const { can } = usePerms();
  // Reading both lists is `case.view`; every write is `settings.moderation`,
  // which only a Super Admin holds. So a Moderator or a Support Agent gets
  // the lists and no controls -- see the refusal below.
  const writable = can('settings.moderation');

  return (
    <div>
      <div className="page-header">
        <div>
          <h1>Inbox setup</h1>
          <p>Saved replies, the names messages go out under, and the reasons a traveller can report a photo.</p>
          {/* One line, not one per panel: both lists are behind the same
              permission, so saying it twice on one screen is noise -- the
              same reasoning the Moderation Centre uses for its notes box. */}
          {!writable && (
            <p style={{ ...QUIET, marginTop: 4 }}>
              Your admin role may read these lists but not change them.
            </p>
          )}
        </div>
      </div>

      <div style={{ display: 'grid', gap: 16, maxWidth: 1040 }}>
        <SavedRepliesPanel writable={writable} />
        <SupportIdentitiesPanel writable={writable} />
        <ReportCategoriesPanel writable={writable} />
      </div>
    </div>
  );
}

/**
 * Answers kept ready for the reply box.
 *
 * The one list here with a delete: a message keeps its own words, so nothing
 * points back at the reply it was written from.
 */
function SavedRepliesPanel({ writable }: { writable: boolean }) {
  const toast = useToast();
  const [rows, setRows] = useState<SavedReply[] | null>(null);
  const [loadError, setLoadError] = useState('');
  const [attempt, setAttempt] = useState(0);
  /** The one being written: a saved reply's id, 'new', or nothing. */
  const [editing, setEditing] = useState<number | 'new' | null>(null);
  const [form, setForm] = useState({ title: '', text: '' });
  const [busy, setBusy] = useState(false);
  const [deleting, setDeleting] = useState<SavedReply | null>(null);

  useEffect(() => {
    let live = true;
    api.savedReplies().then(
      list => { if (live) { setRows(list); setLoadError(''); } },
      (err: unknown) => { if (live) setLoadError(errorMessage(err, 'Could not load the saved replies')); },
    );
    return () => { live = false; };
  }, [attempt]);

  const run = (work: Promise<void>, failed: string) => {
    setBusy(true);
    work.catch(err => toast.error(errorMessage(err, failed))).finally(() => setBusy(false));
  };

  const save = () => {
    const body = { title: form.title.trim(), text: form.text.trim() };
    run((editing === 'new' ? api.addSavedReply(body) : api.updateSavedReply(editing!, body))
      .then(saved => {
        setRows(was => (editing === 'new' ? [...(was ?? []), saved]
          : (was ?? []).map(row => (row.id === saved.id ? saved : row))));
        setEditing(null);
      }), 'That reply was not saved');
  };

  const remove = (row: SavedReply) => {
    setDeleting(null);
    run(api.deleteSavedReply(row.id)
      .then(() => setRows(was => (was ?? []).filter(other => other.id !== row.id))),
    'That reply was not deleted');
  };

  const editor = (
    <div className="reply-editor">
      <div className="field">
        <label htmlFor="reply-title">Title</label>
        <input id="reply-title" className="input" value={form.title} maxLength={60} disabled={busy}
               onChange={e => setForm({ ...form, title: e.target.value })} />
      </div>
      <div className="field">
        <label htmlFor="reply-text">Reply</label>
        <textarea id="reply-text" className="input" rows={4} value={form.text} maxLength={2000}
                  disabled={busy} onChange={e => setForm({ ...form, text: e.target.value })} />
        <p style={{ ...QUIET, marginTop: 6 }}>
          Write {'{name}'} where the traveller&rsquo;s name should go. You can change the words before sending.
        </p>
      </div>
      <div style={{ display: 'flex', gap: 8 }}>
        <button className="btn btn-primary btn-sm" onClick={save}
                disabled={busy || form.title.trim().length < 2 || !form.text.trim()}>
          {busy ? 'Saving…' : 'Save reply'}
        </button>
        <button className="btn btn-ghost btn-sm" disabled={busy} onClick={() => setEditing(null)}>Cancel</button>
      </div>
    </div>
  );

  return (
    <div className="panel">
      <div className="panel-head">
        <h2 style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
          <MessageSquareText size={18} style={{ color: 'var(--accent-hover)' }} /> Saved replies
        </h2>
        {writable && rows !== null && !loadError && editing === null && (
          <button className="btn btn-primary btn-sm"
                  onClick={() => { setForm({ title: '', text: '' }); setEditing('new'); }}>
            New reply
          </button>
        )}
      </div>
      <div className="panel-body">
        {loadError ? <LoadError message={loadError} onRetry={() => setAttempt(n => n + 1)} />
          : rows === null ? <div className="spinner" /> : (<>
            {rows.length === 0 && editing === null && (
              <p style={QUIET}>No saved replies yet. They appear beside the reply box in the Inbox.</p>
            )}
            {rows.map(row => (editing === row.id ? <div key={row.id}>{editor}</div> : (
              <div key={row.id} className="reply-row">
                <div>
                  <strong>{row.title}</strong>
                  <p>{row.text}</p>
                </div>
                {writable && (<>
                  <button className="btn btn-ghost btn-sm" disabled={busy || editing !== null}
                          aria-label={`Edit ${row.title}`}
                          onClick={() => { setForm({ title: row.title, text: row.text }); setEditing(row.id); }}>
                    Edit
                  </button>
                  <button className="icon-btn danger" disabled={busy || editing !== null}
                          aria-label={`Delete ${row.title}`} onClick={() => setDeleting(row)}>
                    <Trash2 size={16} />
                  </button>
                </>)}
              </div>
            )))}
            {editing === 'new' && editor}
          </>)}
      </div>
      <ConfirmDialog isOpen={deleting !== null} title="Delete this saved reply?"
                     message={`“${deleting?.title ?? ''}” is taken off the list. Messages already sent keep their words.`}
                     confirmLabel="Delete" onConfirm={() => { if (deleting) remove(deleting); }}
                     onCancel={() => setDeleting(null)} />
    </div>
  );
}

/**
 * The reasons a photo can be reported.
 *
 * `key` is shown and is editable nowhere. It is derived from the first label
 * the category ever had and then frozen, because it is what every app build
 * sends and what every `photo_reports.reason` stores: renaming it would
 * orphan every report already filed under it. Relabelling is the supported
 * edit -- the label is what admins and travellers read, the key is what the
 * data points at -- and that holds for the six seeded reasons too, which is
 * all `seeded` means here: they shipped with photo reports. It is not a lock,
 * and it is not a licence to offer a delete button for them.
 */
function ReportCategoriesPanel({ writable }: { writable: boolean }) {
  const toast = useToast();
  const [rows, setRows] = useState<ReportCategory[] | null>(null);
  const [loadError, setLoadError] = useState('');
  const [attempt, setAttempt] = useState(0);
  /** Which load may write: a late answer never overwrites a newer one. */
  const loadSeq = useRef(0);
  /**
   * The keys being written, so each row's controls lock on its own.
   *
   * A SET and not one key: only the row being written is disabled, so a
   * second row stays clickable while the first is in flight -- and with one
   * slot the first answer's `finally` cleared the lock belonging to the
   * second, re-enabling a row whose own PATCH was still out. A further click
   * there then sent a value read off the row as it was BEFORE its answer,
   * and whichever landed last won, so the checkbox could settle on the
   * opposite of what was clicked last.
   */
  const [busy, setBusy] = useState<ReadonlySet<string>>(new Set());
  /** Labels being typed, by key. Absent means "read the server's". */
  const [typed, setTyped] = useState<Record<string, string>>({});
  const [form, setForm] = useState<{
    label: string; hides_photo: boolean; default_priority: CasePriority;
  }>({ label: '', hides_photo: false, default_priority: 'Normal' });
  const [adding, setAdding] = useState(false);

  useEffect(() => {
    const seq = ++loadSeq.current;
    api.reportCategories().then(
      list => {
        if (seq !== loadSeq.current) return;
        setRows(list);
        setLoadError('');
      },
      (err: unknown) => {
        if (seq !== loadSeq.current) return;
        // Held, not toasted: an empty table after a failed load would read as
        // "a photo cannot be reported for anything", which is never true.
        setLoadError(errorMessage(err, 'Could not load the report reasons'));
      },
    );
  }, [attempt]);

  /** Forget a half-typed label, so the row reads what the server holds. */
  const forget = (key: string) => setTyped(current => {
    const next = { ...current };
    delete next[key];
    return next;
  });

  const write = async (key: string, patch: {
    label?: string; hides_photo?: boolean; default_priority?: CasePriority; enabled?: boolean;
  }) => {
    setBusy(keys => new Set(keys).add(key));
    try {
      const fresh = await api.updateReportCategory(key, patch);
      setRows(current => current?.map(row => (row.key === key ? fresh : row)) ?? current);
      forget(key);
    } catch (err) {
      toast.error(errorMessage(err, 'That change was not saved'));
      // The typed label goes too. Leaving a refused rename on screen would
      // show the admin a label the server never accepted.
      forget(key);
    } finally {
      setBusy(keys => {
        const next = new Set(keys);
        next.delete(key);
        return next;
      });
    }
  };

  const add = async () => {
    const label = form.label.trim();
    // The route wants 2 to 60 characters and answers anything else with a
    // 400. This is not a second rule, only the same one said sooner, so the
    // admin is not told off by a round trip for an empty box.
    if (label.length < 2) {
      toast.error('A reason needs at least two characters');
      return;
    }
    setAdding(true);
    try {
      const made = await api.addReportCategory({
        label, hides_photo: form.hides_photo, default_priority: form.default_priority,
      });
      setRows(current => [...(current ?? []), made]);
      setForm({ label: '', hides_photo: false, default_priority: 'Normal' });
      toast.success(`Travellers can now report a photo as "${made.label}"`);
    } catch (err) {
      toast.error(errorMessage(err, 'The reason was not added'));
    } finally {
      setAdding(false);
    }
  };

  return (
    <div className="panel">
      <div className="panel-head">
        <h2 style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
          <Flag size={18} style={{ color: 'var(--accent-hover)' }} /> Report reasons
        </h2>
      </div>
      <div className="panel-body">
        <p style={{ ...QUIET, marginTop: 0 }}>
          What a traveller picks when they report a photo. “Hides the photo” means enough reports
          of that kind hold the photo until an admin has looked — a hold on the picture, never a
          penalty on whoever posted it. The priority is the one the case opens at.
        </p>

        {loadError ? (
          <LoadError message={loadError} onRetry={() => setAttempt(count => count + 1)} />
        ) : rows === null ? (
          <div className="spinner" />
        ) : rows.length === 0 ? (
          <div className="empty-state">No reasons yet. Add one and travellers can report a photo.</div>
        ) : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>Reason</th>
                  <th>Key</th>
                  <th>Hides the photo</th>
                  <th>Case opens at</th>
                  <th>Offered</th>
                  <th>Order</th>
                </tr>
              </thead>
              <tbody>
                {rows.map(row => {
                  const draft = typed[row.key] ?? row.label;
                  const working = busy.has(row.key);
                  return (
                    <tr key={row.key}>
                      <td>
                        {writable ? (
                          <div style={{ display: 'flex', alignItems: 'center', gap: 6 }}>
                            <input
                              className="input"
                              style={{ minWidth: 210 }}
                              aria-label={`Label for ${row.key}`}
                              value={draft}
                              maxLength={60}
                              disabled={working}
                              onChange={e => setTyped(
                                current => ({ ...current, [row.key]: e.target.value }),
                              )}
                            />
                            {/* Only once it differs: a Save that is always
                                there invites a pointless PATCH, and this way
                                an unsaved edit is visible as itself. */}
                            {draft !== row.label && (
                              <button
                                className="btn btn-sm btn-primary"
                                aria-label={`Save the label for ${row.key}`}
                                disabled={working}
                                onClick={() => void write(row.key, { label: draft.trim() })}
                              >
                                Save
                              </button>
                            )}
                          </div>
                        ) : row.label}
                        {row.seeded && (
                          <div
                            style={CELL_NOTE}
                            title="Shipped with photo reports. Its label can be changed like any other; no reason is ever deleted."
                          >
                            shipped with the feature
                          </div>
                        )}
                      </td>
                      <td><code style={CELL_NOTE}>{row.key}</code></td>
                      <td>
                        {writable ? (
                          <input
                            type="checkbox"
                            aria-label={`Hides the photo for ${row.key}`}
                            checked={row.hides_photo}
                            disabled={working}
                            onChange={e => void write(row.key, { hides_photo: e.target.checked })}
                          />
                        ) : row.hides_photo ? 'Yes' : 'No'}
                      </td>
                      <td>
                        {writable ? (
                          /* Cast because `<select>` hands back a plain string.
                             The options are CASE_PRIORITIES and nothing else
                             can be chosen; the route checks the value again
                             regardless, and an unknown one is its 400 to
                             give, not a rule for this page to re-state. */
                          <select
                            className="input"
                            style={{ width: 120 }}
                            aria-label={`Default priority for ${row.key}`}
                            value={row.default_priority}
                            disabled={working}
                            onChange={e => void write(
                              row.key, { default_priority: e.target.value as CasePriority },
                            )}
                          >
                            {CASE_PRIORITIES.map(p => <option key={p} value={p}>{p}</option>)}
                          </select>
                        ) : row.default_priority}
                      </td>
                      <td>
                        {writable ? (
                          <input
                            type="checkbox"
                            aria-label={`Offer ${row.key} to travellers`}
                            checked={row.enabled}
                            disabled={working}
                            onChange={e => void write(row.key, { enabled: e.target.checked })}
                          />
                        ) : row.enabled ? 'Yes' : 'No'}
                      </td>
                      <td style={CELL_NOTE}>{row.sort_order}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}

        {writable && !loadError && rows !== null && (
          <div style={{
            display: 'flex', alignItems: 'flex-end', gap: 12,
            flexWrap: 'wrap', marginTop: 14,
          }}>
            <div className="field" style={{ margin: 0 }}>
              <label htmlFor="new-reason">A new reason</label>
              <input
                id="new-reason"
                className="input"
                style={{ minWidth: 240 }}
                value={form.label}
                maxLength={60}
                disabled={adding}
                onChange={e => setForm({ ...form, label: e.target.value })}
              />
            </div>
            <div className="field" style={{ margin: 0 }}>
              <label htmlFor="new-reason-priority">Case opens at</label>
              <select
                id="new-reason-priority"
                className="input"
                style={{ width: 120 }}
                value={form.default_priority}
                disabled={adding}
                onChange={e => setForm(
                  { ...form, default_priority: e.target.value as CasePriority },
                )}
              >
                {CASE_PRIORITIES.map(p => <option key={p} value={p}>{p}</option>)}
              </select>
            </div>
            <label style={{ ...QUIET, display: 'flex', alignItems: 'center', gap: 6, cursor: 'pointer', paddingBottom: 9 }}>
              <input
                type="checkbox"
                checked={form.hides_photo}
                disabled={adding}
                onChange={e => setForm({ ...form, hides_photo: e.target.checked })}
              />
              Hides the photo
            </label>
            {/* No "switched on" box here: the route starts a new reason on,
                and adding one travellers cannot pick would be adding nothing.
                Its row above switches it off again if that is ever wanted. */}
            <button
              className="btn btn-primary"
              style={{ marginBottom: 2 }}
              disabled={adding}
              onClick={() => void add()}
            >
              {adding ? 'Adding…' : 'Add reason'}
            </button>
          </div>
        )}
      </div>
    </div>
  );
}

/**
 * The names support messages go out under.
 *
 * The key is frozen here for the same reason it is frozen above: every
 * message keeps the key of the sender it went out as, so a rename of the key
 * would leave old messages unattributable. The display name is the editable
 * part, and two senders may never share one -- a traveller could not tell
 * them apart -- which the route answers with a 409 in words worth repeating
 * verbatim.
 *
 * The default is not a box an admin can clear. Read against the route:
 * `is_default: false` on the default is a 400, `enabled: false` on the
 * default is a 400, and `is_default: true` on a sender that is switched off
 * is a 400 as well. So the default MOVES, and only to a sender already
 * switched on -- which is a radio group whose checked row is locked, not a
 * checkbox, and a switch that is locked on the default. Offering the two
 * controls the server refuses would be offering an admin a 400.
 */
function SupportIdentitiesPanel({ writable }: { writable: boolean }) {
  const toast = useToast();
  const [rows, setRows] = useState<SupportIdentity[] | null>(null);
  const [loadError, setLoadError] = useState('');
  const [attempt, setAttempt] = useState(0);
  const loadSeq = useRef(0);
  /** A set of keys, for the reason given on the panel above. */
  const [busy, setBusy] = useState<ReadonlySet<string>>(new Set());
  const [typed, setTyped] = useState<Record<string, string>>({});
  const [name, setName] = useState('');
  const [adding, setAdding] = useState(false);

  useEffect(() => {
    const seq = ++loadSeq.current;
    api.supportIdentities().then(
      list => {
        if (seq !== loadSeq.current) return;
        setRows(list);
        setLoadError('');
      },
      (err: unknown) => {
        if (seq !== loadSeq.current) return;
        setLoadError(errorMessage(err, 'Could not load the sender names'));
      },
    );
  }, [attempt]);

  const forget = (key: string) => setTyped(current => {
    const next = { ...current };
    delete next[key];
    return next;
  });

  const write = async (key: string, patch: {
    display_name?: string; enabled?: boolean; is_default?: boolean;
  }) => {
    setBusy(keys => new Set(keys).add(key));
    try {
      const fresh = await api.updateSupportIdentity(key, patch);
      setRows(current => current?.map(row => {
        if (row.key === key) return fresh;
        // The route clears every other default inside the same transaction,
        // so the old default has to stop reading as one here. Deduced from
        // the answer, not assumed before it: the server has already said yes
        // by the time this runs.
        return patch.is_default && row.is_default ? { ...row, is_default: false } : row;
      }) ?? current);
      forget(key);
    } catch (err) {
      toast.error(errorMessage(err, 'That change was not saved'));
      forget(key);
    } finally {
      setBusy(keys => {
        const next = new Set(keys);
        next.delete(key);
        return next;
      });
    }
  };

  const add = async () => {
    const wanted = name.trim();
    if (wanted.length < 2) {
      toast.error('A sender name needs at least two characters');
      return;
    }
    setAdding(true);
    try {
      // `display_name` is the whole body: a new sender starts switched on and
      // is never the default, which is the route's doing and not ours to send.
      const made = await api.addSupportIdentity(wanted);
      setRows(current => [...(current ?? []), made]);
      setName('');
      toast.success(`Support messages can now go out as "${made.display_name}"`);
    } catch (err) {
      toast.error(errorMessage(err, 'The sender was not added'));
    } finally {
      setAdding(false);
    }
  };

  return (
    <div className="panel">
      <div className="panel-head">
        <h2 style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
          <MessagesSquare size={18} style={{ color: 'var(--accent-hover)' }} /> Sender names
        </h2>
      </div>
      <div className="panel-body">
        <p style={{ ...QUIET, marginTop: 0 }}>
          The name a traveller sees on a support message. The default is the one a message goes
          out under when nobody picks; it stays switched on, and it changes by making another
          sender the default. Switching one off retires it — old messages keep the name they were
          sent under, so nothing here is ever deleted.
        </p>

        {loadError ? (
          <LoadError message={loadError} onRetry={() => setAttempt(count => count + 1)} />
        ) : rows === null ? (
          <div className="spinner" />
        ) : rows.length === 0 ? (
          <div className="empty-state">No sender names yet.</div>
        ) : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>Name</th>
                  <th>Key</th>
                  <th>Available</th>
                  <th>Default</th>
                  <th>Order</th>
                </tr>
              </thead>
              <tbody>
                {rows.map(row => {
                  const draft = typed[row.key] ?? row.display_name;
                  const working = busy.has(row.key);
                  return (
                    <tr key={row.key}>
                      <td>
                        {writable ? (
                          <div style={{ display: 'flex', alignItems: 'center', gap: 6 }}>
                            <input
                              className="input"
                              style={{ minWidth: 210 }}
                              aria-label={`Name for ${row.key}`}
                              value={draft}
                              maxLength={60}
                              disabled={working}
                              onChange={e => setTyped(
                                current => ({ ...current, [row.key]: e.target.value }),
                              )}
                            />
                            {draft !== row.display_name && (
                              <button
                                className="btn btn-sm btn-primary"
                                aria-label={`Save the name for ${row.key}`}
                                disabled={working}
                                onClick={() => void write(row.key, { display_name: draft.trim() })}
                              >
                                Save
                              </button>
                            )}
                          </div>
                        ) : row.display_name}
                        {row.seeded && (
                          <div
                            style={CELL_NOTE}
                            title="Shipped with case support. Its name can be changed like any other; no sender is ever deleted."
                          >
                            shipped with the feature
                          </div>
                        )}
                      </td>
                      <td><code style={CELL_NOTE}>{row.key}</code></td>
                      <td>
                        {writable ? (
                          <input
                            type="checkbox"
                            aria-label={`Offer ${row.key} to admins`}
                            checked={row.enabled}
                            /* The default cannot be switched off: the route
                               says so, and a switch that only ever returned
                               a 400 would read as a broken control. */
                            disabled={working || row.is_default}
                            title={row.is_default
                              ? 'The default sender stays switched on. Make another sender the default first.'
                              : undefined}
                            onChange={e => void write(row.key, { enabled: e.target.checked })}
                          />
                        ) : row.enabled ? 'Yes' : 'No'}
                      </td>
                      <td>
                        {writable ? (
                          <input
                            type="radio"
                            name="default-sender"
                            aria-label={`Make ${row.key} the default sender`}
                            checked={row.is_default}
                            /* Locked on the default, because there is no
                               un-defaulting; locked on a retired sender,
                               because the route wants it switched on first. */
                            disabled={working || row.is_default || !row.enabled}
                            title={!row.enabled
                              ? 'Switch this sender on before making it the default.'
                              : undefined}
                            onChange={() => void write(row.key, { is_default: true })}
                          />
                        ) : row.is_default ? 'Default' : ''}
                      </td>
                      <td style={CELL_NOTE}>{row.sort_order}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}

        {writable && !loadError && rows !== null && (
          <div style={{
            display: 'flex', alignItems: 'flex-end', gap: 12,
            flexWrap: 'wrap', marginTop: 14,
          }}>
            <div className="field" style={{ margin: 0 }}>
              <label htmlFor="new-sender">A new sender name</label>
              <input
                id="new-sender"
                className="input"
                style={{ minWidth: 240 }}
                value={name}
                maxLength={60}
                disabled={adding}
                onChange={e => setName(e.target.value)}
              />
            </div>
            <button
              className="btn btn-primary"
              style={{ marginBottom: 2 }}
              disabled={adding}
              onClick={() => void add()}
            >
              {adding ? 'Adding…' : 'Add sender'}
            </button>
          </div>
        )}
      </div>
    </div>
  );
}
