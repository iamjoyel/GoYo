# Fast open — design

The approved design is the plan reviewed in plan mode on 2026-10-01, copied verbatim
to `plan.md` in this directory (Context, decisions, PR 1/2/3 scope, verification).
This file records only the framing the workflow asks for.

## Problem
Opening GoYo shows skeletons and blanks that a cached copy could fill: Home waits up to
5 s for a location fix and then for the network once its 2-min cache expires; Profile
caches nothing and makes three sequential calls (and can show "Level 0" / "0 saved
spots" as fact); every avatar downloads the full ≤1600 px original on every launch.
Offline, much of this has nothing to show.

## Approach
Cache-first paint everywhere a previous answer is good enough to show at once, then
refresh: `ApiCache.peek` + a stable `cacheKey` for Home, `ProfileCache` for Profile,
`AvatarCache` seeding the shared `ImageCache` key so even the hash-locked nav bar gets a
disk-cached thumbnail. Remove work from the launch path (device info, push register and
login events on every launch, hidden carousel frames) and match the launch window to
the app's ground colour. Rejected: CachedNetworkImage on the Profile hero only (cannot
reach the locked nav bar); enabling `prefer_const_constructors` (theme-freeze risk).

## Scope
PR 1 (this branch, +41): sections A–D of `plan.md`. PR 2 and PR 3 are separate branches.

## Touched surfaces
flutter_app only: `api_config.dart`, `services/{api_cache,avatar_cache,profile_cache,
telemetry_service,settings_service,push_service}.dart`, `profile_page.dart`,
`home_page.dart`, `explore_page.dart` (puck only), `main.dart` (`_checkAuth`,
`_refreshProfilePhoto`, imports — never the nav-bar lock), Android launch resources,
`pubspec.yaml`.

## Data & API changes
None on the server. New SharedPreferences keys: `profile_cache_v1`, `login_event_at`,
`push_registration_memo`, `api_cache:home:<email>`; old `api_cache:…/api/app/home?…`
keys are removed once. New disk cache directory `goyo_avatar`.

## Risks & unknowns
See plan.md "Risky changes" — GIF/pre-variant avatars (full fallback), push rows going
stale (24 h re-register), another account's data (email-keyed caches, `prefs.clear()`).
