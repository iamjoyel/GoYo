# Website "Daylight journal" redesign: plan

Phase 3 artifact · branch `feat/website-journal` · worktree `O:\GoYo App\.worktrees\website-journal`

All paths are relative to `GoYo website/frontend/` inside the worktree. Deps are installed (`npm ci`,
254 packages). Design: `design.md` in this folder (approved in plan mode, 2026-09-26).

## Phase 2 baseline: recorded 2026-09-26, GREEN

| Command | Result |
|---|---|
| `npm run lint` | clean, exit 0 |
| `npm test` | 2 files, **12 passed** (`showcaseProgress` 6, `botSnap` 6) |
| `npm run build` | success, 7 HTML entries; `main-*.js` **965.72 kB / gzip 260.96 kB** (three.js) |

Pre-existing warning, not a regression: `(!) Some chunks are larger than 500 kB`. This task set
should remove it (target: initial home JS ≤ 90 kB gzipped).

## Standing rules for every task

- **Skills:** `design-taste-frontend` sets the layout and aesthetic; `anthropic-skills:apple-design`
  sets motion, press feedback and materials.
- **CSS is written phone-first:** the base rules are the 360–430px layout, and larger layouts are
  added only with `@media (min-width: 640|768|1024|1280px)`. No `max-width` queries except the
  landscape-phone `(max-height: 500px)` rule.
- **Colours, radii, fonts, z-index and durations come from `src/styles/tokens.css`**, never inline
  literals.
- **Motion:**
  - Components use `m.*` (never `motion.*`), because `LazyMotion strict` throws on the full
    component.
  - No `window` scroll listeners.
  - Only `transform` and `opacity` animate.
  - Hover effects are wrapped in `@media (hover: hover) and (pointer: fine)`.
- **Touch targets:** at least 44×44px.
- **Copy:** no em-dashes in any visible string, `aria-label` or `alt`. `lib/legalContent.js` wording
  is never edited.
- **Protected files:** never touch `vite.config.js` or `wrangler.jsonc`. Keep every `<head>` meta,
  OG, canonical and JSON-LD line.
- **Verify command set:** `npm run lint && npm test && npm run build`, plus the browser check named
  in the task. Every browser check runs at **390×844 first**, then 768 and 1440.

---

## A · Foundation

### Task 1: Add dependencies
- **Files:** `package.json`, `package-lock.json`
- **Change:** `npm i motion @fontsource-variable/inter @fontsource-variable/bricolage-grotesque`
  · `npm i -D sharp`
- **Verify:** `npm ls motion sharp` resolves; `npm run build` passes.
- **Done when:** the four packages are listed in `package.json`.

### Task 2: Tokens stylesheet
- **Files:** `src/styles/tokens.css` (new)
- **Change:** a `:root` block containing:
  - **Palette:** `--page #f6f8fb`, `--surface #fcfdfe`, `--ink #0f1b3b`, `--muted #5c6678`,
    `--line #e3e8f0`, `--accent #0c7268`, `--accent-fill #4ee2d6`, `--accent-soft #e4f6f4`,
    `--navy-rgb 15 27 59`.
  - **Shadows:** `--shadow-sm` and `--shadow-lg`, both navy-tinted.
  - **Radii:** `--r-card 20px`, `--r-pill 999px`, `--r-device 44px`.
  - **Fonts:** `--font-display` (Bricolage Grotesque Variable) and `--font-body` (Inter Variable).
  - **Fluid type:** `--fs-hero: clamp(3rem, min(14vw, 15svh), 6.5rem)`, `--fs-h2`, `--fs-h3`,
    `--fs-lead`, `--fs-small`.
  - **Tracking:** `--track-display -0.03em`, `--track-h2 -0.02em`.
  - **Spacing:** `--gutter` (16 → 24 at 640 → 40 at 1024), `--section-y`, `--maxw 1280px`.
  - **Nav:** `--nav-h 56px`, `--nav-top 12px`.
  - **Z-index scale:** nav 100, menu 110, bot 160, skip 300, each with a comment.
  - **Motion:** `--ease-out cubic-bezier(.16,1,.3,1)`, `--dur-press 100ms`, `--dur-quick 200ms`.
- **Verify:** lint + build.
- **Done when:** the file imports cleanly and holds every value the later tasks name.

