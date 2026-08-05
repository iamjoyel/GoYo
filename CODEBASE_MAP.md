# GoYo App — Codebase Map

> **Purpose:** Single-file orientation guide for any AI model or developer.
> Read this first to find any file, route, model, or feature without searching.
> Root: `O:\GoYo App` · Git repo (branch `main`, no remote yet) · Last verified: 2026-07-19.

GoYo is a travel app: explore places on a map, build multi-day road-trip
itineraries, earn XP/levels/coins by visiting spots, and meet fellow
travellers ("Connect"). Four components, one shared backend.

---

## 1. Components at a glance

| Component | Path | Stack | Port | Entry point |
|---|---|---|---|---|
| Backend API | `backend/` | Python, FastAPI, SQLAlchemy, SQLite | **8000** | `backend/main.py` (single file, ~4,355 lines) |
| Mobile app | `flutter_app/` | Flutter/Dart | — (device) | `flutter_app/lib/main.dart` |
<!-- App ID (2026-08-02): com.goyonders.goyo on Android (applicationId + namespace),
     iOS/macOS (PRODUCT_BUNDLE_IDENTIFIER) and Linux (APPLICATION_ID). The Dart
     package is still named `flutter_app` in pubspec.yaml — that's the import
     prefix only (`package:flutter_app/...`), invisible to the stores. -->

| Admin dashboard | `admin_dashboard/` | React 19 + TypeScript + Vite, axios, lucide-react | **5173** | `admin_dashboard/src/main.tsx` |
| Marketing website | `GoYo website/frontend/` | React 19 + Vite + Three.js (@react-three/fiber, drei) | **5174** | `GoYo website/frontend/src/main.jsx` |

**How to run**
- Everything on device: `run_with_usb.bat` at root — locates adb, runs
  `adb reverse tcp:8000 tcp:8000`, kills anything on port 8000, then starts
  `backend/venv/Scripts/python.exe main.py` (uvicorn, host 0.0.0.0:8000, `reload=True`).
- Backend alone: `cd backend && venv\Scripts\python.exe main.py`
- Admin: `npm run dev --prefix admin_dashboard` (5173)
- Website: `npm run dev` inside `GoYo website/frontend` (5174)
- Flutter web preview: `flutter run -d web-server --web-port 5175` in `flutter_app`
- Dev-server configs for the Claude Code browser pane: `.claude/launch.json`
  (names: `admin-dashboard`, `goyo-website`, `flutter-app`).

**Cross-component wiring**
- Flutter base URL: `flutter_app/lib/api_config.dart` → `http://127.0.0.1:8000`
  on every platform (Android reaches it through `adb reverse`).
- Admin base URL: `admin_dashboard/src/api.ts` → `API_ORIGIN = 'http://localhost:8000'`;
  `imageUrl()` there resolves `/uploads/...` paths.
- Website is standalone (no backend calls); store links are placeholders.

**Backend data files** (inside `backend/`, all gitignored):
`goyo.db` (SQLite), `uploads/` (user/admin images, UUID filenames),
`coin_secret.key` (HMAC key sealing the coin ledger), `venv/`.

**Production config (2026-07-20):** env-driven via `backend/.env.example` —
`GOYO_DATABASE_URL` (default SQLite; Postgres for prod), `GOYO_JWT_SECRET`
(warns at startup if the dev default is used), `GOYO_SEED_SAMPLE` (0 = no
demo data), `GOYO_CORS_ORIGINS`, `GOOGLE/APPLE_CLIENT_IDS`, `WEB_CONCURRENCY`.
`backend/production_init.py --yes` wipes demo data to a clean launch state
(admin + 1 test user, categories kept, coins reset, uploads emptied).
Full go-live steps in `PRODUCTION_CHECKLIST.md` (root).

**Other root files:** `GoYo_App_Technical_Audit.pdf` (security audit),
`skills-lock.json`, `.agents/skills/` (frontend-design, web-artifacts-builder),
`GoYo website/project_documentation.md` (website docs).

