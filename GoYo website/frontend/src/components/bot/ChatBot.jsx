import { lazy, Suspense, useCallback, useEffect, useId, useRef, useState, useSyncExternalStore } from 'react'
import cx from 'classnames'
import { edgeMargin, sideFor } from '../../lib/botSnap.js'
import YondrChat from './YondrChat.jsx'
import YondrStaticAvatar from './YondrStaticAvatar.jsx'
import AvatarFallback from './AvatarFallback.jsx'

const YondrAvatar = lazy(() => import('./YondrAvatar.jsx'))
const NAV_CLEARANCE = 88
const POS_STORAGE_KEY = 'yondr-bot-pos'
const DRAG_THRESHOLD_PX = 4
const SNAP_MS = 280
const PANEL_GAP = 8
const COMPACT_HEIGHT = 540

function subscribeViewport(callback) {
  window.addEventListener('resize', callback)
  window.visualViewport?.addEventListener('resize', callback)
  return () => {
    window.removeEventListener('resize', callback)
    window.visualViewport?.removeEventListener('resize', callback)
  }
}
const getViewportSnapshot = () => `${window.innerWidth}|${Math.round(window.visualViewport?.height ?? window.innerHeight)}`
const getServerViewportSnapshot = () => '1280|800'

function AvatarPlaceholder() {
  return <span className="cbot-fab-placeholder" aria-hidden="true"><YondrStaticAvatar /></span>
}