### Task 3: `Root` wrapper, fonts and shared motion presets
- **Files:**
  - new: `src/components/Root.jsx`, `src/lib/motion.js`, `src/hooks/useMediaQuery.js`
  - edited: `src/main.jsx`, `src/entries/*.jsx` (6)
- **Change:**
  - `Root` imports the fonts (the Bricolage `opsz` axis file if the package ships one), then
    `tokens.css` and `index.css`.
  - It renders `<StrictMode><LazyMotion features={domAnimation} strict><MotionConfig reducedMotion="user">`.
  - `motion.js` exports `EASE_OUT`, `SPRING` (`{type:'spring',bounce:0,duration:0.5}`),
    `SPRING_SLOW` (duration 0.9) and `reveal(i)`.
  - `useMediaQuery(q)` is built on `useSyncExternalStore`.
  - Entries render `<Root><XPage/></Root>`; `main.jsx` also imports `chatbot.css`.
  - `main.jsx` stops importing `phone.css`.
- **Verify:** build; `preview_start goyo-website`; every page loads with no console errors.
- **Done when:** all 7 pages render inside `Root`.

### Task 4: Media helpers, tested first (TDD)
- **Files:** new `src/lib/media.js` and `src/lib/media.test.js`
- **Change:**
  - Width constants: `PHOTO_WIDTHS = {landscape:[800,1400,2400], portrait:[480,800,1200]}`,
    `SCREEN_WIDTHS = [400,700,1000]`.
  - `srcSet(base, widths, ext)` returns a `"base-800.avif 800w, …"` string.
  - `slugify(text)` produces a lowercase kebab slug with list numbering and punctuation stripped.
  - `uniqueSlugs(texts)` appends `-2`, `-3`… to duplicates.
- **Verify:** write the tests first and paste the red run, then make them pass. The full
  `npm test` stays green.
- **Done when:** the new tests pass.

### Task 5: Image pipeline script
- **Files:** new `scripts/optimize-images.mjs`; `.gitignore` gains `assets-src/`
- **Change:** a Node ESM script using `sharp`. It imports its width constants from `src/lib/media.js`.
  - **Photos:** `assets-src/photos/<name>.jpg` becomes `public/photos/<name>-<w>.{avif,webp}` at 3:2,
    and `<name>-p-<w>` at 4:5. Each photo has a per-photo focus X for the portrait crop.
  - **Screens:** `assets-src/screens/<name>.png` becomes `public/screens/<name>-<w>.{avif,webp}`,
    without enlarging.
  - **Categories:** `../../flutter_app/assets/categories/3.0x/*.png` becomes
    `public/categories/<name>.webp`.
  - Quality settings: AVIF q50 effort 6, WebP q74.
- **Verify:** `node scripts/optimize-images.mjs` on sample input writes the expected files.
- **Done when:** the outputs exist and the hero AVIF at 800w portrait is ≤ 120 KB.

### Task 6: App screens
- **Files:** `assets-src/screens/*.png` (not committed) and `public/screens/*`
- **Change:**
  - Crop the device-screen region out of the repo's Play screenshots (`goyo_screenshot_1_explore`,
    `_2_itinerary`, `_3_checkin`; inner screen x≈205–875, y≈472–1920).
  - Capture `connect` and `explore-dark` from the emulator: `Medium_Phone_API_36.1`, windowed,
    running the Sep 25 `app-release.apk` as a **guest**. Use a demo-mode status bar, a GPS fix on
    Edinburgh, and `cmd uimode night yes` for the dark capture.
  - **If guest Connect shows any real person, stop and ask the user for a screenshot.**
  - Run the pipeline.
- **Verify:** view every output image.
- **Done when:** these exist in `public/screens/`: `explore`, `itinerary`, `checkin`, `connect`,
  `explore-dark`.

### Task 7: Photo contact sheet (GATE: user approval)
- **Files:** a contact-sheet artifact in the scratchpad (not committed)
- **Change:**
  - Browse Unsplash in the built-in browser and shortlist two candidates each for: `hero`, `saved`,
    `about`, `howto`, and a spare.
  - Style: sunlit, cool-toned landscapes with the traveller small in the frame.
  - Show the user a contact sheet with the photographer and page URL for each.
- **Verify:** the user picks the photos. Only then download them (state filenames, sources and
  sizes), run the pipeline and write `PHOTO_CREDITS.md`.
