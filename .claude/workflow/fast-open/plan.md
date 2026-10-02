# Faster open, cached Profile, fewer calls, offline basics

## Context

The user wants GoYo to open faster and load images faster:
- Profile's picture and Explorer progress should come from a local cache on reopen.
- No unnecessary API calls.
- Lazy loading, and const widgets where it is safe.
- Basic content should be visible offline.

Exploration found these causes:
- **Profile caches nothing on disk.** It makes 3 sequential GETs with a 30 s timeout each, shows "0 saved spots" before loading, and can show "Level 0" as fact after `ProgressSync.clear()`.
- **Every avatar downloads the full image** (≤1600 px) on each cold start. The stored `profile_image_url` is made absolute, and `ApiConfig.mediaUrl` passes absolute URLs through, so the requested `thumb` variant never applies. That includes the hash-locked nav bar.
- **Home waits before painting.** It waits up to 5 s for a location fix before reading its cache. Its 2 min TTL has nearly always expired by the next launch, so it then waits for the network too.
- **Home writes one SharedPreferences entry per ~1 km cell**, and the whole store loads before `runApp`.
- **Launch work is wasted.** Every launch POSTs `/push/register` and `/login-events` (sign-in records two). Telemetry awaits a device-info platform call before the first frame. The hidden Home carousel keeps rendering frames on other tabs. The launch window is white, not the app's ground colour.

**User decisions:**
- Ship as 3 PRs, with **PR 1 in 1.0.0+41** (before the 2026-10-08 Play re-apply).
- **Const pass: safe and targeted only.** No `prefer_const_constructors` lint, because of the theme-freeze risk (`route_rebuild_test`).
- **Login events:** real sign-ins are always recorded; cold-start opens at most once per 12 h.

**My calls:**
- Push re-register at most once per **24 h** unless the token, account or session changed. The backend prunes rows 60 days after `last_seen_at`, which only `/push/register` refreshes.
- Home's stale copy is shown if it is younger than **14 days**, and is refreshed at once.

**Process:** run `/dev-workflow` phases 2–7 in worktree `.worktrees/fast-open` on branch `perf/fast-open-p1`. This plan is the approved design and plan, and is copied to `.claude/workflow/fast-open/`. Every task is test-first (red→green), uses exact-string edits with no `dart format`, and is committed once green.

---

## PR 1: shipped in +41

### A. Avatar: thumbnail and disk cache everywhere

1. **`ApiConfig.mediaPath(String?)`** in `lib/api_config.dart`.
   - Maps `$baseUrl/uploads/<key>` and `$mediaBase/<key>` to `/uploads/<key>`.
   - Google and other provider URLs, and relative paths, are returned trimmed and unchanged. null and blank return null.
   - `mediaUrl` itself does not change; `test/media_url_test.dart` pins absolute passthrough.
   - Tests: new group in `media_url_test.dart`, including the round trip `mediaUrl(mediaPath(abs), variant: thumb)` → `…_th.webp`.
2. **Make `flutter_cache_manager: ^3.4.1` a direct dependency.** It is transitive today and already locked at that version.
3. **New `lib/services/avatar_cache.dart` (`AvatarCache.instance.warm(path)`).**
   - It seeds `PaintingBinding.instance.imageCache` under `NetworkImage(mediaUrl(path, variant: thumb))` with a `MultiFrameImageStreamCompleter`. In Flutter 3.41.6, `NetworkImage.==` compares only url, scale and headers. So the locked nav bar's `Image.network`, the Profile `CircleAvatar` and the Explore puck all share this one entry, with no change inside the nav-bar lock.
   - Load order: disk thumb → disk full → network thumb → network full.
   - The full-image fallback covers GIFs and uploads made before variants existed. The locked nav bar has no fallback of its own.
   - Dedicated `CacheManager(Config('goyo_avatar', maxNrOfCacheObjects: 20, stalePeriod: 60 days))`, so place photos cannot evict it.
   - Decode capped at 320 px, 20 s download timeout, and the entry is evicted on failure so the next attempt retries.
   - Seams for tests: `readDisk` and `download`.
   - Tests in `test/avatar_cache_test.dart`:
     - paints from disk with no download;
     - falls back from thumb to full;
     - both fail → evicted;
     - null or empty input → no-op.
