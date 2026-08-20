import { useEffect, useRef, useState } from 'react'
import cx from 'classnames'
import PhoneCanvas from './three/PhoneRig.jsx'
import ExploreScreen from './phone/ExploreScreen.jsx'
import ItineraryScreen from './phone/ItineraryScreen.jsx'
import ConnectScreen from './phone/ConnectScreen.jsx'
import usePrefersReducedMotion from '../hooks/usePrefersReducedMotion.js'
import { progressFor, stageFor } from '../lib/showcaseProgress.js'

const STAGES = [
  {
    id: 'explore',
    waypoint: '01',
    name: 'Explore',
    coords: '8.4095° S · 115.1889° E — Bali',
    title: 'A map of places worth the detour.',
    body: 'Every spot on GoYo is added by travellers and checked by a review team before it goes live. Filter by what you’re into, save the keepers, and get a nudge when something great is nearby.',
    chips: ['Curated spots', 'Ratings & photos', 'Nearby alerts'],
    side: 'left',
  },
  {
    id: 'plan',
    waypoint: '02',
    name: 'Plan',
    coords: '41.9028° N · 12.4964° E — Rome',
    title: 'Five days, planned in five taps.',
    body: 'Tell the builder where you’re going and how you like to travel — it drafts every day for you. Reshuffle spots, then slide a day complete as you go.',
    chips: ['Day-by-day builder', 'Slide to complete', 'Trips on your home screen'],
    side: 'right',
  },
  {
    id: 'connect',
    waypoint: '03',
    name: 'Connect',
    coords: '38.7223° N · 9.1393° W — Lisbon',
    title: 'Company, if you want it.',
    body: 'Swipe through travellers heading the same way. Match, break the ice with an intro, and keep chatting live in-app. Reporting and photo checks keep it honest.',
    chips: ['Match & chat', 'Live messages', 'Safety built in'],
    side: 'left',
  },
]

export default function Showcase() {
  const outerRef = useRef(null)
  const stickyRef = useRef(null)
  const stageRef = useRef({ progress: 0, stage: 0 })
  const [stage, setStage] = useState(0)
  const [narrow, setNarrow] = useState(false)
  const reduced = usePrefersReducedMotion()

  useEffect(() => {
    const mq = window.matchMedia('(max-width: 900px)')
    const apply = () => setNarrow(mq.matches)
    apply()
    mq.addEventListener('change', apply)
    return () => mq.removeEventListener('change', apply)
  }, [])

  useEffect(() => {
    let raf = 0
    const measure = () => {
      raf = 0
      const el = outerRef.current
      if (!el) return
      const rect = el.getBoundingClientRect()
      const stickyH = stickyRef.current?.getBoundingClientRect().height ?? 0
      const p = progressFor(rect, stickyH)
      const s = stageFor(p, 3)
      stageRef.current = { progress: p, stage: s }
      setStage((prev) => (prev === s ? prev : s))
    }
    const onScroll = () => {
      if (!raf) raf = requestAnimationFrame(measure)
    }
    measure()
    window.addEventListener('scroll', onScroll, { passive: true })
    window.addEventListener('resize', onScroll)
    return () => {
      if (raf) cancelAnimationFrame(raf)
      window.removeEventListener('scroll', onScroll)
      window.removeEventListener('resize', onScroll)
    }
  }, [])

  return (
    <section className="showcase" id="experience" ref={outerRef}>
      <div className="sc-sticky" ref={stickyRef}>
        <div className="sc-glow" aria-hidden="true" />

        <PhoneCanvas stageRef={stageRef} reduced={reduced} narrow={narrow}>
          <div className="screen-stack">
            <div className={cx('sc-screen', { active: stage === 0 })}>
              <ExploreScreen />
            </div>
            <div className={cx('sc-screen', { active: stage === 1 })}>
              <ItineraryScreen />
            </div>
            <div className={cx('sc-screen', { active: stage === 2 })}>
              <ConnectScreen />
            </div>
            <div className="screen-glare" aria-hidden="true" />
          </div>
        </PhoneCanvas>

        {STAGES.map((s, i) => (
          <div
            key={s.id}
            className={cx('sc-caption', `sc-caption--${s.side}`, { active: stage === i })}
            aria-hidden={stage !== i}
          >
            <p className="sc-waypoint mono">
              Waypoint {s.waypoint} · {s.name}
            </p>
            <p className="sc-coords mono">{s.coords}</p>
            <h2 className="sc-title">{s.title}</h2>
            <p className="sc-body">{s.body}</p>
            <div className="sc-chips">
              {s.chips.map((chip) => (
                <span key={chip}>{chip}</span>
              ))}
            </div>
          </div>
        ))}

        <div className="sc-rail" aria-hidden="true">
          {STAGES.map((s, i) => (
            <span key={s.id} className={cx('sc-rail-stop', { active: stage === i, passed: stage > i })}>
              <i />
              <em className="mono">{s.waypoint}</em>
            </span>
          ))}
        </div>
      </div>
    </section>
  )
}