- **Done when:** `public/photos/*` exists for every approved name.

## B · Shared components

### Task 8: `Photo` and `DeviceFrame`
- **Files:** new `src/components/Photo.jsx` and `src/components/DeviceFrame.jsx`; `index.css`
  gets `.photo` and `.device` rules
- **Change:**
  - **`Photo({name, alt, portrait, sizes, priority, className})`:** a `<picture>` element. When
    `portrait` is set, `<source media="(max-width: 767px)">` entries serve AVIF then WebP portrait
    crops. Landscape AVIF and WebP follow, then an `<img>` with `width`/`height`,
    `loading={priority?'eager':'lazy'}`, `fetchPriority` and `decoding="async"`.
  - **`DeviceFrame({screen, alt, priority, className})`:** a navy bezel with a 44px outer radius,
    a screen of aspect 9/19.5 with `object-fit: cover` anchored to the top, and `--shadow-lg`.
- **Verify:** render a temporary instance, then delete it.
- **Done when:** both components are used by later tasks without changes.

### Task 9: `Reveal`
- **Files:** new `src/components/Reveal.jsx`
- **Change:** `Reveal({as='div', index=0, className, children})` renders an `m[as]` that fades
  and rises into view once, at `amount .25`. The rise is 12px, or 24px from 1024px. The transition
  is `reveal(index)`, with a code comment giving its reason (hierarchy on entry).
- **Verify:** used in task 14; under emulated reduced motion only opacity changes.
- **Done when:** the component is exported.

### Task 10: Rewrite `index.css` base
- **Files:** `src/styles/index.css` (full rewrite; the old rules go with their components)
- **Change:**
  - Reset and body: `--page` background, `--ink` text, `--font-body` at 1rem/1.6, `overflow-x: clip`.
  - Headings use `--font-display` with the display tracking.
  - `.wrap` is the page column (`max-width: var(--maxw)`, padded by `--gutter`).
  - Also defined here: `.skip-link`, `:focus-visible` in `--accent`, `::selection`,
    `.btn` / `.btn--primary` / `.btn--ghost` (full pill, 48px, `:active` scale .97),
    `.link-arrow`, `.logo`, and the store badge rules for the `hero`, `pass` and `plain` variants.
  - `@media (prefers-reduced-motion: reduce)` disables marquee and CSS transitions;
    `@media (prefers-reduced-transparency: reduce)` makes the glass solid.
- **Verify:** build; pages render unstyled-but-sane.
- **Done when:** no rule still references the old `--midnight`, `--card` or `--cloud` tokens.

### Task 11: Nav with a `variant` prop
- **Files:** `src/components/Nav.jsx` (rewrite), `src/pages/PageLayout.jsx`, `index.css` `.nav*`
- **Change:**
  - **Capsule:** a fixed light-glass capsule at `top: calc(var(--nav-top) + env(safe-area-inset-top))`,
    56px tall. Scroll state comes from `useScroll` + `useMotionValueEvent`, with a threshold of
    24px that only calls `setState` when the threshold is crossed.
  - **Links by variant:** `variant='home'` uses the `#…` anchors; `'page'` uses `/how-it-works`,
    `/faq`, `/about` inline, and absolute `/#…` in the menu.
  - **Menu (<768):**
    - Rows are 48px.
    - It animates on `SPRING` from `transform-origin: top right`.
    - It is `inert` while closed.
    - Opening moves focus to the first link; every close returns focus to the button.
    - Escape and outside pointer-down both close it.
    - A dim backdrop sits behind it.
    - It closes when `(min-width: 768px)` matches.
  - `PageLayout` uses `<Nav variant="page"/>` plus a skip link to `#main`.
- **Verify:** at 390: open, Tab, Escape, outside tap and the focus return. At 768: the links are
  inline. Console clean.
- **Done when:** the nav is on one line at every width and all the menu behaviours pass.