**CI/CD (`.github/workflows/`, added 2026-07-19):** path-filtered CI per
component — `ci-backend.yml` (py3.13, `pytest test_itinerary_engine.py`,
Docker build), `ci-flutter.yml` (Flutter 3.41.6: analyze + test + debug APK),
`ci-admin.yml` / `ci-website.yml` (Node 22: `npm ci`, lint, build). CD
(`cd.yml`) fires on `v*` tags: release APK + zipped admin/website dists →
GitHub Release, backend image → `ghcr.io/<owner>/goyo-backend` (built-in
GITHUB_TOKEN only); commented SSH deploy job needs DEPLOY_* secrets.
Backend deps pinned in `backend/requirements.txt` (+`-dev.txt` adds pytest);
`backend/Dockerfile` runs uvicorn with 2 workers. To activate: create a
GitHub repo and `git push -u origin main` (e.g. `gh repo create`).

---

## 2. Backend — `backend/main.py` (line-anchored map)

Everything lives in **one file**. Sections in order:

| Lines (≈) | Section |
|---|---|
| 1–37 | Imports, DB engine setup |
| 38–163 | Security helpers: `get_password_hash` 38, `sanitize_text` 63, `deep_sanitize` 76, `looks_malicious` 86, validators (`validate_username` 98, email 106, phone 112, date 118), `save_upload_image` 138 (magic-byte check, re-encode) |
| 166–231 | `SanitizationMiddleware` — sanitizes query/headers/cookies/JSON body on every request; adds hardening headers on responses |
| 233–445 | **SQLAlchemy models:** `Category` 233, `User` 240, `LoginEvent` 267, `UserCoin` 278, `GlobalVault` 300, `Referral` 316, `DeletedAccount` 329, `DeletionRequest` 347, `Highlight` 356, `Destination` 366, `AppConfig` 373, `Place` 379, `SavedPlace` 399, `PlaceVisit` 406, `VisitPhoto` 418, `PlaceRating` 427, `SavedItinerary` 436 |
| 446–490 | `create_all` + **lightweight migrations** (PRAGMA table_info → ALTER TABLE for new columns; lat/lon index) |
| 492–521 | App init, `/` → `/docs` redirect, `/uploads` static mount, CORS (`*`), SanitizationMiddleware, `get_db` |
| 524–806 | Pydantic schemas; session tokens 564–594; OAuth verify: `_verify_google_token` 595, `_verify_apple_token` 607, `_upsert_oauth_user` 625; `seed_data` 806 |
| 859–951 | **Auth routes:** register 859, login 907, reset-password 923, google 932, apple 942 |
| 953–1222 | **Admin routes:** upload 953, coins leaderboard 960, stats 1000, users CRUD/status/role 1029–1081, deletion-requests 1082–1096, highlights CRUD+toggle 1097–1151, destinations CRUD 1152–1184, home config get/put 1185–1222 |
| 1224–1636 | **App/user routes:** home feed 1224, user get/put 1296/1320, username change (1/month) 1352–1405, notification prefs 1406–1442, referral info 1443, login-events 1467–1517, deletion request 1518, profile-image 1542, places get/post 1557/1572 |
| 1638–1906 | **Geo helpers:** `geocode_area_candidates` 1638 (Nominatim), `country_from_latlon` 1680, `place_label_from_latlon` 1703, `top_spots_in_country` 1732, `fetch_area_polygon` 1752, point-in-polygon 1781–1820, area search route 1821 |
| 1908–1960 | Ratings: `recalc_place_rating` 1908, rate route 1918, user ratings 1948 |
| 1962–2356 | **XP/levels + coin economy:** `level_from_xp` 1967, `place_points` 1989; HMAC sealing `_load_coin_secret` 2018 → `_seal_vault` 2083; `_sync_coins` 2133 (5 coins/level from GlobalVault); referrals 2186–2253; soft-delete/restore accounts 2254–2332; `user_progress` 2333 |
| 2358–2501 | Visit claiming (GPS radius) 2364, progress 2427, visit photos 2432–2472, saved places 2473–2501 |
| 2503–2620 | Categories 2503–2525, admin places CRUD 2526–2576, **place review** (approve/reject + notification) 2577–2620 |
| 2622–3230 | **Itinerary engine:** haversine 2622, OSRM `get_route_info` 2630, `run_itinerary_engine` 2722 (~300 lines, day-by-day planner), build route 3027, quick-build 3048, saved itineraries CRUD + completed-days 3134–3230 |
| 3233–4278 | **Connect (traveller matching):** models `ConnectProfile` 3233, `SwipeAction` 3276, `ConnectMatch` 3285, `ConnectMessage` 3293, `ConnectReport` 3302, `ConnectImageHash` 3312, `ConnectNotification` 3320, `IntroMessage` 3329; moderation helpers (banned words 3394, face check 3411, dhash 3441); routes: profile 3580–3734, discover 3735, swipe/undo 3869–3955, intros 3961–4052, matches 4061, chat 4106–4158, report 4164, notifications 4189–4224; app-updates 4225; WebSocket manager 4247 + `/ws/connect/{email}` 4271 |
| 4280–4355 | `backfill_coin_economy` (startup reconciliation), then `seed_data(); backfill_coin_economy()` run at import; `uvicorn.run` on 8000 |

