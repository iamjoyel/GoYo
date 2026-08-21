/** Resting inset of the bot, mirroring `right: clamp(12px, 2.6vw, 26px)` in
 *  chatbot.css. Kept in sync by hand so a parked bot lands exactly where an
 *  undragged one sits, rather than at a second, slightly different gap. */
export function edgeMargin(viewportWidth) {
  return Math.min(26, Math.max(12, viewportWidth * 0.026))
}

/** Which side a dropped bot belongs to, decided on its CENTRE so a box that is
 *  mostly past halfway goes with its bulk. An exact tie goes right, the resting
 *  side. The caller anchors to that edge rather than positioning by left, so
 *  the box grows inward and the chat panel can never leave the viewport. */
export function sideFor(left, width, viewportWidth) {
  return left + width / 2 < viewportWidth / 2 ? 'left' : 'right'
}
