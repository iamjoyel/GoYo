# Tablet responsive layout (QA A-14 / A-15) — design

Source: `QA_REPORT_1.0.0+36.md` A-14, A-15 (tablet widths corrected 2026-09-17).
Decisions from the user, 2026-09-17: real responsive layout, **phased**; nav bar
may be **width-capped only**; **unlock landscape on tablets**; Explore uses a
**grid inside the existing sheet**.

## Problem

On a tablet GoYo is the phone layout stretched. Android 16 ignores the portrait
lock at a shortest side of 600 dp or more, so tablets also get an undesigned
landscape. Measured on the emulator (corrected dp): at 1067 × 1707 dp the Explore
spot cards become ~1030 × 190 dp banners with the photos squashed, the Home carousel
cards run ~755 dp wide, and the nav bar's four slots spread across the whole width
(a ~410 dp "Home" capsule at 1707 dp landscape). At 800 × 1280 dp the single column
still reads acceptably, so the stretching begins between 800 and 1067 dp.

There is **no responsive machinery today**: nothing but `destinationCardWidth` and
the Highlights height reads the screen width.

## Approach

Phase A (this branch) — the screens a Play reviewer opens first: **Home, Explore, the
spot sheet, the nav bar**, and the rotation rule. Phase B (next branch) — itinerary,
wizard, route map, Connect guest invite.

1. **Layout tokens** in `app_theme.dart`, beside the other tokens:
   `GoYoLayout.contentMaxWidth = 840` (Material 3's expanded breakpoint, a
   comfortable reading column), `searchMaxWidth = 560`, `navBarMaxWidth = 480`
   (wider than any phone, so phones never change), `spotCardMinWidth = 320` (the card
   on a 360 dp phone), `tabletShortestSide = 600`, plus pure helpers
   `spotColumns(available)`, `contentWidth`, `sideGutter`, `columnShare` and
   `portraitOnly(shortestSide)`.
2. **Nav bar** — the Scaffold's `bottomNavigationBar` wraps `_LiquidGlassNavBar` in a
   centred `ConstrainedBox(maxWidth: 480)`. Nothing inside it changes. On a phone (< 480 dp)
   the constraint is inert.
3. **Home** — the map backdrop stays full-bleed; `_buildTop`'s content and every
   section below it sit in a centred column capped at 840 dp. The column is **side
   padding** (`sideGutter`: 20 dp on a phone, plus half the width beyond 840), not a
   box, so the three horizontal shelves (categories, Highlights, Top Destinations)
   start in line with the column and scroll out to the screen's edges; Highlights
   keeps its centre card at 76 % of the column and shows more neighbours. *(Built
   first as a boxed column; the stage-A review found the `Clip.none` shelves painting
   into the margins, and clipping at the column would have cut lines mid-screen.)*
   The Highlights and Top
   Destinations sizes follow the column's width rather than the screen's. The hero
   photo, a fixed 180 dp tall, grows with the column (width ÷ 2.5, 180–320 dp) so it
   stops being a strip of sky; every phone up to 480 dp still gets 180.
4. **Explore** — the map, chips and map buttons are unchanged; the search bar is
   capped at 560 dp, aligned to the start edge. In the spot sheet, the visible cards flow into
   `spotColumns(width)` columns (1 on phones, 2 at ~800 dp, 3 at ~1067 dp, 4 in
   wide landscape) using rows of `Expanded` cards, so paging and "Show more" are
   untouched. Card photos keep their 190 dp height, which reads right at 320–450 dp
   wide.
5. **Spot sheet** — already capped at 640 dp by Material 3's default modal
   constraints (the app's `bottomSheetTheme` sets none). Verify only.
6. **Rotation** — `services/orientation_rule.dart` locks portrait only when the
   physical display's shortest side is under 600 dp (the binding's
   `platformDispatcher.displays.firstOrNull`, size ÷ devicePixelRatio; not
   `implicitView.display`, which asserts and would throw before `runApp`); on a tablet
   it requests no restriction. It is a binding observer, so a foldable that folds or
   unfolds is decided again. Android 16
   already ignores the lock on such displays, so this makes Android 15-and-below
   tablets behave the same rather than creating a new landscape. Phones keep the
   lock and the reason for it (the Connect card in a short landscape window).

Rejected: a side rail (the user chose width-cap only); a floating Explore side panel
(the user chose the grid); a new layout framework or package (a handful of tokens and
constraints covers it).

## Scope

In (phase A): nav bar width, Home, Explore search + spot grid, spot sheet
verification, the tablet rotation rule, layout tokens and their tests.
Out (phase B): itinerary timeline, wizard, route map, Connect.
Out entirely: phone layouts (must be pixel-identical), nav bar design.

## Touched surfaces

flutter_app only: `lib/app_theme.dart`, `lib/main.dart` (nav bar, orientation),
`lib/home_page.dart`, `lib/explore_page.dart`, `test/layout_tokens_test.dart`
(new). No backend, no API.

## Risks & unknowns

- **Phones must not change.** Every cap is wider than a phone; verified by comparing
  360 / 411 dp screenshots before and after.
- Wrapping Home's sections in one constrained column re-indents that block; the diff
  will be larger than the change (review with `git diff -w`).
- Short content on a tall tablet still leaves space below Home's last section — a
  scrolling feed, not a defect; not addressed.
- A 3-card last row in the grid is padded with empty cells so cards keep their width.
- The emulator runs Android 16, which ignores the portrait lock on a tablet anyway, so
  the rotation rule is verified by what the app *requests* (`dumpsys activity`
  requested orientation) on phone and tablet geometries, not by watching it rotate.
- Whether Android reports a new display size to Flutter when a foldable folds is not
  verifiable on this emulator beyond `wm size` changes; the re-decision itself is
  covered by widget tests.

## Data & API changes

None.
