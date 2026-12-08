import { readFileSync } from 'node:fs'
import { createElement } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'
import { describe, expect, it } from 'vitest'
import { MarkdownBlock, pageParts, parseInline, parseMarkdown, safeHref } from './markdown.js'

const html = (src) =>
  renderToStaticMarkup(
    createElement('div', null, parseMarkdown(src).map((block, i) => createElement(MarkdownBlock, { key: i, block }))),
  )

describe('parseMarkdown', () => {
  it('reads headings, paragraphs, lists and tables', () => {
    const blocks = parseMarkdown(
      [
        '# Credits',
        '',
        'One line',
        'and its next line.',
        '',
        '## Maps',
        '',
        '- first',
        '- second, which',
        '  runs on',
        '',
        '| Where | Who |',
        '|---|---|',
        '| Home | yelr |',
        '| About \\| top | Stuart Hay |',
      ].join('\r\n'),
    )
    expect(blocks).toEqual([
      { type: 'heading', level: 1, text: 'Credits' },
      { type: 'paragraph', text: 'One line and its next line.' },
      { type: 'heading', level: 2, text: 'Maps' },
      { type: 'list', items: ['first', 'second, which runs on'] },
      { type: 'table', header: ['Where', 'Who'], rows: [['Home', 'yelr'], ['About | top', 'Stuart Hay']] },
    ])
  })

  it('leaves out comments, which are notes for whoever edits the file', () => {
    expect(parseMarkdown('<!-- add a row\nper photo -->\nShown')).toEqual([{ type: 'paragraph', text: 'Shown' }])
  })

  it('reads table-looking lines with no separator row as a paragraph', () => {
    expect(parseMarkdown('| a | b |')).toEqual([{ type: 'paragraph', text: '| a | b |' }])
  })
})

describe('pageParts', () => {
  it('takes the # heading as the title and the text before the first ## as the lead', () => {
    const { title, lead, body } = pageParts(parseMarkdown('# Credits\n\nLead.\n\n## Maps\n\nBody.'), 'Fallback')
    expect(title).toBe('Credits')
    expect(lead).toEqual([{ type: 'paragraph', text: 'Lead.' }])
    expect(body).toEqual([
      { type: 'heading', level: 2, text: 'Maps' },
      { type: 'paragraph', text: 'Body.' },
    ])
  })

  it('falls back to a title, and puts everything in the body with no ## heading', () => {
    const { title, lead, body } = pageParts(parseMarkdown('Just text.'), 'Credits')
    expect(title).toBe('Credits')
    expect(lead).toEqual([])
    expect(body).toEqual([{ type: 'paragraph', text: 'Just text.' }])
  })
})

describe('links', () => {
  it('allows web and mail links only', () => {
    expect(safeHref('https://unsplash.com/license')).toBe('https://unsplash.com/license')
    expect(safeHref('mailto:support@goyonders.com')).toBe('mailto:support@goyonders.com')
    expect(safeHref('javascript:alert(1)')).toBeNull()
    expect(safeHref('JavaScript:alert(1)')).toBeNull()
    expect(safeHref('data:text/html,hi')).toBeNull()
    expect(safeHref('/terms')).toBeNull()
  })

  it('shows a link it does not allow as its text', () => {
    const out = html('[Click me](javascript:alert(1))')
    expect(out).not.toContain('<a')
    expect(out).toContain('Click me')
  })

  it('opens web links in a new tab, and mail links in place', () => {
    expect(html('[OSM](https://www.openstreetmap.org/copyright)')).toContain(
      '<a href="https://www.openstreetmap.org/copyright" target="_blank" rel="noreferrer">OSM</a>',
    )
    expect(html('[Email](mailto:support@goyonders.com)')).toContain('<a href="mailto:support@goyonders.com">Email</a>')
  })

  it('keeps brackets inside a link, as Commons file names have them', () => {
    expect(parseInline('[Commons](https://commons.wikimedia.org/wiki/File:Smoo_Cave_(2019).jpg).')).toEqual([
      { type: 'link', href: 'https://commons.wikimedia.org/wiki/File:Smoo_Cave_(2019).jpg', text: 'Commons' },
      { type: 'text', text: '.' },
    ])
  })

  it('reads bold, with a link inside it', () => {
    expect(parseInline('**Map data** by [OSM](https://osm.org)')).toEqual([
      { type: 'strong', children: [{ type: 'text', text: 'Map data' }] },
      { type: 'text', text: ' by ' },
      { type: 'link', href: 'https://osm.org', text: 'OSM' },
    ])
  })
})

describe('rendering', () => {
  it('shows markup in the file as text, never as HTML', () => {
    const out = html('<script>alert(1)</script> and <img src=x onerror=alert(1)>')
    expect(out).not.toContain('<script')
    expect(out).not.toContain('<img')
    expect(out).toContain('&lt;script&gt;')
  })

  it('draws a table with a header row', () => {
    const out = html('| Where | Who |\n|---|---|\n| Home | yelr |')
    expect(out).toContain('<th scope="col">Where</th>')
    expect(out).toContain('<td>yelr</td>')
  })
})

describe('CREDITS.md', () => {
  const blocks = parseMarkdown(readFileSync('CREDITS.md', 'utf8'))
  const titles = (level) => blocks.filter((b) => b.type === 'heading' && b.level === level).map((b) => b.text)
  const links = (tokens) =>
    tokens.flatMap((t) => (t.type === 'link' ? [t.href] : t.type === 'strong' ? links(t.children) : []))
  const texts = blocks.flatMap((b) =>
    b.type === 'table' ? [...b.header, ...b.rows.flat()] : b.type === 'list' ? b.items : b.text ? [b.text] : [],
  )

  it('has its title and the three kinds of credit', () => {
    expect(titles(1)).toEqual(['Credits'])
    expect(titles(2)).toEqual(expect.arrayContaining(['Spot photos', 'Website photos', 'Maps and data']))
  })

  it('names every website photographer', () => {
    for (const name of ['yelr', 'Peyman Shojaei', 'Stuart Hay', 'Liliana Lin']) {
      expect(texts.join('\n')).toContain(name)
    }
  })

  it('credits OpenStreetMap and Open-Meteo as their licences ask', () => {
    const all = texts.join('\n')
    expect(all).toContain('OpenStreetMap')
    expect(all).toContain('Open-Meteo.com')
    expect(all).toContain('CC BY 4.0')
  })

  it('has only links the page will show as links', () => {
    const hrefs = texts.flatMap((t) => links(parseInline(t)))
    expect(hrefs.length).toBeGreaterThan(0)
    for (const href of hrefs) expect(safeHref(href)).toBe(href)
  })
})
