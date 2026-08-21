# Yondr bot edge-snap — design + plan

Branch `feat/bot-edge-snap` · worktree `.worktrees/bot-edge-snap` · 2026-08-21

Small follow-up to `website-mobile-responsive`, so design and plan are one document rather than two.

## Problem

The bot became draggable and now stays wherever it is dropped, including stranded mid-screen over
content. The owner wants it to settle against a side: "when it move it goes to a side (left or right
side) of the screen (dont stay on middle where placed)".

## Design decisions

1. **Horizontal snap only — vertical stays where dropped.** This is the chat-head convention
   (Messenger, iOS AssistiveTouch): the user chooses the height, the app chooses the side. Snapping
   to a full corner would throw away the vertical placement the user just made.
2. **Nearest edge by the bot's centre**, tie broken to the right, since right is the resting default.
3. **The snapped margin matches the CSS resting inset** — `right: clamp(12px, 2.6vw, 26px)` — so a
   snapped bot sits exactly where an undragged one does, rather than at some new arbitrary gap. The
   pure function replicates that clamp in JS.
4. **Animate the snap, not the drag.** The drag must track the finger 1:1, so the `left` transition
   is gated behind a `cbot--snapping` class applied on release and removed when it ends.
5. **Flip the wrapper's alignment when parked left.** `.cbot` is `align-items: flex-end`, so its
   children hug the right edge. Parked on the left with the chat closed the wrapper is only as wide
   as the FAB, but opening the panel widens it and the FAB would visibly jump right. A `cbot--left`
   class switches to `flex-start`.
6. **Re-snap on resize**, so a rotated or resized window leaves the bot on an edge rather than
   floating inside the new viewport.

## Baseline — recorded 2026-08-21, GREEN

`npm test` 6/6 · `npm run lint` clean · `npm run build` 1.04s (the 961kB three.js chunk warning is
pre-existing and expected).

## Tasks

### Task 1 — RED: spec the snap math
- **File:** `src/lib/botSnap.test.js` (new)
- Spec `snapToEdge(left, width, viewportWidth)` → the snapped `left`, and `edgeMargin(viewportWidth)`:
  - `edgeMargin` replicates `clamp(12px, 2.6vw, 26px)`: 375 → 12, 800 → 20.8, 1280 → 26
  - bot left of centre snaps to the left margin
  - bot right of centre snaps to `viewportWidth - width - margin`
  - decided on the bot's CENTRE, not its left edge
  - exact tie snaps right
  - a bot wider than the viewport clamps to the margin and never goes negative
- **Verify:** `npm test` fails on the missing module.

### Task 2 — GREEN: implement `src/lib/botSnap.js`
- **Verify:** `npm test` all green, spec unchanged.

### Task 3 — Wire it into ChatBot
- **File:** `src/components/bot/ChatBot.jsx`
- On drag end (real pointerup AND pointercancel — both leave the bot somewhere), snap the x, keep the
  y, persist the snapped position, and set a `snapping` state for the duration of the animation.
- Re-snap inside the existing resize handler.
- Derive `onLeft` from the snapped position for the alignment class.
- **Verify:** lint, build, test all pass.

### Task 4 — CSS for the snap
- **File:** `src/styles/chatbot.css`
- `.cbot--snapping { transition: left 0.28s <decelerating ease>, top 0.28s <same> }` composed with the
  existing opacity/transform/visibility transition, `.cbot--left { align-items: flex-start }`, and
  both added to the existing `prefers-reduced-motion` block.
- **Verify:** drag from the middle and watch it glide to the nearer edge; with reduced motion it
  arrives instantly.

### Task 5 — Browser verification
- Drop the bot left of centre → parks on the left edge at the margin; right of centre → right edge.
- Vertical position preserved on both.
- Click still opens the chat; opening it while parked left does not make the FAB jump.
- Position survives reload; resize keeps it on an edge.
