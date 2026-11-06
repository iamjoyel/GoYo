import { useCallback, useEffect, useRef, useSyncExternalStore } from 'react'
import { createPortal } from 'react-dom'
import { AnimatePresence, m } from 'motion/react'
import { ArrowRight, X } from 'lucide-react'
import { SPRING } from '../lib/motion.js'

const GAP = 12 // between the button and the card
const EDGE = 16 // the card never sits closer than this to the viewport edge

// The card lives in <body>, not beside its button: the buttons sit inside
// things that transform (the hero copy, the tilting boarding pass) or clip
// (the pass), and either would trap a positioned card. A button inside a
// fixed layer (the nav) gets a fixed card; any other gets one placed in the
// page, so it scrolls with the button that raised it.
function inFixedLayer(el) {
  for (let node = el; node && node !== document.body; node = node.parentElement) {
    if (getComputedStyle(node).position === 'fixed') return true
  }
  return false
}

const clamp = (v, lo, hi) => Math.min(Math.max(v, lo), hi)

/** Puts the card below its button, or above it, centred on it; a button in
 *  the middle of the screen has room for neither, so there the card stands
 *  beside it, on the roomier side. Always on screen, and it unfolds from the
 *  edge that faces the button. */
function place(card, anchor) {
  const r = anchor.getBoundingClientRect()
  const fixed = inFixedLayer(anchor)
  const w = card.offsetWidth
  const h = card.offsetHeight
  const vw = window.innerWidth
  const vh = window.innerHeight
  const cx = r.left + r.width / 2
  const cy = r.top + r.height / 2
  let left
  let top
  let origin
  if (r.bottom + GAP + h <= vh - EDGE) {
    left = clamp(cx - w / 2, EDGE, vw - w - EDGE)
    top = r.bottom + GAP
    origin = `${cx - left}px 0%`
  } else if (r.top - GAP - h >= EDGE) {
    left = clamp(cx - w / 2, EDGE, vw - w - EDGE)
    top = r.top - GAP - h
    origin = `${cx - left}px 100%`
  } else {
    const right = vw - r.right >= r.left
    left = right ? Math.min(r.right + GAP, vw - w - EDGE) : Math.max(r.left - GAP - w, EDGE)
    top = clamp(cy - h / 2, EDGE, vh - h - EDGE)
    origin = `${right ? '0%' : '100%'} ${cy - top}px`
  }
  card.style.position = fixed ? 'fixed' : 'absolute'
  card.style.left = `${left + (fixed ? 0 : window.scrollX)}px`
  card.style.top = `${top + (fixed ? 0 : window.scrollY)}px`
  card.style.transformOrigin = origin
}

const noSubscribe = () => () => {}

/** Both stores' codes side by side, each named by the phones it is for. The
 *  card here and the download section's static card both draw this. */
export function QrPair({ stores }) {
  return (
    <div className="qr-pair">
      {stores.map((s) => (
        <figure key={s.id}>
          <img src={s.qr} alt={`QR code for GoYo on ${s.name}`} width={144} height={144} />
          <figcaption>{s.devices}</figcaption>
        </figure>
      ))}
    </div>
  )
}

/**
 * Neither app is made for a computer, so on one any store button raises this
 * instead of leaving the page: both QR codes, App Store first, to scan with
 * the phone, and a link to each store's own web page for anyone who would
 * rather start there. `stores` is STORES; `anchor` is the button (null when
 * closed); onClose(restore) says whether focus should go back to it.
 */
export default function InstallQr({ anchor, stores, onClose }) {
  const cardRef = useRef(null)
  // Nothing to portal into on the server, nor during the hydrating render.
  const client = useSyncExternalStore(noSubscribe, () => true, () => false)
  // Placed and focused once per opening. A fresh callback every render would
  // be re-run whenever the parent re-renders (the nav does, as the page
  // scrolls), pulling focus back from a link the visitor had tabbed to.
  const attach = useCallback(
    (node) => {
      cardRef.current = node
      if (!node || !anchor) return
      place(node, anchor)
      node.focus({ preventScroll: true })
    },
    [anchor],
  )

  useEffect(() => {
    if (!anchor) return
    const onKeyDown = (e) => {
      if (e.key === 'Escape') onClose(true)
    }
    // A press anywhere else closes it; the button's own click toggles it.
    const onPointerDown = (e) => {
      if (!cardRef.current?.contains(e.target) && !anchor.contains(e.target)) onClose(false)
    }
    // Placed for one layout; a new one would leave it pointing at nothing.
    const onResize = () => onClose(false)
    document.addEventListener('keydown', onKeyDown)
    document.addEventListener('pointerdown', onPointerDown)
    window.addEventListener('resize', onResize)
    return () => {
      document.removeEventListener('keydown', onKeyDown)
      document.removeEventListener('pointerdown', onPointerDown)
      window.removeEventListener('resize', onResize)
    }
  }, [anchor, onClose])

  if (!client) return null
  return createPortal(
    <AnimatePresence>
      {anchor && (
        <m.div
          key="install-qr"
          ref={attach}
          className="install-qr"
          role="dialog"
          aria-label="Get GoYo on your phone"
          tabIndex={-1}
          initial={{ opacity: 0, scale: 0.92 }}
          animate={{ opacity: 1, scale: 1 }}
          exit={{ opacity: 0, scale: 0.92 }}
          transition={SPRING}
          // The card is last in <body>, but for the keyboard it sits right
          // after its button: Tab past its end, or Shift+Tab before its start,
          // closes it and hands focus back to the button, so the next Tab
          // carries on from there instead of falling out of the page.
          onKeyDown={(e) => {
            if (e.key !== 'Tab') return
            const stops = [...e.currentTarget.querySelectorAll('a[href], button')]
            const leaving = e.shiftKey
              ? document.activeElement === e.currentTarget || document.activeElement === stops[0]
              : document.activeElement === stops.at(-1)
            if (!leaving) return
            e.preventDefault()
            onClose(true)
          }}
          // Focus moved elsewhere by a click: close, without pulling it back.
          onBlur={(e) => {
            const to = e.relatedTarget
            if (to && !e.currentTarget.contains(to) && !anchor.contains(to)) onClose(false)
          }}
        >
          <button type="button" className="install-qr-close" aria-label="Close" onClick={() => onClose(true)}>
            <X aria-hidden="true" />
          </button>
          <QrPair stores={stores} />
          <p className="install-qr-title">Scan to get GoYo</p>
          <p className="install-qr-body">Point your phone’s camera at the matching code.</p>
          <div className="install-qr-links">
            {stores.map((s) => (
              <a key={s.id} className="link-arrow" href={s.url} target="_blank" rel="noopener">
                Open {s.name} here
                <ArrowRight aria-hidden="true" />
              </a>
            ))}
          </div>
        </m.div>
      )}
    </AnimatePresence>,
    document.body,
  )
}
