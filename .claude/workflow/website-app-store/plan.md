# Website: App Store links: plan

Design: `design.md`. The owner approved it on 2026-11-06, together with three decisions:
- **Downloads:** yes to downloading the badge and to running `npx qrcode@1.5.4`.
- **Badge placement:** the badges sit under the boarding pass, flat, and the pass keeps its tilt.
- **Share card:** re-rendered.

The worktree is `.claude/worktrees/pensive-pasteur-9a4fed`, on branch
`claude/pensive-pasteur-9a4fed`, which the app created. All paths below are relative to
`GoYo website/frontend/`.

## Baseline (phase 2, 2026-11-06, before any change)

`npm ci`, then:

| Check | Result |
|---|---|
| `npm run lint` | clean |
| `npm test` | **7 files, 74 tests passed** |
| `npm run build` | built, then 7 pages prerendered |

The build prints one warning that predates this work:
"(!) Some chunks are larger than 500 kB after minification." CI (`ci-website.yml`) runs only lint
and build; the tests run locally.

## Assets ready in the scratchpad

- **`apple-badge-dl/badge.svg`.** Apple's black en-us "Download on the App Store" badge, from
  `toolbox.marketingtools.apple.com/api/v2/badges/download-on-the-app-store/black/en-us?releaseDate=1793836800`.
  It is 10,804 bytes, `viewBox="0 0 119.66407 40"`, and holds only `<path>`/`<g>`/`<title>`: no
  scripts and no external references.
- **`qr-tool/app-store-qr.svg`.** Made with
  `npx --yes qrcode@1.5.4 -t svg -d 0f1b3bff -l ffffffff "https://apps.apple.com/app/id6825384223"`.
  The same command reproduces `public/badges/google-play-qr.svg` byte for byte (apart from CRLF),
  so both codes match.

## Rules for every task

- **Surgical diffs.** Never reformat a file, and never run a formatter. Keep the comment voice
  (plain sentences that say why).
- **No em-dashes in visible copy.** `<head>` strings and `legalContent.js` are exempt.
- **Connect chat is never called end-to-end.**
- **Apple's rules.** The App Store badge is always first and always the black artwork,
  unaltered. It is never transformed, angled or animated, and gets no press scale. The App
  Store comes first in copy: "iPhone and Android".
- **Commits.** Stage only the task's own paths (`git add <paths>`, never `-A`). Message format:
  `<type>(website): <what>`, ending with
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. If `index.lock` exists, wait and
  retry; never delete it.
- **Checks after each task:** `npm run lint` and `npm test` must be green. Run `npm run build`
  wherever JSX or HTML changed.

---

### Task 1: `devicePlatform` (TDD)
- **Files:** new `src/lib/platform.js`, new `src/lib/platform.test.js`.
- **Red:** write `platform.test.js` first, as `it.each` over `[label, nav, expected]`. Each `nav`
  is a `{ userAgent, maxTouchPoints }` object, and the expected results are:
  - an iPhone UA (`iPhone; CPU iPhone OS 18_0 like Mac OS X`): `'ios'`;
  - an iPad asking for the desktop site (a `Macintosh; Intel Mac OS X 10_15_7` UA with
    `maxTouchPoints: 5`): `'ios'`;
  - the same Mac UA with `maxTouchPoints: 0`: `'other'`;
  - an Android phone (`Linux; Android 14; Pixel 8`): `'android'`;
  - Windows Chrome: `'other'`;
  - `{}`: `'other'`.
  Run it, and see it fail because the module is missing.
- **Green:** `src/lib/platform.js`:
  ```js
  /**
   * Which store can install GoYo on this device: 'ios', 'android' or 'other'.
   * iPadOS 13+ asks for the desktop site and calls itself a Mac; a Mac has no
   * touch points, so a "Mac" with them is an iPad.
   */
  export function devicePlatform(nav) {
    const ua = nav?.userAgent ?? ''
    if (/iPhone|iPad|iPod/.test(ua)) return 'ios'
    if (/Macintosh/.test(ua) && nav.maxTouchPoints > 1) return 'ios'
    if (/Android/.test(ua)) return 'android'
    return 'other'
  }
  ```
- **Verify:** `npx vitest run src/lib/platform.test.js` passes 6 tests; then `npm test` and
  `npm run lint`.
- **Commit:** `feat(website): tell iPhone, iPad and Android apart for the store links`.

