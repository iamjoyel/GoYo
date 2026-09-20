# QA P3 fixes (1.0.0+36) — design

Source: `QA_REPORT_1.0.0+36.md`, P3 findings A-07, A-09, A-10, A-11, A-12, A-13.
Fixed one bug at a time, in that order, each investigated → root-caused → planned →
built test-first → verified on the emulator → reviewed → reported before the next.
Sections are added as each bug is reached.

## A-07 — "My location" fails silently when Location Accuracy is declined

### Problem

QA on +36: grant GoYo location, tap "My location", Google's *Location Accuracy*
dialog appears, tap **No thanks**. The map does not move, no puck, no message; each
further tap reopens the same dialog.

### Root cause (from the plugin source; runtime confirmation pending)

`services/location_access.dart:getLocation` asks
`Geolocator.getCurrentPosition(timeLimit: 15 s)`. On Android that goes through Play
services' fused provider, which first checks the device's location settings and, when
Location Accuracy is off, shows Google's dialog (`geolocator_android`
`FusedLocationClient.startPositionUpdates` → `startResolutionForResult`).

1. **The 15 s limit runs while the dialog is on screen.** The dialog is long; reading
   it takes more than 15 s. The Dart side then times out
   (`geolocator_android.dart:122-137`), **cancels the request**
   (`cancelGetCurrentPosition`), and `getLocation` returns `noFix`. Explore shows "Could
   not get a GPS fix — try again outdoors" for 5 s — **behind the dialog** — and resets
   the button. When the traveller then taps No thanks (or Turn on), the answer
   still reaches the abandoned fused client (the Java side stops its updates without
   removing it from `GeolocationManager.locationClients`), but the Dart future has
   already timed out, so from the app's side nothing happens. *(Corrected after the
   stage-A review; first written as "no client".)*
   That is exactly QA's "no message, no puck, repeated taps reopen the dialog".
2. **Declined within 15 s, the message is wrong.** The decline is reported as
   `LOCATION_SERVICES_DISABLED` → `LocationServiceDisabledException` → `servicesOff`
   → "Turn on location services to see where you are". Location services *are* on
   (checked a few lines earlier); what was declined is Google's accuracy service.

### Approach

In `getLocation` only, so every caller (Explore, check-in, Connect) benefits:

- **Declined prompt → use the device's own location.** When the fused request fails
  with `LocationServiceDisabledException` although services are on, the traveller
  said no to Google's Location Accuracy. Retry once with
  `AndroidSettings(forceLocationManager: true)`: Android's own `LocationManager`
  (the platform fused provider on Android 12+, GPS before) needs no Google prompt.
  Remember the answer, so later taps go straight there instead of re-asking every
  time — **until GoYo next returns from the background** (the traveller may have
  turned Location Accuracy on in Settings, which the failure message suggests). Only
  a decline with the prompt actually over GoYo is remembered; Play services failing
  some other way (no activity mid-rotation) gets the retry but no memory. A later
  failure while the decline is remembered says `accuracyOff` too.
- **A time-out while GoYo was covered is not "no fix".** If the app left the
  foreground during the wait (the dialog is a separate activity), wait until GoYo is
  back (at most 60 s: a phone call covers the app too), then retry once the same
  device-only way. The lost answer does not matter, that route works either way and
  never shows the dialog twice. Being unknown, it is not remembered, so a slow
  "No thanks" still sees the prompt on the next tap (known limit).
- **If the device-only route also fails** after a decline, say what is true: a new
  `LocationDenial.accuracyOff` — "Couldn't find you with Location Accuracy off. Turn it
  on in location settings, or try again outdoors." — and Explore offers **Settings**
  that opens *location* settings (`Geolocator.openLocationSettings`), not app settings.

Rejected: raising the time limit (the dialog has no upper bound); showing our own
pre-prompt (a second dialog in front of Google's); dropping the time limit (a request
that never ends keeps GPS on).

### Touched surfaces

flutter_app: `lib/services/location_access.dart`, `lib/explore_page.dart`
(`_showLocationDenial`), `test/location_access_test.dart` (new).

### Risks

- Needs **Location Accuracy off** on the emulator to reproduce and verify; that is a
  device setting, left to the user to switch.
- `AndroidSettings` is Android-only; other platforms keep plain `LocationSettings`.

