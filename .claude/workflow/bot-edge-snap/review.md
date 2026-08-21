# Yondr bot edge-snap — code review

Phase 6 artifact · branch `feat/bot-edge-snap` · 2026-08-21

## Severity table

| # | Severity | Issue | Outcome |
|---|---|---|---|
| 1 | **Critical** | `pos.side` dropped by the ResizeObserver, un-flipping `cbot--left` | **Fixed** (then made moot by the redesign) |
| 2 | **Critical** | Parked right, opening the chat hung the panel off-screen — 619px right edge in a 375px viewport | **Fixed** by anchoring instead of clamping |
| 3 | Major | `cbot--snapping` could persist into a second drag, easing it behind the finger | **Fixed** — cleared on `pointerdown` |
| 4 | Major | `pointercancel` commits and persists the interrupted position | **Accepted** — see below |
| 5 | Minor | `parkedAt`'s clamp could disagree with its own `side` on a sub-104px viewport | **Moot** after the redesign |

## The one that mattered

The reviewer flagged that the `ResizeObserver` re-clamp returned `{ left, top }` and so silently
dropped the `side` field. Fixing that exposed something bigger: **the clamp never ran at all.**

Chasing it down, parked on the right at `left: 279` with the closed FAB 84px wide, opening the chat
grew the wrapper to 340px — a right edge of 619 in a 375px viewport — and nothing pulled it back.
Three attempts failed for instructive reasons:

1. The `ResizeObserver` does not fire reliably here — a probe attached to `.cbot` recorded zero
   callbacks, not even the initial one every observer is supposed to deliver on `observe()`.
2. A double-rAF scheduled from the click handler measured the *closed* box, because React had not
   committed the panel yet when those frames ran.
3. An effect keyed on `open` with an rAF inside also failed to land.

The fix was to stop clamping and change the model: **a parked bot is anchored to the edges it rests
against** (`right`/`bottom` or `left`/`top` insets) instead of being positioned by `left`/`top`. The
box then grows *inward* from its anchor, so the panel physically cannot leave the viewport and no
correction is needed after the fact. Verified at 375×812: parked right, the closed bot spans 279–363
and the open panel spans 23–363 — same right edge, fully on screen.

That redesign also deleted both fragile mechanisms (the clamp-on-open effect and the
ResizeObserver), and made findings 1 and 5 impossible rather than fixed.

## Accepted, not fixed

- **`pointercancel` parks and persists** rather than reverting to the pre-drag position. The
  reviewer argued an aborted gesture should undo. I disagree for this widget: the bot has already
  moved under the finger, and snapping it back to where it started reads as the app undoing a
  deliberate move — worse than honouring it, particularly since a spurious cancel is far more common
  than an intentional one. It parks on an edge either way, so it never strands.
- **`snapToEdge` was replaced by `sideFor`.** Anchoring needs the side, not a computed `left`, and
  leaving a tested-but-unused function behind would be worse than changing it.

## Verification

`npm test` 12/12 · `npm run lint` clean · `npm run build` 3.33s (three.js chunk warning pre-existing).

Browser-measured at 375×812: drops left of centre park left at the 12px margin, drops right of
centre park right; the drop *height* is preserved in both; the panel fits from either side; a plain
click still opens the chat; `cbot--left` survives the panel opening with a 0px FAB jump.

**Not verified here:** behaviour on a real touch device. All drags were synthesised `PointerEvent`s,
and the preview pane's viewport proved unstable enough during this session that several intermediate
measurements had to be discarded and re-taken.