### Task 2: StoreBadges: the App Store badge, StoreLink, and the nav and footer (TDD)
- **Files:** `src/components/StoreBadges.jsx`, `src/components/StoreBadges.test.js`,
  `src/components/Nav.jsx` (line 151–153), `src/components/Footer.jsx`,
  `src/styles/index.css` (the "Store badges" block, lines ~222–251, and `.footer-meta`
  ~2021/2053). New file: `public/badges/app-store.svg`, a byte copy of the scratchpad badge.
- **Red:** add to `StoreBadges.test.js`, keeping the two existing tests:
  - `APP_STORE_URL` is exactly `'https://apps.apple.com/app/id6825384223'`.
  - "is the only App Store address in the source": none of Nav, Footer, AboutPage,
    HowItWorksPage, Download, Hero or InstallQr matches `/apps\.apple\.com/`.
  - `renderToStaticMarkup(createElement(StoreBadges))` (from `react-dom/server` and `react`):
    - it contains `href="https://apps.apple.com/app/id6825384223"` and
      `alt="Download on the App Store"`;
    - that alt comes before `alt="Get it on Google Play"`;
    - it contains the Play URL with `&` escaped as `&amp;`.
  - `renderToStaticMarkup(createElement(StoreLink, null, 'Get the app'))` has
    `href="/#download"` and no `target=`, because the prerender can't know the phone.
  - `public/badges/app-store.svg` exists and contains `viewBox="0 0 119.66407 40"`.
  Run it, and see it fail.
