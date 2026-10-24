import { useEffect, useRef } from 'react';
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

export function Modal({ isOpen, onClose, title, children, footer, width, closeOnEscape }: ModalProps) {
  const overlay = useRef<HTMLDivElement>(null);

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

  if (!isOpen) return null;
  return (
    <div ref={overlay} className="modal-overlay" onMouseDown={e => { if (e.target === e.currentTarget) onClose(); }}>
      <div className="modal" role="dialog" aria-modal="true" aria-label={title}
           style={width ? { width } : undefined}>
        <div className="modal-head">
          <h3>{title}</h3>
          <button className="icon-btn" onClick={onClose} aria-label="Close">
            <X size={18} />
          </button>
        </div>
        <div className="modal-body">{children}</div>
        {footer && <div className="modal-foot">{footer}</div>}
      </div>
    </div>
  );
}
