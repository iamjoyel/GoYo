// Shared motion presets. Springs are critically damped (bounce 0) by default:
// nothing on this site is flicked, so nothing earns an overshoot.

export const EASE_OUT = [0.16, 1, 0.3, 1]

// Default UI spring: screens swapping, the menu unfolding.
export const SPRING = { type: 'spring', bounce: 0, duration: 0.5 }

// Larger bodies settle slower: the hero device, the boarding pass.
export const SPRING_SLOW = { type: 'spring', bounce: 0, duration: 0.9 }

// Scroll-linked motion is CSS scroll-driven animation (index.css), run by the
// compositor in step with the scroll. It was a spring per element fed by
// Motion's scroll tracking, which made the browser recompute layout every
// frame: the stutter measured on 2026-11-05.

// Entrance reveal, staggered by position so a group reads in order.
export const reveal = (index = 0) => ({ duration: 0.7, ease: EASE_OUT, delay: index * 0.07 })
