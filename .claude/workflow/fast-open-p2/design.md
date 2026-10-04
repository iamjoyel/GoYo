# Fast open PR 2 — fewer calls, offline Saved and bell — design

## Problem
After PR 1 (+41) the app paints fast, but the data layer still wastes calls and lies offline:
- **Saved spots are fetched by four pages independently** (Profile, Explore, Saved, itinerary
  map), none cached; one Explore bookmark triggers 3–4 `/saved-places` GETs (Explore even
  refetches twice: directly and from its own SavedSpotsSync listener).
- **Saved is wrong offline:** the IDs are not cached, so a failed load shows "No saved spots
  yet" (bug shape #2: a network failure rendered as an empty fact), the count pill reads 0,
  and Quick Build / the wizard lose the traveller's saved spots.
- **Saves can silently lie:** a failed save/unsave is never rolled back (the bookmark shows a
  state the server never took); a guest's save from the Saved-page / itinerary-map sheet is
  dropped entirely; sign-in migration deletes guest IDs even when their upload failed.
- **Same resource, two cache keys:** places (`/places` vs `?email=`; Explore's first fetch runs
  before its email is known) and itineraries (`@` vs `%40`) are each downloaded and stored twice;
  the wizard and itinerary map fetch the full places list raw on every open.
- **No conditional requests:** the backend already ETags `/api/app/places`, the app never sends
  `If-None-Match`, and ApiCache treats a 304 as a failure.
- **The bell is blank offline** and its two GETs run one after the other (one failing skips the
  other); pull-to-refresh on Home is a no-op inside the 2-min TTL and never refreshes the bell.
- **Progress** is fetched by Explore and Profile separately (Explore with an unencoded email).
- **Every sign-in posts `/push/register` twice** (token-refresh listener + `_signIn` race).
- **Sign-out leaves caches behind:** ApiCache memory and the avatar disk cache (PR 1 deferral).

## Approach (recommended)
1. **`SavedSpotsStore`** (new `lib/services/saved_spots_store.dart`, ChangeNotifier singleton):
   the one owner of the saved IDs, per account (prefs `saved_spots_v1` = {email, ids, at}) and
   for guests (wrapping `GuestStore`). `load()` paints from disk, then one deduped refresh;
   three states (loaded / empty / failed) with the last known IDs kept on failure.
   `save/unsave/clearAll` are optimistic, roll back on failure and return an outcome the UI
   turns into the existing "Couldn't … Try again." snack. Explore, Saved, Profile (count) and
   the itinerary map read it; place-sheet toggles go through it (fixing the guest drop).
   `SavedSpotsSync` is retired in favour of listening to the store.
2. **Saved page three-state:** grid paints from the store + cached places offline; a failed
   load with nothing cached shows a failure state with "Try again", never "No saved spots yet";
   no spinner flash on every change.
3. **ApiCache:** store each entry's ETag and send `If-None-Match`; a 304 refreshes the entry's
   timestamp and returns the stored body; dedupe concurrent foreground fetches of one key;
   `clearMemory()` for sign-out.
4. **One key per resource:** places = `?email=<encoded>` when signed in (own pending places
   included), no-email for guests — Explore waits for its email before the first fetch; Saved,
   wizard and itinerary map read the same ApiCache entry (wizard/map stop raw-fetching).
   Itineraries: Saved uses the encoded email like Home. (Backend: ETag + 304 on the per-user
   variant too — see Q1.)
5. **Bell:** notifications and app-updates fetched in parallel through ApiCache
   (`notifs:<email>`, `app-updates`), so the bell shows the last known list offline; marking
   seen updates the badge at once. Home pull-to-refresh passes `force: true` and refreshes the
   bell.
6. **Progress:** one `ProgressSync.refresh(email)` (encoded, in-flight dedupe, fresh for 60 s)
   used by Explore and ProfileCache.
7. **Push:** `_register` dedupes an in-flight registration of the same token, so a sign-in
   posts once.
8. **Sign-out** (`_logOut`, order pinned by `server_logout_test` preserved): clear ApiCache
   memory, the store, and the avatar disk cache.
9. **Migration:** `GuestStore.migrateToAccount` clears only the IDs the server accepted.
10. PR 1 deferrals: the refresh-vs-upload avatar race (ignore a stale `/user` avatar if an
   upload landed since the refresh began).

Rejected: keeping SavedSpotsSync bumps with a cache bolted on each page (four caches drift);
a generic offline sync engine (overkill for one ID set).

## Scope
In: the above. Out (PR 3): Connect images, lazy lists, const pass, Explore camera throttle.

## Touched surfaces
flutter_app: new `services/saved_spots_store.dart`; `services/{api_cache,profile_cache,
guest_store,push_service,app_sync}.dart`; `saved_page.dart`, `explore_page.dart`,
`profile_page.dart`, `home_page.dart`, `itinerary_map_page.dart`, `itinerary_wizard.dart`,
`widgets/place_sheet.dart`, `main.dart` (`_logOut` + nothing in the nav-bar lock).
backend (if Q1 = yes): `main.py` `get_app_places` per-user ETag/304; two stale comments
(`register_push_device` docstring, `retention.py`) now say "at most once a day".

## Data & API changes
New prefs: `saved_spots_v1`; ApiCache entries gain an ETag (format `"<ms>|<etag>|<body>"`,
old two-part entries still read). Server: optional ETag on `/api/app/places?email=` (no schema).

## Risks & unknowns
- Store migration: first launch after update has no `saved_spots_v1` — must fall back to a
  network load and never show 0 as fact.
- Optimistic rollback vs a slow success: a late 200 after a rollback must not leave the UI
  inverted (operation ids / last-write-wins).
- ETag on a per-user body is computed per request (no server cache) — CPU only, ~33 places.
- `server_logout_test` pins `_logOut` ordering; new clears must sit where the test allows.
