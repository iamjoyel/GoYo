import cx from 'classnames'
import { Search, Star, MapPin, Bookmark, Flag, Plus, Bell } from 'lucide-react'
import PhoneChrome from './PhoneChrome.jsx'

const CHIPS = ['All', 'Nature', 'Food & drink', 'Views', 'Culture']

const PINS = [
  { left: '22%', top: '30%' },
  { left: '68%', top: '18%' },
  { left: '78%', top: '58%' },
  { left: '38%', top: '66%' },
]

export default function ExploreScreen() {
  return (
    <PhoneChrome activeTab="explore">
      <div className="ex">
        <div className="ex-search">
          <Search size={13} strokeWidth={2.4} />
          <span>Search spots, cities…</span>
        </div>
        <div className="ex-chips">
          {CHIPS.map((c, i) => (
            <span key={c} className={cx('ex-chip', { active: i === 1 })}>
              {c}
            </span>
          ))}
        </div>

        <div className="ex-map">
          <svg viewBox="0 0 360 400" preserveAspectRatio="xMidYMid slice" aria-hidden="true">
            {/* water */}
            <rect width="360" height="400" fill="#0D1A2B" />
            {/* landmasses */}
            <path
              d="M-30 90 C40 40 130 55 180 95 C235 140 300 120 400 160 L400 430 L-30 430 Z"
              fill="#152238"
            />
            <path
              d="M240 -20 C290 10 330 5 380 -10 L390 60 C330 80 280 60 240 30 Z"
              fill="#152238"
            />
            {/* parkland */}
            <ellipse cx="120" cy="250" rx="70" ry="46" fill="#17BBAE" opacity="0.10" />
            <ellipse cx="270" cy="320" rx="60" ry="40" fill="#17BBAE" opacity="0.08" />
            {/* roads */}
            <path d="M-10 210 C90 190 160 240 240 225 C300 214 340 235 375 228" stroke="#24344F" strokeWidth="5" fill="none" />
            <path d="M120 430 C140 330 110 260 150 170 C170 120 160 60 175 -10" stroke="#24344F" strokeWidth="4" fill="none" />
            <path d="M250 430 C255 360 290 300 340 280" stroke="#1E2C44" strokeWidth="3" fill="none" />
            {/* hiking trail */}
            <path
              className="ex-trail"
              d="M80 118 C130 150 150 210 210 235 C255 253 268 300 282 336"
              stroke="#4EE2D6"
              strokeWidth="2.4"
              strokeDasharray="7 6"
              strokeLinecap="round"
              fill="none"
            />
          </svg>

          {PINS.map((p, i) => (
            <span key={i} className="ex-pin" style={{ left: p.left, top: p.top, '--d': `${i * 0.6}s` }}>
              <i />
            </span>
          ))}
          <span className="ex-pin ex-pin--selected" style={{ left: '52%', top: '44%' }}>
            <MapPin size={15} strokeWidth={2.6} />
          </span>

          <span className="ex-nearby">
            <Bell size={11} strokeWidth={2.6} />
            Great spot 400 m away
          </span>

          <button className="ex-fab" type="button" tabIndex={-1} aria-hidden="true">
            <Plus size={17} strokeWidth={2.8} />
          </button>
        </div>

        <div className="ex-sheet">
          <div className="ex-sheet-grab" />
          <div className="ex-card">
            <div className="ex-card-art" aria-hidden="true">
              <svg viewBox="0 0 84 84" preserveAspectRatio="xMidYMid slice">
                <rect width="84" height="84" fill="#123043" />
                <circle cx="62" cy="22" r="10" fill="#FFB020" opacity="0.9" />
                <path d="M0 62 L26 30 L44 52 L58 38 L84 66 L84 84 L0 84 Z" fill="#17BBAE" opacity="0.75" />
                <path d="M38 12 C40 30 36 44 40 62" stroke="#4EE2D6" strokeWidth="3" fill="none" opacity="0.8" />
              </svg>
            </div>
            <div className="ex-card-info">
              <strong>Sekumpul Falls</strong>
              <span className="ex-card-meta">
                <Star size={11} strokeWidth={0} fill="#FFB020" /> 4.8 · Nature · 2.1 km away
              </span>
              <span className="ex-card-verified">
                <Flag size={10} strokeWidth={2.6} /> Traveller-added · reviewed
              </span>
            </div>
            <span className="ex-card-save">
              <Bookmark size={15} strokeWidth={2.4} />
            </span>
          </div>
        </div>
      </div>
    </PhoneChrome>
  )
}
