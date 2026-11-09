# Trip-scoped completion marks — plan

Baseline (worktree at cac565f): see "Baseline" below.
Tasks were small and touched two shared files, so they ran inline (one
session) rather than one subagent each; phase 6 `/code-review high` is the
independent check.

### Task 1 — Failing tests
- **Files:** `flutter_app/test/trip_completion_test.dart` (new)
- **Change:** trip A mark not visible in trip B; marks survive a restart per
  trip; same place on two days, and twice on one day, tracked separately;
  legacy global set dropped; a slow load can't land on the next trip; the
  spot sheet / History-save / Home-open wiring (source checks).
- **Verify:** `flutter test test/trip_completion_test.dart` → fails to compile
  (no `beginTrip`, `spotCompletionKey`).

### Task 2 — Trip-keyed store in `ItineraryGlobalState`
- **Files:** `flutter_app/lib/models/itinerary_state.dart` (lines 78-98, 151-154)
- **Change:** `spotCompletionKey(day, leg)`, `activeLocalSaveId`,
  `tripGeneration`, `beginTrip()`, `loadCompletedSpots()` (by trip, legacy
  key removed), `persistCompletedSpots()` (to every record key),
  `isSpotDone`, `markSpotDone` (returns all-spots-done), `forgetTripMarks`.
- **Verify:** new test file green.

### Task 3 — Callers
- **Files:** `flutter_app/lib/saved_page.dart` (247, 383-403, 604-625,
  685-711, 731-765, 811-818, 836-838, 1025-1030, 1110-1118, 1260-1281,
  1331-1368, 1508-1512), `flutter_app/lib/home_page.dart` (490, 577-598)
- **Change:** use the state API; trip switches go through `beginTrip`;
  History/local saves only adopt their id for the same trip generation and
  then persist pending marks; deletes forget marks; the sheet marks a stop
  only for a check-in made in that sheet; Home tags local-store records.
- **Verify:** `flutter analyze --no-fatal-infos`, full `flutter test`.

## Baseline
At cac565f plus the new (red) test file only:
- `flutter analyze --no-fatal-infos`: 106 issues, every one in
  `test/trip_completion_test.dart` (undefined `beginTrip`, `markSpotDone`,
  `isSpotDone`, `historyTripKey`). Zero elsewhere.
- `flutter test`: +1319 -1. The one failure is `trip_completion_test.dart`
  failing to compile for the same reason (the red step). No pre-existing
  failures.
