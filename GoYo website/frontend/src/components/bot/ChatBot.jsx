import { Component, lazy, Suspense, useCallback, useEffect, useRef, useState } from 'react'
import cx from 'classnames'
import { X, Send, Mail } from 'lucide-react'
import { LogoMark } from '../Logo.jsx'
import { answer, CONTACT_MAIL_URL, QUICK_QUESTIONS } from '../../lib/botBrain.js'
import { edgeMargin, sideFor, panelHeight, parkedInset, boxHeight } from '../../lib/botSnap.js'

// The 3D avatar pulls in three.js, which costs seconds of main thread on a
// mid-range phone, so it loads only when the visitor opens the chat; the
// plain mark stands in until then. It used to load on the first interaction,
// which is usually the first scroll: measured 2026-11-05, that froze the page
// for 0.3 s on a laptop and about 2 s on a mid-range phone, and smooth
// scrolling then leapt ~100px to catch up.
const TravellerBot = lazy(() => import('./TravellerBot.jsx'))

function AvatarPlaceholder() {
  return (
    <span className="cbot-fab-placeholder" aria-hidden="true">
      <LogoMark size={34} />
    </span>
  )
}

// If the avatar's chunk fails to load (a flaky connection, or a tab opened
// before a deploy replaced it), keep the mark instead of losing the page.
class AvatarBoundary extends Component {
  state = { failed: false }

  static getDerivedStateFromError() {
    return { failed: true }
  }

  render() {
    return this.state.failed ? <AvatarPlaceholder /> : this.props.children
  }
}

// A bot parked against the top edge stays clear of the floating nav capsule.
const NAV_CLEARANCE = 88

const GREETING =
  'Hey! I’m Yondr, GoYo’s travel bot. Ask me anything about the app, or tap a question below.'

const POS_STORAGE_KEY = 'yondr-bot-pos'
const DRAG_THRESHOLD_PX = 4
// Matches the left/top transition in chatbot.css, so the class is dropped as
// the glide finishes rather than lingering and animating the next drag.
const SNAP_MS = 280

// The window, the launcher's height (94px on phones, 116px from 768px up) and
// whether the panel sits beside the launcher (a short window, chatbot.css),
// measured together whenever the window changes, so the CSS stays the one
// place those breakpoints live.
function measure(wrap) {
  return {
    w: window.innerWidth,
    h: window.innerHeight,
    fab: wrap.querySelector('.cbot-fab')?.offsetHeight || 0,
    beside: getComputedStyle(wrap).flexDirection.startsWith('row'),
  }
}

