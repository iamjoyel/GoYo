# Website mobile responsiveness — plan

Phase 3 artifact · branch `feat/website-mobile-responsive` · worktree
`O:\GoYo worktrees\website-mobile-responsive`

All paths below are relative to `GoYo website/frontend/` inside the **worktree**, not the main
checkout. Deps are installed there already (`npm ci`, 213 packages).

## Phase 2 baseline — recorded 2026-08-20, GREEN

| Command | Result |
|---|---|
| `npm run lint` | clean, no output, exit 0 |
| `npm run build` | success, built in 3.19s, 7 HTML entries emitted |

One pre-existing warning, **not a regression** — expect it to persist through phase 7:

```
(!) Some chunks are larger than 500 kB after minification.
dist/assets/main-CfUZeIEA.js  961.09 kB │ gzip: 259.29 kB
```

It is three.js in the main chunk and is documented as expected for this site.

## Standing rules for every task

- Surgical diffs. Never reformat a file, never bulk-rewrite a stylesheet.
- **Never add test config to `vite.config.js`.** `wrangler deploy` parses that file and a parse
  error silently blocks every Cloudflare deploy while still reporting a successful build. Vitest
  config lives in its own `vitest.config.js`.
- CSS edits go inside the existing media blocks where one already exists (`@media (max-width: 900px)`
  starts at `src/styles/index.css:982`; `@media (max-width: 640px)` at `:1018`), not in new blocks
  appended to the end.
- Verify commands run from `O:\GoYo worktrees\website-mobile-responsive\GoYo website\frontend`.

---

### Task 1 — Add vitest as a dev dependency with its own config

- **Files:** `package.json`, `vitest.config.js` (new)
- **Change:** `npm i -D vitest@^3` and add `"test": "vitest run"` + `"test:watch": "vitest"` to
  `scripts`. Create `vitest.config.js`:
  ```js
  import { defineConfig } from 'vitest/config'

  // Separate from vite.config.js on purpose: `wrangler deploy` parses that file
  // and must keep succeeding, so test-only config never goes in it.
  export default defineConfig({
    test: { environment: 'node', include: ['src/**/*.test.js'] },
  })
  ```
- **Verify:** `npx vitest run --passWithNoTests` → exits 0 reporting no test files.
  Then `npm run build` → still succeeds (proves vite.config.js untouched and intact).
- **Done when:** vitest runs and the build is unchanged.

### Task 2 — RED: spec the progress math, including the exact regression

- **Files:** `src/lib/showcaseProgress.test.js` (new)
- **Change:** write the spec against a module that does not exist yet. Cover:
  - `progressFor({ top: 0, height: 3492 }, 812)` → `0`
  - full travel: `progressFor({ top: -2680, height: 3492 }, 812)` → `0.999` (clamped)
  - **regression guard:** `progressFor({ top: -2368, height: 3492 }, 812)` → `< 0.999`, roughly
    `0.883`. 2368 is `sectionH - visualViewportHeight` — the old denominator. If the math ever goes
    back to dividing by the visual viewport this assertion fails, which is precisely the shipped bug.
  - clamping below zero: `progressFor({ top: 500, height: 3492 }, 812)` → `0`
  - degenerate: `progressFor({ top: 0, height: 800 }, 812)` → `0` (no travel, no divide-by-zero)
  - `stageFor`: `0` → 0, `0.34` → 1, `0.67` → 2, `0.999` → 2
- **Verify:** `npm test` → fails, reporting the missing `./showcaseProgress.js` import.
- **Done when:** the failure output is captured for the commit message. Do not write the module here.

### Task 3 — GREEN: implement the pure progress module

- **Files:** `src/lib/showcaseProgress.js` (new)
- **Change:**
  ```js
  /** Scroll progress of a pinned section, 0 → 0.999.
   *  `stickyHeight` must be the MEASURED height of the pinned child, not
   *  window.innerHeight: the pinned box is sized in CSS viewport units, and on
   *  mobile those disagree with the visual viewport by the URL-bar height —
   *  which is what made the stages drift on phones. */
  export function progressFor(rect, stickyHeight) {
    const total = rect.height - stickyHeight
    if (total <= 0) return 0
    return Math.min(0.999, Math.max(0, -rect.top / total))
  }

  export function stageFor(progress, count = 3) {
    return Math.min(count - 1, Math.floor(progress * count))
  }
  ```
- **Verify:** `npm test` → all assertions from Task 2 pass.
- **Done when:** green, with no change to the spec file.

### Task 4 — Wire Showcase to measure the sticky element

