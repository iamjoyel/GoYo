import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'
import { fileURLToPath, URL } from 'node:url'

// Multi-page site: the home page plus static, SEO-indexable content pages.
// Each HTML entry ships its own <title>/meta and mounts a React page.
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
        main: fileURLToPath(new URL('./index.html', import.meta.url)),
        faq: fileURLToPath(new URL('./faq.html', import.meta.url)),
        'how-it-works': fileURLToPath(
          new URL('./how-it-works.html', import.meta.url)
        ),
        about: fileURLToPath(new URL('./about.html', import.meta.url)),
      },
    },
  },
})
