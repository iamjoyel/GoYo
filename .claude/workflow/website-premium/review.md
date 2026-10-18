# Website: from "coming soon" to a download page: review

Phase 6 artifact · branch `feat/website-premium` (on `main` @ `9cb859b`), reviewed at `d697d81`, fixes after

## 1. Stage A (fresh subagent, diff vs plan)

A fresh reviewer read `origin/main..HEAD` against the design and plan. It first returned **fail** (2 Major).

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Major | Hero task D2 was half done: no `hero-trust` line, and the subline was unchanged. | **Deviation, recorded.** design-taste-frontend bans trust strips inside the hero (max 4 text elements); the trust facts became the Why GoYo band directly below. The subline already names map, plans and travellers in 19 words; adding check-ins breaks the 20-word cap. |
| 2 | Major | "Opening hours, entry cost and ratings on every spot": most GoYo places have no hours (`CODEBASE_MAP`). | Fixed: "Ratings, entry cost and opening hours where known". (The Play listing overclaims the same way; flag it to the owner.) |
| 3 | Minor | "The trip planner… works anywhere": plans are built from approved GoYo places, and Quick build's Wikidata extras sit within 8 km of them. | Fixed: the map, offline mode and routing work anywhere; plans are fullest where GoYo's collection is. JSON-LD resynced. |
| 4 | Minor | The publisher should be GoYonders (the Play developer name). | **No change.** The privacy policy names GoYo as the data controller, and the WebSite block says GoYo; GoYonders is the Play account name. |
| 5 | Minor | Primary nav labels were changed without being planned (Experience/Download dropped, Features re-pointed). | Fixed: the labels and targets are restored as on `main`. Only the CTA (→ Play) and the home menu's FAQ (→ `#faq`) change. The footer keeps its links and adds Get the app, contact and the trademark line. |
| 6 | Minor | D5: no larger desktop `.story-body`. | **Deviation, recorded.** `--fs-lead` already reaches its 20px cap at desktop. The density came from the points lists and less chapter height instead. |
| 7 | Minor | The footer's `mailto:` link was ~20px tall. | Fixed: 44px target. |
| 8 | Minor | "Encrypted with a key unique to each conversation" can read as end-to-end without the FAQ's caveat. | Fixed: "Messages encrypted in transit and in storage" (Showcase, About). The FAQ says plainly that chat is not end-to-end. |
| 9 | Minor | No Google Play trademark line. | Fixed: "Google Play and the Google Play logo are trademarks of Google LLC." in the footer. |
| 10 | Nit | The details heading kept its "And". | Kept: it reads as the continuation it is. |
| 11 | Nit | Why GoYo is one column on phones, not 2×2. | Kept and recorded: at 390px two columns of sentences are cramped. |
| 12 | Nit | The card headline touched the hiker, and its alt text was wrong. | Fixed: headline 104→92px, so the figure stands clear, and the alt text describes the photo correctly. |
| 13 | Nit | A stale doc comment on ExploreDemo. | Fixed. |
| 14 | Nit | `seo.test.js` gaps: no page count, a marketing page could downgrade silently, `downloadUrl` unchecked. | Fixed: all three (70 tests). |
| 15 | Nit | B1 planned a WebP badge too. | Kept: the PNG is 7.8 kB. |

Plan deviations, in one place:
- D landed as one commit.
- The social card is rendered by headless Chrome (`scripts/social-card.mjs`) for the site's fonts.
- Legal pages keep the icon card.
- The Explore demo gained `browse`.
- The home `<title>` became descriptive.
- Items 1, 6, 10, 11 and 15 above.

**After fixes: no critical or major findings remain. Stage A: pass.**

## 2. `/code-review` (high)

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Minor | `App.jsx`: the skip link still targeted `#experience`, so it jumped past the new Why GoYo band. | Fixed: it targets `#why`. |
| 2 | Minor | `index.html`: the two JSON-LD blocks named one publisher two ways (GoYo, GoYonders). | Fixed: GoYo in both. |
| 3 | Minor | `Download.jsx`: on phones the QR card was a reveal whose observer could never fire (`display:none`). | Fixed: a plain element. |
| 4 | Minor | `ExploreDemo.jsx`: `BROWSE` took `SEQUENCE.slice(0, 6)` by index. | Fixed: a named `OPEN` list shared by both loops. |
| 5 | Nit | `scripts/social-card.mjs` defaults to the Windows Chrome path. | Kept: dev-only, and `CHROME=` overrides it. |

**No critical or major findings.**

## 3. Verification

