import { useEffect, useRef } from 'react'
import { useAnimate, useInView, useReducedMotion } from 'motion/react'

/**
 * Plays a looping Motion sequence inside a demo's scope, only while the demo
 * is on screen and `playing` (a stacked, hidden screen passes false). It
 * pauses where it is when scrolled away and resumes from there. Under reduced
 * motion nothing is built: the demo stays a still screenshot, because every
 * overlay starts hidden in CSS.
 */
export default function useDemoLoop(sequence, playing = true) {
  const [scope, animate] = useAnimate()
  const inView = useInView(scope, { amount: 0.3 })
  const still = useReducedMotion()
  const controls = useRef(null)

  useEffect(() => {
    if (still) return
    const loop = animate(sequence, { repeat: Infinity })
    loop.pause()
    controls.current = loop
    return () => {
      loop.stop()
      controls.current = null
    }
  }, [animate, sequence, still])

  useEffect(() => {
    const loop = controls.current
    if (!loop) return
    if (inView && playing) loop.play()
    else loop.pause()
  }, [inView, playing, still])

  return scope
}
