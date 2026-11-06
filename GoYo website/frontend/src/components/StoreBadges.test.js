import { readFileSync } from 'node:fs'
import { createElement } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'
import { describe, expect, it } from 'vitest'
import StoreBadges, { APP_STORE_URL, PLAY_STORE_URL, StoreLink } from './StoreBadges.jsx'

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

// The listing went live on 2026-11-06. Like the Play link, it has one copy.
describe('APP_STORE_URL', () => {
  it('is the listing, with no storefront in the path', () => {
    expect(APP_STORE_URL).toBe('https://apps.apple.com/app/id6825384223')
  })

  it('is the only App Store address in the source', () => {
    for (const file of [
      'src/components/Nav.jsx',
      'src/components/Footer.jsx',
      'src/pages/AboutPage.jsx',
      'src/pages/HowItWorksPage.jsx',
      'src/components/Download.jsx',
      'src/components/Hero.jsx',
      'src/components/InstallQr.jsx',
    ]) {
      expect(readFileSync(file, 'utf8'), file).not.toMatch(/apps\.apple\.com/)
    }
  })
})

describe('StoreBadges', () => {
  const html = renderToStaticMarkup(createElement(StoreBadges))

  it('links Apple’s badge to the App Store', () => {
    expect(html).toContain('href="https://apps.apple.com/app/id6825384223"')
    expect(html).toContain('alt="Download on the App Store"')
  })

  // Apple's marketing guidelines put its badge first in a lineup.
  it('puts the App Store badge before Google Play', () => {
    const apple = html.indexOf('alt="Download on the App Store"')
    expect(apple).toBeGreaterThan(-1)
    expect(apple).toBeLessThan(html.indexOf('alt="Get it on Google Play"'))
  })

  it('links Google’s badge to the listing', () => {
    expect(html).toContain(`href="${PLAY_STORE_URL.replace('&', '&amp;')}"`)
  })
})

describe('StoreLink', () => {
  // The prerender cannot know the phone, so "Get the app" starts at both badges.
  it('goes to the download section before it knows the device', () => {
    const html = renderToStaticMarkup(createElement(StoreLink, null, 'Get the app'))
    expect(html).toContain('href="/#download"')
    expect(html).not.toContain('target=')
  })
})

describe('the App Store badge', () => {
  it('is Apple’s file', () => {
    expect(readFileSync('public/badges/app-store.svg', 'utf8')).toContain('viewBox="0 0 119.66407 40"')
  })
})
