# Website: smooth, slower scrolling without flicker: review

Phase 6 artifact · 2026-11-05 · branch `fix/website-smooth`

## What shipped

| Commit | Change |
|---|---|
| `ca74f15` | The 3D bot loads only when the chat opens. Lenis: `wheelMultiplier` 0.75, `lerp` 0.08. |
| `64a3926` | Scroll-linked motion becomes CSS scroll-driven animations; the nav uses an IntersectionObserver. |
| `f0f3897` | Review fixes: the closed bot settles to rest and redraws on resize; timers follow r3f's clock. |
| `c14b565` | design.md records what changed during the build. |
| (next) | Stage A fix: `min-width: 0` on the clipped card visual; stale comments. |

## Measurements

All runs use Chrome (headless, software raster) over the home page. "Before" is `main` (the
local build for wheel/touch, the live site for touchpad). "After" is this branch.

| Run | Worst frame | Frames > 50 ms | Long tasks |
|---|---|---|---|
| Desktop wheel, 1× | 549 → 118–160 ms | 6 → 4 | 0.5 s → 0 |
| Desktop wheel, 4× CPU | 1,813 → 222–236 ms | 99 → 58–71 | 8.7 s → 3.3–3.7 s |
| Phone swipe, 4× CPU | 1,896 → 153–188 ms | 49 → 10–15 | 4.3 s → 0.3 s |
| Touchpad, 1× (live → branch) | 417 → 153 ms | 6 → 4 | 0.4 s → 0 |
| Touchpad, 4× CPU (live → branch) | 2,271 → 229 ms | 282 → 87 | 20.4 s → 5.0 s |

- The same wheel input now travels 75% as far (4,500 → 3,375 px), as the owner asked.
- No three.js request while scrolling. It loads on chat open; closed and settled, the avatar
  makes no draw calls while the page scrolls.
- What remains at 4× is mostly rendering (layerize, paint, commit), plus Lenis's own
  `scrollTo`. That cost is built into the smoothing the owner asked for.

## Checks

- **Timeline sources:** every scroll-driven animation is tied to the page scroller and moves,
  on all 7 pages at 390, 820 and 1366. The rail cards are tied to the rail, as intended.
- **Route:** the fill is 0% with the track's top on the 60% line, 50% halfway, and 100% at
  the bottom (matches the old JS offsets).
- **Hydration:** a dev-React sweep of 7 pages × 4 sizes × motion on/reduced (56 runs) showed
  no mismatches. The only console line is Motion's dev notice under reduced motion.
- **Page audit:** 28 page/size runs showed no console errors, CSP violations, overflow, small
  targets or broken images, and all links return 200.
- **Filmed scrolls:** no one-frame flashes, the same as before. The visible flicker needs a
  real GPU to reproduce, so the owner's own check is the final word.
- **Repo checks:** lint is clean, 74 tests pass, and `npm run build` and
  `wrangler deploy --dry-run` both succeed.

## /code-review (high), 9 findings

Fixed:
1. The closed avatar went blank after a resize (`frameloop="never"` ignores invalidation). It
   now uses `demand`.
2. r3f restarts its clock on every mode change, which stalled blinks and gestures after a
   reopen. The timers now shift with the clock.
3. Closing froze the avatar mid-gesture. It now finishes, settles to rest, then stops.
4. Clipped wrappers silently freeze LivePhone and ParallaxMedia. The constraint is now
   documented in both components.
5. RailCard was a pass-through `<article>`. It is inlined.
6. design.md contradicted what shipped. It is updated.

No change needed:
- **The three.js compile on open.** The panel's open animation is composited CSS, so the
  compile can't stall it, and loading on open is the owner's call.

Kept on purpose:
- **The route fill is hidden without scroll timelines.** Firefox and Safari before 26 still
  show the track and the lit stops.
- **The stage drift runs while off-screen.** It is a composited animation that causes no
  repaints, and the Motion loop it replaced ran forever too.

## Stage A (spec compliance, subagent)

All three owner decisions hold, the timeline offsets match the old JS offsets, and every
deliberate deviation is sound. Findings:

- **Blocker, fixed.** `overflow: clip` is not a scroll container, so as a flex item
  `.detail-visual` kept its content's minimum width. At 1024px and up, the marquee's
  max-content track stretched the submit card's visual to 2,506px and pushed its text out of
  the card. Adding `min-width: 0` fixed it. The cards, card visuals, card text and page photos
  now match the live site's layout exactly (3 pages × 5 widths).
- **Nits, fixed:**
  - The nav comment had come apart from its rule.
  - The rail's "positioned, so its cards can measure" note was stale. It was a Motion
    `useScroll` rule, so the `position: relative` went too.
  - A test comment still named useScroll.
  - The hero comment wrongly said the phone has a Motion transform.
  - The boarding pass travel cut was missing from the design.

Lesson: `overflow: clip` is not a drop-in for `hidden` on a flex or grid item. Give the item
`min-width: 0` (or `min-height: 0`), which being a scroll container used to imply.
