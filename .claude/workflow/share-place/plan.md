# Share Place — plan

Worktree: `.worktrees/share-place`, branch `feat/share-place`, cut from main e3b9ac4.
Design: [design.md](design.md), approved 2026-11-22.

## Baseline (before any change)

| Component | Command | Result |
|---|---|---|
| backend | `python -m py_compile main.py` + pytest over the ci-backend.yml list (sqlite env, R2/Resend blank) | compile OK; **2 failed, 2299 passed, 20 skipped** (4 min 43 s). Both failures were there before this branch and are local only: `test_r2_client.py::test_config_checksums_only_when_required` and `::test_put_object_is_a_plain_put_with_no_crc_trailer` fail with `TypeError: Got unexpected keyword argument 'request_checksum_calculation'`, because this machine's Python has botocore 1.35.99 while requirements.txt pins 1.43.122 (CI installs the pin). They are not regressions. |
| flutter_app | `flutter analyze --no-fatal-infos` · `flutter test` | green: no issues; 1542 passed |
| website | `npm run lint` · `npm run build` | green (lint clean; build + prerender of 7 pages) |

## Conventions for every task

- `backend/main.py` is CRLF. Edit it with the Edit tool only, and never reformat it.
- Never run `dart format` on an existing file. A new file may be formatted on its own.
- Never use PowerShell Get-Content or Set-Content on source files.
- Backend tests: run from `backend/` with `GOYO_DATABASE_URL=sqlite:///./_x.db GOYO_SEED_SAMPLE=0`, and `GOYO_R2_*` and `GOYO_RESEND_API_KEY` blank.
- `flutter pub get` and `flutter test` touch the generated plugin registrants. Commit them only when a new plugin is the reason for the change, and `git restore` any other churn.
- Every behavioural task is TDD: write the test, run it and see it fail, implement, see it pass, then one commit (`git commit -F`, with the attribution line).

---

## Backend

### Task 1: pure token + page module (`backend/share_page.py`)
- **Files:** new `backend/share_page.py`, new `backend/test_share_page.py`.
- **Change:** a pure module that imports only stdlib (`hmac`, `hashlib`, `base64`, `html`, `json`, `re`):
  - `share_key(share_secret: str, jwt_secret: str) -> bytes`: `share_secret.encode()` when it is non-blank, else `hmac.new(jwt_secret.encode(), b"goyo-share-link-key", sha256).digest()`.
  - `share_token(key: bytes, place_id: int) -> str`: `urlsafe_b64encode(hmac(key, f"goyo-share-place:v1:{place_id}")[:12]).rstrip("=")`, always 16 characters.
  - `TOKEN_RE = re.compile(r"^[A-Za-z0-9_-]{16}$")`.
  - `absolute_media_url(image_url, public_base) -> str | None`: an `https://` URL passes through; `/uploads/<key>` becomes `public_base + "/" + key` when `public_base` is set; anything else is None. Request host headers are never used.
  - `PAGE_CSS` and `PAGE_JS` are constant strings. `CSP` is built from their sha256 hashes at import time: `default-src 'none'; img-src https: data:; style-src 'sha256-…'; script-src 'sha256-…'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'`.
  - `render_place_page(*, name, description, image_url, canonical_url, play_url, app_store_url, app_store_id, android_package, default_image) -> str`. Every value goes through `html.escape(quote=True)`. og:description is cut to 200 characters on a word boundary with "…", and the body text to 300. The page has:
    - og:title, og:description, og:image, og:url, og:site_name and og:type=website;
    - twitter:card=summary_large_image;
    - canonical, and `<meta name="apple-itunes-app" content="app-id=…">`;
    - a `<main data-intent=… data-ios=…>` card holding the photo, name, text, an "Open in GoYo" link (the canonical URL), and the two badges (`https://goyonders.com/badges/app-store.svg`, `…/google-play.png`).
  - `render_missing_page(...)`: the same frame with "This spot isn't on GoYo any more", no place data and no place image.
  - `PAGE_JS` reads `data-` attributes only. On Android it does `location.replace(intent)`; on iOS (`/iPhone|iPad|iPod/`, or a touch Mac) it does `setTimeout(() => location.replace(appStore), 1500)`. It skips both when `URLSearchParams(location.search).has("stay")`.
  - `assetlinks_json(spec: str) -> list`: the spec is `pkg=FP[|FP];pkg2=FP`. Each fingerprint is uppercased, and must match `^([0-9A-F]{2}:){31}[0-9A-F]{2}$`. A bad entry is skipped, so a typo can never serve a broken file. Blank gives `[]`.
  - `aasa_json(team_id: str, bundle_id: str) -> dict | None`: None when the team id is blank or isn't 10 `[A-Z0-9]` characters.
