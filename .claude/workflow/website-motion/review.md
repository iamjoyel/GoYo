# Website motion pass: review

Branch `feat/website-motion` · reviewed at `1c30629`

## Verification

| Check | Result |
|---|---|
| lint · test · build | clean · 20 passed · OK |
| Layout audit (7 pages × 7 viewports, 360 → 1440) | No problems: no overflow, tap targets ≥ 44px, the hero fits, no console errors |
| Phone motion, measured (390px, touch-emulated) | First story phone: rotateX 18° → 0 → −6°, scale 0.92 → 1 → 0.97, y 60 → 0 → −35px, changing smoothly frame to frame. Frames kept as a GIF. |
| Desktop (1440) | Lenis active. One wheel notch glides 75 → 389px over ~500ms. `#features` anchor lands at 88px (nav clearance). The pinned phone turns ±8° between chapters. Chat panel wheel scrolls its messages, not the page. |
| Reduced motion | Phones still (no transform, pan or scale), no Lenis. Nothing is stuck invisible and the marquee stops (all 3 checked pages). |
| Lighthouse mobile (own build on :4180) | Home 86 (TBT 100ms, CLS 0.001), How it works 87, FAQ 92. A11y, BP and SEO 100. No regression from the 84/86/93 baseline. |

Home initial JS is 126 kB gzip, up from 118 kB (Lenis plus the motion components).

## Self-review findings

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Minor | The stage phone's infinite drift animated on phones, where the stage is hidden, costing frames and battery for nothing. | Fixed: drift only at ≥1024px. |
| 2 | Minor | A skip-link target focused programmatically showed the focus ring around the whole section. | Fixed: `[tabindex='-1']:focus` has no outline. |
| 3 | — | Lenis anchor offset was applied on top of `scroll-padding-top`, landing sections 176px down. | Fixed during build: Lenis uses `scroll-padding-top` alone (measured 88px). |

**Zero critical or major findings.**

## Notes

- **Parallel work:** a separate session (the prerender task, branch `claude/laughing-leakey-c63a9c`) is working on `scripts/prerender*` and the entry files. This branch touches neither. All new code uses `window` only inside effects, so it is SSR-safe.
- **Deliberate choice:** the stage phone's slow drift is a looping motion, and apple-design cautions against slow loops. It is kept tiny (8px over 9s), desktop-only and off under reduced motion, as the user chose "drifts gently at rest".

## Round 2: in-phone demos (user request, 2026-09-27)

"Make the screenshot animate": the map should open a place and slide to
complete, the itinerary should play, and Connect should slide to connect and
to pass.

- **How they're built.** The demos are made from the real captures: layers
  cut from each screenshot, with overlays positioned in its own pixel
  coordinates.
  - Map: the check-in sheet rises over the map after a tap on a pin, then a
    fingertip drags the real "Slide to complete" thumb, which turns to a
    check, and "+15 XP" floats up.
  - Itinerary: a traveller dot walks the route, the stops tick, and the day
    completes.
  - Connect: the card drags right (teal, ♥) and left (red, ✕) under the
    fixed toolbar and buttons, and the next card steps forward.
- **Why not screen recordings.** Recording the real app would have made real
  writes to production: a check-in, a connect and a pass.
- **Looping.** Each loop is a Motion sequence that plays only while its phone
  is on screen. On desktop only the active pinned screen plays.
- **Two bugs fixed while verifying:**
  - Zero-duration reset steps dropped the hold before them, so the slider
    glided back across the gap. Resets now take 10ms.
  - The moving Connect card carried baked-in copies of the toolbar and
    buttons. The photo's backdrop is now painted over them on the card.
- **Verified:** the layout audit is clean (7 pages × 7 viewports), reduced
  motion leaves the demos unchanged over 3s, and lint, test (20) and build
  pass. Frame captures of all three demos are in the PR thread.
