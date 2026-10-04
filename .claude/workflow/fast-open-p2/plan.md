# Fast open PR 2 — task plan

Branch `perf/fast-open-p2`, worktree `.worktrees/fast-open-p2`, from `main` 18740ab.
Design: `design.md` (approved 2026-10-02). User decisions: backend ETag change **yes**;
build now, **ship as +42 after the 2026-10-08 re-apply**; design approved.

Every task: test first (RED quoted), exact-string edits, no formatter, one commit, full
suite + analyzer green. Implementer reads `scratchpad/fast-open-conventions.md` first. Each
task gets a fresh implementer and a separate read-only reviewer; ≤ 2 agents at a time. UI
tasks (T9, T10, T13) load the `anthropic-skills:apple-design` skill first.

## Backend (first)

### T1 — ETag + 304 on the per-user places list; two stale comments
- **Files:** `backend/main.py` `get_app_places` (~4395-4430); `register_push_device`
  docstring (~4207); `backend/retention.py` (~151-153); new `backend/test_places_etag.py`;
  `.github/workflows/ci-backend.yml` (add the new test file to the explicit list).
- **Change:** for `?email=` (signed-in) responses compute a weak ETag (md5 of the sorted
  JSON of exactly what is returned, after limit/offset), return a bare 304 **with the ETag
  header** on an exact `If-None-Match` match, else 200 with `ETag` and
  `Cache-Control: private, no-cache` (per-user body must never sit in a shared cache). The
  shared no-email path: also put the ETag on its 304. Comments: registration is "at most once
  a day while the app is used" (fast-open PR 1).
- **Verify:** `pytest test_places_etag.py` (200 + ETag; 304 on match; 200 on mismatch; a
  pending place of the caller changes the ETag; another user's pending place does not; no-email
  path unchanged) + the CI list.

## App — cache layer

### T2 — ApiCache: ETag / If-None-Match, 304, foreground dedupe, clearMemory
- **Files:** `flutter_app/lib/services/api_cache.dart`, `test/api_cache_test.dart`.
- **Change:** `fetcher` becomes `(Uri, {Map<String,String>? headers})`; ETags kept in memory
  and in prefs `api_etag:<key>` (old entries without one still read); send `If-None-Match`
  when an ETag is held; a 304 refreshes the entry's timestamp (memory + disk) and returns the
  stored body (and is not a failure); concurrent foreground gets of one key share one request;
  `clearMemory()` drops `_mem`, `_refreshing`, `_failures`, ETags in memory.
- **Verify:** tests for 304 path, header sent only with an ETag, dedupe of two concurrent
  expired gets, clearMemory, old-format entry still read.

### T3 — One key per resource: places and itineraries
- **Files:** `explore_page.dart` (first `_fetchPlaces` waits for the email), `saved_page.dart`
  (places `?email=<encoded>` when signed in; itineraries encoded email), `home_page.dart`
  (fix the stale "same cached entry" comment), `itinerary_wizard.dart` `_fetchAllPlaces` and
  `itinerary_map_page.dart` `_loadPlaceData` (places through ApiCache under the same key).
  A small shared helper `placesUri(email)` (in `api_config.dart` or a new
  `services/places_source.dart`) so the key cannot drift again.
- **Verify:** source guards: every `/api/app/places` GET goes through the helper; no raw
  `http.get` of places remains; Saved itineraries URL uses `Uri.encodeComponent`.

## App — saved spots

### T4 — SavedSpotsStore: state, persistence, one deduped load
- **Files:** new `lib/services/saved_spots_store.dart`, `test/saved_spots_store_test.dart`.
- **Change:** ChangeNotifier singleton; `ids` (unmodifiable), `status` (unknown / loaded /
  failed), `load({force})`: guest → `GuestStore.savedPlaceIds()`; signed in → paint from prefs
  `saved_spots_v1` = {email, ids, at} (email-scoped, written only for the signed-in account),
  then one in-flight-deduped GET `/users/<encoded>/saved-places` (10 s) through a
  `@visibleForTesting client` seam; on failure keep the last ids and set `failed`.
  `clear()` for sign-out.
