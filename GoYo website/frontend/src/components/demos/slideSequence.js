// The "slide to complete" timeline, shared by the check-in and Explore demos.

const SLIDE_EASE = [0.45, 0, 0.2, 1]
// The thumb travels from centre x 88.5 to 471 (the pill's end minus its
// radius): 382.5 px, in units of its own 100 px width.
const THUMB_TRAVEL = '382.5%'
// The fingertip (64 px) travels the same 382.5 px: that many of its widths.
const TOUCH_TRAVEL = '597.7%'
// The fill runs from under the thumb (10.4% of the pill) to the far end.
const FILL_START = 'inset(0% 89.6% 0% 0% round 999px)'
const FILL_END = 'inset(0% 0% 0% 0% round 999px)'

/** The slide gesture and its reward, starting at `t` seconds. */
export function slideSegments(t) {
  return [
    ['.demo-touch--slide', { opacity: [0, 1], scale: [1.3, 1] }, { duration: 0.25, at: t }],
    ['.demo-slide-thumb', { x: ['0%', THUMB_TRAVEL] }, { duration: 1.1, ease: SLIDE_EASE, at: t + 0.3 }],
    ['.demo-touch--slide', { x: ['0%', TOUCH_TRAVEL] }, { duration: 1.1, ease: SLIDE_EASE, at: t + 0.3 }],
    ['.demo-slide-fill', { clipPath: [FILL_START, FILL_END] }, { duration: 1.1, ease: SLIDE_EASE, at: t + 0.3 }],
    ['.demo-touch--slide', { opacity: 0 }, { duration: 0.2, at: t + 1.45 }],
    ['.demo-slide-flag', { opacity: 0, scale: 0.5 }, { duration: 0.2, at: t + 1.4 }],
    // A small bounce: this is the reward, not interaction feedback.
    ['.demo-slide-check', { opacity: [0, 1], scale: [0.4, 1] }, { type: 'spring', bounce: 0.35, duration: 0.5, at: t + 1.45 }],
    ['.demo-xp', { opacity: [0, 1, 1, 0], y: ['0%', '-90%', '-150%', '-190%'] }, { duration: 1.3, at: t + 1.5 }],
    ['.demo-glow', { opacity: [0, 1, 0], scale: [0.9, 1.2, 1.35] }, { duration: 1, at: t + 1.6 }],
  ]
}

/** Puts the slider back where the screenshot has it, near-instantly. (A
 *  zero duration would lose the hold before it, and the values would glide
 *  back across the whole gap instead.) */
export function slideReset(t) {
  const now = { duration: 0.01, at: t }
  return [
    ['.demo-slide-thumb', { x: '0%' }, now],
    ['.demo-touch--slide', { x: '0%', opacity: 0 }, now],
    ['.demo-slide-fill', { clipPath: FILL_START }, now],
    ['.demo-slide-flag', { opacity: 1, scale: 1 }, now],
    ['.demo-slide-check', { opacity: 0 }, now],
  ]
}
