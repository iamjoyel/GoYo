/** Scroll progress of a pinned section, 0 → 0.999.
 *  `stickyHeight` must be the MEASURED height of the pinned child, not
 *  window.innerHeight: the pinned box is sized in CSS viewport units, and on
 *  mobile those disagree with the visual viewport by the URL-bar height —
 *  which is what made the stages drift on phones. */
export function progressFor(rect, stickyHeight) {
  const total = rect.height - stickyHeight
  if (total <= 0) return 0
  return Math.min(0.999, Math.max(0, -rect.top / total))
}

export function stageFor(progress, count = 3) {
  return Math.min(count - 1, Math.floor(progress * count))
}