### Task 12: `StoryScroll`
- **Files:** new `src/components/StoryScroll.jsx`; `index.css` `.story*`
- **Change:**
  - Props: `{id, className, chapters:[{id,title,body,screen,alt}], headingLevel=2}`.
  - **Phone:**
    - An `<ol>` of chapters, each with its own `DeviceFrame` (78vw, max 300px) followed by the
      title and body.
    - A dashed route track (a `--line` dashed border) runs in the left gutter. Over it sits a solid
      `--accent` fill with `scaleY` bound to `useScroll({target, offset:['start 0.7','end 0.7']})`.
    - Each chapter's stop dot fills when `useInView` has fired.
  - **≥1024:**
    - A two-column grid: a sticky `DeviceFrame` on the left holding every screen stacked, and the
      chapters on the right at `min-height: 72svh`.
    - The active chapter is the one inside `useInView` with margin `-45% 0px -45% 0px`.
    - Inactive screens sit at `{opacity 0, y 40 or -20, scale .97}`; the active one springs to
      `{1, 0, 1}`.
    - The inline frames are hidden, and the sticky frame is hidden below 1024.
  - A code comment gives the reason for each motion (story, state).
- **Verify:** at 390, the route fill tracks the scroll and the stops fill. At 1440, the phone pins
  and swaps at each chapter. Reduced motion: screens cross-fade.
- **Done when:** both layouts work, with no horizontal overflow.

## C · Home page

### Task 13: Hero
- **Files:** `src/components/Hero.jsx` (rewrite); `index.css` `.hero*`
- **Change:**
  - **Layout:**
    - `section.hero#top` at `min-height: 100vh; min-height: 100svh`.
    - `Photo name="hero" portrait priority` sits in `.hero-media` with a navy scrim gradient.
    - The content is bottom-anchored in `.wrap`: the `h1` lines "Plan it." and "Go see it." (each
      masked with overflow hidden, the inner `m.span` rising from `y:'105%'`, staggered 80ms), the
      18-word subline, then `StoreBadges variant="hero"` and a `.link-arrow` "See how it works"
      pointing to `/how-it-works`.
    - ≥1024 adds `.hero-device` (the Explore `DeviceFrame`) overlapping the bottom edge by 18%.
  - **Motion:**
    - The photo scales 1.06 → 1 over 1.4s with `EASE_OUT`.
    - Parallax: `useTransform(scrollYProgress, [0,1], ['0%', wide ? '30%' : '15%'])`, switched off
      under reduced motion.
    - The device rises on `SPRING_SLOW`.
  - **Landscape phones:** `@media (max-height: 500px) and (orientation: landscape)` tightens the gaps.
- **Verify:**
  - At 360, 390 and 430: the headline is ≤ 2 lines and the badges sit above the fold (measure
    `getBoundingClientRect().bottom < innerHeight`).
  - At 844×390: the badges are visible.
  - At 1440: the device overlaps the next section.
  - Text contrast on the scrim is at least 4.5:1.
- **Done when:** all of the above pass.

### Task 14: Showcase
- **Files:** `src/components/Showcase.jsx` (rewrite)
- **Change:**
  - `<StoryScroll id="experience" className="showcase" chapters={…}/>`, where `.showcase` is kept
    for `ChatBot`'s observer.
  - The chapters are Explore, Plan and Connect. Titles are unchanged; bodies are trimmed to
    ≤ 25 words with no em-dashes:
    - Explore: "Every spot is added by travellers and checked by a review team before it goes live.
      Filter by what you're into and save the keepers."
    - Plan: "Tell the builder where you're going and how you travel. It drafts every day; reshuffle
      spots, then slide a day complete as you go."
    - Connect: "Swipe through travellers heading the same way. Match, break the ice with an intro,
      and keep chatting in-app. Reporting and photo checks keep it honest."
- **Verify:** as task 12, on the home page. The bot hides while the showcase is on screen.
- **Done when:** the old `sc-*` markup is gone.

### Task 15: Details (rail, grid, bento)
- **Files:** `src/components/Features.jsx` (rewrite); `index.css` `.details*`, `.rail`, `.pill-marquee`
- **Change:**
  - **Content:** six detail objects, with em-dashes removed from their bodies, under the h2 "And the
    details that make it stick." There is no eyebrow.
  - **Layout by width:**
    - Phone: `.rail`, a grid auto-flowing columns at 84%, `overflow-x: auto`,
      `scroll-snap-type: x mandatory`, `scroll-padding-inline: var(--gutter)`, bleeding to the
      screen edges, with the scrollbar hidden.
    - ≥768: a 2-column grid.
    - ≥1024: `grid-template-areas: "level level inbox saved" "level level signin saved" "submit submit night night"`.
  - **Card visuals:**
    - level: the `checkin` `DeviceFrame`, peeking up from the card's bottom edge.
    - submit: the category-pill marquee, built from the app's 16 category icons plus their labels
      (`All` excluded). It uses a CSS `translateX(-50%)` loop over 40s, is duplicated with the copy
      marked `aria-hidden`, pauses on hover, and is static under reduced motion.
    - saved: `Photo name="saved"`.
    - night: the `explore-dark` screen.
    - inbox and signin: icon plus text.
  - **Motion:** cards use `Reveal` with index stagger. Hover (fine pointer): lift 2px, photo
    scale 1.03.
