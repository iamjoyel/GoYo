# Fast open PR 3 — task plan

Branch `perf/fast-open-p3`, worktree `.worktrees/fast-open-p3`, from `main` e2cb81c.

**Approved 2026-10-04.**
- Design approved.
- Scope: drop the camera throttle and the lazy Chats list.
- Release: fold into a rebuilt **1.0.0+42** (version unchanged; replace `release-symbols/1.0.0+42`, which was never uploaded); upload after 2026-10-08.
- Build mode: **inline**, test first, one `/code-review high` at the end.

**Every task:**
- RED test run first.
- Exact-string edits; never `dart format` an existing file.
- One commit per task.
- `flutter analyze --no-fatal-infos` clean.
- The full suite at the end of each group.
- Image URLs only via `ApiConfig.mediaUrl` (+ `mediaPath` to canonicalise).
- No ms literals, radii, BoxShadow or font sizes (`design_tokens_test`).
- The nav-bar lock region is untouched.

## Phase 2 baseline (2026-10-04, e2cb81c)
- `flutter analyze --no-fatal-infos`: **No issues found**.
- `flutter test`: **972 passed**.

## Images

### T1 — PeopleCache: the `goyo_people` store
- **Files:** new `lib/services/people_cache.dart`, new `test/people_cache_test.dart`.
- **Change:**
  - Add `class PeopleCacheManager extends CacheManager with ImageCacheManager`, a singleton built with `Config('goyo_people', maxNrOfCacheObjects: 300, stalePeriod: Duration(days: 30))`.
  - Add `PeopleCache` with:
    - `static BaseCacheManager get manager`, plus a `@visibleForTesting` override so tests never open sqflite;
    - `static Future<void> warm(String url, {int? maxWidth})`, which runs `getImageFile(url, maxWidth:)` to its last event, best effort;
    - `static Future<void> clear()` (`emptyCache`, best effort).
- **Verify:** the tests show that:
  - the default manager is an `ImageCacheManager`;
  - the override is used;
  - `warm` swallows an error;
  - `clear` calls `emptyCache` on the override.

### T2 — PeopleImage widget
- **Files:** new `lib/widgets/people_image.dart`, new `test/people_image_test.dart`.
- **Change:** `PeopleImage({path, size, width, height, fit, borderRadius, placeholder, decodeWidth})`.
  - **URLs:** `canonical = ApiConfig.mediaPath(path)` (so own-host absolute URLs get variants too), `url = mediaUrl(canonical, variant: size)`, `full = mediaUrl(canonical)`.
  - **Decode cap:** `decodeWidth ?? {thumb: 320, medium: 800, full: null}`.
  - **CachedNetworkImage settings:** `cacheManager: PeopleCache.manager`, `memCacheWidth` = `maxWidthDiskCache` = the cap, `fadeInDuration: GoYoMotion.quick`, `fadeOutDuration: GoYoMotion.quick`.
  - **Preview:** `medium` → thumb preview, `full` → medium preview, `thumb` → none. Skipped when the preview URL equals the main URL (an absolute provider URL).
  - **errorWidget:** when `url != full`, a CachedNetworkImage of `full` (same cap and cache) whose own error shows the placeholder; otherwise the placeholder.
  - **Default placeholder:** an inset-colour box. Null or empty path → placeholder.
- **Verify:** widget tests, which read `tester.widget<CachedNetworkImage>` and invoke its `errorWidget` / `placeholder` builders directly, with no network:
  - a relative path at `thumb` → CDN `_th.webp`, cap 320, the people manager;
  - the error builder → a CachedNetworkImage of the full URL;
  - `medium` → a preview of `_th.webp`;
  - `full` → a preview of `_md.webp`;
  - a provider URL → no variant, no preview, and an error goes straight to the placeholder;
  - a `$baseUrl/uploads/x.jpg` path is canonicalised to the CDN variant;
  - a null path → the placeholder, no CachedNetworkImage.

### T3 — UserAvatar renders through PeopleImage
- **Files:** `lib/widgets/user_avatar.dart`, new `test/user_avatar_test.dart`.
- **Change:**
  - Keep the `CircleAvatar` shell, with a `ClipOval(PeopleImage(...))` inside.
  - Variant: `radius <= 60 ? thumb : medium`.
  - `decodeWidth`: `(radius * 2 * MediaQuery.devicePixelRatioOf(context)).ceil()`, capped at the variant's width.
  - Add a `Widget? placeholder` param; the default is the person icon. It serves as both placeholder and error.
  - The loading spinner is removed.
  - The doc comment names the change.
- **Verify:**
  - radius 24 → `_th.webp`; radius 80 → `_md.webp`;
  - a custom placeholder is used;
  - null path → the placeholder, no CachedNetworkImage;
  - existing tests that pump `UserAvatar` stay green.

