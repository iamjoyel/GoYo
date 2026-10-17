# Website: from "coming soon" to a download page: plan

Phase 3 artifact · design: `design.md` (approved with the owner's three answers) · paths are
relative to `GoYo website/frontend/`.

## Baseline (phase 2, `feat/website-premium` = `main` @ `9cb859b`)

`npm run lint` clean · `npm test` 3 files, 20 passed · `npm run build` OK · `npx wrangler deploy
--dry-run` reads 129 files. The live site has 0 console errors, 0 overflow at 390/768/1280/1440,
and all 62 links return 200.

## Execution note

As in `website-prerender`, the tasks share seams (the chapter data, StoreBadges, the heads), so
they are built in this session in order and committed per group. Review:
- stage A is a fresh subagent reading the diff against this plan, at the end;
- stage B is my own fit check per task;
- then `/code-review`.

Browser checks run one at a time, with puppeteer-core in the installed Chrome.

## A · Port the prerender (from `claude/laughing-leakey-c63a9c`)

**A1** Cherry-pick `152e19f` (prerender helpers and their tests, plus the vitest include).
- Verify: `npm test` → 25 passed.

**A2** Cherry-pick `6148fa0` (`mount()`, entries, Nav guard, `server-render.test.js`, vitest JSX
runtime). `main` changed `Nav.jsx`, so resolve keeping `main`'s Nav and the `useState(false)`
guard.
- Verify: `npm test`. The server-render test may fail on new components; Task A5 fixes those.

**A3** Cherry-pick `c31e059` (Reveal travel token, `data-reveal`, the `(scripting: none)` block).
Resolve the `tokens.css` and `index.css` tails.
- Verify: `npm test`, `npm run lint`.

**A4** Cherry-pick `806aafb` (`scripts/prerender.mjs`, and `package.json` `build`).
- Verify: `npm run build` prerenders 7 pages.

**A5** Hydration-safe reduced motion.
- `hooks/usePrefersReducedMotion.js`: `useSyncExternalStore`, server snapshot `false`.
- Use it in place of Motion's `useReducedMotion` wherever it changes *rendered* style: `Hero`,
  `LivePhone`, `ParallaxMedia`, `StoryScroll`, `Download`, `Features` `RailCard`.
  `useDemoLoop` uses it only in effects; leave that alone.
- Add `.word > span` (`WordReveal`) to the no-JS rule.
- Verify: `npm test`, and later the dev-React sweep with reduced motion.
- Commit: `fix(website): reduced motion that hydrates; word reveals shown without JS`.

## B · A real way to install

**B1** Download Google's official badge (owner approved): the `en_badge_web_generic.png` (646×250)
from `play.google.com/intl/en_us/badges/static/images/badges/`. Trim its built-in padding, and
write `public/badges/google-play.webp` at 2× for 56px tall, plus a PNG fallback.
- Verify: open the image.

**B2** Generate the QR once: `npx --yes qrcode@1.5.4 -t svg` for the listing URL
(`?id=com.goyonders.goyo`), saved as `public/badges/google-play-qr.svg`.
- Verify: decode it back with a second tool (puppeteer + the browser's `BarcodeDetector`, or a
  check by eye at scale).

**B3** `StoreBadges.jsx`: one live link to `PLAY_STORE_URL` using the official badge image
(`alt="Get it on Google Play"`, `rel="noopener"`, `target="_blank"`). Drop `LAUNCHED`, the Apple
glyph and the coming-soon branch.
- Variants: `hero`, `pass` and `plain`.
- `IosNote`: "On iPhone? The iOS version is on its way."
- Export `PLAY_STORE_URL`, for the nav and the JSON-LD test.

**B4** `Nav.jsx`: "Get the app" → `PLAY_STORE_URL` (opens a new tab), in both the inline CTA and
the menu. Make the FAQ link's tap target ≥44px wide.
- Verify: lint, plus the audit's small-target check.
- Commit: `feat(website): the Google Play badge is a live link, everywhere`.

## C · Say only what is true

**C1** Fix the copy:
- `Download.jsx` sub: Android-only and the iOS note.
- `HowItWorksPage` and `AboutPage` CTA rows.
- `lib/faq.js`: platforms; new "Does it work offline?", "Where does GoYo work?" and "Are my chats
  private?"; the coverage answer.
- `faq.html` JSON-LD, kept identical to `faq.js` (`faq.test.js`).
- `lib/botBrain.js`: the 3 platform answers.
- `Showcase` "Five days, planned in five taps" and `Features` "Google and Apple sign-in" removed.
- No em-dashes in visible copy.
- Verify: `npm test` (`faq.test.js`), and a grep for `iOS and Android|coming soon|Apple sign` is
  empty outside legal text.
- Commit: `fix(website): say what is true: Android now, iPhone later`.

## D · The home page's argument

**D1** The offline screen asset. From `goyo_screenshot_4_offline.png` (repo root), crop
`{left:205, top:478, width:670, height:1426}`. Write `public/screens/offline-{400,670}.{avif,webp}`
with the pipeline's settings (AVIF q50 e6, WebP q74 e5) and add `"offline": [400, 670]` to
`lib/screens.json`.
- Verify: `media.test.js`, and the image opens.

**D2** `Hero.jsx`:
- The subline names the product: map, day-by-day plans, check-ins, meeting travellers.
- Trust line `hero-trust`: "Free · No ads · No third-party trackers".
- `IosNote` under the badge.
- Desktop phone unchanged.

**D3** New `WhyGoyo.jsx` (`#why`). Four verified points, each with an icon, a short title and one
line:
- Real roads, real travel times.
- Works with no signal.
- Check-ins verified on the spot (GPS within 150 m).
- Free, with no ads or trackers.

It is a 2×2 grid on phones and 4-up from 1024. Insert it after the Hero in `App.jsx`, and point
the skip link at the main content.

**D4** `Showcase.jsx` chapters, reordered to the visitor's journey. Each gets a `points` list
(2–3 specifics):
1. **Explore more** (explore demo): famous sights and traveller-added spots; filters; hours,
   entry cost, ratings.
2. **Plan your next adventure** (itinerary demo): Quick build for a day; the trip builder for
   multi-day road trips; drag to reorder; hand off to your maps app; the upcoming trip on the
   home screen.
3. **Travel and earn XP** (check-in demo): GPS confirms you're there; XP, levels, photos.
4. **Keeps working with no signal** (offline still): download an area; check-ins sync later;
   Bluetooth messages to nearby GoYo users.
5. **Connect with travellers** (connect demo): interests, languages, distance; hello, then chat;
   encrypted in transit and in storage; report or block.

**D5** `StoryScroll.jsx` renders `points` as a `<ul class="story-points">`. Desktop CSS: a larger
body size, fuller chapter text, and less dead height per chapter (`min-height`), so the pinned
phone sits beside content.
- Verify: frames at 1440 and 390.

**D6** `Features.jsx` trimmed to the details that still earn a slot:
- add a spot (marquee)
- trips remembered (photo)
- notifications ("One inbox", now with phone push)
- night mode (`explore-dark`)

Remove the `level` card (now its own chapter) and `signin`. Retitle the section "The details
that make it stick." The icons import is trimmed to match.

**D7** New `HomeFaq.jsx` (`#faq`): five Q&As from `lib/faq.js` by id (`free`, `platforms`,
`where`, `offline`, `chats`) in native `<details>`, plus "All questions →" `/faq`. No JSON-LD
here; it stays on `faq.html`.

**D8** `Download.jsx`:
- Heading kept.
- New sub: "Free on Android. Your first itinerary takes about a minute."
- The pass carries the live badge.
- At ≥1024 a QR card beside it: "Scan to install on your phone", using the QR SVG with
  `alt="QR code for GoYo on Google Play"`.
- `IosNote` below.

**D9** `Footer.jsx`: a "Get it on Google Play" link and `contact@goyonders.com`. The nav and footer
in-page links gain "FAQ" → `#faq` on home.
- Commits: `feat(website): why-GoYo strip and a five-chapter story`, then
  `feat(website): home FAQ, QR download card and footer contact`.

## E · Sharing and search

**E1** The social card `public/og/goyo-card.jpg` (1200×630, under 120 kB), generated once by
`scripts/social-card.mjs`. It uses the hero photo, a navy scrim, the wordmark, "Plan it. Go see
it." and "Free on Google Play". The text is set by an SVG overlay in Bricolage and Inter, using
the fontsource files.

**E2** All 7 heads:
- `og:image` and `twitter:image` → the card.
- `og:image:width`, `height` and `alt`.
- `og:image:type`.

`index.html` gains `MobileApplication` JSON-LD (name, operatingSystem Android, applicationCategory
TravelApplication, offers 0, `installUrl`/`downloadUrl` = the Play URL, publisher GoYonders). No
rating. Review titles and descriptions; the descriptions mention Android.

**E3** A test, `src/lib/seo.test.js`. Every HTML page has a title, a description, a canonical,
`og:image` resolving to an existing `public/` file, and `og:url` equal to the canonical. Home's
JSON-LD is valid JSON with the Play URL equal to `PLAY_STORE_URL`.
- Commit: `feat(website): social card, app structured data, and head checks`.

**E4** Wordmark at display size: `public/goyo-wordmark-deep.png` stays as the master. Add
`goyo-wordmark-deep-200.png` (about 200×84, for up to 3×26px). `Logo.jsx` uses it with the
correct `width`/`height`.
- Verify: it looks identical in the nav at 1× and 3×.

## F · Verify (no commit)

- `npm run lint`, `npm test`, `npm run build` (7 prerendered), `npx wrangler deploy --dry-run`.
- The audit script on `vite preview` at 390/768/1280/1440 on all 7 pages: 0 console errors,
  0 overflow, small targets reported, every link 200, the Play URL 200.
- Scroll-frame sheets of home at 390 and 1440, judged by eye.
- The dev-React hydration sweep with reduced motion on and off: 0 warnings.
- No-JS screenshots of home.
- Lighthouse mobile (simulated and devtools) on home, how-it-works and faq, against `main`'s build
  served side by side.

## G · Records

`CODEBASE_MAP.md` §5, `review.md`, the memory note `goyo-website-journal`.
- Commit: `docs(website): premium pass and review record`.
