import { useEffect } from 'react'
import Lenis from 'lenis'
import 'lenis/dist/lenis.css'

/**
 * Momentum smoothing for mouse wheels and trackpads. Touch keeps the
 * platform's own scrolling, which is already physically smooth and would
 * only fight an override; reduced motion keeps plain scrolling everywhere.
 * Nested scroll areas (the chat, the legal contents) still scroll themselves.
 */
export default function SmoothScroll() {
  useEffect(() => {
    const finePointer = window.matchMedia('(hover: hover) and (pointer: fine)').matches
    const reduced = window.matchMedia('(prefers-reduced-motion: reduce)').matches
    if (!finePointer || reduced) return
    const lenis = new Lenis({
      autoRaf: true,
      lerp: 0.1,
      smoothWheel: true,
      allowNestedScroll: true,
      // Anchor links glide too; Lenis honours html's scroll-padding-top, which
      // is what keeps a section clear of the floating nav.
      anchors: true,
    })
    return () => lenis.destroy()
  }, [])
  return null
}
