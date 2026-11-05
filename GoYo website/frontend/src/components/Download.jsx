import { m, useMotionValue, useSpring } from 'motion/react'
import usePrefersReducedMotion from '../hooks/usePrefersReducedMotion.js'
import { Plane } from 'lucide-react'
import StoreBadges, { IosNote } from './StoreBadges.jsx'
import Reveal from './Reveal.jsx'
import WordReveal from './WordReveal.jsx'
import { LogoMark } from './Logo.jsx'
import useMediaQuery from '../hooks/useMediaQuery.js'

const FIELDS = [
  ['Passenger', 'You'],
  ['Gate', 'Anywhere'],
  ['Seat', 'Window'],
  ['Departs', 'Now'],
]

// Critically damped, so the tilt follows the pointer without wobbling.
const TILT_SPRING = { stiffness: 180, damping: 27 }
const MAX_TILT = 6 // degrees

function BoardingPass() {
  const finePointer = useMediaQuery('(hover: hover) and (pointer: fine)')
  const reduce = usePrefersReducedMotion()
  const tilt = finePointer && !reduce
  const rotateX = useSpring(useMotionValue(0), TILT_SPRING)
  const rotateY = useSpring(useMotionValue(0), TILT_SPRING)

  // The pass leans toward the pointer: feedback that it is a thing you can
  // hold, answered on every move rather than when the pointer stops.
  const onPointerMove = (e) => {
    const r = e.currentTarget.getBoundingClientRect()
    rotateY.set(((e.clientX - r.left) / r.width - 0.5) * 2 * MAX_TILT)
    rotateX.set(-((e.clientY - r.top) / r.height - 0.5) * 2 * MAX_TILT)
  }
  const onPointerLeave = () => {
    rotateX.set(0)
    rotateY.set(0)
  }

  return (
    // The pass tips up off the table and rises into place as it scrolls in,
    // and follows the scroll back down if you reverse: a CSS scroll-driven
    // animation on .pass-wrap (index.css), so the compositor runs it.
    <div className="pass-wrap">
      <m.div
        className="pass"
        style={tilt ? { rotateX, rotateY } : undefined}
        onPointerMove={tilt ? onPointerMove : undefined}
        onPointerLeave={tilt ? onPointerLeave : undefined}
      >
        <div className="pass-main">
          <div className="pass-top">
            <span className="pass-brand">
              <LogoMark size={24} />
              <strong>GoYo Air</strong>
            </span>
            <span className="pass-flight">
              GY-026 <Plane aria-hidden="true" />
            </span>
          </div>
          <dl className="pass-fields">
            {FIELDS.map(([label, value]) => (
              <div key={label}>
                <dt>{label}</dt>
                <dd>{value}</dd>
              </div>
            ))}
          </dl>
          <StoreBadges variant="pass" />
        </div>
        <div className="pass-stub" aria-hidden="true">
          <LogoMark size={44} />
          <span>Boarding</span>
        </div>
      </m.div>
    </div>
  )
}

export default function Download() {
  return (
    <section className="download" id="download">
      <div className="wrap download-inner">
        <WordReveal text="Pack GoYo before you pack anything else." className="section-heading" />
        <Reveal as="p" index={1} className="download-sub">
          Free on Android. Your first itinerary takes about a minute.
        </Reveal>
        <div className="download-actions">
          <BoardingPass />
          {/* At a desk the app is a phone away: the code opens the listing on
              the phone in hand. Below 1024px the badge itself is the way. */}
          <div className="download-qr">
            <img src="/badges/google-play-qr.svg" alt="QR code for GoYo on Google Play" width={168} height={168} />
            <p>Scan with your Android phone to open GoYo on Google Play.</p>
          </div>
        </div>
        <IosNote className="download-ios" />
      </div>
    </section>
  )
}
