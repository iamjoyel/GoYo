# Fuzzy search — plan

## Baseline (worktree `.worktrees/fuzzy-search`, branch `feat/fuzzy-search`, from `adb2b23`)

- Backend CI explicit list: **858 passed, 8 skipped**.
- Flutter: `flutter analyze --no-fatal-infos` no issues; `flutter test` **1002 passed**.

The tasks follow `design.md` (the approved plan), built inline and test-first:

1. `backend/fuzzy_search.py` + `test_fuzzy_search.py` (added to CI's list).
2. `GET /api/app/places/fuzzy` + `test_search_api.py` (added to CI's list).
3. Photon fallback in `geocode_area_candidates`, and spots-first area ordering.
4. Explore: the debounced fuzzy request, rank/fallback merge (a pure function), and rank order
   (apple-design skill first).
5. Quick Build: a "Building your trip for X" snack when the typed name was corrected.
6. Verification: local backend + debug APK on the emulator.
