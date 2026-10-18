// Post-build step of `npm run build`: renders every page's React tree into its
// built HTML, so the first paint needs no JavaScript. Each entry then hydrates
// that markup instead of building the page from an empty root (src/lib/mount.js).
//
//   vite build && node scripts/prerender.mjs
//
// It lives here and not as a plugin in vite.config.js on purpose: `wrangler
// deploy` parses that file, and a plugin, node:url or import.meta.url there has
// silently broken every Cloudflare deploy before. This script only reads it.
//
// 1. The pages are the build's own inputs, and each page's entry is the module
//    script in its source HTML, so there is no second list to keep in step.
// 2. A small SSR build of those entries goes to dist-ssr/ (gitignored, deleted
//    afterwards). Each entry's default export is the exact tree it hydrates.
// 3. Each tree is rendered to a string and written into the empty #root of the
//    matching dist/*.html. Nothing else in the file changes.
import { readFile, rm, writeFile } from 'node:fs/promises'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { build, resolveConfig } from 'vite'
import { entryScript, injectMarkup } from './prerender-lib.mjs'

const root = fileURLToPath(new URL('..', import.meta.url))

// 'production' as `vite build` itself uses: resolveConfig would otherwise
// default NODE_ENV to development and the SSR build would follow it. An
// explicit NODE_ENV (a development build, to see hydration warnings) still wins.
const config = await resolveConfig({ root, logLevel: 'warn' }, 'build', 'production', 'production')
const outDir = path.resolve(config.root, config.build.outDir)
const ssrDir = path.resolve(config.root, 'dist-ssr')

const pages = await Promise.all(
  Object.entries(config.build.rollupOptions.input).map(async ([name, html]) => ({
    name,
    html: path.relative(config.root, path.resolve(config.root, html)),
    entry: entryScript(await readFile(path.resolve(config.root, html), 'utf8')),
  })),
)

try {
  await build({
    root,
    logLevel: 'warn',
    build: {
      ssr: true,
      outDir: ssrDir,
      emptyOutDir: true,
      copyPublicDir: false,
      // Same keys as the config's HTML inputs, so the merge replaces every one
      // of them with that page's entry script.
      rollupOptions: {
        input: Object.fromEntries(pages.map(({ name, entry }) => [name, path.join(config.root, entry)])),
      },
    },
  })

  // Imported only now: react-dom picks its development or production build
  // from NODE_ENV when first loaded, and it must match the React the SSR
  // bundle loads.
  const { renderToString } = await import('react-dom/server')

  for (const { name, html } of pages) {
    const { default: app } = await import(pathToFileURL(path.join(ssrDir, `${name}.js`)).href)
    if (app === undefined) throw new Error(`${html}: its entry has no default export to render`)
    const markup = renderToString(app)
    const file = path.join(outDir, html)
    await writeFile(file, injectMarkup(await readFile(file, 'utf8'), markup))
    console.log(`prerendered ${html} (${(markup.length / 1024).toFixed(1)} kB of markup)`)
  }
} finally {
  await rm(ssrDir, { recursive: true, force: true })
}
