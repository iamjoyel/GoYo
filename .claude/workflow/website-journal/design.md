# Website "Daylight journal" redesign, mobile-first: design

Phase 1 artifact · approved by the user in plan mode on 2026-09-26 · branch `feat/website-journal`
· worktree `O:\GoYo App\.worktrees\website-journal`

## Problem

goyonders.com is the page Play testers, share links and search land on, mostly on phones. It
reads as a dark sci-fi launch page that was built desktop-first:

- A Three.js globe hero.
- A pinned 3D phone showing hand-built HTML mock screens (`components/phone/*` plus 1,027 lines of
  `phone.css`).
- A light "Features" section that flips the theme mid-page.
- A 966 KB (261 KB gzipped) home bundle.

Its phone layout has needed three fixes (`cec3881`, `2fc88e0`, `05b7046`), and at 758px the showcase
caption still overflows the viewport. The copy carries 96 em-dashes and several templated patterns:
"Field notes" / "Final boarding" eyebrows, a "03 waypoints ahead" scroll cue, numbered waypoints, six
equal cards and a fake barcode. `Nav.jsx` and `Showcase.jsx` both use `window` scroll listeners.

The user asked for a premium, animated redesign built with the design-taste-frontend skill (and
apple-design for motion, per the house UI rule). It must be responsive, with the phone layout as
the primary design.

## Approach

**Daylight journal, light only, mobile-first.** The user chose each of these in plan mode.

- Design read: a visual overhaul of a consumer travel-app launch site, in a daylight editorial
  journal language that is photo-led and thumb-first.
- Dials: `DESIGN_VARIANCE 7` (asymmetry only at ≥1024px) · `MOTION_INTENSITY 6` ·
  `VISUAL_DENSITY 3`.
- Stack:
  - native CSS tokens, written phone-first with `min-width` queries at 640/768/1024/1280
  - Motion (`motion/react`) via `LazyMotion` plus `MotionConfig reducedMotion="user"`
  - self-hosted Unsplash photos, each with a portrait and a landscape crop
  - real app screenshots in a CSS `DeviceFrame`
- Palette:
  - page `#F6F8FB`, surface `#FCFDFE`, ink `#0F1B3B`, muted `#5C6678`, line `#E3E8F0`
  - one accent, teal: `#0C7268` for text, `#4EE2D6` for fills
- Type: self-hosted Bricolage Grotesque Variable for display and Inter Variable for body.
- Radii: 20px for photos and cards (the app's `GoYoRadius.card`), full pill for controls, 44px for
  the device frame.
- Motion:
  - default spring is critically damped (`bounce 0, duration 0.5`)
  - reveals use `[0.16,1,0.3,1]` over 0.7s, with 12px travel on phones
  - no `window` scroll listeners; use `useScroll` / `useInView` instead
  - pointer effects run only on `(hover: hover) and (pointer: fine)`

Rejected:
- **Night route** (keep the dark brand, cinematic): the user chose light.
- **Polish what's there**: it leaves the mock screens and the globe's weight in place.
- **Tailwind v4**: it would churn about 2,700 lines of working CSS and put a plugin into
  `vite.config.js`, which `wrangler deploy` parses (a known silent-deploy-failure trap).

### Page composition: phone first, then ≥1024px

- **Nav:**
  - A 56px light-glass capsule with a safe-area inset.
  - The menu card unfolds from its trigger and keeps every focus, Escape and outside-tap rule
    from the current `Nav.jsx`.
  - `variant="page"` replaces `PageNav`.
- **Hero:**
  - Phones: a full-bleed portrait photo at `100svh`, with a scrim and "Plan it. / Go see it." in
    two lines. The 18-word subline reads "Find spots worth the detour, plan every day with real
    travel times, and meet travellers heading your way." Below it are the store badges and a
    "See how it works" link to `/how-it-works`.
  - Desktop: a landscape crop, plus the real Explore screen overlapping the bottom-right edge.
- **Showcase `#experience`** (a reusable `StoryScroll`):
  - Phones: three stacked chapters with no pinning. A dashed teal route line in the left gutter
    draws with scroll, and each stop's dot fills.
  - ≥1024: a sticky split. `useInView` picks the chapter, and screens slide in on a spring.
- **Details `#features`:**
  - Phones: a 6-card CSS scroll-snap rail at 84vw, with no dots or arrows.
  - ≥768: a 2-column grid. ≥1024: an asymmetric bento.
  - Visual cells: the check-in screen crop, the 3D category pills (the page's one marquee), an
    Unsplash photo, and the real dark-theme screen.
- **Download `#download`:**
  - A paper boarding pass with a `LogoMark` stub. It is vertical on phones and tilts on fine
    pointers at ≥768.
- **Footer:**
  - Phones: a 2-column link grid with 44px rows. ≥768: a single row.
- **Bot:**
  - Restyled to the light theme and safe-area aware.
  - The Three.js avatar mounts lazily after `requestIdleCallback`.
- **Sub-pages:**
  - About: a photo header, then sections with sticky titles at ≥1024.
  - How it works: `StoryScroll` with four stages.
  - FAQ: a `<details>` accordion in three clusters, with question and answer text unchanged.
  - Legal: a document layout with a contents list, collapsible on phones and sticky on desktop.
    Legal wording is untouched.

## Scope

**In:**
- All 7 pages.
- New tokens, fonts, Motion, photos and screens.
- An em-dash sweep of every visible marketing string, including `botBrain.js`.
- Removing the globe, `PhoneRig`, `components/phone/*`, `phone.css` and `showcaseProgress`.

**Out:**
- The wording in `lib/legalContent.js` (it is kept in sync with `legal_pages.dart`).
- Everything in `<head>` except the fonts link, the viewport and `theme-color`: meta, OG,
  canonical, JSON-LD, sitemap and robots.
- Store URLs and the `LAUNCHED` flag.
- The logo artwork.
- New sections or features, testimonials and logo walls.
- `vite.config.js` and `wrangler.jsonc`.

## Touched surfaces

**Website only**, under `GoYo website/frontend/`:
- `src/styles/`, `src/components/`, `src/pages/`, `src/entries/`, `src/lib/motion.js`
- the 7 `*.html` files
- `package.json`
- `scripts/optimize-images.mjs`
- `public/photos/`, `public/screens/`
- `PHOTO_CREDITS.md`

## Data & API changes

None. The site makes no backend calls.

## Risks & unknowns

- **Wordmark contrast:** the teal wordmark on off-white may read faint. I'll show it in context at
  the first checkpoint and won't recolour it without the user's approval.
- **Connect screenshot:** it needs seeded local data (emulator, debug build and `dev_sqlite.py`).
  Real profiles are never used; the fallback is a screenshot the user supplies.
- **Photos:** they need the user's approval as a contact sheet before download.
- **Emulator host:** 8 GB RAM, so one emulator at a time, stopped before any Gradle build.
- **Feature copy:** kept as written ("Google and Apple sign-in", "Five days, planned in five
  taps"). The user flags anything stale.
- **Phone performance budget:** LCP < 2.5s, CLS < 0.1, initial JS ≤ 90 KB gzipped, hero photo
  ≤ 120 KB, and `three` never in the initial chunk.
