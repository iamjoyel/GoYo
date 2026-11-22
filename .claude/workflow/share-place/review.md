# Share Place: review and verification

Branch `feat/share-place`, cut from main e3b9ac4. Review: `/code-review high`, 2026-11-22.

## Code review findings

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Major | `explore_page.dart` `_consumeExploreFocus`: a spot missing from the cached places list was dropped silently, so a link to a newly approved spot opened Explore with no card. | **Fixed** (4665173). It now asks once for a fresh list (`_fetchPlaces(force: true)`) before dropping the request. |
| 2 | Major | `worker/index.js`: a cut-off `/p/` link got a bare text 404 instead of the branded GoYo page the owner asked for. | **Fixed** (155c946). Every single-segment `/p/` path is forwarded, and the backend renders the generic page. |
| 3 | Major | `og:image` used the original upload. Originals measured **293 KB and 409 KB** in production, around the size where WhatsApp stops showing a preview image. | **Fixed** (5378fe7). It now uses the `_md.webp` variant (800 px, measured at 77–119 KB). Absolute stock URLs are left as they are. |
| 4 | Minor | A 401 from share-link said "your visit is still syncing". | **Fixed** (4665173). It now shows "Sign in again to share this spot." |
| 5 | Minor | Errors from the share sheet were not caught. | **Fixed** (4665173). It now shows "Couldn't open sharing. Try again." |
| 6 | Minor | `ShareLinkRouter.stop()`/`start()` race. | **Fixed** (4665173). `_sub` is cleared before the await, and there's a regression test that was proven red against the old order. |
| 7 | Major (found on the device) | The launch link was handed over twice: once by `getInitialLink()` and once by `uriLinkStream`, which already includes it (app_links README). On a slow cold start the two arrived seconds apart, past the 2 s de-duplication. | **Fixed** (a241f04). The router uses the stream only. |

There are no Critical findings.

## Verification

### Backend
- **Tests:** `test_share_page.py` (18) and `test_share_place.py` (19) are registered in `ci-backend.yml`. The full CI list gives 2336 passed and 2 failed. Both failures are `test_r2_client.py`, which fail locally only (botocore 1.35.99 here, against the 1.43.122 pin) and were there before this branch.
- **Local server (dev_sqlite, through preview_start):**
  - `curl -A "WhatsApp/2.23.20.0"` and `-A "facebookexternalhit/1.1"` on `/p/<token>` both return 200 `text/html; charset=utf-8`, with the expected og:title, og:description (cut to about 200 characters), og:image, og:url = canonical, and twitter:card = summary_large_image.
  - Headers: the CSP header, `Cache-Control: public, max-age=300`, `X-Frame-Options: DENY` and `nosniff`.
  - An unknown token gets a 404 page with no place data, `max-age=60`, and noindex.
  - HEAD returns 200.
  - `/api/app/places/shared/<token>` returns `{"id":1}`.
  - `assetlinks.json` serves `[]` and the AASA file is a 404 while unset.
  - Minting with the visitor's session returns the link; with no session it is a 401.
- **Browser (built-in pane):**
  - No console or CSP errors in light or dark, at desktop size or 390 px wide.
  - On an Android user agent the script sets the Open button to `intent://goyonders.com/p/<token>#Intent;scheme=https;package=com.goyonders.goyo;S.browser_fallback_url=<Play>;end`.
  - `?stay=1` and desktop stay on the page.

### Website
- Vitest: 131 passed (the Worker has 6). Lint is clean, and the build and prerender of all 7 pages pass.
- `wrangler deploy --dry-run` was **not run**, because wrangler isn't installed locally. Workers Builds validates the config on the next deploy.

### Flutter
- `flutter analyze --no-fatal-infos` finds no issues. `flutter test`: 1559 passed before the review fixes. The full run is repeated in phase 7.
- Debug APK manifest (aapt2): `flutter_deeplinking_enabled=false`, and an intent filter with `autoVerify=true`, https, host goyonders.com and pathPrefix `/p/`.
- iOS: both plists parse, and Debug, Release and Profile all sign with `Runner/Runner.entitlements`.

### OnePlus Nord (Android 12), side-by-side `.nearbydev` build against the local backend
The Play app was not touched, and nothing was uninstalled.

| Test | Result |
|---|---|
| Cold start, signed out: `am start -d https://goyonders.com/p/<token>` | Explore opens with the spot's card |
| Warm (app in the background on Home) | Switches to Explore and opens the card (HOT launch) |
| Unknown token | Snack: "That spot isn't available any more" |
| Cold start, signed in (session seeded through the legacy-prefs migration) | The card opens as Completed, with Share |
| Tap Share | The system chooser opens with "I visited Edinburgh Castle on GoYo 🏆 https://goyonders.com/p/cj7wsnc_0W67m86l". Nothing was sent. |
| Link to a spot newer than the cached list (signed out) | The card opens. The log shows a single `/api/app/places` fetch, so this run can't tell whether the new forced refetch or the normal refresh supplied the list. |
| After fix 7 (a241f04): cold start, then warm | Each launch resolves the token **once** (one `/api/app/places/shared/` hit in the server log per launch). The card opens both times. |
| `pm get-app-links` | `goyonders.com: 1024`, i.e. not verified. This is expected: goyonders.com doesn't serve assetlinks yet. |

Seen during testing: a link opened while the app is releasing a dead session ends on Home, because the session-ended reset runs after the link. The link code isn't involved, and it was left as it is.

### Signing values, measured (for the owner to confirm, not committed)
- **Play app signing key** (the Play-installed base.apk, issuer Google): `3E:8A:2C:9A:71:9C:03:C7:FA:9A:A2:D4:D1:B9:2A:8F:5D:45:AA:97:A3:78:69:9B:6E:53:16:B4:EB:A5:6D:B3`
- **Upload key** (`release-symbols/1.0.2+50/app-release-1.0.2+50.aab`, CN=GoYo): `7D:12:CE:9F:95:A1:52:9A:55:A4:51:F5:DA:E1:49:BC:83:C4:B1:D2:4A:74:6A:00:F7:B1:D4:76:1E:93:29:E5`
- **This machine's debug key** (for listing `.nearbydev` temporarily): `AB:01:06:6B:28:D6:27:16:70:BA:3A:76:0D:8F:90:2D:6D:AC:A3:4A:54:65:3C:AE:E1:78:C5:3A:DA:15:6C:EA`
- **Apple Team ID:** not measured. It's the owner's to read from developer.apple.com.

### iOS (no Mac here): the owner's iPhone checklist, after the Apple-side steps in DEPLOY.md
1. `curl -s https://goyonders.com/.well-known/apple-app-site-association` returns JSON with `TEAMID.com.goyonders.goyo` and no redirect.
2. Paste a share link into Notes and tap it with GoYo installed. GoYo opens on that spot. Repeat with GoYo force-quit, for a cold start.
3. With GoYo deleted, the link opens Safari with the page and the Smart App Banner, then moves to the App Store after about 1.5 s.
4. On iPad, Share on a completed spot opens the share popover anchored to the Share button.
5. Long-press a link and choose "Open in GoYo". If iOS remembers "Open in Safari", long-press and choose GoYo again to reset it.
