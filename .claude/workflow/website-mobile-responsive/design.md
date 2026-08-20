# Website mobile responsiveness — design

Phase 1 artifact · slug `website-mobile-responsive` · 2026-08-20

## Problem

On a laptop the marketing site at goyonders.com looks and animates as intended. On a phone it does
not: the pinned "Showcase" section's stage animation drifts out of sync with the scroll, the caption
card lands on top of the 3D phone and hides the product UI the section exists to show, and the site
navigation disappears entirely with nothing to replace it. A visitor arriving from a phone — which
for an app marketing site is most of them — sees a half-covered phone mock, an animation that
freezes before the section ends, and no way to reach any other page.

Three concrete defects, measured in the browser pane at a 375×812 layout viewport:

1. **Stage progress is computed against the wrong height.**
   `Showcase.jsx:73` derives scroll progress from `rect.height - window.innerHeight`, while the
   pinned element is sized by CSS as `.sc-sticky { height: 100vh }`. Measured: the sticky actually
   travels **2680px**, the JS divides by **2368px** — a **312px / 13% error**. Progress reaches
   1.0 while 312px of scrolling remain, so the final stage freezes and the next section slides in
   underneath a still-pinned stage. On a laptop `innerHeight === 100vh` exactly, so the error is
   zero — the bug is invisible there by construction. On a phone the two differ by the URL-bar
   height *and that difference changes during scroll*, so stages fire at moving targets.

2. **The caption card covers the phone.** Below 900px (`index.css:982`) the card is
   bottom-anchored over a full-bleed `inset: 0` canvas. Measured: card occupies y 431→792 of an
   812px viewport — **44% of the screen**, sitting over the phone's lower half. On the Connect
   stage this hides the match card's action buttons; on Plan it hides half the itinerary.

3. **No mobile navigation.** `index.css:1019` sets `.nav-links { display: none }` at ≤640px with no
   replacement. Experience / Features / Download are unreachable; only the CTA remains.

## Approach

Repair the existing design rather than redesign it: the pinned 3D showcase stays, the rendering
budget stays, and the fixes are structural.

**A · Make the animation math self-consistent.** Stop inferring the pinned height from
`window.innerHeight`. Measure the sticky element itself (`stickyRef.getBoundingClientRect().height`)
and divide by `section.height - stickyHeight`. JS and CSS then agree by construction, whatever the
unit or URL-bar state. Pair it with `svh` units (`.showcase: 430svh`, `.sc-sticky: 100svh`) so the
pinned box stops resizing mid-scroll when the mobile URL bar collapses.

*Rejected:* patching the constant with a URL-bar offset — it re-breaks on every browser that sizes
its chrome differently. *Rejected:* `100dvh` for the sticky — it is stable in height terms but
reflows continuously as the bar animates, which is worse for a pinned scene than `svh`.

**B · Give the phone and the caption their own space.** Below 900px, lay `.sc-sticky` out as a
two-row grid — phone row on top (~56%), caption row beneath (~44%) — with `.sc-canvas` bound to the
phone row instead of `inset: 0`, and the caption flowing in its own row instead of floating over
everything. Nothing overlaps because nothing shares a box. The phone rig's fit becomes continuous:
replace the hard `narrow ? 0.72 : 1` scale in `PhoneRig.jsx` with a scale derived from the canvas's
own measured size, so the phone fills its row at any width instead of at one tuned breakpoint.

*Rejected:* shrinking the card and keeping it floating — still overlaps at 360px and in landscape.

**C · A real mobile menu.** A menu button appears ≤640px and opens a popover anchored under the nav
bar, holding the three section links plus How it works / FAQ / About. Popover, not a bottom sheet,
per the GoYo UI standard; built against the `anthropic-skills:apple-design` skill for the open/close
motion. Escape, click-outside and link-click all close it; `aria-expanded` + `aria-controls` on the
button; focus moves into the panel and returns to the button on close; it self-closes if the
viewport crosses back above 640px.

**D · Touch and viewport hygiene, home page only.** Tap targets to ≥44px where they fall short,
`overscroll-behavior` on the popover panel, and a check that the Yondr FAB does not sit on top of
the caption's chips at 375px.

## Scope

**In scope** — the home page (`index.html` → `App.jsx`): Nav, Hero, Showcase (+ `three/PhoneRig`),
Features, Download, Footer, and the Yondr FAB's position only.

**Out of scope** — `/faq`, `/how-it-works`, `/about`, `/privacy`, `/terms`; `phone.css` (the 1027-line
in-phone mock UI, which has no media queries at all); the rendering budget (dpr caps, canvas count,
`frameloop`) — all three canvases stay exactly as they are, by decision at the phase 1 gate.

**Decision at the phase 1 gate (approved 2026-08-20):** the website had **no test runner** (CI is
`npm run lint` + `npm run build` only), so phase 5's red→green step had nothing to run against.
**Vitest is approved** — added as a dev dependency with a `test` script, and the progress math is
extracted into a pure `lib/showcaseProgress.js` so the exact bug being fixed gets a permanent
regression test. In scope: the dev dependency, the `test` script, and specs for the extracted
module. Not in scope: retrofitting tests onto the rest of the site.

## Touched surfaces

| File | Change |
|---|---|
| `GoYo website/frontend/src/components/Showcase.jsx` | measure sticky height; add `stickyRef`; use extracted progress fn |
| `GoYo website/frontend/src/lib/showcaseProgress.js` | **new** — pure `progressFor(rectTop, sectionH, stickyH)` + stage derivation |
| `GoYo website/frontend/src/components/three/PhoneRig.jsx` | continuous fit scale from measured canvas size, replacing the 0.72 breakpoint jump |
| `GoYo website/frontend/src/components/Nav.jsx` | menu button + popover panel, a11y wiring |
| `GoYo website/frontend/src/styles/index.css` | `svh` units; ≤900px two-row sticky grid; canvas bound to phone row; nav popover styles; tap-target sizes |
| `GoYo website/frontend/package.json` | vitest dev-dependency + `test` script — **only if the open decision is approved** |

## Data & API changes

None. The marketing site makes no backend calls and stores nothing.

## Risks & unknowns

- **`<Html transform distanceFactor={400}>` is empirically tuned.** Per the project notes it was
  matched to a 1280×800 canvas (drei divides by ~10; a 360px div renders ~304px). Changing the
  canvas box on mobile changes the on-screen size of the phone-screen HTML relative to the 3D body.
  Every task that touches the canvas box or the rig scale must re-verify the screen still sits
  inside the bezel at 320 / 375 / 430 / 768px, not just at one width.
- **`svh` support** is Safari 15.4+ / Chrome 108+. Below that the declaration is ignored and the
  previous `vh` behavior returns — a graceful degradation, but it means the fix is invisible on
  genuinely old devices.
- **Landscape phones** (812×375) are not covered by a `max-width` breakpoint and will take the
  desktop side-caption layout in a 375px-tall box. Needs an explicit check; may pull in a
  `max-height` guard.
- **Browser-pane capture gotcha:** screenshots of this site return solid black after scrolling
  (WebGL/CSS3D capture bug); calling `resize_window` once restores capture. Expect it during
  verification.
- **Cloudflare auto-deploy:** any push to `main` rebuilds and redeploys the live site. This work
  stays on a worktree branch until phase 7, and merging it *is* a production deploy.
- The pane clamps its layout viewport at 375px minimum here, so 320px-wide devices are reasoned
  about from CSS rather than observed directly.
