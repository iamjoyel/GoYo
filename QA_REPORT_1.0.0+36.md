# GoYo — Closed-Test QA Report

**Build under test:** 1.0.0+36 (versionCode 36, release APK, obfuscated, upload-key signed)
**Backend:** production `https://api.goyonders.com`
**Date:** 2026-09-16
**Tester mode:** external QA, **signed out (guest) throughout** — by agreement, no
Google account was placed on any emulator, so every account-gated screen is
reported **NOT TESTED**, never assumed to pass.

---

## A. Executive summary

GoYo 1.0.0+36 is **stable**. It did not crash once in this pass: 1,500 randomised
monkey events, rapid tab-switching, back-button mashing, repeated force-stops,
lock/unlock cycles, airplane-mode transitions and five different screen
geometries all completed with zero `FATAL EXCEPTION`, zero ANRs and zero Flutter
`RenderFlex` overflows in logcat. Cold start is 1.3–1.5 s, warm start ~350 ms,
and the process sits at 85 MB PSS. Several defects from the 2026-09-12 pass are
confirmed **fixed**: the OpenStreetMap tile block is gone, offline cold start now
says "You're offline — showing what GoYo saved" instead of claiming there is no
content, Home has a real error state with a "Try again" button, and the app is
portrait-locked on phones.

What it is **not** yet is correct. Six P2 defects damage the product's own
headline promises:

- Every generated trip begins and ends roughly **7 km outside the city**, because
  an area name resolves to its bounding-box midpoint rather than its centre.
- The **first edit to a trip silently deletes spots the traveller never removed**
  — 8 spots became 5 after removing one.
- A place nobody has rated is presented as **"0.0 out of five"** and is then
  hidden from anyone who uses the rating filter.
- While offline, the offline banner **covers the Explore search bar** and the
  field cannot be focused at all.
- On a tablet the portrait lock is **ignored by Android 16**, and the app renders
  a landscape layout nobody designed.
- The guest Home feed's "Top Destinations" rail is **empty in production**.

None of these stop a tester using the app, so the closed test can continue on
this build. None of them should reach production.

---

## B. Test execution summary

| | Count |
|---|---|
| Test cases executed | 118 |
| Passed | 97 |
| Failed | 18 |
| Blocked | 3 |
| Not applicable / not reachable | 2 |
| Screens **NOT TESTED** (account-gated, by agreement) | 13 |

"Blocked" = Explore search while offline (A-08), and two BLE-mesh paths that need
two physical radios.

---

## C. Bugs by severity

**P0 — Blocker: none.**

**P1 — Critical: none.** No crash, no data corruption, no authentication failure
and no secret exposure was found on the surface tested.

### P2 — Major (6)

---

**Bug ID:** A-03
**Severity:** P2
**Device:** all
**Android:** 16 (API 36)
**Screen:** Quick build · Generate itinerary · route map
**Feature:** Itinerary generation

**Steps to reproduce:**
1. Itinerary tab → **Quick build**.
2. Type `Edinburgh`, pick dates 16–18 Sep, leave times at 9:00 AM – 6:00 PM.
3. **Build my trip in one tap**.
4. Read day 1's first leg, then open **Full**.

**Expected result:** the day starts in Edinburgh, near the spots it is about to visit.

**Actual result:** day 1 reads `START FROM City of Edinburgh 9:00 am` then
**`7.0 km · 14 min drive`** to a Grassmarket spot, and `7.7 km · 18 min drive`
back at 5:57 pm. Day 2 is the same at 6.8 km. The route map plants
**"Starting point" in Colinton/Craiglockhart**, a residential suburb the
traveller never named. That is ~15 km of the trip's 60.6 km total, and around
half an hour a day of driving that does not exist.

**Frequency:** 2 of 2 trips built, and it is not Quick-Build-only — the guided
wizard's own **Base** field, set to the area, gave `7.6 km · 15 min drive`.
Any origin expressed as an *area* is affected. Only a specific address or the
wizard's "Pick on the map" escapes it.

