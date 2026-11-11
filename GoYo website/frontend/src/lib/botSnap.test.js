import { describe, it, expect } from 'vitest'
import { edgeMargin, sideFor, panelHeight, parkedInset, boxHeight, STACK_GAP, PANEL_MAX } from './botSnap.js'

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

// The bug these guard (2026-11-09): the open panel reused the inset worked out
// for the small launcher, so a bot dropped high or low pushed the panel's
// header or input off the screen.
const NAV = 88
const M = 20
const FAB_HEIGHT = 94 // .cbot-fab on a phone; 116 from 768px up
const open = (vh) => FAB_HEIGHT + STACK_GAP + panelHeight(vh, M, NAV, FAB_HEIGHT)

describe('panelHeight', () => {
  it('is full height when the window has room', () => {
    expect(panelHeight(900, M, NAV, FAB_HEIGHT)).toBe(PANEL_MAX)
  })

  it('shrinks to what is left between the nav and the bottom margin', () => {
    // A phone in landscape: 390 - 88 - 20 - 94 - 8
    expect(panelHeight(390, M, NAV, FAB_HEIGHT)).toBe(180)
    // The taller launcher on a laptop leaves less: 600 - 88 - 20 - 116 - 8
    expect(panelHeight(600, M, NAV, 116)).toBe(368)
  })

  it('never goes negative on a tiny window', () => {
    expect(panelHeight(150, M, NAV, FAB_HEIGHT)).toBe(0)
  })

  // A phone in landscape stacked would leave 180px, less than the header, chips
  // and input need, so there the panel sits beside the launcher instead.
  it('gives the launcher height back to the panel when it sits beside it', () => {
    expect(panelHeight(390, M, NAV, FAB_HEIGHT, true)).toBe(390 - NAV - M)
  })
})

describe('boxHeight', () => {
  it('is the launcher alone while closed', () => {
    expect(boxHeight(false, FAB_HEIGHT, 300)).toBe(FAB_HEIGHT)
    expect(boxHeight(false, FAB_HEIGHT, 300, true)).toBe(FAB_HEIGHT)
  })

  it('stacks the panel on the launcher, or takes the taller of the two beside it', () => {
    expect(boxHeight(true, FAB_HEIGHT, 300)).toBe(FAB_HEIGHT + STACK_GAP + 300)
    expect(boxHeight(true, FAB_HEIGHT, 300, true)).toBe(300)
    expect(boxHeight(true, FAB_HEIGHT, 40, true)).toBe(FAB_HEIGHT)
  })
})

describe('parkedInset', () => {
  it('keeps the dropped inset when the box fits', () => {
    expect(parkedInset('bottom', 120, FAB_HEIGHT, 800, M, NAV)).toBe(120)
    expect(parkedInset('top', 200, FAB_HEIGHT, 800, M, NAV)).toBe(200)
  })

  it('pulls a top-anchored bot up so the open panel keeps its input on screen', () => {
    const vh = 800
    const inset = parkedInset('top', 350, open(vh), vh, M, NAV)
    expect(inset + open(vh)).toBeLessThanOrEqual(vh - M)
    expect(inset).toBeGreaterThanOrEqual(NAV)
  })

  it('pulls a bottom-anchored bot down so the open header clears the nav', () => {
    const vh = 800
    const inset = parkedInset('bottom', 300, open(vh), vh, M, NAV)
    // the box's top edge, measured from the top of the window
    expect(vh - inset - open(vh)).toBeGreaterThanOrEqual(NAV)
    expect(inset).toBeGreaterThanOrEqual(M)
  })

  it('fits the open panel on a short landscape window from either anchor', () => {
    const vh = 390
    const box = boxHeight(true, FAB_HEIGHT, panelHeight(vh, M, NAV, FAB_HEIGHT, true), true)
    for (const side of ['top', 'bottom']) {
      const inset = parkedInset(side, 250, box, vh, M, NAV)
      const top = side === 'top' ? inset : vh - inset - box
      expect(top).toBeGreaterThanOrEqual(NAV)
      expect(top + box).toBeLessThanOrEqual(vh - M)
    }
  })

  it('brings a closed bot saved on a tall window back on screen after a rotation', () => {
    const inset = parkedInset('bottom', 600, FAB_HEIGHT, 390, M, NAV)
    expect(390 - inset - FAB_HEIGHT).toBeGreaterThanOrEqual(NAV)
  })

  it('never anchors closer to an edge than the nav or the margin allows', () => {
    expect(parkedInset('top', 10, FAB_HEIGHT, 800, M, NAV)).toBe(NAV)
    expect(parkedInset('bottom', 0, FAB_HEIGHT, 800, M, NAV)).toBe(M)
  })
})
