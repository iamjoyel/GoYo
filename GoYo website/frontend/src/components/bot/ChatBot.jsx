import { lazy, Suspense, useCallback, useEffect, useId, useRef, useState } from 'react'
import cx from 'classnames'
import YondrChat from './YondrChat.jsx'
import YondrStaticAvatar from './YondrStaticAvatar.jsx'
import AvatarFallback from './AvatarFallback.jsx'
import { edgeMargin, sideFor } from '../../lib/botSnap.js'

// Load Three.js only when chat opens; keep scrolling free of a hidden render loop.
const YondrAvatar = lazy(() => import('./YondrAvatar.jsx'))
const NAV_CLEARANCE = 88
const POS_STORAGE_KEY = 'yondr-bot-pos'
const DRAG_THRESHOLD_PX = 4
const SNAP_MS = 280
const IDLE_MOTION = { name: 'idle', id: 0 }

export default function ChatBot() {
  const [open, setOpen] = useState(false)
  const [hasOpened, setHasOpened] = useState(false)
  const [motion, setMotion] = useState({ name: 'idle', id: 0 })
  const [overShowcase, setOverShowcase] = useState(false)
  const [pos, setPos] = useState(null)
  const [snapping, setSnapping] = useState(false)
  const panelId = useId()
  const launcherRef = useRef(null)
  const wrapRef = useRef(null)
  const dragRef = useRef(null)
  const draggedRef = useRef(false)
  const snapTimerRef = useRef(null)

  useEffect(() => () => clearTimeout(snapTimerRef.current), [])

  const clampToViewport = useCallback((left, top) => {
    const el = wrapRef.current
    const maxLeft = Math.max(0, window.innerWidth - (el?.offsetWidth || 0))
    const maxTop = Math.max(0, window.innerHeight - (el?.offsetHeight || 0))
    return { left: Math.min(Math.max(left, 0), maxLeft), top: Math.min(Math.max(top, 0), maxTop) }
  }, [])

  const gesture = useCallback(name => setMotion(previous => ({ name, id: previous.id + 1 })), [])
  const close = useCallback(() => {
    setOpen(false)
    // The launcher is hidden in the compact landscape layout until React commits.
    requestAnimationFrame(() => launcherRef.current?.focus())
  }, [])

  const toggle = () => {
    if (open) close()
    else {
      setHasOpened(true)
      setOpen(true)
      gesture('hello')
    }
  }

  useEffect(() => {
    if (!import.meta.env.DEV) return
    window.__yondrGesture = gesture
    return () => { delete window.__yondrGesture }
  }, [gesture])

  useEffect(() => {
    if (!open) return
    const onKey = event => { if (event.key === 'Escape') close() }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [open, close])

  // A parked bot is anchored to the edges it rests against, not positioned by
  // left/top. That is what stops the panel leaving the screen: anchored right,
  // opening the chat grows the box left, INTO the viewport, instead of pushing
  // its far edge off it. Clamping after the fact cannot be relied on — the size
  // change lands a frame later and ResizeObserver does not fire everywhere.
  // The vertical inset keeps the height the user dropped it at.
  const parkedAt = useCallback((left, top, width, height) => {
    const vw = window.innerWidth
    const vh = window.innerHeight
    const margin = edgeMargin(vw)
    const vSide = top + height / 2 < vh / 2 ? 'top' : 'bottom'
    const vInset = vSide === 'top' ? top : vh - (top + height)
    const minInset = vSide === 'top' ? NAV_CLEARANCE : margin
    const otherInset = vSide === 'top' ? margin : NAV_CLEARANCE
    const launcherHeight = parseFloat(getComputedStyle(wrapRef.current).getPropertyValue('--ynd-launcher-height')) || 94
    const maxInset = Math.max(minInset, vh - Math.max(launcherHeight, height) - otherInset)
    return {
      hSide: sideFor(left, width, vw),
      hInset: margin,
      vSide,
      vInset: Math.min(maxInset, Math.max(minInset, vInset)),
    }
  }, [])

  // Runs once the wrapper DOM node exists, so the saved position can be parked
  // against its real measured size — a ref callback, not an effect, fires exactly
  // on mount without tripping the "no setState in effect" rule. Re-parking here
  // matters because the window may be a different size than when it was saved.
  const setWrapRef = useCallback(
    (node) => {
      wrapRef.current = node
      if (!node) return
      try {
        const saved = JSON.parse(localStorage.getItem(POS_STORAGE_KEY))
        const sides = ['left', 'right'].includes(saved?.hSide) && ['top', 'bottom'].includes(saved?.vSide)
        if (sides && Number.isFinite(saved.vInset)) {
          // hInset is recomputed: the margin is viewport-relative and the window
          // may be a different width than when this was saved. A position saved
          // before the floating nav existed may sit beneath it, so the top edge
          // gets the same clearance a fresh drag would.
          const margin = edgeMargin(window.innerWidth)
          const minInset = saved.vSide === 'top' ? NAV_CLEARANCE : margin
          const otherInset = saved.vSide === 'top' ? margin : NAV_CLEARANCE
          const maxInset = Math.max(minInset, window.innerHeight - node.offsetHeight - otherInset)
          setPos({
            ...saved,
            hInset: edgeMargin(window.innerWidth),
            vInset: Math.min(maxInset, Math.max(minInset, saved.vInset)),
          })
        }
      } catch {
        // keep the default anchored position
      }
    },
    [],
  )

  // A resize or rotation would otherwise leave a parked bot floating inside the
  // new viewport, so re-park it on the nearer side rather than only clamping.
  useEffect(() => {
    const onResize = () =>
      setPos((p) => {
        if (!p) return p
        const el = wrapRef.current
        if (!el || !p.hSide) return p
        const r = el.getBoundingClientRect()
        return parkedAt(r.left, r.top, r.width, r.height)
      })
    window.addEventListener('resize', onResize)
    return () => window.removeEventListener('resize', onResize)
  }, [parkedAt])

  const onFabPointerDown = (e) => {
    if (e.pointerType === 'mouse' && e.button !== 0) return
    const wrap = wrapRef.current
    if (!wrap) return
    // Reset here rather than only in the click handler: a drag ended by
    // pointercancel is never followed by a click, which would otherwise leave
    // the flag set and swallow the next legitimate tap.
    draggedRef.current = false
    // Drop the snap transition if the previous glide is still running, or this
    // drag eases behind the finger instead of tracking it.
    clearTimeout(snapTimerRef.current)
    setSnapping(false)
    const rect = wrap.getBoundingClientRect()
    dragRef.current = {
      pointerId: e.pointerId,
      startX: e.clientX,
      startY: e.clientY,
      originLeft: rect.left,
      originTop: rect.top,
      panelClearance: parseFloat(getComputedStyle(wrap).getPropertyValue('--ynd-panel-clearance')),
      dragging: false,
      lastPos: null,
    }
    e.currentTarget.setPointerCapture(e.pointerId)
  }

  const onFabPointerMove = (e) => {
    const drag = dragRef.current
    if (!drag || drag.pointerId !== e.pointerId) return
    const dx = e.clientX - drag.startX
    const dy = e.clientY - drag.startY
    if (!drag.dragging && Math.hypot(dx, dy) < DRAG_THRESHOLD_PX) return
    drag.dragging = true
    drag.lastPos = {
      ...clampToViewport(drag.originLeft + dx, drag.originTop + dy),
      panelClearance: drag.panelClearance,
    }
    setPos(drag.lastPos)
  }

  const endDrag = (e, cancelled) => {
    const drag = dragRef.current
    if (!drag || drag.pointerId !== e.pointerId) return
    dragRef.current = null
    try {
      e.currentTarget.releasePointerCapture(e.pointerId)
    } catch {
      // capture may already be gone (e.g. pointercancel)
    }
    if (!drag.dragging) return
    // A cancelled drag is never followed by a click, so arming the guard there
    // would swallow the next activation — including a keyboard one.
    draggedRef.current = !cancelled
    // Park against the nearer side rather than leaving the bot stranded over
    // content. The height the user chose is kept; only the side is decided.
    const wrap = wrapRef.current
    const box = wrap ? wrap.getBoundingClientRect() : { width: 0, height: 0 }
    const parked = parkedAt(drag.lastPos.left, drag.lastPos.top, box.width, box.height)
    setSnapping(true)
    clearTimeout(snapTimerRef.current)
    snapTimerRef.current = setTimeout(() => setSnapping(false), SNAP_MS)
    setPos(parked)
    try {
      localStorage.setItem(POS_STORAGE_KEY, JSON.stringify(parked))
    } catch {
      // position just won't persist
    }
  }

  // Swallow the click that follows a real drag; a plain tap still opens the chat.
  const handleFabClick = () => {
    if (draggedRef.current) {
      draggedRef.current = false
      return
    }
    toggle()
  }

  // Hide the bot while the showcase caption is on screen; not every page has one.
  useEffect(() => {
    const showcase = document.querySelector('.showcase')
    if (!showcase) return
    // threshold > 0 so the hero, which is exactly one viewport tall, doesn't sit
    // right on the boundary and flip the bot at the very top of the page
    const observer = new IntersectionObserver(([entry]) => setOverShowcase(entry.isIntersecting), {
      threshold: 0.02,
    })
    observer.observe(showcase)
    return () => observer.disconnect()
  }, [])

  // Mid-drag the bot is positioned freely by left/top; once parked it is anchored
  // to the two edges it rests against so the box can only ever grow inward, and
  // never closer to them than a notch or home indicator allows.
  const wrapperStyle = pos
    ? pos.hSide
      ? {
          [pos.hSide]: `max(${pos.hInset}px, env(safe-area-inset-${pos.hSide}))`,
          [pos.hSide === 'left' ? 'right' : 'left']: 'auto',
          [pos.vSide]: `max(${pos.vInset}px, env(safe-area-inset-${pos.vSide}))`,
          [pos.vSide === 'top' ? 'bottom' : 'top']: 'auto',
        }
      : { left: pos.left, top: pos.top, right: 'auto', bottom: 'auto' }
    : undefined

  // Subtract the parked inset, navigation and launcher from the available height.
  // pos is null during prerender, so window is only read on the client.
  const panelInset = pos?.hSide
    ? pos.vInset + (pos.vSide === 'top' ? edgeMargin(window.innerWidth) : NAV_CLEARANCE)
    : NAV_CLEARANCE + 20

  return (
    <div
      ref={setWrapRef}
      className={cx('cbot ynd-widget', {
        'cbot--hidden': overShowcase && !open,
        'cbot--snapping': snapping,
        'cbot--left': pos?.hSide === 'left',
        'cbot--open': open,
      })}
      style={{ ...wrapperStyle, '--ynd-panel-clearance': `${pos?.panelClearance ?? panelInset}px` }}
    >
      {hasOpened && (
        <div id={panelId} role="dialog" aria-label="Chat with Yondr, the GoYo travel bot" hidden={!open}>
          <YondrChat onMotion={gesture} onClose={close} autoFocus={open} />
        </div>
      )}
      <button
        ref={launcherRef}
        className="ynd-launcher"
        type="button"
        onClick={handleFabClick}
        onPointerDown={onFabPointerDown}
        onPointerMove={onFabPointerMove}
        onPointerUp={event => endDrag(event, false)}
        onPointerCancel={event => endDrag(event, true)}
        aria-expanded={open}
        aria-controls={hasOpened ? panelId : undefined}
        aria-label={open ? 'Close chat' : 'Chat with Yondr, the GoYo travel bot'}
      >
        <span className="ynd-launcher__avatar" aria-hidden="true">
          {hasOpened ? (
            <AvatarFallback>
              <Suspense fallback={<YondrStaticAvatar />}>
                <YondrAvatar motion={open ? motion : IDLE_MOTION} paused={!open} />
              </Suspense>
            </AvatarFallback>
          ) : <YondrStaticAvatar />}
        </span>
      </button>
    </div>
  )
}
