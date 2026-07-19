import cx from 'classnames'
import {
  ChevronLeft,
  ShoppingBag,
  Mountain,
  UtensilsCrossed,
  Footprints,
  Check,
  ChevronsRight,
  Sparkles,
} from 'lucide-react'
import PhoneChrome from './PhoneChrome.jsx'

const DAYS = ['Day 1', 'Day 2', 'Day 3', 'Day 4', 'Day 5']

const ITEMS = [
  { time: '09:00', name: 'Ubud Art Market', Icon: ShoppingBag, done: true },
  { time: '11:30', name: 'Tegalalang Rice Terraces', Icon: Mountain, done: true },
  { time: '14:00', name: 'Lunch — Sari Organik', Icon: UtensilsCrossed, done: false },
  { time: '16:30', name: 'Campuhan Ridge Walk', Icon: Footprints, done: false },
]

export default function ItineraryScreen() {
  return (
    <PhoneChrome activeTab="home">
      <div className="it">
        <div className="it-header">
          <span className="it-back">
            <ChevronLeft size={16} strokeWidth={2.6} />
          </span>
          <div className="it-title">
            <strong>Bali Escape</strong>
            <span>5 days · 12 spots · Apr 14 – 18</span>
          </div>
          <span className="it-badge">
            <Sparkles size={11} strokeWidth={2.4} />
            Auto-drafted
          </span>
        </div>

        <div className="it-days" aria-hidden="true">
          {DAYS.map((d, i) => (
            <span key={d} className={cx('it-day', { done: i < 1, active: i === 1 })}>
              {d}
            </span>
          ))}
        </div>

        <div className="it-today">
          <span className="it-today-label">Day 2 · Ubud</span>
          <span className="it-today-count">2 of 4 done</span>
        </div>

        <div className="it-list">
          {ITEMS.map(({ time, name, Icon, done }, i) => (
            <div key={name} className={cx('it-item', { done })} style={{ '--i': i }}>
              <span className="it-time mono">{time}</span>
              <span className="it-node">{done ? <Check size={11} strokeWidth={3.2} /> : <Icon size={12} strokeWidth={2.3} />}</span>
              <span className="it-name">{name}</span>
            </div>
          ))}
        </div>

        <div className="it-slide" aria-hidden="true">
          <span className="it-slide-fill" />
          <span className="it-slide-knob">
            <ChevronsRight size={15} strokeWidth={2.8} />
          </span>
          <span className="it-slide-text">Slide to complete Day 2</span>
        </div>
      </div>
    </PhoneChrome>
  )
}
