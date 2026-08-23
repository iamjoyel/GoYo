# GoYo App — Codebase Map

> **Purpose:** Single-file orientation guide for any AI model or developer.
> Read this first to find any file, route, model, or feature without searching.
> Root: `O:\GoYo App` · Git repo (`main`, remote `github.com/iamjoyel/GoYo`, **private**)
> · Last verified: **2026-08-21** at commit `57fa3d4`.

GoYo is a travel app: explore places on a map, build multi-day road-trip
itineraries, earn XP/levels/coins by visiting spots, and meet fellow
travellers ("Connect"). Four components, one shared backend.

**Live:** the backend runs in production at `https://api.goyonders.com`; the
phone app is in Google Play **closed testing** at `1.0.0+14`. A fuller prose
reference (infrastructure, external services, every table) is published as an
artifact — this file is the *find-the-code* map.

---

## 1. Components at a glance

| Component | Path | Stack | Dev port | Entry point |
|---|---|---|---|---|
| Backend API | `backend/` | Python 3.13, FastAPI, SQLAlchemy 2, uvicorn | **8000** | `backend/main.py` (**8,504 lines**) + `backend/itinerary/` package |
| Mobile app | `flutter_app/` | Flutter/Dart, 70 files | — (device) | `flutter_app/lib/main.dart` |
| Admin dashboard | `admin_dashboard/` | React 19 + TypeScript + Vite, axios, lucide-react | **5173** | `admin_dashboard/src/main.tsx` |
| Marketing website | `GoYo website/frontend/` | React 19 + Vite + Three.js (@react-three/fiber, drei) | **5174** | `GoYo website/frontend/src/main.jsx` |

App ID `com.goyonders.goyo` on Android (applicationId + namespace), iOS/macOS
(PRODUCT_BUNDLE_IDENTIFIER) and Linux. The Dart package is still named
`flutter_app` in pubspec.yaml — that's the import prefix only
(`package:flutter_app/...`), invisible to the stores.

**How to run**
- Everything on device: `run_with_usb.bat` at root — locates adb, runs
  `adb reverse tcp:8000 tcp:8000`, kills anything on port 8000, then starts
  `backend/venv/Scripts/python.exe main.py` (uvicorn, 0.0.0.0:8000, `reload=True`).
- Backend alone: `cd backend && venv\Scripts\python.exe main.py`
- Admin: `npm run dev --prefix admin_dashboard` (5173)
- Website: `npm run dev` inside `GoYo website/frontend` (5174)
- Release build: **`scripts/build-release.sh`** — always passes `--obfuscate`,
  `--split-debug-info` and the version, so a build cannot silently ship without
  recoverable symbols. Do not call `flutter build` directly.
- Dev-server configs for the Claude Code browser pane: `.claude/launch.json`.

**Cross-component wiring**
- Flutter base URL: `flutter_app/lib/api_config.dart` → **defaults to
  `https://api.goyonders.com`**; override for local work with
  `--dart-define=GOYO_API_BASE=http://127.0.0.1:8000` (+ `adb reverse`).
  Always resolve image paths through `ApiConfig.mediaUrl()` — they are
  mixed-format (relative uploads vs absolute social avatars).
- Admin base URL: `admin_dashboard/src/api.ts` → `VITE_API_ORIGIN` env at build
  time, default `http://localhost:8000`; `imageUrl()` resolves `/uploads/...`.
- Website is standalone (no backend calls); store links are placeholders.

**Where state lives (production)**
- **Supabase Postgres** via the *session pooler* (`GOYO_DATABASE_URL`).
- **Cloudflare R2** for media; `/uploads/<key>` 302-redirects to
  `media.goyonders.com/<key>`, so the API never proxies image bytes.
- Backend container is **stateless** — nothing on the VM needs backup.
- Local dev falls back to SQLite (WAL) + `backend/uploads/` when those env
  vars are unset. `backend/coin_secret.key` and `venv/` are gitignored.

