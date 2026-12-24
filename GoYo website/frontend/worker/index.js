// The site is static assets, apart from four paths: a shared spot's page
// (/p/<token>), the page for a link to a trip (/t/<token>) and the two files
// that let Android and iOS open those links in GoYo. The backend renders and
// owns all four; this Worker passes them
// through unchanged, status, body and headers, so the page keeps its own
// CSP and cache headers. wrangler.jsonc's `run_worker_first` sends only these
// paths here: every other request is served from ./dist exactly as before.
//
// Only GET and HEAD, and no cookies or credentials: the API needs none of
// them for these routes, and the site's own cookies are not the API's business.

export const API_ORIGIN = 'https://api.goyonders.com'

// Any single segment: the backend checks the token and answers a truncated or
// mistyped one with its own branded 404 page, store buttons and all.
const SHARE_PAGE = /^\/[pt]\/[^/]+$/
const WELL_KNOWN = new Set([
  '/.well-known/assetlinks.json',
  '/.well-known/apple-app-site-association',
])
const FORWARDED_HEADERS = ['user-agent', 'accept', 'accept-language']

export default {
  async fetch(request) {
    const url = new URL(request.url)
    if (!SHARE_PAGE.test(url.pathname) && !WELL_KNOWN.has(url.pathname)) {
      return new Response('Not found', { status: 404 })
    }
    if (request.method !== 'GET' && request.method !== 'HEAD') {
      return new Response('Method not allowed', { status: 405, headers: { allow: 'GET, HEAD' } })
    }
    const headers = new Headers()
    for (const name of FORWARDED_HEADERS) {
      const value = request.headers.get(name)
      if (value) headers.set(name, value)
    }
    const upstream = await fetch(`${API_ORIGIN}${url.pathname}${url.search}`, {
      method: request.method,
      headers,
      redirect: 'manual',
    })
    return new Response(upstream.body, upstream)
  },
}