export default function ChatBot() {
  const [open, setOpen] = useState(false)
  const [messages, setMessages] = useState([])
  const [typing, setTyping] = useState(false)
  const [input, setInput] = useState('')
  const [overShowcase, setOverShowcase] = useState(false)
  const [pos, setPos] = useState(null)
  const [snapping, setSnapping] = useState(false)
  const [avatarReady, setAvatarReady] = useState(false)
  // The window (and launcher) size the parked position is drawn against, kept in
  // state so a resize redraws it. Null until mounted, which leaves the CSS
  // defaults.
  const [viewport, setViewport] = useState(null)
  const gestureRef = useRef({ name: null, id: 0 })
  const listRef = useRef(null)
  const inputRef = useRef(null)
  const timerRef = useRef(null)
  const wrapRef = useRef(null)
  const dragRef = useRef(null)
  const draggedRef = useRef(false)
  const snapTimerRef = useRef(null)

  useEffect(() => () => clearTimeout(snapTimerRef.current), [])

  // Keep the wrapper's position inside the viewport, using its live measured
  // size. Declared before its first use in toggle() so the React Compiler can
  // still see the memoization it depends on.
  const clampToViewport = useCallback((left, top) => {
    const el = wrapRef.current
    const w = el ? el.offsetWidth : 0
    const h = el ? el.offsetHeight : 0
    const maxLeft = Math.max(0, window.innerWidth - w)
    const maxTop = Math.max(0, window.innerHeight - h)
    return { left: Math.min(Math.max(left, 0), maxLeft), top: Math.min(Math.max(top, 0), maxTop) }
  }, [])

  const gesture = (name) => {
    gestureRef.current = { name, id: gestureRef.current.id + 1 }
  }

  const toggle = () => {
    // Opening the chat is what loads the avatar (see TravellerBot above).
    if (!open) setAvatarReady(true)
    setOpen((prev) => {
      const next = !prev
      if (next) {
        gesture('wave')
        if (messages.length === 0) {
          setMessages([{ role: 'bot', text: GREETING }])
        }
      }
      return next
    })
  }

  const send = (raw) => {
    const text = raw.trim()
    if (!text || typing) return
    setInput('')
    setMessages((m) => [...m, { role: 'user', text }])
    setTyping(true)
    const delay = 550 + Math.min(700, text.length * 12)
    timerRef.current = setTimeout(() => {
      const a = answer(text)
      setMessages((m) => [...m, { role: 'bot', text: a.reply, mail: a.mail }])
      setTyping(false)
      gesture(a.gesture || 'nod')
    }, delay)
  }

  useEffect(() => () => clearTimeout(timerRef.current), [])

  // Dev-only: lets tests trigger gestures from the console.
  useEffect(() => {
    if (!import.meta.env.DEV) return
    window.__yondrGesture = gesture
    return () => {
      delete window.__yondrGesture
    }
  }, [])

  // Keep the newest message in view.
  useEffect(() => {
    const el = listRef.current
    if (el) el.scrollTop = el.scrollHeight
  }, [messages, typing])

  // Focus the input when the panel opens; Escape closes it.
  useEffect(() => {
    if (!open) return
    inputRef.current?.focus()
    const onKey = (e) => {
      if (e.key === 'Escape') setOpen(false)
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [open])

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
    return {
      hSide: sideFor(left, width, vw),
      hInset: margin,
      vSide,
      vInset: Math.max(vSide === 'top' ? NAV_CLEARANCE : margin, vInset),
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
      setViewport(measure(node))
      try {
        const saved = JSON.parse(localStorage.getItem(POS_STORAGE_KEY))
        const sides = ['left', 'right'].includes(saved?.hSide) && ['top', 'bottom'].includes(saved?.vSide)
        if (sides && Number.isFinite(saved.vInset)) {
          // hInset is recomputed: the margin is viewport-relative and the window
          // may be a different width than when this was saved. A position saved
          // before the floating nav existed may sit beneath it, so the top edge
          // gets the same clearance a fresh drag would.
          setPos({
            ...saved,
            hInset: edgeMargin(window.innerWidth),
            vInset: saved.vSide === 'top' ? Math.max(NAV_CLEARANCE, saved.vInset) : saved.vInset,
          })
        }
      } catch {
        // keep the default anchored position
      }
    },
    [],
  )

  // A parked bot keeps its sides and its saved inset through a resize or
  // rotation; the render below fits them to the new window. Re-parking from the
  // wrapper's box used to measure the open panel too, which could flip the bot
  // to the other edge and leave the panel off the screen.
  useEffect(() => {
    const onResize = () => {
      if (wrapRef.current) setViewport(measure(wrapRef.current))
      setPos((p) => (p?.hSide ? { ...p, hInset: edgeMargin(window.innerWidth) } : p))
    }
    window.addEventListener('resize', onResize)
    return () => window.removeEventListener('resize', onResize)
  }, [])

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
    drag.lastPos = clampToViewport(drag.originLeft + dx, drag.originTop + dy)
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
  // never closer to them than a notch or home indicator allows. The inset and
  // the panel's height are worked out here, from the box's size right now (open
  // or closed) and the window it is in: the inset was saved for the small
  // launcher, and the open panel adds up to 480px to it, which used to push the
  // header or the input off the screen.
  let wrapperStyle
  if (pos && viewport) {
    const margin = edgeMargin(viewport.w)
    const panel = panelHeight(viewport.h, margin, NAV_CLEARANCE, viewport.fab, viewport.beside)
    const sizing = { '--cbot-panel-h': `${panel}px` }
    if (pos.hSide) {
      const box = boxHeight(open, viewport.fab, panel, viewport.beside)
      const vInset = parkedInset(pos.vSide, pos.vInset, box, viewport.h, margin, NAV_CLEARANCE)
      wrapperStyle = {
        ...sizing,
        [pos.hSide]: `max(${pos.hInset}px, env(safe-area-inset-${pos.hSide}))`,
        [pos.hSide === 'left' ? 'right' : 'left']: 'auto',
        [pos.vSide]: `max(${vInset}px, env(safe-area-inset-${pos.vSide}))`,
        [pos.vSide === 'top' ? 'bottom' : 'top']: 'auto',
      }
    } else {
      wrapperStyle = { ...sizing, left: pos.left, top: pos.top, right: 'auto', bottom: 'auto' }
    }
  }

  return (
    <div
      ref={setWrapRef}
      className={cx('cbot', {
        'cbot--hidden': overShowcase && !open,
        'cbot--snapping': snapping,
        // Children hug the right edge by default; parked left they must hug the
        // left, or opening the panel widens the box and shoves the bot sideways.
        'cbot--left': pos?.hSide === 'left',
        // Beside the launcher (a short window), the two line up on the edge the
        // bot is anchored to, so opening never moves the launcher.
        'cbot--top': pos?.vSide === 'top',
      })}
      style={wrapperStyle}
    >
      {open && (
        <div className="cbot-panel" role="dialog" aria-label="Chat with Yondr, the GoYo travel bot">
          <header className="cbot-head">
            <div className="cbot-head-text">
              <strong>Yondr</strong>
              <span>GoYo’s travel bot</span>
            </div>
            <button className="cbot-close" type="button" onClick={() => setOpen(false)} aria-label="Close chat">
              <X size={16} strokeWidth={2.4} />
            </button>
          </header>

          <div className="cbot-msgs" ref={listRef}>
            {messages.map((m, i) => (
              <div key={i} className={cx('cbot-msg', `cbot-msg--${m.role}`)}>
                {m.text}
                {m.mail && (
                  <a className="cbot-mail" href={CONTACT_MAIL_URL}>
                    <Mail size={13} strokeWidth={2.3} /> Email the GoYo crew
                  </a>
                )}
              </div>
            ))}
            {typing && (
              <div className="cbot-msg cbot-msg--bot cbot-typing" aria-label="Yondr is typing">
                <i />
                <i />
                <i />
              </div>
            )}
          </div>

          <div className="cbot-chips">
            {QUICK_QUESTIONS.map((q) => (
              <button key={q} type="button" onClick={() => send(q)}>
                {q}
              </button>
            ))}
          </div>

          <form
            className="cbot-form"
            onSubmit={(e) => {
              e.preventDefault()
              send(input)
            }}
          >
            <input
              ref={inputRef}
              value={input}
              onChange={(e) => setInput(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === 'Enter') {
                  e.preventDefault()
                  send(input)
                }
              }}
              placeholder="Ask about the app…"
              aria-label="Your question"
              maxLength={200}
            />
            <button type="submit" aria-label="Send" disabled={!input.trim() || typing}>
              <Send size={15} strokeWidth={2.4} />
            </button>
          </form>
        </div>
      )}

      <button
        className="cbot-fab"
        type="button"
        onClick={handleFabClick}
        onPointerDown={onFabPointerDown}
        onPointerMove={onFabPointerMove}
        onPointerUp={(e) => endDrag(e, false)}
        onPointerCancel={(e) => endDrag(e, true)}
        aria-expanded={open}
        aria-label={open ? 'Close chat' : 'Chat with Yondr, the GoYo travel bot'}
      >
        {avatarReady ? (
          <AvatarBoundary>
            <Suspense fallback={<AvatarPlaceholder />}>
              {/* Animates only while the chat is open; closed, it holds still. */}
              <TravellerBot gestureRef={gestureRef} active={open} />
            </Suspense>
          </AvatarBoundary>
        ) : (
          <AvatarPlaceholder />
        )}
      </button>
    </div>
  )
}