**Suggested investigation:** `backend/itinerary/plan.py:1198`
`_area_centre_and_max_detour_km` returns the **bbox midpoint** of the requested
area, and `_resolve_locations` (plan.py:1221) uses it as the default origin.
"Edinburgh" resolves to the City of Edinburgh council area, whose bbox spans
Queensferry to the Pentlands. The backend already knows the right answer —
`GET /api/app/geocode?q=Edinburgh` returns `55.9533, -3.1884`, Princes Street.
Use the geocode point (or the centroid of the day's own candidate cluster) as the
default origin and keep the bbox midpoint for `max_detour_km`, which is what that
function is genuinely good for.

---

**Bug ID:** A-06
**Severity:** P2
**Device:** all
**Android:** 16
**Screen:** Itinerary → day timeline
**Feature:** Trip editing

**Steps to reproduce:**
1. Quick build a 3-day Edinburgh trip. Summary reads **"8 spots … 17 left out"**.
2. Swipe left on **one** spot to remove it.
3. Wait for "Recalculating route times…" (~12 s).

**Expected result:** 7 spots, 18 left out.

**Actual result:** **"5 spots … 20 left out"** — three spots the traveller never
touched are gone, and day 1 also loses its "Old Town" theme label. No warning,
no undo.

**Frequency:** once per trip, on the first edit only. A second removal behaves
correctly (5 → 4 spots, 20 → 21 left out), so the loss happens on the transition
from a planner-built trip to an edited one.

**Suggested investigation:** consistent with the rebuild switching into
`respect_order` mode, where `_order_preserving_day_buckets` drops every kept
candidate that is not in `must_see_ids` (documented at
`backend/itinerary/plan.py:39-47`). Check what the app puts in `must_see_ids`
when it rebuilds after an edit — `flutter_app/lib/saved_page.dart` around the
payload at line 2230 — and whether `respect_order` should carry the planner's own
picks forward.

---

**Bug ID:** A-01
**Severity:** P2
**Device:** all
**Android:** 16
**Screen:** Place sheet · Explore filters
**Feature:** Ratings

**Steps to reproduce:**
1. Explore → search `Vennel` → tap the result.
2. Read the rating row.
3. Clear the search, open **Filters**, choose **3 stars & up**, dismiss.

**Expected result:** a place nobody has rated shows no score, and is not judged
by a rating filter.

**Actual result:** the sheet shows **`0.0 ★☆☆☆☆ (0)`** — a confident claim that
the spot is the worst possible score. Applying "3 stars & up" returns **27
spots**, exactly 33 minus the 6 never-rated places, so a brand-new spot is
invisible to anyone who filters.

**Frequency:** always; 6 of the 33 places in production (18% of the catalogue) —
Vennel, The Milkman, Landform Ueda, Buttermere Infinity Pool, Broadhaven Bay,
New College. The API itself returns `rating: 0.0, num_ratings: 0` for them.

**Notes:** the rest of the app already gets this right — the Explore list card
hides the badge, and the wizard's must-see list omits the "Rated" line entirely.
Only the sheet and the filter disagree.

**Suggested investigation:** make rating nullable end to end; render nothing (or
"Not rated yet") at zero ratings, and exclude unrated places from the minimum
rating filter rather than scoring them zero.

---

**Bug ID:** A-08
**Severity:** P2
**Device:** all
**Android:** 16
**Screen:** Explore
**Feature:** Offline behaviour / search

**Steps to reproduce:**
1. Enable airplane mode.
2. Open Explore.
3. Tap the search bar and type anything.

**Expected result:** the offline banner sits above the chrome; search still focuses.

**Actual result:** the banner occupies y 101–140 while the search field occupies
y 131–189, so the banner is drawn **over** the upper half of the search pill —
the placeholder text is sliced through the middle and the filter icon is partly
hidden. It is not only cosmetic: tapping anywhere on the pill (tested at y=160
and y=200) leaves `dumpsys input_method` reporting `mInputShown=false`. The
keyboard never opens and search is unusable for as long as the banner is up.
The identical taps work online.

**Frequency:** always, whenever the offline banner is showing.

**Screenshot:** `BUG-A08-offline-banner-covers-search.png`

**Suggested investigation:** lay the banner out above the search bar (push the
map chrome down) instead of stacking both at the same coordinates.

---

**Bug ID:** A-14
**Severity:** P2
**Device:** tablet geometry, 1600×2560 @240 = **1067 × 1707 dp** *(corrected — first published as 800 × 1280 dp)*
**Android:** 16 (API 36)
**Screen:** all
**Feature:** Large-screen support

**Steps to reproduce:**
1. Put the app on a display with smallest width ≥ 600 dp.
2. Use it in landscape (2560×1600 @240 = 1707 × 1067 dp; first published as 1280 × 800).

**Expected result:** either a designed landscape layout, or a letterboxed
portrait one.

**Actual result:** the app renders **full-screen landscape with no letterbox**
(`dumpsys window` reports an empty `mLastLetterboxDetails`). `main.dart:54`
requests portrait for every device, and Android 16 ignores that request for
apps targeting SDK 36 on large displays. What the traveller gets:

- Home's hero becomes a 1280 × 215 dp letterbox strip of sky
- Highlights cards blow up to ~750 dp wide and bleed off both edges
- the nav bar stretches across ~1680 dp — a ~410 dp "Home" pill on the far left,
  three bare icons scattered to the right
- about one and a half sections fit above the fold
- on Explore the second spot card's title is cut off behind the nav bar

The portrait lock **does** hold on phones: forcing `user_rotation=1` at sw411dp
leaves the app's config at `port … mRotation=ROTATION_0`. The problem is
specific to large screens, which is exactly what Play's tablet quality checks
look at.

**Frequency:** always on a large screen.

**Screenshot:** `BUG-A14-tablet-landscape-undesigned.png`

**Note:** the spot sheet is the one component that behaves — it constrains
itself to a centred ~570 dp card rather than stretching.

---

**Bug ID:** B-03
**Severity:** P2
**Device:** all
**Screen:** Home
**Feature:** Content

**Steps to reproduce:** cold start as a guest, scroll Home to the bottom.

**Expected result:** "Top Destinations" shows destinations.

**Actual result:** **"No destinations available yet."** `GET /api/app/home`
returns `destinations: []` with `dest_meta {mode: auto, source: manual,
country: null}`, so the rail is permanently empty for every closed tester, with
a "See all ›" affordance pointing at nothing in particular (it does navigate to
Explore, so it is not a dead end). Highlights has only 2 items, which an
infinite carousel shows with the same card peeking on both sides.

**Suggested investigation:** this is a content/config gap rather than a code
bug — either populate `destinations` or hide the section when it is empty.

---

### P3 — Minor (8)

| ID | Summary |
|---|---|
| **A-07** | **"My location" fails silently** when Google's Location Accuracy dialog is declined. The map does not move, no puck appears, no message is shown; repeated taps just reopen the same system dialog. The traveller granted the permission and gets no clue why nothing happens. |
| **A-09** | **Home polls the backend every 30 s forever** — on every tab and while backgrounded. `home_page.dart:1094` starts a `Timer.periodic(30 s)` calling `fetchData()` + `_fetchNotifications()`; it is cancelled only in `dispose()`, and Home lives in an `IndexedStack` so it is never disposed. Measured with airplane mode on: 3 polls in 95 s sitting on **Explore**, 2 polls in 95 s with the app **backgrounded**. ≈240 requests/hour/user, on their data and battery. |
| **A-10** | At `font_scale 2.0` the **Home hero clips its own title** — "Discover Your Next Adventure" renders as just "Adventure". Nav labels truncate to "Ho…". |
| **A-11** | At 360 dp wide the itinerary's **"Your trip" heading truncates to "Your…"** while its four buttons keep full width. |
| **A-12** | At 640 dp tall the **first Explore spot card's name sits behind the floating nav bar** at rest; only its category chip shows. Recoverable by dragging the sheet. |
| **A-13** | On the small phone the **spot sheet's primary actions are below the fold** — "Read more", slide-to-complete and Navigate all need a scroll. `place_sheet.dart:845` carries a comment about having fixed exactly this, so it is a short-screen regression. |
| **A-15** | The **tablet portrait layout is the phone layout stretched**: one column at 1067 dp, a full-width search bar with its filter icon ~1000 dp away, ~755 dp Highlights cards, Explore cards as ~1030 × 190 dp banners with the photography squashed, and about a third of Home empty. At 800 dp (a 7" tablet in portrait) the same layout still reads well, so it starts somewhere between 800 and 1067 dp. *(Corrected — first published as 800 dp stretched and 600 dp reading well.)* |
| **B-01** | **Interactive API docs are public in production.** `/docs`, `/redoc` and `/openapi.json` (108 KB, 124 routes) all return 200 to an unauthenticated caller, publishing the whole route surface and schemas. Nothing depends on obscurity, but it is free reconnaissance and trivial to gate. |

### P4 — Cosmetic (4)

| ID | Summary |
|---|---|
| **A-02 / A-05** | **Pluralisation is inconsistent**: "1 spots" on Explore and "1 saved spots" on the itinerary header, while the same summary row correctly uses `countLabel()` for "3 meals" and the wizard correctly says "1 saved spot". |
| **A-04** | **"17 left out"** is rendered with `Icons.error_outline_rounded` and cannot be opened, for a count the code's own comment calls "the planner working, not something a traveller needs to read" (`saved_page.dart:2481`). |
| **B-02** | **No `Strict-Transport-Security` header** on `api.goyonders.com`. The app is unaffected (it pins to https and release builds ban cleartext); this is for browsers and the admin dashboard. |

---

## D. Device compatibility matrix

> **Correction (2026-09-17).** The tablet geometries were synthesised with
> `wm density 240`, a scale of 1.5, but their dp sizes were first worked out as if
> the scale were 2. The true sizes are 800 × 1280 dp (`1200x1920`), 1067 × 1707 dp
> (`1600x2560`) and 1707 × 1067 dp landscape (`2560x1600`). Every finding stands —
> the stretched layouts were on wider screens than stated — but the widths quoted in
> A-14, A-15 and this matrix are corrected above.


**Method note, stated plainly:** the host machine has 8 GB of RAM and could not
keep a second AVD's system services alive (repeated
`Can't find service: window/package` after two rebuilds and a RAM increase).
D1/D3/D4/D5 were therefore produced by reconfiguring the one stable emulator
with `wm size` + `wm density`, which is the fallback the test plan named for
this case. **Screen-size coverage is real; per-device OS coverage is not** —
every synthesised configuration runs Android 16 (API 36).

| Test area | Small phone 360×640 | Standard 411×914 | Tablet 800×1280 | Tablet 1067×1707 | Tablet landscape 1707×1067 |
|---|---|---|---|---|---|
| App launch | ✅ | ✅ | ✅ | ✅ | ✅ |
| Home | ✅ | ✅ | ✅ | ⚠️ stretched | ❌ undesigned |
| Explore / map | ✅ | ✅ | ✅ | ⚠️ banner cards | ⚠️ title clipped |
| Place sheet | ⚠️ actions below fold | ✅ | ✅ | ✅ | ✅ |
| Quick build | ✅ | ✅ | ✅ | ✅ | ✅ |
| Itinerary | ⚠️ heading truncated | ✅ | ✅ | ✅ | ✅ |
| Route map | ✅ | ✅ | ✅ | ✅ | ✅ |
| Offline mode | ❌ search blocked | ❌ search blocked | ❌ search blocked | ❌ search blocked | ❌ search blocked |
| Orientation | ✅ locked portrait | ✅ locked portrait | ✅ locked portrait | ❌ lock ignored | ❌ lock ignored |
| Responsive UI | ⚠️ 3 minor clips | ✅ | ✅ | ⚠️ stretched | ❌ |
| Login screen | ✅ | ✅ | ✅ | ✅ | ✅ |
| Connect (guest invite) | ✅ | ✅ | ✅ | ✅ | ✅ |
| Login / XP / Chat / Profile | **NOT TESTED** | **NOT TESTED** | **NOT TESTED** | **NOT TESTED** | **NOT TESTED** |

Physical **OnePlus AC2001 (Android 12, API 31)** is attached and already running
1.0.0+36, but it is the owner's daily phone and signed into their account.
Testing on it would have meant entering account-gated screens, which this pass
was scoped out of. **API 31 is therefore NOT TESTED**, and it is the oldest OS
the app supports above `minSdk 24`.

### NOT TESTED — account-gated (13 screens)

Profile hub · XP and coins · Personal info · Account settings · Login security ·
Notification settings · Refer a friend · Blocked travellers · Travel preferences ·
Help and support · Connect discovery/search/chat/voice notes · Nearby mesh
(broadcast, peer list, chat) · Sign-up flow.

BLE mesh additionally needs two physical radios and has never been tested on
real hardware. `nearby_chat_page.dart:110` shows the string
**"Offline · end-to-end encrypted"** — defensible for the peer-to-peer mesh, but
worth confirming before anyone reads it as a claim about Connect chat, which is
server-recoverable and must never be described as end-to-end.

`ComingSoonPage` is unreachable in practice: it is the fallback tap target for
manual destination cards, and `destinations` is empty in production (B-03).

---

## E. Responsive UI findings

The layout holds up well. **No `RenderFlex` overflow was logged at any geometry**
(360, 411, 800, 1067 and 1707 dp wide), nothing was pushed off-canvas, no dialog
exceeded its screen and SafeArea is respected throughout. The issues are
proportional rather than structural:

- **Small screens** lose text to truncation and put content behind the floating
  nav bar (A-11, A-12, A-13).
- **Large screens** are not designed for, only survived (A-14, A-15). The
  breakpoint where it stops reading well is between **800 and 1067 dp**; 800 dp is fine.
- **Large text** (200%) clips the Home hero title (A-10); 130% is clean.

---

## F. Functional issues

Broken or wrong, in priority order: trip origin (A-03) · trip editing data loss
(A-06) · unrated places (A-01) · offline search (A-08) · silent location failure
(A-07) · empty destinations rail (B-03).

Working well and worth recording: guest save → the saved spot is correctly
pulled into the next plan as "a must-see you asked for"; Save vs History
(10-entry roll, offline badge, delete, Clear all); past dates properly
non-selectable; "Read more"/"Read less"; Navigate handing off to Google Maps and
returning with state intact; special characters, `<script>` and an 80-character
search string all handled; zero-result search stating the truth while online;
the planner reporting honest free time instead of padding days.

---

## G. Performance

| Metric | Result |
|---|---|
| Cold start (3 runs, force-stop) | **1.41 s / 1.45 s / 1.31 s** |
| Warm start (2 runs) | **366 ms / 346 ms** |
| Cold start, airplane mode | 2.80 s (serves cache, shows offline banner) |
| Cold start, GSM-throttled link | 1.68 s to first frame, content from cache |
| Memory after a full session | **85 MB PSS**, 199 MB RSS, 31 MB native heap |
| Quick Build generation (cold) | ~20 s including geocode and the permission prompt |
| Map tiles after a large camera jump | ~8 s of flat grey, no loading indication, then correct |

No jank, freezes or runaway memory were observed. Emulator-measured — GPU
smoothness and GPS behaviour still want a real device.

The one performance defect is **A-09**, the 30-second background poll.

---

## H. Crashes

**None.** Specifically survived with no `FATAL EXCEPTION`, ANR or unhandled Dart
error in logcat:

- `monkey --throttle 120 -s 20260916 -v 1500` (1,500 randomised events, 64 s)
- 24 rapid nav-bar tab switches back to back, then 12 rapid back presses
- repeated force-stop + cold relaunch (6 cycles)
- Home → recents → back → relaunch → screen off → screen on → unlock
- airplane mode on/off with requests in flight, and a GSM-throttled link
- removing itinerary spots mid-recalculation
- five display reconfigurations with the app running
- font scale 1.0 → 1.3 → 2.0
- denying location, then granting it, then declining Google's accuracy dialog

---

## I. Google Play closed-test review

| Check | Result |
|---|---|
| versionCode / versionName | 36 / 1.0.0 — unique, symbols archived under `release-symbols/1.0.0+36/` |
| targetSdk / minSdk | 36 / 24 — meets the current Play target-API requirement |
| **16 KB page size** | **PASS.** `zipalign -c -P 16` clean, and all 8 native libs are LOAD-aligned ≥ 0x4000 (`libapp.so` and `libflutter.so` at 0x10000). |
| Signing | Upload key `9A:0C:A4:BB:…:60:8A`, APK Signature Scheme v2 (fine for minSdk 24 with Play re-signing) |
| ABIs | arm64-v8a, armeabi-v7a, x86_64 |
| Data-deletion URL | `https://goyonders.com/delete-account` → 200, reachable without the app. privacy / terms / faq / how-it-works / about all 200. |
| Permissions vs Data safety | INTERNET, ACCESS_NETWORK_STATE, COARSE/FINE_LOCATION, RECORD_AUDIO, BLUETOOTH_SCAN/ADVERTISE/CONNECT, USE_BIOMETRIC/USE_FINGERPRINT. No `POST_NOTIFICATIONS`, no camera, no media-read — consistent with an in-app notification inbox and the system photo picker. |
| Age gate | Terms say 18+; `SIGNUP_MIN_AGE = 18` in `backend/main.py:2390` enforces it. Consistent. |
| First run with no Google account | Fine — the app is guest-first and everything except Profile renders signed out. |
| **Large-screen quality** | **FAIL — see A-14.** A reviewer opening this on a tablet gets an undesigned landscape layout. |
| E2E claims | Connect's UI correctly avoids claiming end-to-end. Mesh chat says "Offline · end-to-end encrypted" — verify before shipping copy that could be read as covering Connect. |
| Secrets in logs | None. No key, token, password or session value appeared in any logcat capture; the only app-level log lines were benign `I/flutter` network errors. |

---

## J. Recommended fixes, in order

1. **A-03** — use the geocode point, not the bbox midpoint, as the default trip
   origin. Every trip is currently wrong by ~15 km and half an hour a day.
2. **A-06** — stop the first trip edit from discarding planner-chosen spots, or
   warn and offer an undo.
3. **A-08** — lay the offline banner above the Explore search bar; it currently
   makes search unusable offline.
4. **A-01** — make rating nullable; show nothing at zero ratings and keep unrated
   places out of the rating filter.
5. **A-14** — decide what a tablet gets. Android 16 will not honour the portrait
   request on large screens, so either design the landscape layout or accept
   letterboxing explicitly.
6. **B-03** — populate `destinations`, or hide the rail while it is empty.
7. **A-09** — pause the 30-second poll on `AppLifecycleState.paused`, and ideally
   only run it while Home is the selected tab.
8. **A-07** — surface a message when the location-settings check is declined.
9. **A-11 / A-12 / A-13 / A-10** — the small-screen and large-text clips.
10. **A-15** — a tablet layout worth the name (multi-column lists, constrained
    content width).
11. **B-01 / B-02 / A-02 / A-04 / A-05** — gate the API docs, add HSTS, fix the
    plural strings and the error-styled "left out" chip.

**Before the next production submission,** also cover what this pass could not:
account-gated screens, XP and coins, Connect chat, the sign-up flow, and API 31.

---

## K. Final release status

# NOT READY — FIXES REQUIRED

To be precise about what that means: **the closed test can continue on this
build** — it is stable, fast, and nothing found here stops a tester using it.
The verdict is about promotion to production. Six P2 defects are open, and two
of them (A-03, A-06) damage the feature the app is built around: one makes every
generated itinerary wrong, the other quietly deletes the traveller's spots. A
third (A-14) is exactly what a Play reviewer sees on a tablet. Roughly a third
of the app's screens were not exercised at all, and no build should be called
production-ready while that is true.

---

### Appendix — data created during testing

On production, guest-side only: one device-local saved spot (Vennel, in
`GuestStore` — not a server record), and **three itinerary plans** generated
through `/api/app/itinerary/plan`, which the backend records in its rolling
10-entry history. No reports, blocks, deletion requests, support messages,
ratings, Connect writes or account changes were made.

Screenshots referenced above are in the session scratchpad under `shots/`.
