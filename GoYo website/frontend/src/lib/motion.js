// Shared motion presets. Springs are critically damped (bounce 0) by default:
// nothing on this site is flicked, so nothing earns an overshoot.

export const EASE_OUT = [0.16, 1, 0.3, 1]

// Default UI spring: screens swapping, the menu unfolding.
export const SPRING = { type: 'spring', bounce: 0, duration: 0.5 }

// Larger bodies settle slower: the hero device, the boarding pass.
export const SPRING_SLOW = { type: 'spring', bounce: 0, duration: 0.9 }

// Scroll-linked motion follows scroll progress through this spring, so it
// glides after the wheel or finger instead of stepping with each scroll event.
// Overdamped: it settles without ever overshooting.
export const SCROLL_SPRING = { stiffness: 170, damping: 32, mass: 0.5, restDelta: 0.0005 }

// Entrance reveal, staggered by position so a group reads in order.
export const reveal = (index = 0) => ({ duration: 0.7, ease: EASE_OUT, delay: index * 0.07 })
