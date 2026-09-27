// Positions for demo overlays, in the pixel coordinates of the screenshot
// they sit on, so each one lines up with the control it animates.

const pct = (v, total) => `${(v / total) * 100}%`

/** Places a box at pixel coordinates of a `w`×`h` screenshot. */
export function box(x, y, width, height, w, h) {
  return { left: pct(x, w), top: pct(y, h), width: pct(width, w), height: pct(height, h) }
}

/*
 * "Slide to complete" on the check-in screen (680×1449). The pill runs
 * x 38–522, y 1252–1354; its thumb is centred at (88.5, 1302.5). The overlay
 * thumb sits exactly on the real one, so at rest the screenshot shows through
 * unchanged.
 */
export const SLIDE = { x: 38, y: 1252, width: 484, height: 102 }
