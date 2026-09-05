# GoYo App — Codebase Map

> **Purpose:** Single-file orientation guide for any AI model or developer.
> Read this first to find any file, route, model, or feature without searching.
> Root: `O:\GoYo App` · Git repo (`main`, remote `github.com/iamjoyel/GoYo`, **private**)
> · Last verified: **2026-09-05** at commit `9702c65`.

GoYo is a travel app: explore places on a map, build multi-day road-trip
itineraries, earn XP/levels/coins by visiting spots, and meet fellow
travellers ("Connect"). Four components, one shared backend.

**Live:** the backend runs in production at `https://api.goyonders.com`; the
phone app is in Google Play **closed testing** at `1.0.0+24`. A fuller prose
reference (infrastructure, external services, every table) is published as an
artifact — this file is the *find-the-code* map.

---

## 1. Components at a glance

| Component | Path | Stack | Dev port | Entry point |
|---|---|---|---|---|
| Backend API | `backend/` | Python 3.13, FastAPI, SQLAlchemy 2, uvicorn | **8000** | `backend/main.py` (**8,793 lines**) + `backend/itinerary/` + `backend/knowledge/` |
| Mobile app | `flutter_app/` | Flutter/Dart, 72 files in `lib/` | — (device) | `flutter_app/lib/main.dart` |
| Admin dashboard | `admin_dashboard/` | React 19 + TypeScript + Vite, axios, lucide-react | **5173** | `admin_dashboard/src/main.tsx` |
| Marketing website | `GoYo website/frontend/` | React 19 + Vite 8 (MPA) + Three.js (@react-three/fiber, drei) | **5174** | `GoYo website/frontend/src/main.jsx` + 6 more HTML entries |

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

Models and routes live in **one file**; the itinerary planner and the
destination-knowledge layer are separate packages.
**42 tables, 338 columns, 124 HTTP routes + 1 WebSocket.**

| Lines (≈) | Section |
|---|---|
| 1–45 | Imports (incl. `key_service`, `knowledge_pipeline`, `place_signals`, `preferences`, `retention`, `itinerary.plan`) |
| 46–79 | DB engine, `SessionLocal`, `Base` |
| 81–174 | Sanitization & validation helpers: `sanitize_text` 100, `deep_sanitize` 113, validators, `save_upload_image` 210 (magic-byte check, re-encode, 1600 px downscale) |
| 175–291 | **Media storage backend** — R2 config, `_r2_client` 193, put/delete 210–290 |
| 292–362 | `OwnershipGuardMiddleware` — you must prove the email you claim to act as |
| 363–429 | `SanitizationMiddleware` — sanitizes query/headers/cookies/JSON body; hardening headers on responses |
| **430–931** | **SQLAlchemy models** (see table below) |
| 932–1047 | `create_all` 932 + **guarded migrations** (`ALTER TABLE … ADD COLUMN IF NOT EXISTS` for Postgres, PRAGMA-driven for SQLite) |
| 1048–1098 | `AccessGuardMiddleware` — admin auth, innermost so CORS wraps its 401s |
| 1099–1131 | `MetricsMiddleware` — in-process live performance counters |
| 1132–1191 | `app = FastAPI` 1132, middleware stack (Access → Ownership → CORS → Sanitization → GZip → Metrics), `/` → `/docs`, `/uploads` mount |
| 1192–1334 | `get_db` 1192, `require_self` 1237, Pydantic schemas, JWT config (`HS256`) + session tokens 1318 |
| 1335–1370 | Sign-up tickets (30-min `typ:"signup"` JWT that `decode_session_token` refuses) |
| 1371–1407 | Transactional email (Resend) + email-code admin login |
| 1408–1737 | Social sign-in (Google/Apple) verification and upsert |
| 1738–1808 | `seed_data` |
| 1809–2052 | **Auth routes:** register 1809, login 1857, request-code 1889, verify-code 1940, reset-password 1981, admin login-email 1993, google 2034, apple 2044 |
| 2053–2206 | Sign-up completion: send-code 2118, complete 2133 |
| 2207–2775 | **Admin routes:** upload 2207, coins 2214, stats 2254, analytics 2317, audit 2528, users CRUD 2536–2601, maintenance 2603, deletion-requests 2620, content (highlights/destinations/config) 2639–2774 |
| 2776–3512 | **App/user routes:** home feed 2776, user get/put 2848+, username change 2932, notification prefs 2969, behaviour signals + learned profile 3095, travel prefs 3213, referrals 3237, support 3282, login/device history 3417 |
| 3513–3578 | Places list cache (30 s in-process + **ETag/304** + pagination), `/places/in-bounds` 3562 |
| 3579–3757 | Offline road graph for on-device routing |
| 3758–4257 | Geocode + area containment (Nominatim, polygon fetch, point-in-polygon), `/places/search` 4112, ratings 4222 |
| 4258–4297 | Gamification: XP & levels |
| 4298–4560 | **Coin economy** — HMAC sealing 4322, global vault 4384, referral reward 4492 |
| 4561–4998 | Account deletion lifecycle (soft delete → restore / recycle), `purge_personal_data` 4647 |
| 4999–5274 | Scheduled maintenance (voice-note expiry, notification expiry, `recompute_place_signals` 5054), visit claiming 5190 |
| 5275–5455 | Visit photos 5276, saved places 5317, telemetry ingest 5401 |
| 5456–5820 | Categories 5457, admin categories 5488, admin places CRUD + review 5560–5677, place hours 5679–5770 |
| **5821–6206** | **Itinerary HTTP adapter** — OSRM `get_route_info` 5786, `_plan_travel_fn` 5845, `_effective_preferences` 5916, `plan_itinerary` 5936; history (max 10/user) 6097–6206 |
| **6207–6543** | **Connect models** (13 tables) + moderation constants |
| 6544–6897 | Moderation: language filter 6557, face check 6599, tuning 6657, opaque handles 6792, like limits 6830, profile detail 6859 |
| 6898–7542 | Connect profile CRUD 6898, geocode/areas 7085, discovery 7173, search 7277, likes 7329, nearby 7377, full details 7426, report-message 7505 |
| 7543–7776 | Swipe + mutual matching 7552, undo 7648, intros 7677–7776 |
| 7777–8082 | Matches 7792, voice notes 7877, chat 7933–8082 |
| 8083–8345 | **Key custody** — master key 8087, chat keys 8136, moderation read 8195 |
| 8346–8520 | Reports & automated moderation 8346, block/unblock 8374–8439, mesh reports 8476 |
| 8521–8620 | Notifications inbox 8521, app-update notices 8600 |
| 8621–8704 | WebSocket manager 8622 + `@app.websocket("/ws/connect/{email}")` 8662 |
| 8705–8793 | `backfill_coin_economy`, startup calls, `uvicorn.run` on 8000 |

