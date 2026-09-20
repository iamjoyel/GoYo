# QA P3 fixes — review record

Branch `fix/qa-p3-fixes` over `6bd7ebd`. One section per bug, written when the bug
is done.

## A-07 — "My location" fails silently when Location Accuracy is declined

Commits:
- `c432475` fallback and messages;
- `7a936e1` Explore's location-settings action;
- `f0841bc` stage-A fixes.

Suites: Flutter **547 passed** (baseline 535; 12 new A-07 tests, the file's 8
existing tests kept), analyzer clean.

**Stage A (reviewer subagent): FAIL, then fixed**

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Minor | Root-cause detail: on time-out the abandoned fused client stays in `GeolocationManager.locationClients`, so the dialog's answer reaches it but the Dart future has already timed out. Other `LocationServiceDisabledException` sources exist while services are on (no activity mid-rotation, SendIntentException). | Design corrected. A decline is now remembered only when the prompt covered GoYo. |
| 2 | **Major** | The session "declined" flag never cleared: after turning Location Accuracy on in Settings (as the message advises), the traveller stayed on the device-only route (GPS only on Android ≤ 11) until restart. | **Fixed** `f0841bc`: forgotten when GoYo returns from the background (`onShow`); test. |
| 3 | Minor | A time-out while the decline was remembered said `noFix` instead of `accuracyOff`. | **Fixed**; test. |
| 4 | Minor | The wait for resume after a covered time-out was unbounded (phone call, app switch). | **Fixed**: bounded at 60 s, then `noFix`; test. |
| 5 | Minor | A slow "No thanks" is not remembered (its answer is unknown), so the next tap shows the prompt again. | Accepted, documented as a known limit. |
| 6 | Nit | Worst case ~30 s (decline + device-only retry). | Accepted. |
| 8 | Minor | The time-out retry test would pass even if the wait for resume were skipped. | **Fixed**: the test asserts one call before resume. |
| 9 | Minor | `home_page.dart:165` and `settings_service.dart:186` call Google's location service directly, outside `getLocation`. | Out of scope; recorded as a follow-up. |

**Runtime**

- **Not verified: the decline itself.** It needs Google Location Accuracy switched off on
  the emulator. That is a device setting I don't change, and the user chose to skip
  runtime for A-07. Reported as *code change implemented; runtime verification
  unavailable* for the declined-prompt paths. The source analysis and the 12 tests
  drive a fake geolocator through each case, and 4 of them fail against the old
  logic.
- **Verified: the normal path** (Location Accuracy on, Android 16 emulator, final build):
  - Explore's "My location" centres the map on the fix and draws the puck (branch
    debug build, local backend).
  - Home's locate button switches to Explore and does the same (x86_64 release build
    against production, read-only).
  - No exceptions in logcat.
- **Emulator note:** the 171 MB debug APK no longer fits the AVD's free space above
  Android's reserve (`INSTALL_FAILED_INSUFFICIENT_STORAGE`); an x86_64 release build
  is 26.5 MB.

## A-09 — Home polls every 30 s on every tab and in the background

Commits:
- `ea46cad` ForegroundPoller;
- `c551657` Home/MainScreen wiring;
- `e1f23e1` stage-A fixes.

Suites: Flutter **557 passed** (10 new), analyzer clean.

**Stage A (reviewer subagent): PASS, minors fixed**

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Minor | Coming back within 30 s restarted a full 30 s timer, so Home could go ~60 s between refreshes (a chat badge arriving during a short trip away showed late). | **Fixed**: waits only the rest of the period; test. |
| 2 | Minor | The Upcoming Trip card no longer refreshed behind the itinerary overlay, so a trip saved or deleted there could linger. | **Fixed**: re-read when Home comes back on screen. |
| 3 | Minor | Two tests would pass for a lifecycle-blind poller. Missing: detached → resumed, put on screen while backgrounded. | **Fixed**; 3 tests fail against the first version. |
| 4 | Nit | Tick ran before the timer was armed. | **Fixed** |
| 5 | Nit | Doc said any dialog leaves the app inactive. | **Fixed** (system prompts only) |
| 6 | Nit | Unused `dart:async` import in `home_page.dart`. | **Fixed** |
| 7 | Nit | Poller built after the first fetch; `active` set by cascade. | **Fixed** (`active` at construction) |
| 8 | Nit | Wall-clock `DateTime.now` is skewed by manual clock changes. | Accepted: the test clock is injected; skew only shifts one refresh. |

