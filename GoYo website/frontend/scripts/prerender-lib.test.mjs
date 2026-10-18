import { readFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'
import { entryScript, injectMarkup } from './prerender-lib.mjs'

const page = (body) => `<!doctype html>
<html lang="en">
  <head>
    <link rel="canonical" href="https://goyonders.com/" />
    <script type="application/ld+json">{"name": "GoYo"}</script>
    <script type="module" crossorigin src="/assets/main-abc.js"></script>
  </head>
  <body>
    ${body}
  </body>
</html>`

describe('entryScript', () => {
  it('finds the module entry in each source page', () => {
    expect(entryScript(readFileSync('index.html', 'utf8'))).toBe('/src/main.jsx')
    expect(entryScript(readFileSync('faq.html', 'utf8'))).toBe('/src/entries/faq.jsx')
  })

  it('refuses a page with no entry or more than one', () => {
    expect(() => entryScript(page('<div id="root"></div>').replace(/<script type="module".*<\/script>/, ''))).toThrow(
      /one module script/,
    )
    const two = '<script type="module" src="/a.jsx"></script><script type="module" src="/b.jsx"></script>'
    expect(() => entryScript(two)).toThrow(/one module script/)
  })
})

describe('injectMarkup', () => {
  it('fills the empty root and leaves every other byte alone', () => {
    const before = page('<div id="root"></div>')
    const after = injectMarkup(before, '<main><h1>Plan it.</h1></main>')
    expect(after).toBe(before.replace('<div id="root"></div>', '<div id="root"><main><h1>Plan it.</h1></main></div>'))
    expect(after.slice(0, after.indexOf('<body>'))).toBe(before.slice(0, before.indexOf('<body>')))
  })

  it('keeps `$` sequences in the markup literal', () => {
    // String.replace would read these as substitution patterns.
    const after = injectMarkup(page('<div id="root"></div>'), "<p>$& $' $1</p>")
    expect(after).toContain("<div id=\"root\"><p>$& $' $1</p></div>")
  })

  it('refuses a template without exactly one empty root', () => {
    expect(() => injectMarkup(page('<div id="app"></div>'), '<p/>')).toThrow(/exactly one empty/)
    expect(() => injectMarkup(page('<div id="root"></div><div id="root"></div>'), '<p/>')).toThrow(/exactly one empty/)
    // Already prerendered: running twice must not nest or duplicate the page.
    expect(() => injectMarkup(page('<div id="root"><main></main></div>'), '<p/>')).toThrow(/exactly one empty/)
  })
})