- **Files:** `src/components/Showcase.jsx` (`:1` imports, `:43` refs, `:59`–`:68` measure, `:85` sticky div)
- **Change:** import `{ progressFor, stageFor }` from `../lib/showcaseProgress.js`; add
  `const stickyRef = useRef(null)` beside `outerRef`; put `ref={stickyRef}` on the
  `<div className="sc-sticky">` at `:85`. In `measure`, replace
  `const total = rect.height - window.innerHeight` and the two lines deriving `p`/`s` with:
  ```js
  const stickyH = stickyRef.current?.getBoundingClientRect().height ?? 0
  const p = progressFor(rect, stickyH)
  const s = stageFor(p, 3)
  ```
  Leave the rAF throttling, listeners and `setStage` identity check exactly as they are.
- **Verify:** `npm run lint` clean; in the browser pane at 375px wide, scroll to the end of
  `.showcase` and evaluate — `stage` must still be 2 when `rect.bottom` reaches the viewport bottom,
  and the section below must not appear while a stage is still pinned.
- **Done when:** `window.innerHeight` no longer appears in `Showcase.jsx`.

### Task 5 — Stop the pinned box resizing with the URL bar

- **Files:** `src/styles/index.css:360` (`.showcase`), `:365` (`.sc-sticky`)
- **Change:** keep the existing `vh` declaration as the fallback and add an `svh` line directly
  after it in each rule:
  ```css
  .showcase  { height: 430vh; height: 430svh; }
  .sc-sticky { height: 100vh; height: 100svh; }
  ```
  `svh` is the *small* viewport height — stable while the URL bar animates. Do not use `dvh` here:
  it is correct in size but reflows continuously during the bar transition, which visibly jitters a
  pinned scene.
- **Verify:** `npm run build`; in the pane confirm `.sc-sticky` height equals
  `document.documentElement.clientHeight`.
- **Done when:** both rules carry the fallback pair.

### Task 6 — Give the phone and the caption separate rows below 900px

- **Files:** `src/styles/index.css:982` (inside the existing `@media (max-width: 900px)`),
  plus `.sc-canvas` at `:391`
- **Change:** inside the 900px block, replace the current bottom-anchored floating card with a
  two-row grid on the pinned box:
  ```css
  .sc-sticky { display: grid; grid-template-rows: 56fr 44fr; align-items: center; }
  .sc-canvas { position: relative; inset: auto; grid-row: 1; height: 100%; }
  .sc-caption,
  .sc-caption--left,
  .sc-caption--right {
    position: relative;
    grid-row: 2;            /* all three share row 2 and overlay each other */
    grid-column: 1;
    left: auto; right: auto; top: auto; bottom: auto;
    justify-self: center;
    width: min(480px, 92vw);
    transform: translateY(12px);
    /* keep the existing card skin: background, blur, border, radius, padding */
  }
  .sc-caption.active { transform: translateY(0); }
  ```
  All three captions must be pinned to the same `grid-row`/`grid-column` so they stack instead of
  each claiming a row. `.sc-glow` stays `position: absolute` and is unaffected.
- **Verify:** in the pane at 375px, `.sc-caption.active` top must be `>=` `.sc-canvas` bottom — no
  overlap. Compare against the recorded pre-fix numbers (canvas `0→812`, caption `431→792`).
- **Done when:** the phone is fully visible above the card at 320, 375 and 430px.

### Task 7 — Fit the 3D phone to its row continuously

- **Files:** `src/components/three/PhoneRig.jsx` (`:1` imports, `:69`–`:94` `PhoneModel`)
- **Change:** import `useThree` from `@react-three/fiber`. Inside `PhoneModel`, derive the scale
  from the canvas's world-space viewport instead of the `narrow ? 0.72 : 1` breakpoint jump:
  ```js
  const { viewport } = useThree()   // world units visible at z = 0
  const fit = Math.min(1, (viewport.height * 0.88) / BODY_H, (viewport.width * 0.82) / BODY_W)
  ```
  and use `scale={fit}` on the group at `:94`. With the canvas now confined to its own grid row,
  change the narrow vertical nudge at `:80` from `narrow ? 46 : 0` to `0` so the phone centres in
  its row. Leave `targetX`/`targetRotY` and the damping untouched — `narrow` still drives those.
- **Verify:** `npm run lint`; screenshot at 375px — the phone must be fully inside the canvas row
  with no clipping at top or bottom.
- **Done when:** the scale changes smoothly across a resize instead of snapping at 900px.

### Task 8 — Verify the drei `<Html>` screen still registers with the bezel

