import { useCallback, useEffect, useRef, useState } from 'react'
import cx from 'classnames'
import { X, Send, Mail } from 'lucide-react'
import TravellerBot from './TravellerBot.jsx'
import { answer, CONTACT_MAIL_URL, QUICK_QUESTIONS } from '../../lib/botBrain.js'
import { snapToEdge } from '../../lib/botSnap.js'

const GREETING =
  'Hey! I’m Yondr, GoYo’s travel bot. Ask me anything about the app — or tap a question below.'

const POS_STORAGE_KEY = 'yondr-bot-pos'
const DRAG_THRESHOLD_PX = 4
// Matches the left/top transition in chatbot.css, so the class is dropped as
// the glide finishes rather than lingering and animating the next drag.
const SNAP_MS = 280

export default function ChatBot() {
  const [open, setOpen] = useState(false)
  const [messages, setMessages] = useState([])
  const [typing, setTyping] = useState(false)
  const [input, setInput] = useState('')
  const [overShowcase, setOverShowcase] = useState(false)
  const [pos, setPos] = useState(null)
  const [snapping, setSnapping] = useState(false)
  const gestureRef = useRef({ name: null, id: 0 })
  const listRef = useRef(null)
  const inputRef = useRef(null)
  const timerRef = useRef(null)
  const wrapRef = useRef(null)
  const dragRef = useRef(null)
  const draggedRef = useRef(false)
  const snapTimerRef = useRef(null)

  useEffect(() => () => clearTimeout(snapTimerRef.current), [])

  const gesture = (name) => {
    gestureRef.current = { name, id: gestureRef.current.id + 1 }
  }

  const toggle = () => {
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

  // Keep the wrapper's dragged position inside the viewport, using its live measured size.
  const clampToViewport = useCallback((left, top) => {
    const el = wrapRef.current
    const w = el ? el.offsetWidth : 0
    const h = el ? el.offsetHeight : 0
    const maxLeft = Math.max(0, window.innerWidth - w)
    const maxTop = Math.max(0, window.innerHeight - h)
    return { left: Math.min(Math.max(left, 0), maxLeft), top: Math.min(Math.max(top, 0), maxTop) }
  }, [])

  // Which side the bot rests against travels with the position: deriving it at
  // render time would mean reading layout mid-render, which goes stale.
  const parkedAt = useCallback(
    (left, top, width) => {
      const snapped = snapToEdge(left, width, window.innerWidth)
      const clamped = clampToViewport(snapped, top)
      return {
        left: clamped.left,
        top: clamped.top,
        side: snapped + width / 2 < window.innerWidth / 2 ? 'left' : 'right',
      }
    },
    [clampToViewport],
  )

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
        if (saved && Number.isFinite(saved.left) && Number.isFinite(saved.top)) {
          setPos(parkedAt(saved.left, saved.top, node.offsetWidth))
        }
      } catch {
        // keep the default anchored position
      }
    },
    [parkedAt],
  )

  // A resize or rotation would otherwise leave a parked bot floating inside the
  // new viewport, so re-park it on the nearer side rather than only clamping.
  useEffect(() => {
    const onResize = () =>
      setPos((p) => (p ? parkedAt(p.left, p.top, wrapRef.current?.offsetWidth ?? 0) : p))
    window.addEventListener('resize', onResize)
    return () => window.removeEventListener('resize', onResize)
  }, [parkedAt])

  // The wrapper is a column with the panel above the FAB, so top pins the panel's
  // top edge: opening the chat grows the box downward by ~480px and a position
  // clamped against the FAB alone would drop the panel below the fold. Watching
  // the box itself re-clamps on open, on close, and on any other size change.
  useEffect(() => {
    const el = wrapRef.current
    if (!el) return
    const ro = new ResizeObserver(() => setPos((p) => (p ? clampToViewport(p.left, p.top) : p)))
    ro.observe(el)
    return () => ro.disconnect()
  }, [clampToViewport])

  const onFabPointerDown = (e) => {
    if (e.pointerType === 'mouse' && e.button !== 0) return
    const wrap = wrapRef.current
    if (!wrap) return
    // Reset here rather than only in the click handler: a drag ended by
    // pointercancel is never followed by a click, which would otherwise leave
    // the flag set and swallow the next legitimate tap.
    draggedRef.current = false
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
    const width = wrap ? wrap.offsetWidth : 0
    const parked = parkedAt(drag.lastPos.left, drag.lastPos.top, width)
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

  return (
    <div
      ref={setWrapRef}
      className={cx('cbot', {
        'cbot--hidden': overShowcase && !open,
        'cbot--snapping': snapping,
        // Children hug the right edge by default; parked left they must hug the
        // left, or opening the panel widens the box and shoves the bot sideways.
        'cbot--left': pos?.side === 'left',
      })}
      style={pos ? { left: pos.left, top: pos.top, right: 'auto', bottom: 'auto' } : undefined}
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
        <TravellerBot gestureRef={gestureRef} />
      </button>
    </div>
  )
}
