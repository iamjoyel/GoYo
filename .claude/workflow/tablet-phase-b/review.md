# Tablet layout phase B — review

Branch `feat/tablet-phase-b` over `7596b17`, reviewed 2026-09-17:
- a stage-A reviewer after task 5;
- my stage-B review of the screenshots;
- a whole-branch `/code-review` at level **xhigh**.

Final suites: Flutter **535 passed** (baseline 532), `flutter analyze` clean.
Backend untouched.

## Stage A (reviewer subagent) — PASS

The reviewer traced every `_gutter` / `_formGutter` caller. None is reachable from a
sheet, a dialog, a popover or another page. Every formula returns exactly the old 20
or 16 dp below its cap.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Minor | On a tablet the capped sign-in panel's square bottom edge stops above the narrower nav bar, a slab cut off. | **Confirmed by screenshot, fixed** `6b4644d`. When the screen is wider than the panel it rounds all four corners and sits 16 dp above the bar. Phones keep the sheet. |
| 2 | Minor | No test pins phone invariance for the generalised formula. | **Fixed** `6b4644d` (sweep over 0–480 dp for both edges) |
| 3 | Nit | The gutter uses the full width while content sits in SafeArea. | Accepted, as for Home in phase A: the column is centred in the safe area. |
| 4 | Nit | The narrower route panel no longer covers the map attribution. | Confirmed: an improvement (1707 dp screenshot). |

## Whole-branch `/code-review` (xhigh)

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Minor | The wizard's app bar (title, "1/9") spans the screen while the form is centred. | **Skipped.** A Material top app bar spans the window on tablets. Aligning it would take a custom bar, which is a design change. |
| 2 | Minor | 16 scattered `_gutter` sites: a future literal 20 on the itinerary page would drift silently. | **Skipped.** A structural guard means refactoring a 3,700-line file. The trap is documented in `GoYoLayout`, the getter's doc and the UI memory. Follow-up. |
| 3 | Minor | No automated test that the Saved / History / Quick build sheets keep 20 dp. | **Skipped.** They can't be pumped without the page's data. Runtime-verified instead (below). Follow-up. |
| 4 | — | `_gutter` re-reads MediaQuery at each site. | **Not a cost.** It is an O(1) inherited-model lookup. |
| 5 | Nit | `panelFloats` ignored SafeArea side insets. | **Fixed** `a00d894` |

No critical or major findings.

## Runtime verification (emulator, local backend)

Setup:
- **Emulator:** Medium Phone API 36.1 (Android 16), resized with `wm size` / `wm density`.
- **Builds:** debug builds against `dev_sqlite.py`.
- **Trip:** Quick build, Edinburgh, 18–20 Sep, location permission denied: 9 spots, 3 days.
- **References:** taken from `main` (`7596b17`) before any change.

**Phones — dp bounds diffed against `main`, all identical:**

| Screen | 360 × 640 | 411 × 914 |
|---|---|---|
| Itinerary tab with the trip (incl. timeline) | identical | identical |
| Route map | identical | identical |
| Edit trip | identical | identical |
| Wizard step 1 | identical | identical |
| Sign-in (re-checked on the final build) | identical | identical |

**Tablets:**

| Geometry | Itinerary | Wizard / Edit trip | Route panel | Sign-in |
|---|---|---|---|---|
| 800 × 1280 | full width (under 840) | 600 dp, centred | 576 dp button, centred | 592 dp, floating card |
| 1067 × 1707 | column 133–933, stop cards 766 dp | 600 dp, x 233–833 | centred at 533 | 592 dp, centred |
| 1707 × 1067 | column 453–1253 | 600 dp, x 553–1153 | centred at 853, attribution visible | floating rounded card |
| 1280 × 800 | column 240–1040 | 600 dp, x 340–940 | centred | 592 dp, centred |

Regression on the 1067 dp tablet:
- **Day tabs:** switching to Day 2 shows Arthur's Seat.
- **Mark day complete:** marks and undoes.
- **Drag-reorder:** the stop moved and the trip rebuilt with new times.
- **Swipe-remove:** Calton Hill removed, the trip rebuilt with 2 stops.
- **Wizard:** all 9 steps keep their content in x 233–833, and Back returns to the trip.
- **Edit trip:** "4. Who" opens in the column, and Back works.
- **Sheets:** Saved and History are unchanged inside their 640 dp sheets (History rows 600 dp at x 233–833).
- **Logcat:** no exceptions, overflows or crashes.

**Not tested:**
- Connect's signed-in screens. Decided by the user: they need an account.
- Real Android ≤ 15 tablets and foldables, and iPadOS.
