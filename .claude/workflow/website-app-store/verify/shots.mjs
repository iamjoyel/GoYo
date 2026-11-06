// End-to-end checks and screenshots for the App Store change, against the
// built site served by `vite preview`.  node shots.mjs <outDir> [base]
import { mkdirSync } from 'node:fs'
import { createRequire } from 'node:module'
import path from 'node:path'
import jsQR from 'jsqr'
import puppeteer from 'puppeteer-core'

const OUT = process.argv[2]
const BASE = process.argv[3] ?? 'http://localhost:4173'
const FRONTEND = 'O:/GoYo App/.claude/worktrees/pensive-pasteur-9a4fed/GoYo website/frontend'
const sharp = createRequire(path.join(FRONTEND, 'package.json'))('sharp')
const CHROME = 'C:/Program Files/Google/Chrome/Application/chrome.exe'
const APP = 'https://apps.apple.com/app/id6825384223'
const PLAY = 'https://play.google.com/store/apps/details?id=com.goyonders.goyo&pcampaignid=web_share'
const UA = {
  iphone:
    'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1',
  android:
    'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Mobile Safari/537.36',
  mac: 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15',
}
const PHONE = { width: 390, height: 844, deviceScaleFactor: 2, isMobile: true, hasTouch: true }
const DESKTOP = { width: 1440, height: 900, deviceScaleFactor: 1 }

