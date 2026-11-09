import { defineConfig } from 'vitest/config'
import react from '@vitejs/plugin-react'

// https://vite.dev/config/
export default defineConfig({
  plugins: [react()],
  // Vitest reads its options from here rather than a second config file, so
  // the tests resolve modules exactly the way the build does -- a separate
  // vitest.config.ts is how the two drift. `defineConfig` comes from
  // vitest/config, which re-exports Vite's own and adds the `test` key.
  test: {
    environment: 'jsdom',
    setupFiles: ['./src/test/setup.ts'],
    // No `globals: true`. describe/it/expect are imported in every test file,
    // so tsconfig.app.json needs no extra ambient types and nothing from the
    // runner leaks into the app's own type space.
    globals: false,
    include: ['src/**/*.test.{ts,tsx}'],
    // Spies and mock state are reset between tests, so a mocked api call
    // cannot carry its return value or its call count into the next one.
    // Vitest kills a test at 5 s by default, BELOW the RTL wait below -- so
    // a slow test died with an opaque "Test timed out" instead of the
    // useful "unable to find element". This ceiling sits above it so the
    // informative error always wins, and high enough to survive a machine
    // running several builds at once.
    testTimeout: 30000,
    restoreMocks: true,
    clearMocks: true,
  },
})
