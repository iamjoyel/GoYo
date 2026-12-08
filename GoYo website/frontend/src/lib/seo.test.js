import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'
import { APP_STORE_URL, PLAY_STORE_URL } from '../components/StoreBadges.jsx'

// What a search engine or a chat app reads before anyone opens the page.
// Each page's head is checked as written in its HTML file (the build copies
// heads unchanged), and every image it names must be a file the site serves.
const SITE = 'https://goyonders.com'
const PAGES = readdirSync('.').filter((file) => file.endsWith('.html'))
// The pages people share get the large photo card; the legal ones keep the
// small icon card, which suits a document.
const LARGE_CARD = ['index.html', 'how-it-works.html', 'faq.html', 'about.html']

it('finds all eight pages', () => {
  expect(PAGES).toHaveLength(8)
})

const read = (html) => readFileSync(html, 'utf8')
const meta = (src, attr, key) =>
  src.match(new RegExp(`<meta\\s+${attr}="${key}"\\s+content="([^"]*)"`))?.[1]
const canonical = (src) => src.match(/<link rel="canonical" href="([^"]+)"/)?.[1]
const served = (url) => url.startsWith(`${SITE}/`) && existsSync(`public/${url.slice(SITE.length + 1)}`)

describe.each(PAGES)('%s head', (html) => {
  const src = read(html)

  it('has a title, a description and a canonical on the site', () => {
    expect(src).toMatch(/<title>[^<]{10,}<\/title>/)
    expect(meta(src, 'name', 'description')?.length).toBeGreaterThan(50)
    expect(canonical(src)?.startsWith(`${SITE}/`)).toBe(true)
  })

  it('shares the same address it declares canonical', () => {
    expect(meta(src, 'property', 'og:url')).toBe(canonical(src))
  })

  it('names images the site actually serves', () => {
    const og = meta(src, 'property', 'og:image')
    const tw = meta(src, 'name', 'twitter:image')
    expect(served(og), og).toBe(true)
    expect(served(tw), tw).toBe(true)
  })

  it('gives a large card a large image, with its size and a description', () => {
    if (LARGE_CARD.includes(html)) expect(meta(src, 'name', 'twitter:card')).toBe('summary_large_image')
    if (meta(src, 'name', 'twitter:card') !== 'summary_large_image') return
    expect(Number(meta(src, 'property', 'og:image:width'))).toBeGreaterThanOrEqual(1200)
    expect(Number(meta(src, 'property', 'og:image:height'))).toBeGreaterThanOrEqual(630)
    expect(meta(src, 'property', 'og:image:alt')?.length).toBeGreaterThan(20)
  })

  it('never says GoYo is free on Android alone', () => {
    expect(src).not.toMatch(/Free on (Android|Google Play)\b/)
  })

  // Search results cut a description at about 155 characters, and the
  // platforms come last, so a description that names them stays inside that.
  it('keeps "Free on iPhone and Android" inside a search snippet', () => {
    const description = meta(src, 'name', 'description')
    if (description.includes('Free on iPhone and Android')) expect(description.length).toBeLessThanOrEqual(155)
  })
})

describe('index.html structured data', () => {
  const blocks = [...read('index.html').matchAll(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/g)].map((m) =>
    JSON.parse(m[1]),
  )
  const app = blocks.find((b) => b['@type'] === 'MobileApplication')

  it('describes the app as it is on the App Store and Google Play', () => {
    expect(app).toBeDefined()
    expect(app.operatingSystem).toBe('iOS, Android')
    expect(app.installUrl).toEqual([APP_STORE_URL, PLAY_STORE_URL])
    expect(app.downloadUrl).toEqual([APP_STORE_URL, PLAY_STORE_URL])
    expect(app.offers).toMatchObject({ '@type': 'Offer', price: '0' })
  })

  it('claims no rating or review it cannot show', () => {
    expect(app).not.toHaveProperty('aggregateRating')
    expect(app).not.toHaveProperty('review')
  })
})
