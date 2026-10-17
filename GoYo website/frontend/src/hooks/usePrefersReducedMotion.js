import useMediaQuery from './useMediaQuery.js'

/**
 * Whether the visitor asks for less motion, safe to branch rendered output on.
 *
 * Pages are prerendered, so the server and the hydrating render that has to
 * match it both see `false`, and the live preference arrives on the next
 * render (useMediaQuery's server snapshot). Motion's own useReducedMotion
 * reads the live value during hydration instead, so a style it switches off
 * would differ from the server HTML: React warns in development, and in
 * production keeps the server's attribute, leaving a phone tilted for good.
 * Animations themselves still honour MotionConfig reducedMotion="user".
 */
export default function usePrefersReducedMotion() {
  return useMediaQuery('(prefers-reduced-motion: reduce)')
}
