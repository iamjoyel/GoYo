import { readFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'
import { PLAY_STORE_URL } from './StoreBadges.jsx'

// The owner's own share link for the listing (2026-10-18). Every install path
// on the site reads this one constant: the badges, the nav and footer links,
// the JSON-LD (seo.test.js) and, by hand, the QR code.
describe('PLAY_STORE_URL', () => {
  it('is the listing link the owner gave', () => {
    expect(PLAY_STORE_URL).toBe('https://play.google.com/store/apps/details?id=com.goyonders.goyo&pcampaignid=web_share')
  })

  it('is the only Google Play address in the source', () => {
    for (const file of ['src/components/Nav.jsx', 'src/components/Footer.jsx', 'src/pages/AboutPage.jsx', 'src/pages/HowItWorksPage.jsx']) {
      expect(readFileSync(file, 'utf8'), file).not.toMatch(/play\.google\.com/)
    }
  })
})
