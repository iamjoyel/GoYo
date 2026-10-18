// Pure helpers for scripts/prerender.mjs, kept apart so they can be tested
// without running a build.

const ENTRY = /<script type="module"[^>]*\ssrc="([^"]+)"[^>]*><\/script>/g
const EMPTY_ROOT = '<div id="root"></div>'

/**
 * The module entry a source page loads, e.g. '/src/main.jsx' for index.html.
 * The HTML pages are what vite.config.js lists, so reading each one's own
 * script tag is what ties a page to its entry; there is no second list.
 */
export function entryScript(html) {
  const found = [...html.matchAll(ENTRY)].map((m) => m[1])
  if (found.length !== 1) {
    throw new Error(`expected one module script in the page, found ${found.length}`)
  }
  return found[0]
}

/**
 * The built page with its markup inside #root. Only that one empty element
 * changes, so the <head> (meta, OG, canonical, JSON-LD, preloads) stays
 * exactly as `vite build` wrote it. Anything but exactly one empty root means
 * the template changed shape or the page was already prerendered, and writing
 * into it would nest or duplicate the page, so that stops the build instead.
 */
export function injectMarkup(template, markup) {
  const parts = template.split(EMPTY_ROOT)
  if (parts.length !== 2) {
    throw new Error(`expected exactly one empty ${EMPTY_ROOT}, found ${parts.length - 1}`)
  }
  // Joined rather than String.replace, which would expand `$&`-style patterns
  // in the markup.
  return `${parts[0]}<div id="root">${markup}</div>${parts[1]}`
}
