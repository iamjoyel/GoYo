import { m } from 'motion/react'
import useMediaQuery from '../hooks/useMediaQuery.js'
import { reveal } from '../lib/motion.js'

/**
 * Fades content up into place the first time it scrolls into view, so a
 * section reads in order as it arrives (hierarchy, not decoration). Phones
 * travel half the distance, so a quick thumb scroll never outruns the text.
 * Under reduced motion MotionConfig drops the travel and only opacity moves.
 *
 * `fade={false}` keeps the travel but not the fade, for content that is on
 * screen at load: anything starting transparent is not yet "painted", and
 * would hold back the page's largest-paint time.
 */
export default function Reveal({ as = 'div', index = 0, fade = true, className, children, ...rest }) {
  const wide = useMediaQuery('(min-width: 1024px)')
  const Tag = m[as]
  return (
    <Tag
      className={className}
      initial={{ opacity: fade ? 0 : 1, y: wide ? 24 : 12 }}
      whileInView={{ opacity: 1, y: 0 }}
      viewport={{ once: true, amount: 0.25 }}
      transition={reveal(index)}
      {...rest}
    >
      {children}
    </Tag>
  )
}
