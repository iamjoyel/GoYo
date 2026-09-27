import { Heart, X } from 'lucide-react'
import cx from 'classnames'
import { DemoStage, Layer, Touch } from './DemoParts.jsx'
import { box } from './geometry.js'
import useDemoLoop from './useDemoLoop.js'

// connect.png is 1080×2280. The card spans y 322–2056; the Discover toolbar
// floats over it (x 182–898, y 348–479) and the action buttons sit on its
// lower edge. Both stay put while the card moves, as they do in the app.
const W = 1080
const H = 2280
const CARD = 'inset(14.12% 0.19% 9.82% 0.19% round 6.3% 6.3% 0% 0% / 2.98% 2.98% 0% 0%)'
const TOOLBAR = 'inset(15.26% 16.85% 78.99% 16.85% round 999px)'
// Circle radii are a % of the stage diagonal / √2 (1784 px here).
const BUTTONS = [
  { x: 129, r: 69 },
  { x: 334, r: 86, role: 'pass' },
  { x: 540, r: 69 },
  { x: 744, r: 86, role: 'connect' },
  { x: 950, r: 69 },
]
const BUTTON_Y = 1913

const DRAG = { duration: 0.8, ease: [0.3, 0, 0.3, 1] }
const FLING = { duration: 0.35, ease: [0.5, 0, 1, 1] }

// One swipe: drag the card toward `side` (1 connect, -1 pass), fling it
// off, then bring the next card forward. Starts at `t` seconds.
function swipe(t, side) {
  const role = side > 0 ? 'connect' : 'pass'
  const drag = `${24 * side}%`
  return [
    ['.demo-touch--drag', { x: '0%', opacity: [0, 1], scale: [1.3, 1] }, { duration: 0.25, at: t }],
    ['.demo-card', { x: ['0%', drag], rotate: [0, 7 * side] }, { ...DRAG, at: t + 0.3 }],
    ['.demo-touch--drag', { x: ['0%', `${259 * side}%`] }, { ...DRAG, at: t + 0.3 }],
    [`.demo-tint--${role}`, { opacity: [0, 0.3] }, { ...DRAG, at: t + 0.3 }],
    [`.demo-stamp--${role}`, { opacity: [0, 1], scale: [0.6, 1] }, { ...DRAG, at: t + 0.3 }],
    [`.demo-btn--${role}`, { scale: [1, 1.14] }, { ...DRAG, at: t + 0.3 }],
    ['.demo-card', { x: `${118 * side}%`, rotate: 16 * side }, { ...FLING, at: t + 1.1 }],
    ['.demo-touch--drag', { opacity: 0 }, { duration: 0.15, at: t + 1.1 }],
    [`.demo-btn--${role}`, { scale: 1 }, { type: 'spring', bounce: 0, duration: 0.4, at: t + 1.45 }],
    // The next traveller steps forward from the deck.
    ['.demo-card', { x: '0%', rotate: 0, scale: 0.92, opacity: 0 }, { duration: 0.01, at: t + 1.5 }],
    [`.demo-tint--${role}, .demo-stamp--${role}`, { opacity: 0 }, { duration: 0.01, at: t + 1.5 }],
    ['.demo-card', { scale: 1, opacity: 1 }, { type: 'spring', bounce: 0, duration: 0.5, at: t + 1.55 }],
  ]
}

const SEQUENCE = [...swipe(1, 1), ...swipe(3.6, -1), ['.demo-clock', { opacity: 0 }, { duration: 0.01, at: 6.4 }]]

/** Connect: slide a traveller right to connect, left to pass. */
export default function ConnectDemo({ alt, playing, sizes }) {
  const scope = useDemoLoop(SEQUENCE, playing)
  return (
    <DemoStage w={W} h={H} scope={scope}>
      <Layer screen="connect" alt={alt} sizes={sizes} />
      <div className="demo-deck" style={box(2, 322, 1076, 1734, W, H)} aria-hidden="true">
        <span className="demo-next" />
      </div>
      <div className="demo-card">
        <Layer screen="connect" clip={CARD} sizes={sizes} />
        {/* The capture has the toolbar and buttons baked into the card; paint
            the photo's own backdrop over them here, so only the fixed copies
            above show while the card moves. */}
        <span className="demo-patch demo-patch--toolbar" style={box(176, 342, 728, 143, W, H)} aria-hidden="true" />
        <span className="demo-patch demo-patch--buttons" style={box(20, 1812, 1040, 204, W, H)} aria-hidden="true" />
        <span className="demo-tint demo-tint--connect" style={{ clipPath: CARD }} aria-hidden="true" />
        <span className="demo-tint demo-tint--pass" style={{ clipPath: CARD }} aria-hidden="true" />
        <span className="demo-stamp demo-stamp--connect" style={box(90, 560, 150, 150, W, H)} aria-hidden="true">
          <Heart />
        </span>
        <span className="demo-stamp demo-stamp--pass" style={box(840, 560, 150, 150, W, H)} aria-hidden="true">
          <X />
        </span>
      </div>
      <Layer screen="connect" clip={TOOLBAR} sizes={sizes} />
      {BUTTONS.map(({ x, r, role }) => (
        <Layer
          key={x}
          screen="connect"
          sizes={sizes}
          className={cx('demo-btn', role && `demo-btn--${role}`)}
          clip={`circle(${((r / 1784) * 100).toFixed(3)}% at ${((x / W) * 100).toFixed(3)}% ${((BUTTON_Y / H) * 100).toFixed(3)}%)`}
          style={{ transformOrigin: `${((x / W) * 100).toFixed(3)}% ${((BUTTON_Y / H) * 100).toFixed(3)}%` }}
        />
      ))}
      <Touch className="demo-touch--drag" style={box(490, 1050, 100, 100, W, H)} />
    </DemoStage>
  )
}
