# Share Place — design

## Problem

A traveller who has completed a spot can't share it in any useful way. The spot
card's Share button copies a Google Maps search link to the clipboard. The friend
gets no GoYo photo, no name in the chat preview, and no route into the app. The
owner wants sharing to work like any modern travel app:
- the native share menu;
- a GoYo link that previews with the spot's photo and name;
- a link that opens that spot in GoYo when GoYo is installed, and a store page
  when it isn't.

Only travellers who have visited a spot can share it.

## Owner decisions (2026-11-22)

- **Host:** `https://goyonders.com/p/<token>`.
- **Before completion:** no Share control at all. It stays in the "Spot completed"
  card, where it is today.
- **Text:** `I visited <name> on GoYo 🏆 <link>`.
- **Spots that aren't public** (pending, rejected, deleted or unknown): a generic
  GoYo page with status 404 and store buttons, and no place data.
- **"Make the link secure" instead of using the id in the link:** the link carries
  an opaque token, not the sequential place id. See Approach §1.

## Approach

### 1. The token

The token is derived from the existing place id, so nothing new is stored.

- `token = base64url(HMAC-SHA256(key, "goyo-share-place:v1:" + id)[:12])`. That is
  16 characters and 96 bits, without padding.
- The token is the same every time for a given place, so every share of a spot is
  the same link.
- Nobody can guess or count through tokens without the key, and the place id
  can't be read out of one.
- **The key:** `GOYO_SHARE_LINK_SECRET` when it is set. Otherwise the key is
  derived from `GOYO_JWT_SECRET` (`HMAC(jwt_secret, "goyo-share-link-key")`), so a
  deploy needs no new env var. Rotating either secret breaks every share link
  already sent. The owner should set the dedicated one before links go out, so a
  JWT rotation never touches them.
- **Resolving a token:** the server keeps a `token → place` map. It is built from
  the approved-places cache (`_approved_places_body`) and rebuilt whenever that
  cache is. Only approved places can be resolved, which gives the 404 rule for
  free. The share page costs no extra database query per hit.

Rejected alternatives:
- **A signed id**, e.g. `base64(id ‖ mac)`: the id can still be decoded, and the
  owner asked for it to be hidden.
- **A `share_token` column:** that is a new stored record, and the brief says
  "no duplicate records".
- **AES-encrypting the id:** more machinery for the same result.

### 2. Who can mint a link

`GET /api/app/places/{id}/share-link` uses the Bearer token only.
- It returns `{"url": "https://goyonders.com/p/<token>"}` only when the account
  has a `place_visits` row for an approved place.
- It returns 403 `"Complete this spot to share it"` when there is no such visit,
  401 when the caller isn't signed in, and 404 when the place isn't public.
- The UI already hides Share before completion; this makes the rule real on the
  server too.
- **Gap:** a visit queued offline has no server row yet. The app then says
  "Your visit is still syncing. Try again once you're online."

### 3. The share page

