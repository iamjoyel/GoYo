# GoYo App — Codebase Map

> **Purpose:** Single-file orientation guide for any AI model or developer.
> Read this first to find any file, route, model, or feature without searching.
> Root: `O:\GoYo App` · Git repo (`main`, remote `github.com/iamjoyel/GoYo`, **private**)
> · Last verified: **2026-09-05** at commit `9702c65`; §2 (`main.py` anchors,
> counts, tables, modules) refreshed **2026-10-15** on `feat/session-expiry`;
> file lists and counts in §1, §3 and §4 corrected **2026-10-15** after the
> codebase cleanup (`.claude/workflow/codebase-cleanup/`).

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
| Backend API | `backend/` | Python 3.13, FastAPI, SQLAlchemy 2, uvicorn | **8000** | `backend/main.py` (**10,555 lines**) + `backend/itinerary/` + `backend/knowledge/` |
| Mobile app | `flutter_app/` | Flutter/Dart, 96 files in `lib/` | — (device) | `flutter_app/lib/main.dart` |
| Admin dashboard | `admin_dashboard/` | React 19 + TypeScript + Vite, axios, lucide-react | **5173** | `admin_dashboard/src/main.tsx` |
| Marketing website | `GoYo website/frontend/` | React 19 + Vite 8 (MPA) + Motion (`motion/react`); Three.js only in the lazy bot avatar | **5174** | `GoYo website/frontend/src/main.jsx` + 6 more HTML entries |

App ID `com.goyonders.goyo` on Android (applicationId + namespace), iOS/macOS
(PRODUCT_BUNDLE_IDENTIFIER) and Linux. The Dart package is still named
`flutter_app` in pubspec.yaml — that's the import prefix only
(`package:flutter_app/...`), invisible to the stores.

**How to run**
- Everything on device: `run_with_usb.bat` at root — locates adb, runs
  `adb reverse tcp:8000 tcp:8000`, kills anything on port 8000, then starts
  `backend/venv/Scripts/python.exe dev_sqlite.py` (uvicorn, 127.0.0.1:8000,
  local SQLite `dev_local.db`, R2 off).
- Backend alone: `cd backend && venv\Scripts\python.exe dev_sqlite.py`. **Never
  `python main.py` locally:** `main.py` calls `load_dotenv()`, and
  `backend/.env` holds the live Supabase pooler and R2 bucket.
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
- **Firebase Cloud Messaging** for phone push — Firebase project `go-yonders`,
  separate from the Google Sign-In OAuth project. The backend reads
  `GOYO_FCM_SERVICE_ACCOUNT_B64` (the service-account JSON, base64, messaging
  scope only); unset means push is off with one warning, never a crash.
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
**44 tables, 359 columns, 132 HTTP routes + 1 WebSocket.** Anchors are
approximate: grep the symbol before trusting a number, and refresh this table
after a structural change. It went 640 lines stale between 09-25 and 10-15.