**Deployment:** Oracle Cloud VM (Ubuntu) → Docker Compose → Caddy 2 (auto
HTTPS, sole public entrypoint) in front of uvicorn (2 workers). Image is built
by GitHub Actions for amd64+arm64 and pulled from
`ghcr.io/iamjoyel/goyo-backend:latest`; the VM never builds. Full steps in
`DEPLOY.md`. Go-live checklist in `PRODUCTION_CHECKLIST.md`.

---

## 2. Backend — `backend/main.py` (line-anchored map)

Models and routes live in **one file**; the itinerary planner is a separate
package. **39 tables, 270 columns, 124 HTTP routes + 1 WebSocket.**

| Lines (≈) | Section |
|---|---|
| 1–66 | Imports (incl. `key_service`, `place_signals`, `preferences`, `retention`, `itinerary.plan`) |
| 67–76 | DB engine, `SessionLocal`, `Base` |
| 77–170 | Sanitization & validation helpers: `sanitize_text` 96, `deep_sanitize` 109, validators, `save_upload_image` (magic-byte check, re-encode, 1600 px downscale) |
| 171–287 | **Media storage backend** — R2 config 177–183, `_r2_client` 189, put 252, delete 277 |
| 288–358 | `OwnershipGuardMiddleware` — you must prove the email you claim to act as |
| 359–425 | `SanitizationMiddleware` — sanitizes query/headers/cookies/JSON body; hardening headers on responses |
| **426–860** | **SQLAlchemy models** (see table below) |
| 861–976 | `create_all` + **guarded migrations** (`ALTER TABLE … ADD COLUMN IF NOT EXISTS` for Postgres, PRAGMA-driven for SQLite) |
| 977–1040 | `AccessGuardMiddleware` — admin auth, innermost so CORS wraps its 401s |
| 1041–1060 | `MetricsMiddleware` — in-process live performance counters |
| 1061–1120 | `app = FastAPI`, middleware stack (Access → Ownership → CORS → Sanitization → GZip → Metrics), `/` → `/docs`, `/uploads` mount |
| 1121–1254 | `get_db`, Pydantic schemas, JWT config (`HS256`) + session tokens |
| 1255–1290 | Sign-up tickets (30-min `typ:"signup"` JWT that `decode_session_token` refuses) |
| 1291–1327 | Transactional email (Resend) + email-code admin login |
| 1328–1657 | Social sign-in (Google/Apple) verification and upsert |
| 1658–1728 | `seed_data` |
| 1729–2036 | **Auth routes:** register 1729, login 1777, request-code 1809, verify-code 1860, reset-password 1901, admin login-email 1913, google 1954, apple 1964 |
| 1973–2126 | Sign-up completion: send-code 2038, complete 2053 |
| 2127–2694 | **Admin routes:** upload 2127, coins 2134, stats 2174, analytics 2237, audit 2448, users CRUD 2456–2508, maintenance 2523, deletion-requests 2540, content (highlights/destinations/home) 2559–2673 |
| 2696–3436 | **App/user routes:** home feed 2696, user get/put 2768+, username change 2821, notification prefs 2877, behaviour signals 3015, travel prefs 3115, referrals 3156, support 3195, login/device history 3337 |
| 3433–3498 | Places list cache (30 s in-process + **ETag/304** + pagination) |
| 3499–3677 | Offline road graph for on-device routing |
| 3678–4066 | Geocode + area containment (Nominatim, polygon fetch, point-in-polygon) |
| 4067–4106 | Gamification: visit claiming (GPS radius), XP & levels |
| 4107–4369 | **Coin economy** — HMAC sealing 4107, global vault 4193, referral reward 4301 |
| 4370–4807 | Account deletion lifecycle (soft delete → restore / recycle) |
| 4808–5203 | Scheduled maintenance, visit photos 5078 |
| 5204–5362 | Telemetry ingest 5204, categories 5260 |
| 5266–5623 | Admin categories 5266, admin places CRUD + review 5363–5545 |
| **5624–5917** | **Itinerary HTTP adapter** — `plan_trip` wrapper 5731; history (max 10/user) 5808–5901 |
| **5918–6254** | **Connect models** (13 tables) + moderation constants |
| 6255–6608 | Moderation: language filter 6255, face check 6281, tuning 6368, opaque handles 6503, like limits 6541, profile detail 6570 |
| 6609–7253 | Connect profile CRUD 6609, discovery 6884, search 6988, likes 7040, nearby 7087, full details 7136, report-message 7216 |
| 7254–7502 | Swipe + mutual matching 7254, intros 7379–7477 |
| 7488–7793 | Matches 7503, voice notes 7588, chat 7644–7976 |
| 7794–8056 | **Key custody** — master key 7834, chat keys |
| 8057–8231 | Reports & automated moderation 8057, block/unblock 8085–8128, mesh reports 8187 |
| 8232–8331 | Notifications inbox 8232, app-update notices 8310 |
| 8332–8415 | WebSocket manager + `@app.websocket("/ws/connect/{email}")` 8373 |
| 8416–8504 | `backfill_coin_economy`, startup calls, `uvicorn.run` on 8000 |

