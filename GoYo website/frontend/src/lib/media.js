// Shared by the components and scripts/optimize-images.mjs, so the widths the
// pipeline writes are exactly the widths the markup asks for.

export const PHOTO_WIDTHS = {
  landscape: [800, 1400, 2400], // 3:2
  portrait: [480, 800, 1200], // 4:5, served below 768px
}

// Screens render at most ~300 CSS px wide; 1000 covers a 3x phone.
export const SCREEN_WIDTHS = [400, 700, 1000]

/** The widths to cut from a source `sourceWidth` px wide: each step at least
 *  10% narrower than the source, then the source itself (capped at the top
 *  step). Never enlarges, so no file holds interpolated pixels. */
export function widthsFor(sourceWidth, steps) {
  const top = Math.min(sourceWidth, steps[steps.length - 1])
  return [...steps.filter((w) => w < top * 0.9), top]
}

/** "base-800.avif 800w, base-1400.avif 1400w" for a <source srcset>. */
export function srcSet(base, widths, ext) {
  return widths.map((w) => `${base}-${w}.${ext} ${w}w`).join(', ')
}

/** URL-safe anchor id for a heading such as "5. Legal Bases (EEA/UK Users)". */
export function slugify(text) {
  const slug = text
    .toLowerCase()
    .replace(/^\s*\(?\d+[.)]\s*/, '')
    .replace(/[’']/g, '')
    .replace(/&/g, ' and ')
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
  return slug || 'section'
}

/** slugify() each text, suffixing repeats (-2, -3…) so anchors never collide. */
export function uniqueSlugs(texts) {
  const seen = new Map()
  return texts.map((text) => {
    const base = slugify(text)
    const n = (seen.get(base) ?? 0) + 1
    seen.set(base, n)
    return n === 1 ? base : `${base}-${n}`
  })
}
