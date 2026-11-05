import cx from 'classnames'

/**
 * A photo that drifts inside its own frame as the page scrolls past: it sits
 * slightly larger than the frame and slides against the scroll, and `zoom`
 * eases it back to full frame as it travels. Depth, not decoration.
 *
 * A CSS scroll-driven animation (`parallax` in index.css) does the moving, on
 * the compositor, rather than a JavaScript spring per photo. Without scroll
 * timelines, or with reduced motion, the photo simply fills its frame.
 */
export default function ParallaxMedia({ children, className, travel = 4, zoom = 1.14 }) {
  // The photo must always overhang the frame by at least its travel, or an
  // edge would slide into view: `cover` is the smallest scale that does.
  const cover = 1 + (2 * travel) / 100
  return (
    <div className={cx('parallax', className)}>
      <div
        className="parallax-inner"
        style={{ '--travel': `${travel}%`, '--zoom': Math.max(zoom, cover), '--cover': cover }}
      >
        {children}
      </div>
    </div>
  )
}