## A-09 — Home polls the backend every 30 s, on every tab and in the background

### Problem

QA on +36 (airplane mode, request count): 3 polls in 95 s sitting on Explore, 2 in
95 s with the app backgrounded, ≈ 240 requests an hour a traveller never sees.

Reproduced 2026-09-17 on the current build (Android 16 emulator, GoYo's own
network counters from `dumpsys netstats`, 95 s windows): **Home idle +33 tx packets,
Explore idle +20** — the poll keeps running on another tab. Backgrounded: +0 here,
because Android 16 freezes a cached app's process within seconds; QA's +36 run
measured traffic in the background, and the freezer's timing is not something the
app may rely on.

### Root cause

`home_page.dart:1101` starts `Timer.periodic(30 s)` in `initState`, calling
`fetchData()` and `_fetchNotifications()`. Only `dispose()` cancels it, and Home lives
in `MainScreen`'s `IndexedStack`, so it is never disposed.
`didChangeAppLifecycleState` refreshes on `resumed` but never pauses the timer. Home
has no idea whether it is on screen.

### Approach

- `lib/services/foreground_poller.dart`: `ForegroundPoller(period, onTick, now)` runs
  `onTick` every `period` **only while it is `active` and the app is in the
  foreground** (not `hidden`, `paused` or `detached`; `inactive` still counts, since
  the page is on screen under a dialog or the notification shade). When it starts
  running again after `period` or more without a tick, it ticks at once, so Home is
  never shown staler than the poll interval.
- `HomePage` gains `active` (default true); `MainScreen` passes
  `_selectedIndex == 0 && !_showItinerary && !_showSavedSpots`. Home's timer, its
  resume refresh and its `WidgetsBindingObserver` go; the poller replaces all three.
- The first load in `initState` is unchanged and counts as the first tick.

Rejected: `TickerMode`/visibility detection inside Home (implicit and fragile); a
longer interval (still polls invisibly).

### Touched surfaces

flutter_app: `lib/services/foreground_poller.dart` (new), `lib/home_page.dart`,
`lib/main.dart`, `test/foreground_poller_test.dart` (new).

## A-10 — At 200 % text the Home hero clips its title; nav labels truncate

### Problem

QA on +36 at `font_scale 2.0`: the Home hero "Discover Your Next Adventure" shows
only "Adventure"; the nav bar's labels read "Ho…". 130 % is clean.

### Root cause

- **Hero** (`home_page.dart` `_HeroBanner`): the card's height is the photo's fixed
  height (`heroBannerHeight`, 180 dp on a phone). The title, subtitle and "Explore
  now" pill are a `Positioned(left: 18, right: 18, bottom: 16)` column that grows
  **upward** with the text size; at 200 % it is taller than the photo, and the card's
  `clipChild` cuts off its top — the first line of the two-line title.
- **Nav bar** (`main.dart` `_GlowCapsule`): the selected capsule's label is one line
  with an ellipsis in a slot a quarter of the bar wide, so a scaled-up label cannot
  fit.

### Approach

- **Hero:** the text decides the card's height, never less than today's. The photo
  and gradient become `Positioned.fill` layers; the column sits in padding (18 dp
  sides, 16 dp bottom) inside a `ConstrainedBox(minHeight: heroBannerHeight)`,
  aligned bottom-left. At normal text the card is exactly as before; at large text it
  grows and the photo covers it. The class becomes public (`HomeHeroBanner`) so it can
  be pumped in a test.
- **Nav bar (user decision 2026-09-17):** limit text scaling for the bar **at its call
  site** in `MainScreen` with `MediaQuery.withClampedTextScaling`. The frozen
  `_LiquidGlassNavBar` / `_GlowCapsule` source and its lock-test hash stay untouched.
  The limit is the largest factor at which the longest label still fits the capsule
  on a 360 dp phone, measured on the emulator.

### Touched surfaces

flutter_app: `lib/home_page.dart`, `lib/main.dart` (call site only),
`test/home_hero_test.dart` (new).

## A-11 — "Your trip" truncates to "Your…" at 360 dp

### Problem

QA on +36: on a 360 dp phone the itinerary's heading reads "Your…" while its
Save / Edit / Full buttons keep their full width.

### Root cause