`GET /p/{token}` is served by FastAPI and rendered as HTML on the server.
- **Content:**
  - the photo, name, the first ~300 characters of the description, and an "Open
    in GoYo" button;
  - an App Store and a Google Play badge, using the website's exact URLs
    (`apps.apple.com/app/id6825384223` and the owner's Play share link);
  - a small "Get GoYo" footer.
- **Escaping:** every value goes through `html.escape(quote=True)`.
- **Open Graph and social tags:**
  - `og:title` (the place name), `og:description` (the description, cut to about
    200 characters, or a generic line when there is none), `og:image`, `og:url`
    (the canonical link) and `og:site_name` = GoYo;
  - `twitter:card` = `summary_large_image`;
  - `<link rel="canonical">`.
- **The image:**
  - It is the place's existing `image_url`, through the same rules as
    `ApiConfig.mediaUrl`. A relative `/uploads/<key>` resolves to
    `https://media.goyonders.com/<key>`; an absolute URL passes through.
  - It uses the stored original (re-encoded, at most 1600 px), not `_md`: 800 px
    is under the ~1200 px that large previews want, and the original is
    JPEG/PNG/WebP, which every major preview crawler reads.
  - With no image, the page uses the website's own OG image
    (`goyonders.com/og/...`).
- **Platform routing:** a small inline script, allowed by a CSP hash. The script
  text is constant; per-page values sit in `data-` attributes.
  - **Android:** it sends the browser to
    `intent://goyonders.com/p/<token>#Intent;scheme=https;package=com.goyonders.goyo;S.browser_fallback_url=<Play URL>;end`.
    That opens GoYo when it is installed and Google Play when it isn't. This is
    the standard fallback that needs no detection.
  - **iPhone/iPad:** a Universal Link opens the app before Safari ever loads the
    page, so a loaded page means GoYo isn't installed, or the person chose
    Safari. The page shows the card, then sends them to the App Store after
    1.5 s. The `apple-itunes-app` Smart App Banner meta tag is there as well.
  - **Desktop and others:** no redirect. The card shows both store buttons.
  - `?stay=1` turns off the auto-redirect, for checking the page by hand.
  - Crawlers don't run scripts, so they always read the tags.
- **Headers:**
  - `Content-Security-Policy: default-src 'none'; img-src https: data:; style-src 'sha256-…'; script-src 'sha256-…'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'`.
    `img-src https:` is there because stock image URLs on old rows are absolute
    third-party hosts.
  - `Cache-Control: public, max-age=300` for a found page and `max-age=60` for the
    404.
  - Sanitization still adds `X-Frame-Options: DENY`, `nosniff` and
    `Referrer-Policy: no-referrer`.
- **No redirects by user agent** on the server.

### 4. The `.well-known` files

FastAPI serves both files. The website Worker passes them through on
`goyonders.com`.

- **`/.well-known/assetlinks.json`:**
  - `delegate_permission/common.handle_all_urls` for `com.goyonders.goyo`, with
    SHA-256 fingerprints for Play app signing and for the upload key.
  - It is configured by `GOYO_ANDROID_APP_LINKS`, a list of `package=SHA256[|SHA256…]`
    entries separated by `;`, so a debug package can be listed for a while
    without a code change.
  - Unset, the file serves `[]`. Nothing verifies, so links open in the browser
    on the share page, which is a working fallback.
- **`/.well-known/apple-app-site-association`** (no extension, served as
  `application/json`, no redirect):
  - `{"applinks":{"details":[{"appIDs":["<TEAM>.com.goyonders.goyo"],"components":[{"/":"/p/*"}]}]}}`.
  - It is configured by `GOYO_IOS_TEAM_ID`, and serves 404 while that is unset.
- **Fingerprints are not invented.**
  - I will measure the two Android SHA-256 values from the signed artifacts: the
    Play-installed `base.apk` on the OnePlus via `apksigner --print-certs`, and
    the +50 AAB via `keytool -printcert -jarfile`. Neither touches the keystore.
    The PR states them for the owner to check against Play Console › Test and
    release › App integrity.
  - The Team ID is the owner's to read from developer.apple.com › Membership.
  - Every value ships as a clearly marked placeholder in `.env.example` and
    DEPLOY.md, with these steps.

### 5. The website Worker (goyonders.com)

`goyo-website` gains `main: worker.js`, with
`assets.run_worker_first: ["/p/*", "/.well-known/assetlinks.json", "/.well-known/apple-app-site-association"]`.

- The Worker `fetch`es the same path from `https://api.goyonders.com` and returns
  the response unchanged: status, body and headers, including the page's own CSP
  and cache headers.
- It forwards only GET and HEAD, and no cookies.
- Every other path still goes straight to static assets, exactly as today. The
  `_headers` file covers asset responses only, which is why the page carries its
  own CSP.
- `www.goyonders.com` already serves the site. Links are minted on the apex only,
  and only the apex goes into the intent filter and the entitlement.

### 6. The app

- **`share_plus`** (new dependency).
  - The completed card's Share fetches the link through a new
    `PlaceSheetDeps.shareLink` seam, which defaults to the endpoint and is
    replaced in tests.
  - It then opens the native share sheet with
    `I visited <name> on GoYo 🏆 <url>`, passing `sharePositionOrigin` from the
    button for iPad.
  - It replaces `_sharePlace`'s clipboard and Maps link.
  - While the link loads, the button is busy, so a double tap mints once.
  - Failures get a snack: offline, still syncing (403), or not public (404).
- **`app_links`** (new dependency).
  - `services/share_links.dart`:
    - `placeTokenFromUri(Uri)` accepts only `https://goyonders.com/p/<16 base64url chars>`;
    - `ShareLinkRouter` listens for links (the initial one included);
    - it resolves the token with `GET /api/app/places/shared/{token}` →
      `{"id": n}` (public, no auth);
    - then it calls `ExploreFocus.instance.openPlace(id)` and switches the shell
      to Explore.
  - The shell switch goes through `AppRouting.openTab` with a new
    `NotificationTarget.explore`, so a cold start is handled the same way as a
    push tap.
  - Explore already consumes `pendingPlaceId` once the places have loaded. It
    clears filters, moves the camera and opens the sheet, signed in or out,
    because Explore is guest-visible.
  - When the token can't be resolved: "That spot isn't available any more" for a
    404, and "Couldn't open that link. Check your connection." when offline.
- **Android:**
  - an `<intent-filter android:autoVerify="true">` on `MainActivity`
    (`VIEW`/`DEFAULT`/`BROWSABLE`, `https`, host `goyonders.com`, `pathPrefix /p/`);
  - `flutter_deeplinking_enabled=false` meta-data, so the engine doesn't also push
    a `/p/...` route.
- **iOS:**
  - `com.apple.developer.associated-domains` = `applinks:goyonders.com` in
    `Runner.entitlements`;
  - `FlutterDeepLinkingEnabled=false` in Info.plist.
  - `app_links` must support the app's `FlutterSceneDelegate`. I will check its
    source after `pub get`; if it doesn't, a small forward in `SceneDelegate.swift`
    will do it.

## Scope

**In scope:** everything in Approach above; backend tests in `ci-backend.yml`;
Flutter tests; the website Worker; DEPLOY.md and `.env.example` entries; the
owner's checklist.

**Out of scope:**
- share analytics and counts;
- referral attribution on shared links;
- sharing trips or photos;
- admin UI;
- links for places that aren't approved;
- `www.` links;
- a QR code on the share page;
- localisation.

## Touched surfaces

- **backend:**
  - `main.py`: token helpers, `share-link`, `shared/{token}`, `/p/{token}`,
    `/.well-known/*`;
  - new `share_page.py`, pure, with the HTML template and escaping, no
    FastAPI/SQLAlchemy;
  - `test_share_place.py`;
  - `.github/workflows/ci-backend.yml`, `.env.example`, `DEPLOY.md`;
  - the Dockerfile COPY, if `share_page.py` needs it.
- **flutter_app:**
  - `pubspec.yaml` (`share_plus`, `app_links`);
  - `lib/widgets/place_sheet.dart` (Share, plus the `shareLink` seam);
  - `lib/services/share_links.dart` (new);
  - `lib/services/app_routing.dart` (`explore` target);
  - `lib/main.dart` (start the router, handle the `explore` tab);
  - `android/app/src/main/AndroidManifest.xml`;
  - `ios/Runner/Runner.entitlements`, `ios/Runner/Info.plist`;
  - tests.
- **website:** `GoYo website/frontend/wrangler.jsonc`, a new `worker.js` and its
  test, and the eslint config if it needs it.
- **admin:** none.

## Data & API changes

- No schema change and no new table or column.
- `GET /api/app/places/{id}/share-link` (Bearer) → `200 {"url"}` | 401 | 403 | 404.
- `GET /api/app/places/shared/{token}` (public) → `200 {"id"}` | 404.
- `GET /p/{token}` → `text/html` 200 | 404 (generic).
- `GET /.well-known/assetlinks.json` and `GET /.well-known/apple-app-site-association`.
- New env vars, all optional: `GOYO_SHARE_LINK_SECRET`, `GOYO_SHARE_BASE_URL`
  (default `https://goyonders.com`), `GOYO_ANDROID_APP_LINKS`, `GOYO_IOS_TEAM_ID`.

## Risks & unknowns

- **iOS build break.** The provisioning profile Codemagic uses must include
  Associated Domains, or the build fails at signing. The owner enables the
  capability on App ID `com.goyonders.goyo`, and the profile is regenerated,
  BEFORE the next Codemagic build of this branch.
- **Verification can't be proven before deploy.** App Links verify against the
  live `goyonders.com`. Until the backend and the website are deployed with the
  fingerprints, on-device tests cover routing only: `am start -d` with an explicit
  package, and `pm set-app-links-user-selection`. `pm verify-app-links` will show
  the unverified state, and I'll say so.
  - The side-by-side `.nearbydev` build has its own package and the debug cert.
    It verifies only if `GOYO_ANDROID_APP_LINKS` lists it temporarily, after
    deploy.
- **Instagram and other in-app browsers** may block `intent://`; the store badges
  remain.
- **Changed in review:** `og:image` uses the upload's `_md.webp` variant, not the original. Originals measured 293–409 KB in production, around where WhatsApp stops showing a preview image; the variant is 77–119 KB. See review.md finding 3.
- **WebP originals:** some older crawlers ignore a WebP `og:image`. The current
  major ones (WhatsApp, iMessage, Facebook, X, Telegram, Slack) accept it.
- **Secret rotation** breaks links already sent (see §1).
- **Converting the website to a script Worker** changes its deploy shape. If
  `worker.js` throws, `/p/*` breaks, but the static pages are unaffected thanks to
  `run_worker_first` scoping.
- **iOS is untested here**, with no Mac. The owner's iPhone checklist goes in the
  PR.