| Lines (≈) | Section |
|---|---|
| 1–67 | Imports (incl. `key_service`, `knowledge_pipeline`, `place_signals`, `preferences`, `push_service`, `retention`, `itinerary.plan`) |
| 68–111 | DB engine, `SessionLocal`, `Base` |
| 112–215 | Sanitization & validation helpers: `sanitize_text` 112, `deep_sanitize` 125, validators |
| 216–464 | **Media storage backend** — R2 config, `_r2_client` 234, responsive image variants ~251, `save_upload_image` 316 (magic-byte check, re-encode, 1600 px downscale), `delete_upload` 371, `_upload_columns` 401, `_upload_in_use` 414, `release_upload` 438 (delete only when no other row holds the key) |
| 465–536 | `OwnershipGuardMiddleware` — you must prove the email you claim to act as; logs why it refused (`_log_session_refusal`) |
| 537–612 | `SanitizationMiddleware` — sanitizes query/headers/cookies/JSON body; hardening headers on responses |
| **613–1168** | **SQLAlchemy models** (see table below) |
| 1169–1337 | Schema lock (`_begin_schema_lock` 1170 — Postgres advisory lock, one worker migrates at a time) → `create_all` 1203 → **guarded migrations** (`_ADDITIVE_COLUMNS` 1239, `ADD COLUMN IF NOT EXISTS` on Postgres; PRAGMA-driven for SQLite) → unlock |
| 1338–1406 | `AccessGuardMiddleware` — admin auth, innermost so CORS wraps its 401s |
| 1407–1440 | `MetricsMiddleware` 1407 — in-process live performance counters; `public_docs_enabled` 1427 |
| 1441–1516 | `app = FastAPI` 1441, middleware stack (Access → Ownership → CORS → Sanitization → GZip → Metrics), `/` 1455 names the service (API docs off unless `GOYO_PUBLIC_DOCS`), `/uploads` R2 redirect or local mount |
| 1517–1797 | `get_db` 1517, `bearer_email` 1553, **`_log_session_refusal` 1565** (one WARNING line per path + reason a minute: expired Nd ago / revoked / other account / invalid / no token — never the token or address), `require_self` 1608, Pydantic schemas, JWT config (`HS256`) 1688, token revocation (`_current_token_version` 1708, `_bump_token_version` 1735 — also deletes the account's `push_devices`) + session tokens (`create_session_token` 1758, **30-day `exp`**) |
| 1798–1838 | Sign-up tickets (30-min `typ:"signup"` JWT that `decode_session_token` refuses) |
| 1839–1861 | Transactional email (Resend) + email-code admin login |
| 1862–2210 | Social sign-in (Google/Apple) verification and upsert; request schemas |
| 2211–2281 | `seed_data` 2211 |
| 2282–2791 | **Auth routes:** register 2282, login 2351, request-code 2392, verify-code 2469, reset-password 2510, logout 2555, **refresh 2619** (live token → fresh 30 days; row version FOR UPDATE; behind the `/api/auth` limiter), admin login-email 2664, google 2706, apple 2716 |
| 2792–2882 | Sign-up completion: send-code 2792, complete 2807 |
| 2883–3640 | **Admin routes:** upload 2883, coins ~2890, stats 2930, analytics 3009, audit 3246, users CRUD ~3290–3361, maintenance ~3362, deletion-requests ~3379, content (highlights/destinations/config) ~3398–3640 |
| 3641–4667 | **App/user routes:** home feed 3643, user get/put ~3750, username change ~3834, notification prefs 3871, behaviour signals + learned profile ~3997, travel prefs 4115, referrals 4139, support 4184 (+ admin notices ~4261), tester feedback 4354, **push devices ~4440** (register 4456, unregister 4515 — Bearer-only), login/device history 4542 |
| 4668–4874 | Places list cache (30 s in-process + **ETag/304** + pagination; `_approved_places_body` is the shared cache), **`/places/fuzzy`** 4717 (typo-tolerant spot search over the same set, `fuzzy_search.py`), `/places/in-bounds` 4751 |
| 4875–5420 | Geocode + area containment (Nominatim, polygon fetch, point-in-polygon), `/places/search` 5275, ratings. **`geocode_area_candidates` 4875 is typo-tolerant** (Photon when Nominatim finds nothing; for text a traveller typed and sees resolved); **`geocode_exact_candidates` is Nominatim only** (silent lookups, e.g. profile address → country) |
| ~5420–5460 | Gamification: XP & levels |
| ~5460–5819 | **Coin economy** — HMAC sealing ~5487, global vault (`_get_vault` 5578), `_credit_wallet_from_vault` 5736, referral reward |
| ~5820–6280 | Account deletion lifecycle (soft delete → restore / recycle), `purge_personal_data` 5910 |
| ~6281–6557 | Scheduled maintenance (voice-note expiry, notification expiry, `recompute_place_signals` 6336), visit claiming 6472 |
| 6558–6771 | Visit photos 6558, saved places 6609, telemetry ingest 6712 |
| 6772–7173 | Categories 6772, admin categories ~6803, admin places CRUD + review + audit 6875–~7105, place hours ~7106 |
| **7174–7598** | **Itinerary HTTP adapter** — OSRM `get_route_info` 7174, `_plan_travel_fn` ~7236, `_effective_preferences` ~7307, `plan_itinerary` 7328; history (max 10/user) ~7489–7598 |
| **7599–7856** | **Connect models** (13 tables; `IntroMessage` sits at 8040) + `PushDevice` 7838 + notification age constants |
| **7857–8039** | **Push sending** — `_load_push_sender` 7875, `_PUSH_SENDER` ~7930, `_PUSH_POOL` 7936 (2 threads, off the request), `_push_to_devices` 7949, `_deliver_push` 8003 (prunes tokens FCM calls dead) |
| 8040–8141 | `IntroMessage` 8040, Connect `create_all` 8054 + column migrations (under the schema lock) |
| ~8142–8550 | Moderation: language filter ~8153, face check ~8238, tuning ~8297, opaque handles ~8436, like limits ~8474, profile detail ~8503 |
| ~8551–9249 | Connect profile CRUD ~8551, geocode/areas 8789, discovery 8882, search ~8984, likes ~9036, nearby ~9084, full details ~9133, report-message ~9212 |
| ~9250–9493 | Swipe + mutual matching 9261, undo ~9357, intros ~9386–9493 |
| ~9494–9799 | Matches ~9509, voice notes ~9594, chat 9652–~9799 |
| ~9800–10065 | **Key custody** — master key ~9804, chat keys ~9853, moderation read ~9912; chat send ~9982 |
| ~10066–10290 | Reports & automated moderation ~10066, block/unblock ~10094–10159, mesh reports ~10246 |
| 10291–10390 | Notifications inbox 10294, app-update notices ~10370 |
| ~10391–10476 | WebSocket manager ~10392 + `@app.websocket("/ws/connect/{email}")` 10434 |
| 10456–10555 | `backfill_coin_economy` 10456, startup calls, `uvicorn.run` on 8000 |

**Route prefixes:** `/api/auth/*` · `/api/admin/*` · `/api/app/*` ·
`/api/connect/*` · `/ws/connect/{email}` · `/uploads/{key}`.

### Tables (44)

Defined 613–1168 and 7599–8054. Grouped by domain:

- **Identity** `users` `login_codes` `login_events` `push_devices`
  `deletion_requests` `deleted_accounts` `referrals` `audit_logs`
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
  `support_messages` `app_feedback` `telemetry_events`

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

`key_service.py` (chat-key wrapping) · `fuzzy_search.py` (typo-tolerant word
matching for spot search: exact > prefix > Elasticsearch-AUTO edit budget, pure) ·
`place_signals.py` (honest derived
place attributes) · `preferences.py` (behaviour → profile fold; **not saving is
neutral, never negative**) · `retention.py` (8 policies; a `push_devices` row
goes 60 days after its `last_seen_at`) · `push_service.py` (FCM HTTP v1 message
builder + reply classifier; pure like `retention.py`/`preferences.py` — no
FastAPI, SQLAlchemy or Pydantic, never imports main.py, the network arrives as
an injected `post`) · `knowledge_pipeline.py`
· `seed_admin.py` · `dev_sqlite.py` (the local entry point) ·
`backfill_image_variants.py` (re-runnable R2 variant backfill). Tests: 45 files across
`backend/`, `backend/itinerary/` and `backend/knowledge/`.

### Auth: you must prove the email you claim to act as

Previously every `/api/app` and `/api/connect` route took the caller's email as
ordinary input, so knowing an address was enough to read someone's data or act
as them. Two layers now:

- `OwnershipGuardMiddleware` (465) rejects any request naming an **actor** it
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

### Push notifications (FCM)

The five things that write a bell row — admin notice, place rejected, match,
intro, chat message — each also call `_push_to_devices(...)` once, which looks
up the recipients' `push_devices` rows and hands the sends to `_PUSH_POOL`, so
FCM latency never becomes request latency. What a push *says* lives in
`push_service.py`: it says *that* something happened, never who or what —
Connect kinds use fixed copy, no names, no message text. Phones register via
`POST /api/app/push/register` (on every launch; one row per token, re-owned on
a new sign-in, max 10 per account) and `/unregister`; both take the account
from the **Bearer token only**. Rows go when the account's sessions are
revoked (`_bump_token_version`), on `purge_personal_data`, and after 60 idle
days.

### Performance layer

GZip (>1 KB) · WAL on SQLite / pooled Postgres · per-user indexes ·
`/api/app/places` served from a 30 s cache with **ETag + 304** and
`?limit=&offset=` (the signed-in `?email=` list too: a weak ETag of exactly what
it returns, `Cache-Control: private, no-cache`, 304 carries the ETag), invalidated by `_invalidate_places_cache()` from every place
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
| `explore_page.dart` | 2484 | Map explore (flutter_map, OSM tiles), token-prefix search refined by the server's typo-tolerant `/places/fuzzy` (prefix matches always shown, typos added), category chips, min-rating filter, live GPS puck |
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
| `connect_search_page.dart` | 395 | Traveller search |
| `help_page.dart` | 389 | FAQ + support conversation |
| `refer_friend_page.dart` | 356 | Referral codes |
| `travel_preferences_page.dart` | 351 | Pace/interest preferences feeding the planner |
| `app_theme.dart` | 270 | **Design tokens** — `GoYoRadius`, `GoYoMotion`, `GoYoType`, `ThemeController` |
| `account_settings_page.dart` | 261 | Username change, deletion request |
| `nearby_chat_page.dart` | 252 | 1:1 offline mesh chat |
| `blocked_travellers_page.dart` | 212 | Block list |
| `nearby_broadcast_page.dart` | 204 | Mesh broadcast |
| `notification_settings_page.dart` | 202 | Notification toggles; says so when Android is blocking GoYo's notifications |
| `api_config.dart` | — | Backend base URL + `mediaUrl()`; `mediaPath()` canonicalises a stored media URL (own-host absolute → `/uploads/<key>`) so the thumb variant applies |
| `coming_soon_page.dart` | — | "Coming soon" stub, opened by a manual (admin-listed) Home destination card |

`lib/services/` (47 files) — the ones worth knowing:
`secure_http.dart` (**the** HTTP client: SSL pinning, sanitizers, token
attach) · `api_cache.dart` (TTL + stale-while-revalidate; `peek(key)` paints the
last copy with no network, `cacheKey` names an entry independently of its URL —
Home's feed is `home:<email>`, the bell `notifs:<email>`; ETag/`If-None-Match`
with 304 refreshing the stamp; concurrent gets of a key share one request,
`force` and `invalidate` cut it loose; `clearMemory()` for sign-out; a TTL-zero
answer that has not changed is not rewritten to disk within 10 min) ·
`saved_spots_store.dart` (`SavedSpotsStore`: **the one owner of saved spot IDs**
— Explore, the place sheet, Saved, Profile's count and the route map all read
it; disk copy `saved_spots_v1` scoped to the email; one deduped load; optimistic
save/unsave/clearAll replayed over the last confirmed set, rolled back with a
`LoadOutcome` on refusal; guests via `GuestStore`; only it and the guest
migration request `/saved-places`) · `account_caches.dart` (sign-out and
account deletion: `clearBeforeWipe()` / `clearAfterWipe()` around
`prefs.clear()` — ApiCache, offline queue, avatar, people photos, saved store) ·
`people_cache.dart` (`goyo_people`: the disk store for photos of people, an
`ImageCacheManager` separate from the place-photo cache; `warm()` for the deck's
next cards, `clear()` on sign-out) · `avatar_cache.dart` (seeds the shared
`ImageCache` under `NetworkImage(thumbUrl)` from a dedicated disk cache, so the
hash-locked nav bar, Profile hero and Explore puck all paint the avatar from
disk; thumb → full fallback for GIFs) · `profile_cache.dart` (Profile's level /
XP / saved count on disk, email-scoped, never the vault; refresh = `/user` +
`/progress` in parallel — the count itself comes from `SavedSpotsStore`) ·
`tile_cache.dart` (map tiles; PNG validation + evicts failed loads so a tile
retries after a network change) · `offline_visit_queue.dart` (store-and-forward
spot completion, local 150 m geofence; emptied on sign-out, and a sync in flight
across it touches nothing) · `offline_store.dart` (sqflite store for mesh
chat history) · `connect_crypto.dart` (chat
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
stale; `ProgressSync.refresh(email, maxAge)` is the one deduped `/progress`
fetch Explore and Profile share; saved spots have no signal — the store
notifies) · `app_routing.dart` (one-shot notification-tap intents;
`openFromNotification` is the one notification → destination mapping for both
the bell and a push tap, returning a `NotificationTarget` tab, and `openTab`
carries a push tap's tab to the shell) · `push_service.dart` (`PushService`:
Firebase init from `main()`, permission + token registration on sign-in,
sign-out unregisters the row then deletes the token at Google, push taps
routed through `AppRouting`; inert when Firebase cannot initialise; re-registers
at most once per 24 h unless token/session/account changed, via
`push_registration_memo.dart`) ·
`guest_store.dart` (device-local saved spots + history for signed-out users,
migrated to the account on login; a save the server refused stays and is
retried on every launch) · `local_itinerary_store.dart` (the manual
**Save** — full plan JSON on disk, opens with no connection; distinct from the
rolling 10-entry History) · `session_guard.dart` (`SessionGuard`: renews a
token once it is a week old at `/api/auth/refresh`, on launch and resume, and
re-saves the passkey's copy; `secure_http` reports every 401 our API gives a
token-carrying request, and the guard ends the session only once the server
has refused it. A 429, 5xx, timeout or no connection is never a verdict. Ending
is a **soft sign-out**: only the session keys go, with `session_ended_email`
marking it, and trips saved on the phone, guest saves, the visit queue and
settings stay. `settleEndedSession` at sign-in keeps them for the same account
and wipes them for anyone else) · `settings_service.dart` (login events: sign-ins always,
app opens at most every 12 h via `recordAppOpen`).

`lib/models/`: `place_model.dart`, `itinerary_state.dart`.

`lib/widgets/`: `place_sheet.dart` (1087 — **THE** one spot sheet, used by
Explore, route map, itinerary timeline and saved grid; `DraggableScrollableSheet`
with a 4-line "Read more" description) · `message_bubble.dart` (528) ·
`action_popover.dart` (374 — **the shared iOS-style context menu**;
use this, never a new bottom sheet, for action lists) · `biometric_auth_sheet.dart`
· `celebration_overlay.dart` · `slide_to_complete.dart` ·
`mesh_moderation_sheet.dart` · `google_mark.dart` · `people_image.dart`
(**the** way a photo of a person is shown — PlaceImage's twin: the variant for
the size painted, from the CDN via `mediaPath`+`mediaUrl`, decode capped, kept in
`goyo_people`, the next size down as preview, and a failed variant falls back to
the full original for pre-variant uploads and GIFs) · `user_avatar.dart`
(circle over `PeopleImage`: thumb ≤ radius 60, medium above, decoded at its
diameter; optional `placeholder`) · `place_image.dart` (place photos; its
thumb preview shares a real thumb's disk key) ·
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

`test/` — 105 test files plus `test/support/contrast.dart`.

---

## 4. Admin dashboard — `admin_dashboard/src/`

- `main.tsx` → `App.tsx` (55): login gate (`auth.ts`, localStorage + Bearer)
  then routes `/` Dashboard · `/analytics` · `/users` · `/coins` ·
  `/deletion-requests` · `/content` · `/locations` · `/support` · `/feedback` ·
  `/settings`.
- `api.ts` (356) — **all** backend calls + TS interfaces; `imageUrl()` helper;
  axios interceptor attaches the token and auto-logs-out on 401.
- `pages/`: `Locations.tsx` 909 (place CRUD + review approve/reject),
  `ContentManager.tsx` 482, `Users.tsx` 283, `Analytics.tsx` 280 (hand-built
  SVG charts, no charting dependency), `Support.tsx` 266, `Login.tsx` 203
  (emailed 6-digit code + password fallback), `Coins.tsx` 196,
  `Settings.tsx` 185, `Dashboard.tsx` 172 (real-time "Online Now" from WS
  presence, polls `/api/admin/stats` every 15 s), `DeletionRequests.tsx` 130,
  `Feedback.tsx` 288 (tester feedback inbox).
- `components/`: Layout, Sidebar, Topbar, Modal, ConfirmDialog, Toast
  (+ `toast-context.ts`), Charts (+ `chart-colors.ts`).
- `public/`: only the GoYo favicons and the apple-touch icon that `index.html`
  links.
- Backend `release_upload(url)` removes the replaced image on every
  replace/delete once no other row holds it — no orphaned uploads, and a
  highlight's spot keeps the photo they share.
- Styling in `src/index.css`.

---

## 5. Marketing website — `GoYo website/frontend/src/`

A Vite **multi-page** build, live at `goyonders.com` (Cloudflare, auto-deploys
on push to `main`). Seven HTML entries listed in `vite.config.js`
`build.rollupOptions.input`: `index` · `faq` · `how-it-works` · `about` ·
`privacy` · `terms` · `delete-account` (the last is required by Play's Data
safety form and must stay reachable without the app). Each entry mounts
`src/entries/*.jsx` → `src/pages/*Page.jsx`, wrapped in `pages/PageLayout.jsx`.

"Daylight journal" design (2026-09-27, `.claude/workflow/website-journal/`):
light only, **CSS written phone-first**. Every colour, radius, font, layer and
duration is a token in `styles/tokens.css`. Every entry renders inside
`components/Root.jsx`, which provides the self-hosted fonts and
`LazyMotion strict` + `MotionConfig reducedMotion="user"`. Use `m.*`, never
`motion.*`; eslint's `varsIgnorePattern` allows `m`.

**Prerendered, then hydrated** (2026-10-17, `.claude/workflow/website-premium/`).
- `npm run build` = `vite build && node scripts/prerender.mjs`. The script SSR-builds
  each page's own entry into `dist-ssr/` (deleted afterwards), `renderToString`s its
  default export into the empty `#root` of `dist/*.html`, and leaves heads untouched.
- Every entry is `export default mount(<Root>…</Root>)` (`lib/mount.js`): it hydrates
  when `#root` has markup and calls `createRoot` when it is empty (the dev server).
- **Render must be server-safe.** Browser globals belong only in effects, handlers and
  ref callbacks, and the first render must equal the server's. `useMediaQuery` and
  `usePrefersReducedMotion` are `false` until hydrated: never Motion's
  `useReducedMotion` for anything that changes rendered style. Size visible things
  from CSS, as Reveal does with `--reveal-travel`. `src/entries/server-render.test.js`
  renders all seven pages.
- `m.*` entrances ship at their `initial` pose. A `(scripting: none)` rule in
  `index.css` shows `[data-reveal]`, the hero lines, word reveals and the boarding
  pass to no-JS visitors.

The home page is `App.jsx`: Nav → Hero → WhyGoyo (four facts) → Showcase (five
chapters: explore, plan, XP, offline, Connect) → Features (four-card rail/bento) →
HomeFaq (five questions, picked by id from `lib/faq.js`) → Download (boarding pass,
plus a QR card from 1024px) → Footer → ChatBot.
- `components/StoryScroll.jsx` powers the Showcase and How it works: stacked
  chapters on phones, a pinned phone ≥1024.
- `Photo.jsx` / `DeviceFrame.jsx` (`Screen`) serve AVIF/WebP from
  `public/photos` and `public/screens`. Both sets are built by
  `scripts/optimize-images.mjs` from the gitignored `assets-src/`, with credits
  in `PHOTO_CREDITS.md`. Screen widths per capture live in `lib/screens.json`
  (never enlarged).
- `lib/faq.js` holds the FAQ, and `faq.test.js` pins `faq.html`'s JSON-LD to it.

Bot "Yondr": `components/bot/` with rule-based `lib/botBrain.js`. Its Three.js
avatar loads after the first interaction plus idle. Legal copy lives in
`lib/legalContent.js` as structured blocks, kept in wording-sync with the app's
`legal_pages.dart`.
`components/StoreBadges.jsx` holds the one `PLAY_STORE_URL` (GoYo is **live on Google
Play**; there is no App Store listing). It renders Google's official badge
(`public/badges/google-play.png`) and `IosNote` ("the iOS version is on its way").
The QR code `public/badges/google-play-qr.svg` encodes the same URL. **Copy rule:**
every claim must match the Play listing, and chat is "encrypted per conversation",
**never end-to-end**. The sharing card `public/og/goyo-card.jpg` is rendered by
`scripts/social-card.mjs`. `src/lib/seo.test.js` checks every head. Tests: vitest,
configured in its **own `vitest.config.js`**.
Docs: the design, plan and review records in `.claude/workflow/website-journal/`
(the redesign) and `.claude/workflow/website-motion/` (motion and in-phone demos).

⚠️ `vite.config.js` is parsed by `wrangler deploy` — keep it free of
`node:url` / `import.meta.url`, and never put test config in it, or every
deploy silently fails while the site keeps serving the last good build.

---

## 6. CI/CD

Six path-filtered GitHub Actions workflows in `.github/workflows/`:
`ci-backend` (pytest over an explicit file list **plus** `itinerary/` and
`knowledge/` — 923 tests, 8 of them Postgres-only; a new top-level `test_*.py`
must be added to that list by hand or it never runs) · `ci-flutter` (analyze +
1,095 tests + a debug APK compile) ·
`ci-admin` (tsc + eslint + build) · `ci-website` (lint + vitest + build) ·
`publish-backend` (multi-arch image → ghcr, on push to main and `v*` tags) ·
`cd` (GitHub Release on `v*` tags).

Runtime dependencies are pinned to an **exact closure including transitives** —
an unpinned `starlette` once floated to a release whose test client wanted a
different HTTP package and broke CI on unchanged code.

---

## 7. Known gotchas / current state

- **`create_all()` never adds a column.** It creates missing *tables* only. A
  model change without a matching guarded `ALTER TABLE` (`_ADDITIVE_COLUMNS`,
  main.py 1172) deploys cleanly and then fails on the first query. **This has taken
  production down once.** The block must run for Postgres, not only SQLite.
- **Android notification channel ids are a contract:** `connect` and
  `goyo_updates`, named in `backend/push_service.py` (`CHANNEL_CONNECT`,
  `CHANNEL_UPDATES`) and created in `MainActivity.kt` (the manifest's default
  channel is `connect`). Never rename one once shipped — a channel's settings
  belong to the user after creation, and a new id silently resets them.
- **Phone push needs `google-services.json`**, committed at
  `flutter_app/android/app/`. Without it `Firebase.initializeApp()` throws and
  `PushService` does nothing; the server side is equally inert while
  `GOYO_FCM_SERVICE_ACCOUNT_B64` is unset.
- **The Dockerfile's `*.py` glob does not match directories.** When
  `key_service.py` and later the `itinerary/` package were split out, the image
  shipped without them: container up, every worker dead on import, 502s. Add
  each new package directory to the Dockerfile explicitly.
- **One upload can belong to several rows.** A highlight picked from a spot
  stores the spot's own `/uploads/` path, so deleting the highlight with
  `delete_upload()` deleted the spot's photo (National Museum of Scotland,
  2026-10-04: original, `_md` and `_th` all 404). Content edits go through
  `release_upload(url)` after their commit; only account purge calls
  `delete_upload()` directly. A new image column must be added to
  `_upload_columns` (a test fails if an `*image_url` column is missing).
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
- `dev_sqlite.py` runs uvicorn **without reload**, bound to `127.0.0.1` only:
  restart it after every backend edit, and reach it from a phone over USB
  (`adb reverse`) or from the emulator (`10.0.2.2`), not over Wi-Fi. Module-level
  startup code (seed/backfill/migrations) runs once per start. Watch for an
  orphaned python holding port 8000.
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
- **A session token lives 30 days and the app counts itself signed in while
  it holds `user_email`.** Before `SessionGuard` (2026-10-15) nothing renewed a
  token or noticed a dead one. Testers who joined on 7 September were locked out
  of every account screen from 7–9 October, Home said "We couldn't reach GoYo",
  and only reinstalling helped. Anything new that gets a 401 must not treat it
  as offline. A 401 is the session (`LoadFailure.unauthorized`), and only
  SessionGuard decides it is over. `OfflineVisitQueue` defers a 401 rather than
  dropping the claim.
- **Personalisation reads the caller from the session token, never the body.**
  `/api/app/itinerary/plan` is not behind the ownership guard, so an email in
  the payload would let anyone plan against another traveller's learned tastes
  and read them back off the results. Guests plan fine, just unpersonalised.
- **Connect chat keys derive from `GOYO_KEY_WRAP_SECRET`,** which can never be
  rotated or lost, and `key_service.py` warns loudly while the dev default is
  in use.
