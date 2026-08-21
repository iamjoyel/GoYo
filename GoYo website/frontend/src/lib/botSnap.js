/** Resting inset of the bot, mirroring `right: clamp(12px, 2.6vw, 26px)` in
 *  chatbot.css. Kept in sync by hand so a snapped bot lands exactly where an
 *  undragged one sits, rather than at some second, slightly different gap. */
export function edgeMargin(viewportWidth) {
  return Math.min(26, Math.max(12, viewportWidth * 0.026))
}

/** Park the bot against whichever side its CENTRE is nearer, so it never
 *  strands mid-screen over content. An exact tie goes right, the resting side. */
export function snapToEdge(left, width, viewportWidth) {
  const margin = edgeMargin(viewportWidth)
  const centre = left + width / 2
  if (centre < viewportWidth / 2) return margin
  return Math.max(margin, viewportWidth - width - margin)
}
