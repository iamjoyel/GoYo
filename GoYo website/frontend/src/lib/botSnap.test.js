import { describe, it, expect } from 'vitest'
import { edgeMargin, sideFor } from './botSnap.js'

// Representative measured launcher width; sideFor works for any wrapper size.
const W = 104

describe('edgeMargin', () => {
  // Mirrors the resting inset in CSS, right: clamp(12px, 2.6vw, 26px), so a
  // parked bot lands exactly where an undragged one sits.
  it('replicates the CSS clamp', () => {
    expect(edgeMargin(375)).toBe(12)
    expect(edgeMargin(800)).toBeCloseTo(20.8, 1)
    expect(edgeMargin(1280)).toBe(26)
  })
})

describe('sideFor', () => {
  it('sends a bot left of centre to the left', () => {
    expect(sideFor(40, W, 375)).toBe('left')
  })

  it('sends a bot right of centre to the right', () => {
    expect(sideFor(250, W, 375)).toBe('right')
  })

  // The discriminating case: a bot whose LEFT EDGE is still left of centre but
  // whose CENTRE has crossed it. Edge-based logic would send this one left.
  it('decides on the centre of the bot, not its left edge', () => {
    const edgeLeftCentreRight = 160
    expect(edgeLeftCentreRight).toBeLessThan(375 / 2)
    expect(edgeLeftCentreRight + W / 2).toBeGreaterThan(375 / 2)
    expect(sideFor(edgeLeftCentreRight, W, 375)).toBe('right')
  })

  it('breaks an exact tie to the right, the resting default', () => {
    expect(sideFor(375 / 2 - W / 2, W, 375)).toBe('right')
  })

  it('is decided per viewport, so the same left flips side on a wider window', () => {
    expect(sideFor(300, W, 375)).toBe('right')
    expect(sideFor(300, W, 1280)).toBe('left')
  })
})
