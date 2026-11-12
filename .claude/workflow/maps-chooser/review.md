# Choose a maps app for Navigate: review

`/code-review high` on `feat/maps-chooser` against `feat/trailheads`, 2026-11-11. Seven findings: no Critical, four
fixed, three skipped.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Major | The module-wide double-press guard was held until a hand-off finished, and discovery and launch had no timeout, so one hung platform call would leave every Navigate dead for the session | Fixed. Discovery is bounded at 3 s and falls back to the browser link; a launch is bounded at 10 s and counts as failed; a test proves the guard is released |
| 2 | Minor | The Dart list of Android apps and the manifest `<queries>` were kept in sync by hand | Fixed. A test reads AndroidManifest.xml and Info.plist and fails for any app the chooser asks about but doesn't declare |
| 3 | Minor | The no-app fallback said "Opening Google Maps…" while opening a browser | Fixed. It now says "Opening Maps…" |
| 4 | Minor | The icon hairline used bare colours instead of a theme token | Fixed. It uses `GoYo.lineStrong` |
| 5 | Minor | No busy state while discovery runs | Skipped. Discovery takes milliseconds, and the 3 s bound now caps the worst case |
| 6 | Nit | Saved keeps anchor keys for places that were unsaved | Skipped. Tiny, and harmless |
| 7 | Minor | The popover anchor and the iOS path are only tested with fakes | Skipped. There is no iPhone here; the anchoring is the shared `ActionPopover`'s own |

## Checked on the OnePlus (2026-11-11)

The `.nearbydev` debug build ran against a local backend. The phone has only Google Maps from the list, so
the single-app path was the one checked:
- Round Navigate opened Google Maps directions straight away, from "Your location" to the spot.
- Navigate to Trailhead opened directions to the trailhead (55.9516, -3.1717).
- The package source confirms that Google receives `destination=lat,lon` only, with no name, so the
  route goes to the exact coordinates.

The "Choose Application" list itself (two or more apps) is covered by widget tests only. No second maps
app was installed on the owner's phone.

## Verification

- `flutter analyze --no-fatal-infos`: no issues.
- `flutter test`: 1504 passed (feat/trailheads had 1483).
