import { defineConfig } from 'vitest/config'

// Separate from vite.config.js on purpose: `wrangler deploy` parses that file
// and must keep succeeding, so test-only config never goes in it.
export default defineConfig({
  // JSX: Vite 8 compiles it with oxc, whose automatic runtime is the site's own, so tests
  // can render pages with no option here. (An `esbuild: { jsx: 'automatic' }` entry used
  // to say so, and Vitest 5 now warns that oxc ignores it.)
  test: { environment: 'node', include: ['src/**/*.test.js', 'scripts/**/*.test.mjs'] },
})