**Route prefixes:** `/api/auth/*` · `/api/admin/*` · `/api/app/*` ·
`/api/connect/*` · `/ws/connect/{email}` · `/uploads/{key}`.

### Tables (39)

Defined 426–860 and 5918–6254. Grouped by domain:

- **Identity** `users` `login_codes` `login_events` `deletion_requests`
  `deleted_accounts` `referrals` `audit_logs`
- **Places** `places` `place_hours` `categories` `saved_places` `place_visits`
  `place_ratings` `visit_photos`
- **Itineraries & learning** `generated_itineraries` `itinerary_items`
  `saved_itineraries` `behaviour_events` `user_preference_profiles`
- **Connect** `connect_profiles` `connect_swipes` `connect_matches`
  `connect_intros` `connect_messages` `connect_message_likes`
  `connect_master_keys` `connect_chat_keys` `connect_notifications`
  `connect_blocks` `connect_reports` `connect_image_hashes` `mesh_reports`
- **Coins** `user_coins` `global_vault`
- **Content & ops** `highlights` `destinations` `app_config`
  `support_messages` `telemetry_events`

### `backend/itinerary/` — the planning pipeline (16 modules)

`requirements` → `discovery` → `enrichment` → `filtering` → `scoring` →
`routing` (day clustering + within-day order) → `scheduling` (real timeline) →
`validation` → `repair` → `plan`/`composer`. Supporting: `hours` (weekly
opening hours), `weather` (Open-Meteo + suitability), `osm_venues` (Overpass),
`expansion` (how a day spends leftover time), `types`. Each has a paired
`test_*.py`. The legacy in-`main.py` engine was **deleted**.

### Other backend modules

`key_service.py` (chat-key wrapping) · `place_signals.py` · `preferences.py`
(behaviour → profile fold) · `retention.py` (6 policies) · `production_init.py`
· `seed_admin.py`.

### Auth: you must prove the email you claim to act as

Previously every `/api/app` and `/api/connect` route took the caller's email as
ordinary input, so knowing an address was enough to read someone's data or act
as them. Two layers now:

- `OwnershipGuardMiddleware` (288) rejects any request naming an **actor** it
  cannot tie to a session token — `email`/`user_email`/`viewer`/`swiper_email`/
  `sender_email`/`reporter_email` params and the `{email}` segment of
  owner-scoped paths. It does **not** treat `target_email`, `reported_email` or
  the `{email}` in `/connect/profile/{email}/details` as claims (those name the
  *subject*), and a request claiming nobody passes — guests still browse.