| Check | Result |
|---|---|
| `npm run lint` | clean |
| `npm test` | 6 files, **70 passed**: the baseline's 20, plus prerender helpers (5), server render of all 7 pages (10), FAQ ids and full JSON-LD coverage (4), and heads of all 7 pages plus app data (31). |
| `npm run build` | OK: 7 entries, 7 pages prerendered (home 64 kB of markup). |
| `npx wrangler deploy --dry-run` | OK. `vite.config.js` and `wrangler.jsonc` are unchanged vs `main`. |
| Audit, 7 pages × 390/768/1280/1440 | 0 console messages, 0 horizontal overflow, 0 tap targets under 44px (the footer FAQ link is fixed), 0 images without alt. |
| Links | All 200, including the Play listing, reached from the nav, hero, How it works, About, the boarding pass and the footer. The QR code decodes (jsQR, independent of the generator) to the listing URL. |
| Hydration, development React, 7 pages × phone and desktop | **0 warnings, 0 root re-creations**, with motion on and with `prefers-reduced-motion`. Under reduced motion no phone or pass is left tilted by a server transform. |
| Hydration, production build | 14/14 clean. |
| Nav | `/#download` from `/faq` and a reload mid-page both firm the capsule after hydration. |
| Reveal token | Rises from 12px (phone) and 24px (desktop) to exactly 0, monotonically. |
| No JavaScript | Headline, all 15 reveals, word reveals, pass and badge are shown; the closed menu and the off-screen story screens (`1,0,0,0,0`) stay hidden. |

### Lighthouse, mobile, `vite preview`, median of 3, against `main` served side by side

Default **simulated** throttling:

| Page | LCP `main` → new | Perf | A11y / BP / SEO | CLS |
|---|---|---|---|---|
| Home | 3.87 → **3.56 s** | 85 → 85 | 100 / 100 / 100 | 0.004 → 0 |
| How it works | 3.85 → **3.64 s** | 85 → 87 | 100 / 100 / 100 | 0 |
| FAQ | 2.76 → **2.58 s** | 93 → 94 | 100 / 100 / 100 | 0 |

**Applied** throttling (`--throttling-method=devtools`: slow 4G and 4× CPU, for real):

| Page | LCP `main` → new | Perf | TBT `main` → new |
|---|---|---|---|
| Home | 4.83 → **3.60 s** | 48 → 54 | 1065 → 1998 ms |
| How it works | 4.35 → **2.65 s** | 57 → 68 | 808 → 1318 ms |
| FAQ | 3.31 → **2.38 s** | 79 → 86 | 318 → 365 ms |

**What the numbers mean:**
- **TBT rose, but total main-thread work did not.** Home measured 16.8 s on `main` and 16.6 s
  now (4×); How it works, 12.6 s and 12.9 s. Hydration's long tasks now run after first paint,
  and TBT counts only those. On `main` the same render work came before anything painted, so
  TBT never counted it.
- **Simulated LCP can't credit prerendering on localhost.** It charges every request that
  finished before the observed paint, as the `website-prerender` review established. Home still
  misses 2.5 s in both modes. What remains is render-blocking CSS sharing the link with the JS
  and photos, and about 1 s of first-frame layout at 4×. Both predate this change.

## 4. Taste pre-flight (design-taste-frontend §14)

- **Design read:** a consumer travel-app download page for phone-first visitors, in the Daylight
  journal language. Preserve-redesign, dials 7/6/4.
- **Zero em-dashes in visible copy.** Legal text and `<head>` SEO strings are exempt, per the
  house rule.
- **One light theme and one accent** (teal), with the documented radius rule kept.
- **Hero: four text elements** (headline, subline, the badge with "See how it works", the iPhone
  note). The trust facts moved out into Why GoYo, as the skill requires.
- **No eyebrows, no split headers, and no duplicate CTA intent.** The nav and footer say "Get the
  app"; the badge is Google's artwork.
- **Six layout families:**
  - photo hero
  - hairline fact band
  - pinned story
  - bento, 4 cells for 4 items
  - FAQ beside a sticky heading
  - centred pass with the QR card
- **Bento diversity:** a photo, a marquee, a phone screen and a teal panel.
- **Only real material:** real screens and real
  photos. (The offline one cut from the Play capture was dropped in §6: it shows a deleted screen.) No invented numbers; the only figures are 150 m and the free price.
- **One marquee.** Motion reuses existing primitives, and reduced motion is honoured.

## 5. Known risks for the merge decision

