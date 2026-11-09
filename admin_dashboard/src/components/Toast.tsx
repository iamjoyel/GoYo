import { useCallback, useMemo, useState } from 'react';
import { createPortal } from 'react-dom';
import type { ReactNode } from 'react';
import { CheckCircle2, AlertCircle } from 'lucide-react';
import { ToastContext } from './toast-context';
import type { ToastApi } from './toast-context';

interface ToastItem {
  id: number;
  kind: 'success' | 'error';
  message: string;
}

let nextId = 1;

export function ToastProvider({ children }: { children: ReactNode }) {
  const [toasts, setToasts] = useState<ToastItem[]>([]);

  const push = useCallback((kind: 'success' | 'error', message: string) => {
    const id = nextId++;
    setToasts(prev => [...prev, { id, kind, message }]);
    setTimeout(() => setToasts(prev => prev.filter(t => t.id !== id)), 3500);
  }, []);

  const apiValue: ToastApi = useMemo(
    () => ({
      success: (m: string) => push('success', m),
      error: (m: string) => push('error', m),
    }),
    [push]
  );

  return (
    <ToastContext.Provider value={apiValue}>
      {children}
      {/* Portalled to <body>, and a live region.

          An open dialog marks the app root inert, and the stack used to sit
          inside it -- so a toast raised while a dialog stays open (saving a
          resolution note on Safety, say, which leaves the sheet up) was
          visible on screen but gone from the accessibility tree entirely.
           is the older gap: these messages are the only
          confirmation that a save worked, and nothing was announcing them. */}
      {createPortal(
        <div className="toast-stack" role="status" aria-live="polite" aria-atomic="false">
          {toasts.map(t => (
            <div key={t.id} className={`toast ${t.kind}`}>
              {t.kind === 'success' ? <CheckCircle2 size={18} /> : <AlertCircle size={18} />}
              {t.message}
            </div>
          ))}
        </div>,
        document.body,
      )}
    </ToastContext.Provider>
  );
}
