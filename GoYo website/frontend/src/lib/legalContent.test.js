import { readFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'
import { LAST_UPDATED, privacyPolicy, termsOfService } from './legalContent.js'

// The app carries its own copy of these documents (flutter_app/lib/legal_pages.dart),
// and a traveller can read either. They must say the same thing, so at least
// their sections, in order, and their dates must match.
const dart = readFileSync('../../flutter_app/lib/legal_pages.dart', 'utf8')
const dartPart = (start, end) => dart.slice(dart.indexOf(start), end ? dart.indexOf(end) : undefined)
const dartSections = (part) => [...part.matchAll(/_Section\("([^"]+)"\)/g)].map((m) => m[1])
const sections = (doc) => doc.blocks.filter((b) => b.type === 'section').map((b) => b.text)
const text = (doc) =>
  doc.blocks.flatMap((b) => (b.type === 'bullets' ? b.items : [b.text])).join('\n')

describe('the website and the app say the same', () => {
  it('in the Terms of Service, section by section', () => {
    expect(sections(termsOfService)).toEqual(dartSections(dartPart('const _LegalContent _termsContent')))
  })

  it('in the Privacy Policy, section by section', () => {
    expect(sections(privacyPolicy)).toEqual(
      dartSections(dartPart('const _LegalContent _privacyContent', 'const _LegalContent _termsContent')),
    )
  })

  it('with the same last-updated date', () => {
    expect(dart).toContain(`const String _kLastUpdated = "${LAST_UPDATED}";`)
  })
})

describe('Terms of Service', () => {
  const terms = text(termsOfService)

  it('numbers its sections in order', () => {
    sections(termsOfService).forEach((title, i) => expect(title.startsWith(`${i + 1}. `), title).toBe(true))
  })

  it('links to the credits page', () => {
    const link = termsOfService.blocks.find((b) => b.type === 'link')
    expect(link).toEqual({ type: 'link', text: expect.stringContaining('credits'), href: 'https://goyonders.com/credits' })
  })

  it('covers the photo check, photo reports and share links', () => {
    expect(terms).toContain('checked automatically for sexually explicit content')
    expect(terms).toContain('copyright or legal issue')
    expect(terms).toContain('share a link to it')
  })
})
