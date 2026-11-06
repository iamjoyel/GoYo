# Website: App Store links — review

Branch `claude/pensive-pasteur-9a4fed`, 2026-11-06.

## The listing, checked first

`https://apps.apple.com/app/id6825384223` returned 200 on 2026-11-06 and redirected to
`apps.apple.com/us/app/goyo-travel-explore/id6825384223`. The listing reads:

- **Title:** "GoYo: Travel & Explore". The page title is "GoYo: Travel & Explore App - App Store".
- **Price and rating:** free, rated 4+.
- **Devices:** iPhone and iPad, iOS 15.0 or later.
- **Mac:** the owner says GoYo is released for iPhone, iPad and Android only, not for Mac. The
  site names only those three. The listing's compatibility section still reads "Designed for iPad.
  Not verified for macOS" and "Requires macOS 12.0 or later and a Mac with Apple M1 chip or later"
  (US, UK and India stores, checked twice on 2026-11-06). Apple shows that line for iPad apps that
  Apple Silicon Macs can install.

## Per-task reviews (phase 4)

Each task had a fresh implementer, a stage A reviewer (a separate read-only agent), and a
stage B review by me.

| Task | Commit(s) | Stage A finding | Outcome |
|---|---|---|---|
| 1 platform | `53a4e5b` | PASS | none |
| 7 bot | `c612ab9`, `cbad6b1` | Minor: the test had no "why" comment | Fixed |
| 6 FAQ | `ca84e36`, `0af2858` | Nit: a comment's grammar | Fixed |
| 2 StoreBadges | `7577204`, `daeb3d5` | Medium: Apple's badge sat on the tilting pass | Task 4 moved it, as planned |
| | | Low: "fits one row" isn't true inside a padded card | Comment corrected |
| | | Nit: StoreLink's JSDoc | Fixed |
| 8 SEO / share card | `e8ecef9` | PASS. Note: the descriptions are about 170 characters | Skipped; see below |
| 3 QR card | `b325421`, `2b7828a` | Medium: two codes don't fit a computer window under about 392px | Codes now stack and are never squashed |
| | | Low: the comments said neither app installs on a computer | Comments corrected (the listing says it does) |
| 4 Download | `da26218`, `64c3587`, `3de7ba7` | Stage B: the card was 2px too narrow under border-box | 348 → 352px |
| | | Medium: at 1024–1143px the row squeezed the pass and the codes | The row now wraps |
| 5 pages | `c600b01` | PASS | none |

## Found in the browser (phase 5/6)

**Major, fixed in `fbde2f4`.** On a computer, on the home page, "Get the app" (href `/#download`)
opened the card but also scrolled the page from 0 to about 6,200px.

- **Cause:** Lenis (`anchors: true`) handles same-page `#hash` links from a window-level click
  listener that ignores `defaultPrevented`.
- **Worse from the footer:** the glide carried the card, placed beside the footer link, off screen.
- **Fix:** StoreLink calls `stopPropagation()` when it raises the card.

## Code review (phase 6, `/code-review`)

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Minor | The `.qr-pair` markup was duplicated in Download and InstallQr | Fixed: one `QrPair` (`c7b6ce0`) |
| 2 | Minor | The header said each URL has one copy, but the JSON-LD holds a second | Fixed (`c7b6ce0`) |
| 3 | Minor | When the row wraps, the QR card sat 76px below the badges | Fixed: 44px (`c7b6ce0`) |
| 4 | Minor | On a computer, Ctrl/Cmd/Shift/middle clicks got the card, not a new tab | Fixed (`c7b6ce0`) |
| 5 | Nit | The `index.html` and `about.html` meta descriptions are 174 and 168 characters, so snippets may cut "Free on iPhone and Android." | Fixed on the owner's request (`31eeaba`): 146 and 145 characters, and a test holds any description naming the platforms to 155 |

There were no critical findings.

## Verification

**Unit tests and build:**

| Check | Result |
|---|---|
| `npm run lint` | clean |
| `npm test` | **9 files, 113 passed** (106 before `31eeaba` added the snippet-length test on all 7 pages). The baseline was 7 files and 74 tests. New: `platform.test.js` (6) and `botBrain.test.js` (9), plus 7 in StoreBadges, 3 in the FAQ and 14 in SEO |
| `npm run build` | 7 pages prerendered. The only warning is the old ">500 kB chunk" one |

**Browser: `verify/shots.mjs`, puppeteer-core 25.16 with the installed Chrome against
`vite preview`. 54 of 54 pass.**

- **iPhone (390×844, touch, iOS UA):**
  - "Get the app" goes to the App Store in a new tab, with no card.
  - The hero badges sit App Store first, on one row, 48px tall with a 16px gap.
  - Under the pass, the App Store badge comes first. There is no QR card on a phone.
  - No ancestor rotates, skews or scales the App Store badge.
  - About, How it works and the FAQ show the new copy. No page says "on its way". The console is
    clean.
- **Android:** "Get the app" and the Play badge go to Google Play.
- **iPad with a trackpad** (a fine pointer, a Mac UA and 5 touch points): it goes to the App Store,
  with no QR card.
- **Computer (1440×900, 1×):**
  - The card opens from the nav, in view, with focus inside and the page unmoved. It offers App
    Store then Google Play, captioned "iPhone and iPad" and "Android".
  - Both codes, captured off the screen at 144 CSS px, decode with jsQR to their exact URLs.
  - Keyboard: Escape closes it; Tab walks Close → App Store → Google Play; Tab past the end and
    Shift+Tab before the start close it and return focus.
  - The App Store badge raises the card, and a press outside closes it. Ctrl-click opens the link.
  - The footer card opens in view, and the page doesn't move.
  - The footer carries the Apple and Google credit lines.
- **1024, 1100 and 1180px computers:** the pass fields fit, and both static codes are 144px side
  by side. At 1024 and 1100 the card wraps under the badges.
- **A 360px-wide computer window:** the card fits across, and the codes stack at 144px square.

**QR codes:**
- `public/badges/app-store-qr.svg` was made with `npx qrcode@1.5.4 -t svg -d 0f1b3bff -l ffffffff`.
  The same command reproduces `google-play-qr.svg` byte for byte (CRLF aside).
- Drawn crisply, jsQR could not read the Play code at 128px, but read both at 140–288px
  (`verify/qr-crisp.mjs`). That is why the codes are 144px.

**Badge:** `public/badges/app-store.svg` is Apple's black en-us "Download on the App Store"
SVG, byte for byte, from `toolbox.marketingtools.apple.com` (10,804 bytes; paths only).

Screenshots are in `screens/`.

## Left for the owner

- **Mac line on the listing:** see "The listing" above. If GoYo should not be offered on Macs,
  the switch is in App Store Connect under Pricing and Availability → Mac availability.
- **Campaign tracking:** the owner chose to skip it (2026-11-06). If it's wanted later, App Store
  Connect campaign links take the form `https://apps.apple.com/app/apple-store/id6825384223?pt=<provider token>&ct=<campaign>&mt=8`.
  - The provider token comes from App Store Connect (Analytics → Acquisition → Campaigns) once the
    app has analytics data.
  - `itscg`/`itsct` are Apple toolbox tags, not campaign tokens.
  - Changing `APP_STORE_URL` means regenerating `public/badges/app-store-qr.svg`.
- **Apple's "one badge per layout":** the home page shows the App Store badge in two sections, the
  hero and the download section, as it already does with Google's.
