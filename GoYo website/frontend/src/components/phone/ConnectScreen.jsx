import { X, Heart, MessageCircle, MapPin, BadgeCheck, PartyPopper } from 'lucide-react'
import PhoneChrome from './PhoneChrome.jsx'

const CARDS = [
  {
    name: 'Maya, 26',
    route: 'Lisbon → Bali · April',
    match: '92% same route',
    chips: ['Surf', 'Street food', 'Sunsets'],
    monogram: 'M',
    tone: 'a',
  },
  {
    name: 'Jonas, 29',
    route: 'Berlin → Bali · April',
    match: '87% same route',
    chips: ['Diving', 'Coffee', 'Temples'],
    monogram: 'J',
    tone: 'b',
  },
  {
    name: 'Priya, 24',
    route: 'Mumbai → Bali · May',
    match: '81% same route',
    chips: ['Hikes', 'Photography'],
    monogram: 'P',
    tone: 'c',
  },
]

export default function ConnectScreen() {
  return (
    <PhoneChrome activeTab="connect">
      <div className="cn">
        <div className="cn-header">
          <strong>Connect</strong>
          <span>
            <MapPin size={11} strokeWidth={2.6} /> Travellers near Canggu
          </span>
        </div>

        <div className="cn-match" aria-hidden="true">
          <PartyPopper size={13} strokeWidth={2.3} />
          <span>
            <strong>It’s a match!</strong> Say hi to Maya with an intro.
          </span>
        </div>

        <div className="cn-stack">
          {CARDS.map((c, i) => (
            <div key={c.name} className={`cn-card cn-card--${i} cn-card--tone-${c.tone}`}>
              <div className="cn-portrait" aria-hidden="true">
                <span className="cn-monogram">{c.monogram}</span>
                <svg viewBox="0 0 100 40" preserveAspectRatio="none" className="cn-hills">
                  <path d="M0 40 L0 26 C18 12 34 30 52 20 C70 10 84 24 100 16 L100 40 Z" />
                </svg>
              </div>
              <div className="cn-info">
                <div className="cn-name-row">
                  <strong>{c.name}</strong>
                  <span className="cn-verify">
                    <BadgeCheck size={12} strokeWidth={2.4} /> photo-checked
                  </span>
                </div>
                <span className="cn-route">{c.route}</span>
                <span className="cn-score">{c.match}</span>
                <div className="cn-chips">
                  {c.chips.map((chip) => (
                    <span key={chip}>{chip}</span>
                  ))}
                </div>
              </div>
            </div>
          ))}
        </div>

        <div className="cn-actions" aria-hidden="true">
          <span className="cn-btn cn-btn--skip">
            <X size={17} strokeWidth={2.6} />
          </span>
          <span className="cn-btn cn-btn--intro">
            <MessageCircle size={15} strokeWidth={2.4} />
          </span>
          <span className="cn-btn cn-btn--like">
            <Heart size={17} strokeWidth={2.5} />
          </span>
        </div>
      </div>
    </PhoneChrome>
  )
}
