# Tablet layout phase B (QA A-14 / A-15, remaining screens) — design

Follows phase A (`.claude/workflow/tablet-responsive/`, merged `927d64e`). Phase A
unlocked rotation on tablets, so **this phase ships in the same release**: Android ≤ 15
tablets now reach every screen below in landscape.

## Problem

Measured 2026-09-17 on the emulator at 1067 × 1707 dp and 1707 × 1067 dp, on the
merged build:

| Screen | What a tablet gets |
|---|---|
| Itinerary tab (`saved_page.dart`) | Phone layout stretched: planner cards 507 / 827 dp, stop cards **993 dp** (portrait) and **1633 dp** (landscape), each stop's time ~900 dp from its name |
| Trip wizard and Edit trip (`itinerary_wizard.dart`) | Every field, option row and the Next / Regenerate button **1027–1667 dp** wide |
| Route map (`itinerary_map_page.dart`) | Map full-bleed (right). Its bottom summary panel spans the screen: four stats ~480 dp apart and a **1643 dp** "Open route in Google Maps" button |
| Sign-in (`login_page.dart`, Profile tab for a guest) | Sign-in panel and "Continue with Google" **1019 dp** wide |

Already fine, verify only: Connect's guest screen (centred), the Quick build /
Saved / History sheets (Material's 640 dp cap), the date range picker (Material),
the saved-spots grid (`SliverGridDelegateWithMaxCrossAxisExtent` already adapts).

## Approach

The phase A pattern, applied per screen:

1. **Token.** `GoYoLayout.formMaxWidth = 640`: a form, the sign-in panel or a floating
   summary, **the width Material already gives the app's bottom sheets on a tablet**,
   so the wizard, the sign-in panel and the Quick build sheet line up. As with Home's
   column, the width includes the side gutters. `sideGutter` / `sideGutterOf` gain an
   optional `maxWidth` (default `contentMaxWidth`) and `edge` (default
   `GoYoSpace.xl`): `edge + (width − min(width, maxWidth)) / 2`, so every screen uses
   one formula and a phone always gets exactly its current edge.
2. **Itinerary tab** — Home's 840 dp column, held by **side padding** at each of
   the page's own 20 dp paddings (header, planner, trip summary, day tabs, timeline
   badges and stop cards). Not a boxed column: the day tabs are a `Clip.none`
   scroller that should keep scrolling to the screen's edge. The sheets opened from
   this page keep their 20 dp (they are already capped).
3. **Wizard and Edit trip** — the same padding, at `formMaxWidth`: header, each
   step's list and the footer button. The step `PageView` stays full width, so a
   step still slides across the whole screen while its content sits in the column.
4. **Route map** — the bottom summary panel is positioned with the same formula at
   `formMaxWidth` and edge 16; the map and the day chips are unchanged.
5. **Sign-in** — the panel is a bottom sheet drawn by the page (a `Container` in a
   centre-aligned `Column`); it gains `constraints: maxWidth formMaxWidth`, so on a
   tablet it is a centred 640 dp sheet like the app's real ones.

Rejected: a two-pane itinerary (timeline beside the map) — a new design, not a fix,
and not asked for; boxing each page in a `ConstrainedBox` — clips or spills the
`Clip.none` scrollers (phase A's review finding).

## Scope

In: itinerary tab, wizard, Edit trip, route map panel, sign-in panel; their tests;
runtime verification at 360, 411, 800, 1067 and 1707 dp.
Out: Connect's signed-in screens (see Risks), the itinerary two-pane idea, phones
(must stay pixel-identical), the nav bar.

## Touched surfaces

flutter_app only: `lib/app_theme.dart`, `lib/saved_page.dart`,
`lib/itinerary_wizard.dart`, `lib/itinerary_map_page.dart`, `lib/login_page.dart`,
`test/layout_tokens_test.dart`.

## Data & API changes

None.

## Risks & unknowns

- **Connect signed in** (discover cards, matches, chat) cannot be reached as a guest,
  and signing in is not something I can do on the user's behalf. Either it stays out
  of this phase, or it is changed without runtime proof — the user decides.
- `saved_page.dart` has ~15 page-level 20 dp paddings and several sheet-level ones
  that look the same; converting a sheet's by mistake would squeeze it on a tablet.
  Each site is mapped to its method in the plan, and bounds are measured inside the
  sheets afterwards.
- The timeline's rail, dots and drag proxy are positioned inside the stop rows; they
  must move with the gutter. Verified by bounds and a drag-reorder on a tablet.
- Phones must not change: every formula returns its current edge below its cap
  (tests), and 360 / 411 dp bounds are diffed against `main`.