mkdirSync(OUT, { recursive: true })
const results = []
const check = (name, ok, detail = '') => {
  results.push(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail ? `  (${detail})` : ''}`)
}
const pause = (ms) => new Promise((r) => setTimeout(r, ms))

const browser = await puppeteer.launch({ executablePath: CHROME, headless: true, args: ['--hide-scrollbars'] })

async function open(url, { viewport, ua, touchPoints } = {}) {
  const page = await browser.newPage()
  const errors = []
  page.on('console', (m) => {
    if (m.type() === 'error') errors.push(m.text())
  })
  page.on('pageerror', (e) => errors.push(String(e)))
  if (ua) await page.setUserAgent(ua)
  if (touchPoints !== undefined) {
    await page.evaluateOnNewDocument((n) => {
      Object.defineProperty(Navigator.prototype, 'maxTouchPoints', { get: () => n })
    }, touchPoints)
  }
  await page.setViewport(viewport ?? DESKTOP)
  // Record each click after React has had it, and stop it leaving the page.
  await page.evaluateOnNewDocument(() => {
    window.addEventListener('click', (e) => {
      const a = e.target.closest?.('a')
      window.__lastClick = { prevented: e.defaultPrevented, href: a?.href, target: a?.target }
      if (a && /^https?:/.test(a.getAttribute('href') ?? '')) e.preventDefault()
    })
  })
  await page.goto(BASE + url, { waitUntil: 'networkidle0' })
  await pause(1200)
  return { page, errors }
}

async function scrollTo(page, selector, block = 'start') {
  await page.evaluate(
    (s, b) => document.querySelector(s).scrollIntoView({ block: b, behavior: 'instant' }),
    selector,
    block,
  )
  await pause(1200)
}

// No ancestor of the App Store badge may rotate, skew or scale it.
const badgeUntransformed = (page, selector) =>
  page.evaluate((s) => {
    const bad = []
    for (const badge of document.querySelectorAll(s)) {
      for (let n = badge; n && n !== document.body; n = n.parentElement) {
        const cs = getComputedStyle(n)
        if (cs.rotate !== 'none' || cs.scale !== 'none') bad.push(`${n.className}: rotate ${cs.rotate} scale ${cs.scale}`)
        const t = cs.transform
        if (t === 'none') continue
        const v = t.match(/\(([^)]+)\)/)[1].split(',').map(Number)
        const flat = t.startsWith('matrix(') ? [v[0], v[1], v[2], v[3]] : [v[0], v[1], v[4], v[5]]
        const ok = Math.abs(flat[0] - 1) < 1e-3 && Math.abs(flat[1]) < 1e-3 && Math.abs(flat[2]) < 1e-3 && Math.abs(flat[3] - 1) < 1e-3
        const ok3d = t.startsWith('matrix(') || (Math.abs(v[2]) < 1e-3 && Math.abs(v[6]) < 1e-3 && Math.abs(v[8]) < 1e-3 && Math.abs(v[9]) < 1e-3)
        if (!ok || !ok3d) bad.push(`${n.className}: ${t}`)
      }
    }
    return bad
  }, selector)

const imagesLoaded = (page, selector) =>
  page.evaluate((s) => [...document.querySelectorAll(s)].map((i) => i.complete && i.naturalWidth > 0), selector)

const badgeOrder = (page, scope) =>
  page.evaluate(
    (s) => [...document.querySelectorAll(`${s} .store-badge`)].map((a) => a.getAttribute('href')),
    scope,
  )

// ── iPhone ──
{
  const { page, errors } = await open('/', { viewport: PHONE, ua: UA.iphone })
  const navHref = await page.$eval('.nav-cta', (a) => a.getAttribute('href'))
  check('iPhone: nav "Get the app" goes to the App Store', navHref === APP, navHref)
  check('iPhone: hero badges App Store first', JSON.stringify(await badgeOrder(page, '.hero')) === JSON.stringify([APP, PLAY]))
  check('iPhone: hero badge images load', (await imagesLoaded(page, '.hero .store-badge img')).every(Boolean))
  const hero = await page.$eval('.hero .store-badges', (el) => {
    const [a, b] = [...el.querySelectorAll('.store-badge')].map((x) => x.getBoundingClientRect())
    return { sameRow: Math.abs(a.top - b.top) < 1, gap: b.left - a.right, h: a.height, h2: b.height }
  })
  check('iPhone: both hero badges on one row, 48px, gap >= 12px', hero.sameRow && hero.h === 48 && hero.h2 === 48 && hero.gap >= 12, JSON.stringify(hero))
  check('iPhone: no "on its way" anywhere on the page', !(await page.evaluate(() => /on its way/i.test(document.body.innerText))))
  await page.screenshot({ path: `${OUT}/phone-1-hero.png`, captureBeyondViewport: false })

  await page.tap('.nav-cta')
  await pause(300)
  const tap = await page.evaluate(() => window.__lastClick)
  const noCard = !(await page.$('.install-qr'))
  check('iPhone: tapping "Get the app" is a plain link (no card)', tap && !tap.prevented && tap.href === APP && noCard, JSON.stringify(tap))

  await scrollTo(page, '#download')
  check('iPhone: the boarding pass carries no badge', (await page.$$('.pass .store-badge')).length === 0)
  check('iPhone: download badges under the pass, App Store first', JSON.stringify(await badgeOrder(page, '.download-ticket')) === JSON.stringify([APP, PLAY]))
  check('iPhone: download section has no QR card on a phone', await page.$eval('.download-qr', (el) => getComputedStyle(el).display === 'none'))
  check('iPhone: download sub says iPhone and Android', /Free on iPhone and Android/.test(await page.$eval('.download-sub', (el) => el.textContent)))
  const bad = await badgeUntransformed(page, '.app-store-badge')
  check('iPhone: no App Store badge is rotated, skewed or scaled', bad.length === 0, bad.join('; '))
  const dl = await page.$('#download')
  await dl.screenshot({ path: `${OUT}/phone-2-download.png` })
  await page.tap('.download-ticket .app-store-badge')
  await pause(200)
  const tap2 = await page.evaluate(() => window.__lastClick)
  check('iPhone: the App Store badge opens the listing in a new tab', tap2 && !tap2.prevented && tap2.href === APP && tap2.target === '_blank', JSON.stringify(tap2))
  check('iPhone: no console errors on home', errors.length === 0, errors.join(' | '))
  await page.close()
}

for (const [url, shot] of [['/about', 'phone-3-about'], ['/how-it-works', 'phone-4-how-it-works']]) {
  const { page, errors } = await open(url, { viewport: PHONE, ua: UA.iphone })
  await scrollTo(page, '.cta-row', 'center')
  const text = await page.$eval('.cta-row p', (el) => el.textContent)
  check(`iPhone ${url}: CTA says iPhone and Android`, /iPhone and Android/.test(text), text)
  check(`iPhone ${url}: CTA badges App Store first`, JSON.stringify(await badgeOrder(page, '.cta-row')) === JSON.stringify([APP, PLAY]))
  check(`iPhone ${url}: no "on its way"`, !(await page.evaluate(() => /on its way/i.test(document.body.innerText))))
  check(`iPhone ${url}: no console errors`, errors.length === 0, errors.join(' | '))
  await (await page.$('.cta-row')).screenshot({ path: `${OUT}/${shot}.png` })
  await page.close()
}

{
  const { page, errors } = await open('/faq', { viewport: PHONE, ua: UA.iphone })
  const item = await page.evaluateHandle(() =>
    [...document.querySelectorAll('.faq-item')].find((d) => d.querySelector('summary').textContent.includes('Is GoYo on iPhone?')),
  )
  await page.evaluate((d) => {
    d.open = true
    d.scrollIntoView({ block: 'center', behavior: 'instant' })
  }, item)
  await pause(900)
  const answer = await page.evaluate((d) => d.querySelector('.faq-answer').textContent, item)
  check('FAQ: "Is GoYo on iPhone?" says yes, App Store', /^Yes\. GoYo is free on the App Store for iPhone and iPad/.test(answer), answer)
  check('FAQ: no console errors', errors.length === 0, errors.join(' | '))
  await item.asElement().screenshot({ path: `${OUT}/phone-5-faq.png` })
  await page.close()
}

// ── Android ──
{
  const { page, errors } = await open('/', { viewport: { ...PHONE, width: 412, height: 915 }, ua: UA.android })
  const navHref = await page.$eval('.nav-cta', (a) => a.getAttribute('href'))
  check('Android: nav "Get the app" goes to Google Play', navHref === PLAY, navHref)
  await page.tap('.hero .play-badge')
  await pause(200)
  const tap = await page.evaluate(() => window.__lastClick)
  check('Android: the Play badge is a plain link', tap && !tap.prevented && tap.href === PLAY, JSON.stringify(tap))
  check('Android: no console errors', errors.length === 0, errors.join(' | '))
  await page.close()
}

// ── iPad with a trackpad: a fine pointer, but iOS ──
{
  const { page } = await open('/', { viewport: { width: 1180, height: 820 }, ua: UA.mac, touchPoints: 5 })
  const fine = await page.evaluate(() => matchMedia('(hover: hover) and (pointer: fine)').matches)
  const navHref = await page.$eval('.nav-cta', (a) => a.getAttribute('href'))
  await page.click('.nav-cta')
  await pause(400)
  const click = await page.evaluate(() => window.__lastClick)
  check('iPad + trackpad: "Get the app" goes to the App Store, no QR card', fine && navHref === APP && !click.prevented && !(await page.$('.install-qr')), JSON.stringify({ fine, navHref, click }))
  await page.close()
}

// ── Computer ──
{
  const { page, errors } = await open('/', { viewport: DESKTOP })
  const fine = await page.evaluate(() => matchMedia('(hover: hover) and (pointer: fine)').matches)
  check('Computer: fine pointer emulated', fine)
  check('Computer: nav "Get the app" falls back to /#download', (await page.$eval('.nav-cta', (a) => a.getAttribute('href'))) === '/#download')
  const desk = await page.$eval('.hero .store-badges', (el) => [...el.querySelectorAll('.store-badge')].map((x) => x.getBoundingClientRect().height))
  check('Computer: hero badges are 56px', desk.every((h) => h === 56), JSON.stringify(desk))
  await page.screenshot({ path: `${OUT}/desktop-1-hero.png`, captureBeyondViewport: false })

  // Mouse: open from the nav, then Escape. The page must not move: Lenis
  // glides to a same-page anchor on any click that reaches window.
  await page.click('.nav-cta')
  await pause(1500)
  check('Computer: opening the card from the nav leaves the page where it was', (await page.evaluate(() => scrollY)) === 0, String(await page.evaluate(() => scrollY)))
  const card = await page.evaluate(() => {
    const c = document.querySelector('.install-qr')
    if (!c) return null
    const r = c.getBoundingClientRect()
    return {
      inView: r.top >= 0 && r.bottom <= innerHeight && r.left >= 0 && r.right <= innerWidth,
      width: r.width,
      focusInside: c.contains(document.activeElement),
      captions: [...c.querySelectorAll('figcaption')].map((f) => f.textContent),
      links: [...c.querySelectorAll('a')].map((a) => [a.textContent.trim(), a.getAttribute('href')]),
      text: c.innerText,
      url: location.href,
    }
  })
  check('Computer: nav click raises the card, in view, focus inside, page stays put', card && card.inView && card.focusInside && card.url === BASE + '/', JSON.stringify(card && { inView: card.inView, focusInside: card.focusInside, url: card.url, width: card.width }))
  check('Computer: card offers App Store then Google Play', card && JSON.stringify(card.links) === JSON.stringify([['Open the App Store here', APP], ['Open Google Play here', PLAY]]), JSON.stringify(card?.links))
  check('Computer: card captions', card && JSON.stringify(card.captions) === JSON.stringify(['iPhone and iPad', 'Android']), JSON.stringify(card?.captions))
  check('Computer: card has no "on its way"', card && !/on its way/i.test(card.text))
  check('Computer: both QR images load', (await imagesLoaded(page, '.install-qr .qr-pair img')).every(Boolean))
  await pause(400)
  await page.screenshot({ path: `${OUT}/desktop-2-install-card.png`, captureBeyondViewport: false })

  // Decode each code exactly as the screen draws it (1x, 144 CSS px). A plain
  // viewport capture, cropped: an element capture resizes the viewport, and
  // the card closes on resize, as it should.
  await pause(600)
  const shot = await page.screenshot({ captureBeyondViewport: false })
  const boxes = await page.$$eval('.install-qr .qr-pair img', (els) =>
    els.map((el) => {
      const r = el.getBoundingClientRect()
      return { left: Math.round(r.left), top: Math.round(r.top), width: Math.round(r.width), height: Math.round(r.height) }
    }),
  )
  const want = [APP, PLAY]
  for (const [i, box] of boxes.entries()) {
    const pad = 8
    const region = { left: box.left - pad, top: box.top - pad, width: box.width + 2 * pad, height: box.height + 2 * pad }
    const { data, info } = await sharp(shot).extract(region).flatten({ background: '#ffffff' }).ensureAlpha().raw().toBuffer({ resolveWithObject: true })
    const code = jsQR(new Uint8ClampedArray(data), info.width, info.height)
    check(`Computer: on-screen QR ${i + 1} (${box.width}x${box.height} CSS px at 1x) decodes to its store`, code?.data === want[i], code?.data ?? 'no decode')
  }

  await page.keyboard.press('Escape')
  await pause(500)
  check('Computer: Escape closes the card and returns focus', !(await page.$('.install-qr')) && (await page.evaluate(() => document.activeElement.classList.contains('nav-cta'))))

  // Keyboard: Enter opens, Tab through, Tab past the end closes.
  await page.keyboard.press('Enter')
  await pause(500)
  const stops = []
  for (let i = 0; i < 3; i++) {
    await page.keyboard.press('Tab')
    stops.push(await page.evaluate(() => document.activeElement.textContent.trim() || document.activeElement.getAttribute('aria-label')))
  }
  await page.keyboard.press('Tab')
  await pause(500)
  check('Computer: Tab walks close, App Store, Google Play', JSON.stringify(stops) === JSON.stringify(['Close', 'Open the App Store here', 'Open Google Play here']), JSON.stringify(stops))
  check('Computer: Tab past the end closes, focus back on the button', !(await page.$('.install-qr')) && (await page.evaluate(() => document.activeElement.classList.contains('nav-cta'))))
  await page.keyboard.press('Enter')
  await pause(500)
  await page.keyboard.down('Shift')
  await page.keyboard.press('Tab')
  await page.keyboard.up('Shift')
  await pause(500)
  check('Computer: Shift+Tab before the start closes', !(await page.$('.install-qr')))

  // A store badge on a computer raises the card too; a press outside closes it.
  await page.click('.hero .app-store-badge')
  await pause(500)
  const raised = !!(await page.$('.install-qr'))
  // The click stops at React (so Lenis never sees it), so judge it by its
  // effect: no navigation and no scroll.
  const prevented = await page.evaluate((base) => location.href === base + '/' && scrollY === 0, BASE)
  await page.mouse.click(700, 300)
  await pause(500)
  check('Computer: App Store badge raises the card; outside press closes it', raised && prevented && !(await page.$('.install-qr')))

  await page.keyboard.down('Control')
  await page.click('.hero .app-store-badge')
  await page.keyboard.up('Control')
  await pause(400)
  const ctrl = await page.evaluate(() => window.__lastClick)
  const ctrlCard = !!(await page.$('.install-qr'))
  check('Computer: Ctrl-click on a badge opens the link, no card', ctrl && !ctrl.prevented && ctrl.href === APP && !ctrlCard, JSON.stringify(ctrl))

  await scrollTo(page, '#download')
  check('Computer: static card shows both codes, loaded', (await imagesLoaded(page, '.download-qr .qr-pair img')).length === 2 && (await imagesLoaded(page, '.download-qr .qr-pair img')).every(Boolean))
  check('Computer: the boarding pass carries no badge', (await page.$$('.pass .store-badge')).length === 0)
  await (await page.$('#download')).screenshot({ path: `${OUT}/desktop-3-download.png` })
  const badBadge = await badgeUntransformed(page, '.app-store-badge')
  check('Computer: no App Store badge is rotated, skewed or scaled', badBadge.length === 0, badBadge.join('; '))

  await scrollTo(page, '.footer', 'end')
  const tm = await page.$eval('.footer', (f) => f.innerText)
  check('Computer: footer credits Apple and Google', /Apple, the Apple logo, iPhone and iPad are trademarks of Apple Inc/.test(tm) && /App Store is a service mark of Apple Inc/.test(tm) && /Google Play and the Google Play logo/.test(tm))
  await (await page.$('.footer')).screenshot({ path: `${OUT}/desktop-4-footer.png` })
  const yFoot = await page.evaluate(() => scrollY)
  await page.click('.footer-links a[href="/#download"]')
  await pause(1500)
  const foot = await page.evaluate(() => {
    const c = document.querySelector('.install-qr')
    if (!c) return null
    const r = c.getBoundingClientRect()
    return { inView: r.top >= 0 && r.bottom <= innerHeight, y: scrollY }
  })
  check('Computer: footer "Get the app" card opens in view, page stays put', foot && foot.inView && foot.y === yFoot, JSON.stringify({ foot, yFoot }))
  await page.keyboard.press('Escape')
  await pause(400)
  check('Computer: no console errors', errors.length === 0, errors.join(' | '))
  await page.close()
}

// ── Computer widths where the download row used to squeeze ──
for (const width of [1024, 1100, 1180]) {
  const { page } = await open('/', { viewport: { width, height: 900 } })
  await scrollTo(page, '#download')
  const m = await page.evaluate(() => {
    const over = [...document.querySelectorAll('.pass-fields dd')].filter((d) => d.scrollWidth > d.clientWidth).map((d) => d.textContent)
    const imgs = [...document.querySelectorAll('.download-qr .qr-pair img')].map((i) => i.getBoundingClientRect())
    return { over, sizes: imgs.map((r) => [Math.round(r.width), Math.round(r.height)]), sideBySide: Math.abs(imgs[0].top - imgs[1].top) < 1 }
  })
  check(`Computer ${width}px: pass fields fit, both codes 144px side by side`, m.over.length === 0 && m.sideBySide && m.sizes.every(([w, h]) => w === 144 && h === 144), JSON.stringify(m))
  if (width === 1100) await (await page.$('#download')).screenshot({ path: `${OUT}/desktop-5-download-1100.png` })
  await page.close()
}

// ── A computer window only 360px wide: the codes stack, never squash ──
{
  const { page } = await open('/', { viewport: { width: 360, height: 900 } })
  await page.click('.nav-cta')
  await pause(1000)
  const m = await page.evaluate(() => {
    const c = document.querySelector('.install-qr')
    if (!c) return null
    const r = c.getBoundingClientRect()
    const imgs = [...c.querySelectorAll('.qr-pair img')].map((i) => i.getBoundingClientRect())
    return { inX: r.left >= 0 && r.right <= innerWidth, sizes: imgs.map((x) => [Math.round(x.width), Math.round(x.height)]), stacked: imgs[1].top > imgs[0].bottom }
  })
  check('Computer 360px window: card fits across, codes stacked at 144px square', m && m.inX && m.stacked && m.sizes.every(([w, h]) => w === 144 && h === 144), JSON.stringify(m))
  await page.close()
}

await browser.close()
console.log(results.join('\n'))
console.log(`\n${results.filter((r) => r.startsWith('PASS')).length}/${results.length} passed`)
