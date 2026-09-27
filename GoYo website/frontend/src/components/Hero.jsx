import { useRef } from 'react'
import { m, useReducedMotion, useScroll, useTransform } from 'motion/react'
import { ArrowRight } from 'lucide-react'
import Photo from './Photo.jsx'
import DeviceFrame, { Screen } from './DeviceFrame.jsx'
import StoreBadges from './StoreBadges.jsx'
import useMediaQuery from '../hooks/useMediaQuery.js'
import { EASE_OUT, SPRING_SLOW } from '../lib/motion.js'

const LINES = ['Plan it.', 'Go see it.']

// Entrance order is the reading order: photo settles, headline, subline,
// actions. Travel only, no fade: text that starts transparent does not count
// as painted, and would hold the page's largest paint back until it arrived.
const rise = (delay) => ({
  initial: { y: 16 },
  animate: { y: 0 },
  transition: { duration: 0.7, ease: EASE_OUT, delay },
})

export default function Hero() {
  const ref = useRef(null)
  const wide = useMediaQuery('(min-width: 1024px)')
  const reduce = useReducedMotion()
  const { scrollYProgress } = useScroll({ target: ref, offset: ['start start', 'end start'] })
  // Depth on scroll: the landscape drifts slower than the page and the phone
  // faster. Phones keep the drift subtle; reduced motion switches it off.
  const photoY = useTransform(scrollYProgress, [0, 1], ['0%', wide ? '30%' : '15%'])
  const deviceY = useTransform(scrollYProgress, [0, 1], [0, -140])

  return (
    <section className="hero" id="top" ref={ref}>
      <div className="hero-media">
        <m.div
          className="hero-photo"
          style={reduce ? undefined : { y: photoY }}
          initial={{ scale: 1.06 }}
          animate={{ scale: 1 }}
          transition={{ duration: 1.4, ease: EASE_OUT }}
        >
          <Photo
            name="hero"
            portrait
            priority
            alt="A hiker standing on a rocky outcrop on the Quiraing, Isle of Skye, under a wide sky"
          />
        </m.div>
        <div className="hero-scrim" />
      </div>

      <div className="wrap hero-inner">
        <h1 className="hero-title">
          {LINES.map((line, i) => (
            <span className="hero-line" key={line}>
              <m.span
                initial={{ y: '105%' }}
                animate={{ y: '0%' }}
                transition={{ duration: 0.9, ease: EASE_OUT, delay: 0.15 + i * 0.08 }}
              >
                {line}
              </m.span>
            </span>
          ))}
        </h1>
        <m.p className="hero-sub" {...rise(0.4)}>
          Find spots worth the detour, plan every day with real travel times, and meet travellers
          heading your way.
        </m.p>
        <m.div className="hero-cta" {...rise(0.5)}>
          <StoreBadges variant="hero" />
          <a className="link-arrow link-arrow--on-photo" href="/how-it-works">
            See how it works
            <ArrowRight aria-hidden="true" />
          </a>
        </m.div>
      </div>

      {wide && (
        <m.div className="hero-device" style={reduce ? undefined : { y: deviceY }}>
          <m.div initial={{ opacity: 0, y: 80 }} animate={{ opacity: 1, y: 0 }} transition={{ ...SPRING_SLOW, delay: 0.35 }}>
            <DeviceFrame>
              <Screen
                name="checkin"
                alt="A GoYo spot card for Salisbury Crags, with +15 XP for checking in when you get there"
                sizes="300px"
                priority
              />
            </DeviceFrame>
          </m.div>
        </m.div>
      )}
    </section>
  )
}
