import { useEffect, useRef } from 'react';
import { createPortal } from 'react-dom';
import type { ReactNode } from 'react';
import { X } from 'lucide-react';

interface ModalProps {
  isOpen: boolean;
  onClose: () => void;
  title: string;
  children: ReactNode;
  footer?: ReactNode;
  /** Wider than the stylesheet's 480px; `.modal` still caps it at the viewport. */
  width?: number;
  /** Opt-in, so the form modals elsewhere never lose typing to a stray key. */
  closeOnEscape?: boolean;
}

/**
 * Everything inside the dialog a Tab can land on.
 *
 * No visibility filtering: everything a dialog renders is on screen while it
 * is open, and the usual `offsetParent` test reports every element as hidden
 * under jsdom, which would quietly empty this list in the tests.
 */
const FOCUSABLE = [
  'a[href]',
  'button:not([disabled])',
  'input:not([disabled])',
  'select:not([disabled])',
  'textarea:not([disabled])',
  '[tabindex]:not([tabindex="-1"])',
].join(',');

const focusableIn = (node: HTMLElement) =>
  Array.from(node.querySelectorAll<HTMLElement>(FOCUSABLE))
    .filter(el => el.getAttribute('aria-hidden') !== 'true');

/**
 * How many dialogs are open, so a confirmation closing over a sheet does not
 * hand the page back while the sheet is still up.
 */
let openDialogs = 0;

export function Modal({ isOpen, onClose, title, children, footer, width, closeOnEscape }: ModalProps) {
  const overlay = useRef<HTMLDivElement>(null);
  const dialog = useRef<HTMLDivElement>(null);

  // On the window rather than the dialog, so Escape still closes it while the
  // focus is inside a select the browser is drawing over everything. Never
  // while someone is typing: Escape there dismisses autocomplete or ends an
  // IME composition, and must not throw the text away. And only the topmost
  // dialog listens, so Escape in a confirmation closes the confirmation alone.
  useEffect(() => {
    if (!isOpen || !closeOnEscape) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== 'Escape' || e.isComposing) return;
      const target = e.target as HTMLElement | null;
      if (target && (target.tagName === 'INPUT' || target.tagName === 'TEXTAREA' || target.isContentEditable)) return;
      const overlays = document.querySelectorAll('.modal-overlay');
      if (overlays[overlays.length - 1] !== overlay.current) return;
      onClose();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [isOpen, onClose, closeOnEscape]);

  /**
   * Focus goes in when the dialog opens and comes back when it closes, and
   * the page behind is made inert for as long as it is up.
   *
   * `aria-modal` on its own is a claim, not a behaviour: it told assistive
   * technology this was modal while Tab walked straight out into the page
   * behind -- which on this panel means Suspend, Delete and Approve buttons
   * sitting one Tab away from an open confirmation, reachable without the
   * dialog ever being read. `inert` on the app root is what actually takes
   * the background out of the tab order and away from a screen reader, and
   * it is possible here only because the dialog is portalled out of it.
   */
  useEffect(() => {
    if (!isOpen) return;
    const returnTo = document.activeElement as HTMLElement | null;
    const node = dialog.current;
    // The first control, or the dialog itself when it carries none, so focus
    // always leaves the page behind rather than staying on the button that
    // opened this.
    if (node) (focusableIn(node)[0] ?? node).focus();

    const root = document.getElementById('root');
    openDialogs += 1;
    if (root && openDialogs === 1) root.setAttribute('inert', '');

    return () => {
      openDialogs = Math.max(0, openDialogs - 1);
      if (root && openDialogs === 0) root.removeAttribute('inert');
      // Only if it is still there: the control that opened the dialog is
      // often inside a row the dialog's own action has just removed, and
      // focusing a detached node silently drops focus onto <body>.
      if (returnTo && document.body.contains(returnTo)) returnTo.focus();
    };
  }, [isOpen]);

  /**
   * Tab and Shift+Tab wrap inside the dialog instead of leaving it.
   *
   * Capture phase, so the wrap happens before anything in the dialog reacts
   * to the key. Topmost only, matching Escape above: a confirmation over a
   * sheet traps on its own, and the sheet underneath leaves it alone.
   */
  useEffect(() => {
    if (!isOpen) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== 'Tab') return;
      const node = dialog.current;
      if (!node) return;
      const overlays = document.querySelectorAll('.modal-overlay');
      if (overlays[overlays.length - 1] !== overlay.current) return;

      // The close button means this is never actually empty, but falling
      // back to the dialog keeps the wrap correct rather than crashing if a
      // future header ever drops it.
      const items = focusableIn(node);
      const first = items[0] ?? node;
      const last = items[items.length - 1] ?? node;
      const active = document.activeElement;
      const inside = active instanceof Node && node.contains(active);
      if (e.shiftKey && (!inside || active === first)) {
        e.preventDefault();
        last.focus();
      } else if (!e.shiftKey && (!inside || active === last)) {
        e.preventDefault();
        first.focus();
      }
    };
    window.addEventListener('keydown', onKey, true);
    return () => window.removeEventListener('keydown', onKey, true);
  }, [isOpen]);

  if (!isOpen) return null;
  // Portalled to <body> rather than rendered in place, so the app root can be
  // marked inert without the dialog -- which lives inside it -- going inert
  // too. Overlays therefore sit in <body> in the order they opened, which is
  // what the topmost checks above read.
  return createPortal(
    <div ref={overlay} className="modal-overlay" onMouseDown={e => { if (e.target === e.currentTarget) onClose(); }}>
      <div ref={dialog} className="modal" role="dialog" aria-modal="true" aria-label={title}
           tabIndex={-1} style={width ? { width } : undefined}>
        <div className="modal-head">
          <h3>{title}</h3>
          <button className="icon-btn" onClick={onClose} aria-label="Close">
            <X size={18} />
          </button>
        </div>
        <div className="modal-body">{children}</div>
        {footer && <div className="modal-foot">{footer}</div>}
      </div>
    </div>,
    document.body,
  );
}
