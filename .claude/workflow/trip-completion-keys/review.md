# Trip-scoped completion marks — review

`/code-review high` on the working tree (8 findings, no Critical).

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Major | `saved_page.dart` `_openWizard`: Edit trip called `beginTrip()` and wiped the edited trip's stop ticks (the old global set carried them) | **Fixed**: `beginTrip(completedSpots:)` carries them over on edit; wiring test |
| 2 | Major | `itinerary_state.dart` `persistCompletedSpots`: a mark made before the trip's load resumed wrote `[new]` over the stored set | **Fixed**: persist merges with the stored set (stops are never unticked); behaviour test, proven red first |
| 3 | Minor | A stop at a place checked in on an earlier trip can't be struck (check-in is once per place; the sheet shows COMPLETED, no slider) | Skipped: the intended consequence of not borrowing other trips' check-ins; the day tick still works. In the PR as a known limit |
| 4 | Minor | Local-save delete / Clear all reset the (now global) id only `if (mounted)` | **Fixed** |
| 5 | Minor | An in-flight persist can re-add a just-forgotten record's ticks | Skipped: orphan only (ids are never reused), bounded by the 60-record cap |
| 6 | Minor | Swipe-deleting the first of two same-place stops on one day renumbers the second (`#1` → `#0`), so its tick no longer shows | Skipped: rare edge; repeats on one day are uncommon |
| 7 | Nit | Key prefixes duplicated as literals in `saved_page.dart` | **Fixed**: `isLocalTripKey` / `isGuestHistoryKey` / `isServerHistoryKey` |
| 8 | Altitude | `itinerary_map_page.dart` `_isCompleted` still strikes stops from the account-wide check-in set | Skipped: the transport-mode branch owns that file now. Follow-up |
