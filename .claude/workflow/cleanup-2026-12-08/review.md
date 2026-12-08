# Cleanup 2026-12-08 — review

Branch `chore/cleanup-2026-12-08`, three commits, reviewed at `high`.

## What the audit actually found

A fresh dead-code pass over all four components, by import graph and a
reference count per declaration rather than grep counts (the method the
2026-10-15 audit settled on). The verdict is the same as then: **the
codebase is lean — no orphan files anywhere.**

| Component | Files scanned | Orphan files | Dead declarations |
|---|---|---|---|
| backend | 150 `.py` | 0 | 2 |
| admin_dashboard | 64 `.ts/.tsx` | 0 | 2 |
| GoYo website | 69 `.js/.jsx` | 0 | 1 |
| flutter_app | 135 `.dart` | 0 | 0 |

Five declarations, 25 lines. Everything else the scan flagged was a false
positive worth writing down, because the next audit will flag them again:

- **FastAPI route handlers** are reached by decorator, not by name — 151 of
  them. Any name-based scan must skip decorated defs or it reports the whole
  API as dead.
- **Dart extensions** are invoked through their methods. `SafeMapCamera` and
  `GoYoTypeInherit` look unreferenced by name and are called 18 times
  between them. `SafeMapCamera` is the NaN guard that stopped 3,474
  telemetry reports in four days — deleting it would have been the worst
  outcome available.
- `admin_dashboard/src/test/setup.ts` is wired through `vite.config.ts:23`,
  not imported by any source file.

## Kept on purpose

- **`preferences.VISITED_PLACE_WEIGHT`** — declared, never read, so visits
  teach nothing. That is recurring bug shape #5 (*fields written but never
  read*), i.e. an open missing-wiring bug. Deleting it removes the evidence
  rather than the problem; wiring it changes what the recommender does and
  is not cleanup.
- **`_build_hog`** — the owner chose to keep it.
- **`backfill_image_variants.py`, `dev_sqlite.py`** — entry points, run by
  hand and by `.claude/launch.json`.
- **`/api/app/places/in-bounds`, `/api/connect/likes/{email}`** — the
  2026-10-15 audit kept these until every install was past build +41.
  Production has shipped +53/+55 since, but "no install older than +41
  exists" is not something this session can prove, and the cost of being
  wrong is a hard break on a stranger's phone. Still kept.

## Findings

| # | Severity | Where | Outcome |
|---|---|---|---|
| 1 | Nit | `pages/Locations.tsx:247` | **Fixed** — and it went further than the finding |

**1.** Nine of ten page-arithmetic sites went through `lib/pager`; this one
still spelled the clamp out as `Math.min(page, pageCount)`, two lines under
its own `lastPageOf` import. Not a defect — `page` starts at 1 and every
writer keeps it there, so the missing lower bound was unreachable.

Fixing it surfaced something the finding had not: `pageCount` existed in
that file **only** to feed `safePage`, so routing the clamp through
`clampPage` orphaned it (`tsc` caught it immediately: TS6133). Locations is
now one line shorter rather than one line different.

No correctness findings.

## Verification

Behaviour-preservation is checked, not asserted. The old and new expressions
were compared exhaustively at all ten sites — `pageSize` 1/8/25/50/100,
`total` 0…420, `page` −3…40, **277,860 combinations, identical at every
one**, including the empty-match and negative-page cases the two clamp sites
relied on.

| Check | Baseline | After |
|---|---|---|
| admin eslint | clean | clean |
| admin `tsc -b --noEmit` | clean | clean |
| admin vitest | 21 files / 230 | **22 files / 238** (+8 pager) |
| admin build (`VITE_API_ORIGIN` set) | clean | clean |
| website eslint | clean | clean |
| website vitest | 10 files / 131 | 10 files / 131 |
| website build | 7 pages prerendered | 7 pages prerendered |
| backend `py_compile` | OK | OK |
| backend `itinerary/` + travel/deletion suites | — | **501 passed, 4 skipped** |

The backend ran against the main checkout's venv, whose pins predate #131;
CI runs the full file list on the new pins. `flutter_app` was not touched,
so its suite was not re-run.

## Also done under this branch

- 28 stale worktrees removed and 40 merged/superseded local branches
  deleted. Three branches looked unmerged and were each proved redundant
  before deletion: `fix/checkin-race` had no unique non-merge commits,
  `claude/laughing-leakey-c63a9c`'s prerender work is in main byte-identical
  (`mount.js` compares equal), and `fix/late-signin-deletion` (`be741a5`)
  was superseded by `dc4ff5f` via #102, which carries 56 more test lines.
- `chatbot-redesign/` deleted (291 MB, entirely untracked).
- Two recorded follow-ups turned out already closed: `cd.yml` lost
  `packages: write` in #24, and the three stray docs were committed in #105.
