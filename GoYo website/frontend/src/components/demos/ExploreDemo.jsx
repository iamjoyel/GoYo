import { CheckinOverlays, DemoStage, Layer, Touch } from './DemoParts.jsx'
import { box } from './geometry.js'
import { slideReset, slideSegments } from './slideSequence.js'
import useDemoLoop from './useDemoLoop.js'

// Both screenshots are 680×1449; the check-in sheet starts at y 282.
const W = 680
const H = 1449
const SHEET_TOP = 'inset(19.46% 0% 0% 0% round 5.9% 5.9% 0% 0% / 2.76% 2.76% 0% 0%)'
const ABOVE_SHEET = 'inset(0% 0% 80.54% 0%)'

// Tap a photo pin on the map (at 140, 757), and the place opens: shared by
// both loops below.
const OPEN = [
  ['.demo-touch--tap', { opacity: [0, 1], scale: [1.4, 1] }, { duration: 0.25, at: 1 }],
  ['.demo-ripple', { opacity: [0.7, 0], scale: [0.6, 2.4] }, { duration: 0.6, at: 1.2 }],
  ['.demo-touch--tap', { opacity: 0, scale: 0.9 }, { duration: 0.25, at: 1.45 }],
  // The place opens: the map dims and its sheet rises from the bottom edge.
  ['.demo-scrim', { opacity: [0, 1] }, { duration: 0.45, at: 1.5 }],
  ['.demo-dim', { opacity: [0, 1] }, { duration: 0.45, at: 1.5 }],
  ['.demo-sheet', { y: ['88%', '0%'] }, { type: 'spring', bounce: 0, duration: 0.7, at: 1.5 }],
]

const SEQUENCE = [
  ...OPEN,
  // A beat to take the place in, then slide to complete.
  ...slideSegments(3),
  // Close the sheet the way it came, and reset the slider out of sight.
  ['.demo-sheet', { y: '88%' }, { duration: 0.5, ease: [0.4, 0, 1, 1], at: 6.3 }],
  ['.demo-dim', { opacity: 0 }, { duration: 0.35, at: 6.4 }],
  ['.demo-scrim', { opacity: 0 }, { duration: 0.35, at: 6.4 }],
  ...slideReset(6.85),
  ['.demo-clock', { opacity: 0 }, { duration: 0.01, at: 7.6 }],
]

// The same opening without the check-in, for a story that gives checking in
// its own chapter: tap, the sheet rises, a beat to read it, and it closes.
const BROWSE = [
  ...OPEN,
  ['.demo-sheet', { y: '88%' }, { duration: 0.5, ease: [0.4, 0, 1, 1], at: 4.6 }],
  ['.demo-dim', { opacity: 0 }, { duration: 0.35, at: 4.7 }],
  ['.demo-scrim', { opacity: 0 }, { duration: 0.35, at: 4.7 }],
  ['.demo-clock', { opacity: 0 }, { duration: 0.01, at: 5.6 }],
]

/** Explore map: open a place from its pin, then (unless `browse`) slide to complete it. */
export default function ExploreDemo({ alt, playing, sizes, browse = false }) {
  const scope = useDemoLoop(browse ? BROWSE : SEQUENCE, playing)
  return (
    <DemoStage w={W} h={H} scope={scope}>
      <Layer screen="explore" alt={alt} sizes={sizes} />
      <span className="demo-scrim" aria-hidden="true" />
      <Layer screen="checkin" clip={ABOVE_SHEET} className="demo-dim" sizes={sizes} />
      <span className="demo-ripple" style={box(108, 725, 64, 64, W, H)} aria-hidden="true" />
      <Touch className="demo-touch--tap" style={box(108, 725, 64, 64, W, H)} />
      <div className="demo-sheet">
        <Layer screen="checkin" clip={SHEET_TOP} sizes={sizes} />
        <CheckinOverlays />
      </div>
    </DemoStage>
  )
}
