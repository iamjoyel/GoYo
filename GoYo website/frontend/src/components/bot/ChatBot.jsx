import { useEffect, useRef, useState } from 'react'
import cx from 'classnames'
import { X, Send, Mail } from 'lucide-react'
import TravellerBot from './TravellerBot.jsx'
import { answer, CONTACT_MAIL_URL, QUICK_QUESTIONS } from '../../lib/botBrain.js'

const GREETING =
  'Hey! I’m Yondr, GoYo’s travel bot. Ask me anything about the app — or tap a question below.'

export default function ChatBot() {
  const [open, setOpen] = useState(false)
  const [seen, setSeen] = useState(false)
  const [messages, setMessages] = useState([])
  const [typing, setTyping] = useState(false)
  const [input, setInput] = useState('')
  const gestureRef = useRef({ name: null, id: 0 })
  const listRef = useRef(null)
  const inputRef = useRef(null)
  const timerRef = useRef(null)

  const gesture = (name) => {
    gestureRef.current = { name, id: gestureRef.current.id + 1 }
  }

  const toggle = () => {
    setOpen((prev) => {
      const next = !prev
      if (next) {
        setSeen(true)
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

  return (
    <div className="cbot">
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
        onClick={toggle}
        aria-expanded={open}
        aria-label={open ? 'Close chat' : 'Chat with Yondr, the GoYo travel bot'}
      >
        <TravellerBot gestureRef={gestureRef} />
        {!open && !seen && <span className="cbot-bubble">Questions? Ask me!</span>}
      </button>
    </div>
  )
}
