import cx from 'classnames'
import DeviceFrame, { Screen } from './DeviceFrame.jsx'

/**
 * A real app screen in a phone that moves with the page. As it scrolls in it
 * tilts up out of the page and grows to full size; centred, it stands
 * upright; leaving, it tips back and drifts ahead of the scroll.
 *
 * The motion is a CSS scroll-driven animation (`live-phone` in index.css), so
 * the compositor runs it in step with the scroll. It used to be JavaScript:
 * a spring per phone, fed by Motion's scroll tracking, which made the browser
 * recompute layout every frame and re-rasterise the screenshot as its scale
 * changed, the stutter and shimmer measured on 2026-11-05. Browsers without
 * scroll timelines, and reduced motion, show the phone still.
 *
 * Keep it out of `overflow: hidden` or `auto` wrappers (use `overflow: clip`):
 * those are scroll containers, and its timeline would measure the wrapper,
 * which never scrolls, so the phone would freeze at one tilt.
 *
 * `tilt` is the entry angle in degrees; `lift` the parallax travel in px.
 * Pass `children` (an in-phone demo) to play a flow instead of a still.
 */
export default function LivePhone({ screen, alt, sizes, priority, tilt = 10, lift = 24, className, children }) {
  return (
    <div className={cx('live-phone', className)}>
      <div className="live-phone-body" style={{ '--tilt': `${tilt}deg`, '--lift': `${lift}px` }}>
        <DeviceFrame>{children ?? <Screen name={screen} alt={alt} sizes={sizes} priority={priority} />}</DeviceFrame>
      </div>
    </div>
  )
}