`saved_page.dart` (the `_builtPlan != null` header): one `Row` of
`[accent bar, Expanded(Text('Your trip')), … actions]`. The actions size
themselves; the title is the only flexible child, so it is the only thing that
gives. `_planAction`'s own comment records the same squeeze once before — a
fourth action was made icon-only for it — and three labelled actions still take
more than a 360 dp line leaves.

### Approach

Stop making the title the part that gives. The header becomes a `Wrap` of two
groups — the accent bar with the title, and the actions — so when they do not fit
on one line the actions move to their own line and the title keeps its size. No
width heuristics, and it holds at any text scale.

Extracted as a public `TripHeaderBar` so it can be pumped at 320 and 371 dp and at
2× text. Also, the icon-only Notes action carries no label for a screen reader
today; it gains `semanticLabel`.

Rejected: dropping the action labels below a width threshold (guessing text widths,
and worse for anyone using large text); a horizontally scrolling action row (hidden
controls).

### Touched surfaces

flutter_app: `lib/saved_page.dart`, `test/trip_header_test.dart` (new).

## A-12 — the first Explore card hides behind the nav bar on a short screen

### Problem

QA on +36 at 360 × 640 dp: at rest the first spot card's name sits behind the
floating nav bar; only its category chip shows. Dragging the sheet up recovers it.

### Root cause

`explore_page.dart:1683`: the places sheet rests at a fixed `initialChildSize: 0.4`
(also its only snap size, and the size the header taps expand to). Measured:

| Screen | Sheet at 0.4 | Header + first card | Nav bar clears the bottom by | First card's bottom |
|---|---|---|---|---|
| 411 × 914 | 366 dp | 71 + 190 | 89 dp (bar top at 825) | 809 — clear by 16 |
| 360 × 640 | 256 dp | 71 + 190 | 89 dp (bar top at 551) | 645 — **60 dp behind the bar** |

A fraction of the screen is the wrong unit: what the card needs is the room the
header, the card and the floating bar actually take, which does not shrink with the
screen.

### Approach

The sheet rests where the first card clears the bar:
`(barClearance + header + card + margin) / screenHeight`, clamped to 0.4–0.62, as one
pure function used for `initialChildSize`, `snapSizes` and the header tap.
`barClearance` is the body's bottom padding (the floating bar's own room), the header
estimate follows the text scale, and the card is the existing 190 dp photo, named as
a constant rather than repeated. On a 411 × 914 phone the sum is exactly today's 0.4,
so tall phones do not move; a 640 dp screen rests at ≈ 0.57.

Rejected: shrinking the card on short screens (the photo is the point); moving the
sheet above the nav bar permanently (it is deliberately full-bleed under it).

### Touched surfaces

flutter_app: `lib/explore_page.dart`, `test/explore_sheet_test.dart` (new).

## A-13 — the spot sheet's actions are below the fold on a short phone

### Problem

QA on +36: on the small phone "Read more", the slide-to-complete bar and Navigate
all need a scroll. Reproduced 2026-09-20 at 360 × 640 dp on the current build: the
sheet opens 461 dp tall (top at 179), the description ends at 634 and "Read more" is
already cut by the screen edge; the task row is entirely below it.

### Root cause

`widgets/place_sheet.dart:311`: the sheet opens at a fixed
`initialChildSize: 0.72` (and snaps there). On a 411 × 914 dp phone that is 658 dp,
which holds the photo, the facts, four folded lines of description and the task row.
The same fraction of a 640 dp screen is 461 dp — 197 dp less for content that has
not changed. `_Description`'s comment records the last time this bit: long text used
to push the same actions off the screen, and folding it to four lines fixed that
case.

### Approach

Open the sheet on what the content needs rather than on a share of the screen:
`spotSheetInitialSize(screenHeight)` = the 658 dp a tall phone gives it today,
as a fraction of this screen, clamped to 0.72–0.94 (its existing maximum). A tall
phone keeps 0.72 exactly; a 640 dp screen opens at 0.94, which puts the task row
about 30 dp above the bottom. The sheet also snaps back to that size.

Rejected: pinning the task row to the sheet's bottom while the rest scrolls — the
better long-term answer, but it restructures a 900-line sheet with two different
action layouts (completed and not), which is more risk than this defect warrants.
Recorded as a follow-up.

### Touched surfaces

flutter_app: `lib/widgets/place_sheet.dart`, `test/place_sheet_size_test.dart` (new).
