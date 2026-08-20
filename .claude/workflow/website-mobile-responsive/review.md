# Website mobile responsiveness — code review

Phase 6 artifact · branch `feat/website-mobile-responsive` · reviewed at level `high`, 2026-08-20

Scope: `git diff main...feat/website-mobile-responsive` — 11 files, +2443/-475 (of which
`package-lock.json` is 2349 lines of vitest dependency resolution).

## Severity table

| # | Severity | File | Issue | Outcome |
|---|---|---|---|---|
| 1 | **Major** | `styles/chatbot.css:14` | `touch-action: none` on `.cbot` killed touch-scrolling inside the open chat's message list | **Fixed** |
| 2 | Minor | `styles/index.css:1021` | `.sc-canvas` padded 70px for a nav that now measures 73px | **Fixed** |
| 3 | Minor | `components/bot/ChatBot.jsx:178` | Keyboard activation swallowed after a `pointercancel`-ended drag | **Fixed** |

Zero critical findings — nothing blocked progress to phase 7.

## 1 · Major — the chat became unscrollable on touch

`touch-action: none` was added to the `.cbot` wrapper so dragging the bot would not scroll the page
underneath. But the wrapper also contains the open chat panel, and `.cbot-msgs` is `overflow-y: auto`.
Touch-action is resolved by intersecting the value up the ancestor chain, so `none` on the wrapper
suppressed panning for every descendant.

*Failure scenario:* on a phone, open Yondr and ask three or four questions until the replies overflow
the list. Dragging a finger up inside the conversation does nothing — earlier messages and the
quick-question chips are permanently unreachable on touch devices.

*Fix:* `touch-action: none` moved to `.cbot-fab`, which is the only element a drag ever starts on.
Verified: wrapper computes `auto`, FAB computes `none`.

## 2 · Minor — a hard-coded nav height that had already drifted

`.sc-canvas { padding-top: 70px }` exists so the 3D phone clears the fixed nav. The tap-target commit
later raised `.nav-logo` and `.nav-cta` to a 44px minimum, which made the bar 73px tall — the padding
was not updated with it. Measured: `nav.bottom` 73 vs canvas top 70.

Nothing visibly clipped, because the phone sits inset within its canvas. The real problem was the
silent coupling: any further change to nav padding or icon size would reopen the exact bug the
padding was added to fix.

*Fix:* a `--nav-h: 73px` token now drives both `.nav { min-height }` and the canvas padding, so the
two cannot drift apart. Verified: canvas padding 73px, phone top exactly at the nav's bottom edge.

## 3 · Minor — one lost keypress after a cancelled drag

A drag ending in `pointercancel` (an OS gesture or multi-touch interrupting it) is never followed by
a click, so the click-swallowing guard stayed armed. A keyboard user tabbing to the FAB and pressing
Enter in that window had their first press swallowed; the second worked.

*Fix:* `endDrag(e, cancelled)` now arms the guard only on a real `pointerup`, since only that path is
followed by a click.

## Findings raised during phase 4 and resolved in-task

These were caught by the per-task reviewers before reaching this phase, and are recorded because
each one changed the design rather than just the code:

- **The `fit` formula in the plan was inert.** r3f's `viewport.height` is `2·tan(fov/2)·distance` — a
  constant for this fixed camera, independent of canvas pixel height — so the height term computed
  1.05 and `Math.min(1, …)` could never select it. Rewritten to guard on width alone, with the
  reasoning in a comment so it is not "fixed" back.
- **`56fr 44fr` was not a hard split.** `fr` honours a min-content floor, so a long caption squeezed
  the canvas to 32% at 320px. Changed to `minmax(0, 1fr) auto`.
- **The safe-area inset was silently dropped** when the caption moved into a grid row, leaving 2px of
  clearance at 320x568 against ~34px of iOS home indicator. Restored on `.sc-sticky`.
- **The nav popover's focus never landed**, because `focus()` is a no-op on a `visibility: hidden`
  element and a single rAF runs before the style recalc that applies `.open`. Double rAF.
- **The drag clamp only knew the closed FAB's size**, so opening the chat after a drag hung the
  ~480px panel below the fold. A `ResizeObserver` re-clamps on any box change — measured re-clamping
  268px upward in a 430px-tall window.
- **`.footer-links` was `flex-wrap: nowrap` at 515px inside a 375px viewport** with `overflow-x: clip`
  on `body`, so About / Privacy Policy / Terms of Service were silently cut off and unreachable on
  every phone. This one pre-dated the branch.

## Process note

Task 11's independent stage-A review was interrupted by a usage limit partway through. Rather than
skip it, each item it had been assigned was verified directly: no fixed `height` values in the diff,
all three hunks contained within the 640px block (1064–1189), `.scroll-cue`'s text measured at the
same pixel position as before (26px above the hero's bottom edge), and wrapped footer rows measured
at a 50px pitch. Recorded here so the substitution is visible rather than implied.

## Accepted, not fixed

- **`btn?.offsetParent` as a visibility test** in `Nav.jsx`. It is sound for this button today —
  `offsetParent` is null only for `display: none` elements, `position: fixed` elements and `<body>`,
  and the button is none of those except in the intended breakpoint case. Flagged as testing the
  right thing indirectly; both branches were live-tested correct.
- **A drag can continue on a hidden bot** if the showcase hides it mid-drag: pointer capture is
  unaffected by `visibility: hidden`. The drag completes correctly, just without visual feedback.
  Requires holding a drag while scrolling, and resolves itself.
- **The 961kB three.js chunk warning** — pre-existing, recorded in the phase 2 baseline, unchanged.
