# Fast open PR 3 — design

## Problem
- **Traveller photos are the last images in the app with no disk cache, no size variant and no decode cap.** Every Connect avatar, deck card, profile hero, the "liked you" row, the Connect search results and the blocked list do one of two things:
  - call `Image.network` / `NetworkImage` on the full original (up to 1600 px, hundreds of KB) and re-download it on every launch;
  - or build `'${ApiConfig.baseUrl}$path'` by hand, which costs a 302 through our own API before the CDN, and breaks the `ApiConfig.mediaUrl` house rule.
- **The deck stalls between cards.** The next card's photo only starts downloading when that card comes to the front.
- **Connect's Chats sub-tab costs requests nobody asked for.** It sends three sequential GETs (matches, intros, likes) the moment Connect opens, even for someone who only swipes Discover.
- **`PlaceImage` has two small inefficiencies:**
  - Its sharp image cross-fades in over cached_network_image's default 1000 ms fade-out, so the soft preview lingers.
  - Its thumbnail preview uses a different disk-cache key from a real thumbnail (no `maxWidthDiskCache`). A list that has already loaded a spot's thumb downloads it a second time to preview the medium photo.

## Approach
1. **`PeopleImage`, a new widget in `lib/widgets/people_image.dart`.** It is `PlaceImage`'s twin for photos of people:
   - It picks the stored variant for the size it paints (`ImageVariant.thumb` / `medium` / `full`), always through `ApiConfig.mediaUrl`.
   - It caps the decode (320 / 800 / none) and caches to disk.
   - For `medium` it previews the thumb; for `full` it previews `medium`.
   - Unlike places, a person's upload may predate variants, or be a GIF with no `_th.webp` / `_md.webp`. So a variant that fails falls back to the full original before showing the placeholder, as `AvatarCache` does for the signed-in user.
   - Photos go into a store of their own, `goyo_people` (`class PeopleCacheManager extends CacheManager with ImageCacheManager`, 300 objects, 30 days). Place photos cannot then evict faces.
   - The `ImageCacheManager` mixin is required: cached_network_image asserts it whenever `maxWidthDiskCache` is set.
2. **`UserAvatar` renders through `PeopleImage`.**
   - Variant by radius: thumb up to radius 60, medium above.
   - `memCacheWidth` = diameter × device pixel ratio.
   - The person icon stays as placeholder and error widget. It replaces the per-avatar spinner: a spinner in every chat row reads as the app labouring.
   - A new optional `placeholder` widget lets Connect search keep its initial letter.
3. **Every remaining people-photo site moves to these widgets:**
   - deck card main photo → `PeopleImage(medium)`;
   - profile detail hero → `PeopleImage(full)`, with a medium preview the deck has usually already cached;
   - "liked you" row → thumb;
   - profile-setup main photo and DP preview → medium;
   - Connect search and the blocked list → `UserAvatar`;
   - a traveller's contributed place photos → `PlaceImage(thumb)`.
4. **The deck pre-caches the next two cards.** When `_index` changes, `PeopleCacheManager.instance.getImageFile(url, maxWidth: 800)` warms the medium variant of `_index+1` and `_index+2` on disk. It uses the same resized cache key the widget reads, so the next card paints from disk. This is best effort, with no decode in the background.
5. **Lazy Chats.** Connect builds `_ChatsView` only once the Chats segment is first opened. That happens on a tap, on `onMatchChat`, or on a push tap's `_openChat`; the existing `_chatsKey.currentState?.refresh()` calls are already null-safe. Its three GETs go out in parallel (`Future.wait`), each still allowed to fail on its own. The unread badge is unaffected, because it is `ConnectService.unreadCount`, not the Chats view.
6. **`PlaceImage` fixes:**
   - `fadeOutDuration: GoYoMotion.quick`;
   - the preview gets `maxWidthDiskCache: 320` and `memCacheWidth: 320`, so it shares the thumb's disk and memory keys.
7. **Sign-out:** `AccountCaches.clearBeforeWipe()` also empties `goyo_people`. Other travellers' faces should not outlive the account that saw them on a shared phone, which is the same rule the avatar store follows.
8. **A safe, targeted const pass** of about 20 sites, made by hand in the files this PR touches plus Home and Explore: `SizedBox` / `EdgeInsets` / literal `Text` / fixed-colour `Icon`. Never anything that reads `GoYo.*` or `GoYoType.*` (theme freeze, `route_rebuild_test`), and no `prefer_const_constructors` lint.

**Rejected:**
- *Generalising `PlaceImage` with flags.* People need the full-image fallback and their own cache, and two small widgets read better than one with modes.
- *Keeping `Image.network`.* It has no disk cache, which is the whole point of this PR.
- *Precaching through `precacheImage`.* Its key must match the widget's `ResizeImage` key exactly, which is fragile; warming the disk cache is enough.

## Scope
**In:** the items above.

**Dropped, with the user's agreement (2026-10-04):**
- Explore camera throttle. `_onCameraChanged` already rebuilds only after a 0.01° / 0.2-zoom move.
- Converting the Chats `SoftGroup` into a lazily built list. Lists are a handful of rows, and the grouped surface would need re-creating.

**Out:** the signed-in user's own avatar (AvatarCache, PR 1), chat message media, the nav bar (hash-locked).

**Release:** folded into a **rebuilt 1.0.0+42**. The +42 built on 2026-10-04 was never uploaded, so its `release-symbols/1.0.0+42` is replaced. Upload only after 2026-10-08.

## Touched surfaces
flutter_app only:
- `lib/widgets/people_image.dart` (new)
- `lib/services/people_cache.dart` (new)
- `lib/widgets/user_avatar.dart`
- `lib/widgets/place_image.dart`
- `lib/connect_page.dart` (deck card ~3380, hero ~5566, contributions ~5651, liked-you ~3894, setup photo ~1771, DP preview ~1810, Chats lazy ~443, `_ChatsViewState.refresh` ~3610)
- `lib/connect_search_page.dart` ~316
- `lib/blocked_travellers_page.dart` ~210
- `lib/services/account_caches.dart`
- const sites
- tests

No backend or API change.

## Data & API changes
- None server-side.
- New on-device store: `goyo_people` (flutter_cache_manager sqflite DB plus files). It is cleared on sign-out and account deletion.

## Risks & unknowns
- **Variant availability.** Connect photos uploaded before variants existed, and GIFs, have no `_th`/`_md`; the fallback to full covers them. The fallback costs one failed request per such photo per cache lifetime (a 404 is not cached).
- **`UserAvatar` is used in about 10 places,** and the switch to cached and variant images changes all of them. `nav_bar_lock_test` is untouched: the nav bar does not use `UserAvatar`.
- **Lazy Chats and push taps.** A push tap opens a chat via `_openChat`, which must still work before the Chats view exists. It reads matches itself, so it does.
- **`goyo_people` opens sqflite on first use.** Tests must use the cache-manager seam and never touch it.
- **Verification on the device:** images come from disk on a second Connect open (the `/proc/net/tcp` CDN check from PR 1), and the deck's next card paints without a load gap. The emulator can show Connect signed out only as the guest invite, so the people-image paths need the phone, signed in.