- **Cloudflare Email Address Obfuscation.** It must be off before deploying. FAQ and the legal
  pages now ship email addresses in their HTML, and obfuscation would split those text nodes and
  fail hydration. This was carried over from the `website-prerender` review and is still
  unverifiable from here: the Cloudflare connector is not authorized.
- **Workers Builds command.** It must be `npm run build`, or the prerender never runs. The site
  still works then, just without the prerender.
- **The iPhone note promises an iOS version.** The owner confirmed it is planned. Remove the note
  if that changes.
- **Copy accuracy is checked against the Play listing as of 2026-10-17.** If the listing
  changes, `lib/faq.js`, `Showcase.jsx` and `WhyGoyo.jsx` change with it.

## 6. Correction after review (2026-10-18): the offline claims

The copy for the offline chapter, the Why GoYo fact and the `where`/`features`/`offline` FAQ
answers came from the Play listing, and the listing is out of date. The offline-area downloader
and offline A* routing were deleted in `fd0b158` (2026-09-12, from 1.0.0+34), so "download an
area… route-finding keeps working offline" promised a feature the app no longer has. Here the
site follows the code, not the listing.

What the copy says now, each item checked in `flutter_app/lib`:
- map areas already viewed still paint (`TileCache` / `DiskCacheTileProvider`)
- the last place list still paints (`ApiCache`, persisted)
- a saved trip opens with no connection (`LocalItineraryStore`)
- out-of-range check-ins queue and sync later (`OfflineVisitQueue`)
- Nearby Chat messages GoYo users over Bluetooth, with no internet (`mesh_service.dart`)
- planning a new trip and route-finding need a connection (the app's own Help FAQ says the same)

The `offline` screen (cut from `goyo_screenshot_4_offline.png`) showed the deleted Offline maps
screen. It is removed from `public/screens` and `screens.json`; both story chapters now show the
real `explore-dark` capture. `faq.test.js` now fails if an FAQ answer offers an area download
or "offline maps/mode" again.

Still open, for the owner: the Play listing's offline paragraph and its three offline
screenshots (`goyo_screenshot_4_offline.png`, `goyo_tablet10_3_offline.png`,
`goyo_tablet7_4_offline.png`) show the deleted feature. Until the listing changes, the site and
the listing disagree on this one point, and the site is the one that is right.

## 7. Follow-up (2026-10-18): the owner's Play link, and a QR code on computers

The owner asked for their share link on every Google Play button for phones and tablets, and a
QR code for downloading on Windows.

- `PLAY_STORE_URL` is now `…?id=com.goyonders.goyo&pcampaignid=web_share`.
  `StoreBadges.test.js` pins it and checks that no other file spells out a Play address. The
  JSON-LD follows it (`seo.test.js`). The QR SVG was regenerated, and jsQR reads it back
  exactly at 180 and 400px.
- **`PlayLink`** is now every Google Play button: the badges, the nav's "Get the app" and the
  footer's "Get the app".
  - It is a real link, which is all phones, tablets and no-JS visitors get.
  - On a computer (`(hover: hover) and (pointer: fine)`: Windows, and Mac or Linux alike) it
    raises **`InstallQr`** instead. That is a card with the QR code, "Open Google Play here"
    (for Play's own install-to-device) and the iPhone note.
- **The card:**
  - It lives in `<body>`, out of reach of the transformed and clipping ancestors.
  - It sits below the button, or above it, or beside it when there is room for neither, and is
    clamped on screen. It unfolds from the button's side.
  - Escape, a press outside, or a resize closes it. Tab past its end, or Shift+Tab before its
    start, closes it and returns focus to the button.
- **The static QR card by the boarding pass** now shows only on computers (pointer-based), and
  at 168px.

| Check | Result |
|---|---|
| lint · `npm test` · build · `wrangler --dry-run` | clean · **74 passed** · 7 prerendered · OK |
| Install paths: 6 buttons on a 1440px computer, plus phone (390) and tablet (820, 1180) taps | **21/21, twice.** Computers: card in view, QR loaded, focus inside, no new tab, `aria-expanded`, Escape / outside / Tab / Shift+Tab / toggle. Touch: no `preventDefault`, and the new tab opens the new URL. |
| Hydration, development React, 7 pages × phone + desktop | Motion on: clean. Reduced motion: clean in 5 of 7 sweeps. Twice, desktop home left 2 reveals at opacity 0 after the scripted scroll, with no console messages and no re-render. **Not reproduced** in 6 dedicated runs, so the elements could not be named. It looks like an observer race under load, not this change (reveals are untouched), but that is unproven. |
