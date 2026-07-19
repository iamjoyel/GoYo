import { Plane } from 'lucide-react'
import StoreBadges from './StoreBadges.jsx'
import { LogoMark } from './Logo.jsx'

function Barcode() {
  // Decorative stripes only — not a real barcode.
  const bars = [3, 1, 2, 1, 3, 2, 1, 1, 2, 3, 1, 2, 2, 1, 3, 1, 2, 1, 1, 3, 2, 1, 3, 1, 2]
  let x = 0
  return (
    <svg viewBox="0 0 60 46" className="bp-barcode" aria-hidden="true">
      {bars.map((w, i) => {
        const rect = <rect key={i} x={x} y="0" width={w} height="46" />
        x += w + 1.4
        return rect
      })}
    </svg>
  )
}

export default function Download() {
  return (
    <section className="download" id="download">
      <div className="dl-glow" aria-hidden="true" />
      <div className="dl-inner">
        <p className="eyebrow mono">Final boarding</p>
        <h2 className="dl-heading">Pack GoYo before you pack anything else.</h2>
        <p className="dl-sub">
          Free on iOS and Android. Your first itinerary takes about a minute.
        </p>

        <div className="boarding-pass">
          <div className="bp-main">
            <div className="bp-top">
              <span className="bp-brand">
                <LogoMark size={22} />
                <strong>GoYo Air</strong>
              </span>
              <span className="bp-flight mono">
                GY-026 <Plane size={13} strokeWidth={2.4} />
              </span>
            </div>
            <div className="bp-row">
              <div>
                <span className="bp-label mono">Passenger</span>
                <span className="bp-value">You</span>
              </div>
              <div>
                <span className="bp-label mono">Gate</span>
                <span className="bp-value">Anywhere</span>
              </div>
              <div>
                <span className="bp-label mono">Seat</span>
                <span className="bp-value">Window</span>
              </div>
              <div>
                <span className="bp-label mono">Departs</span>
                <span className="bp-value">Now</span>
              </div>
            </div>
            <StoreBadges variant="pass" />
          </div>
          <div className="bp-stub" aria-hidden="true">
            <Barcode />
            <span className="bp-stub-text mono">GYO · BOARDING</span>
          </div>
        </div>
      </div>
    </section>
  )
}