4. **Wiring.**
   - `main.dart` `_refreshProfilePhoto` (384–391, outside the lock): canonicalise, write the canonical form back to prefs, then `warm()` before `setState`.
   - `explore_page.dart:455-457` puck: `mediaUrl(mediaPath(raw), variant: thumb)`.
   - `profile_page.dart` lines 119–122, 141–147 and 219–224: store and display the canonical path, and `warm()` after a refresh or upload.
   - Connect's `_dpUrl` then also stops going through the API's 302.
   - Tests in `test/avatar_wiring_test.dart`, source guards: no `ApiConfig.baseUrl` prefix on the profile image, and `mediaPath(` and `warm(` are present. `nav_bar_lock_test` must stay green.

### B. Profile: instant from cache, honest while loading

5. **New `lib/services/profile_cache.dart`.**
   - Prefs key `profile_cache_v1` = `{email, progress{total_xp, level, xp_into_level, xp_for_next_level, level_progress, completed_count}, saved_count?, at}`.
   - It never stores `vault`, `completed_place_ids` or the avatar. The avatar's source of truth stays in prefs `profile_image_url`.
   - Reads are ignored when the email differs (case-insensitive).
   - Sign-out's `prefs.clear()` wipes it, so `_logOut` does not change.
   - `refresh(email)`:
     - runs `/user`, `/saved-places` and `/progress` **in parallel**;
     - URL-encodes the email;
     - 10 s timeout each;
     - partial results allowed;
     - de-duplicates calls already in flight;
     - goes through a `@visibleForTesting http.Client client = http.pinnedClient` seam (the pinned client still attaches the Bearer token).
   - `/user` is called on every open, because it has side effects (reactivation, dob/gender sync).
   - Tests in `test/profile_cache_test.dart`:
     - round trip;
     - other email returns null;
     - missing count is null, not 0;
     - no vault stored;
     - the three requests are concurrent (held by a Completer);
     - a 500 on `/progress` keeps the cached progress.
6. **`profile_page.dart`.**
   - `_onProgressSync` ignores notifications while `!ProgressSync.instance.hasData`. This fixes "Level 0" after sign-out and after the offline queue's `notify()`.
   - `_loadUserData` seeds from `ProgressSync` if it has data, otherwise from `ProfileCache`, then paints. It then awaits `refresh()` and applies whatever came back, plus `ProgressSync.apply`.
   - `int? _savedCount`: shows "Saved spots" with no number until known, then `countLabel`.
   - The progress bar shows `SoftSkeleton` until loaded (const-safe, because it calls `Theme.of`).
   - Live updates (`ProgressSync`, `SavedSpotsSync`) write through to the cache.
   - Tests in `test/profile_page_test.dart`:
     - a cached level 7 and 12 saved spots show before the network answers, and survive a 500;
     - a live `ProgressSync` beats the disk copy;
     - no "Level 0" after `clear()`;
     - no "0 saved spots" before load.
   - The signed-out `feedback_entry_points_test` must still settle.

### C. Home paints its last feed before anything else

7. **`ApiCache`** (`lib/services/api_cache.dart`).
   - Add a test seam: `fetcher` and `resetForTest()`.
   - Add `peek(key, {maxAge: 14 days})`, which reads memory or disk with no network call.
   - Add an optional `cacheKey` on `get`/`failureFor`.
   - Tests in `test/api_cache_test.dart`:
     - characterise today's TTL and stale-fallback behaviour;
     - `peek` hit, too-old and absent cases;
     - a shared `cacheKey` means one fetch;
     - `invalidate('/api/app/home?')` removes the old per-location keys and keeps `home:<email>`.
8. **`home_page.dart` `fetchData`.**
   - If loading, `peek('home:$email')` and `_applyHome` **before** `_quietPosition()`.
   - `get(..., cacheKey: 'home:$email')`.
   - One-time `invalidate('/api/app/home?')` to stop per-location prefs growth.
   - `_loadUpcomingTrip()` starts at the top, concurrently, not after.
   - `_applyHome` skips identical bodies (`_homeBody`). carousel_slider 5.1.2 creates a new `PageController` on every rebuild and never disposes the old one.
   - Test in `test/home_cold_start_test.dart`, a source guard: `peek(` comes before `_quietPosition()`, `cacheKey:` is present, and the upcoming trip loads before the `get`.
