import { useEffect, useRef, useState } from 'react';
import type { CSSProperties } from 'react';
import axios from 'axios';
import { Eye, ImageOff } from 'lucide-react';
import { api, blobErrorMessage } from '../api';

interface AuthedImageProps {
  /**
   * The file's opaque ref (`CaseFileMeta.ref`).
   *
   * Named with a trailing underscore because `ref` is reserved on a React
   * component: a prop called `ref` never arrives in the function at all --
   * React takes it for the DOM handle -- so this would read `undefined`,
   * fetch nothing, and leave no error anywhere saying why.
   */
  ref_: string;
  alt: string;
  /**
   * Load without being asked. Only for a file this admin's own side uploaded
   * (`CaseFileMeta.uploader === 'admin'`), which needs no evidence.view and
   * writes no timeline line -- so there is nothing to hold back and a
   * placeholder would only be a click in the way.
   */
  eager?: boolean;
  /** Reported as explicit or hateful: say so on the tile before it loads. */
  sensitive?: boolean;
  /** Called when the loaded image is clicked, e.g. to open a `Lightbox`. */
  onClick?: () => void;
}

/**
 * What came back, and for which ref.
 *
 * The ref is part of the state rather than something an effect resets,
 * because a loaded tile handed a different file has to stop showing the old
 * picture in the same render that changed the prop: by then the previous
 * effect's cleanup has already revoked that object URL, so an `<img>` still
 * pointing at it is pointing at nothing. Comparing the two in render makes a
 * stale result unreachable instead of racing to clear it.
 *
 * There is no `loading` member: wanting a ref with no result for it yet IS
 * loading. A phase that only an effect could set would mean calling setState
 * in an effect body -- a cascading render, and one more thing able to
 * disagree with the rest.
 */
type Settled =
  | { ref: string; phase: 'loaded'; url: string }
  | { ref: string; phase: 'failed'; message: string };

/*
 * 403 and 410 are not two flavours of "it broke", and the server means
 * something quite specific by each: a 403 says this admin's role lacks
 * evidence.view, so another admin could open the same file; a 410 says the
 * bytes were deleted a week after the case was solved, so nobody will open
 * it again. Repeating the server's own phrasing -- "Your admin role can't do
 * this" and "Deleted after its case was solved" -- would be accurate and
 * still leave the reader guessing whether to ask a colleague or stop looking.
 */
const ROLE_REFUSED = "Your admin role may not view a traveller's evidence.";
const DELETED = 'Deleted a week after its case was solved.';
const COULD_NOT_LOAD = 'Could not load this picture.';

/* A square big enough to judge a thumbnail by, small enough to grid. */
const TILE = 140;

const boxStyle: CSSProperties = {
  width: TILE,
  height: TILE,
  display: 'flex',
  flexDirection: 'column',
  alignItems: 'center',
  justifyContent: 'center',
  gap: 6,
  padding: 10,
  textAlign: 'center',
  borderRadius: 'var(--radius-sm)',
  background: 'var(--surface-3)',
  fontFamily: 'inherit',
  fontSize: '0.76rem',
  lineHeight: 1.3,
  color: 'var(--muted)',
};

/* Dashed, because nothing has been fetched yet: the tile is an offer. */
const tileStyle: CSSProperties = {
  ...boxStyle,
  border: '1px dashed var(--border-strong)',
  cursor: 'pointer',
};

const quietStyle: CSSProperties = { ...boxStyle, border: '1px solid var(--border)' };

const failedStyle: CSSProperties = { ...quietStyle, color: 'var(--faint)' };

/*
 * `.spinner` carries `margin: 60px auto`, which is right in the middle of a
 * page and four times the height of this tile. Zeroing it inline keeps the
 * one spinner the panel uses everywhere, without a second class for the one
 * place it sits inside a box.
 */
const spinnerStyle: CSSProperties = { margin: 0 };

/* A thumbnail fills its tile. A picture inside a Lightbox is sized by
 * `.lightbox-frame img`, so that one is left alone. */
const thumbStyle: CSSProperties = {
  width: TILE,
  height: TILE,
  objectFit: 'cover',
  borderRadius: 'var(--radius-sm)',
  display: 'block',
};

const plainStyle: CSSProperties = { display: 'block', maxWidth: '100%' };

/* Stripped back to the picture: the button is here for the keyboard, not to
 * put a second frame around an image that already has one. */
const pictureButtonStyle: CSSProperties = {
  padding: 0,
  border: 'none',
  background: 'none',
  cursor: 'pointer',
  display: 'block',
  lineHeight: 0,
};

/**
 * A case file's picture, fetched with the admin's credentials -- and not
 * before it is asked for.
 *
 * `GET /api/admin/support/files/{ref}` answers `private, no-store` from
 * behind case.view, so there is no URL an `<img src>` could load: the browser
 * would send no Authorization header and AccessGuard would answer 401. The
 * bytes have to come through axios, whose request interceptor attaches the
 * session token, and reach the DOM as an object URL.
 *
 * The reason this component waits to be asked is the audit trail. For a file
 * a traveller uploaded, that route also requires evidence.view and writes an
 * `evidence_viewed` row onto the case's timeline -- deduplicated per admin,
 * per file ref, per hour. Fetching is therefore a recorded act, not a free
 * read. A case view rendering a grid of evidence thumbnails that fetched on
 * mount would stamp a line for every file the instant the case was opened,
 * before the admin had looked at anything, and "this admin viewed this
 * evidence" would stop meaning anything at all. So each tile is an offer the
 * admin accepts one at a time, and `eager` exists only for the admin side's
 * own attachments, which are audited nowhere and gated on nothing beyond
 * case.view.
 *
 * There is deliberately no blur. An earlier shape of this put sensitive
 * evidence behind a CSS blur with a reveal control, which is theatre: the
 * bytes are already in the page, devtools removes a filter in two clicks, and
 * the timeline line has already been written. Not fetching is the only honest
 * version of "not shown", so `sensitive` changes what the tile says and
 * nothing else about how it behaves.
 *
 * Object URLs are revoked on unmount and whenever the ref changes. An admin
 * works through a queue with a case view open for an hour; without that, the
 * tab holds on to every picture it ever decoded for as long as it stays open.
 */