- **Verify:** `python -m pytest test_share_page.py -q` fails first (no module), then passes. The tests pin:
  - the token is 16 characters, stable, different per id and per key, and matches TOKEN_RE;
  - the jwt-derived key differs from the raw jwt secret;
  - a name like `<script>"x` comes out escaped everywhere, with no raw `<script>"x` in the output;
  - the description cut is ≤200 + "…";
  - the CSP hashes equal sha256(PAGE_CSS / PAGE_JS) and the page contains exactly those strings;
  - each media rule (https passes, `/uploads/k` with a base, without a base gives None, `http://` and `javascript:` give None);
  - assetlinks keeps a good entry, drops a bad one, and two fingerprints make one statement with both;
  - aasa gives None for blank/bad input, and `appIDs` = `TEAM.com.goyonders.goyo` with components `[{"/": "/p/*"}]`.
- **Done when:** the new test file is green and `py_compile share_page.py` passes.

### Task 2: config + token map in main.py
- **Files:** `backend/main.py`, next to the places cache (~line 7984, after `_approved_places_body`).
- **Change:**
  - `import share_page` at the top, with the other local modules.
  - Config:
    - `SHARE_BASE_URL = os.getenv("GOYO_SHARE_BASE_URL", "https://goyonders.com").strip().rstrip("/")`;
    - `_SHARE_KEY = share_page.share_key(os.getenv("GOYO_SHARE_LINK_SECRET", ""), JWT_SECRET_KEY)`, defined after JWT_SECRET_KEY exists (line 3018), i.e. placed with the cache code;
    - `ANDROID_APP_LINKS = os.getenv("GOYO_ANDROID_APP_LINKS", "")`;
    - `IOS_TEAM_ID = os.getenv("GOYO_IOS_TEAM_ID", "").strip()`;
    - the store URL constants, copied from the website's `StoreBadges.jsx`.
  - `_SHARE_INDEX = {"body": None, "map": {}}`. `_shared_place(db, token) -> dict | None` calls `_approved_places_body(db)`. When the returned list `is not` `_SHARE_INDEX["body"]`, it rebuilds `{share_token(key, p["id"]): p}`, then looks the token up. This keeps the cache's 30 s TTL and its invalidation, and costs no query per hit.
  - `share_url_for(place_id) -> str` = `f"{SHARE_BASE_URL}/p/{share_token(_SHARE_KEY, place_id)}"`.
- **Verify:** `python -m py_compile main.py`. Covered by Task 3's tests.
- **Done when:** compiles; no route yet.

### Task 3: `GET /api/app/places/{place_id}/share-link`
- **Files:** `backend/main.py`, next to `get_place_week_hours` (~10404); new `backend/test_share_place.py`. Its setup copies `test_trailheads_api.py`: a scratch DB, then `import main`, `TestClient`, `_wipe`, and `main.create_session_token(email)` for the bearer.
- **Change:** `found = bearer_account(request)`; None → 401 `"Please sign in to share"`.
  - The place must be approved, or 404 `"Not found"`.
  - `PlaceVisit.user_id == found[1]` and `place_id`. With no row it is 403 `"Complete this spot to share it"`. A token with no account id is a 403 too.
  - Otherwise it returns `{"url": share_url_for(place_id)}` with `Cache-Control: private, no-store`.
- **Verify:** red, then green. The tests cover:
  - 401 with no token, and with a garbage one;
  - 404 for a pending place (even one the caller created and visited), a rejected one and an unknown id;
  - 403 for an approved place with no visit, and for a visit by another account;
  - 200 for the visitor, where the URL matches `^https://goyonders\.com/p/[A-Za-z0-9_-]{16}$`, is the same on two calls, and doesn't contain the numeric id as a path segment.
- **Done when:** green.