9. **Carousel pauses off screen.**
   - `_HighlightsCarousel` gains `active`.
   - `autoPlay: active && many && !calm`.
   - `IndexedStack` keeps tickers running for hidden tabs. `active` already includes the overlays.
   - Guard added to the home wiring test.

### D. Launch path

10. **Telemetry.** `telemetry_service.dart:137`: `_deviceReady = _deviceContext()…` is no longer awaited in `_load`. `flush` awaits it before posting. Guard in `test/startup_path_test.dart`.
11. **Login events.**
    - `SettingsService.recordLoginEvent()` gets an in-flight guard and stamps `login_event_at` on a 200.
    - A new `recordAppOpen()` skips when a recording is in flight or the stamp is under 12 h old.
    - Pure `appOpenDue(lastMs, now)` is unit-tested: null, 11h59, 12h, and a clock that moved back.
    - `getCurrentPosition` gets a 10 s `timeLimit`.
    - `main.dart:324` calls `recordAppOpen()`. `login_page.dart` keeps both `recordLoginEvent()` calls, guarded by a test.
12. **Push.**
    - `PushRegistrationMemo` stores `"<ms>|sha256(token|auth|email)"` in prefs. It never stores the raw token or the bearer token.
    - `_signIn` returns early when fresh, after wiring `onTokenRefresh`, so a token rotation still registers.
    - `_register` records the memo on 200.
    - `_registered` stays null when skipped, because `signOut()` already handles null (`push_service.dart:249-273`).
    - Tests in `test/push_registration_memo_test.dart`: fresh, stale at 24 h, token, auth or email changed, cleared prefs.
13. **Launch window = app ground colour.**
    - `@color/goyo_ground`: `#EFECE7` in `values/colors.xml`, `#11171D` in a new `values-night/colors.xml`.
    - Used in both `launch_background.xml` and in `NormalTheme`.
    - New `values-v31/` and `values-night-v31/styles.xml` set `windowSplashScreenBackground`. The night qualifier outranks v31.
    - `test/launch_colour_test.dart` checks parity with `GoYo.ground`.
14. **Remove `- assets/icon/` from pubspec assets**, saving about 760 KB. It is unused at runtime; `flutter_launcher_icons` reads the files from disk.
15. **Bump to 1.0.0+41.** Run the full test suite and analyze. Update `CODEBASE_MAP.md` with the new services.

**Not changed in PR 1:**
- `_logOut`, so `server_logout_test` passes unchanged.
- Anything from `class _LiquidGlassNavBar` to the end of `_GlowCapsule`.
- The `HomePage(` and `ExplorePage(` arguments, which the poll wiring tests pin.
- No `Timer.periodic`, millisecond literals, radii, shadows or font sizes (`design_tokens_test`).

## PR 2: fewer API calls, offline Saved and bell (after +41)

