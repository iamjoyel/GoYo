import { defineConfig } from 'vitest/config'
import react from '@vitejs/plugin-react'

// Separate from vite.config.js on purpose: `wrangler deploy` parses that file
// and must keep succeeding, so test-only config never goes in it.
export default defineConfig({
  // Match the site's automatic JSX runtime, including server-rendered components.
  plugins: [react()],
  test: { environment: 'node', include: ['src/**/*.test.js', 'scripts/**/*.test.mjs', 'worker/**/*.test.js'] },
})