**Route prefixes:** `/api/auth/*`, `/api/admin/*`, `/api/app/*`, `/api/connect/*`, `/ws/connect/{email}`.

**You must prove the email you claim to act as (2026-08-05).** Previously every
`/api/app` and `/api/connect` route took the caller's email as ordinary input,
so knowing an address was enough to read someone's saved places, trips, device
history, referral code, matches and notifications — or act as them (swipe,
intro, chat, claim visits, rename, request deletion). Two layers now:

- `OwnershipGuardMiddleware` (added just outside `AccessGuardMiddleware`)
  rejects any request naming an **actor** it cannot tie to a session token —
  the `email`/`user_email`/`viewer`/`swiper_email`/`sender_email`/
  `reporter_email` query params and the `{email}` segment of owner-scoped
  paths. It does NOT treat `target_email`, `reported_email` or the `{email}` in
  `/connect/profile/{email}/details` as claims (those name the *subject*), and
  a request claiming nobody passes — signed-out guests still browse.
- `require_self(request, email)` (near `admin_actor`) is called directly by the
  ~15 routes whose actor arrives in the request **body** (swipe, undo, intro,
  report, chat send, visit claim, place submission, login events, deletion
  request) or is read off a stored record (the two itinerary routes).
  Middleware deliberately doesn't parse bodies — `SanitizationMiddleware`
  already consumes and replays that stream.

Client side the token is attached **once**, in `secure_http.dart`'s
`_PinningClient.send()`, scoped to `ApiConfig.baseUrl`'s host so it never
leaks to OSM/Nominatim/OSRM/Google, and skipped if a call set the header
itself. Passkey sign-in restores `goyo_passkey_token` into `session_token`
*before* its account lookup, which is gated too.

**Sign-in / sign-up split (2026-08-02):** `/api/auth/google` and `/api/auth/apple`
no longer auto-create accounts. They verify the provider token and return either
`status:"ok"` (session token + user) or `status:"signup_required"` with a
**signup ticket** — a 30-min JWT (`typ:"signup"`) holding the verified email, which
`decode_session_token` refuses so it can never act as a session. The app then runs
`POST /api/auth/signup/send-code` (mails a 6-digit code from
`GOYO_SIGNUP_FROM`, default `GoYo Team <team@goyonders.com>`) and
`POST /api/auth/signup/complete` (code + first/last name + dob (13+) + gender →
creates the account, mints signup coins/referral, returns the session).
Helpers: `create_signup_ticket`/`decode_signup_ticket`, `_find_oauth_user`,
`_create_oauth_user`, `_oauth_result`. Codes live in `login_codes` with a
`purpose` column ("admin" | "signup") keeping the two flows isolated.

