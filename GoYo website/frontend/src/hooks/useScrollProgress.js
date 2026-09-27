import { useScroll, useSpring } from 'motion/react'
import { SCROLL_SPRING } from '../lib/motion.js'

/**
 * How far `target` has travelled through the viewport (or through `container`
 * along `axis`), 0 → 1, smoothed by SCROLL_SPRING. The default offset runs
 * from the moment its leading edge appears to the moment its trailing edge
 * leaves, so 0.5 is roughly "centred on screen".
 */
export default function useScrollProgress(target, { offset = ['start end', 'end start'], container, axis = 'y' } = {}) {
  const { scrollXProgress, scrollYProgress } = useScroll({ target, offset, container, axis })
  return useSpring(axis === 'x' ? scrollXProgress : scrollYProgress, SCROLL_SPRING)
}