### T4 — Connect people photos onto PeopleImage
- **Files:** `lib/connect_page.dart`, new `test/connect_images_test.dart` (source guards).
- **Change:**
  - **Deck card main photo (~3380):** `PeopleImage(path: main, size: medium, fit: cover, placeholder: _placeholder())`.
  - **Profile detail hero (~5566):** `PeopleImage(path: main, size: full, height: 260, width: double.infinity)`. Keep the ClipRRect, and keep the empty `SizedBox.shrink` behaviour on error via its placeholder.
  - **Contributions (~5651):** `PlaceImage(path: img, size: thumb, width: 120)` with the landscape fallback kept.
  - **Liked-you avatar (~3894):** `PeopleImage(path: img, size: thumb, placeholder: _likedYouInitial(name))`.
  - **Profile-setup main photo (~1771) and DP preview (~1810):** the `DecorationImage` is replaced by a `PeopleImage(size: medium)` layered under the existing child (spinner / add icon / "No image"). This removes the `'${ApiConfig.baseUrl}$url'` concatenation.
- **Verify:** source guards that `connect_page.dart` has:
  - no `Image.network(`;
  - no `NetworkImage(`;
  - no `'${ApiConfig.baseUrl}$` string building an image URL.

  The existing connect tests stay green. Load the `anthropic-skills:apple-design` skill before touching layouts (the setup slots).

### T5 — Connect search and the blocked list use UserAvatar
- **Files:** `lib/connect_search_page.dart` (~316), `lib/blocked_travellers_page.dart` (~210), test guards appended to `test/connect_images_test.dart`.
- **Change:**
  - **Search:** `CircleAvatar(backgroundImage: NetworkImage(...))` becomes `UserAvatar(path: img, radius: 24, placeholder: <initial Text>)`.
  - **Blocked list:** `UserAvatar(path: img, radius: 20)`.
- **Verify:** guards that neither file has `NetworkImage(` or a `baseUrl` image concatenation.

### T6 — The deck pre-caches the next two cards
- **Files:** `lib/connect_page.dart` (`_DiscoverViewState`: wherever `_index` / `_profiles` change, ~1916 / 1997 / 2287 / 2360), test guard.
- **Change:** a `_warmAhead()` that, for `_index + 1` and `_index + 2`, takes `images['main']`, resolves `mediaUrl(mediaPath(main), variant: medium)` and calls `PeopleCache.warm(url, maxWidth: 800)`, unawaited. It is remembered in a `Set<String>` so each URL is warmed once per session. It is called after the deck loads and after each swipe.
- **Verify:**
  - a source guard: `_warmAhead` is called after the load and in each `_index++` path;
  - a unit test of the URL-picking helper (a pure static function) covering the medium variant, missing images and the end of the deck.

## Lazy Chats

### T7 — Chats is built on first open, and its three GETs run in parallel
- **Files:** `lib/connect_page.dart` (~443 IndexedStack, ~3610 `refresh`), test guard.
- **Change:**
  - `bool _chatsOpened = false`, set true whenever `_subPage` becomes 1: the segment tap, `onMatchChat`, `_openChat`.
  - The IndexedStack's second child is `_chatsOpened ? _ChatsView(...) : const SizedBox.shrink()`.
  - In `refresh()`, the matches, intros and likes GETs go through `Future.wait`, each wrapped so one failure doesn't drop the others. Behaviour on failure stays as today (matches must be 200 to apply).
- **Verify:**
  - a source guard: `_ChatsView(` is only built behind `_chatsOpened`;
  - `refresh()` contains `Future.wait`;
  - every `_subPage = 1` site sets `_chatsOpened`.

## PlaceImage

### T8 — The preview shares the thumb's keys; the fade-out is quick
- **Files:** `lib/widgets/place_image.dart`, new `test/place_image_test.dart`.
- **Change:** the outer image gets `fadeOutDuration: GoYoMotion.quick`. The preview gets `maxWidthDiskCache: 320` (it already has `memCacheWidth: 320`) and `fadeOutDuration: GoYoMotion.quick`.
- **Verify:** a widget test reads the outer CachedNetworkImage's `fadeOutDuration`, invokes the placeholder builder and checks the preview's `maxWidthDiskCache == 320`.

## Sign-out

### T9 — AccountCaches also empties `goyo_people`
- **Files:** `lib/services/account_caches.dart`, `test/account_caches_test.dart`.
- **Change:** `unawaited(PeopleCache.clear())` in `clearBeforeWipe`, with a WHY comment: other travellers' faces must not outlive the account that saw them.
- **Verify:** extend the "AccountCaches clears all four" guard to five.

## Const

### T10 — A targeted const pass, about 20 sites
- **Files:** `connect_page.dart`, `home_page.dart`, `explore_page.dart`, `saved_page.dart`. Only literal-only constructors: `SizedBox(width/height: <literal>)`, `EdgeInsets.*(<literals>)`, `Text('<literal>')` with no style, `Icon(Icons.x)` with no theme colour. Never anything that reads `GoYo.*`, `GoYoType.*`, `Theme.of` or `MediaQuery`.
- **Verify:** analyze clean; the full suite passes, including `route_rebuild_test` and `design_tokens_test`; the diff is only `const ` insertions (checked with `git diff --word-diff`).

## Finish (inline)
1. Version stays **1.0.0+42**.
2. Update `CODEBASE_MAP.md` (PeopleImage, PeopleCache, UserAvatar).
3. Write `review.md` and run `/code-review high`.
4. Emulator QA with a debug build, signed out: Connect shows the guest invite; check `PlaceImage` on Home and Explore.
5. Open the PR, merge, and rebuild the +42 AAB, replacing the symbols.
6. Phone QA of the people images after +42 is installed (the CDN `/proc/net/tcp` check on a second Connect open).