- `require_self(request, email)` is called directly by the ~15 routes whose
  actor arrives in the **body**. Middleware deliberately doesn't parse bodies —
  `SanitizationMiddleware` already consumes and replays that stream.

Client side the token is attached **once**, in `secure_http.dart`'s
`_PinningClient.send()`, scoped to `ApiConfig.baseUrl`'s host so it never leaks
to OSM/Nominatim/OSRM/Google.

### Sign-in / sign-up split

`/api/auth/google` and `/api/auth/apple` do **not** auto-create accounts. They
verify the provider token and return either `status:"ok"` (session + user) or
`status:"signup_required"` with a signup ticket. The app then runs
`POST /api/auth/signup/send-code` and `/complete` (code + name + dob (13+) +
gender). Codes live in `login_codes` with a `purpose` column
("admin" | "signup") keeping the flows isolated.

### Performance layer

GZip (>1 KB) · WAL on SQLite / pooled Postgres · per-user indexes ·
`/api/app/places` served from a 30 s cache with **ETag + 304** and
`?limit=&offset=`, invalidated by `_invalidate_places_cache()` from every place
mutation · `/uploads/*` `immutable, max-age=1y` (UUID filenames) · categories
`max-age=300` · OSRM legs memoised in `_ROUTE_CACHE` (2000-entry FIFO) ·
`WEB_CONCURRENCY=N` workers.

---

## 3. Flutter app — `flutter_app/lib/`

Pages (root of `lib/`), largest first:

| File | Lines | What it is |
|---|---|---|
| `connect_page.dart` | 5760 | Traveller matching: discover/swipe, intros, matches, encrypted chat (largest file) |
| `saved_page.dart` | 3947 | Itinerary tab + saved-places grid: day timeline, drag-reorder, travel badges |
| `explore_page.dart` | 2484 | Map explore (flutter_map, OSM tiles), token-prefix search, category chips, min-rating filter, live GPS puck |
| `itinerary_wizard.dart` | 2231 | 8-question trip builder |
| `home_page.dart` | 1792 | Home feed: highlights, upcoming-trip card, top destinations |
| `personal_info_page.dart` | 1171 | Edit personal data |
| `signup_flow_page.dart` | 964 | 4-step sign-up (name → dob → gender → email code + Terms tick) |
| `itinerary_map_page.dart` | 817 | "Full" view: OSRM polylines, start/end pins, Google Maps hand-off |
| `profile_page.dart` | 816 | Profile hub, XP/level |
| `main.dart` | 703 | Entry, `GoYoApp`, `MainScreen` IndexedStack + `_LiquidGlassNavBar` |
| `nearby_mesh_page.dart` | 638 | BLE mesh peer list |
| `login_page.dart` | 556 | Social sign-in only (Google on Android, +Apple on iOS) + passkey shortcut |
| `login_security_page.dart` | 554 | Device/login history |
| `legal_pages.dart` | 498 | Privacy Policy + Terms |
| `offline_maps_page.dart` | 414 | Area download for offline use |
| `connect_search_page.dart` | 395 | Traveller search |
| `help_page.dart` | 389 | FAQ + support conversation |
| `refer_friend_page.dart` | 356 | Referral codes |
| `travel_preferences_page.dart` | 351 | Pace/interest preferences feeding the planner |
| `app_theme.dart` | 270 | **Design tokens** — `GoYoRadius`, `GoYoMotion`, `GoYoType`, `ThemeController` |
| `account_settings_page.dart` | 261 | Username change, deletion request |
| `nearby_chat_page.dart` | 252 | 1:1 offline mesh chat |
| `blocked_travellers_page.dart` | 212 | Block list |
| `nearby_broadcast_page.dart` | 204 | Mesh broadcast |
| `notification_settings_page.dart` | 202 | Notification toggles |
| `api_config.dart` | — | Backend base URL + `mediaUrl()` |
| `coming_soon_page.dart`, `placeholder_page.dart` | — | Stubs |

