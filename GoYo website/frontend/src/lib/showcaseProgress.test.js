import { describe, it, expect } from 'vitest'
import { progressFor, stageFor } from './showcaseProgress.js'

// Numbers are the real geometry of `.showcase` on a 375x812 viewport:
// a 3492px section pinning an 812px `.sc-sticky`, so the sticky travels 2680px.

describe('progressFor', () => {
  it('is 0 at the top of the pin', () => {
    expect(progressFor({ top: 0, height: 3492 }, 812)).toBe(0)
  })

  it('clamps to 0.999 at full travel', () => {
    expect(progressFor({ top: -2680, height: 3492 }, 812)).toBeCloseTo(0.999, 3)
  })

  // The shipped bug: `.sc-sticky` is sized in CSS viewport units but the old
  // code divided by `window.innerHeight`, which tracks the visual viewport.
  // They match on a laptop and diverge on a phone by the URL-bar chrome, so
  // progress saturated early and the last stage froze. 2368 is that wrong
  // denominator; at -2368 the real travel still has room left.
  it('does not saturate at the visual-viewport denominator', () => {
    const p = progressFor({ top: -2368, height: 3492 }, 812)
    expect(p).toBeLessThan(0.999)
    expect(p).toBeCloseTo(0.883, 2)
  })

  it('clamps to 0 before the section is pinned', () => {
    expect(progressFor({ top: 500, height: 3492 }, 812)).toBe(0)
  })

  it('is 0 when there is no travel, rather than dividing by zero', () => {
    expect(progressFor({ top: 0, height: 800 }, 812)).toBe(0)
  })
})

describe('stageFor', () => {
  it('maps progress onto a stage index, clamped to the last stage', () => {
    expect(stageFor(0)).toBe(0)
    expect(stageFor(0.34)).toBe(1)
    expect(stageFor(0.67)).toBe(2)
    expect(stageFor(0.999)).toBe(2)
  })
})