- **ApiCache:**
  - full stale-while-revalidate mode;
  - store the ETag and send `If-None-Match` (the backend already returns 304 on `/api/app/places`);
  - pull-to-refresh passes `force: true` (Home and Saved; Home's refresh is a no-op inside its TTL today).
- **`SavedSpotsStore`:** saved ids per email, persisted, one fetch in flight at a time.
  - Replaces 3–4 concurrent `/saved-places` GETs per bump across Profile, Explore, Saved and the itinerary map.
  - Test: one bump means one GET.
- **`ProgressSync.refresh()`:** de-duplicates calls in flight and treats data under 60 s old as fresh. Used by Explore and Profile.
- **One cache key per resource:**
  - itineraries: Saved switches to the encoded email, matching Home;
  - places: decide between `?email=` and the no-email list with ETag, and fix Explore's first fetch, which runs before the email is known.
- **Notifications and app-updates:** run in parallel with separate `try` blocks, through ApiCache (persisted, `notifs:<email>`), so the bell works offline. Marking them seen invalidates the entry.
- **Saved page:** three states (loaded / empty / failed), using the stale copy and persisted ids. Home's upcoming trip uses `peek`.
- **Optional:**
  - fetch the avatar after a passkey sign-in;
  - reuse the device name;
  - move ApiCache bodies to files if the Task-0 prefs measurement is large. Sign-out would then clear them before `prefs.clear()` without reordering the `server_logout_test` markers.

## PR 3: images, lazy lists, const pass

- **People images:** `PeopleImage`/`UserAvatar` use `CachedNetworkImage` with a variant chosen by radius, `memCacheWidth = size × dpr`, a fallback to full, and a `goyo_people` cache.
  - Connect search and blocked travellers go through `mediaUrl`, so no 302.
  - The deck card loads the medium variant and precaches the next two cards.
  - The detail hero loads the full image with a medium preview.
- **Lazy:**
  - the Connect Chats list becomes `ListView.builder`/`SliverList` instead of `SoftGroup`'s Column;
  - the Chats sub-tab is built on first open, and `_chatsKey.currentState?.refresh()` must tolerate null;
  - Explore `_onCameraChanged` setState is throttled.
- **PlaceImage:** `fadeOutDuration: GoYoMotion.quick`, and the preview and thumb share one provider key (same `maxWidthDiskCache`).
- **Const pass:** about 20 sites, by hand (`SizedBox`, `EdgeInsets`, literal snackbar `Text`, fixed-colour icons). Never anything that reads `GoYo.*` or `GoYoType.*`. `dart fix --dry-run` only to find candidates.

## Verification

1. **Baseline (Task 0), before any change.**
   - `flutter test` and `flutter analyze`.
   - On the OnePlus (Play +40): 5× `adb shell am force-stop com.goyonders.goyo` then `am start -W`, plus screen-recorded time-to-content for the Home feed and the Profile level, online and in airplane mode.
   - Prefs size on a debug build.
   - `curl -sI` a few real `_th.webp` avatars, to see how often the fallback will run.
2. **Per task:** the new test fails first, then the file passes, then the full `flutter test` passes.
3. **Functional QA on the emulator** with a **debug** build against production. Debug telemetry is excluded from tester analytics; release or profile builds on the AVD would inflate them.
   - Cold start online and offline: the feed, nav avatar and Profile level appear instantly.
   - Fresh install: a skeleton, then values, with no zeros.
   - Sign out, then sign in as another account: no leftovers.
   - Upload a photo: the hero updates at once, the nav bar on the next tab switch, and it persists after relaunch.
   - Check a Google avatar and a GIF avatar.
   - Launch colour across system and app light/dark.
   - The carousel resumes on Home.
4. **Backend logs** after a run of launches:
   - `/push/register` at most once a day per phone;
   - `/login-events` on sign-in and at most once per 12 h of cold starts;
   - `/push/unregister` still fires on sign-out after a launch that skipped registration.
5. **After +41 is on Play:** repeat the step 1 measurements on the OnePlus and report before and after.

---

## Phase 2 baseline (2026-10-01, worktree `.worktrees/fast-open`, branch `perf/fast-open-p1`, from `dad6017`)

- `flutter analyze --no-fatal-infos`: **No issues found.**
- `flutter test`: **635 / 635 passed.**
- OnePlus AC2001 (Android 12), Play build 1.0.0+40, `am start -W` TotalTime (first frame) x5: 744 (first), 362, 361, 368, 357 ms.
- Time-to-content tool: `scratchpad/ttc.py` (raw screencaps, ~1.1 s frame gap — OxygenOS has no `screenrecord`), measured with Home's cache past its 2-min TTL.
- Before (+40), Home cache past TTL, home Wi-Fi, last-known location available: `am start` TotalTime 431 / 419 ms; Flutter ground and Home hero photo both already present in the FIRST sampled app frame (+1084 / +1363 ms after `am start`, frame gap ~1.0 s). On a good network with a cached location +40 already paints Home inside the tool's resolution, so PR 1's measurable wins are offline / slow-network starts, Profile, and avatar bytes — say so in the final report rather than claim a speed-up the tool cannot see.
- `screenrecord` is absent on OxygenOS; airplane mode is not toggled on the owner's phone (offline checks run on the emulator).
