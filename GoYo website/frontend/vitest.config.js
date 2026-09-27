import { defineConfig } from 'vitest/config'

// Separate from vite.config.js on purpose: `wrangler deploy` parses that file
// and must keep succeeding, so test-only config never goes in it.
export default defineConfig({
  // The site's own JSX runtime (the react plugin's), so tests can render pages.
  esbuild: { jsx: 'automatic' },
  test: { environment: 'node', include: ['src/**/*.test.js', 'scripts/**/*.test.mjs'] },
})
