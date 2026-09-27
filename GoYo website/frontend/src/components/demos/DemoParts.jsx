import cx from 'classnames'
import { Check, Flag, Zap } from 'lucide-react'
import { Screen } from '../DeviceFrame.jsx'
import { SLIDE, box } from './geometry.js'

/*
 * Building blocks for the in-phone demos. A demo is a stack of layers cut
 * from the same real screenshot, sized to that screenshot's exact pixels, so
 * every overlay is positioned in the screenshot's own coordinates and lines
 * up with the control it animates.
 */

/** The stage: exactly the screenshot's aspect ratio, overlays positioned in it. */
export function DemoStage({ w, h, scope, className, children }) {
  return (
    <div ref={scope} className={cx('demo', className)} style={{ aspectRatio: `${w} / ${h}` }}>
      {children}
      {/* Invisible: something to hang a sequence's closing pause on. */}
      <span className="demo-clock" aria-hidden="true" />
    </div>
  )
}

/** One full-size copy of a screenshot, optionally clipped to part of it. */
export function Layer({ screen, alt = '', clip, className, style, sizes }) {
  return (
    <div className={cx('demo-layer', className)} style={{ clipPath: clip, ...style }} aria-hidden={alt ? undefined : true}>
      <Screen name={screen} alt={alt} sizes={sizes} />
    </div>
  )
}

/** A fingertip: where a tap or drag is happening. */
export function Touch({ className, style }) {
  return <span className={cx('demo-touch', className)} style={style} aria-hidden="true" />
}

/** The slider, fingertip and XP reward, in check-in screen coordinates. */
export function CheckinOverlays() {
  return (
    <>
      <div className="demo-slide" style={box(SLIDE.x, SLIDE.y, SLIDE.width, SLIDE.height, 680, 1449)} aria-hidden="true">
        <span className="demo-slide-fill" />
        <span className="demo-slide-thumb">
          <Flag className="demo-slide-flag" />
          <Check className="demo-slide-check" />
        </span>
      </div>
      {/* The fingertip starts on the thumb's centre (88.5, 1302.5). */}
      <Touch className="demo-touch--slide" style={box(56.5, 1270.5, 64, 64, 680, 1449)} />
      <span className="demo-glow" style={box(59, 362, 130, 51, 680, 1449)} aria-hidden="true" />
      <span className="demo-xp" style={box(380, 1180, 150, 56, 680, 1449)} aria-hidden="true">
        <Zap aria-hidden="true" />
        +15 XP
      </span>
    </>
  )
}
