# Tablet responsive layout (A-14 / A-15, phase A) — review

Branch `feat/tablet-responsive` over `e676cbf`, reviewed 2026-09-17: a stage-A
reviewer after task 7, my stage-B review, then a whole-branch `/code-review` at
level **xhigh**. Every finding below was fixed on the branch or is recorded here
with a reason.

Final suites: Flutter **532 passed** (baseline 504; 28 new), `flutter analyze`
clean. Backend untouched.

## Stage A (reviewer subagent) — verdict PASS, with findings

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | **Major** | Home's shelves (categories, Highlights, Top Destinations) use `Clip.none`. Inside the boxed 840 dp column their cards painted into the side margins and popped in and out as they crossed the column edge. | **Fixed** `8784be1`. The column became side padding (`sideGutter`) instead of a box, so the shelves start in line with the column and scroll to the screen's edges. Highlights keeps its centre card at 76 % of the column (`columnShare`). The wrappers and their re-indentation are gone. |
| 2 | Minor | The orientation was decided once at start-up, so a foldable launched unfolded and then folded would rotate on its phone-sized screen. | **Fixed** `59020b6`. `OrientationRule` is a binding observer and decides again on every metrics change. |
| 3 | Minor | `portraitOnly(NaN)` returned false. | **Fixed** `8784be1` (`!(x >= 600)`) |
| 4 | Minor | Test gaps: the one-column rule up to 440 dp and the 656 dp boundary were not pinned, and a gap was hard-coded as 16. | **Fixed** `8784be1` |
| 5 | Nit | The skeleton's hero stays 180 dp. | Skipped; see branch review 6. |
| 6 | Nit | `design.md` said `spotCardMinWidth` 340. | **Fixed** (design updated to 320) |
| 7 | Nit | `Alignment.centerLeft` not RTL-aware. | **Fixed** `d52b262` |

Stage B (mine) found one more before the build ran. `FlutterView.display`
null-asserts its entry in the display map, so reading it before `runApp` would
throw rather than keep the lock. **Fixed** `ff20f0a` by reading
`platformDispatcher.displays.firstOrNull`.

## Whole-branch `/code-review` (xhigh)

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Minor | Tablets are unlocked in phase A, before phase B adapts the itinerary, wizard, route map and Connect. Android ≤ 15 tablets newly rotate into those unadapted screens. | **Accepted.** The user approved the plan with rotation in phase A over the offered "Rotation in phase B". **Ship phase B in the same release.** (Android 16 tablets already rotate them today.) |
| 2 | Minor | The lock state was recorded before `setPreferredOrientations` returned, so a refused call was never retried. | **Fixed** `85bedc7` (forgotten on failure; test) |
| 3 | Minor | A zero pixel ratio gave size / 0 = Infinity, which unlocked a phone. | **Fixed** `85bedc7` (`OrientationRule.shortestSideDp`; test) |
| 4 | — | "Home column off-centre with side insets" | **Not a defect.** Top block and sections share one `SafeArea`, so the column is centred in the safe area. |
| 5 | Minor | "Show more" ran the full sheet width (1667 dp). | **Fixed** `8dcdb08` (capped at 560, centred) |
| 6 | Nit | The skeleton's hero is 180 dp against a real hero of up to 320 on a tablet. | **Skipped.** The skeleton is already approximate on phones (Highlights 200 vs 215), and matching one block means de-constifying the whole skeleton for a one-second state. |
| 7 | Minor | The grid's column count and the list padding literal could drift apart. | **Fixed** `8dcdb08` |
| 8 | Minor | The gutter expression was repeated at six sites. | **Fixed** `c2fe219` (`GoYoLayout.sideGutterOf`; widget test) |
| 9 | Nit | The destinations empty state was still on a fixed 20 dp. | **Fixed** `c2fe219` |
| 10 | Minor | No page-level widget test pins phone invariance. | **Skipped.** Home and Explore cannot be pumped without the map and network, and the nav bar is private. Invariance is pinned by the token tests and by the recorded emulator bounds below. Follow-up. |

No critical findings.

## A wrong turn, recorded so it is not repeated

`c12f29e` added "judge the lock by the window too", on the evidence that
`dumpsys activity activities` still showed `requestedOrientation=USER_PORTRAIT`
after a live unfold. **That field does not update on a display that ignores
orientation requests** (Android 16, shortest side ≥ 600 dp:
`ignoreOrientationRequest=true`, `mCurrentAppOrientation=UNSPECIFIED`). The
event log does: `logcat -b events | grep wm_set_requested_orientation` showed the
app asking for −1 on every unfold. Reverted in `3cc4e2b`.

## Runtime verification (emulator, local backend)

Medium Phone API 36.1 (Android 16), resized with `wm size` / `wm density`. Debug
builds against `dev_sqlite.py`. The pre-change reference was built from `main`
(`e676cbf`). Every element's dp bounds were compared from `uiautomator` dumps.

| Geometry | dp | Result |
|---|---|---|
| 1080x1920 @480 | 360 × 640 | Home and Explore bounds **identical** to `main`, portrait requested. Re-checked on the final build. |
| 1080x2400 @420 | 411 × 914 | **Identical** to `main`, portrait requested. Re-checked on the final build. |
| 1200x1920 @240 | 800 × 1280 | Unlocked. Nav bar 452 dp centred. Explore 2 columns of 372 dp. Search 560 dp. Home full width (under 840). Highlights centre card 608 × 320. |
| 1600x2560 @240 | 1067 × 1707 | Unlocked. Home column 133–933 dp. Highlights 639 × 320 with neighbours to the edges. Destinations shelf starts at 133 and scrolls to the edge. Explore 3 columns of 331 dp. |
| 2560x1600 @240 | 1707 × 1067 | Unlocked. Home column 453–1253 dp. Explore 4 columns of 405 dp. Nav bar centred. |
| 1920x1200 @240 | 1280 × 800 | Unlocked. 3 columns of 403 dp. Spot sheet content 340–940 dp (Material's 640 cap holds). "Show more" 360–920 dp. |

Fold emulation at a constant 420 dpi (1080x2400 ↔ 2208x1840), one activity record
throughout, event log: cold start folded → 12 (portrait); unfold → −1; fold → 12;
unfold → −1; fold → 12; cold start unfolded → −1.

Regression on the tablet:
- Nav slots tap correctly, and the droplet drag lands on Profile.
- The capped search field opens the keyboard, online and offline.
- The offline banner clears the search field by 52 px (A-08 still fixed).
- The sheet drags fully open.
- "Show more" pages 8 → 16 in rows of three, and a one-card last row keeps its 403 dp width.
- Save spot works from a grid card.
- Home pull-to-refresh works.
- Logcat has no exceptions, overflows or crashes across the session.

Not covered: real Android ≤ 15 tablets and foldables (the emulator's only OS is
Android 16), and iPadOS.