**Performance layer (added 2026-07-19):** GZip middleware (lists compress ~78%);
SQLite WAL mode + per-user indexes (saved_places/place_visits/saved_itineraries);
`/api/app/places` (no email) served from a 30 s in-process cache with **ETag +
304 revalidation** and `?limit=&offset=` pagination — invalidated via
`_invalidate_places_cache()` from every place mutation (admin CRUD, review,
rating recalc, category update); `/uploads/*` sends `immutable, max-age=1y`
(UUID filenames); categories send `max-age=300`; OSRM leg lookups memoised in
`_ROUTE_CACHE` (2000-entry FIFO, keyed by rounded coords+mode);
`WEB_CONCURRENCY=N` env runs N uvicorn workers (WAL makes that safe) — put
nginx/any LB in front for multi-host traffic distribution.
**Gotcha:** uvicorn runs with `reload=True` — but module-level startup code
(seed/backfill/migrations) only re-runs on file save; restart fully after DB surgery.
**Tests:** `backend/test_itinerary_engine.py`.

---

## 3. Flutter app — `flutter_app/lib/`

Pages (root of `lib/`):
| File | Lines | What it is |
|---|---|---|
| `main.dart` | 614 | App entry, `GoYoApp`, `MainScreen` with `IndexedStack` tabs + custom `_LiquidGlassNavBar` |
| `home_page.dart` | 1638 | Home feed: highlights (place-linked), upcoming-trip card, top destinations (auto/manual) |
| `explore_page.dart` | ~2000 | Map explore (flutter_map, full-colour OSM tiles in both themes), token-prefix search + category chips + **min-rating filter** (tune icon in search bar). The recenter button takes a **live GPS fix on demand** (`_goToMyLocation`) and draws a "you are here" puck — the user's profile photo in a teal ring (`_MyLocationPuck`) over a real-metre accuracy halo (`CircleLayer`, `useRadiusInMeter`). Long-press it for the old fit-all-spots behaviour (`_fitAllSpots`). No background location polling. |
| `connect_page.dart` | 3782 | Traveller matching: discover/swipe, intros, matches, chats (largest file) |
| `saved_page.dart` | 3340 | Itinerary tab + saved-places grid: day timeline with drag-reorder, per-spot strikethrough (only user-marked visits), travel badges for every leg (incl. leave-base + return), Save/Edit/Full action row |
| `itinerary_wizard.dart` | 1988 | 8-question builder; Q8 spot picker has a **"Random places"** card (`autoPickSpots`) — on generate, fills ~3 spots/day with best-rated places from the whole map (incl. unsaved) via `_bestRandomPicks` |
| `itinerary_map_page.dart` | 641 | The "Full" view: route-on-map (OSRM polylines), labelled "Starting point"/"Ending point" pins, Google Maps hand-off |
| `login_page.dart` | ~500 | Social sign-in only: **Google on Android, Apple + Google on iOS** (`_showAppleSignIn`), plus the device passkey shortcut. Dev test-login and the demo phone/123456 flow were REMOVED (2026-08-02) |
| `signup_flow_page.dart` | ~800 | 4-step sign-up for first-time emails: name → date of birth (13+) → gender → 6-digit email code + **required Terms/Privacy tick box** (`Key('signup_consent_checkbox')`, links open `LegalDocumentPage`). No account exists until the last step succeeds |
| `profile_page.dart` | 926 | Profile hub, XP/level display |
| `personal_info_page.dart` | 1176 | Edit personal data |
| `account_settings_page.dart` | 248 | Username change, deletion request |
| `login_security_page.dart` | 505 | Device/login history |
| `notification_settings_page.dart` | 202 | Notification pref toggles |
| `refer_friend_page.dart` | 317 | Referral codes |
| `app_theme.dart` | 74 | GoYo theme (colors/fonts) |
| `api_config.dart` | 17 | Backend base URL |
| `coming_soon_page.dart`, `placeholder_page.dart` | ~95 | Stubs |