- **Verify:**
  - At 390: the rail swipes and snaps, the next card peeks, and the page has no horizontal overflow.
  - At 768: 2 columns.
  - At 1440: the bento has no empty cell.
- **Done when:** all of the above pass.

### Task 16: Download boarding pass
- **Files:** `src/components/Download.jsx` (rewrite); `index.css` `.pass*`, `.download*`
- **Change:**
  - **Copy:** heading, subline and pass fields are kept. The barcode `svg` is removed and the stub
    shows `LogoMark` plus "Boarding".
  - **Layout:**
    - Phone: vertical (main, then a horizontal perforation with page-coloured notches, then the
      stub), with the badges stacked.
    - ≥768: horizontal with a vertical perforation.
  - **Motion:**
    - On entering view: `{y:40, rotate:-2, opacity:0}` → rest, on `SPRING_SLOW`.
    - Tilt only when `(hover:hover) and (pointer:fine)` matches and motion isn't reduced. It uses
      `useMotionValue` → `useSpring` for independent `rotateX`/`rotateY`, max 6°, with
      `perspective` 900px.
- **Verify:** 390 vertical, 1440 horizontal with tilt, reduced motion static.
- **Done when:** the pass fits 328px with no overflow.

### Task 17: Footer
- **Files:** `src/components/Footer.jsx` (class tweaks only); `index.css` `.footer*`
- **Change:**
  - Phone: the brand block, a 2-column link grid with 44px rows, the meta, and bottom padding
    `calc(24px + env(safe-area-inset-bottom))`.
  - ≥768: a single row.
- **Verify:** 390 and 1440 screenshots; every link is ≥ 44px tall on phones.
- **Done when:** both screenshots check out.

### Task 18: Chat bot, light and lazy
- **Files:** `src/components/bot/ChatBot.jsx`, `src/styles/chatbot.css`
- **Change:**
  - **Lazy avatar:** `TravellerBot` becomes `React.lazy`. It mounts once `requestIdleCallback`
    fires (`setTimeout` 1500 as a fallback); until then a `LogoMark` placeholder shows.
  - **Copy:** the `GREETING` em-dash becomes a comma.
  - **Restyle:** the CSS moves to the light tokens:
    - panel `--surface` glass with `--shadow-lg`
    - bot bubbles `--page`
    - user bubbles `--accent-fill` with navy text
    - input at 16px on phones
  - **Position:** the wrapper's `right`/`bottom` include `env(safe-area-inset-*)`.
- **Verify:**
  - Build output: `three` is only in a lazy chunk and the home initial JS is ≤ 90 kB gzipped.
  - At 390: drag and snap still work, the panel opens and sends a message, and Escape closes it.
  - `botSnap` tests stay green.
- **Done when:** all of the above pass.

### Task 19: HTML heads
- **Files:** the 7 `*.html` files
- **Change:**
  - Delete the 3 Google Fonts lines.
  - Add `viewport-fit=cover` to the viewport meta.
  - Set `theme-color` to `#F6F8FB`.
  - In `index.html` only, add the two media-matched hero `preload`s (AVIF with `imagesrcset`, one
    portrait for phones, one landscape for ≥768), each with `fetchpriority="high"`.
- **Verify:** diff `dist/*.html` `<head>` against `main`'s build; only these lines differ.
- **Done when:** the diff shows only the intended changes.

## D · Sub-pages

### Task 20: `PageHeader`
- **Files:** new `src/components/PageHeader.jsx`; `index.css` `.page-head*`, `.page-main`
- **Change:** `PageHeader({title, lead, photo, photoAlt})` renders the h1, the lead and an optional
  inset `Photo` card (radius 20; portrait on phones, landscape from 768), wrapped in `Reveal`.
