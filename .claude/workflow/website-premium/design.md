# Website: from "coming soon" to a download page: design

Phase 1 artifact · 2026-10-17 · branch `feat/website-premium` (from `main` @ `9cb859b`), worktree
`.claude/worktrees/cranky-pike-470859`

## Problem

GoYo went live on Google Play this week (`com.goyonders.goyo`, publisher GoYonders). goyonders.com
still cannot produce a single install. Every store badge is a non-clickable "Coming soon" tile,
and "Get the app" scrolls to the same tiles. The site also says things that are no longer true or
were never verifiable, and it leaves out the product's strongest selling points.

### Audit of the live site (2026-10-17)

The audit covered all 7 pages at 390, 768, 1280 and 1440 px, with full-page captures plus scroll
frames as a visitor sees them.

**Works well. Keep it:**
- The photo-led hero, and the "Plan it. Go see it." headline.
- Real app screens, with in-phone demos (`components/demos/`).
- The light Daylight-journal palette and type.
- The boarding-pass CTA, the chat bot, and the reduced-motion handling.

**Technically clean:** 0 console errors, 0 horizontal overflow, and all 62 links return 200.

| # | Finding | Where |
|---|---|---|
| A1 | **No path to install.** `StoreBadges` has `LAUNCHED = false`, so both badges are non-clickable "Coming soon" tiles. Nav "Get the app" leads to the same dead end. | `StoreBadges.jsx`, `Nav.jsx`, `Download.jsx` |
| A2 | **False availability claims.** These say "Free on iOS and Android" or "coming soon to the App Store and Google Play". There is no App Store listing (the bundle lookup returns 0 results). | Download, How it works, About, FAQ (`faq.js` plus the JSON-LD in `faq.html`), bot (`botBrain.js` ×3) |
| A3 | **Claims that can't be backed up.** "Five days, planned in five taps." "Google and Apple sign-in": the Android app signs in with Google only. | `Showcase.jsx`, `Features.jsx` |
| A4 | **The strongest differentiators are missing.** The Play listing leads with these; the site never mentions any of them: offline mode (download an area; map, spots and routing with no signal; check-ins sync later; Bluetooth messaging to nearby GoYo users), GPS-verified check-ins (within 150 m), "free, no ads, no third-party trackers", and Quick build vs the multi-day trip builder. | home |
| A5 | **Weak or misplaced sells.** "Sign in, skip passwords", "Night mode for night buses" and "One inbox for the road" take bento slots that better reasons to download should have. | `Features.jsx` |
| A6 | **The desktop story is sparse.** A pinned phone sits beside long empty runs with 14px body copy. It reads as unfinished at 1440. | `StoryScroll` (desktop) |
| A7 | **No reassurance near the decision.** There is no FAQ on the home page, no "where does it work", and no platform note by the CTA. | home |
| A8 | **Desktop visitors can't act.** The app is phone-only, and there is no QR code or "send to phone" path. | Download |
| A9 | **Weak social previews.** `og:image` and `twitter:image` are the 512px square icon under `summary_large_image`. There is no `og:image:alt` or size, and no app structured data. | all 7 `*.html` heads |
| A10 | **LCP of about 3.6–3.8 s.** The page renders on the client. The prerender exists on `claude/laughing-leakey-c63a9c` (unmerged; real-network LCP −0.9 s). The nav wordmark is a 909×382 PNG (66 kB) drawn about 26px tall. | build, `public/` |
| A11 | **A small tap target.** The "FAQ" nav link is 31×44. | `Nav.jsx` |

## Approach

**Keep the Daylight-journal design system, and rebuild the home page's argument around the
download.** The palette, type, radii, motion presets, photos and real screens all stay. The
visual language is recent, chosen by the owner, and consistent; what fails is the *content and
the CTA*, not the look. The premium lift comes from:
- a clearer order (problem → product → proof → reassurance → action),
- denser and better-composed feature sections at desktop width,
- a real, prominent store CTA,
- the strongest true claims.

**Home, in order.** Each section earns its place; nothing is added for length.
1. **Hero.**
   - Keep "Plan it. Go see it." Tighten the subline so it names what GoYo does.
   - Primary CTA: **Get it on Google Play** (live link). Secondary: "See how it works".
   - A small trust line: "Free · No ads · No third-party trackers".
   - A platform note for iPhone (see Questions).
   - Desktop keeps the live check-in phone.
2. **Why GoYo**, a 4-point strip of verified facts:
   - real roads and real travel times
   - works with no signal
   - check-ins verified on the spot
   - free, with no ads or trackers
3. **Plan your next adventure.** The itinerary demo. Two ways in:
   - **Quick build**: name a place, choose your hours, get a day.
   - **Trip builder**: dates, pace, travel mode, who's coming → a multi-day road trip, per-day
     times, drag to reorder, hand off to your maps app.
   - The upcoming trip waits on the home screen, and saved trips work offline.
4. **Explore more.** The map demo. Famous sights and traveller-added spots; filters for category
   and minimum rating; opening hours, entry cost and ratings on every spot. The category marquee
   stays, along with "add a spot" (each is reviewed before it goes live).
