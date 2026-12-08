import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

// Multi-page site: the home page plus static, SEO-indexable content pages.
// Inputs are plain relative paths (resolved from the project root) so the
// config stays parseable by tools that read it — e.g. `wrangler deploy`.
// https://vite.dev/config/
export default defineConfig({
  plugins: [react()],
  server: {
    port: 5174,
    strictPort: true,
  },
  build: {
    rollupOptions: {
      input: {
        main: 'index.html',
        faq: 'faq.html',
        'how-it-works': 'how-it-works.html',
        about: 'about.html',
        privacy: 'privacy.html',
        terms: 'terms.html',
        // CREDITS.md rendered; the Terms link here for photo and data credits.
        credits: 'credits.html',
        // Play requires an account-deletion route reachable without the app;
        // this URL is what the Data safety form points at.
        'delete-account': 'delete-account.html',
      },
    },
  },
})