- **Verify:** used by tasks 21–24.
- **Done when:** the About header renders at 390 and 1440.

### Task 21: About
- **Files:** `src/pages/AboutPage.jsx` (rewrite)
- **Change:**
  - `PageHeader` with the `about` photo.
  - The three sections become `.split` (stacked on phones; ≥1024 a 4/8 grid with a sticky h2).
    Em-dashes are rewritten as a colon, parentheses and a period.
  - A CTA row: "Built for iOS and Android. Coming soon." with `.btn--primary` "See how it works"
    and `.btn--ghost` "Back to home".
- **Verify:** 390 and 1440 screenshots, and no em-dash on the page.
- **Done when:** both screenshots check out.

### Task 22: How it works
- **Files:** `src/pages/HowItWorksPage.jsx` (rewrite)
- **Change:**
  - `PageHeader` (lead without the em-dash), then `StoryScroll` with 4 chapters: Explore the map →
    `explore`, Build your itinerary → `itinerary`, Travel and check in → `checkin`, Connect with
    travellers → `connect`.
  - Bodies are kept, with em-dashes rewritten. The "01–04" numbers are removed.
  - Then a CTA row.
- **Verify:** as task 12, on this page.
- **Done when:** the page renders with all 4 stages working.

### Task 23: FAQ, grouping tested first (TDD)
- **Files:** `src/pages/FaqPage.jsx` (rewrite); new `src/lib/faq.js` and `src/lib/faq.test.js`
- **Change:**
  - `faq.js` exports `FAQS`, the unchanged Q&A text plus a `group` key, and
    `groupFaqs(faqs, order)`, which returns `[{group, items}]` in the given order.
  - Tests are written first: every FAQ appears exactly once, the group order is respected, and the
    questions match `faq.html`'s JSON-LD `name` fields (the test reads the file).
  - The page renders the clusters (About GoYo · Using the app · Privacy & contact) as `<details>`
    rows (summary ≥ 56px, a rotating plus icon, the answer fading in).
  - The side card "Still have a question?" goes last on phones and is sticky from 1024.
- **Verify:** tests red then green; keyboard Enter and Space toggle rows at 390.
- **Done when:** all of the above pass.

### Task 24: Legal document layout
- **Files:** `src/pages/LegalPage.jsx` (rewrite of the render only); `index.css` `.doc*`, `.toc*`
- **Change:**
  - `section` blocks get ids from `uniqueSlugs`.
  - Phone: `<details class="toc-mobile"><summary>On this page</summary><ol>` of anchors.
  - ≥1024: a sticky `nav.toc` beside a 65ch article.
  - Long words wrap (`overflow-wrap: anywhere`). **No wording change.**
- **Verify:** privacy, terms and delete-account at 390 and 1440; anchors land below the nav
  (`scroll-padding-top`).
- **Done when:** all three pages check out.

## E · Sweep and cleanup

### Task 25: Em-dash sweep
- **Files:** `src/lib/botBrain.js` (replies), `src/components/StoreBadges.jsx` (`aria-label`),
  `src/components/bot/TravellerBot.jsx` (visible strings only), and any remaining page copy
- **Change:** rewrite each visible or ARIA em-dash as a comma, period, colon or parentheses.
  Comments and `legalContent.js` are left alone.
- **Verify:** a script lists every `—` in string literals and JSX text outside
  `legalContent.js`; the result is empty.
- **Done when:** the list is empty.

### Task 26: Delete dead code
- **Files to delete:**
  - `src/components/three/HeroGlobe.jsx`, `src/components/three/PhoneRig.jsx`
  - `src/components/phone/*` (4 files)
  - `src/styles/phone.css`
  - `src/lib/showcaseProgress.js` and its test
- **Change:** delete, then `grep` to confirm there are no imports left.
- **Verify:** lint, test, build.
- **Done when:** everything is green and the >500 kB warning is gone.

### Task 27: Full verification pass
- **Change:** run the design's Verification section:
  - the mobile emulation matrix
  - the overflow and tap-target audits
  - emulator Chrome via `adb reverse tcp:5174`
  - reduced motion and reduced transparency
  - Lighthouse, mobile preset then desktop preset
  - `npx wrangler deploy --dry-run`
  - the taste §14 pre-flight
- **Done when:** results are recorded in `review.md`.
