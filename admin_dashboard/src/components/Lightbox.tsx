import type { CSSProperties, ReactNode } from 'react';
import { Modal } from './Modal';

interface LightboxProps {
  isOpen: boolean;
  onClose: () => void;
  /** Names the dialog for assistive technology, and heads it. */
  title: string;
  /** The image: a plain <img> for a public photo, or an <AuthedImage> for evidence. */
  children: ReactNode;
  /** Shown under the image -- a caption, a filename, who uploaded it. */
  caption?: ReactNode;
}

/** Muted: it labels the picture, it is not the picture. */
const captionStyle: CSSProperties = {
  marginTop: 12,
  textAlign: 'center',
  fontSize: '0.82rem',
  color: 'var(--muted)',
};

/**
 * One picture, big enough to judge, opened from the Moderation Centre.
 *
 * It is a `Modal` with a different body rather than an overlay of its own.
 * Almost everything an overlay has to get right here is invisible: a focus
 * trap only the topmost dialog honours, Escape that ignores typing and an IME
 * composition, `inert` on the app root so the page behind leaves the tab order
 * and the screen reader, focus handed back to the opener even when the
 * opener's row has since been removed from the DOM. `Modal` does all of that
 * already, with the reasoning written beside it, so a second copy would be a
 * second thing to keep correct -- and the two would drift the first time one
 * of them was fixed. Stacking falls out of the reuse as well: a confirmation
 * opened over a viewer traps on its own, because both overlays are the same
 * kind of element in the same list.
 *
 * Escape is opted into, which the form modals deliberately do not do: there is
 * nothing to type into a viewer, so there is nothing for a stray key to throw
 * away.
 *
 * The caller supplies the image, which is why `children` is a node and not a
 * URL. A reported photo is public and needs no more than an `<img>`; evidence
 * is private, has to be fetched with the admin's credentials and handed over
 * as a blob, which is `AuthedImage`'s job. Taking a URL would force this
 * component to know which of the two it had, and it has no reason to care.
 *
 * Sizing the picture is therefore `.lightbox-frame img`'s job in the
 * stylesheet, not this component's: inline styles cannot reach a child the
 * caller handed over, and capping the frame instead leaves a tall photo
 * overflowing it.
 */
export function Lightbox({ isOpen, onClose, title, children, caption }: LightboxProps) {
  return (
    <Modal isOpen={isOpen} onClose={onClose} title={title} closeOnEscape width={880}>
      <div className="lightbox-frame">{children}</div>
      {caption && <div style={captionStyle}>{caption}</div>}
    </Modal>
  );
}
