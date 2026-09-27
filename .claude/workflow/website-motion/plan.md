# Website motion pass: plan

Worktree `O:\GoYo App\.worktrees\website-motion`. All paths are relative to `GoYo website/frontend/`.

## Baseline (2026-09-27), GREEN
- `npm run lint`: clean
- `npm test`: 20 passed
- `npm run build`: OK

`lenis@1.3.26` was added after the baseline was recorded.

## Tasks

1. **`lib/motion.js`:** add `SCROLL_SPRING`. Add `hooks/useScrollProgress.js`, which returns
   spring-smoothed `useScroll` progress for a target (optional container and axis).
2. **`components/SmoothScroll.jsx`:**
   - Lenis for fine pointers only, not under reduced motion.
   - Options: `autoRaf`, `allowNestedScroll`, `anchors: { offset: -88 }`.
   - Mounted once in `Root`. `index.css` switches off CSS smooth scrolling while Lenis runs.
   - A `SkipLink` component moves focus to its target.
3. **`components/LivePhone.jsx`:**
   - A tilt, scale and parallax body with an inner screen pan, all gated by `useReducedMotion`.
   - CSS: `.live-phone` (perspective), `.live-phone-body`, `.screen-pan` (scale 1.08 while moving).
4. **`StoryScroll`:**
   - Chapters use `LivePhone`.
   - The pinned stage turns between chapters (rotateY alternating, on a spring) and drifts slowly.
   - The route fill is spring-smoothed.
   - Chapter titles use `WordReveal`.
5. **`components/WordReveal.jsx`:** masked words rise with a stagger, once in view. Used by the
   Details and Download headings and the story titles.
6. **Hero:**
   - The scroll values are spring-smoothed.
   - The copy lifts and dims as the hero leaves.
   - The desktop phone becomes a `LivePhone`, keeping its entrance.
7. **Features:**
   - On phones, rail cards scale with their horizontal scroll position (a `RailCard` using a
     container axis-x `useScroll`).
   - The device cards use `LivePhone`.
   - The saved photo uses `ParallaxMedia`.
8. **Download:** the pass tips upright (rotateX) and rises, linked to scroll, replacing the one-shot
   entrance. The desktop pointer tilt stays.
9. **`PageHeader`:** the photo uses `ParallaxMedia` (a slow zoom-out).
10. **Verify:**
    - Lint, test and build.
    - The layout audit (7 pages × 7 viewports).
    - Reduced motion is static.
    - Lighthouse mobile (TBT and INP must not regress).
    - A frame-capture GIF of the phone story at 390px, as proof of motion.
    - Code review.
