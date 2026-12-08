import { readdirSync, readFileSync } from 'node:fs'
import { renderToString } from 'react-dom/server'
import { describe, expect, it } from 'vitest'
import { entryScript } from '../../scripts/prerender-lib.mjs'

// Every page the build prerenders, found the way scripts/prerender.mjs finds
// them: each HTML page in the project root names its own entry.
const PAGES = readdirSync('.')
  .filter((file) => file.endsWith('.html'))
  .map((html) => [html, entryScript(readFileSync(html, 'utf8'))])

const render = async (entry) => {
  const { default: app } = await import(/* @vite-ignore */ `../..${entry}`)
  return renderToString(app)
}

describe('server render', () => {
  it('covers all eight pages', () => {
    expect(PAGES).toHaveLength(8)
  })

  it.each(PAGES)('%s renders without a browser', async (_html, entry) => {
    const html = await render(entry)
    expect(html).toContain('<main')
    expect(html).toContain('<h1')
    // Unscrolled on the server; an IntersectionObserver firms it up after hydration.
    expect(html).toContain('<header class="nav">')
  })

  it('paints the hero lines at their entrance pose, so hydration starts the rise from there', async () => {
    const html = await render('/src/main.jsx')
    expect(html.match(/transform:translateY\(105%\)/g)).toHaveLength(2)
  })

  it('renders reveals at a travel CSS sizes per width, marked for the no-JS fallback', async () => {
    // The hydrating render cannot know the viewport, so the distance is a
    // token (12px phones, 24px from 1024px) rather than a media-query read.
    const html = await render('/src/entries/faq.jsx')
    expect(html).toMatch(/<h1 data-reveal="" style="opacity:1;transform:translateY\(var\(--reveal-travel\)\)"/)
    expect(html).not.toMatch(/translateY\(\d+px\)/)
  })
})
