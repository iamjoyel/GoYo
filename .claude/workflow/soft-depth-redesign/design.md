# Soft Depth redesign — design

The design was brainstormed and approved in plan mode on 2026-09-14; the full document, including the
user's four decisions (foundation + Home/Explore pilot first; keep brand palette, retune surfaces;
extract category illustrations; soft floating surfaces over the map), lives in `plan.md` §Context and
§1-2 so the two cannot drift.

## Problem
GoYo's tokens are consistent but its surfaces and controls are not: no shared button, card, chip or
field widgets, ~11 chip variants, ~6 field styles, 118 bare tap targets with no press feedback, and a
ThemeData with no component themes. The traveller sees many small visual dialects instead of one calm,
tactile product.

## Approach
A selective neumorphic system, "soft depth, clear usability": four depth tiers (inset, flat, raised,
floating) with filled primary actions, explicit state rules, additive tokens that leave the frozen nav
bar and unmigrated screens untouched, shared components in `lib/widgets/soft.dart`, and a deliberately
limited `buildGoYoTheme()`.

Rejected: a neumorphism package (no maintained inset-shadow package for Flutter 3.41; a painter is ~60
lines); changing `bg`/`card` in place (flips dark-mode layering on 141 legacy sites and the nav glass);
dual-shadow neumorphism over the map (invisible against OSM land colour).

## Scope
In: tokens, theme, components, category illustrations, design gallery, Home, Explore, spot sheet.
Out (Phase C, separate gate): itinerary, profile/XP, Connect, auth/settings. Never: the bottom nav bar.

## Touched surfaces
flutter_app only — `lib/app_theme.dart`, `lib/main.dart` (theme call only), `lib/widgets/soft.dart`,
`lib/widgets/category_illustration.dart`, `lib/dev/soft_gallery_page.dart`, `lib/home_page.dart`,
`lib/explore_page.dart`, `lib/widgets/place_sheet.dart`, `assets/categories/`, tests.

## Data & API changes
None. `CategoryModel.iconName` (already sent by `/api/app/categories`) is read for the first time.

## Risks & unknowns
Low-contrast neumorphic edges (mitigated by rings and `lineStrong`), blur cost in lists (inset-lite),
the interim mixed look until Phase C.