export default function ChatBot() {
  const [open, setOpen] = useState(false)
  const [hasOpened, setHasOpened] = useState(false)
  const [overShowcase, setOverShowcase] = useState(false)
  const [pos, setPos] = useState(null)
  const [snapping, setSnapping] = useState(false)
  const [avatarReady, setAvatarReady] = useState(false)
  const [motion, setMotion] = useState({ name: 'idle', id: 0 })
  const wrapRef = useRef(null)
  const launcherRef = useRef(null)
  const dragRef = useRef(null)
  const draggedRef = useRef(false)
  const snapTimerRef = useRef(null)
  const panelId = useId()
  const viewport = useSyncExternalStore(subscribeViewport, getViewportSnapshot, getServerViewportSnapshot)
  const [viewportWidth, viewportHeight] = viewport.split('|').map(Number)
  const compact = viewportHeight <= COMPACT_HEIGHT
  const hidden = overShowcase && !open

  useEffect(() => () => clearTimeout(snapTimerRef.current), [])

  // Bring the closed launcher to life after page load, without coupling a
  // potentially expensive Three import to the visitor's first scroll.
  useEffect(() => {
    let idleId
    let timerId
    const schedule = () => {
      if ('requestIdleCallback' in window) {
        idleId = window.requestIdleCallback(() => setAvatarReady(true), { timeout: 2500 })
      } else {
        timerId = window.setTimeout(() => setAvatarReady(true), 750)
      }
    }
    if (document.readyState === 'complete') schedule()
    else window.addEventListener('load', schedule, { once: true })
    return () => {
      window.removeEventListener('load', schedule)
      if (idleId !== undefined) window.cancelIdleCallback(idleId)
      window.clearTimeout(timerId)
    }
  }, [])

  const play = useCallback((name) => {
    const aliases = { wave: 'hello', shrug: 'listen', hop: 'nod', spin: 'hello' }
    setMotion(previous => ({ name: aliases[name] || name, id: previous.id + 1 }))
  }, [])

  const close = useCallback(() => {
    setOpen(false)
    // Compact view hides the launcher until this render completes.
    requestAnimationFrame(() => launcherRef.current?.focus({ preventScroll: true }))
  }, [])

  const toggle = () => {
    if (open) close()
    else {
      setAvatarReady(true)
      setHasOpened(true)
      setOpen(true)
      play('hello')
    }
  }

  useEffect(() => {
    if (!open) return
    const onKey = (event) => {
      if (event.key === 'Escape') {
        event.preventDefault()
        close()
      }
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [open, close])

  useEffect(() => {
    if (!import.meta.env.DEV) return
    window.__yondrGesture = play
    return () => { delete window.__yondrGesture }
  }, [play])

  const clampToViewport = useCallback((left, top) => {
    const el = wrapRef.current
    const width = el?.offsetWidth || 0
    const height = el?.offsetHeight || 0
    const vh = window.visualViewport?.height ?? window.innerHeight
    return {
      left: Math.min(Math.max(left, 0), Math.max(0, window.innerWidth - width)),
      top: Math.min(Math.max(top, NAV_CLEARANCE), Math.max(NAV_CLEARANCE, vh - height)),
    }
  }, [])

  const parkedAt = useCallback((left, top, width, height) => {
    const vw = window.innerWidth
    const vh = window.visualViewport?.height ?? window.innerHeight
    const margin = edgeMargin(vw)
    const vSide = top + height / 2 < vh / 2 ? 'top' : 'bottom'
    return {
      hSide: sideFor(left, width, vw),
      hInset: margin,
      vSide,
      vInset: Math.max(vSide === 'top' ? NAV_CLEARANCE : margin, vSide === 'top' ? top : vh - top - height),
    }
  }, [])

  const setWrapRef = useCallback((node) => {
    wrapRef.current = node
    if (!node) return
    try {
      const saved = JSON.parse(localStorage.getItem(POS_STORAGE_KEY))
      if (['left', 'right'].includes(saved?.hSide) && ['top', 'bottom'].includes(saved?.vSide) && Number.isFinite(saved.vInset)) {
        setPos({
          hSide: saved.hSide,
          hInset: edgeMargin(window.innerWidth),
          vSide: saved.vSide,
          vInset: Math.max(saved.vSide === 'top' ? NAV_CLEARANCE : edgeMargin(window.innerWidth), saved.vInset),
        })
      }
    } catch {
      // Storage may be unavailable; the default position is valid.
    }
  }, [])

  const onFabPointerDown = (event) => {
    if (event.pointerType === 'mouse' && event.button !== 0) return
    const wrap = wrapRef.current
    if (!wrap) return
    draggedRef.current = false
    clearTimeout(snapTimerRef.current)
    setSnapping(false)
    const rect = wrap.getBoundingClientRect()
    dragRef.current = {
      pointerId: event.pointerId,
      startX: event.clientX,
      startY: event.clientY,
      originLeft: rect.left,
      originTop: rect.top,
      panelHeight: wrap.querySelector('.cbot-panel')?.getBoundingClientRect().height || 0,
      dragging: false,
      lastPos: null,
    }
    event.currentTarget.setPointerCapture(event.pointerId)
  }

  const onFabPointerMove = (event) => {
    const drag = dragRef.current
    if (!drag || drag.pointerId !== event.pointerId) return
    const dx = event.clientX - drag.startX
    const dy = event.clientY - drag.startY
    if (!drag.dragging && Math.hypot(dx, dy) < DRAG_THRESHOLD_PX) return
    drag.dragging = true
    drag.lastPos = clampToViewport(drag.originLeft + dx, drag.originTop + dy)
    setPos({ ...drag.lastPos, panelHeight: drag.panelHeight })
  }

  const endDrag = (event, cancelled) => {
    const drag = dragRef.current
    if (!drag || drag.pointerId !== event.pointerId) return
    dragRef.current = null
    try { event.currentTarget.releasePointerCapture(event.pointerId) } catch { /* Already released. */ }
    if (!drag.dragging) return
    draggedRef.current = !cancelled
    const box = wrapRef.current?.getBoundingClientRect() || { width: 0, height: 0 }
    const parked = parkedAt(drag.lastPos.left, drag.lastPos.top, box.width, box.height)
    setSnapping(true)
    clearTimeout(snapTimerRef.current)
    snapTimerRef.current = setTimeout(() => setSnapping(false), SNAP_MS)
    setPos(parked)
    try { localStorage.setItem(POS_STORAGE_KEY, JSON.stringify(parked)) } catch { /* Position remains valid for this visit. */ }
  }

  const handleFabClick = () => {
    if (draggedRef.current) {
      draggedRef.current = false
      return
    }
    toggle()
  }

  useEffect(() => {
    const showcase = document.querySelector('.showcase')
    if (!showcase) return
    const observer = new IntersectionObserver(([entry]) => setOverShowcase(entry.isIntersecting), { threshold: 0.02 })
    observer.observe(showcase)
    return () => observer.disconnect()
  }, [])

  // Grow inward from parked edges, reserving the nav, launcher and safe areas.
  // A far-inset position is brought closer to its edge while the panel is open.
  const margin = edgeMargin(viewportWidth)
  const launcherHeight = viewportWidth >= 768 ? 116 : 94
  const vSide = pos?.vSide || 'bottom'
  const hSide = pos?.hSide || 'right'
  const oppositeSide = vSide === 'top' ? 'bottom' : 'top'
  const defaultBottom = Math.min(20, Math.max(10, viewportWidth * 0.02))
  const minimumInset = vSide === 'top' ? NAV_CLEARANCE : pos ? margin : defaultBottom
  const oppositeInset = vSide === 'top' ? margin : NAV_CLEARANCE
  const minimumPanel = Math.min(360, Math.max(0, viewportHeight - minimumInset - oppositeInset - launcherHeight - PANEL_GAP))
  const maximumInset = Math.max(minimumInset, viewportHeight - oppositeInset - launcherHeight - (open && !compact ? minimumPanel + PANEL_GAP : 0))
  const verticalInset = Math.min(maximumInset, Math.max(minimumInset, pos?.vInset || minimumInset))
  const wrapperStyle = {
    '--cbot-viewport-height': `${viewportHeight}px`,
    '--cbot-anchor-inset': `max(${verticalInset}px, env(safe-area-inset-${vSide}))`,
    '--cbot-opposite-inset': `max(${oppositeInset}px, env(safe-area-inset-${oppositeSide}))`,
    ...(pos && !pos.hSide
      ? { left: pos.left, top: pos.top, right: 'auto', bottom: 'auto', '--cbot-panel-height': `${pos.panelHeight}px` }
      : {
          [hSide]: `max(${margin}px, env(safe-area-inset-${hSide}))`,
          [hSide === 'left' ? 'right' : 'left']: 'auto',
          [vSide]: 'var(--cbot-anchor-inset)',
          [oppositeSide]: 'auto',
        }),
  }

  return (
    <div ref={setWrapRef} className={cx('cbot', {
      'cbot--hidden': hidden,
      'cbot--snapping': snapping,
      'cbot--left': pos?.hSide === 'left',
      'cbot--top': vSide === 'top',
      'cbot--compact': compact,
      'cbot--open': open,
    })} style={wrapperStyle}>
      {hasOpened && <div className="cbot-panel" id={panelId} role="dialog" aria-label="Chat with Yondr, the GoYo travel bot" hidden={!open}>
        <YondrChat onMotion={play} onClose={close} autoFocus={open} />
      </div>}
      <button ref={launcherRef} className="cbot-fab" type="button" onClick={handleFabClick}
        onPointerDown={onFabPointerDown} onPointerMove={onFabPointerMove}
        onPointerUp={event => endDrag(event, false)} onPointerCancel={event => endDrag(event, true)}
        aria-expanded={open} aria-controls={hasOpened ? panelId : undefined}
        aria-label={open ? 'Minimize chat with Yondr' : 'Chat with Yondr, the GoYo travel bot'}>
        {avatarReady ? <AvatarFallback><Suspense fallback={<AvatarPlaceholder />}>
          <YondrAvatar motion={motion} paused={hidden || (compact && open)} trackPointer="page" />
        </Suspense></AvatarFallback> : <AvatarPlaceholder />}
      </button>
    </div>
  )
}