**Runtime** (Android 16 emulator, x86_64 release builds against production, read-only).
GoYo's own counters from `dumpsys netstats`, 95 s windows:

| State | Before (`main` polling) | After (final build) |
|---|---|---|
| Home tab, idle | +33 tx pkts | +13 (polls continue, as they should) |
| Explore tab, idle | **+20** | **+1** |
| Backgrounded | +0 (Android 16 froze the process) | +0 |
| Itinerary overlay over Home, settled | — | **+0** |
| Back to Home after > 30 s away | — | refreshed at once |

- The backgrounded case could not show the bug on this emulator: Android 16 freezes a
  cached app within seconds. The QA run on +36 did measure it. The lifecycle stop is
  covered by the tests.
- Logcat is clean.

**New defect found, not fixed (outside A-09's scope):** `explore_page.dart:584`. Explore's
own `Timer.periodic(5 min)` → `_fetchPlaces()` has the same shape: Explore lives in
the never-disposed tab stack, so it keeps refreshing on other tabs, and
`_applyPlaces` re-resolves every pin image. In a settled 95 s window with the
itinerary overlay open, GoYo received **~13,000 packets** once, consistent with that
refresh firing. The fix would reuse `ForegroundPoller` with an `active` flag from
MainScreen.

## A-10 — at 200 % text the hero clips its title; nav labels truncate

Commits: `f8e837a` hero layout · `8822ba8` nav text limit · `869e07c` stage-A fixes.
Suites: Flutter **569 passed**, analyzer clean.

**Stage A: PASS with conditions, all conditions met**

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | **Major** | The card grew but the title still ellipsised at two lines, so on a platform that scales text linearly (iOS, Android ≤ 13) the same half-title would show. Android 16 scales large sizes non-linearly, which is why the emulator looked right. | **Fixed** `869e07c`: four lines once the title's size passes 30 logical pixels; a test pins the rule. |
| 2 | Minor | `Align(widthFactor: 1)` would let the card shrink to its text under a parent that gives a loose width. | **Fixed**: height factor only. |
| 3 | Minor | Nothing pinned the nav clamp; a refactor of `MainScreen` could drop it silently. | **Fixed**: `nav_bar_lock_test` now checks the call site. |
| 4 | Minor | "Connect" still truncates at 100 % on a 360 dp phone. | **Residual**, pre-existing inside the frozen bar; for the owner. |
| 5 | Nit | `PlaceImage`'s `height` was inert under `Positioned.fill`. | **Fixed** (dropped) |
| 6 | Nit | The loading skeleton's hero block is still a fixed 180 dp. | Skipped, as in phase A: the skeleton is approximate throughout. |
| 7 | Nit | The comment claimed iOS tab bars do not scale; they do. | **Fixed** (the real reason: the frozen capsule). |
| 8 | Minor | Test gaps: long title, empty subtitle, tablet width, exact bottom alignment. | **Fixed**: six hero tests. |

**Runtime** (Android 16 emulator, x86_64 release build, production data):

| Check | Result |
|---|---|
| Hero at 360 × 640, 200 % text | Full title over two lines, subtitle and "Explore now" visible; card grows 180 → 240 dp |
| Hero at 411 × 914, 100 % | Byte-identical dumps to the previous build |
| Nav bar at 200 %, each of the four tabs, 360 dp | Bounds identical to 100 %: "Home", "Explore", "Profile" whole ("Connect" truncates, as it does at 100 %) |
| Before the fix, same build minus the change | Hero read "Adventure"; capsule read "Ho…" |

## A-11 — "Your trip" truncates at 360 dp

Commit `318f013`. Suites: **576 passed**, analyzer clean.

**Runtime:** at 360 × 640 with a trip built, the heading measures 66.7 dp wide — the
same as on a 411 dp phone — so it reads "Your trip", not "Your…", and Save / Edit /
Full sit beside it on the same line.

At 200 % text on the same phone the header splits, which is the point of the Wrap:
"Your trip" on its own line at y 351–387, then Save (x 20–115), Edit (123–206) and
Full (214–294) on a second line, the rightmost action 46 dp clear of the gutter.
Nothing is clipped and logcat records no overflow. The emulator's production trip
carries no notes, so the four-action case — where the actions group wraps within
itself — is covered by `trip_header_test.dart`, not by the device.

Stage A (with A-12 and A-13, commit `4d7e230`) raised one finding here:

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Minor | The actions group was still a `Row`, so at the largest text sizes four labelled buttons are wider than a 360 dp line on their own. | **Fixed**: the group is a `Wrap` too. |

## A-12 — the first Explore card hides behind the nav bar on a short screen

Commits: `a52ef6f` the rest size · `4d7e230` stage-A fixes.
Suites: **583 passed**, analyzer clean.

**Stage A: PASS with conditions, all conditions met**

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | **Major** | The bar clearance came from the body's bottom padding, which `Scaffold` zeroes while the keyboard is up. Tapping Explore's search on a 360 × 640 phone would have jumped the sheet from 0.57 to 0.43 with no animation, and back on dismiss. | **Fixed** `4d7e230`: the clearance is the bar's own room over the gesture inset, which the keyboard does not touch. Test pins it. |
| 2 | Minor | A fresh `snapSizes` list on every rebuild — `DraggableScrollableSheet` compares them by identity and re-snaps when they differ, cancelling a drag; Explore rebuilds on every frame of the offline banner's animation. | **Fixed**: one list per resting place. |
| 3 | Nit | `kSheetHeaderHeight` did not say where it was measured. | **Fixed** (comment). |

**Runtime** (Android 16 emulator, x86_64 release build, production data):

| Screen | Sheet header rests at | First card | Nav bar top | Result |
|---|---|---|---|---|
| 360 × 640 (before) | y 384 | ends 645 | 551 | 60 dp of the card behind the bar |
| 360 × 640 (after) | y 273 | 344–534 | 551 | name and chip clear by 17 dp |
| 411 × 914 (before) | y 549 | — | 825 | — |
| 411 × 914 (after) | y 547.4 | 618–808 | 825.5 | fraction 0.401 — the old resting place; card clears by 17 dp |

The keyboard case, measured on the short phone: at rest the header sits at y 273;
with the keyboard up (`mInputShown=true`) the body shrinks to 341 dp and the header
moves to y 152 — the sheet keeping its fraction of a smaller body, not dropping to
0.43; on dismissal it returns to exactly y 273. The tall phone was measured with the
keyboard up first (body 571 dp, header y 342.5 = the same 0.40) and again with it
down (body 914.3, header y 547.4), which is the same fraction both times.

**Residual:** at 200 % text on 360 × 640 the header alone grows to 120 dp, the rest
size reaches its 0.62 ceiling, and the first card ends at y 553 against a nav bar
whose top edge is y 551 — a 2 dp overlap of the floating bar's rounded corner. The
ceiling is deliberate (the map must not be swallowed); the card's name and chip are
fully legible. Recorded, not fixed.

## A-13 — the spot sheet's actions fall below the fold on a short screen

Commits: `a51b8b6` the opening size · `4d7e230` stage-A fixes.
Suites: **583 passed**, analyzer clean.

**Stage A: PASS with conditions, all conditions met**

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Minor | `openAt` and its `snapSizes` list were rebuilt inside the sheet's builder, so the list's identity changed on every rebuild and could cancel a drag. | **Fixed** `4d7e230`: both worked out once, above `showModalBottomSheet`. |
| 2 | Nit | The size test asked only that the task row clear the screen's edge, not the gesture inset. | **Fixed**: the test now asks for 24 dp of clearance. |
| 3 | Nit | A stray double blank line in `place_sheet.dart`. | **Fixed**. |

**Runtime** (Android 16 emulator, x86_64 release build, production data):

| Check | Result |
|---|---|
| 360 × 640, Salisbury Crags | Scrim ends y 38.3 → sheet opens at 0.94. Description 401–493, "Read more" 493–522, "SIGN IN TO COMPLETE" and Navigate 540–598, the 150 m hint 606–621 — all on screen, nothing scrolled |
| 360 × 640, Craigmillar Castle | Same bounds for the task row (540–598): the size does not depend on the spot |
| 360 × 640, before the fix | Description ran to y 634, "Read more" already cut off, the task row entirely below the fold |
| 411 × 914 | Scrim ends y 256 → 0.72 exactly, the size it has always opened at; task row 792–850 |
| Drag, slow 100 dp | Snaps back to 0.94 with the task row in place |
| Drag, 200 dp flick down | Dismisses, as it did before |
| Close with BACK | Returns to Explore, whose own sheet is still at y 273 |
| logcat | No `RenderFlex` overflow, no exceptions, over the whole session |

**Residual:** at 200 % text on a 360 × 640 screen the description alone fills the
sheet — "Read more" ends exactly at y 640 and the task row needs a scroll. The QA
finding was at the default text size, and the sheet is already at its 0.94 maximum;
going further would mean a different layout for the task row, not a different size.
Recorded, not fixed.

## Branch review (phase 6) — `/code-review` xhigh over `main...HEAD`

Commit `bb0d5e8`. Suites after the fixes: Flutter **586 passed**, analyzer clean.
11 findings, none critical.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | **Major** | `_rememberDecline` armed the forget-on-return listener while GoYo could still be behind the prompt. Android delivers the answer to the activity before resuming it, so on a device that stops GoYo for the prompt, the return from the prompt cleared the flag it had just set and the next tap brought the prompt back — the repetition A-07 exists to stop. The suite could not see it: its decline helper only drives `inactive`. | **Fixed** `bb0d5e8`: armed once GoYo is back in front. A new test drives `hidden` and fails against the old code. |
| 2 | Minor | `covered` comes from `onInactive`, which also fires for the notification shade or a call, so an unrelated Play-services failure is remembered as a decline and the session prefers device-only location. | **Skipped**: requiring `hidden` would stop the decline being remembered at all where the prompt merely pauses GoYo. Both paths still return a fix. Known limit. |
| 3 | Minor (altitude) | `opensLocationSettings` is honoured only in `explore_page`; check-in from the spot sheet and Connect's three requests show the message with no way to reach the setting. | **Deferred**: needs a shared snack helper reaching into Connect. Follow-up. |
| 4 | Minor | `spotSheetInitialSize` ignores text scale, unlike its sibling. | **Skipped**: the sheet is already at its 0.94 maximum at 200 %; only a pinned footer would help. Recorded as A-13's residual. |
| 5 | Minor | `active` does not account for routes pushed above Home, so the poll runs under a pushed page. | **Deferred**: needs a `RouteObserver` in the root widget. Follow-up. |
| 6 | Minor | Nothing pinned MainScreen's `active` expression — the whole of A-09 outside the poller. | **Fixed**: `test/home_poll_wiring_test.dart`. |
| 7 | Minor | No test tapped `TripHeaderBar`'s actions, so the extraction's callback wiring was unpinned. | **Fixed**: a test taps all four. |
| 8 | Minor (reuse) | The sheet's list keeps a hardcoded 110 dp bottom padding for the bar that now has `kFloatingNavBarRoom`. | **Skipped**: deriving it changes the scroll extent and would need re-measuring. Follow-up. |
| 9 | Nit | The `Builder` around the sheet exists only to hold one local. | **Skipped**: removing it means re-indenting ~180 lines, against the surgical-diff rule. |
| 10 | Nit | `_inFront` treats a null lifecycle state as in front. | **Skipped**: the opposite default can leave Home never polling at all. |
| 11 | Nit | Stray double blank line in `place_sheet.dart`. | **Fixed**. |

**Follow-ups recorded for the owner:** Explore's own 5-minute timer (A-09 section),
the location-settings action at the other call sites (#3), Home's poll under pushed
routes (#5), and the sheet's 110 dp padding (#8).
