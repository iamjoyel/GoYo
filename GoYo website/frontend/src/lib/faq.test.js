import { readFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'
import { FAQS, FAQ_GROUPS, faqsById, groupFaqs } from './faq.js'

// Search engines read the FAQPage JSON-LD in faq.html; people read FaqPage.
// They must never tell two different stories.
const faqHtml = readFileSync(new URL('../../faq.html', import.meta.url), 'utf8')
const jsonLd = JSON.parse(faqHtml.match(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/)[1])
const plain = (s) => s.replace(/[’‘]/g, "'")

describe('groupFaqs', () => {
  const grouped = groupFaqs(FAQS, FAQ_GROUPS)

  it('keeps the groups in the order given', () => {
    expect(grouped.map((g) => g.group)).toEqual(FAQ_GROUPS)
  })

  it('places every question exactly once', () => {
    const placed = grouped.flatMap((g) => g.items.map((f) => f.q))
    expect(placed).toHaveLength(FAQS.length)
    expect(new Set(placed)).toEqual(new Set(FAQS.map((f) => f.q)))
  })

  it('keeps each group in page order', () => {
    for (const { items } of grouped) {
      const positions = items.map((f) => FAQS.indexOf(f))
      expect(positions).toEqual([...positions].sort((a, b) => a - b))
    }
  })

  it('refuses a question whose group is not listed', () => {
    expect(() => groupFaqs([{ q: 'Stray?', a: '', group: 'Nowhere' }], FAQ_GROUPS)).toThrow(/Nowhere/)
  })
})

describe('faqsById', () => {
  it('gives every question its own id', () => {
    const ids = FAQS.map((f) => f.id)
    expect(ids.every(Boolean)).toBe(true)
    expect(new Set(ids).size).toBe(ids.length)
  })

  it('returns the questions asked for, in the order asked', () => {
    expect(faqsById(['offline', 'free']).map((f) => f.id)).toEqual(['offline', 'free'])
  })

  it('refuses an id that does not exist', () => {
    expect(() => faqsById(['nope'])).toThrow(/nope/)
  })
})

describe('what works without signal', () => {
  // The offline-area download and offline route-finding left the app in
  // fd0b158 (1.0.0+34). What still works is the tile and place cache, saved
  // trips, queued check-ins and Bluetooth Nearby Chat.
  it('never offers the offline-area download the app removed', () => {
    for (const { q, a } of FAQS) expect(a, q).not.toMatch(/download an area|offline (maps|mode)/i)
  })

  it('says route-finding needs a connection', () => {
    expect(faqsById(['offline'])[0].a).toMatch(/route-finding need a connection/)
  })
})

describe('iPhone', () => {
  // GoYo has been on the App Store since 2026-11-06, so no answer may still
  // say the iPhone version is coming.
  const platforms = faqsById(['platforms'])[0].a

  it('says yes', () => {
    expect(platforms).toMatch(/^Yes\./)
  })

  it('names both stores and what each runs on', () => {
    expect(platforms).toMatch(/App Store for iPhone and iPad/)
    expect(platforms).toMatch(/Google Play for Android/)
  })

  it('never says the iPhone version is still to come', () => {
    for (const { q, a } of FAQS) expect(a, q).not.toMatch(/on its way|not yet|isn['’]t on the App Store/i)
  })
})

describe('faq.html structured data', () => {
  it('only claims questions the page shows, with the same answers', () => {
    const byQuestion = new Map(FAQS.map((f) => [plain(f.q), plain(f.a)]))
    for (const entry of jsonLd.mainEntity) {
      expect(byQuestion.has(plain(entry.name)), entry.name).toBe(true)
      expect(byQuestion.get(plain(entry.name))).toBe(plain(entry.acceptedAnswer.text))
    }
  })

  it('covers every question the page shows', () => {
    expect(jsonLd.mainEntity.map((e) => plain(e.name))).toEqual(FAQS.map((f) => plain(f.q)))
  })
})