**Route prefixes:** `/api/auth/*` · `/api/admin/*` · `/api/app/*` ·
`/api/connect/*` · `/ws/connect/{email}` · `/uploads/{key}`.

### Tables (42)

Defined 430–931 and 6207–6543. Grouped by domain:

- **Identity** `users` `login_codes` `login_events` `deletion_requests`
  `deleted_accounts` `referrals` `audit_logs`
- **Places** `places` `place_hours` `categories` `saved_places` `place_visits`
  `place_ratings` `visit_photos`
- **Itineraries & learning** `generated_itineraries` `itinerary_items`
  `saved_itineraries` `behaviour_events` `user_preference_profiles`
- **Destination knowledge** `place_external_sources` `place_import_candidates`
  `destination_knowledge`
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
`validation` → `repair`, composed by `plan.py` (1,459 lines — the only module
that wires the stages together). Supporting: `hours` (weekly opening hours),
`weather` (Open-Meteo + suitability), `osm_venues` (Overpass, meal venues only),
`expansion` (how a day spends leftover time), `composer` (the seam where an LLM
may choose day grouping/themes — `DeterministicComposer` is the default *and*
the permanent fallback), `types`. Each has a paired `test_*.py`.
The legacy in-`main.py` engine was **deleted**.

Invariants the whole package holds to, each documented at its own site:
- **No third-party import.** `itinerary/` may not import main.py, FastAPI,
  SQLAlchemy or Pydantic — that is what makes every stage testable without
  booting the app. OSRM, Overpass and area containment arrive as injected
  callables (`travel_fn`, `venue_fn`, `is_inside`).
- **No silent losses.** Every discovered candidate ends the run either as a
  scheduled `spot` leg or named in `Plan.unscheduled` with a reason.
- **Unknown hours read as open, not closed.** Most GoYo places have none.
- **Validation only reports; repair only acts.** A repair rung is kept only if
  it *strictly* reduces the day's hard-violation count.
- **Surplus time is never backfilled with places** — `expansion.py` spends it
  on longer visits, a break, a proper meal, then honest flexible time.
- `PACE_LIMITS` is a documented **copy** of main.py's dict; do not let it drift.

### `backend/knowledge/` — destination knowledge (5 modules)