export function AuthedImage({ ref_, alt, eager = false, sensitive = false, onClick }: AuthedImageProps) {
  // Which ref the admin asked for, not a bare boolean: a tile that has been
  // activated and is then handed a different file must go back to being an
  // offer rather than quietly fetch the new one -- which would write the very
  // timeline line this component exists to withhold.
  const [asked, setAsked] = useState<string | null>(null);
  const [settled, setSettled] = useState<Settled | null>(null);
  // The request itself, kept beside the ref it was made for. A ref rather
  // than state because it must not cause a render, and because it has to be
  // legible to a second effect run that happens before any render could have
  // updated it -- which is exactly what StrictMode does in dev. Without it
  // the remount would either fire a second audited fetch, or, if it simply
  // bailed out, leave the tile spinning forever because the first run's
  // answer had already been discarded as stale.
  const pending = useRef<{ ref: string; blob: Promise<Blob> } | null>(null);

  const wanted = eager || asked === ref_;

  useEffect(() => {
    if (!wanted) return;
    // `cancelled`, following PermissionsProvider: StrictMode double-invokes
    // effects in dev, and the ref can change while a request is in flight, so
    // without it a late answer would set state for a tile that has moved on.
    let cancelled = false;
    let url: string | null = null;
    if (pending.current?.ref !== ref_) {
      pending.current = { ref: ref_, blob: api.supportFileBlob(ref_) };
    }
    pending.current.blob
      .then(blob => {
        if (cancelled) return;
        url = URL.createObjectURL(blob);
        setSettled({ ref: ref_, phase: 'loaded', url });
      })
      .catch(async err => {
        if (cancelled) return;
        const status = axios.isAxiosError(err) ? err.response?.status : undefined;
        const fixed = status === 403 ? ROLE_REFUSED : status === 410 ? DELETED : null;
        // blobErrorMessage, not errorMessage: this request is made with
        // `responseType: 'blob'`, so a failure's `{detail}` envelope arrives
        // as a Blob and the plain reader would only ever manage "Request
        // failed with status code 404". It is awaited, hence the second
        // `cancelled` check -- reading a Blob is asynchronous too.
        const message = fixed ?? await blobErrorMessage(err, COULD_NOT_LOAD);
        // Dropped, so a retry makes a fresh request instead of re-reading this
        // rejection for the life of the mount. Only if it is still ours: a later
        // ref's request is not this one's to clear.
        if (pending.current?.ref === ref_) pending.current = null;
        if (!cancelled) setSettled({ ref: ref_, phase: 'failed', message });
      });
    return () => {
      cancelled = true;
      if (url) URL.revokeObjectURL(url);
    };
  }, [ref_, wanted]);

  if (!wanted) {
    return (
      <button type="button" style={tileStyle} onClick={() => setAsked(ref_)}>
        <Eye size={18} />
        {/* The name says what activating it does, and a reported file says
            what it is before it is on screen: an admin who would rather not
            look at explicit material is owed the warning while the choice is
            still theirs, which is only true until the fetch happens. */}
        <span>{sensitive ? 'Reported as explicit \u2014 show photo' : 'Show photo'}</span>
      </button>
    );
  }

  // Asked for, with nothing back for this ref yet.
  if (settled?.ref !== ref_) {
    return <div style={quietStyle}><div className="spinner" style={spinnerStyle} /></div>;
  }

  if (settled.phase === 'failed') {
    /*
     * A 403 and a 410 are final: another admin might open this file, but
     * this one never will, and the bytes of a swept file are gone for good.
     * Anything else is a request that failed -- a 502, a dropped
     * connection -- and asking again is the whole of the fix, so the tile
     * goes back to being the offer it was rather than a dead square. The
     * alternative was leaving the case view and coming back, which
     * discards both message drafts and every note box on the page.
     *
     * `eager` tiles are excluded: nothing activated them, so there is no
     * offer to go back to -- their state is driven by the prop.
     */
    const retryable = !eager
      && settled.message !== ROLE_REFUSED && settled.message !== DELETED;
    if (!retryable) {
      return (
        <div style={failedStyle}>
          <ImageOff size={18} />
          <span>{settled.message}</span>
        </div>
      );
    }
    return (
      <button
        type="button"
        style={{ ...failedStyle, border: '1px dashed var(--border-strong)',
                 cursor: 'pointer' }}
        // Back to not-asked, which makes `wanted` false and so clears the
        // result as well: the next click is a first click again, and the
        // effect runs because `wanted` really did change.
        onClick={() => { setSettled(null); setAsked(null); }}
      >
        <ImageOff size={18} />
        <span>{settled.message} Tap to try again.</span>
      </button>
    );
  }

  const picture = <img src={settled.url} alt={alt} style={onClick ? thumbStyle : plainStyle} />;
  // Wrapped only when there is something to activate, and in a button rather
  // than an `<img onClick>`: a picture that opens a viewer is a control, and
  // a control Tab cannot reach is not one. Its accessible name comes from the
  // image's own alt, so nothing is said twice.
  return onClick
    ? <button type="button" style={pictureButtonStyle} onClick={onClick}>{picture}</button>
    : picture;
}
