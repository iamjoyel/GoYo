# Website: smooth, slower scrolling without flicker: design

Phase 1 artifact · 2026-11-05 · branch `fix/website-smooth` (from `main` @ `e1d8fcc`), worktree
`.claude/worktrees/cranky-pike-470859`

## Problem

The owner reports that images flicker while scrolling, that the page lurches ("scrolls down
faster"), and asks for slower scrolling and smooth animation.

## What the measurements show (2026-11-05, local build of `main`)

Measured with real wheel and touch input in Chrome, frame by frame. Pages audited at
390/820/1366/1920 on the **live** site.

1. **The 3D chat-bot avatar is the biggest cause.** The first wheel or touch arms it, and it
   force-mounts within 3 s even mid-scroll.

   | Run | Worst frame, bot on | Worst frame, bot blocked | Long tasks, on → blocked |
   |---|---|---|---|
   | Desktop 1366, full speed | **549 ms** | 160 ms | 0.5 s → 0 |
   | Desktop, 4× slower CPU | **1,813 ms** | 243 ms | 8.7 s → 4.7 s |
   | Phone, 4× slower CPU | **1,896 ms** | 208 ms | 4.3 s → 0.4 s |

   - Its mount freezes the page for 0.3 s on desktop and about 2 s on a mid-range phone.
   - Lenis then catches up with a **~100px one-frame jump**: the "scrolls down faster" lurch.
   - Its render loop then runs every frame, which starves every other animation.
2. **Scroll-linked animation costs ~4.4 s of main thread** over one scroll down home at 4× CPU
   (bot blocked; motion on: 86 frames > 50 ms; motion off: 13).
   - Script, ~5 s: Motion's scroll tracking (`updateAxisInfo` 0.8 s, `calcInset` 0.2 s). About
     12 `useScroll({ target })` users each make the browser recompute style and layout
     mid-frame. The five per-chapter phones keep tracking on desktop even though they are
     `display: none` there.
   - Layers and paint, ~5 s: layerize 1.9, paint 1.3, commit 1.2, style 1.1. JS-driven `scale`
     and `rotateX` on screenshot layers make the browser re-rasterise them as the scale changes
     (blur, then sharp). Combined with the in-glass screen pan (`scale: 1.08` plus a moving
     translate), this is the likely image flicker on a real GPU.
   - Every scroll-linked value also runs through a spring on top of Lenis's own smoothing, so
     images lag the scroll and then catch up.
3. **No structural bugs on the live site:**
   - 28 page/size runs: 0 console errors, 0 CSP violations, 0 overflow, 0 small targets, 0
     broken images, and all links return 200.
   - Phone scroll position is monotonic, and no one-frame flashes were found in filmed
     scrolls in headless Chrome.
   - The visual flicker itself needs a real GPU to reproduce.

## Approach

1. **The bot loads its 3D avatar only when the visitor opens the chat** (decision Q2). Until
   then the button shows the lightweight GoYo mark. When the chat closes, the render loop stops
   (r3f `frameloop`), so the avatar costs nothing while the page scrolls.
2. **Scroll-linked motion moves to CSS scroll-driven animations** (`animation-timeline:
   view()` / `scroll()`). These run on the compositor: no JavaScript per frame and no forced
   layout, locked 1:1 to the scroll (and Lenis already smooths the scroll on desktop). Keyframe
   animations also let the browser rasterise once, at the largest scale, so scaled screenshots
   stop shimmering.
   - **Converted:** LivePhone (tilt, lift, scale), ParallaxMedia, the Hero's photo drift, copy
     lift and device lift, the boarding pass's arrival, and the Features rail card scale.
   - **Dropped:** the in-glass screen pan, as the most shimmer-prone and least visible effect.
   - **Calmer travel:** distances shrink so nothing outruns the page. LivePhone tilt 18°→10°,
     lift 60→24px; hero copy lift 120→48px; device 140→60px; boarding pass 90px/28°→48px/16°.
   - **Fallback:** browsers without scroll timelines (Firefox; Safari before 26) show the same
     elements still, through `@supports`.
   - **Stays JS:** the nav's scrolled state (no target), the active-chapter swap (IntersectionObserver),
     the one-shot reveals, and the in-phone demo loops (only while in view).
3. **Slower, calmer wheel scrolling** (decision Q3). Lenis gets a lower `wheelMultiplier` and a
   longer glide. Touch keeps the platform's own scrolling: slowing a finger fights the phone,
   and Apple's guidance is to leave touch native.
4. **Layer hygiene.** `will-change: transform` only on the elements that animate continuously,
   so they hold one stable composited layer instead of being promoted and demoted.

**Rejected:**
- **Keep the bot auto-loading but defer it to idle.** On a phone the 2 s compile cost lands
  whenever it happens.
- **Keep JS scroll animation and just remove the springs.** It keeps the forced layout every
  frame.
- **Slow touch scrolling with Lenis `syncTouch`.** It fights native momentum and accessibility
  settings.

## Scope

- **In:** `GoYo website/frontend/` only:
  - `ChatBot.jsx` and `TravellerBot.jsx`
  - `SmoothScroll.jsx`
  - `LivePhone.jsx`, `ParallaxMedia.jsx`, `Hero.jsx`, `Download.jsx`, `Features.jsx`
    (RailCard), and `StoryScroll.jsx` (only the phones it renders)
  - `styles/index.css`, `lib/motion.js`
- **Out:** copy, layout, the in-phone demos' choreography, the app, the backend.

## Risks

- **No scroll timelines** (Firefox; Safari before 26): the decoration is still in those
  browsers. That's acceptable; nothing is lost but motion.
- **Hydration:** the CSS approach renders identical markup on the server and the client, which
  is safer than today.
- **Real-device flicker** cannot be reproduced in headless Chrome. Verification is by frame
  timing, re-raster counts and filmed scrolls, plus the owner's own check on their device.

## Changes made during the build

The approach above held. The build changed these details:

- **No `will-change`** (approach item 4). Keyframe scroll-driven animations of `transform`,
  `translate`, `scale` and `opacity` already get their own composited layer while they run.
- **The nav's scrolled state is no longer JS scroll tracking.** Its `useScroll()` was the last
  per-frame layout read (0.9 s at 4× CPU). It is now an IntersectionObserver on a 24px strip at
  the top of the page (`.nav-sentinel`).
- **`view-timeline-inset: 0` everywhere.** The default (`auto`) takes `scroll-padding-top` (the
  nav clearance), which shifted every timeline ~84px: the hero started 11% through its drift.
- **`overflow: clip` on `.detail`, `.detail-visual` and `.page-photo`.** An overflow-hidden box is
  a scroll container, and the timelines inside measured it and froze.
- **On the phone rail, the card's phone and photo stand still.** The rail is a sideways
  scroller; the card's own scale is the motion there.
- **The story route fill is hidden** (not drawn full) in browsers without scroll timelines. The
  track and the lit stops still show progress.
- **The closed chat bot draws on demand, not never.** It finishes its gesture, settles to rest,
  then draws only when its canvas resizes (`frameloop="never"` left it blank after a resize).

## Decisions (owner, 2026-11-05)

1. **Device:** a laptop touchpad. That is Lenis's path: a stream of small wheel events, plus the
   touchpad's own inertia, smoothed again by Lenis. Stalls release the queued distance in one
   leap.
2. **Chat bot:** the 3D avatar loads only when the chat opens, and stops animating when it
   closes.
3. **Speed:** about 25% slower, with a longer glide (`wheelMultiplier` 0.75, gentler `lerp`).

Design approved with these answers.
