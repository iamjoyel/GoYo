# Trip quality — review

`/code-review high` over `main...feat/trip-quality`. Six findings, all resolved
in `b7e5731`. No criticals.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | **Major** | Expansion measured once and rebuilt once; stretching visits absorbs a meal-hour jump, so the rebuilt day ended 16:45 against an 18:00 window — the same class of bug the change was written to fix | **Fixed** — measure/rebuild loop, capped at 3 rounds, re-planning each round from BASELINE visit lengths so a stretched visit is never re-stretched past its own maximum. Reproduced before (16:45) and after (18:00) |
| 2 | **Major** | Standing preferences re-seeded on every `initState`; the itinerary screen is rebuilt on every open, so an interest deselected *for this trip* came back | **Fixed** — `ItineraryGlobalState.travelPrefsSeeded` gates the seed to once per session |
| 3 | **Major** | Capacity notice rode in `repairs`, which the app titles "Your plan was adjusted" — nothing was adjusted | **Fixed** — moved to `summary.capacity_note` with its own "About this destination" card |
| 4 | Minor | `_add_breaks` could emit a 3-minute break leg | **Fixed** — `_MIN_BREAK_MINUTES = 10`, mirroring `_MIN_MEAL_MINUTES` |
| 5 | Minor | `saveTravelPrefs` unawaited; two quick taps could land out of order and drop the second | **Fixed** — saves chained through `_pendingSave` |
| 6 | Nit | `if src in under` unreachable — `over` and `under` are disjoint by construction | **Removed**, replaced with the invariant as a comment |

## Verified after fixes

| Check | Baseline | After |
|---|---|---|
| `py_compile main.py` | OK | OK |
| backend pytest | 346 | **374** |
| `flutter analyze --no-fatal-infos` | clean | clean |
| `flutter test` | 220 | **237** |

## Known, accepted

- A meal-hour jump still leaves a visible gap between the last break and lunch
  (e.g. 11:12→12:00). The day now *ends* at its window, so the reported bug is
  fixed, but the plan does not say what happens in that gap. Pre-existing
  behaviour of meal anchoring, made more visible by expansion. Worth a follow-up.
- Expansion runs for `respect_order` rebuilds too, so a drag-reorder also
  re-stretches visits. Judged desirable; flagging it as a deliberate choice.

## Not verified

Device verification did not run: the handset was asleep and locked
(`mWakefulness=Dozing`, `mDreamingLockscreen=true`), and unlocking needs the
owner's credentials. Backend changes also need a deploy before the device can
exercise them — the app talks to api.goyonders.com, which is still on `dca13a2`.