`lib/services/` (30 files) — the ones worth knowing:
`secure_http.dart` (**the** HTTP client: SSL pinning, sanitizers, token
attach) · `api_cache.dart` (TTL + stale-while-revalidate) ·
`tile_cache.dart` (map tiles; PNG validation + evicts failed loads so a tile
retries after a network change) · `offline_visit_queue.dart` (store-and-forward
spot completion, local 150 m geofence) · `offline_router.dart` (A* over a
downloaded road graph) · `offline_store.dart` · `connect_crypto.dart` (chat
keys + biometric gate, **1-hour** unlock window) · `connect_service.dart` ·
`server_time.dart` (the single place server timestamps are parsed) ·
`app_icon_service.dart` (theme-matched launcher icon; swap deferred to
`paused`) · `mesh_*.dart` (6 files: service, crypto, frames, routes, blocks,
report queue) · `auth_service.dart` · `auth_config.dart` · `passkey_store.dart`
· `coin_vault.dart` · `telemetry_service.dart` · `travel_prefs.dart` ·
`voice_note_service.dart` · `message_filter.dart` · `proximity_alert_service.dart`.

`lib/models/`: `place_model.dart`, `itinerary_state.dart`.

`lib/widgets/`: `place_sheet.dart` (1087 — **THE** one spot sheet, used by
Explore, route map, itinerary timeline and saved grid; `DraggableScrollableSheet`
with a 4-line "Read more" description) · `message_bubble.dart` (528) ·
`action_popover.dart` (374 — **the shared iOS-style context menu**;
use this, never a new bottom sheet, for action lists) · `biometric_auth_sheet.dart`
· `celebration_overlay.dart` · `slide_to_complete.dart` ·
`mesh_moderation_sheet.dart` · `google_mark.dart` · `user_avatar.dart` ·
`safe_map_camera.dart`.

**Design system.** All UI is built on `app_theme.dart` tokens —
`GoYoRadius` (chip 10 / control 14 / card 20 / sheet 26 / pill 999),
`GoYoMotion` (press 90 / quick 200 / settle 320 / momentum 400) and
`GoYoType` (wordmark / display / title / heading / strong / body / strongSmall /
subtle / caption / label / mono). `test/design_tokens_test.dart` **fails the
build** on a bare radius, duration or `GoogleFonts.` call outside `app_theme.dart`
and `main.dart`. Invoke the `apple-design` skill before any UI work.

`test/` — 31 files, 178 tests.

---

## 4. Admin dashboard — `admin_dashboard/src/`

- `main.tsx` → `App.tsx` (55): login gate (`auth.ts`, localStorage + Bearer)
  then routes `/` Dashboard · `/analytics` · `/users` · `/coins` ·
  `/deletion-requests` · `/content` · `/locations` · `/support` · `/settings`.
- `api.ts` (356) — **all** backend calls + TS interfaces; `imageUrl()` helper;
  axios interceptor attaches the token and auto-logs-out on 401.
- `pages/`: `Locations.tsx` 909 (place CRUD + review approve/reject),
  `ContentManager.tsx` 482, `Users.tsx` 283, `Analytics.tsx` 280 (hand-built
  SVG charts, no charting dependency), `Support.tsx` 266, `Login.tsx` 203
  (emailed 6-digit code + password fallback), `Coins.tsx` 196,
  `Settings.tsx` 185, `Dashboard.tsx` 172 (real-time "Online Now" from WS
  presence, polls `/api/admin/stats` every 15 s), `DeletionRequests.tsx` 130.
- `components/`: Layout, Sidebar, Topbar, Modal, ConfirmDialog, Toast.
- Backend `delete_upload(url)` removes the replaced image on every
  replace/delete — no orphaned uploads.
- Styling in `src/index.css`.

---

