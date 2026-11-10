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

// Sizes from chatbot.css, kept in sync by hand: the gap between the launcher and
// the panel (.cbot) and the panel's tallest size. The launcher's own height
// changes with the breakpoint, so the caller measures it.
export const STACK_GAP = 8
export const PANEL_MAX = 480

/** How tall the open panel may be: whatever is left between the nav capsule
 *  (which draws above the bot) and the bottom margin once the launcher has
 *  its room, up to the panel's full height. In a short window the panel sits
 *  beside the launcher (chatbot.css), so the launcher takes no height from it. */
export function panelHeight(viewportHeight, margin, navClearance, fabHeight, beside = false) {
  const launcher = beside ? 0 : fabHeight + STACK_GAP
  return Math.max(0, Math.min(PANEL_MAX, viewportHeight - navClearance - margin - launcher))
}

/** The height of the whole bot: the launcher alone when closed; open, the
 *  panel stacked on it, or beside it in a short window. */
export function boxHeight(open, fabHeight, panel, beside = false) {
  if (!open) return fabHeight
  return beside ? Math.max(fabHeight, panel) : fabHeight + STACK_GAP + panel
}

/** The inset a parked bot is drawn at. The saved inset is the user's choice
 *  and is never rewritten; this only pulls the box back in when, at the
 *  current size (open or closed, in this viewport), its far edge would leave
 *  the screen or slide under the nav. Anchored top, the near edge is the nav
 *  and the far edge the bottom margin; anchored bottom, the other way round. */
export function parkedInset(vSide, vInset, boxHeight, viewportHeight, margin, navClearance) {
  const nearMin = vSide === 'top' ? navClearance : margin
  const farMin = vSide === 'top' ? margin : navClearance
  const maxInset = Math.max(nearMin, viewportHeight - farMin - boxHeight)
  return Math.min(Math.max(vInset, nearMin), maxInset)
}
