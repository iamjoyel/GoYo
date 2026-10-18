import { useRef } from 'react'
import cx from 'classnames'
import { m, useTransform } from 'motion/react'
import usePrefersReducedMotion from '../hooks/usePrefersReducedMotion.js'
import useScrollProgress from '../hooks/useScrollProgress.js'

/**
 * A photo that drifts inside its own frame as the page scrolls past: it sits
 * slightly larger than the frame and slides against the scroll, and `zoom`
 * eases it back to full frame as it travels. Depth, not decoration; reduced
 * motion shows it still.
 */
export default function ParallaxMedia({ children, className, travel = 4, zoom = 1.14 }) {
  const ref = useRef(null)
  const still = usePrefersReducedMotion()
  const progress = useScrollProgress(ref)
  // The photo must always overhang the frame by at least its travel, or an
  // edge would slide into view: `cover` is the smallest scale that does.
  const cover = 1 + (2 * travel) / 100
  const y = useTransform(progress, [0, 1], [`-${travel}%`, `${travel}%`])
  const scale = useTransform(progress, [0, 1], [Math.max(zoom, cover), cover])
  return (
    <div ref={ref} className={cx('parallax', className)}>
      <m.div className="parallax-inner" style={still ? undefined : { y, scale }}>
        {children}
      </m.div>
    </div>
  )
}
