import { Fragment } from 'react';
import type { CaseFileMeta, CaseNote } from '../api';
import { clockOf, dayOf, serverTime } from '../lib/time';
import { MessageFiles } from './MessageFiles';

export interface Said {
  id: number;
  sender: 'user' | 'support';
  /** 'status' is the server's own line, which nobody said. */
  kind?: 'text' | 'status';
  sender_name?: string | null;
  text: string;
  created_at: string;
  files: CaseFileMeta[];
}

type Line =
  | { at: string; kind: 'said'; said: Said }
  | { at: string; kind: 'note'; note: CaseNote };

const when = (iso: string) => serverTime(iso).getTime() || 0;

/**
 * A conversation, with the admins' private notes in place among it.
 *
 * Used for a traveller's general thread and for both sides of a photo case,
 * so what a tile may load unasked and how a note is told apart from a message
 * are decided once.
 */
export function Transcript({ messages, notes, traveller, sensitive, onView }: {
  messages: Said[];
  notes: CaseNote[];
  /** Null for an account named by an address, which is never printed here. */
  traveller: string | null;
  /** Reported as explicit or hateful: the tiles say so before they load. */
  sensitive: boolean;
  onView: (file: CaseFileMeta) => void;
}) {
  // Messages keep the server's order. A note goes before the first message
  // that is later than it: sorting everything by time could swap two messages
  // the server stamped out of order.
  const lines: Line[] = [];
  const waiting = [...notes].sort((a, b) => when(a.created_at) - when(b.created_at));
  for (const said of messages) {
    while (waiting.length > 0 && when(waiting[0].created_at) < when(said.created_at)) {
      const note = waiting.shift()!;
      lines.push({ at: note.created_at, kind: 'note', note });
    }
    lines.push({ at: said.created_at, kind: 'said', said });
  }
  for (const note of waiting) lines.push({ at: note.created_at, kind: 'note', note });

  const speaker = (line: Line | undefined) => {
    if (!line || line.kind === 'note' || line.said.kind === 'status') return null;
    return line.said.sender === 'support'
      ? (line.said.sender_name || 'GoYo Chat Support') : (traveller ?? 'The traveller');
  };

  return (
    <div className="talk">
      {lines.map((line, i) => {
        const day = dayOf(line.at);
        const newDay = day !== '' && (i === 0 || day !== dayOf(lines[i - 1].at));
        const name = speaker(line);
        // The name once per run of messages, and again after a day's break.
        const named = name !== null && (newDay || speaker(lines[i - 1]) !== name);
        return (
          <Fragment key={line.kind === 'note' ? `note-${line.note.id}` : `said-${line.said.id}`}>
            {newDay && <div className="talk-day">{day}</div>}
            {line.kind === 'note' ? (
              <div className="talk-note" data-kind="note" title={line.at}>
                <div className="talk-foot">
                  Note, only admins see this · {line.note.author_email} · {clockOf(line.at)}
                </div>
                <div>{line.note.text}</div>
              </div>
            ) : line.said.kind === 'status' ? (
              <div className="talk-status" data-kind="status" title={line.at}>{line.said.text}</div>
            ) : (
              <div className={`talk-row ${line.said.sender === 'support' ? 'ours' : ''}`} data-kind="text">
                {named && <div className="talk-who">{name}</div>}
                <div className="talk-bubble">
                  {line.said.text && <div>{line.said.text}</div>}
                  <MessageFiles files={line.said.files} sensitive={sensitive}
                                spaced={Boolean(line.said.text)} onView={onView} />
                  <div className="talk-foot" title={line.at}>{clockOf(line.at)}</div>
                </div>
              </div>
            )}
          </Fragment>
        );
      })}
    </div>
  );
}