`collector` (the one entry point, cache + budget) → `wikidata` (one SPARQL
query per bbox, CC0 data) → `matching` (name + distance against GoYo's own
places) → `scoring` (`online_importance`, never called a popularity rating) ·
`types`. `backend/knowledge_pipeline.py` is the **only** place it meets
SQLAlchemy. Runs **in front of Quick Build only**; off with
`GOYO_KNOWLEDGE_ENABLED=0`; every failure degrades to "GoYo's own places".

### Other backend modules

`key_service.py` (chat-key wrapping) · `place_signals.py` (honest derived
place attributes) · `preferences.py` (behaviour → profile fold; **not saving is
neutral, never negative**) · `retention.py` (6 policies) · `knowledge_pipeline.py`
· `production_init.py` · `seed_admin.py`. Tests: 28 files across
`backend/`, `backend/itinerary/` and `backend/knowledge/`.

### Auth: you must prove the email you claim to act as

Previously every `/api/app` and `/api/connect` route took the caller's email as
ordinary input, so knowing an address was enough to read someone's data or act
as them. Two layers now:

- `OwnershipGuardMiddleware` (292) rejects any request naming an **actor** it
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
| `saved_page.dart` | 4085 | Itinerary tab + saved-places grid: day timeline, drag-reorder, travel badges |
| `explore_page.dart` | 2484 | Map explore (flutter_map, OSM tiles), token-prefix search, category chips, min-rating filter, live GPS puck |
| `itinerary_wizard.dart` | 2238 | 8-question trip builder |
| `home_page.dart` | 1790 | Home feed: highlights, upcoming-trip card, top destinations |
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
`voice_note_service.dart` · `message_filter.dart` ·
`proximity_alert_service.dart` (buzz within 100 m of a spot scheduled for
*today*) · `app_sync.dart` (cross-tab change signals — the tabs live in an
`IndexedStack`, so each page's `initState` runs once and would otherwise go
stale) · `app_routing.dart` (one-shot notification-tap intents) ·
`guest_store.dart` (device-local saved spots + history for signed-out users,
migrated to the account on login) · `local_itinerary_store.dart` (the manual
**Save** — full plan JSON on disk, opens with no connection; distinct from the
rolling 10-entry History) · `settings_service.dart`.

`lib/models/`: `place_model.dart`, `itinerary_state.dart`.

`lib/widgets/`: `place_sheet.dart` (1087 — **THE** one spot sheet, used by
Explore, route map, itinerary timeline and saved grid; `DraggableScrollableSheet`
with a 4-line "Read more" description) · `message_bubble.dart` (528) ·
`action_popover.dart` (374 — **the shared iOS-style context menu**;
use this, never a new bottom sheet, for action lists) · `biometric_auth_sheet.dart`
· `celebration_overlay.dart` · `slide_to_complete.dart` ·
`mesh_moderation_sheet.dart` · `google_mark.dart` · `user_avatar.dart` ·
`safe_map_camera.dart` · `time_window.dart` (the shared start/end hour control,
used by both the wizard and Quick Build) · `trip_notes_popover.dart`.

**Design system.** All UI is built on `app_theme.dart` tokens —
`GoYoRadius` (chip 10 / control 14 / card 20 / sheet 26 / pill 999),
`GoYoMotion` (press 90 / quick 200 / settle 320 / momentum 400) and
`GoYoType` (wordmark / display / title / heading / strong / body / strongSmall /
subtle / caption / label / mono).

**Palette: "deep ocean and brass"** (2026-09-05). Brand constants `abyss`
(petrol ground) · `verdigris` / `verdigrisDeep` (the accent at its on-dark and
on-light weights) · `brass` (the metallic, used sparingly — for arrival, not
decoration). Theme-aware: `bg` `card` `line` `ink` `textMuted` `success`
`successTint` `danger` `dangerTint` `brassInk`, plus the pairs that stop each
call site guessing a foreground — `ctaFill`/`onCta`, `onBrass`, `onSuccess` —
and a two-step elevation, `softShadow` and `glassShadow`.

Three tests hold it together, and each was written because something got
through: `design_tokens_test.dart` fails on a bare radius, duration or
`GoogleFonts.` call, **and on a `fontSize` between 12 and 25 in a migrated
page** · `palette_contrast_test.dart` holds every text token to 4.5:1 on both
grounds and every badge to 4.5:1 against its own fill · `route_rebuild_test.dart`
fails on a `const` route builder or a second `MainScreen`.
Invoke the `apple-design` skill before any UI work.

`test/` — 37 files.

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

