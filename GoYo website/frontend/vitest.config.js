import { defineConfig } from 'vitest/config'

// Separate from vite.config.js on purpose: `wrangler deploy` parses that file
// and must keep succeeding, so test-only config never goes in it.
export default defineConfig({
  test: { environment: 'node', include: ['src/**/*.test.js', 'scripts/**/*.test.mjs'] },
})