## 5. Marketing website — `GoYo website/frontend/src/`

Single-page: `App.jsx` renders Nav → Hero → Showcase → Features → Download →
Footer → ChatBot. 3D via `components/three/` (R3F globe, phone rig) and
`components/phone/*`. Bot: `components/bot/` with rule-based `lib/botBrain.js`.
`components/StoreBadges.jsx` — **store links are placeholders**.
Docs: `GoYo website/project_documentation.md`.

---

## 6. CI/CD

Six path-filtered GitHub Actions workflows in `.github/workflows/`:
`ci-backend` (pytest, 367 tests) · `ci-flutter` (analyze + 178 tests) ·
`ci-admin` (tsc + eslint + build) · `ci-website` (lint + vitest + build) ·
`publish-backend` (multi-arch image → ghcr, on push to main and `v*` tags) ·
`cd` (GitHub Release on `v*` tags).

Runtime dependencies are pinned to an **exact closure including transitives** —
an unpinned `starlette` once floated to a release whose test client wanted a
different HTTP package and broke CI on unchanged code.

---

## 7. Known gotchas / current state

- **`create_all()` never adds a column.** It creates missing *tables* only. A
  model change without a matching guarded `ALTER TABLE` (main.py 861–976)
  deploys cleanly and then fails on the first query. **This has taken
  production down once.** The block must run for Postgres, not only SQLite.
- **The Dockerfile's `*.py` glob does not match directories.** When
  `key_service.py` and later the `itinerary/` package were split out, the image
  shipped without them: container up, every worker dead on import, 502s. Add
  each new package directory to the Dockerfile explicitly.
- **Never run `dart format` on an existing file** — keep diffs to the lines the
  change needs.
- **Connect is recoverable encryption, NOT end-to-end.** The server can unwrap
  the master key and therefore decrypt messages. That is deliberate: chat
  history survives a reinstall, and moderation of reported messages is possible.
  The app must never claim E2E. `GOYO_KEY_WRAP_SECRET` can **never** be rotated
  or lost — every chat key derives from it. Moderation may read plaintext but
  must never log or store it.
- **The free mapping APIs are unmetered.** Nominatim, Overpass and OSRM are
  fair-use public instances and itinerary generation needs all three. Overpass
  has 3 mirrors configured; the other two have none.
- Coin ledger rows are HMAC-sealed — hand-editing `user_coins`/`global_vault`
  invalidates the signature rather than minting currency.
- OAuth is **the only way in**. Google Sign-In needs the running build's SHA-1
  registered on the Android OAuth client. The upload key
  (`9A:0C:A4:BB:…:60:8A`) is registered; **Play re-signs with a different app
  signing key**, so if sign-in fails for testers, add the *app signing*
  certificate SHA-1 from Play Console → Setup → App integrity.
- Signup emails need `GOYO_RESEND_API_KEY`; with no key the code is printed to
  the server console only (dev fallback).
- `uvicorn` runs with `reload=True` locally, but module-level startup code
  (seed/backfill/migrations) only re-runs on file save — restart fully after DB
  surgery. Watch for an orphaned python holding port 8000.
- **SSL pinning ships but is dormant** — no certificate fingerprint is set in
  `secure_http.dart`, so it enforces nothing.
- **BLE mesh has never been tested on real radios** between two physical phones.
- `admin.goyonders.com` is allowed in CORS but **nothing is serving it yet**;
  the marketing site is local-only.
- **The upload keystore and `backend/.env` exist only on Joyel's machine.**
  Neither is backed up. Losing the keystore makes it impossible to ship an
  update to this app, ever.
- `release-symbols/` holds one directory per uploaded build (`1.0.0+N`) with the
  three `.symbols` files needed to decode an obfuscated crash. Builds +1..+13
  are committed; from +14 they are gitignored (155 MB was too much for the
  repo), so they now need archiving off-machine. See `release-symbols/README.md`.