A Vite **multi-page** build, live at `goyonders.com` (Cloudflare, auto-deploys
on push to `main`). Seven HTML entries listed in `vite.config.js`
`build.rollupOptions.input`: `index` · `faq` · `how-it-works` · `about` ·
`privacy` · `terms` · `delete-account` (the last is required by Play's Data
safety form and must stay reachable without the app). Each entry mounts
`src/entries/*.jsx` → `src/pages/*Page.jsx`, wrapped in `pages/PageLayout.jsx`.

The home page is `App.jsx`: Nav → Hero → Showcase → Features → Download →
Footer → ChatBot. 3D via `components/three/` (R3F globe, phone rig) and
`components/phone/*`. Bot "Yondr": `components/bot/` with rule-based
`lib/botBrain.js`. Legal copy lives in `lib/legalContent.js` as structured
blocks, kept in wording-sync with the app's `legal_pages.dart`.
`components/StoreBadges.jsx` — **store links are placeholders** behind a
`LAUNCHED` flag. Tests: vitest, configured in its **own `vitest.config.js`**.
Docs: `GoYo website/project_documentation.md`.

⚠️ `vite.config.js` is parsed by `wrangler deploy` — keep it free of
`node:url` / `import.meta.url`, and never put test config in it, or every
deploy silently fails while the site keeps serving the last good build.

---

## 6. CI/CD

Six path-filtered GitHub Actions workflows in `.github/workflows/`:
`ci-backend` (pytest over an explicit file list **plus** `itinerary/` and
`knowledge/` — ~536 test functions; a new top-level `test_*.py` must be added
to that list by hand or it never runs) · `ci-flutter` (analyze + ~296 tests) ·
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
- **A `const` page pushed onto the Navigator can never restyle itself.** GoYo's
  colours are statics, so nothing depends on the theme and a screen only
  repaints when rebuilt from above — which a `const` constructor defeats, since
  it hands back the same canonicalised instance. Three sites re-hosted the whole
  shell that way and froze the palette until an unrelated `setState`; that was
  the "dark mode does nothing until I change page" bug. `MainScreen` is now
  constructed **only** by `MaterialApp.home`, auth changes are announced via
  `AuthSync` (`services/app_sync.dart`), and `route_rebuild_test.dart` fails the
  build if either rule is broken.
- **Connect is recoverable encryption, NOT end-to-end.** The server can unwrap
  the master key and therefore decrypt messages. That is deliberate: chat
  history survives a reinstall, and moderation of reported messages is possible.
  The app must never claim E2E. `GOYO_KEY_WRAP_SECRET` can **never** be rotated
  or lost — every chat key derives from it. Moderation may read plaintext but
  must never log or store it.
- **The free mapping APIs are unmetered.** Nominatim, Overpass and OSRM are
  fair-use public instances and itinerary generation needs all three. Overpass
  has 3 mirrors configured; the other two have none. A plan therefore carries
  its own time budgets: `_PLAN_VENUE_BUDGET_S` caps meal lookups for the whole
  request (spent in order, so early days get named venues and later ones fall
  back to a generic meal block), and `osm_venues` has a circuit breaker for an
  Overpass that is failing rather than merely slow. Cold build ≈9.5 s, warm ≈3 s
  — but the route and venue caches are **per-worker**, so every worker pays the
  cold cost once.
- **Wikidata's user-agent policy is enforced** and its SPARQL traps are silent:
  a wrong class QID, a `FILTER` on `?class` instead of the item, or `NOT IN`
  vs `VALUES` separator all fail into "no knowledge" rather than an error.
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
- **`GOYO_KNOWLEDGE_USE_PENDING=1` is ON in production.** Quick Build therefore
  plans with unreviewed Wikidata candidates. Two bounds keep that honest and
  must not be relaxed: `_MAX_POOL_CANDIDATES = 40` (unbounded, 160 Edinburgh
  candidates turned a 1.8 s plan into 96 s) and `_MAX_CANDIDATE_KM = 8.0` from
  the centre of GoYo's own places (k-means groups by position, so one outlier
  drags a whole day to it — a three-day Edinburgh trip once came back 146 km
  away with the Castle nowhere on it). Discovered places enter with **negative
  ids** so nothing mistakes one for a row in `places`.
- **Personalisation reads the caller from the session token, never the body.**
  `/api/app/itinerary/plan` is not behind the ownership guard, so an email in
  the payload would let anyone plan against another traveller's learned tastes
  and read them back off the results. Guests plan fine, just unpersonalised.
- **Connect chat keys derive from `GOYO_KEY_WRAP_SECRET`,** which can never be
  rotated or lost, and `key_service.py` warns loudly while the dev default is
  in use.