`lib/services/`: `offline_visit_queue.dart` (**store-and-forward offline
spot completion** — local 150 m/200 m geofence eval vs the cached place
targets using satellite GPS, persistent claim queue in SharedPreferences,
connectivity_plus-triggered sync worker + 60 s fallback; backend accepts the
queued `captured_at` as the true visit time),
`api_cache.dart` (**TTL + stale-while-revalidate GET cache**,
memory + SharedPreferences; used by Explore places/categories, home feed, and
saved-itinerary history — mutations call `ApiCache.instance.invalidate(...)`),
`auth_service.dart` (login/session), `auth_config.dart`
(OAuth client IDs — **placeholders, must be filled before device OAuth works**),
`secure_http.dart` (SSL-pinning HTTP client), `app_sync.dart`,
`settings_service.dart`, `guest_store.dart`, `local_itinerary_store.dart`,
`coin_vault.dart` (opaque device coin blob), `connect_service.dart`,
`proximity_alert_service.dart`.

`lib/models/`: `place_model.dart`, `itinerary_state.dart` (global wizard/plan
state incl. `completedSpots`, `autoPickSpots`).
`lib/widgets/`: `place_sheet.dart` (914 — **THE one spot sheet** used by
Explore, route map, itinerary timeline and saved grid: rating, photos,
server-verified slide-to-complete, navigate; `PlaceSheetDeps.standalone` for
non-Explore hosts), `slide_to_complete.dart` (slider +
`showStandCloserPopup` "stand within 150 m" dialog),
`biometric_auth_sheet.dart`, `celebration_overlay.dart`.
NOTE: `fullscreen_itinerary_page.dart` was **deleted** (2026-07-19) — its
features (strike, travel badges, completion) merged into the saved_page
timeline; map background assets removed too (assets/images is empty).
`test/`: explore_search, nearby_search, slide_to_complete, mesh_routes,
offline_router, offline_visit_queue, **auth_flow** (login providers per
platform + sign-up step gating) tests.
Key deps (`pubspec.yaml`): flutter_map, latlong2, geolocator, google_sign_in,
sign_in_with_apple, web_socket_channel, shared_preferences, image_picker, crypto.

---

## 4. Admin dashboard — `admin_dashboard/src/`

- `main.tsx` → `App.tsx`: login gate (`auth.ts`, localStorage + Bearer token) then routes:
  `/` Dashboard · `/analytics` · `/users` · `/coins` · `/deletion-requests` ·
  `/content` (ContentManager) · `/locations` · `/settings`.
- **Analytics page** (`pages/Analytics.tsx` + `components/Charts.tsx`): daily
  report from real data via `GET /api/admin/analytics` + `/api/admin/audit` —
  KPIs, 14-day activity area chart, donuts (roles/status/categories), device
  & Connect bar lists, live performance card (MetricsMiddleware), 24h security
  card, issues-reported + audit-log tables; auto-refreshes. Charts are
  hand-built SVG (no charting dependency).
- `api.ts` (201) — **all** backend calls + TS interfaces (`AdminUser`,
  `Highlight`, `Destination`, `HomeConfig`, `Category`, `Place`); `imageUrl()` helper.
- `pages/`: `Locations.tsx` 591 (place CRUD + review approve/reject),
  `ContentManager.tsx` 482 (highlights/destinations/home config),
  `Users.tsx` 283, `Coins.tsx` 196 (leaderboard + vault),
  `Dashboard.tsx` (live: **real-time "Online Now"** from WS presence +
  "Active (24h)" from login events, pulsing badge, polls `/api/admin/stats`
  every 15 s), `Settings.tsx` 132, `DeletionRequests.tsx` 130, `Login.tsx` 92.
- Backend `delete_upload(url)` (main.py) removes the old local image on any
  replace/delete (places, avatars, Connect photos, highlights, destinations,
  visit photos) — no orphaned uploads.