- **Verify:** tests: disk paint before network; dedupe; failure keeps ids + status failed;
  another account's disk entry ignored; guest path reads GuestStore; nothing shown as a
  measured empty until a real answer.

### T5 — SavedSpotsStore mutations: optimistic, rollback, outcome
- **Change:** `save(id)`, `unsave(id)`, `clearAll()` apply at once, notify, call the existing
  endpoints (POST/DELETE `/{id}`, DELETE `/clear`), and on non-200/throw roll back and return
  `LoadOutcome.failed`; a per-id sequence number so a late reply to an older toggle cannot
  overwrite a newer one; guests go through GuestStore. Persist after success.
- **Verify:** tests for success, rollback on 500/throw, out-of-order replies, guest path,
  clearAll rollback.

### T6 — Guest migration keeps what failed
- **Files:** `services/guest_store.dart` `migrateToAccount`, test.
- **Change:** check each POST's status; remove only accepted IDs from the guest list; then
  `SavedSpotsStore.load(force: true)`.
- **Verify:** test with one failing POST: that ID stays in the guest list.

### T7 — Explore reads and toggles through the store
- **Files:** `explore_page.dart` (`_savedPlaceIds` → store; delete `_fetchSavedPlaces` and its
  double fetch; `_toggleSavePlace` → store; failed outcome → snack "Couldn't save that spot.
  Try again." / "Couldn't remove…", matching the Saved page's wording); listener on the store.
- **Verify:** source guards (no `/saved-places` GET in explore_page.dart; toggles call the
  store); existing Explore tests green.

