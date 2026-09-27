import { useEffect, useRef, useState } from 'react'
import cx from 'classnames'
import { m, useInView, useMotionTemplate, useScroll, useTransform } from 'motion/react'
import DeviceFrame, { Screen } from './DeviceFrame.jsx'
import Reveal from './Reveal.jsx'
import { SPRING } from '../lib/motion.js'

// Where the route "is": 60% down the viewport. The route fill's leading edge
// and each stop's fill both key off this line, so a stop lights as the line
// reaches it.
const ROUTE_EDGE = 0.6

// Desktop: the pinned phone swaps screens as chapters pass. The next screen
// rises into the frame while the last one settles back, so the swap reads as
// a state change inside one device rather than a slideshow.
const SCREEN_VARIANTS = {
  on: { opacity: 1, y: '0%', scale: 1 },
  next: { opacity: 0, y: '8%', scale: 1 },
  past: { opacity: 0, y: '-4%', scale: 0.96 },
}

function Chapter({ chapter, index, onCurrent, Heading }) {
  const ref = useRef(null)
  const stopRef = useRef(null)
  // A thin band through the middle of the viewport, so exactly one chapter
  // is "current" at a time (drives the pinned phone on desktop).
  const current = useInView(ref, { margin: '-45% 0px -45% 0px' })
  // The stop is reached once it sits above the route edge. The observed area
  // runs far above the viewport, so a stop scrolled past stays lit instead
  // of refilling each time it comes back into view from above.
  const reached = useInView(stopRef, { margin: `100000px 0px -${(1 - ROUTE_EDGE) * 100}% 0px` })
  useEffect(() => {
    if (current) onCurrent(index)
  }, [current, index, onCurrent])

  return (
    <li ref={ref} className="story-ch">
      <div className="story-ch-device">
        <DeviceFrame>
          <Screen name={chapter.screen} alt={chapter.alt} />
        </DeviceFrame>
      </div>
      <Reveal className="story-ch-text">
        <span ref={stopRef} className={cx('story-stop', { 'is-reached': reached })} aria-hidden="true" />
        <Heading className="story-title">{chapter.title}</Heading>
        <p className="story-body">{chapter.body}</p>
      </Reveal>
    </li>
  )
}

/**
 * A scroll-told sequence of app screens.
 * Phones: chapters stack, each with its own screen, and a dashed route in the
 * gutter draws itself as you travel down it (the Play feature graphic's
 * motif), lighting a stop at each chapter.
 * ≥1024px: one phone pins beside the chapters and follows along.
 */
export default function StoryScroll({ id, className, chapters, headingLevel = 2 }) {
  const Heading = `h${headingLevel}`
  const trackRef = useRef(null)
  const [active, setActive] = useState(0)
  const { scrollYProgress } = useScroll({
    target: trackRef,
    offset: [`start ${ROUTE_EDGE}`, `end ${ROUTE_EDGE}`],
  })
  // Reveal the dashed line with a clip rather than scaling it, so the dashes
  // keep their length while the route draws.
  const hidden = useTransform(scrollYProgress, [0, 1], [100, 0])
  const clipPath = useMotionTemplate`inset(0 0 ${hidden}% 0)`

  return (
    <section id={id} className={cx('story', className)}>
      <div className="wrap story-inner">
        <div className="story-stage">
          <DeviceFrame>
            {chapters.map((chapter, i) => (
              <m.div
                key={chapter.id}
                className="story-screen"
                aria-hidden={i !== active}
                initial={false}
                animate={i === active ? 'on' : i < active ? 'past' : 'next'}
                variants={SCREEN_VARIANTS}
                transition={SPRING}
              >
                <Screen name={chapter.screen} alt={chapter.alt} sizes="300px" />
              </m.div>
            ))}
          </DeviceFrame>
        </div>

        <div className="story-track" ref={trackRef}>
          <div className="story-route" aria-hidden="true">
            <m.span className="story-route-fill" style={{ clipPath }} />
          </div>
          <ol className="story-list">
            {chapters.map((chapter, i) => (
              <Chapter key={chapter.id} chapter={chapter} index={i} onCurrent={setActive} Heading={Heading} />
            ))}
          </ol>
        </div>
      </div>
    </section>
  )
}
