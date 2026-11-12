# Choose a maps app for Navigate: plan

The branch is `feat/maps-chooser` in `.worktrees/maps-chooser`, cut from `feat/trailheads` (ae1bb2b). It
is a Flutter-only change.

1. **Dependency and declarations**
   - Run `flutter pub add map_launcher:7.0.0` (exact pin).
   - Add the Android `<queries>` `<package>` entries and the iOS `comgooglemaps` scheme.
   - Verify: `flutter analyze` is clean.
2. **PopoverAction.leading** (`widgets/action_popover.dart`): an optional widget that replaces the
   glyph, with a test that a row shows it and that the existing rows are unchanged.
3. **map_chooser.dart** (TDD with fake discovery and launch):
   - none installed → Google HTTPS fallback;
   - one installed → launches it with no popover;
   - two installed → popover with the names, and a tap launches the chosen app;
   - the backdrop cancels with no launch;
   - on iOS only Apple and Google are offered;
   - not-installed web-link entries are dropped;
   - a launch exception → `failed`.
4. **Callers:**
   - `place_sheet.dart`: `_navigateToPoint` asks first and pops the sheet only after a choice. This
     covers the round Navigate, the completed-spot Navigate and Navigate to Trailhead.
   - `saved_page.dart` and `trailhead_map_page.dart` (`openMaps` seam → chooser).
   - The snack names the app.
   - Update the tests that expected "Opening Google Maps…".
5. **Verify:**
   - `flutter analyze`, full `flutter test` and `design_tokens_test`.
   - Then the OnePlus `.nearbydev` build: list, single-app path, cancel, and coordinates in the
     chosen app.
6. **Review:** `/code-review high`, fix, push, and open a PR against `feat/trailheads`. Do not merge.
