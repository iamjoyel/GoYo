import { useEffect, useId, useRef, useState } from 'react'
import { ArrowUp, ArrowUpRight, Compass, Map, MessageCircle, Minus, RotateCcw, Mail } from 'lucide-react'
import { answer, CONTACT_MAIL_URL } from '../../lib/botBrain.js'
import YondrMark from './YondrMark.jsx'

const STARTERS = [
  { icon: Compass, label: 'Find somewhere worth going', detail: 'Explore spots with GoYo', question: 'How do I explore spots?' },
  { icon: Map, label: 'Make room for adventure', detail: 'Get to know the trip planner', question: 'How do itineraries work?' },
  { icon: MessageCircle, label: 'Meet your kind of traveller', detail: 'See how Connect works', question: 'How does Connect work?' },
]

/** Swap answerQuestion for a sync or async adapter returning { reply, mail, gesture }.
 * The second argument supplies { signal, history }; messages remain local to this mount.
 */
export default function YondrChat({ answerQuestion = answer, onMotion, onClose, autoFocus = false }) {
  const [messages, setMessages] = useState([])
  const [input, setInput] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const list = useRef(null)
  const field = useRef(null)
  const pending = useRef(null)
  const composing = useRef(false)
  const suppressFocusMotion = useRef(false)
  const titleId = useId()
  const helpId = useId()

  useEffect(() => () => pending.current?.abort(), [])
  useEffect(() => {
    if (list.current) list.current.scrollTop = messages.length || busy || error ? list.current.scrollHeight : 0
  }, [messages, busy, error])
  useEffect(() => {
    if (!autoFocus) return
    // Programmatic opening focus must not replace the greeting animation.
    suppressFocusMotion.current = true
    field.current?.focus({ preventScroll: true })
    suppressFocusMotion.current = false
    if (list.current) list.current.scrollTop = list.current.scrollHeight
  }, [autoFocus])

  async function send(raw) {
    const text = raw.trim()
    if (!text || pending.current) return
    const controller = new AbortController()
    pending.current = controller
    const history = [...messages, { role: 'user', text }]
    setMessages(history)
    setInput('')
    setError('')
    setBusy(true)
    onMotion?.('think')
    try {
      const [result] = await Promise.all([
        answerQuestion(text, { signal: controller.signal, history }),
        new Promise(resolve => {
          const timer = setTimeout(resolve, 950)
          controller.signal.addEventListener('abort', () => { clearTimeout(timer); resolve() }, { once: true })
        }),
      ])
      if (controller.signal.aborted) return
      if (!result || typeof result.reply !== 'string') throw new Error('Invalid response')
      setMessages(previous => [...previous, { role: 'bot', text: result.reply, mail: Boolean(result.mail) }])
      onMotion?.(result.gesture === 'wave' ? 'hello' : result.mail ? 'listen' : 'nod')
    } catch {
      if (controller.signal.aborted) return
      setError('That reply didn’t arrive. Please try your question again.')
      setInput(currentDraft => currentDraft || text)
      onMotion?.('listen')
    } finally {
      if (pending.current === controller) {
        pending.current = null
        setBusy(false)
      }
    }
  }

  function reset() {
    pending.current?.abort()
    pending.current = null
    setMessages([])
    setInput('')
    setBusy(false)
    setError('')
    onMotion?.('hello')
    suppressFocusMotion.current = true
    field.current?.focus({ preventScroll: true })
    suppressFocusMotion.current = false
  }

  return (
    <section className="ynd-chat" aria-labelledby={titleId}>
      <header className="ynd-chat__header">
        <span className="ynd-chat__portrait"><YondrMark /><i /></span>
        <div className="ynd-chat__identity"><h2 id={titleId}>Yondr<span>GOYO GUIDE</span></h2><p>Here for your next adventure</p></div>
        <button type="button" className="ynd-icon-button" onClick={reset} aria-label="Start a new conversation" title="New conversation"><RotateCcw size={17} /></button>
        {onClose && <button type="button" className="ynd-icon-button" onClick={onClose} aria-label="Minimize chat"><Minus size={19} /></button>}
      </header>

      <div className="ynd-chat__body" ref={list}>
        {messages.length === 0 ? (
          <div className="ynd-welcome">
            <h3>Hey, explorer.<br />Where shall we start?</h3>
            <p>I’m Yondr, your GoYo guide. Let’s get you ready to explore, plan, and connect.</p>
            <div className="ynd-starters">
              {STARTERS.map(({ icon: Icon, label, detail, question }) => (
                <button type="button" key={question} onClick={() => send(question)}>
                  <span className="ynd-starter-icon"><Icon size={19} strokeWidth={1.7} /></span>
                  <span><strong>{label}</strong><small>{detail}</small></span>
                  <ArrowUpRight size={16} />
                </button>
              ))}
            </div>
            <button className="ynd-text-button" type="button" onClick={() => send('What is GoYo?')}>New here? Get to know GoYo <ArrowUpRight size={14} /></button>
          </div>
        ) : (
          <>
            <p className="ynd-conversation-label">YOUR CONVERSATION WITH YONDR</p>
            <div role="log" aria-label="Conversation" aria-live="polite" aria-relevant="additions" className="ynd-messages">
              {messages.map((message, i) => <div className={`ynd-message ynd-message--${message.role}`} key={i}>
                <span className="ynd-message__author">{message.role === 'user' ? 'You' : 'Yondr'}</span>
                <p>{message.text}</p>
                {message.mail && <a href={CONTACT_MAIL_URL}><Mail size={15} /> Email the GoYo crew <ArrowUpRight size={14} /></a>}
              </div>)}
            </div>
            {busy && <div className="ynd-typing" role="status"><span className="ynd-typing__dots"><i /><i /><i /></span> Yondr is thinking</div>}
            {error && <p className="ynd-error" role="alert">{error}</p>}
          </>
        )}
      </div>

      <footer className="ynd-chat__footer">
        {messages.length > 0 && <div className="ynd-followups">{['Explore spots', 'Plan a trip', 'Connect'].map(question => <button type="button" key={question} disabled={busy} onClick={() => send(question)}>{question}</button>)}</div>}
        <form className="ynd-composer" onSubmit={event => { event.preventDefault(); if (!composing.current) send(input) }}>
          <input ref={field} value={input} onChange={event => setInput(event.target.value)} onFocus={() => { if (!busy && !suppressFocusMotion.current) onMotion?.('listen') }} onCompositionStart={() => { composing.current = true }} onCompositionEnd={() => { composing.current = false }} onKeyDown={event => { if (event.key === 'Enter' && (event.nativeEvent.isComposing || composing.current)) event.preventDefault() }} aria-label="Ask Yondr a question" aria-describedby={helpId} placeholder="A little curious? Ask away…" maxLength={500} autoComplete="off" />
          <button type="submit" aria-label="Send message" disabled={busy || !input.trim()}><ArrowUp size={20} strokeWidth={2} /></button>
        </form>
        <p id={helpId} className="ynd-chat__note"><span />Your guide to GoYo · Replies from the app FAQ</p>
      </footer>
    </section>
  )
}
