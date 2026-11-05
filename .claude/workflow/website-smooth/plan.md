# Website: smooth, slower scrolling without flicker: plan

Phase 3 · design: `design.md` · paths are relative to `GoYo website/frontend/`

## Baseline (phase 2, `main` @ `e1d8fcc`)

| Check | Result |
|---|---|
| `npm run lint` | clean |
| `npm test` | 7 files, 74 passed |
| `npm run build` | 7 pages prerendered |
| `wrangler --dry-run` | 136 files |
| Live audit, 28 page/size runs | clean |

Scroll probe, home page (worst frame / frames over 50ms / long-task total):
- desktop 1×: 549 ms / 6 / 0.5 s
- desktop 4×: 1,813 ms / 99 / 8.7 s
- phone 4×: 1,896 ms / 49 / 4.3 s

Trace, desktop 4×, bot blocked: script ~5 s, layerize 1.9 s, paint 1.3 s, commit 1.2 s, style
1.1 s.

## Tasks

**T1 · Bot on demand.**
- `ChatBot.jsx`: drop the `WAKE_EVENTS` arming. The avatar mounts the first time the chat opens
  (`avatarReady` is set in `toggle()`).
- `TravellerBot.jsx` takes `active`, and the Canvas uses `frameloop={active ? 'always' :
  'never'}`, so a closed chat holds a still frame.
- Verify: no `TravellerBot` request while scrolling; it loads on the first open and the loop
  stops on close.

**T2 · Slower, calmer wheel.** `SmoothScroll.jsx`: `wheelMultiplier: 0.75` and `lerp: 0.08`,
with a why-comment (touchpad inertia).
- Verify: touchpad-style input travels about 75% of before, with no catch-up jumps.

**T3 · LivePhone on the compositor.** Plain divs, with no `useScroll`/`useSpring`/`m.div`.
- CSS `@supports (animation-timeline: view())`: the keyframes `live-phone` (`rotateX(var(--tilt))
  scale(.94) translateY(var(--lift))` → upright at 40–60% → a small tip back), range `cover`.
- Calmer defaults: tilt 10deg, lift 24px; Hero and Features pass theirs as CSS variables.
- Drop the screen pan (`.screen-pan`).
- Reduced motion turns the animation off.

**T4 · ParallaxMedia on the compositor.** CSS keyframes `parallax` (translateY ±travel, scale
zoom→cover), range `cover`, with `--travel`/`--zoom` as variables. No JS.

**T5 · Hero on the compositor.** A view timeline on `.hero`, range `exit-crossing`:
- photo drift 0 → 15% (phones) / 30% (≥1024)
- copy lift 0 → −48px, fading to 0.2 by 75%
- device lift 0 → −60px

Removes `useScroll`/`useSpring`/`useTransform`; the entrance animations stay.

**T6 · StoryScroll.**
- The route fill becomes a CSS named view timeline on `.story-track`
  (`view-timeline-inset: 60% 40%`, so the line at 60% drives it).
- The pinned phone's endless drift becomes a CSS keyframe animation, not a JS loop.
- The chapter turn spring and the screen swap stay.

**T7 · Download pass arrival, CSS.** Range `cover 0% cover 50%` (the old 'start end' → 'center
center'). The pointer tilt stays JS on fine pointers.

**T8 · Features RailCard, CSS.** `view(inline)` in the rail, range `cover`, scale .9 → 1 → .9.

**T9 · Remove what is now unused:** `hooks/useScrollProgress.js`, `SCROLL_SPRING`, the
`.screen-pan` rules, and stray imports. Grep first. Lint clean.

**T10 · Verify (no commit).**
- lint, test, build, dry-run.
- Probes before and after: desktop 1×/4×, phone 4×, and a new touchpad pattern; plus the trace
  categories.
- Filmed scroll: no flashes.
- Dev-React hydration sweep, motion on and reduced.
- Audit at 4 sizes.
- Screenshots: phones still tilt and photos still drift in Chrome, and are still without
  support.

**T11 · Records.** `review.md`, CODEBASE_MAP §5 (the motion rule: scroll-linked motion is CSS),
and memory.

Commits: T1+T2 `fix(website): the 3D bot waits for the chat; slower, calmer wheel`; T3–T9
`perf(website): scroll-linked motion runs on the compositor`; docs.
