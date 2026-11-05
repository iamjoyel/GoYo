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
      // Slower and calmer, as the owner asked (2026-11-05, on a laptop touchpad):
      // each wheel step or touchpad swipe travels 75% as far, and the page eases
      // to a stop over a longer glide. A touchpad already adds its own inertia,
      // so a gentler lerp keeps the two from stacking into a lurch.
      wheelMultiplier: 0.75,
      lerp: 0.08,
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