- **Files:** none (verification only)
- **Change:** none. `distanceFactor={400}` at `PhoneRig.jsx:99` was empirically tuned at 1280×800
  (drei divides by ~10; a 360px div renders ~304px), so Task 7's scale change is exactly the kind of
  thing that de-registers the screen from the 3D body.
- **Verify:** in the pane at **320, 375, 430, 768 and 1280** px, screenshot the Showcase and confirm
  the app screen sits inside the bezel — not spilling over the edges, not floating inset. Call
  `resize_window` once before capturing (WebGL capture returns black after scrolling otherwise).
- **Done when:** all five widths look correct, or a follow-up task is added to scale
  `distanceFactor` with `fit`.

### Task 9 — Mobile nav: menu button and popover

- **Files:** `src/components/Nav.jsx` (whole file, currently 30 lines)
- **Change:** add `const [menuOpen, setMenuOpen] = useState(false)`. Render a `<button
  className="nav-menu-btn" aria-expanded={menuOpen} aria-controls="nav-menu">` with a lucide `Menu`
  / `X` icon, before the CTA. Render the popover panel `<div id="nav-menu" className={cx('nav-menu',
  { open: menuOpen })}>` holding: Experience, Features, Download (existing hashes) plus
  `/how-it-works`, `/faq`, `/about`. Behaviour: close on link click; close on `Escape`; close on
  click outside (listener bound only while open); close when a `(min-width: 641px)` media query
  starts matching; move focus to the panel on open and back to the button on close. Follow the
  existing `useEffect` + listener-cleanup idiom already in this file.
- **Verify:** `npm run lint`; in the pane at 375px — button visible, opens/closes, Escape closes,
  focus returns to the button. `read_page` shows `aria-expanded` flipping.
- **Done when:** every home-page section and content page is reachable from a 375px viewport.
- **Note for the implementer:** read the `anthropic-skills:apple-design` skill first. This is a
  **popover, not a bottom sheet** — the GoYo house standard.

### Task 10 — Nav popover styling and motion

- **Files:** `src/styles/index.css` — `.nav` group at `:150`–`:200`, the `@media (max-width: 640px)`
  block at `:1018`, and the reduced-motion block at `:1046`
- **Change:** `.nav-menu-btn { display: none }` at desktop, shown inside the 640px block alongside
  the existing `.nav-links { display: none }`. Panel: absolutely positioned under the bar,
  `right: clamp(20px, 4vw, 44px)`, card skin matching `.sc-caption` (`var(--card)`, `var(--line)`,
  radius 18px, blur), `transform-origin: top right`, scale-and-fade in ~180ms on a spring-ish ease,
  `overscroll-behavior: contain`. Add `.nav-menu` to the existing reduced-motion list at `:1046`.
- **Verify:** `npm run build`; screenshot open and closed at 375px; confirm the panel does not cover
  the GoYo wordmark and sits above the hero canvas (`z-index` > the hero's `0`, under the nav's `100`
  stacking context).
- **Done when:** it reads as a GoYo popover in both themes of the page (dark hero, light sections).

### Task 11 — Tap targets and the Yondr FAB

- **Files:** `src/styles/index.css` (640px block at `:1018`), `src/styles/chatbot.css:326`
- **Change:** audit interactive elements at 375px for a <44px hit box — `.nav-cta`, `.nav-menu-btn`,
  footer links, `.sc-chips` spans if focusable — and raise via padding, not fixed height. Confirm the
  84×94 FAB does not sit on the caption's chip row now that the caption occupies the bottom 44%;
  if it does, raise the FAB's bottom offset inside the existing 640px block in `chatbot.css`.
- **Verify:** measure each control's `getBoundingClientRect()` in the pane at 375px; all ≥44px in the
  smaller dimension. Screenshot showing FAB and caption not overlapping.
- **Done when:** no control is under 44px and nothing occludes the caption.

### Task 12 — Landscape-phone guard

- **Files:** `src/styles/index.css` (new narrow block placed immediately after the 900px block)
- **Change:** a landscape phone (e.g. 812×375) matches no `max-width` breakpoint and would take the
  desktop side-caption layout inside a 375px-tall box. Add:
  ```css
  @media (max-height: 520px) and (orientation: landscape) {
    .showcase  { height: 300vh; height: 300svh; }
    .sc-sticky { grid-template-rows: 1fr; }
    .sc-caption, .sc-caption--left, .sc-caption--right { /* side-anchored, compact */ }
  }
  ```
  Keep the phone centred and the caption to one side, since vertical stacking has no room.