- `components/`: Layout, Sidebar, Topbar, Modal, ConfirmDialog,
  Toast + toast-context (`error`/`success` used everywhere).
- Styling in `src/index.css`.

---

## 5. Marketing website — `GoYo website/frontend/src/`

Single-page: `App.jsx` renders Nav → Hero → Showcase → Features → Download →
Footer → ChatBot. 3D: `components/three/HeroGlobe.jsx` (R3F globe),
`components/three/PhoneRig.jsx` + `components/phone/*` (3D phone mock showing
Explore/Itinerary/Connect screens). Bot: `components/bot/ChatBot.jsx` +
`TravellerBot.jsx` (494) with rule-based `lib/botBrain.js`.
`components/StoreBadges.jsx` — **store links are placeholders**.
Docs: `GoYo website/project_documentation.md`.

---

## 6. Code graph (codebase-memory MCP)

The repo is indexed in the `codebase-memory-mcp` server as project
**`O-GoYo-App`** (7,419 nodes / 18,733 edges). Fastest lookups:
- `search_graph(name_pattern=..., project="O-GoYo-App")` — find any function/class/route
- `get_code_snippet(qualified_name)` — exact source of a symbol
- `trace_path(function_name, mode="calls")` — call chains
- `search_code(pattern)` — graph-augmented grep
Re-index after big refactors with `index_repository(repo_path="O:\\GoYo App")`;
run `detect_changes` if results look stale.

## 7. Known gotchas / current state

- **Not a git repo** — no history; this file is the source of orientation.
- **DB is cleansed to a launch-ready state** (2026-07-20): 2 users
  (`admin@goyo.com`/`admin` — CHANGE before launch — and `test@goyo.com`/
  `test1234`), 0 places, categories kept, coins reset. Run with
  `GOYO_SEED_SAMPLE=0` to keep it clean; `GOYO_SEED_SAMPLE=1` (default)
  restores demo data on a fresh DB.
- OAuth sign-in is **the ONLY way in** — the dev test-login and the fake
  phone/123456 sign-in were removed (2026-08-02). Google client IDs are filled
  in (`auth_config.dart`, project `960756394652`) and the iOS URL scheme is in
  `Info.plist`. `AuthConfig.platformClientId` returns the iOS client **only on
  Apple platforms**; Android must get null or Google throws `ApiException: 10`.
  **No `google-services.json` is needed** — there is no
  `com.google.gms.google-services` Gradle plugin (the only thing that reads it),
  and google_sign_in 7.x takes the client ID programmatically. Still outstanding
  on device: the release SHA-1 registered on the Android OAuth client, and the
  Xcode "Sign in with Apple" capability.
- Sign-up confirmation emails need `GOYO_RESEND_API_KEY` + a Resend-verified
  `team@goyonders.com`; with no key the code is printed to the server console
  only (dev fallback), so signup is untestable on a device without it.
- Coin ledger rows are HMAC-sealed (`backend/coin_secret.key`); hand-editing
  `user_coins`/`global_vault` rows in SQLite invalidates them.
- DB migrations are ad-hoc `ALTER TABLE` at startup (main.py 446–490) — add new
  columns there, not just on the model.
- **Server-side admin auth (2026-07-19):** `/api/admin/*` requires
  `Authorization: Bearer <session token>` from an Active Admin
  (`AccessGuardMiddleware` in main.py, innermost so CORS wraps its 401s);
  `/api/auth/login` returns the token; the dashboard attaches it via an
  axios interceptor (api.ts) and auto-logs-out on 401. `/api/auth/*` is
  rate-limited 15/min/IP (429). CORS is restricted to
  localhost/127.0.0.1:5173-5175 (+`GOYO_CORS_ORIGINS` env for deploys).
  Uploads are downscaled to 1600 px on ingest (cost control).
- `admin_dashboard/dist` and `GoYo website/frontend/dist` are stale builds.