- **Green, in `StoreBadges.jsx`:**
  - Rewrite the header comment. GoYo is live on the App Store and Google Play. Each URL is the
    site's only copy. Say who reads the URLs, and that each QR SVG encodes its URL and must be
    regenerated if the URL changes.
  - `export const APP_STORE_URL = 'https://apps.apple.com/app/id6825384223'`. Add a comment
    that it has no storefront in the path, so each visitor lands in their own country's store.
  - `export const STORES`, App Store first:
    - `{ id: 'app-store', url: APP_STORE_URL, name: 'the App Store', devices: 'iPhone and iPad', qr: '/badges/app-store-qr.svg' }`
    - `{ id: 'play', url: PLAY_STORE_URL, name: 'Google Play', devices: 'Android', qr: '/badges/google-play-qr.svg' }`
  - A `usePlatform()` hook: `useSyncExternalStore(noSubscribe, () => devicePlatform(navigator), () => null)`.
  - `StoreLink({ store, className, children })` replaces `PlayLink`.
    - `href`: the store's URL when `store` is given. With no `store` it follows the platform:
      `'ios'` gives `APP_STORE_URL`, `'android'` gives `PLAY_STORE_URL`, and anything else
      (including `null`) gives `'/#download'`.
    - `target="_blank" rel="noopener"` only for a store URL.
    - It is a computer only when `devicePlatform(navigator) === 'other'` and the `COMPUTER`
      media query matches. That is checked at click time in `onClick`, and for rendering as
      `useMediaQuery(COMPUTER) && platform === 'other'`. It keeps PlayLink's toggle and focus
      handling.
    - It renders `<InstallQr anchor={anchor} stores={STORES} onClose={close} />`. Until Task 3,
      InstallQr ignores `stores`.
  - `AppStoreBadge`: a `<StoreLink store="app-store" className={cx('store-badge app-store-badge', className)}>`
    around `<img src="/badges/app-store.svg" alt="Download on the App Store" width={168} height={56} />`.
    Its comment: Apple's own artwork, unaltered, black because another store's badge is beside
    it, and never tilted, animated or pressed (Apple's marketing guidelines).
  - `PlayBadge` now uses `StoreLink store="play"` and the class `'store-badge play-badge'`.
  - `StoreBadges` renders `<AppStoreBadge /><PlayBadge />`.
  - `IosNote` stays exported for now. Task 5 deletes it.
- **Nav.jsx:** import `StoreLink` in place of `PlayLink`, and use
  `<StoreLink className="btn btn--primary nav-cta">Get the app</StoreLink>`. The comment above it
  becomes: "their own store on a phone or tablet, both QR codes on a computer."
- **Footer.jsx:**
  - `<StoreLink>Get the app</StoreLink>`.
  - A new first trademark line: `<p className="footer-trademark">Apple, the Apple logo, iPhone and iPad are trademarks of Apple Inc., registered in the U.S. and other countries. App Store is a service mark of Apple Inc., registered in the U.S. and other countries.</p>`.
  - The Google line follows it.
- **index.css:**
  - `.store-badges` gets `--badge-h: 48px; gap: 16px;`, and
    `@media (min-width: 640px) { .store-badges { --badge-h: 56px; } }`. The comment: one
    height for both; 48 on phones so the pair fits one row; the 16px gap is at least Apple's
    ¼-height clear space.
  - `.store-badge` gets `display: inline-block; border-radius: var(--r-badge);`.
  - `.store-badge img` gets `display: block; width: auto; height: var(--badge-h, 56px);`.
  - `.play-badge` keeps only its `transition`, and `.play-badge:active` keeps its scale.
    Apple's badge gets no press rule.
  - `.footer-trademark { flex-basis: 100%; }`, inside the ≥ breakpoint where `.footer-meta`
    is a flex row.
- **Verify:** `npm test` (all green, including the new tests); `npm run lint`;
  `npm run build`. Then `grep -c "Download on the App Store" dist/index.html` gives ≥ 1.
- **Commit:** `feat(website): the App Store badge beside Google Play, and Get the app finds your store`.

### Task 3: InstallQr shows both codes
- **Files:** `src/components/InstallQr.jsx`; `src/styles/index.css` (the `.install-qr` block,
  lines ~253–320). New file: `public/badges/app-store-qr.svg`, a byte copy of the scratchpad QR.
- **Change:**
  - The signature becomes `InstallQr({ anchor, stores, onClose })`. Drop `url` and `children`.
  - Update the doc comment: any store button on a computer raises it; it shows both codes; the
    store links are for each store's own web page.
  - The content after the close button:
    ```jsx
    <div className="qr-pair">
      {stores.map((s) => (
        <figure key={s.id}>
          <img src={s.qr} alt={`QR code for GoYo on ${s.name}`} width={144} height={144} />
          <figcaption>{s.devices}</figcaption>
        </figure>
      ))}
    </div>
    <p className="install-qr-title">Scan to get GoYo</p>
    <p className="install-qr-body">Point your phone’s camera at the matching code.</p>
    <div className="install-qr-links">
      {stores.map((s) => (
        <a key={s.id} className="link-arrow" href={s.url} target="_blank" rel="noopener">
          Open {s.name} here
          <ArrowRight aria-hidden="true" />
        </a>
      ))}
    </div>
    ```
  - The Tab/Shift+Tab logic is unchanged. It already collects `a[href], button`.
- **CSS:**
  - `.install-qr` width becomes `min(360px, calc(100vw - 32px))`.
  - Replace `.install-qr img { 168 }` with a shared block:
    ```css
    /* Two codes side by side, App Store first, each named by the phones it is for. */
    .qr-pair { display: grid; grid-template-columns: repeat(2, auto); justify-content: center; gap: 20px; }
    .qr-pair figure { display: grid; justify-items: center; gap: 6px; margin: 0; }
    .qr-pair img { width: 144px; height: 144px; }
    .qr-pair figcaption { font-size: var(--fs-small); font-weight: 600; color: var(--ink); }
    .install-qr-links { display: grid; justify-items: center; gap: 4px; }
    ```
- **Verify:**
  - `npm run lint`, `npm test` and `npm run build`.
  - `grep -o 'QR code for GoYo on [^"]*' -r src` shows only the template.
  - `public/badges/app-store-qr.svg` starts with `<?xml` and has `viewBox="0 0 37 37"`.
- **Commit:** `feat(website): the computer install card offers both stores`.

### Task 4: Download: badges under the pass, both codes beside it
- **Files:** `src/components/Download.jsx`; `src/styles/index.css` (the download block, lines
  ~1770–1840).
- **Change:**
  - Remove `<StoreBadges variant="pass" />` from `.pass-main`.
  - `download-sub` becomes "Free on iPhone and Android. Your first itinerary takes about a minute."
  - `.download-actions` holds `<div className="download-ticket"><BoardingPass /><StoreBadges variant="download" /></div>`
    and then the QR card. Rewrite the QR card to map `STORES` (imported from `StoreBadges.jsx`)
    into the same `.qr-pair` markup as Task 3 (`width={144} height={144}`), followed by
    `<p>Scan the matching code with your phone’s camera.</p>`.
  - Remove `<IosNote className="download-ios" />` and its import.
  - The QR comment becomes: at a desk the app is a phone away; below 1024px, or on touch, the
    badges are the way.
  - Add a comment on the pass: it carries no badge, because Apple forbids tilting theirs.
- **CSS:**
  - Delete `.download-ios`.
  - Add `.download-ticket { display: flex; flex-direction: column; align-items: center; width: 100%; }`
    and `.download-ticket .store-badges { justify-content: center; margin-top: 32px; }`.
  - In the `(min-width: 1024px) and (hover: hover) and (pointer: fine)` block:
    - `.download-ticket { flex: 0 1 680px; }`
    - `.download-qr` width goes from 224px to 348px.
    - Delete `.download-qr img { 168 }`.
- **Verify:** `npm run lint`, `npm test`, `npm run build`. Then
  `grep -c 'class="pass-main"' dist/index.html` is 1, and that pass holds no `store-badge`:
  check with a node one-liner on `dist/index.html` that slices `.pass` through `.pass-stub` and
  tests for `store-badge`.
- **Commit:** `feat(website): download section offers both stores, badges off the tilting pass`.

### Task 5: Hero, About and How it works; delete IosNote
- **Files:** `src/components/Hero.jsx`, `src/pages/AboutPage.jsx`,
  `src/pages/HowItWorksPage.jsx`, `src/components/StoreBadges.jsx` (delete `IosNote`),
  `src/styles/index.css` (delete `.ios-note` ~248 and `.hero .ios-note` ~1203).
- **Change:**
  - **Hero:** remove the `<m.div {...rise(0.55)}><IosNote className="hero-ios" /></m.div>` and
    the `IosNote` import. `StoreBadges variant="hero"` stays.
  - **About:** import `StoreBadges` (default) and use `<p>Free on iPhone and Android.</p><StoreBadges />`
    in place of `<p>Free on Android.</p><PlayBadge />`. Remove `<IosNote />` and the named
    imports.
  - **How it works:** the same, with `<p>GoYo is free on iPhone and Android.</p>`.
  - **StoreBadges.jsx:** delete `IosNote` and its comment.
- **Verify:**
  - `npm run lint`, `npm test`, `npm run build`.
  - `grep -rn "IosNote\|ios-note\|hero-ios\|download-ios\|on its way" src` is empty.
  - `grep -c "Download on the App Store" dist/about.html dist/how-it-works.html` gives 1 each.
- **Commit:** `feat(website): every page offers both stores; the iPhone note is gone`.

### Task 6: FAQ "Is GoYo on iPhone?" (TDD)
- **Files:** `src/lib/faq.js` (the `platforms` entry, line 23–27), `src/lib/faq.test.js`,
  `faq.html` (the `Is GoYo on iPhone?` JSON-LD entry only, line ~57–61).
- **Red:** in `faq.test.js`, add `describe('iPhone')`:
  - the `platforms` answer starts with `Yes.`;
  - it matches `/App Store for iPhone and iPad/` and `/Google Play for Android/`;
  - no FAQ answer matches `/on its way|not yet|isn['’]t on the App Store/i`.
  Run it, and see it fail.
- **Green:**
  - The answer becomes: "Yes. GoYo is free on the App Store for iPhone and iPad, and on Google
    Play for Android. On iPhone and iPad you can sign in with Apple or Google; on Android, with
    Google."
  - Copy the same text into `faq.html`'s JSON-LD, with straight apostrophes as the file uses
    (none are needed here).
  - Update the file's header comment: "the store listings" in place of "the Play listing".
- **Verify:** `npm test` (the existing JSON-LD parity tests must still pass); `npm run lint`.
- **Commit:** `feat(website): the FAQ says GoYo is on iPhone`.

### Task 7: Yondr, the bot (TDD)
- **Files:** `src/lib/botBrain.js`, new `src/lib/botBrain.test.js`.
- **Red:** `botBrain.test.js`:
  - `it.each` over `'Is GoYo on iPhone?'`, `'Is it on the App Store?'`,
    `'Can I get it on iPad?'`, `'android app?'` and `'how do I download it'`. Each reply
    matches `/App Store/` and `/Google Play/`.
  - `answer('Can I sign in with Apple?').reply` matches `/Apple on iPhone and iPad/`.
  - `answer('Is it free?').reply` matches `/App Store/`.
  - `answer('What is GoYo?').reply` matches `/iPhone and Android/`.
  - The source file has no `/on its way|comes with the iPhone/i`
    (`readFileSync('src/lib/botBrain.js')`).
  Run it, and see it fail.
- **Green, in `botBrain.js`:**
  - **price:** "GoYo is free to download and use, with no subscriptions and no adverts. Get it
    on the App Store for iPhone and iPad, or on Google Play for Android."
  - **download:** add the keys `'ipad'` and `'apple store'`. The reply: "GoYo is on the App
    Store for iPhone and iPad, and on Google Play for Android. Tap a badge at the top of this
    page or under the boarding pass at the bottom. On a computer, scan the QR code for your
    phone instead."
  - **account:** "Sign in with Google, or with Apple on iPhone and iPad, with no password to
    remember. Settings give you a device history you can audit, notification controls, and a
    username you can change once a month."
  - **about:** the last sentence becomes "Free on iPhone and Android."
- **Verify:** `npx vitest run src/lib/botBrain.test.js`, then `npm test` and `npm run lint`.
- **Commit:** `feat(website): Yondr knows GoYo is on the App Store`.

### Task 8: JSON-LD, meta descriptions and the share card (TDD)
- **Files:**
  - `src/lib/seo.test.js`, `index.html` (the meta description ~line 14, the JSON-LD ~56–76,
    `og:image:alt` line 31);
  - `about.html` (the description line 13, `og:image:alt`), and the `og:image:alt` line of
    `faq.html` and of `how-it-works.html`;
  - `scripts/social-card.html` line 114, and `public/og/goyo-card.jpg` (re-rendered).
- **Red, in `seo.test.js`:**
  - Import `APP_STORE_URL`. Rename the test to "describes the app as it is on the App Store and
    Google Play". It expects `operatingSystem` to be `'iOS, Android'`, and both `installUrl` and
    `downloadUrl` to equal `[APP_STORE_URL, PLAY_STORE_URL]`.
  - Inside `describe.each(PAGES)`, add "never says GoYo is free on Android alone":
    `expect(src).not.toMatch(/Free on (Android|Google Play)\b/)`.
  Run it, and see it fail.
- **Green:**
  - The JSON-LD: `"operatingSystem": "iOS, Android"`, and `installUrl`/`downloadUrl` are
    two-element arrays, App Store first.
  - The `index.html` and `about.html` descriptions: "Free on Android." becomes "Free on iPhone
    and Android."
  - The four `og:image:alt` lines: "Free on Google Play" becomes "Free on iPhone and Android".
  - `social-card.html`: `Free on Google Play` becomes `Free on iPhone and Android`. Then run
    `node scripts/social-card.mjs`, and open the jpg to check the pill fits on one line.
- **Verify:** `npm test`, `npm run lint`, `npm run build`. View `public/og/goyo-card.jpg` (Read
  the image).
- **Commit:** `feat(website): search and share cards name iPhone and Android`.

---

## Changes during the build

- 2026-11-06, before Task 3: the QR codes are 144px in both cards, not 128 or 120. jsQR could
  not read `google-play-qr.svg` (49 units) drawn crisply at 128px. It read both codes at 140,
  144, 148, 152, 180, 216 and 288px (`scratchpad/verify/qr-crisp.mjs`). So the computer card is
  `min(360px, 100vw - 32px)` wide, and the static card 348px.

## Order and parallelism

Everything in the `index.css` chain runs in sequence: T2 → T3 → T4 → T5. Tasks on disjoint
files may pair up, at most two agents at once:

1. T1 ∥ T7
2. T2 ∥ T6
3. T3 ∥ T8
4. T4
5. T5

Each task is implemented by a fresh subagent, then reviewed in stage A by a separate read-only
agent, then reviewed in stage B by me.

## Phase 6/7 verification (me, one browser driver at a time)

- **Screenshots and checks**, with puppeteer-core and the installed Chrome against
  `vite preview`:
  - at 390×844 (touch, iPhone UA): the hero, download, About and How it works;
  - at 1440×900 (fine pointer): the hero, download, the open InstallQr from the nav, and the
    footer.
- **Phone taps:** with an iPhone UA, "Get the app" goes to the App Store; with an Android UA,
  to Google Play. A computer gets the card, with no new tab. Escape, a press outside, and
  Tab/Shift+Tab close it, as before.
- **QR codes:** both decode (jsQR from the scratchpad) to their exact URLs.
- **Links:** every App Store link answers 200.
- `/code-review` at `medium` → `review.md`. Then the PR, with the screenshots in its
  description.