- **Verify:** resize the pane to 812×375 and screenshot; the phone and caption must both be visible
  and not overlap.
- **Done when:** landscape renders deliberately rather than by accident.

### Task 13 — Full verification against the baseline

- **Files:** none
- **Change:** none.
- **Verify:** `npm test` (all green), `npm run lint` (clean), `npm run build` (succeeds; the 961kB
  three.js chunk warning is expected and must be the *only* warning). Re-check the pane at 375, 430,
  768, 1280 and 812×375.
- **Done when:** every baseline command matches the phase 2 record, plus the new test suite passes.

---

## Plan amendment — approved 2026-08-20, after Task 11

Two open decisions were raised at the Task 12 gate and answered. Tasks 14-17 are added and
Task 13 (full verification) moves to last.

**Decision 1 — the Yondr FAB overlapping the caption chips.** Not "shrink it": drop the
"Questions? Ask me!" bubble, hide the bot while the showcase is on screen, keep the bot at its
current size, and let the user drag it anywhere in the window.

**Decision 2 — short viewports.** Tighten the caption's type and spacing on short screens so the
phone gets usable height back at 320x568 (currently 98px / 17%).

### Task 14 — Remove the "Questions? Ask me!" bubble

- **Files:** `src/components/bot/ChatBot.jsx`, `src/styles/chatbot.css`
- **Change:** delete the `<span className="cbot-bubble">` at `ChatBot.jsx:160`. `seen`/`setSeen`
  (`:12`, `:29`) exist ONLY to gate that bubble - remove the state and its setter too, leaving no
  dead state behind. Delete the `.cbot-bubble` rule and the `bubblePop` keyframes it is the sole
  user of (`chatbot.css:56-81`).
- **Verify:** `npm run lint` (an unused `seen` would be flagged), `npm run build`;
  `grep -rn "cbot-bubble\|bubblePop\|seen" src/` returns nothing in the bot files.
- **Done when:** no bubble renders and no dead state or CSS is left.

### Task 15 — Hide the bot while the showcase is on screen

- **Files:** `src/components/bot/ChatBot.jsx`, `src/styles/chatbot.css`
- **Change:** observe `.showcase` with an `IntersectionObserver` and add a `cbot--hidden` class to
  the `.cbot` wrapper while that section is intersecting. Fade/scale out rather than snapping
  (`opacity`, `transform`, `pointer-events: none`), and add the class to the existing
  `prefers-reduced-motion` block in `chatbot.css`. If the chat panel is OPEN, do not hide it -
  hiding a dialog mid-conversation loses the user's place.
- **Verify:** at 375px, scrolling into `.showcase` hides the bot and scrolling past restores it;
  opening the chat inside the showcase keeps it visible.
- **Done when:** the bot no longer overlaps the caption card at any width.

### Task 16 — Let the user drag the bot anywhere in the window

- **Files:** `src/components/bot/ChatBot.jsx`, `src/styles/chatbot.css`
- **Change:** make `.cbot` draggable by pointer. Use Pointer Events (`pointerdown`/`pointermove`/
  `pointerup` + `setPointerCapture`) so touch and mouse share one path. While dragged, position the
  wrapper by `left`/`top` in state instead of the default `right`/`bottom` anchors, clamped so the
  bot can never leave the viewport. Re-clamp on window resize. A drag must NOT fire the FAB's click
  - only treat it as a drag past a small movement threshold (~4px), otherwise let the click open the
  chat. Persist the position in `localStorage` so it survives a reload, and keep `touch-action: none`
  on the wrapper so dragging does not scroll the page.
- **Verify:** drag by mouse and by touch to all four corners; a plain click still opens the chat;
  the position survives reload; the bot cannot be dragged off-screen; resizing the window keeps it
  in view.
- **Done when:** the bot is repositionable and clicking still works.

### Task 17 — Tighten the caption on short viewports

- **Files:** `src/styles/index.css`
- **Change:** a new `@media (max-width: 900px) and (max-height: 700px)` block placed immediately
  after the existing 900px block, reducing `.sc-title` size, `.sc-body` size/margins and the
  caption's padding, plus trimming `.sc-canvas`'s `padding-top` since the nav is the same 70px on a
  short screen. Target: the phone recovers roughly 80px at 320x568 (from 98px to ~180px, 17% to
  ~32%). Do not remove any copy - this is type and spacing only.
- **Verify:** at 320x568 and 375x667, measure canvas height and share; confirm no overlap and
  bottom clearance still >= 16px. Confirm 375x812 is unchanged.
- **Done when:** the phone is legible at 320x568 with all copy intact.
