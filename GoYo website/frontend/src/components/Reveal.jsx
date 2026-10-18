import { m } from 'motion/react'
import { reveal } from '../lib/motion.js'

/**
 * Fades content up into place the first time it scrolls into view, so a
 * section reads in order as it arrives (hierarchy, not decoration). Phones
 * travel half the distance, so a quick thumb scroll never outruns the text.
 * Under reduced motion MotionConfig drops the travel and only opacity moves.
 *
 * The distance is the --reveal-travel token, not a media-query read: pages
 * are prerendered, and neither the server nor the hydrating render (which has
 * to match it) knows the viewport, but CSS sizes the travel before any script
 * runs. Motion resolves the var() when the reveal starts.
 *
 * `fade={false}` keeps the travel but not the fade, for content that is on
 * screen at load: anything starting transparent is not yet "painted", and
 * would hold back the page's largest-paint time. `data-reveal` is what the
 * no-JS rule in index.css shows, since nothing else would ever end the reveal.
 */
export default function Reveal({ as = 'div', index = 0, fade = true, className, children, ...rest }) {
  const Tag = m[as]
  return (
    <Tag
      className={className}
      data-reveal=""
      initial={{ opacity: fade ? 0 : 1, y: 'var(--reveal-travel)' }}
      whileInView={{ opacity: 1, y: 0 }}
      viewport={{ once: true, amount: 0.25 }}
      transition={reveal(index)}
      {...rest}
    >
      {children}
    </Tag>
  )
}
