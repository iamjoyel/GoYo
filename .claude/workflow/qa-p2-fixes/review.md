# QA P2 fixes — code review

Branch `fix/qa-p2-fixes` (13 commits over `758091b chore(release): 1.0.0+36`),
reviewed 2026-09-16 at level **high**: one whole-branch `/code-review` pass, plus a
stage-A reviewer per bug during the build (their findings were fixed in-bug and are
listed in `design.md`).

Final suites: backend **676 passed** (baseline 642), Flutter **504 passed**
(baseline 481), `flutter analyze` clean, `py_compile main.py` OK.

## Findings from the branch review

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | **Major** | `saved_page.dart:3695` — `rebuildTripFields` replays the stored `extra_buffer_minutes`. A Quick Build trip that was **edited and saved on 1.0.0+36** already has the old rebuild's injected 15 in its stored payload (and no `mode`), so its first edit after updating overflows full days and drops spots — the A-06 buffer cause, for that one population of trips. | **Deferred — accepted by the user 2026-09-16; to be noted for closed testers.** No reliable fix: a wizard trip can legitimately store 15, so the stored value cannot tell "injected" from "chosen". It only affects trips saved *after* an edit on the closed-test build (in-memory edits do not survive the app update), heals as soon as the trip is rebuilt with Quick Build, and the new build never writes an injected buffer again. |
| 2 | Minor | `plan.py:206` — when dates are shortened and the spots are re-sliced, the old per-day themes were still applied by index, labelling days with districts they no longer hold. | **Fixed** in `af42128`: themes carried only while the day assignment is kept; one helper decides both. Test added and seen to fail first. |

No critical findings.

## Findings from the per-bug stage-A reviews (all resolved)

| Bug | Finding | Outcome |
|---|---|---|
| A-03 | Spec-named Flutter test ("omits the coordinates") missing | Added |
| A-03 | A 400-digit integer coordinate raised `OverflowError` → HTTP 500 (also via `day_locations`) | Fixed `7cef232` |
| A-06 | Shortened dates: more day lists than days dropped spots | Fixed `ebceb46` |
| A-06 | An 81+ char composer theme went blank on edit | Fixed `ebceb46` |
| A-06 | Drag-reorder / move-to-day rebuilt days without their theme | Fixed `1f38ff5` |
| A-06 | Two stale comments | Fixed `ebceb46` |
| A-06 | A must-see id in no day list gets the pace-limit reason | Not fixed — the app cannot send that shape |
| A-01 | An admin starting rating of 0 with count > 0 now shows "★ 0.0" on three badges | Not fixed — needs admin validation (seed rating 1–5); follow-up |
| A-08 | Reduced motion untested; comment gave the wrong reason for measuring | Test + comment fixed `a961ff8` |
| A-08 | Explore's fully-expanded places sheet and Home's pull-to-refresh spinner still sit under the banner (now tappable) | Not fixed — pre-existing, low |

## New defects found while fixing (not in the QA report, not fixed)

- **"Drop on a day tab to move" cannot work.** The timeline hint advertises it and
  the day tabs are `DragTarget`s, but nothing in the app is a `Draggable` carrying a
  leg — the timeline is a `ReorderableListView`. `_moveLegToDay` is unreachable.
- **A map-picked base shows as a bare house number** ("99" for "99, Kirkgate"):
  `itinerary_state.dart:222` keeps only the text before the first comma.
- `_baseLoc`'s hardcoded Edinburgh stay placeholder (deferred from A-03 by decision).

## Tester note for the release carrying these fixes

> If you edited a Quick Build trip and saved it on build 1.0.0+36, removing a spot
> from that saved trip may still drop other spots once. Rebuilding the trip with
> Quick Build clears it; trips built or saved on this build are not affected.
