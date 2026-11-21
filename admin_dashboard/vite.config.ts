import { defineConfig } from 'vitest/config'
import { loadEnv } from 'vite'
import react from '@vitejs/plugin-react'
import { checkReleaseApiOrigin } from './src/releaseOrigin'

// https://vite.dev/config/
export default defineConfig(({ command, mode }) => {
  // A production bundle must name the live API: without VITE_API_ORIGIN it
  // would call http://localhost:8000 (see src/releaseOrigin.ts). loadEnv reads
  // .env files and the process environment the same way the build does. The
  // dev server and Vitest (command 'serve') keep the localhost default.
  if (command === 'build' && mode === 'production') {
    checkReleaseApiOrigin(loadEnv(mode, process.cwd(), 'VITE_').VITE_API_ORIGIN)
  }
  return {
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
  }
})