5. **Travel and earn XP.** The check-in demo. GPS confirms you're there (within 150 m); earn XP,
   level up, add photos.
6. **Keeps working with no signal** (new). The real "Offline maps" screen, cropped from the Play
   capture `goyo_screenshot_4_offline.png`: download an area; map, spots and routing offline;
   check-ins sync later; message nearby GoYo users over Bluetooth.
7. **Connect with travellers.** The Connect demo:
   - Filters for interests, languages and distance; say hello, chat once you've both connected;
     report or block anyone.
   - Chat is described honestly as **encrypted in transit and in storage**. The site must never
     say end-to-end: `CODEBASE_MAP` records that Connect uses recoverable encryption so reported
     messages can be moderated, and the FAQ says so plainly.
8. **FAQ.** Five questions with native `<details>`, linking to the full FAQ: is it free; phones
   and platforms; where it works; offline; are chats private and safe.
9. **Final CTA.** The boarding pass, with the live Play badge and, at ≥1024px only, a **QR code**
   to the listing. The iPhone note sits here too.

**Desktop composition (A6).** Story chapters get a larger type scale, a short list of concrete
specifics under each body, and less dead height, so the pinned phone sits beside content instead
of space. The phone layout is unchanged in structure, and stays the primary design.

**Every page.**
- Store copy is corrected everywhere, including the bot.
- How it works gains the offline step.
- FAQ: new answers for availability, offline, coverage and chat privacy, with the JSON-LD kept in
  sync (`faq.test.js` pins it).
- About and the footer: a "Get it on Google Play" link and the contact email.
- Nav: "Get the app" goes **straight to the Play listing**, and the FAQ link gets a 44px target.
- Legal pages: wording untouched (it is synced with `legal_pages.dart`).

**SEO and sharing (A9).**
- A 1200×630 social card built from the real hero photo, wordmark and headline. It is a static
  file generated once with `sharp` (already a devDependency).
- `og:image`, `og:image:width`, `height` and `alt` on every page, plus `twitter:image`.
- `MobileApplication` JSON-LD on home: Android, TravelApplication, free, with the Play URL as the
  install link. **No rating or download count.**
- Titles and descriptions are reviewed per page. Canonicals and robots are unchanged.

**Performance (A10).**
- Port the build-time prerender (see Questions).
- Serve the wordmark at display size: the same artwork, about 8 kB instead of 66 kB.
- New images go through the existing AVIF/WebP pipeline. Nothing new loads at runtime.

**Rejected:**
- **A new visual direction** (dark or cinematic). The owner chose light Daylight journal four weeks
  ago, and the problem is content and CTA, not style.
- **Testimonials, ratings or download counts.** There are none to cite truthfully. (The listing
  shows "10+ downloads", which would hurt.)
- **A platform-sniffing redirect.** A plain link is simpler and works everywhere.
- **A QR library at runtime.** The QR is a static SVG generated once.

## Scope

**In:** `GoYo website/frontend/` only, covering home, How it works, FAQ, About, the footer, the
nav, the bot's answers, the heads of all 7 HTML pages, `public/` assets (social card, offline
screen, wordmark size, store badge, QR), and the prerender port if chosen.

**Out:**
- The app, backend, admin, database and Cloudflare settings.
- Legal wording.
- New photography (the Scotland set stays).
- New feature claims beyond the Play listing and the code.
- The three.js bot.

## Touched surfaces

Website only. Key files:
- `App.jsx`, `Hero.jsx`, `Showcase.jsx`/`StoryScroll.jsx`, `Features.jsx`, `Download.jsx` and
  `StoreBadges.jsx`
- New: `WhyGoyo`, `Offline` and `HomeFaq` components
- `Nav.jsx`, `Footer.jsx`, `pages/*.jsx`, `lib/faq.js`, `lib/botBrain.js`
- `styles/index.css`, the `*.html` heads, `public/`
- With the prerender: `lib/mount.js`, `scripts/prerender*.mjs` and `package.json` `build`

## Data & API changes

None. No backend calls are added; the site stays static.

## Risks & unknowns

- **iPhone status.** It decides the CTA's wording (Question 1).
- **Google Play badge.** Google's brand rules expect the official badge artwork, unmodified, for a
  live listing. That means downloading it once from Google's badge page (Question 2).
- **Prerender and new components.** `SmoothScroll` (Lenis), `LivePhone`, `WordReveal` and the demo
  loops must be server-safe. `server-render.test.js` and the dev-React hydration sweep check them.
  Cloudflare Email Obfuscation must be off before FAQ and the legal pages hydrate, from the last
  review.
- **Offline screen crop.** It comes from a Play graphic. Crop exactly to the screen, never the
  caption.
- **Lighthouse.** Simulated LCP on localhost can't credit prerendering. Applied throttling is
  reported alongside it, as last time.

## Decisions (owner, 2026-10-17)

1. **iPhone:** Android now, iPhone later. The Google Play badge is the only button, with a quiet
   line under it saying the iOS version is on its way.
2. **Badge and QR:** use Google's official "Get it on Google Play" badge, downloaded once from
   Google's badge page, plus a static QR SVG to the listing for desktop visitors, generated once.
3. **Prerender:** port it into this branch.

Design approved with these answers.
