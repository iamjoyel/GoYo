# Website motion pass: design

Branch `feat/website-motion`, from `main` at `e5563ac` (the merged Daylight journal redesign).
Approved by the user on 2026-09-27: "Alive phones, scroll-linked" and "Smooth scrolling on desktop
wheel only".

## Problem

After the redesign went live, the user reported that the phone mockups don't animate ("the
screenshot should animate") and asked for the whole design to have smooth scrolling and animation.

Neither device asks for reduced motion (Windows animations are on; the Nord's animation scales are
0.5), so this is a design gap, not a bug. The phones are static images apart from the desktop
screen swap, most effects are one-shot entrances, and scrolling is the browser default.

## Approach

**Scroll-linked motion.** Every effect is tied to scroll progress and passed through one
overdamped spring (`SCROLL_SPRING`), so it glides after the wheel or finger instead of stepping.
That spring is the "smooth" the user asked for, on every device.

**Alive phones (`LivePhone`).**
- As a phone scrolls in, it tilts up from 18° (rotateX), grows from 92% to full size, and rises
  with parallax.
- At the centre of the screen it stands upright. On the way out it tips back 6° and drifts up.
- The screenshot inside pans against the scroll, so the screen reads as being scrolled.
- It is used by the story chapters on phones, the hero phone on desktop and the Details
  device cards.
- The desktop pinned phone also turns (rotateY, alternating) between chapters and drifts very
  slowly at rest.

**Smooth scrolling (Lenis).** Momentum smoothing applies to mouse wheels and trackpads only
(`(hover: hover) and (pointer: fine)`), with nested scrollers passed through and anchor links
smooth-scrolled clear of the nav. Touch keeps native momentum, and reduced motion keeps plain
scrolling everywhere.

**Motion across the page.**
- Section and chapter headings rise word by word out of masks.
- The hero copy lifts and dims as the hero scrolls away.
- On phones, rail cards scale up as they snap to centre.
- The boarding pass tips upright as it scrolls in.
- The photos (the saved-trips card, the page headers) drift inside their frames.
- The route line's fill is spring-smoothed.

**Guards.** Only transform, opacity and the route clip animate. Under `prefers-reduced-motion` every
scroll-linked style is switched off (motion values bypass `MotionConfig`, so each one is gated), and
there is no Lenis. Nothing above the fold starts at opacity 0 (LCP), so word reveals are used
below the fold only. Skip links still move focus when Lenis handles the anchor.

Rejected:
- **A Three.js 3D phone:** the user chose scroll-linked CSS transforms, which are lighter.
- **Lenis on touch:** it fights native momentum on mid-range Android.

## Scope

**In:** `LivePhone`, `SmoothScroll`, `WordReveal`, `ParallaxMedia`, a `useScrollProgress` hook, and
their use across the home page and sub-pages.

**Out:** copy, layout, colours and assets. The prerender follow-up is also out.

## Risks

- **Main-thread cost:** spring-smoothed scroll values run in JS every frame while scrolling.
  Measure TBT and INP with Lighthouse and keep the count of live values modest.
- **Lenis and `position: sticky`:** fine, because Lenis moves the native scroll position. Nested
  scroll areas (the chat messages, the legal contents) must still wheel-scroll themselves.
