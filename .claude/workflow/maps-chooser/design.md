# Choose a maps app for Navigate: design

## Problem

Every Navigate button hands off to Google Maps, whatever the traveller uses. An iPhone owner without
Google Maps gets a browser tab, and a Waze or Citymapper user has to copy the place over by hand.
Navigate should offer the maps apps that are installed and open the chosen one with directions to the
exact coordinates.

## Owner decisions (2026-11-11)

- **Look:** the house popover (`ActionPopover`), not a bottom sheet. It is titled "Choose Application"
  and unfolds out of the button that was pressed.
- **iOS:** Apple Maps, plus Google Maps only if it is installed.
- **Android:** GoYo's own list of the installed navigation apps, using the `map_launcher` package.
- **Opens to:** directions from the traveller's position to the exact point.
- **Single app:** if only one app is installed, it opens directly with no list.
- **Scope:** every single-point Navigate button:
  - the spot card's round Navigate button and its completed-spot Navigate;
  - the Saved card;
  - Navigate to Trailhead on the card and on the route map.

  The itinerary's whole-route button stays on Google Maps, because Apple Maps can't take a route
  with stops.

## Approach

- **Dependency:** `map_launcher` 7.0.0 (published 2026-10-14). It has no network access and ships
  PNG icons (`MapApp.iconBytes`).
- **New `lib/services/map_chooser.dart`:** `chooseAndNavigate(context, lat, lon, {title, anchorKey})`
  works in four steps.
  1. **Find the apps:** discover through `MapLauncher.directions(.coords(lat, lon, title))
     .getSupportedMaps(platformList)`, and keep only `isInstalled`. A not-installed app with a web
     link is left out, because it would open a browser, which is not "an app".
     - On iOS the list is `[apple, google]`.
     - On Android it is a curated list for travellers: Google Maps, Google Maps Go, Waze, Citymapper,
       HERE WeGo, OsmAnd and OsmAnd+, Magic Earth, MAPS.ME, Petal Maps, TomTom Go, Mapy.cz, Moovit,
       Yandex Maps and Navigator, 2GIS, and Mappls.
  2. **No app found:** fall back to today's `openInMaps` with Google's HTTPS directions link, which
     opens a browser. The button never goes dead.
  3. **One app:** launch it.
  4. **Two or more:** show `ActionPopover` with the header "Choose Application", one row per app with
     its real icon and name, in platform order (Apple first on iOS, Google first on Android). A tap
     launches that app. The backdrop cancels, and nothing happens.

  The result is `opened(appName)` / `failed` / `cancelled`, so the callers keep their honest snack:
  "Opening Waze…", then "Could not open Maps" if it failed.
- **`PopoverAction`:** gains an optional `leading` widget, so a row can show an app icon in place of a
  glyph. The default stays the icon, so existing popovers don't change.
- **Spot sheet:** the sheet stays open while the list is up. It closes only once an app is chosen, so
  a cancel leaves the traveller on the card. The same applies to Navigate to Trailhead.
- **Native declarations:**
  - **Android:** a `<package>` under the existing `<queries>` in `AndroidManifest.xml` for each listed
    app (package visibility on Android 11+).
  - **iOS:** `LSApplicationQueriesSchemes` gains `comgooglemaps`, and Apple Maps needs none.
  - No new permission is added.
- **Test seam:** discovery and launch are injectable functions, so tests never touch a platform channel.

## Scope

**In:** the chooser, the five buttons, the native declarations, and tests.

**Out:**
- remembering a preferred app;
- the itinerary whole-route button;
- the walking/driving choice, which stays the provider's default.

## Branch

`feat/maps-chooser`, stacked on `feat/trailheads` (PR iamjoyel/GoYo#84), because two of the five
buttons only exist there. The PR targets `feat/trailheads`, and is retargeted to `main` once #84 merges.

## Risks

- Package visibility: an app that is missing from `<queries>` reads as not installed. Only the listed
  apps are offered, which is by design.
- iOS has not been checked on a device (no iPhone here); it is covered by tests only.
- The plugin adds native code to both platforms, so it needs an app build (1.0.1+49 or later).
