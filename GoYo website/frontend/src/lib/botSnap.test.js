import { describe, it, expect } from 'vitest'
import { edgeMargin, snapToEdge } from './botSnap.js'

// The bot is 104px wide (.cbot-fab in chatbot.css).
const W = 104

describe('edgeMargin', () => {
  // Mirrors the resting inset in CSS, right: clamp(12px, 2.6vw, 26px), so a
  // snapped bot lands exactly where an undragged one sits.
  it('replicates the CSS clamp', () => {
    expect(edgeMargin(375)).toBe(12)
    expect(edgeMargin(800)).toBeCloseTo(20.8, 1)
    expect(edgeMargin(1280)).toBe(26)
  })
})

describe('snapToEdge', () => {
  it('parks on the left when the bot sits left of centre', () => {
    expect(snapToEdge(40, W, 375)).toBe(12)
  })

  it('parks on the right when the bot sits right of centre', () => {
    expect(snapToEdge(250, W, 375)).toBe(375 - W - 12)
  })

  // The discriminating case: a bot whose LEFT EDGE is still left of centre but
  // whose CENTRE has crossed it. Edge-based logic would send this one left.
  it('decides on the centre of the bot, not its left edge', () => {
    const edgeLeftCentreRight = 160
    expect(edgeLeftCentreRight).toBeLessThan(375 / 2)
    expect(edgeLeftCentreRight + W / 2).toBeGreaterThan(375 / 2)
    expect(snapToEdge(edgeLeftCentreRight, W, 375)).toBe(375 - W - 12)
  })

  it('breaks an exact tie to the right, the resting default', () => {
    const centred = 375 / 2 - W / 2
    expect(snapToEdge(centred, W, 375)).toBe(375 - W - 12)
  })

  it('never returns a negative left when the bot is wider than the viewport', () => {
    expect(snapToEdge(0, 400, 320)).toBe(edgeMargin(320))
  })
})