### T8 — Place sheet (standalone) toggles through the store
- **Files:** `widgets/place_sheet.dart` `PlaceSheetDeps.standalone.toggleSave` → store (guest
  saves persist; rollback + snack via the sheet's context).
- **Verify:** guard + a unit test of the standalone deps with the store's client seam.

### T9 — Saved page on the store: three states, offline, no spinner flash
- **Files:** `saved_page.dart` (`_fetchSavedPlaces` → store ids + cached places; failure with
  nothing to show → a failure state with "Try again" instead of "No saved spots yet"; offline
  with a cached copy → the grid; changes from the store update the grid without the full-page
  spinner; unsave/clear-all through the store).
- **Also (from T3 review):** `saved_page.dart` ~213-218 and ~335-337 comments say `_placesById` /
  `_findPlace` hold "every approved place" — since T3 it also holds the traveller's own pending
  spots; reword (lookups only come from plan legs, which the planner fills with approved places).
- **Verify:** widget tests with the store seam + ApiCache fetcher: offline cold open shows the
  cached grid; nothing cached + failure shows the failure state, not the empty state; empty
  only on a real empty answer. Apple-design skill for the failure state.

### T10 — Profile count and itinerary map from the store; ProfileCache stops fetching
saved-places
- **Files:** `profile_page.dart` (count = store when loaded; keeps the PR 1 "Saved spots"
  label until known), `services/profile_cache.dart` (drop the `/saved-places` request and
  `refreshSavedCount`; disk `saved_count` remains as the first-paint fallback),
  `itinerary_map_page.dart` (ids from the store, listening).
- **Also (from T6 review):** right after sign-in the store still holds the guest's ids
  (`isGuest` true) until its first `load()` claims the account — every reader (Profile count, map)
  must call `load()` on open and must not trust `status == loaded` before it.
- **Also (from T3 review):** the itinerary map now reuses a places list up to 2 min old with no
  onRefresh; when a stop's place id is missing from `_placesById`, re-fetch once with `force: true`
  before showing "Spot details are unavailable right now".
- **Verify:** profile tests updated; a source guard that `/saved-places` is requested only by
  saved_spots_store.dart and guest_store.dart.

### T11 — Retire SavedSpotsSync
- **Files:** `services/app_sync.dart` (delete the class once nothing references it), any
  leftover bump sites.
- **Also (T6 re-review):** when a signed-in save/unsave of id X is ACCEPTED, call
  `GuestStore.removeSavedPlace(X)` (no-op if absent) so a leftover guest id retried on a later
  launch can never re-save a spot the traveller explicitly unsaved (the explicit choice wins). Test it.
- **Also (T7 review nit 3):** pin the request count with a `gets` counter on the store's client — Explore
  open = 1 `/saved-places` GET, a toggle = 0 GETs, a bump that reaches Explore + Saved + Profile + map = at
  most 1 — and one test with a delayed reply that sees the instant (optimistic) fill on a frame.
- **Verify:** `grep SavedSpotsSync lib` empty; suite green.

## App — other calls

### T12 — ProgressSync.refresh: one deduped, encoded fetch
- **Files:** `services/app_sync.dart` (`refresh(email, {maxAge: 60 s})` with in-flight dedupe
  and a client seam), `explore_page.dart` `_fetchProgress` → it, `profile_cache.dart` progress
  part → it.
- **Verify:** tests: two callers within 60 s → one GET; encoded email.

### T13 — Bell: parallel, cached, honest offline; Home pull-to-refresh refreshes
- **Files:** `home_page.dart` `_fetchNotifications` (two GETs in parallel via ApiCache,
  `cacheKey: 'notifs:<email>'` / `'app-updates'`, separate failure handling; the last known list
  shows offline), `_markNotificationsViewed` (badge clears at once; invalidates `notifs:`),
  stale "deleted server-side" comments, `RefreshIndicator` → `fetchData(force: true)` + bell.
- **Verify:** widget/source tests: offline cold start with a cached notif shows the badge;
  pull-to-refresh calls get with `force: true`.

### T14 — Push: one registration per sign-in
- **Files:** `services/push_service.dart` `_register` (share an in-flight registration of the
  same token+session).
- **Verify:** source guard + memo tests green.

### T15 — Sign-out clears every cache
- **Files:** `main.dart` `_logOut`, `login_security_page.dart` (account deletion),
  `services/avatar_cache.dart` (`clear()`: disk store + evict), tests.
- **Change:** `ApiCache.instance.clearMemory()`, `SavedSpotsStore.instance.clear()`,
  `AvatarCache.instance.clear()` — placed so `server_logout_test`'s pinned order holds.
  **`clearMemory()` must run BEFORE `prefs.clear()`** (T2 review): a flight landing between
  the two would otherwise write its body to disk while still current.
  **`SavedSpotsStore.instance.clear()` must run AFTER `prefs.clear()`** (T4 review): `clear()`
  notifies, and a page reloading on `unknown` before the wipe would repaint the signed-out
  account's disk copy while prefs still name it.
  **Also (T5 re-review, N6):** in `saved_spots_store.dart` ~301, the branch that forgets a signed-out
  session's changes calls `_forgetChanges()` (which wipes `_touchedAt`/`_clearedAt`) but leaves
  `_inFlight`; use `_changes.clear(); _inFlight.clear();` there instead, with a test for N6
  (loaded {1,2} → forced load out → save(5) folded → unsave(2) out → prefs.clear() without
  store.clear() → unsave 200 dropped → same account back → old load answers [1,2] ⇒ must stay {1,5}).
- **Also (T12 review, finding 4):** `OfflineVisitQueue`'s in-memory queue and `pendingPlaceIds`
  (`services/offline_visit_queue.dart` ~51, ~170) are not scoped to the signed-in account and survive
  sign-out's `prefs.clear()` (which wipes only the persisted copy), so A's pending ticks show on B's
  map and A's queued claim can sync after sign-out. Clear the queue's memory on sign-out (or filter
  by the signed-in email) — decide and test. Since 836807e a stray claim landing while the new
  account's `/progress` is in flight gets that correct reply DROPPED (`_applies` changed), so the
  queue must apply a synced claim to ProgressSync only when the item's `user_email` is the signed-in
  account — that closes both windows (T12 re-review). Also Explore's `_fetchProgress` paints
  through `hasData` after a failed refresh; with the queue scoped, nothing stray can be there.
- **Also (T6 re-review nit):** `_checkAuth`'s `unawaited(GuestStore.migrateToAccount(email!))` → use the
  local: `if (email != null && email.isNotEmpty) unawaited(GuestStore.migrateToAccount(email));`.
- **Also (T7 review nit 2):** Explore seeds its mirror from `store.ids` with no owner check; after sign-out
  A → sign-in B the mirror holds A's ids until B's `_claim` (invisible only by ordering). With `clear()`
  after `prefs.clear()` this closes — assert it: a fresh store after sign-out + sign-in holds nothing of A's.
- **Verify:** server_logout_test + new guard.

### T16 — Profile: a stale /user avatar never reverts a fresh upload
- **Files:** `profile_page.dart` (`_loadUserData` ignores `r.avatarPath` if an upload landed
  after the refresh began).
- **Verify:** widget test with a held refresh and a simulated upload.

### T17 — ApiCache: an unchanged body is not rewritten to disk on every poll (from T13 re-review)
- **Why:** since T13 the bell's notifications use `persist: true` with `ttl: Duration.zero`, so every
  30 s poll runs `ApiCache._store` → `prefs.setString('api_cache:notifs:<email>', ...)` even when the
  body is identical. On Android the legacy SharedPreferences rewrites the WHOLE prefs XML, which also
  holds the cached places list and feed. Likewise a 304 refreshes the disk stamp on every revalidation.
- **Change:** `_store` skips the disk write (memory stamp still updated) when the body and tag equal what
  this process last wrote to disk for the key AND that write is younger than a threshold (e.g. 10 min);
  the disk stamp only feeds cold-start staleness and `peek(maxAge: 14 days)`, so a ≤10 min older stamp
  is harmless. Keep every detached re-check intact.
- **Verify:** api_cache tests: two identical stores within the window → one prefs write; a changed body →
  written; after the window → written; invalidate/clearMemory reset the bookkeeping.
- **Also record (not fixing):** a failed Clear all / swipe DELETE is silent (rows return on the next poll,
  pre-existing); the bell sheet still waits on its forced fetch (≤30 s on a stalled network) — could paint
  first and refresh in place later.

### T18 — Explore add-spot sheet: no setState on a closed sheet (T7 review nit 4, pre-existing)
- **Files:** `explore_page.dart` ~990, ~1025, ~1075, ~1092 — `setSheet(...)` after `await showTimePicker`
  / `pickImage` / upload with no `ctx.mounted` check; swipe the sheet away mid-upload and
  `setSheet(() => uploading = false)` runs on a disposed StatefulBuilder.
- **Change:** guard each with the sheet's `ctx.mounted`. **Verify:** source guard.

### Recorded, not in this PR
- Snacks raised while a modal place sheet is open render under the sheet/scrim (all sheet snacks,
  pre-existing) — T8 reports whether confirmed; fix would give the sheet its own ScaffoldMessenger.

## Finish (orchestrator)
Version 1.0.0+42 (held until after 10-08), CODEBASE_MAP, review.md, `/code-review high`,
emulator QA (debug build), backend deploy (push-then-pull) after merge, phone QA after +42.

## Phase 2 baseline (2026-10-02, from 18740ab)
- flutter: `flutter analyze --no-fatal-infos` No issues found; `flutter test` **757 passed**.
- backend: `py_compile main.py` ok; CI pytest list **832 passed, 7 skipped** (postgres-only lock/race tests skip on SQLite), 0 failed.
