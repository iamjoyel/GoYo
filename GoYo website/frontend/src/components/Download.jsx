import { m, useMotionValue, useReducedMotion, useSpring } from 'motion/react'
import { Plane } from 'lucide-react'
import StoreBadges from './StoreBadges.jsx'
import Reveal from './Reveal.jsx'
import { LogoMark } from './Logo.jsx'
import useMediaQuery from '../hooks/useMediaQuery.js'
import { SPRING_SLOW } from '../lib/motion.js'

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
  const reduce = useReducedMotion()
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
    // Slides out like a ticket leaving its sleeve the first time it is seen.
    <m.div
      className="pass-wrap"
      initial={{ opacity: 0, y: 40, rotate: -2 }}
      whileInView={{ opacity: 1, y: 0, rotate: 0 }}
      viewport={{ once: true, amount: 0.35 }}
      transition={SPRING_SLOW}
    >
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
    </m.div>
  )
}

export default function Download() {
  return (
    <section className="download" id="download">
      <div className="wrap download-inner">
        <Reveal as="h2" className="section-heading">
          Pack GoYo before you pack anything else.
        </Reveal>
        <Reveal as="p" index={1} className="download-sub">
          Free on iOS and Android. Your first itinerary takes about a minute.
        </Reveal>
        <BoardingPass />
      </div>
    </section>
  )
}
