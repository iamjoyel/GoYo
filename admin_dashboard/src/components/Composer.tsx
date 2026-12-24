import { useEffect, useRef, useState } from 'react';
import type { ClipboardEvent, DragEvent, KeyboardEvent } from 'react';
import { MessageSquareText, Paperclip, Send, StickyNote, X } from 'lucide-react';
import { api, errorMessage } from '../api';
import type { SavedReply, SupportIdentity } from '../api';
import { FILES_PER_MESSAGE, MESSAGE_MAX } from '../lib/draft';
import type { Draft, EditDraft } from '../lib/draft';
import { useToast } from './toast-context';

/** What a send carries. Built key by key: a key the server can see is a key it
 *  acts on, so an empty one would say something the admin did not. */
export interface Outgoing { identity?: string; text?: string; file_tokens?: string[] }

/**
 * The one box admins write in, for a traveller's thread and for a photo case.
 *
 * It writes two things that must never be confused: a reply, which a traveller
 * reads, and a note, which only admins do. They are separate drafts, the box
 * changes colour, and the button says which it will do.
 *
 * What was typed stays until the server has it. A refusal is shown in the
 * server's own words with the draft untouched, because that box is the only
 * copy.
 */
export function Composer({
  draft, edit, label, placeholder, person, identities, onSend, onNote, onSendAndResolve,
}: {
  draft: Draft;
  /** Must write to the conversation this was rendered for, even if the admin
   *  has moved on: an upload can land late, and a picture chosen for one
   *  traveller must not join a message to another. */
  edit: EditDraft;
  label: string;
  placeholder: string;
  /** What `{name}` in a saved reply becomes. */
  person: string | null;
  identities: SupportIdentity[];
  onSend: (body: Outgoing) => Promise<unknown>;
  onNote: (text: string) => Promise<unknown>;
  /** Present where answering can also finish the conversation. */
  onSendAndResolve?: (body: Outgoing) => Promise<unknown>;
}) {
  const toast = useToast();
  const [noting, setNoting] = useState(false);
  const [picked, setPicked] = useState('');
  const [attaching, setAttaching] = useState(false);
  const [replies, setReplies] = useState<SavedReply[] | null>(null);
  const [choosing, setChoosing] = useState(false);
  const chooser = useRef<HTMLDivElement>(null);
  const box = useRef<HTMLTextAreaElement>(null);
  const busy = draft.sending === true;
  /** Two presses inside one paint would both see `busy` false. */
  const inFlight = useRef(false);

  // Only names that are switched on: the server refuses a retired one. With
  // none chosen it is the default, which is also what the server would use, so
  // the picker always shows the name the message will really go out under.
  const senders = identities.filter(item => item.enabled);
  const fallback = senders.find(item => item.is_default) ?? senders[0];
  const identity = senders.some(item => item.key === picked) ? picked : (fallback?.key ?? '');

  useEffect(() => {
    if (!choosing) return undefined;
    const away = (e: MouseEvent) => {
      if (!chooser.current?.contains(e.target as Node)) setChoosing(false);
    };
    document.addEventListener('mousedown', away);
    return () => document.removeEventListener('mousedown', away);
  }, [choosing]);

  const words = (noting ? draft.note : draft.text).trim();
  const sendable = !busy && !attaching
    && (words.length > 0 || (!noting && draft.files.length > 0));

  const run = (work: () => Promise<unknown>, clear: (was: Draft) => Draft, failed: string) => {
    if (inFlight.current || !sendable) return;
    inFlight.current = true;
    edit(was => ({ ...was, sending: true }));
    work()
      .then(() => edit(clear))
      .catch(err => toast.error(errorMessage(err, failed)))
      .finally(() => {
        inFlight.current = false;
        edit(was => ({ ...was, sending: false }));
      });
  };

  const send = (how: (body: Outgoing) => Promise<unknown>) => run(() => {
    const body: Outgoing = {};
    if (identity) body.identity = identity;
    if (words) body.text = words;
    if (draft.files.length > 0) body.file_tokens = draft.files.map(item => item.token);
    return how(body);
  }, was => ({ ...was, text: '', files: [] }), 'Could not send this message');

  const addNote = () => run(() => onNote(words),
    was => ({ ...was, note: '' }), 'Could not add that note');

  const attach = (chosen: File[]) => {
    const pictures = chosen.filter(file => file.type.startsWith('image/'));
    if (pictures.length === 0 || attaching || busy) return;
    const room = FILES_PER_MESSAGE - draft.files.length;
    if (pictures.length > room) {
      toast.error(`A message carries at most ${FILES_PER_MESSAGE} pictures.`);
    }
    const take = pictures.slice(0, room);
    if (take.length === 0) return;
    setAttaching(true);
    // All or none: after a part-failed batch nobody knows which one is on.
    Promise.all(take.map(file => api.uploadSupportFile(file)
      .then(up => ({ token: up.file_token, name: file.name }))))
      .then(ups => edit(was => ({
        ...was, files: [...was.files, ...ups].slice(0, FILES_PER_MESSAGE),
      })))
      .catch(err => toast.error(errorMessage(err, 'Could not attach that picture')))
      .finally(() => setAttaching(false));
  };

  const choose = () => {
    setChoosing(was => !was);
    if (choosing) return;
    api.savedReplies().then(setReplies)
      .catch(err => {
        setChoosing(false);
        toast.error(errorMessage(err, 'Could not load the saved replies'));
      });
  };

  const insert = (reply: SavedReply) => {
    const text = reply.text.replaceAll('{name}', person ?? 'there');
    // After what is already typed, never over it.
    edit(was => ({
      ...was, text: (was.text.trim() ? `${was.text.trimEnd()}\n\n${text}` : text).slice(0, MESSAGE_MAX),
    }));
    setChoosing(false);
    box.current?.focus();
  };

  const onKeyDown = (e: KeyboardEvent) => {
    // Ctrl+Enter, never Enter alone: this goes to a person and cannot be unsent.
    if (e.key !== 'Enter' || !(e.ctrlKey || e.metaKey) || e.nativeEvent.isComposing) return;
    e.preventDefault();
    if (noting) addNote(); else send(onSend);
  };

  const full = draft.files.length >= FILES_PER_MESSAGE;

  return (
    <div
      className={`composer ${noting ? 'noting' : ''}`}
      onDragOver={(e: DragEvent) => { if (!noting) e.preventDefault(); }}
      onDrop={(e: DragEvent) => {
        if (noting) return;
        e.preventDefault();
        attach([...e.dataTransfer.files]);
      }}
    >
      <textarea
        ref={box}
        data-composer=""
        rows={2}
        maxLength={MESSAGE_MAX}
        aria-label={noting ? 'Internal note' : label}
        placeholder={noting ? 'A note for the other admins…' : placeholder}
        value={noting ? draft.note : draft.text}
        // Held while it is on its way: words typed now would be cleared with
        // the ones that were sent.
        readOnly={busy}
        onChange={e => {
          const value = e.target.value;
          edit(was => (noting ? { ...was, note: value } : { ...was, text: value }));
        }}
        onKeyDown={onKeyDown}
        onPaste={(e: ClipboardEvent) => {
          const files = [...e.clipboardData.files];
          if (noting || files.length === 0) return;
          e.preventDefault();
          attach(files);
        }}
      />
      {!noting && draft.files.length > 0 && (
        <div className="composer-files">
          {draft.files.map(item => (
            <span key={item.token} className="chip">
              {item.name}
              <button type="button" aria-label={`Remove ${item.name}`} disabled={busy}
                      onClick={() => edit(was => ({
                        ...was, files: was.files.filter(held => held.token !== item.token),
                      }))}>
                <X size={13} />
              </button>
            </span>
          ))}
        </div>
      )}
      <div className="composer-bar">
        <div className="seg" role="group" aria-label="Write a">
          <button type="button" aria-pressed={!noting} className={noting ? '' : 'active'}
                  data-compose="reply" onClick={() => setNoting(false)}>Reply</button>
          <button type="button" aria-pressed={noting} className={noting ? 'active' : ''}
                  data-compose="note" onClick={() => setNoting(true)}>Note</button>
        </div>
        {!noting && (<>
          {/* Hidden rather than empty before the names have landed: a picker
              with nothing in it is a choice that cannot be made. */}
          {senders.length > 0 && (
            <select className="input" aria-label="Send as" value={identity}
                    onChange={e => setPicked(e.target.value)}>
              {senders.map(item => (
                <option key={item.key} value={item.key}>{item.display_name}</option>
              ))}
            </select>
          )}
          <div className="dropdown" ref={chooser}
               onKeyDown={e => { if (e.key === 'Escape') setChoosing(false); }}>
            <button type="button" className="icon-btn" aria-label="Saved replies"
                    title="Saved replies" aria-expanded={choosing} onClick={choose}>
              <MessageSquareText size={17} />
            </button>
            {choosing && (
              <div className="dropdown-menu up">
                {replies === null ? <div className="dropdown-header">Loading…</div>
                  : replies.length === 0 ? (
                    <div className="dropdown-header">
                      No saved replies yet. A Super Admin adds them in Inbox setup.
                    </div>
                  ) : replies.map(reply => (
                    <button key={reply.id} type="button" className="dropdown-item"
                            title={reply.text} onClick={() => insert(reply)}>
                      {reply.title}
                    </button>
                  ))}
              </div>
            )}
          </div>
          {full ? (
            <span className="composer-hint">
              {FILES_PER_MESSAGE} pictures — the most a message can carry.
            </span>
          ) : (
            <label className="icon-btn" title="Attach a picture, or paste or drop one">
              <Paperclip size={17} aria-hidden />
              <span className="sr-only">
                {attaching ? 'Attaching…'
                  : `Attach a picture (${draft.files.length} of ${FILES_PER_MESSAGE})`}
              </span>
              <input type="file" accept="image/*" multiple disabled={attaching || busy}
                     onChange={e => {
                       const chosen = [...(e.target.files ?? [])];
                       // So that picking the same picture again fires again.
                       e.target.value = '';
                       attach(chosen);
                     }} />
            </label>
          )}
          {attaching && <span className="composer-hint">Attaching…</span>}
        </>)}
        <span className="composer-gap" />
        {noting ? (
          <button type="button" className="btn btn-primary btn-sm" disabled={!sendable} onClick={addNote}>
            <StickyNote size={15} /> {busy ? 'Adding…' : 'Add note'}
          </button>
        ) : (<>
          {onSendAndResolve && (
            <button type="button" className="btn btn-ghost btn-sm" disabled={!sendable}
                    onClick={() => send(onSendAndResolve)}>
              Send and resolve
            </button>
          )}
          <button type="button" className="btn btn-primary btn-sm" disabled={!sendable}
                  title="Ctrl+Enter" onClick={() => send(onSend)}>
            <Send size={15} /> {busy ? 'Sending…' : 'Send'}
          </button>
        </>)}
      </div>
    </div>
  );
}
