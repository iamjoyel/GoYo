import { Check } from 'lucide-react'
import cx from 'classnames'
import { DemoStage, Layer } from './DemoParts.jsx'
import { box } from './geometry.js'
import useDemoLoop from './useDemoLoop.js'

// itinerary.png is 680×1449. The route runs down x 53 from the start card
// (y 400) through stop badges at y 562, 824 and 1085.
const W = 680
const H = 1449
const MOVE = { duration: 1, ease: [0.45, 0, 0.25, 1] }
const POP = { type: 'spring', bounce: 0.3, duration: 0.45 }
// The traveller dot (22 px) moves in units of its own height; the teal route
// grows as a fraction of its 685 px length.
const STOPS = [
  { y: '736.4%', rail: 162 / 685 },
  { y: '1927.3%', rail: 424 / 685 },
  { y: '3113.6%', rail: 1 },
]
const CARDS = [
  [100, 490, 543, 172],
  [100, 752, 543, 170],
  [100, 1014, 543, 171],
]

const SEQUENCE = [
  ['.demo-dot', { opacity: [0, 1], scale: [0, 1] }, { ...POP, at: 0.6 }],
  ...STOPS.flatMap(({ y, rail }, i) => {
    const leave = 0.9 + i * 1.6
    return [
      ['.demo-dot', { y }, { ...MOVE, at: leave }],
      ['.demo-rail', { scaleY: rail }, { ...MOVE, at: leave }],
      [`.demo-stop--${i}`, { scale: [0, 1] }, { ...POP, at: leave + 1 }],
      [`.demo-ring--${i}`, { opacity: [0, 1, 0] }, { duration: 1, at: leave + 0.9 }],
    ]
  }),
  // The day is done.
  ['.demo-day', { scale: [0, 1] }, { ...POP, at: 5.6 }],
  // Fade it all back to the screenshot, then reset out of sight.
  ['.demo-dot, .demo-rail, .demo-stop, .demo-day', { opacity: 0 }, { duration: 0.4, at: 7 }],
  ['.demo-dot', { y: '0%', scale: 0 }, { duration: 0.01, at: 7.45 }],
  ['.demo-rail', { scaleY: 0, opacity: 1 }, { duration: 0.01, at: 7.45 }],
  ['.demo-stop, .demo-day', { scale: 0, opacity: 1 }, { duration: 0.01, at: 7.45 }],
  ['.demo-clock', { opacity: 0 }, { duration: 0.01, at: 7.8 }],
]

/** Itinerary: the day plays out, stop by stop, until it is complete. */
export default function ItineraryDemo({ alt, playing, sizes }) {
  const scope = useDemoLoop(SEQUENCE, playing)
  return (
    <DemoStage w={W} h={H} scope={scope}>
      <Layer screen="itinerary" alt={alt} sizes={sizes} />
      {CARDS.map(([x, y, w, h], i) => (
        <span key={i} className={cx('demo-ring', `demo-ring--${i}`)} style={box(x, y, w, h, W, H)} aria-hidden="true" />
      ))}
      <span className="demo-rail" style={box(51, 400, 4, 685, W, H)} aria-hidden="true" />
      {[562, 824, 1085].map((y, i) => (
        <span key={y} className={cx('demo-stop', `demo-stop--${i}`)} style={box(38, y - 15, 30, 30, W, H)} aria-hidden="true">
          <Check />
        </span>
      ))}
      <span className="demo-dot" style={box(42, 389, 22, 22, W, H)} aria-hidden="true" />
      <span className="demo-day" style={box(60, 204, 28, 28, W, H)} aria-hidden="true">
        <Check />
      </span>
    </DemoStage>
  )
}
