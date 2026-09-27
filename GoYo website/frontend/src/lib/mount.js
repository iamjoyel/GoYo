import { createRoot, hydrateRoot } from 'react-dom/client'

/**
 * Starts a page, and hands its tree to the build-time prerender.
 *
 * `npm run build` renders every page into its HTML (scripts/prerender.mjs),
 * so a built page arrives with its markup and paints before any JavaScript
 * runs; here it only needs hydrating. The dev server serves the bare template,
 * and a build whose prerender step never ran ships one too, so an empty root
 * renders from scratch instead of failing to hydrate.
 *
 * Each entry exports what this returns, and the prerender renders exactly
 * that, so the server and the client can never be handed different trees.
 */
export function mount(app) {
  if (typeof document === 'undefined') return app
  const container = document.getElementById('root')
  if (container.firstElementChild) hydrateRoot(container, app)
  else createRoot(container).render(app)
  return app
}
