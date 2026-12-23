import { ImageOff } from 'lucide-react';
import type { CSSProperties } from 'react';
import { AuthedImage } from './AuthedImage';
import type { CaseFileMeta } from '../api';

/* Of the same size as AuthedImage's own tiles, because it stands in a row
   with them. Solid rather than dashed: a dashed edge is this panel's mark of
   something you may activate, and there is nothing here to activate. */
const goneStyle: CSSProperties = {
  width: 140, height: 140, display: 'flex', flexDirection: 'column',
  alignItems: 'center', justifyContent: 'center', gap: 6, padding: 10,
  textAlign: 'center', borderRadius: 'var(--radius-sm)', background: 'var(--surface-3)',
  border: '1px solid var(--border)', fontSize: '0.76rem', lineHeight: 1.3,
  color: 'var(--faint)',
};

/**
 * A file whose bytes are gone.
 *
 * The case_files row outlives the bytes so a timeline can still say a file
 * was here; the sweep takes the object a week after the case is solved.
 * Asking for one can only be answered 410, so there is nothing to offer: a
 * tile whose single possible outcome is a failure is worse than one that
 * says what happened to it.
 */
export function GoneTile() {
  return (
    <div style={goneStyle}>
      <ImageOff size={18} />
      <span>Deleted a week after the case was solved</span>
    </div>
  );
}

/**
 * What came attached to one message, in any of the panel's transcripts.
 *
 * One component for all three -- the Moderation Centre's case conversations
 * and both of the Support inbox's transcripts -- because the rules a tile
 * obeys are not presentation. Which files may be fetched without being asked,
 * what a swept file says instead, and what a reported one warns before it is
 * on screen are each a decision with an audit trail or a person behind it,
 * and a second copy of them is a copy that drifts. The inbox had no copy at
 * all: it rendered the words of every message and silently dropped the
 * pictures the server sent with them.
 */
export function MessageFiles({ files, sensitive, spaced, onView }: {
  files: CaseFileMeta[];
  /** Reported as explicit or hateful: the tile says so before it loads. */
  sensitive: boolean;
  /** There is text above this strip, so it needs a gap from it. */
  spaced: boolean;
  onView: (file: CaseFileMeta) => void;
}) {
  if (files.length === 0) return null;
  return (
    <div style={{
      display: 'flex', flexWrap: 'wrap', gap: 8, marginTop: spaced ? 8 : 0,
    }}>
      {files.map(item => (item.deleted ? (
        <GoneTile key={item.ref} />
      ) : (
        /* `eager` for our own attachment and never for theirs, which is
           AuthedImage's own rule. Ours needs no evidence.view and writes no
           timeline line, so holding it back would only be a click in the
           way; asking for a traveller's file writes an `evidence_viewed`
           line per admin, per file, per hour, so a transcript that eagerly
           loaded ten of their photos would stamp ten lines the instant it
           was opened and "this admin viewed this evidence" would stop
           meaning anything. */
        <AuthedImage
          key={item.ref}
          ref_={item.ref}
          alt={`Attachment ${item.ref}`}
          eager={item.uploader === 'admin'}
          sensitive={sensitive}
          onClick={() => onView(item)}
        />
      )))}
    </div>
  );
}
