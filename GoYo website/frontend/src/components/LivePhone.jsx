import { useRef } from 'react'
import cx from 'classnames'
import { m, useTransform } from 'motion/react'
import usePrefersReducedMotion from '../hooks/usePrefersReducedMotion.js'
import DeviceFrame, { Screen } from './DeviceFrame.jsx'
import useScrollProgress from '../hooks/useScrollProgress.js'

/**
 * A real app screen in a phone that moves with the page. As it scrolls in it
 * tilts up out of the page and grows to full size; centred, it stands
 * upright; leaving, it tips back and drifts ahead of the scroll. The
 * screenshot pans against the scroll inside the glass, so the screen reads as
 * being scrolled. All of it is scroll progress through one spring, so it
 * follows the finger or wheel smoothly and reverses the instant scrolling
 * does. Reduced motion shows the phone still.
 *
 * `tilt` is the entry angle in degrees; `lift` the parallax travel in px.
 * Pass `children` (an in-phone demo) to play a flow instead of a still.
 */
export default function LivePhone({ screen, alt, sizes, priority, tilt = 18, lift = 60, className, children }) {
  const ref = useRef(null)
  const still = usePrefersReducedMotion()
  const progress = useScrollProgress(ref)
  const rotateX = useTransform(progress, [0, 0.4, 0.6, 1], [tilt, 0, 0, -6])
  const scale = useTransform(progress, [0, 0.4, 0.6, 1], [0.92, 1, 1, 0.97])
  const y = useTransform(progress, [0, 0.5, 1], [lift, 0, -lift * 0.6])
  const pan = useTransform(progress, [0.1, 0.9], ['3%', '-3%'])

  return (
    <div ref={ref} className={cx('live-phone', className)}>
      <m.div className="live-phone-body" style={still ? undefined : { rotateX, scale, y }}>
        <DeviceFrame>
          <m.div className={cx('screen-pan', { 'screen-pan--moving': !still })} style={still ? undefined : { y: pan }}>
            {children ?? <Screen name={screen} alt={alt} sizes={sizes} priority={priority} />}
          </m.div>
        </DeviceFrame>
      </m.div>
    </div>
  )
}