### Task 4: `GET /api/app/places/shared/{token}`
- **Files:** `backend/main.py` (below Task 3's route), `backend/test_share_place.py`.
- **Change:**
  - A token that fails `TOKEN_RE` → 404.
  - Otherwise `_shared_place(db, token)` gives the place, which returns `{"id": p["id"]}` with `Cache-Control: public, max-age=300`, or a 404 when there is none.
  - No auth.
- **Verify:** the tests cover:
  - the round trip: the token taken from share-link resolves to the same id;
  - a token for a place that is then set to `rejected` → 404 after `_invalidate_places_cache()`;
  - a random valid-shaped token → 404;
  - `../x` and a 17-character token → 404.
- **Done when:** green.

### Task 5: `GET /p/{token}` share page
- **Files:** `backend/main.py`, a new route near `/` (~2495) with `include_in_schema=False`; `backend/test_share_place.py`.
- **Change:**
  - The place is resolved as in Task 4.
  - The image is `absolute_media_url(p["image_url"], R2_PUBLIC_BASE)`, or the default `https://goyonders.com/og/goyo-card.jpg`.
  - It returns `HTMLResponse(render_place_page(...), headers={"Content-Security-Policy": share_page.CSP, "Cache-Control": "public, max-age=300"})`.
  - A miss gives `render_missing_page` with status 404 and `max-age=60`.
  - HEAD works too (`api_route(methods=["GET","HEAD"])`).
- **Verify:** the tests use `User-Agent: facebookexternalhit/1.1` and `WhatsApp/2.23`. They check:
  - status 200, `text/html; charset=utf-8`;
  - og:title is the place name; og:image is `https://media.test/<key>` (monkeypatch `main.R2_PUBLIC_BASE`), and without it the goyo-card fallback;
  - og:url is the canonical link; twitter:card is summary_large_image;
  - the CSP header equals share_page.CSP; X-Frame-Options is DENY;
  - for a pending place: 404 with no name, description or image in the body;
  - for a place named `<img src=x onerror=1>`: escaped;
  - HEAD gives 200.
- **Done when:** green.

### Task 6: `.well-known` routes
- **Files:** `backend/main.py` (next to `/p/`), `backend/test_share_place.py`.
- **Change:**
  - `GET /.well-known/assetlinks.json` → `JSONResponse(share_page.assetlinks_json(ANDROID_APP_LINKS))` with `Cache-Control: public, max-age=3600`.
  - `GET /.well-known/apple-app-site-association` → `JSONResponse(aasa)` with the media type `application/json`, or 404 when it is None.
  - Both `include_in_schema=False`.
  - The values are read at call time through module globals, so tests can monkeypatch them.
- **Verify:** the tests cover:
  - unset → `[]` and 404;
  - set (monkeypatch) → the statement with `delegate_permission/common.handle_all_urls` and the fingerprint, and the AASA `appIDs`;
  - the content-type starts with `application/json`;
  - no redirect.
- **Done when:** green.

### Task 7: CI, env example, deploy notes
- **Files:** `.github/workflows/ci-backend.yml` (line 60: add `test_share_page.py test_share_place.py` before `itinerary/`); `backend/.env.example`; `DEPLOY.md`; `CODEBASE_MAP.md` (one routes row and one file row).
- **Change:**
  - `.env.example` gets the four vars with comments: what each is for, the value format, and that rotating `GOYO_SHARE_LINK_SECRET` breaks every link already sent. The fingerprint and team id values are marked placeholders: `GOYO_ANDROID_APP_LINKS=com.goyonders.goyo=<PLAY_APP_SIGNING_SHA256>|<UPLOAD_KEY_SHA256>` and `GOYO_IOS_TEAM_ID=<APPLE_TEAM_ID>`.
  - DEPLOY.md gets a "Share links" section with these steps:
    - where to read each value (Play Console › Test and release › App integrity › App signing; developer.apple.com › Membership details › Team ID);
    - enable Associated Domains on App ID `com.goyonders.goyo` and regenerate the profile;
    - how to check afterwards (`curl https://goyonders.com/.well-known/assetlinks.json`, the Apple AASA CDN URL `https://app-site-association.cdn-apple.com/a/v1/goyonders.com`, and `adb shell pm verify-app-links --re-verify com.goyonders.goyo`).
  - The Dockerfile needs nothing: `COPY *.py .` already takes `share_page.py` (line 32).
- **Verify:** the full baseline pytest command, now including the two new files, is green.
- **Done when:** green, and there are no real fingerprint or team-id values anywhere in the repo.

## Website

### Task 8: share proxy Worker
- **Files:** new `GoYo website/frontend/worker/index.js` and `worker/index.test.js`; `wrangler.jsonc`; `vitest.config.js` (add `'worker/**/*.test.js'` to `include`).
- **Change:**
  - `export default { async fetch(request) { … } }`.
  - It allows only GET and HEAD (anything else gets a 405 with `Allow: GET, HEAD`), and only the paths `/p/<16 base64url>`, `/.well-known/assetlinks.json` and `/.well-known/apple-app-site-association`. Any other path gets a 404; it can't happen with `run_worker_first`, but this keeps the worker honest.
  - It fetches `https://api.goyonders.com` + path + search with the same method. The only headers forwarded are `user-agent` and `accept`, with no cookie or authorization, and `redirect: 'manual'`.
  - It returns `new Response(upstream.body, upstream)`.
  - In wrangler.jsonc: `"main": "./worker/index.js"`, and `"assets": { "directory": "./dist", "run_worker_first": ["/p/*", "/.well-known/assetlinks.json", "/.well-known/apple-app-site-association"] }`.
- **Verify:** `npx vitest run worker` fails first (no module), then passes. The tests stub `globalThis.fetch` and cover:
  - the URL it forwards;
  - cookie and authorization are stripped;
  - POST → 405;
  - `/p/../admin` → 404 without a fetch;
  - the upstream status, CSP and cache headers pass through.

  Then `npm run lint` and `npm run build` are green, and `npx wrangler deploy --dry-run --outdir %TEMP%/wr` validates the config without deploying (skip it if wrangler isn't installed, and say so).
- **Done when:** green, and no deploy has run.

## App

### Task 9: dependencies
- **Files:** `flutter_app/pubspec.yaml`.
- **Change:** add `share_plus` and `app_links`, at the latest versions that resolve against this SDK, pinned with `^`.
  - Run `flutter pub get`.
  - Read `app_links`' iOS source in the pub cache to confirm it handles `scene(_:continue:)` and `scene(_:willConnectTo:)` under `FlutterSceneDelegate`. Record what it does in this plan. If it doesn't, Task 13 adds the forward.
  - Keep the registrant changes the two new plugins cause, and restore anything else.
- **Verify:** `flutter analyze --no-fatal-infos` is unchanged from the baseline.
- **Done when:** the lockfile resolves, and the scene support finding is written here.
- **Finding (2026-11-22):** this resolved to `share_plus ^13.3.1` and `app_links ^7.0.0`.
  - `AppLinksIosPlugin` (7.0.0) is a `FlutterSceneLifeCycleDelegate` and calls `registrar.addSceneDelegate(instance)`. It handles `scene(_:willConnectTo:)` and `scene(_:continue:)`, so it works with the app's `FlutterSceneDelegate`, and `SceneDelegate.swift` needs no change.
  - Minimums: iOS 13, which is under the app's 15.0; Flutter 3.38.1, under the installed 3.41.6.
  - The lockfile only gains packages. The new registrant lines (macOS app_links + share_plus, Linux gtk from app_links_linux) come from the new plugins, so they are kept.

### Task 10: `lib/services/share_links.dart`
- **Files:** new `flutter_app/lib/services/share_links.dart`, new `flutter_app/test/share_links_test.dart`.
- **Change:**
  - `String? placeTokenFromUri(Uri u)`: the scheme must be `https`, the host `goyonders.com`, and the path segments exactly `['p', token]` with the token matching `^[A-Za-z0-9_-]{16}$`. A query is allowed. Otherwise null.
  - `sealed class ShareLinkResult` with `ShareLinkOk(url)`, `ShareLinkNotVisited`, `ShareLinkUnavailable` and `ShareLinkOffline`.
  - `Future<ShareLinkResult> fetchShareLink(int placeId, {http.Client? client})`: a GET with `AuthService.authHeaders()` and a 10 s timeout. The status mapping:
    - 200 with a `url` that `placeTokenFromUri` accepts → Ok;
    - 403 (and 401) → NotVisited;
    - 404 → Unavailable;
    - anything else, or an exception → Offline.
  - `Future<int?> resolveSharedPlace(String token, {http.Client? client})`, with the same failure split as a small enum result: `found(id)`, `gone`, `offline`.
  - `class ShareLinkRouter`. `start({AppLinks? links, required void Function(String) snack})` calls `getInitialLink()` once and subscribes to `uriLinkStream`. For each URI it takes `placeTokenFromUri`; on null it ignores it; otherwise it resolves the token:
    - found → `ExploreFocus.instance.openPlace(id)` then `AppRouting.openTab.value = NotificationTarget.explore`;
    - gone → snack "That spot isn't available any more";
    - offline → snack "Couldn't open that link. Check your connection.".

    The same URI arriving twice within 2 s (initial link plus stream echo) is handled once.
- **Verify:** red, then green. The tests use `http/testing.dart` `MockClient` and a fake link source (the stream and initial link are injected through a small interface rather than `AppLinks`, so there is no platform channel). They cover:
  - the parser accepts the canonical form and rejects http, `www.`, a wrong host, `/p/`, `/p/x`, a 17-character token, extra segments and `/p/<tok>/`;
  - each status mapping;
  - the router opens the place on a found result and sets the tab;
  - the router snacks on gone and on offline;
  - a duplicate URI is handled once.
- **Done when:** green.

### Task 11: Explore tab target and the shell
- **Files:** `flutter_app/lib/services/app_routing.dart` (the enum at line 4); `flutter_app/lib/main.dart` (`_onOpenTab` ~381-414, and `main()`/`initState` for the router start); `flutter_app/test/app_routing_test.dart`.
- **Change:**
  - `enum NotificationTarget { connect, profile, stay, explore }`.
  - In `_onOpenTab`, handle `explore` BEFORE the `!_isAuthenticated` early return, because guests may open a shared spot. For explore: pop to the first route, then `setState(() { _showSavedSpots = false; _showItinerary = false; _selectedIndex = 1; })`.
  - The existing switch gets a `case NotificationTarget.explore: break;` so it stays exhaustive.
  - Start the router in `_GoYoShellState.initState` after the openTab listener: `ShareLinkRouter.instance.start(snack: …)`, using the app's scaffold messenger key if there is one, otherwise a root `ScaffoldMessenger.maybeOf(context)` after the first frame. The router publishes intents only; Explore's existing `_consumeExploreFocus` opens the sheet once places load, cold start included.
- **Verify:** `flutter test test/app_routing_test.dart` gains a test that `explore` is a value and is never returned by `openFromNotification`. `flutter analyze --no-fatal-infos` stays at the baseline count.
- **Done when:** green. The guest path is covered by device testing (Task 15).

### Task 12: Share button in the spot sheet
- **Skill:** invoke `apple-design:apple-design` first. The control is the existing `SoftButton.secondary` in the completed `SoftNotice.success` row, and no new surface. No bottom sheet; the nav bar is untouched.
- **Files:** `flutter_app/lib/widgets/place_sheet.dart`:
  - two seams on `PlaceSheetDeps` (fields near line 55, constructor params near line 66, initialisers at line 82):
    - `Future<ShareLinkResult> Function(int placeId) shareLink`, defaulting to `fetchShareLink`;
    - `Future<void> Function(String text, Rect? origin) shareText`, defaulting to `SharePlus.instance.share(ShareParams(text:, sharePositionOrigin:))`;
  - `_sharePlace` (lines 278-287) replaced;
  - the button at ~1004 gets `loading: sharing` and `onPressed: sharing ? null : …`, plus a `GlobalKey shareKey` to measure the origin rect;
  - new `flutter_app/test/place_sheet_share_test.dart`.
- **Change:** `_sharePlace` becomes async. It sets the busy flag through setSheetState and awaits `deps.shareLink(place.id)`:
  - Ok → `deps.shareText('I visited ${place.placeName} on GoYo 🏆 ${url}', rect)`;
  - NotVisited → snack "Your visit is still syncing. Try again once you're online.";
  - Unavailable → snack "This spot can't be shared right now.";
  - Offline → snack "You're offline. Try sharing again once you're connected.".

  Then it clears the busy flag if the sheet is still mounted. The Clipboard import is removed if nothing else uses it.
- **Verify:** red, then green. The tests pump the sheet as `place_sheet_trailheads_test.dart` does. They check:
  - a completed spot shows Share, and an uncompleted one shows no Share;
  - a tap calls `shareLink` once and `shareText` with the exact text;
  - a double tap while it is pending calls `shareLink` once;
  - each failure gives its snack, and `shareText` is not called.

  Then the full `flutter test` is green.
- **Done when:** green.

### Task 13: platform wiring
- **Files:** `flutter_app/android/app/src/main/AndroidManifest.xml` (inside `.MainActivity`, after the NormalTheme meta-data at line 60-63); `flutter_app/ios/Runner/Runner.entitlements`; `flutter_app/ios/Runner/Info.plist`; and `ios/Runner/SceneDelegate.swift` only if Task 9 found it necessary.
- **Change:**
  - **Android:**
    ```xml
    <meta-data android:name="flutter_deeplinking_enabled" android:value="false" />
    <intent-filter android:autoVerify="true">
        <action android:name="android.intent.action.VIEW" />
        <category android:name="android.intent.category.DEFAULT" />
        <category android:name="android.intent.category.BROWSABLE" />
        <data android:scheme="https" android:host="goyonders.com" android:pathPrefix="/p/" />
    </intent-filter>
    ```
  - **Entitlements:** add `com.apple.developer.associated-domains` → `<array><string>applinks:goyonders.com</string></array>`.
  - **Info.plist:** `<key>FlutterDeepLinkingEnabled</key><false/>`.
  - Codemagic signs with an App Store profile that the owner uploaded by hand under Code signing identities (`codemagic.yaml` lines 11-12, 30-39, `xcode-project use-profiles`), so it is not fetched automatically. The owner's steps, which go into DEPLOY.md and the PR:
    1. Enable Associated Domains on App ID `com.goyonders.goyo`.
    2. Regenerate the App Store profile.
    3. Re-upload it to Codemagic before the next iOS build. Otherwise signing fails on the new entitlement.
- **Verify:** `flutter build apk --debug` succeeds. `aapt2 dump xmltree` or `apkanalyzer manifest print` shows the filter. The `plutil` equivalent: the files parse with `python -c "import plistlib;plistlib.load(open(...,'rb'))"`.
- **Done when:** the debug APK builds and both plists parse.

## Test

### Task 14: OG checks against the local backend
- **Change:** none (verification). Start the backend through `preview_start` / the launch.json pattern on a scratch SQLite database. Never `python main.py`. Seed one approved place via the test helpers, and curl `/p/<token>` with `User-Agent: WhatsApp/2.23.20.0` and `facebookexternalhit/1.1`. Then load the page in the built-in browser and check:
  - no CSP violations in the console;
  - `?stay=1` stays put, and a desktop UA stays put.
- **Done when:** the outputs are recorded in review.md.

### Task 15: Android device test (OnePlus, `.nearbydev`)
- **Change:** none (verification). Ask the owner for a yes before installing anything. Build the debug `.nearbydev` APK (the recipe in memory: a temporary `applicationIdSuffix`, reverted before commit), install it beside the Play app, and point it at the local backend or production as the recipe allows.
  - `adb shell am start -a android.intent.action.VIEW -d "https://goyonders.com/p/<token>" com.goyonders.goyo.nearbydev`, on a cold start, then warm, signed out and signed in. The spot sheet must open.
  - `adb shell pm get-app-links com.goyonders.goyo.nearbydev` and `pm verify-app-links --re-verify`: record the unverified state honestly (the site isn't deployed yet).
  - The share flow: tap Share on a completed spot → the system share sheet shows the exact text.
- **Done when:** results and screenshots are in review.md. Nothing is uninstalled.

### Task 16: iOS checks (no Mac)
- **Change:** none (verification). Confirm that the entitlement is in the file Codemagic signs with. Confirm the backend AASA route serves JSON with no redirect (from the Task 6 tests plus a curl). Write the owner's iPhone checklist into review.md and the PR body: a cold start from the Notes app, a Safari banner fallback, the share sheet on iPad with the origin set.
- **Done when:** the checklist is written.

## Finish

### Task 17: `/code-review high` → review.md, fix critical and major findings.
### Task 18: Phase 7. Re-run all three baselines, push `feat/share-place`, open ONE PR against main. No merge, no deploy. Then `ccd_pr` get_status/bind_pr, the owner's checklist in the PR body, and the memory note.
