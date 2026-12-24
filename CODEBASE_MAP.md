# GoYo App — Codebase Map

> **Purpose:** Single-file orientation guide for any AI model or developer.
> Read this first to find any file, route, model, or feature without searching.
> Root: `O:\GoYo App` · Git repo (`main`, remote `github.com/iamjoyel/GoYo`, **private**)
> · Last verified: **2026-09-05** at commit `9702c65`; §2 (`main.py` anchors,
> counts, tables), §3's line counts, §4 and §6 refreshed **2026-10-18** at
> `9cb859b`, after the feedback platform and the support inbox; file lists in
> §1, §3 and §4 corrected **2026-10-15** after the codebase cleanup
> (`.claude/workflow/codebase-cleanup/`); §4 rewritten **2026-12-13** on
> `feat/case-support-panel`, after the Moderation Centre and panel roles.

GoYo is a travel app: explore places on a map, build multi-day road-trip
itineraries, earn XP/levels/coins by visiting spots, and meet fellow
travellers ("Connect"). Four components, one shared backend.

**Live:** the backend runs in production at `https://api.goyonders.com`, the
admin panel at `https://admin.goyonders.com` and the website at
`https://goyonders.com`. The phone app is **public on Google Play**
(production access approved 2026-10-15); the repo is at `1.0.0+43`. A fuller
prose reference (infrastructure, external services, every table) is published
as an artifact — this file is the *find-the-code* map.

---

## 1. Components at a glance

| Component | Path | Stack | Dev port | Entry point |
|---|---|---|---|---|
| Backend API | `backend/` | Python 3.13, FastAPI, SQLAlchemy 2, uvicorn | **8000** | `backend/main.py` (**11,541 lines**) + `backend/itinerary/` + `backend/knowledge/` |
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
- iOS release build: **`codemagic.yaml`** (repo root), workflow `ios-release`,
  started by hand in Codemagic: it builds on Codemagic's Macs with the same
  `--obfuscate`, `--split-debug-info` and version flags, and uploads to
  TestFlight only. The iOS-only settings live in `flutter_app/ios/Podfile`
  (permission_handler macros) and `flutter_app/ios/Runner/Runner.entitlements`
  (Sign in with Apple).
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
**46 tables, ~377 columns, 138 HTTP routes + 1 WebSocket.** Anchors are
approximate: grep the symbol before trusting a number, and refresh this table
after a structural change. It went 640 lines stale between 09-25 and 10-15,
and 986 more by 10-18 (the feedback platform and the support inbox).

| Lines (≈) | Section |
|---|---|
| 1–77 | Imports (incl. `key_service`, `knowledge_pipeline`, `place_signals`, `preferences`, `push_service`, `retention`, `itinerary.plan`), `load_dotenv()`, `GOYO_DATABASE_URL` |
| 78–113 | DB engine 78, `SessionLocal` 79, `Base` 80 |
| 114–217 | Sanitization & validation helpers: `sanitize_text` 114, `deep_sanitize` 127, validators |
| 218–466 | **Media storage backend** — R2 config 224, `_r2_client` 236, responsive image variants (`_store_variants` 297), `_check_image_bytes` (size, magic bytes, then the header's pixel count against `MAX_UPLOAD_PIXELS`, 25 MP, all before anything decodes; `upload_connect_image` runs it before OpenCV sees a byte), `save_upload_image` 318 (that check, re-encode, 1600 px downscale; `personal=True` stores `PERSONAL_MEDIA_CACHE_CONTROL`, 1 day, instead of a year immutable), `media_object_keys` (exact keys: original + `_md`/`_th`, or `voice/<id>.bin`), `_upload_columns` 403, `_upload_in_use` 416, `release_upload` 440 (queues a deletion job only when no other row holds the key); **durable media deletion** right after: `enqueue_media_deletion` (in the caller's transaction), `process_media_deletion_job` / `run_media_deletion_jobs` (worker: retries with backoff, 404 = done, then `cdn_purge.py`, per-job `pg_try_advisory_xact_lock(0x476F4D64, id)`), `account_media_state` (an account is fully purged only once its jobs are closed). Line numbers here predate that block |
| 467–538 | `OwnershipGuardMiddleware` — you must prove the email you claim to act as; logs why it refused (`_log_session_refusal`) |
| 539–614 | `SanitizationMiddleware` — sanitizes query/headers/cookies/JSON body; hardening headers on responses |
| **615–1231** | **SQLAlchemy models** (see table below); the newest are `SupportThread` 852 and `FeedbackEvent` 921 |
| 1232–1452 | Schema lock (`_begin_schema_lock` 1232 — Postgres advisory lock, one worker migrates at a time) → **guarded migrations** (`_ADDITIVE_COLUMNS` 1275, `_run_additive_migrations(conn, is_sqlite)` 1314: `ADD COLUMN IF NOT EXISTS` on Postgres, PRAGMA-driven for SQLite; the migration tests call this real loop) → `create_all` 1375 → `_end_schema_lock` 1451 |
| 1453–1521 | `AccessGuardMiddleware` — admin auth (an Active Admin whose session carries `amr: "otp"`, i.e. was signed in with the emailed code; `_token_amr`), innermost so CORS wraps its 401s; its refusals are audited through `_audit_limited`, one row per source (an IPv6 /64 counts as one) a minute. All three path-deciding layers (this, `OwnershipGuardMiddleware`, `SanitizationMiddleware`'s `/uploads` sandbox header) and `_log_session_refusal` read `_route_path(request)`, the ASGI scope's path, never `request.url.path`: Starlette built that from the Host header before 1.0.1, so `Host: x#` emptied it and skipped the admin gate |
| 1522–1555 | `MetricsMiddleware` 1522 — in-process live performance counters, and the 5xx count behind the error-burst alert (`_note_server_error`; an exception that escapes a route counts too); `public_docs_enabled` 1542 |
| 1556–1631 | `app = FastAPI` 1556, middleware stack (Access → Ownership → CORS → Sanitization → GZip → **RequestBodyGuard** → Metrics; the guard is pure ASGI and refuses urlencoded bodies (415) and any body over `MAX_REQUEST_BODY_BYTES`, 9 MB (413), before anything parses them), `/` 1570 names the service (API docs off unless `GOYO_PUBLIC_DOCS`), `/uploads` R2 redirect 1584 or local mount 1604, CORS (`_cors_origins_for`: the localhost 5173–5175 dev origins only with a SQLite database, a managed database admits just `GOYO_CORS_ORIGINS`; methods GET/POST/PUT/PATCH/DELETE, headers Authorization and Content-Type) |
| 1632–1917 | `get_db` 1632, `bearer_email` 1668, **`_log_session_refusal` 1680** (one WARNING line per path + reason a minute: expired Nd ago / revoked / other account / invalid / no token — never the token or address), `require_self` 1728, Pydantic schemas 1746, JWT config (`HS256`) 1803, token revocation (`_current_token_version` 1828, `_bump_token_version` 1855 — also deletes the account's `push_devices`) + session tokens (`create_session_token` 1878, **30-day `exp`, capped by the absolute session limit**: every token carries `auth_time`, a re-issue (refresh, logout, password change) carries it on and never resets it, a session ends `SESSION_MAX_DAYS` (180) after its sign-in and an admin's code-signed one `ADMIN_SESSION_HOURS` (12) after it, the latter unrefreshable; `_session_too_old`; `decode_session_token` 1890 refuses an over-age session whatever its `exp`). Above `_audit`: the alert block (`GOYO_ALERT_EMAIL`, `_alert`, capped per kind, on its own thread) — critical audit rows, admin sign-ins, `_audit_limited` floods, 5xx bursts |
| 1918–1949 | Sign-up tickets (30-min `typ:"signup"` JWT that `decode_session_token` refuses): `create_signup_ticket` 1918, `decode_signup_ticket` 1931 |
| 1950–1997 | Transactional email (Resend) 1950 + email-code admin login |
| 1998–2321 | Social sign-in (Google 1998, Apple 2010) verification and upsert; request schemas ~2102 |
| 2322–2392 | `seed_data` 2322 |
| 2393–2902 | **Auth routes:** login 2462 (refuses the Admin role: admins sign in with the emailed code), request-code 2503, verify-code 2580, reset-password 2621, logout 2666, **refresh 2730** (live token → fresh 30 days; row version FOR UPDATE; behind the `/api/auth` limiter), **admin login-email change** (`/api/admin/login-email/start` -> `verify-current` -> `confirm`: a code to the current mailbox, then one to the new, then the switch with every session revoked and no token back; pending rows in `admin_email_changes`, codes bound to admin + both addresses + stage), google 2817, apple 2827; password sign-up is **admin-only**: `register_user` (top of this block) is `POST /api/admin/users`, audited `user_create` (it was a public `/api/auth/register` until 2026-10-31) |
| 2903–2993 | Sign-up completion: send-code 2903, complete 2918 |
| 2994–3765 | **Admin routes:** upload 2994, coins 3001, stats 3041, analytics 3120, audit 3369 (+ `/audit/actions` 3402), users CRUD 3413–3484, maintenance 3485, deletion-requests 3502, content (highlights/destinations/config) 3521–3765 |
| 3766–4361 | **App/user routes:** home feed 3766, user get/put 3873/3897, username change 3950, notification prefs 3994, behaviour signals + learned profile (`record_generated_itinerary` 4019, `record_behaviour` 4121, `learned_profile` 4186, `/preference-profile` 4198), travel prefs 4238, referrals 4262, a traveller's support messages 4312–4361 |
| **4362–4743** | **Admin support inbox** — `_support_status_expr` 4362 (`COALESCE(status, 'Open')`, because `support_threads` rows are lazy), paged list 4410 (`counts`/`waiting` are whole-table), notices 4517, reply 4557, thread detail 4617, resolve/assign `PATCH` 4661 |
| **4744–5421** | **Tester feedback** — app submit 4773 (guests allowed; the account comes from the Bearer token only), admin triage board 4999 (`{items, total, page, page_size, counts, facets}`), bulk 5167, assignees 5201, `export.csv` 5240 (streamed, audited), detail 5355 (events, install history, advisory `suggested_priority`), `PATCH` 5397 |
| 5422–5621 | **Push devices** (register 5428, unregister 5487 — Bearer-only), login/device history 5514/5548, deletion request 5566, profile image 5592 |
| 5622–5846 | Places list cache (`_invalidate_places_cache` 5622; `_approved_places_body` 5626 is the shared 30 s in-process cache, with **ETag/304** and pagination), `/places` 5640, **`/places/fuzzy`** 5689 (typo-tolerant spot search over the same set, `fuzzy_search.py`), `/places/in-bounds` 5723, contribute a place 5740 |
| 5847–6400 | Geocode + area containment (Nominatim, polygon fetch, point-in-polygon), `/places/search` 6247, ratings 6357. **`geocode_area_candidates` 5847 is typo-tolerant** (Photon when Nominatim finds nothing; for text a traveller typed and sees resolved); **`geocode_exact_candidates` 5875 is Nominatim only** (silent lookups, e.g. profile address → country) |
| 6401–6449 | Gamification: XP & levels (`level_from_xp` 6406), check-in radius (150 m; 200 m for large-area categories) |
| 6450–6781 | **Coin economy** — constants 6450, HMAC sealing (`_seal_coin_row` 6504, `_seal_vault` 6536), global vault (`_get_vault` 6550, `_lock_vault` 6587), `_credit_wallet_from_vault` 6708, referral reward |
| 6782–7220 | Account deletion lifecycle (`_soft_delete_account` 6782 → `_restore_account` 6823 inside `restore_until`, else `_erase_deleted_account`; sign-in and the sweep decide under `_lock_deletion_record`, never "recycle"), `purge_personal_data` 6882 |
| 7221–7534 | Scheduled maintenance (voice-note expiry 7221, notification expiry 7247, `_claim_maintenance_slot` 7274, `recompute_place_signals` 7318), visit claiming 7454 |
| 7535–7740 | Progress 7535, visit photos 7540, saved places 7591, telemetry ingest 7691 |
| 7741–8140 | Categories 7741, admin categories 7747, admin places CRUD + review + audit 7844–~8074, place hours 8075 |
| **8141–8571** | **Itinerary HTTP adapter** — OSRM `get_route_info` 8143, `_PLAN_VENUE_BUDGET_S` 8203, `_plan_travel_fn` 8205, `_effective_preferences` 8276, `plan_itinerary` 8296; history (max 10/user) 8460–8571 |
| **8572–8843** | **Connect models** (13 tables; `IntroMessage` sits at 9009) + notification age constants 8802 + `PushDevice` 8807 |
| **8844–9008** | **Push sending** — `_load_push_sender` 8844, `_PUSH_SENDER` 8899, `_PUSH_POOL` 8905 (2 threads, off the request), `_push_to_devices` 8918, `_deliver_push` 8972 (prunes tokens FCM calls dead) |
| 9009–9108 | `IntroMessage` 9009, Connect `create_all` 9023 + column migrations (under the schema lock) |
| 9109–9472 | Moderation: language filter 9111, face check (`image_has_person` 9204), trust tuning 9264, opaque handles 9403–9444, like limits 9445, profile helpers |
| 9473–10221 | Connect profile CRUD 9473–9757, geocode/areas 9758, discovery 9851, search 9955, likes 10007, nearby 10055, full details 10104, report-message 10183 |
| 10222–10479 | Swipe + mutual matching 10230, undo 10328, intros 10357–10479 |
| 10480–10774 | Matches 10480, voice notes 10565 (a clip's key is `voice/<match id>-<uuid>.bin` and it attaches to one message of that chat only: `_voice_clip_is_free_for`; clips from before the match id was in the name still send once), chat 10621–10774 (edit 10716, delete 10746) |
| 10775–11037 | **Key custody** — `_master_key_for` 10775, master key 10811, chat keys 10824, moderation read `_readable_for_moderation` 10883; message like 10925; chat send 10953 |
| 11038–11262 | Reports & automated moderation 11038, block/unblock 11065–11174, report 11175, mesh reports 11217 |
| 9090–9341 | **Secure Nearby & safety models** (11 tables, below), just before the Connect `create_all` |
| 10508 | `_create_match` — the one place a match is created, with bell/push/WS; `connect_swipe` and "Add on Connect" both call it |
| 11567–13211 | **Secure Nearby & safety** — helpers (`_caller` Bearer-only, `_live_action`, `_nearby_eligible`, `_refuse_if_restricted`, `_restricted_subjects`, `_blocked_emails_ci`, `_client_time` UTC→local) · device keys + certificates 11787 · preferences + match keys 12038 · block sync 12133 (`block_hash`) · Connect mutes 12255 · safety reports 12302 (`_feed_safety_queue` for the old routes) · link consents 12543 · restrictions + appeals 12663 · admin queue / evidence view 12736 · admin actions 13020 · admin appeals 13148 |
| 13212–13348 | Notifications inbox, app-update notices |
| ≈13310–13390 | WebSocket manager `_ConnectWSManager` + `@app.websocket("/ws/connect/{email}")` 13349 (authenticates by its first frame, then reads that token again every `WS_RECHECK_S`, 60 s, and closes with 1008 on expiry, revocation or age) |
| ≈1289–1335 | **Trailheads models** (2026-11-11): `Trailhead` 1289, `HikingRoute` 1306 (`path` is JSON `[[lat, lon, ele\|null]]`, simplified to ≤ 2,000 points; climb and time NULL when no heights); `places.trailheads_enabled` is in `_ADDITIVE_COLUMNS` (NULL reads as off) |
| ≈2999–3110 | Trailhead/route request schemas (`TrailheadIn`/`TrailheadUpdate`/`RouteIn`/`RouteUpdate`/`RoutePreviewIn`; `RoutePoint` = `[Latitude, Longitude, finite ele\|null]`, 2–20,000 points, ~1.1 MB at most, inside the 2 MB JSON cap) and `_trailhead_out(th, routes, with_path_ele)` (admin shape with heights / app shape `[lat, lon]` at 6 dp) |
| ≈8010–8130 | **Share Place** (2026-11-22, `share_page.py`): `GET /api/app/places/{id}/share-link` (Bearer; 200 `{url}` only with a `place_visits` row for an approved spot, else 401/403/404), public `GET /api/app/places/shared/{token}` → `{id}`, `GET\|HEAD /p/{token}` (the share page: escaped OG/Twitter tags, its own hash-pinned CSP, `_md.webp` photo; unknown token = generic 404 page), `/.well-known/assetlinks.json` (`GOYO_ANDROID_APP_LINKS`, `[]` unset) and `/.well-known/apple-app-site-association` (`GOYO_IOS_TEAM_ID`, 404 unset). The token is an HMAC of the place id (`GOYO_SHARE_LINK_SECRET`, else derived from the JWT secret; rotating breaks sent links), resolved through `_SHARE_INDEX`, rebuilt with the approved-places cache |
| ≈9008 | **`GET /api/app/places/{id}/trailheads`** `get_place_trailheads` — the hours route's visibility; `{"trailheads": []}` when the switch is off; recommended first, primary route first |
| ≈9590–9905 | **Admin trailheads** (`GET`/`POST /api/admin/places/{id}/trailheads`, `PUT`/`DELETE /api/admin/trailheads/{id}`; first is recommended, recommending is exclusive, deleting promotes the next) and **hiking routes** (`POST /api/admin/trailheads/{id}/routes`, `PUT`/`DELETE /api/admin/routes/{id}`, stateless `POST /api/admin/routes/preview` and `POST /api/admin/trailheads/{id}/routes/osm-preview`, which answers `{reason}` with a 200 when no path is found). `_trails_http_get` 9725 is the network seam (Overpass POSTed as form data, Open-Meteo GET, every failure None; tests monkeypatch it). None of these writes `places.latitude`/`longitude`, and check-in (`claim_place_visit`) is untouched |
| 11442–11541 | `backfill_coin_economy` 11442, startup calls (under the schema lock, 11524), `uvicorn.run` on 8000 |

**Route prefixes:** `/api/auth/*` · `/api/admin/*` · `/api/app/*` ·
`/api/connect/*` · `/api/nearby/*` · `/api/moderation/*` · `/ws/connect/{email}` · `/uploads/{key}`.
(The rows above 9090 are as anchored on 10-18; everything after the Nearby models moved down by ~270 lines and the
Secure Nearby block added ~1,650 — main.py is 13,491 lines, 164 HTTP routes, 57 tables after PR 1 of Secure Nearby.)

### Cases, GoYo Chat Support and admin roles (case-support, 2026-12-06)

Anchored on the `feat/case-support` branch, when main.py was 22,309 lines with
225 HTTP routes and 72 tables. A photo report **is** a case: there is no second
reports table. The design and the task list are in `.claude/workflow/case-support/`.

| Line (≈) | Symbol |
|---|---|
| 255–290 | Reserved names: `_RESERVED_NAME_LETTERS`, `reserved_name(*parts)` (NFKC, casefold, lookalikes, letters only, substring), `RESERVED_NAME_COPY`. Used by `validate_username`, `signup_complete`, the profile PUT and the Connect profile setter, refusing only a NEW reserved name |
| 700 | `_store_case_file`: magic bytes and pixel cap, re-encode (metadata goes), `key_service.seal_file`, `evidence/<uuid>.bin` (R2) or `private_uploads/` (local, never mounted); `serve_upload` 404s `evidence/` |
| 2190–2330 | Models `ReportCategory` (the six shipped keys never renamed; `hides_photo` replaced `PHOTO_REPORT_HIDING_REASONS`), `SupportConversation` (one per case and party, `ref` is the app's only name for it), `CaseFile`, `CaseEvent` (the timeline), `InternalNote`, `SupportIdentity` (sender names). New `photo_reports` columns: `case_ref` (GY-XXXXXX, partial unique index), `description`, `client_ref`, `owner_id`, `status`, `priority`, `assignee_email`, `duplicate_of`, `updated_at`, `solved_at`. Read status and priority only through `_case_status_expr` / `_case_priority_expr` |
| 2730–2790 | `_LATE_ADDITIVE_COLUMNS` (`moderation_actions.case_id`, applied after the second `create_all`) and `_ADDITIVE_PARTIAL_UNIQUE_INDEXES` |
| 3536–3560 | `ADMIN_ROLE_REFUSAL`, `admin_role_of`, `require_perm(perm)` (a 403, never a 401: the panel signs out on a 401). AccessGuard decides the areas a role may enter (`admin_roles.allows`); `require_perm` is the finer rule. `backend/admin_roles.py` holds the matrix; NULL `admin_role` on an Admin means Super Admin |
| 6555–6615 | `_super_admin_count` (rows locked), `PUT /api/admin/users/{id}/admin-role`, `GET /api/admin/me`. A new promotion to Admin starts Read-only |
| 7645–7720 | Case files: `POST`/`GET /api/app/support/files`, `POST`/`GET /api/admin/support/files` (evidence needs `evidence.view`; each admin's first look in an hour is a timeline event) |
| 7727–8060 | **App support conversations**: `GENERAL_REF` ("general" = the old thread), `_post_support_message` (the one writer for new messages: bell row, push and socket after the commit, never the text; a traveller writing again reopens a resolved general thread), `GET /api/app/support/conversations`, `GET`/`POST …/{ref}/messages`, `POST …/{ref}/appeal`. The legacy `GET /api/app/support/messages/{email}` also returns case messages, each prefixed `[Report GY-…]`, for builds 1.0.5 and earlier |
| 8104–8300 | Admin Support list: groups by (address, conversation). **`kind` defaults to general** (the old panel keys rows by address); `kind=all` or `case` lists case conversations; `waiting` and `counts` follow `kind` |
| 8450–8560 | Admin case conversations: `GET`/`PATCH /api/admin/support/conversations/{id}`, `…/messages`, `…/notes`, `POST /api/admin/support/notes/{email}` (general-thread notes, by account id); all above the `{email}` routes |
| 11900 | `_delete_case_children(db, case_ids)`: files, both conversations and their messages, notes, timeline and their bell rows; actions keep standing without the link. Used by `purge_personal_data` (which also takes the person's side of cases about their photos and blanks `owner_id`) and by `retention.py`'s photo_reports policy |
| 12533–12680 | Sweeps in `run_deletion_maintenance`: `expire_case_files` (7 days after the case's `solved_at` or the general thread's `resolved_at`, and each file a week old itself; per-case row lock), `sweep_unclaimed_case_files` (24 h), `sweep_orphaned_case_objects` (R2 only) |
| 13374–13700 | Case constants (`CASE_STATUSES`, `CASE_STATUS_LABELS` is what travellers read, `CASE_FILE_KEEP_DAYS` = 7), `seed_case_defaults` (insert-only, at startup), `_claim_case_files`, `report_visit_photo` (opens the case, the reporter's conversation and its receipt message; `client_ref` makes a retry safe; the old `{reason}` body still works), `GET /api/app/report-categories` |
| 13926–14790 | **Moderation Centre**: `_set_case_status` (solving sets `solved_at` and `closed_at`, resolves both conversations; reopening undoes it), `GET /api/admin/cases` (+ `/attention` for the bell), `GET`/`PATCH /api/admin/cases/{id}`, `…/notes`, `…/photo` (keep / hide / restore (from hidden only) / remove), `…/account-action`, `…/duplicate`, `…/messages` |
| `# ── the inbox` | `GET /api/admin/inbox`: one ordered list over general support threads, photo cases, Safety reports, appeals and held photos. One reader per kind (`_INBOX_READERS`), each ordered the same way, then merged, so a page is exact. A role is told only of kinds whose GET it may open (`INBOX_KINDS`). `todo` is urgent or waiting; what is in hand is in the other views. `_aware_iso` puts the zone on each kind's stamps: cases and photos are written with utcnow(), the rest with now() |
| `# ── the bell` | `GET /api/admin/attention` and `POST …/seen`. The number is `_inbox_todo_count` plus feedback and deletions, so it always equals the page it opens. `since_seen` counts what arrived since this admin's last look by the same condition as the figure beside it; a group a role could not open is **absent, not zero**. `seen` counts against the previous mark and stores the new one after |
| `# ── Saved replies` | `GET/POST/PATCH/DELETE /api/admin/saved-replies`; `{name}` is filled in by the panel. Changing them needs `settings.moderation` |
| `_settle_unread` | Resolving marks read what the admin had on screen (`read_to`), so a "Thank you!" does not wait for a reply for ever and a message landing at that moment still does |
| 14791–14990 | Report categories and sender names (`/api/admin/report-categories`, `/api/admin/support-identities`; written by Super Admins only, never deleted) |
| 20229–20245 | `_refuse_unless_may_lift` (lifting a suspension needs `account.suspend`), `_refuse_if_photos_restricted` (spot photo add/replace) |
| 21689 | `_issue_moderation_action`: shared by the Safety page and the case account action; `photos_restricted` is a new `ACTION_KINDS` entry |

`_close_photo_reports` records `owner_id` before letting go of a photo, so a
case from before cases can still reach its owner; the owner's purge passes
`keep_owner=False`. Push kind `support` is in `push_service.py`; byte sealing
(`seal_file`/`open_file`) is in `key_service.py`. Tests: `test_cases.py`,
`test_case_files.py`, `test_support_conversations.py`, `test_admin_roles.py`,
`test_admin_role_routes.py`.

### Group chat (social-travel PR 1, 2026-12-23)

The app's side is in §3 under the same name. Trip sharing is below. Design and plan: `.claude/workflow/social-travel/`. In `main.py` every
part is a section headed `# ── Groups: …`; find them by that, not by line.

| Section | What is there |
|---|---|
| tables | `ConnectGroup`, `…Member` (one row per person per group for good), `…Key` (one per version), `…Message` (`kind="system"`: `text` is an event code, `subject_id` whom it is about), `…MessageLike`, `…Action` (counts the daily limits, swept after 30 days). `safety_reports.group_id` |
| who may see one | `_group_caller` then `_group_for(db, uid, ref, need=, lock=)`: every route starts with these. Anything not yours is one plain 404. `_lock_group` before a change; `_people` is the only way a person is described to others |
| telling people | `_group_event`, `_group_notify_message`, `_group_notify_invited`: call them after the commit, with values and not rows. They run after the answer on `_GROUP_NOTICE_POOLS`, one thread per half of the groups, which is what keeps a group's notices in order |
| making one · inviting · answering · leaving, removing, roles · details | `/api/connect/groups` and below. `_ensure_admin`, `_end_membership` (raises `key_version`), `_erase_group` |
| when an account goes or comes back | `_groups_follow_account` (after the commit of a deletion, suspension or restore), `give_groups_an_admin` and `erase_closed_groups` (daily sweep; 30 days after closing), `_erase_from_groups` (inside `purge_personal_data`) |
| keys · messages · reports | `_group_keys`, `_group_text` (opens and judges what is sent), `_group_message_out` (one viewer's version: needs their `first_message_id` and blocks), `_file_group_report` |
| `# ── Admin: a reported group` | `POST /api/admin/safety/groups/{id}/reset-name`, `/reset-photo`, `/close` with a report about that group and a reason (`account.restrict`). `_moderate_group` saves the audit row in the same commit, and refuses (409) when `shown` is no longer what is there. The chat gets a line about nobody: `goyo_renamed`, `goyo_photo_removed`, `goyo_closed`. The report's detail has `group`, without name and photo for whoever may not view evidence. In the panel: `GroupPanel` in `Safety.tsx` |

- `backend/social/groups.py` is pure: roles, status moves, limits, names. It has
  its own `COPY` line in the Dockerfile.
- **Locks, in this order:** account, then group. Nothing that takes `_PAIR_LOCK`
  may have queried before it waits, or it holds a connection meanwhile.
- **Who counts as in a group** is `_takes_part()`: the account is Active and not
  under 18. Never write `User.status == "Active"` in group code.
- **A block** takes back the blocker's open invitations to that person
  (`_uninvite_blocked`, called by both routes that write a `ConnectBlock`).
- **The key is the server's**, one per version, wrapped with
  `key_service.wrap_group_key`. Recoverable, NOT end-to-end, like one-to-one.
- A newcomer sees nothing from before `first_message_id`, and no
  `reply_to_id` that points there.
- Whoever blocked somebody sees a placeholder; nothing differs for the blocked.
- **Older apps:** pushes say `type: "intro"` plus `kind` and `ref`; bell rows are
  `type: "admin"` plus `kind`; live events are `group_message`,
  `group_message_changed`, `group_changed`, `group_invite`, never `message`.
  `group_message` says `quiet` when this member muted the group. Every
  connection is first told `ready`, so that a page reads again.
- In tests, `conftest.py` runs the notices inline.
- **A kept chat** (chat-followups, 2026-12-24): whoever leaves or is removed
  keeps the chat to read, up to the line that says so. `_end_membership` stores
  `last_message_id`, `last_key_version` and `left_name` on their row, and
  `_keeps_group(mine)` is the one question. Only `need="reader"` (messages, keys,
  reports) and `need="kept"` (`DELETE …/{ref}/kept`) let them in; any other route
  answers 404. They are told nothing of how the group is now: no name, photo,
  people, likes, or what a message says since it was changed (`changed_after`).
  It ends when they delete it, join again, or the group is closed.
- The last to leave sets `emptied_at`; `erase_closed_groups` erases the group 30
  days later, `connect_group_delete_kept` at once with the last kept copy.
- Mutes: a muted chat or group gets no bell row and no push, and its live event
  says `quiet`. `connect_mute` takes `hours` (none = until ended); matches carry
  `muted`.

### Shared trips (social-travel PR 2, 2026-12-23)

A trip is shared as a copy that never changes, into one-to-one
chats and groups, and can be taken back from each. Every part in `main.py` is a
section headed `# ── Shared trips: …`; the lines are of the commit that added this.

| Lines | Section | What is there |
|---|---|---|
| 17085–17152 | tables | `SharedTrip` (owner, card columns, `copy_json` up to 256 KB), `SharedTripTarget` (one per chat or group it went to; `revoked_at` = stopped there). `shared_trip_id` on both kinds of message: a plain number, which may outlive the trip |
| 22870–22938 | the card in chat | `_open_trips` is the one rule for "can be opened from here"; `_trip_cards` (one query a page), `_with_trip` adds the `trip` key to a message |
| 22939–23242 | sharing | `POST /api/connect/trips`: 1 to 10 chats, all or none, safe to retry by `client_id`. Each chat gets an ordinary message through its own send route's checks. `_lock_matches`, `_trip_copy` (slow: no lock and no connection held) |
| 23243–23399 | opening and stopping | `GET /api/connect/trips/{ref}`; `DELETE /api/connect/trips/{ref}/targets/{chat\|group}/{message_id}` (needs the session only). Deleting the message stops it too (`_stop_trip`) |
| 23400–23440 | what a report holds | `_trip_evidence`: title, destination, day themes and the names of the stops, read from the trip and not from its card, so stopping first is no way out. Stored by `_feed_safety_queue(trip=)` as evidence of kind `shared_trip`, beside the words. `POST /api/connect/report-message` takes an optional `message_id` for it |
| 23441–23536 | erasing | `_erase_trip_targets` (a chat or group goes), `_erase_trips_of` (the account goes, inside `purge_personal_data`), `erase_unshared_trips` (daily sweep: sent nowhere any more, or stopped everywhere 30 days ago; `shared_trips_erased`) |
| 20788 | groups: telling people | `_connect_notify_request`: the nameless notice of a like that is no match yet, one open bell row and one push in 6 hours (`connect_profiles.request_pushed_at`). `_waiting_likes` (19093) decides who counts |
| 20297, 20340 | one-to-one chat | `_chat_notify_message` (new) and `_chat_notify_changed` (edited, deleted, liked, trip stopped) |

- **Links for outside GoYo** (chat-followups, 2026-12-24; section `# ── Shared
  trips: links to send outside GoYo`): `SharedTripLink` makes a trip of its own
  that went to no chat, `SharedTripLinkOpener` is who opened it or asked by it.
  `/api/connect/trip-links`: make, list, stop, `/open`, `/ask`. `_trip_link` has
  the rule: connected with the owner opens it, anybody else sees a first name and
  a photo, and every other case is one 404. Asking is a like
  (`_connect_if_both_asked` for two who asked each other); the `match` it leads to
  carries `trip_ref`. 30 days, erased 30 days after it ended. `POST
  /api/connect/trips/{ref}/report` is for whoever came by a link.
- `GET /t/{token}` (`share_page.render_trip_page`) is the same page for every
  token and asks the database nothing. The website's Worker must pass `/t/*` to
  the API as it does `/p/*` (`wrangler.jsonc`), or links show the website's 404.
- `backend/social/shared_trip.py` is pure and builds the copy from a list of
  allowed fields, so what the planner adds later stays private. The stay is
  hidden unless the sender includes it.
- **Locks, in this order:** address, account, matches, groups; rows of a chat
  or group only under its lock, except by the sweep. That takes none of the first four, and passes
  over a target that somebody else holds.
- **Older apps:** a trip's push and bell row are `message` plus `kind: "trip"`; a
  like's push is `type: "intro"` and its bell row `type: "admin"`, both plus
  `kind: "connection_request"`; the live event `message_changed` is new, and
  carries numbers only.
- Tests: `test_shared_trips_api.py`, `test_trip_links.py`, `test_connect_request_notice.py`,
  `social/test_shared_trip.py`.

### Tables (81)

Defined 615–1231, 8572–9022 and 9090–9341. Grouped by domain:

- **Identity** `users` `login_codes` `login_events` `push_devices`
  `deletion_requests` `deleted_accounts` `media_deletion_jobs` `referrals` `audit_logs`
- **Places** `places` `place_hours` `categories` `saved_places` `place_visits`
  `place_ratings` `visit_photos` `trailheads` `hiking_routes`
- **Itineraries & learning** `generated_itineraries` `itinerary_items`
  `saved_itineraries` `behaviour_events` `user_preference_profiles`
- **Destination knowledge** `place_external_sources` `place_import_candidates`
  `destination_knowledge`
- **Connect** `connect_profiles` `connect_swipes` `connect_matches`
  `connect_intros` `connect_messages` `connect_message_likes`
  `connect_master_keys` `connect_chat_keys` `connect_notifications`
  `connect_blocks` `connect_reports` `connect_image_hashes` `mesh_reports`
  `connect_groups` `connect_group_members` `connect_group_keys`
  `connect_group_messages` `connect_group_message_likes` `connect_group_actions`
  `shared_trips` `shared_trip_targets` `shared_trip_links`
  `shared_trip_link_openers`
- **Secure Nearby & safety** `nearby_device_keys` `nearby_key_challenges`
  `nearby_preferences` `nearby_blocks` `connect_mutes` `nearby_link_consents`
  `safety_reports` (allegations) `safety_evidence` (wrapped at rest, `purge_after`)
  `risk_signals` (automated indicators) `moderation_actions` (decisions)
  `moderation_appeals` (one per action)
- **Coins** `user_coins` (`seal_version` 2 = sealed over the account) `global_vault`
- **Ownership** `ownership_reviews` (quarantined legacy rows: their address and
  reason, for the owner) `address_events` (an address taken or released). The 11
  OWNED tables (saved trips, places, visits, photos, ratings, wallets, built
  itineraries, behaviour, profiles, login events, feedback) carry `user_id` +
  `owner_state`; every address column is classified in `ACCOUNT_EMAIL_COLUMNS`
- **Content & ops** `highlights` `destinations` `app_config`
  `support_messages` `support_threads` (lazy: no row = Open, unassigned)
- **Cases & support (2026-12-06)** `photo_reports` (the case) `report_categories`
  `support_conversations` `case_files` `case_events` `internal_notes` `support_identities`
  `app_feedback` `feedback_events` (per-item triage history) `telemetry_events`
- **Inbox (2026-12-24)** `support_saved_replies` (title, text, order)
- **Admin bell (2026-12-24)** `admin_bell_seen` — one row per admin, keyed by
  `users.id` (never the address: an admin may change the one they sign in
  with). Each mark is the highest **id** that source had reached, never a
  timestamp: these tables disagree about local vs UTC and carry no zone
  marker, so a time comparison would pass on the UTC VM and be wrong by the
  developer's own offset. NULL = never opened, read as "we cannot say"

### `backend/itinerary/` — the planning pipeline (17 modules)

`requirements` → `discovery` → `enrichment` → `filtering` → `scoring` →
`routing` (day clustering + within-day order) → `scheduling` (real timeline) →
`validation` → `repair`, composed by `plan.py` (1,459 lines — the only module
that wires the stages together). Supporting: `hours` (weekly opening hours),
`weather` (Open-Meteo + suitability), `osm_venues` (Overpass, meal venues only,
with their raw `wheelchair`/`diet:*` tags), `needs` (what wheelchair, no long
walks and diet needs can be checked against; an untagged venue is unknown,
never a yes; every stated need gets a `summary.needs` verdict),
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

### `backend/trails/` — hiking routes (5 modules, pure)

`geometry` (haversine length, Douglas-Peucker to ≤ 2,000 points, resampling, climb with a 2 m
hysteresis) · `timing` (4.5 km/h + Naismith 10 min per 100 m, × terrain 1.0/1.2/1.5; None when
the climb is unknown) · `elevation` (Open-Meteo, batches of 100, any failure None; GPX heights
used when every point has one) · `osm_path` (Overpass foot graph + Dijkstra, named failure
reasons) · `summary.summarise` (the one place a route's stored path and stats are worked out).
Same rules as `itinerary/`: no FastAPI/SQLAlchemy/Pydantic, never imports main.py, the network
arrives as an injected `http_get`. Own Dockerfile COPY; `trails/` is on the CI pytest line.
API tests: `test_trailheads_api.py`, `test_trailhead_routes_api.py`.

### Other backend modules

`share_page.py` (Share Place: the HMAC share token, the share page HTML and its CSP, the media URL rule, assetlinks/AASA bodies; pure; tests `test_share_page.py`, routes in `test_share_place.py`) · `account_ownership.py` (the evidence-only ownership backfill: a legacy row is
assigned to the account holding its address only on proof, otherwise quarantined for
good; pure, models passed in) · `key_service.py` (chat-key and report-evidence
wrapping) · `nearby_ca.py` (Nearby
certificate authority: strict TLV codec, 14-day certificates naming keys only, both
proofs of possession, small-order/non-canonical key refusal; fails closed without
`GOYO_NEARBY_CA_SEED`+`GOYO_NEARBY_POP_SEED`; pure) · `safety_evidence.py` (parses and
verifies the signed GoYoMsg/2 / GoYoReq/2 envelopes and GoYoLink/2 consents; pure) · `fuzzy_search.py` (typo-tolerant word
matching for spot search: exact > prefix > Elasticsearch-AUTO edit budget, pure) ·
`animated_images.py` (GIF / animated WebP / APNG rebuilt from clean frames: timing, loop, transparency only; 300 frames, 25 MP decoded; `foreign_blocks` lists non-picture blocks; pure Pillow) · `reprocess_animations.py` (dry-run-by-default replacement of stored animations that still carry metadata: new key, rows moved, old key released) ·
`place_signals.py` (honest derived
place attributes) · `preferences.py` (behaviour → profile fold; **not saving is
neutral, never negative**) · `retention.py` (8 policies; a `push_devices` row
goes 60 days after its `last_seen_at`) · `push_service.py` (FCM HTTP v1 message
builder + reply classifier; pure like `retention.py`/`preferences.py` — no
FastAPI, SQLAlchemy or Pydantic, never imports main.py, the network arrives as
an injected `post`) · `knowledge_pipeline.py`
· `seed_admin.py` · `dev_sqlite.py` (the local entry point) ·
`backfill_image_variants.py` (re-runnable R2 variant backfill), `reconcile_media.py` (read-only report of bucket objects no row references; deletes nothing), `erasure_leftovers_check.py` (read-only report of rows an account erase missed, and erases that never ran; prints record ids, no addresses), `cdn_purge.py` (Cloudflare purge-by-URL, off unless `GOYO_CF_ZONE_ID` + `GOYO_CF_PURGE_TOKEN`). Tests: 47 files —
29 in `backend/` (every one listed in `ci-backend.yml`), 15 in
`backend/itinerary/`, 3 in `backend/knowledge/`. Secure Nearby added 10 more to the CI list
plus `test_support_nearby.py` (shared set-up, no tests; per-file `keyring()` so files
never collide in CI's one shared database). The byte contract with the app is pinned by
`flutter_app/test/fixtures/nearby_wire_vectors.json`, regenerated from
`test_nearby_certs.build_vectors()`.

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
- **The address is not the owner.** Session tokens carry `uid` + `es`
  (`users.email_since`); a token earned by an earlier holder of an address is
  refused (`_token_fits_account`). OWNED rows are read by `user_id`
  (`_require_account_id`, `require_owner`, `_owned`). Taking an address
  (`_claim_address`) is refused while anything is still attached to it, and every
  write naming an address holds its advisory lock shared (`_guard_address_writes`,
  a `before_flush` listener on `SessionLocal`). A rename (`_move_account_email`)
  moves the MOVED columns and is gated by `account_cutover_status`. Design:
  `.claude/workflow/account-id-ownership/`.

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
mutation · `/uploads/*` `immutable, max-age=1y` (UUID filenames; personal photos stored since 2026-11-20 carry `max-age=86400` on the object) · categories
`max-age=300` · OSRM legs memoised in `_ROUTE_CACHE` (2000-entry FIFO) ·
`WEB_CONCURRENCY=N` workers.

---

## 3. Flutter app — `flutter_app/lib/`

Pages (root of `lib/`), largest first:

| File | Lines | What it is |
|---|---|---|
| `connect_page.dart` | 6314 | Traveller matching: discover/swipe, intros, matches, encrypted chat (largest file) |
| `saved_page.dart` | 3885 | Itinerary tab + saved-places grid: day timeline, drag-reorder, travel badges |
| `explore_page.dart` | 3854 | Map explore (flutter_map, OSM tiles), token-prefix search refined by the server's typo-tolerant `/places/fuzzy` (prefix matches always shown, typos added), category chips, min-rating filter, live GPS puck; past the map's floor (zoom 4) the map and the **globe are one Earth** (2026-12-07, `widgets/globe_view.dart`): a pointer `Listener` round the map feeds `PinchPastFloor`, and once `GlobeAssets.readyFor` the floor the Earth surface takes over from the map's own picture (`takeOver`/`pinchTo`/`settle`); at the floor `_onGlobeFloor` moves the map exactly under the surface (`_moveMapForGlobe`, guarded) and the surface stays over it until `MapTileWatch` (the TileLayer's `tileBuilder`) says the map's tiles have landed, 800 ms at most; `_onMapEvent` (MapOptions.onMapEvent) flies the surface to any `mapController` move (`_flyGlobeTo`, then `_mapGoOn` to the target zoom), so search, deep links, Share Place, my location and fit-all need no globe code of their own; light status-bar icons only where `showsSpaceAlong`; the map's long press does nothing while the surface is engaged or up; pins at the floor are chosen at the floor exactly, so the map and the surface leave out the same hidden ones (`services/pin_overlap.dart`) |
| `home_page.dart` | 2469 | Home feed: highlights, upcoming-trip card, top destinations |
| `itinerary_wizard.dart` | 2168 | 8-question trip builder |
| `personal_info_page.dart` | 1085 | Edit personal data |
| `main.dart` | 1156 | Entry, `GoYoApp`, `MainScreen` IndexedStack (Home · Explore · Connect · Profile, or `LoginPage` signed out; Saved/itinerary are overlays) + `_LiquidGlassNavBar` |
| `app_theme.dart` | 1027 | **Design tokens** — `GoYoRadius`, `GoYoMotion`, `GoYoType`, `GoYoLayout`, palette, `ThemeController` |
| `signup_flow_page.dart` | 895 | 4-step sign-up (name → dob → gender → email code + Terms tick) |
| `itinerary_map_page.dart` | 833 | "Full" view: OSRM polylines, start/end pins, Google Maps hand-off |
| `support_chat_page.dart` | 1371 | **One support conversation** (case-support): the case card, bubbles credited by the server's `sender_name`, centred `status` lines, `CaseImage` attachments, the composer, the owner's action and Appeal, and a 10 s `ForegroundPoller` merging by `key` |
| `photo_report_page.dart` | 707 | **Report a photo** (case-support): reason, note, up to five pictures, then the in-page receipt. Becomes one of three receipts — case, case-with-no-conversation, or already-reported |
| `support_inbox_page.dart` | 394 | **The conversations list** (case-support): general thread first, then reports headed by their spot. With only the general thread it replaces itself with the chat |
| `trailhead_map_page.dart` | 375 | **Hiking route map** (2026-11-11): behind the Trailhead card's View Routes / thumbnail, pushed over the spot sheet; route polyline (dotted straight line with no route), start/spot/You markers, route chips, live position (`followPositionAfter`: a slow first fix still follows the stream, only a refusal stops it), Maps hand-off to the trailhead |
| `profile_page.dart` | 957 | Profile hub, XP/level; a dot on Get help when support has written back (`supportClient`, its own seam — an unknown count draws no dot) |
| `login_page.dart` | 638 | Social sign-in only (Google on Android, +Apple on iOS) + passkey shortcut |
| `nearby_mesh_page.dart` | 532 | Offline Nearby: Conversations + Nearby now (one row per person), Blocked; Diagnostics in debug builds only |
| `login_security_page.dart` | 468 | Device/login history |
| `legal_pages.dart` | 462 | Privacy Policy + Terms |
| `help_page.dart` | 276 | FAQ, then a row into `SupportInboxPage`. The hand-rolled thread and `/api/app/support/messages` are gone (case-support, 2026-12-15); `HelpPage(draft:)` still works and now goes straight to the chat with the words in the box |
| `connect_search_page.dart` | 366 | Traveller search |
| `refer_friend_page.dart` | 286 | Referral codes |
| `travel_preferences_page.dart` | 258 | Pace/interest preferences feeding the planner |
| `nearby_chat_page.dart` | 261 | 1:1 offline chat with one person (a `MeshConversation`), reach subtitle, "Waiting to send" |
| `account_settings_page.dart` | 237 | Username change, deletion request, "Clear map cache" |
| `blocked_travellers_page.dart` | 223 | Block list |
| `notification_settings_page.dart` | 213 | Notification toggles; says so when Android is blocking GoYo's notifications |
| `nearby_broadcast_page.dart` | 192 | Mesh broadcast |
| `api_config.dart` | — | Backend base URL + `mediaUrl()`; `mediaPath()` canonicalises a stored media URL (own-host absolute → `/uploads/<key>`) so the thumb variant applies |
| `coming_soon_page.dart` | — | "Coming soon" stub, opened by a manual (admin-listed) Home destination card |

`lib/services/` (67 files) — the ones worth knowing:
`support_service.dart` (634 — **every call GoYo Chat Support makes**: the
wire types, `conversations`/`messages`/`send`/`appeal`/`reportCategories`/
`uploadFile`, and `kCaseFileMaxBytes` beside the route that enforces it. Only
an ABSENT `from` is the traveller's own message; a file with no ref is dropped
rather than drawn as a tile that can only fail) · `case_file_cache.dart` (145
— evidence bytes, **memory only and never on disk**: the server seals them and
sends `private, no-store`. Bounded by refs AND bytes, cleared through
`AccountCaches`, and a fetch still in flight across a `clear()` does not store
its answer) · `report_categories.dart` (the admins' reason list, falling back
to the shipped six; an unknown key wears the neutral flag, never spam's icon) ·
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
chat history; v5 gives every message a `msg_id` + `pending` flag, unique per
person, and implements the `MeshHistory` seam) · `connect_crypto.dart` (chat
keys + biometric gate, **1-hour** unlock window) · `connect_service.dart` ·
`server_time.dart` (the single place server timestamps are parsed) ·
`app_icon_service.dart` (theme-matched launcher icon; swap deferred to
`paused`) · `mesh_*.dart` (7 files: service, conversations, crypto, frames,
routes, blocks, report queue). **Nearby keys a person by node id** (the hash of
the persisted X25519 key), never a Bluetooth id: `mesh_conversations.dart`
holds `MeshConversation` (one per person, direct and routed messages merged by
id, pending until they can go) and `nearbyNow()` (one row per person).
`mesh_service.dart` keeps links internal (`c:`/`p:` by radio role, ordered
inbox per link), suspends on Bluetooth off and resumes on on, and drops a link
whose write fails or times out; its radio sits behind `MeshLinkIO` so
`test/mesh_service_harness_test.dart` runs fake phones · `auth_service.dart` · `auth_config.dart` · `passkey_store.dart`
· `coin_vault.dart` · `telemetry_service.dart` · `travel_prefs.dart` ·
`voice_note_service.dart` · `message_filter.dart` ·
`proximity_alert_service.dart` (buzz within 100 m of a spot scheduled for
*today*) · `app_sync.dart` (cross-tab change signals — the tabs live in an
`IndexedStack`, so each page's `initState` runs once and would otherwise go
stale; `ProgressSync.refresh(email, maxAge)` is the one deduped `/progress`
fetch Explore and Profile share; saved spots have no signal — the store
notifies) · `share_links.dart` (Share Place: `placeTokenFromUri` accepts only `https://goyonders.com/p/<16 chars>`; `fetchShareLink` for the sheet's Share; `ShareLinkRouter` reads app_links' stream ONLY, since it already carries the launch link, then `ExploreFocus.openPlace` + `AppRouting.openTab = explore`, handled before the guest check) · `app_routing.dart` (one-shot notification-tap intents;
`openFromNotification` is the one notification → destination mapping for both
the bell and a push tap, returning a `NotificationTarget` tab, and `openTab`
carries a push tap's tab to the shell) · `tab_refresh.dart` (`TabRefresh.ask(tab)`:
a hold on a nav-bar tab asks that tab's page to reload; Home, Explore, Profile and
Connect's Chats answer with their pull-to-refresh's own `show()`, Discover deals a
fresh deck) · `push_service.dart` (`PushService`:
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
re-saves the passkey's copy (a session also ends `SESSION_MAX_DAYS` after its
sign-in: the server refuses the renewal and the guard lets it go like any other
refused session); `secure_http` reports every 401 our API gives a
token-carrying request, and the guard ends the session only once the server
has refused it. A 429, 5xx, timeout or no connection is never a verdict. Ending
is a **soft sign-out**: only the session keys go, with `session_ended_email`
marking it, and trips saved on the phone, guest saves, the visit queue and
settings stay. `settleEndedSession` at sign-in keeps them for the same account
and wipes them for anyone else) · `settings_service.dart` (login events: sign-ins always,
app opens at most every 12 h via `recordAppOpen`) · `earth_projection.dart`
(**the one Earth camera**, pure: `EarthCamera` {lat, lon, zoom, bearing, size,
anchor}; at zoom ≥ 4 `earthScreen` is flutter_map's own Web Mercator to the
pixel, by zoom 3 a globe at the map's ground scale, the curl between;
`placeAt` inverts it; `centreAtFloor` is the centre Explore's
`CameraConstraint.contain` accepts; `showsSpaceAlong` for the status bar) ·
`earth_tiles.dart` (the surface's imagery is the map's own OSM tiles:
`cameraWindow` picks the tile zoom and window, `EarthTiles` fetches through the
map's disk cache and composes an atlas, a sea picture where a tile can't come;
`atlasHolds`) · `globe_geometry.dart` (`radiusForZoom`/`zoomForRadius` matching
the map's ground scale, `wrapLon`, hash-grid `clusterMarkers`; the old disc
camera maths — `GlobeCamera`, `project`, `morphRadius`, `dragBy`,
`hitCluster` — is no longer used by lib) · `globe_handover.dart`
(`PinchPastFloor`: raw finger spread past the floor → zoom by the map's own law,
4 + log₂(spread/spread at the floor), the fingers' midpoint, and the zoom speed
over the last 80 ms at the lift) · `globe_assets.dart` (`GlobeAssets`: the
tiles and pin pictures, warmed below zoom 5, released above 6 and off screen;
`readyFor`/`readyToDraw` say when the surface can stand in for the map; a paint
failure is sticky for the session and reported once as `GlobeUnavailable`) ·
`map_tile_watch.dart` (`MapTileWatch`: which map tiles on screen have landed
and faded in, noted only between `start` and `stop` since each tile holds its
picture) · `pin_overlap.dart` (`topmostPins`: leaves out a pin all but hidden
under a same-looking one above it, within `kPinOverlap` px; the map's pins and
the surface's both go through it).

`lib/models/`: `place_model.dart`, `itinerary_state.dart`.

`lib/widgets/`: `soft.dart` (2196 — **the soft-depth layer every screen builds
from**: `SoftSurface`, `SoftPressable`, `SoftButton`, `SoftIconButton`,
`SoftChip`, `SoftMapPill`, `SoftSectionHeader`, `SoftListRow`, `SoftSheet`,
`SoftSkeleton`, `SoftEmptyState`… — never a raw `BoxShadow`) ·
`place_sheet.dart` (1585 — **THE** one spot sheet, used by
Explore, route map, itinerary timeline and saved grid; `DraggableScrollableSheet`
with a 4-line "Read more" description; the Trailhead section sits below the description, fetched only when `trailheadsEnabled`) · `trailhead_section.dart` (the Trailhead card: recommended pill, `TrailThumbnail` painting the real path, distance line, Navigate to Trailhead / View Routes, "See all trailheads" `ActionPopover`; model in `models/trailhead.dart`, fetch in `services/trailheads_source.dart`, memory-only 1 h) · `message_bubble.dart` (562) ·
`case_image.dart` (249 — **the only way a support file is painted**: fetched
through `secure_http` so the session token rides along, kept in memory alone,
decode capped; a `deleted` ref paints the placeholder and asks for nothing. A
case's reported PHOTO is not one of these — that is an ordinary public
`/uploads/` path and goes through `PlaceImage`) · `support_identity.dart` (97 —
the support face and the verified mark, in one place because the chat header,
the inbox row and the pinned Connect row all draw them and a badge that
disagrees with itself is worth nothing; `softToneTint` in soft.dart is where
the wash comes from) · `appeal_popover.dart` (317 — where a photo's owner
writes an appeal, capped at `APPEAL_MAX_CHARS`) · `action_popover.dart` (378 —
**the shared iOS-style context menu**;
use this, never a new bottom sheet, for action lists) · `offline_banner.dart`
(`OfflineBannerLayer`: the one offline banner, which grows the page's top
inset rather than floating over it — QA A-08) · `feedback_popover.dart` (Send
feedback, the `TripNotesPopover` pattern) · `home_map_backdrop.dart` (Home's
drawn, tile-free decorative map) · `category_illustration.dart` (a category's
drawing; an unknown category falls back quietly) · `biometric_auth_sheet.dart`
· `celebration_overlay.dart` · `slide_to_complete.dart` ·
`mesh_moderation_sheet.dart` · `google_mark.dart` · `people_image.dart`
(**the** way a photo of a person is shown — PlaceImage's twin: the variant for
the size painted, from the CDN via `mediaPath`+`mediaUrl`, decode capped, kept in
`goyo_people`, the next size down as preview, and a failed variant falls back to
the full original for pre-variant uploads and GIFs) · `user_avatar.dart`
(circle over `PeopleImage`: thumb ≤ radius 60, medium above, decoded at its
diameter; optional `placeholder`) · `place_image.dart` (place photos; its
thumb preview shares a real thumb's disk key) ·
`safe_map_camera.dart` · `under_sheet.dart` (clips Explore's map to what its list leaves in view; `SheetCover`, the list's share of the page, which the globe's OSM credit rides just above) ·
`globe_view.dart` (the Explore globe: `EarthSurface` under the map's pins and
puck, drawn as pictures and clustered; the OSM credit on screen; tap →
`onMarkerTap`/`onClusterTap`; an empty box when hidden, `IgnorePointer` while
handing back; tiles that fail or a paint that throws hide it, and the map is
underneath; counts its fingers and calls `fingersUp` after the last lift) ·
`earth_surface.dart` (`EarthSurface`: the atlas on a curling mesh through
`earthScreen`, the sea past the atlas window (decal over a sea pass whose
colour rides in its vertices, `seaShade`, since vertex colours leave out the
paint's; clamp on an axis the window spans); `debugPaintFailure` for the
fallback check) ·
`cluster_bubble.dart` (`ClusterBubble` and `paintClusterBubble`, one drawing for
the map and the globe) over `services/place_clusters.dart` (the spots' index:
levels 4 to 10 gather into numbered bubbles, 80 px apart; `kClusterReveal`, 11,
is one level to 18 with every spot a single, none left out; `levelFor` keeps
them apart down to 10.8; above 2,000 spots it builds on another isolate). In
`explore_page.dart`, `_spotLayers` draws it and glides the pins out of their
bubbles, `_onPinTap` flies in (`pileFlightTarget`) where pin heads share the finger ·
`pin_picture.dart` (`PinPicture`: a map pin in two draws, one shared picture
of the `_MapPin` frame from `PinFrames` and the photo as a circle on it; it
fades by its paint, so never wrap pins in an `Opacity` layer: on the OnePlus
that doubled the GPU's time) ·
`earth_pins.dart` (`EarthPin`, the eight pin looks, clusters and hit-testing on
the surface; hidden pins left out by `topmostPins`, as on the map) · `widget_raster.dart` (draws a widget into a picture off screen,
one a frame) · `globe_controller.dart` (`GlobeController`: one camera — a free
centre, zoom and the map's bearing; what is drawn is a pure function of those
and the layout; `takeOver`, `pinchTo`, `settle` by direction of motion,
`enterAnimated`, `zoomStep`, `flyTo` (slerp), `handBack`/`hide`, its own
drag/flick/pinch, with `fingersUp` settling a pinch whose fingers lifted
together (Flutter never ends the drag after it); `onFloor` when it reaches
zoom 4; reduced motion as a
crossfade; no ticker when idle or when Explore is inactive) ·
`globe_config.dart` (every globe threshold, and `enabled`) ·
`hold_to_refresh.dart` (a pointer `Listener` around the frozen nav bar, at its call
site: held still for `kLongPressTimeout` it ticks, and on release, after the bar's
own tap, asks `TabRefresh` for the open tab; it never joins the gesture arena, so the
bar's tap and droplet drag are untouched) · `time_window.dart` (the shared start/end hour control,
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

Four tests hold it together, and each was written because something got
through: `design_tokens_test.dart` fails on a bare radius, duration or
`GoogleFonts.` call, **on a `fontSize` between 12 and 25 in a migrated
page**, and on a `BoxShadow(` or a literal Icon size anywhere but
`app_theme.dart` and `main.dart` (unless the line says `// ignore: soft-depth` /
`// ignore: type-scale` with its reason) ·
`palette_contrast_test.dart` holds every text token to 4.5:1 on both
grounds and every badge to 4.5:1 against its own fill · `route_rebuild_test.dart`
fails on a `const` route builder or a second `MainScreen` ·
`nav_bar_lock_test.dart` pins the bottom nav bar's source hash (**the bar is off
limits**; the approved changes are the width cap and, from 2026-12-05, the
hold-to-refresh `Listener`, both applied around it at the Scaffold call site).
Invoke the `apple-design` skill before any UI work.

### Reporting a photo and GoYo Chat Support, in the app (case-support, 2026-12-15)

The app half of the feature mapped at §2. Version `1.0.5+57`; the design and
the task list are in `.claude/workflow/case-support/`.

| Where | What it does |
|---|---|
| `widgets/photo_viewer.dart` (938) | Report on someone else's photo opens `PhotoReportPage` with the reason already chosen, drawn from the admins' list so a key they switched off is never offered |
| `widgets/place_sheet.dart` (1585) | `PlaceSheetDeps.reportPhoto(context, place, photo, reason)` — the place and the photo, not two ints and a key: the page needs the spot's name and the photo's path, and a bare key drops a reason added after this build shipped. Its bool is read by nobody today, and the declaration says so |
| `services/visit_photos.dart` (390) | `reportVisitPhoto` carries `description`, `fileTokens` and `clientRef` and answers a `PhotoReportReceipt`. A 409 is a receipt too — the report is in, with no case to point at — which is why the receipt screen has three shapes |
| `services/app_routing.dart` (138) | `NotificationTarget.support` + `openSupportRef`. A bell row is `type: 'admin'` with `payload.kind == 'support_message'` so older builds still show it as a notice; a push is `type: 'support'`. A usable ref is a non-empty string and nothing else — never a fallback to the general thread, where a reply about somebody's own case would go unread |
| `home_page.dart` · `main.dart` | Both open the chat on the **root** navigator with no tab change, so it never meets Connect's profile gate or lock. Signing out consumes the support intent with the chat ones, or the next account opens the last one's conversation |
| `profile_page.dart` · `connect_page.dart` · `help_page.dart` | The three ways in. Connect's row **wraps** its screens rather than being pasted into them, so the Chats empty state is under it rather than instead of it — that screen is the one most likely to need support. Not on the guest invite: support is an account's own conversation |

Traps worth knowing: the server titles **every** conversation row "GoYo Chat
Support", so a list must head a case by its spot; `_case_image` hands a photo's
OWNER the url *and* `"hidden"`, so what to paint follows the url and what to say
follows the state; and evidence is never checked by `PhotoSafety` on the phone,
because a picture of explicit content is the point of an explicit-content
report (the server skips it too).

### Group chat, in the app (social-travel PR 4, 2026-12-23)

Needs the server of §2 "Group chat"; without it the Chats list says that groups
could not be loaded.

| `lib/groups/` | What it does |
|---|---|
| `group_models.dart` · `group_api.dart` | Typed answers (every `fromJson` is total) and every call. All failures are a `GroupFailure` with a sentence to show: `offline`, `gone` (404), `keyChanged` |
| `group_chat_page.dart` | The chat, a reversed list. Newest 50, older on scroll; `_reload` runs one at a time; an outbox sends in order, and one that failed stays with the same `client_id`. A 404 closes the page and says why |
| `group_details_page.dart` | People, roles, invitations, name, photo, mute, report, leave (the only admin names a successor), close. Opened from the chat only, which it tells through `onLeaving` |
| `create_group_page.dart` · `friend_picker.dart` · `group_photo.dart` | One `client_id` per page. After a lost answer it compares with the group that was made and puts right what they changed since |
| `close_page.dart` | `closePage` pops down to and including one page, and does nothing once that page is gone. For a page that ends when an answer comes, which can be after Back |
| `group_tiles.dart` · `group_lines.dart` | `ChatListRow` (one-to-one chats use it too), the invitation card, `latestFirst`; what a system line and a preview say |

- A kept chat is the same `GroupChatPage` with `_kept` set, by the word of the
  newest page: read, copy and report, and `_overLine` where the text bar was. Its
  row and "Delete chat" are in `kept_group.dart`. When `_kept` comes or goes the
  page starts again (`_startAgain`), since what it had was read as the other.
- `widgets/mute_actions.dart` asks how long, for both kinds of chat.
- Keys: `ConnectCrypto.encryptGroup` / `decryptGroup` / `refreshGroupKey`. They
  throw where the one-to-one ones answer null: a group's words are never sent
  readable. On `key_changed` the page fetches the key and sends once more.
- Live: pages listen to `ConnectService.events` and wait `ConnectService.burst`
  before reading again. A push opens a group through `AppRouting.openGroupRef`.
- Chats read themselves again on every `ready` and change, so an answer can be
  older than the screen. Both chats keep what came since, and look a message up
  by its id before changing it: a read replaces the maps.
- `MessageBubble(author:)` is the only difference between the two chats' bubbles.
- Tests share `test/fake_group_server.dart`, one group that keeps what it is sent.

### Shared trips, in the app (social-travel PR 5, 2026-12-24)

| `lib/trips/` | What it does |
|---|---|
| `shared_trip.dart` | `SharedTripCard` (total `fromJson`; no `ref` means no longer shared), `SharedTrip` (`payloadToSave`), and the words a trip is told in. Older apps show the message's own text, so it ends in a line asking to update, which `withoutUpdateLine` takes off |
| `trip_share_api.dart` | The four calls. `share` seals the text for each chat itself, and once more after `key_changed`; one `client_id` per page makes a retry safe |
| `share_trip_page.dart` | From "Share" on a trip (`TripHeaderBar.onShare`): name, stay (off), friends and groups. The gutter is inside what scrolls, or card shadows are cut off |
| `trip_card.dart` · `trip_actions.dart` | The card in both chats; open, save, share outside, stop sharing. The card is `GroupMessage.trip`, or `trip` on a one-to-one message |
| `shared_trip_page.dart` | The whole trip. Its map is `ItineraryMapPage(shared: true)`: nothing to complete. `byLink`: no Discuss, and a Report of its own |
| `saved_trip_picker.dart` | The + in both text bars: a saved trip, then the share page with `only:` that chat |
| `trip_link_api.dart` · `trip_links_section.dart` | Links for outside GoYo: made, listed and stopped on the share page. `trip_outside.dart` hands one to the phone with a picture of the card (Android only: on an iPhone some apps drop the words, and the link with them), and makes one from the traveller's own trip message, never with the stay. The picture's title and destination are the link's, from the server, because the phone's may name a hidden stay. `WaitingTripLink` keeps one through a sign-in or the making of a card, for a day |
| `trip_link_page.dart` | What a link opens: ask to connect, waiting, no card, gone, or the trip in its place |

- A `/t/<22 characters>` link comes in through `share_links.dart` and
  `NotificationTarget.tripLink`; the shell opens it (`_openTripLink`). A `match`
  notice with `trip_ref` opens the trip (`sharedTrip`), not the chat.
- With the stay hidden a leg can be only its kind, with no times. The trip page,
  the map and `saved_page.dart` must not fill the gaps with made-up figures.
- A saved copy is a row in `LocalItineraryStore` with `shared_ref`. Opening one calls
  `forgetTripAnswers()`, or rebuilding it would use the last trip's stay and diet.

`test/` — 203 test files (the count read 105 until 2026-12-05, long out of date) plus
`flutter_test_config.dart`, `test/support/contrast.dart` and `test/fixtures/`.

---

## 4. Admin dashboard — `admin_dashboard/src/`

Served at **`https://admin.goyonders.com`** by the Cloudflare Worker `goyoadmin`
(`wrangler.jsonc`: the static `dist/` with a single-page-app fallback, so a deep
link like `/users` serves `index.html`), rebuilt by Workers Builds on push.

- `main.tsx` → `App.tsx` (86): login gate (`auth.ts`, localStorage + Bearer),
  then `ToastProvider` → `PermissionsProvider` → the routes: `/` Dashboard ·
  `/analytics` · `/users` · `/coins` · `/deletion-requests` · `/content` ·
  `/inbox` · `/inbox/:kind/:id` · `/locations` · `/feedback` · `/safety` ·
  `/moderation` · `/moderation/:id` · `/settings` · `/settings/moderation`,
  plus a catch-all `NotFound` inside `Layout`, so an unknown path keeps the nav.
  **`nav.tsx` (130) is the one description of the navigation**: the sidebar and
  the topbar heading both read `NAV`, so a page cannot be half-registered (the
  old title map drifted twice). `/support` and `/photo-review` redirect to the
  Inbox; `/safety` and `/moderation` are `unlisted`, reached from its More menu.
  A role that cannot load the Dashboard is sent from `/` to the Inbox. `/inbox` and `/moderation` are the `prefix: true` entries,
  so `/moderation/42` is headed by the Centre while `/users/42` stays
  "Not found"; `titleFor` tries an exact match first and then the longest
  `/`-bounded prefix.
- **Panel roles** (server side in `backend/admin_roles.py`): `lib/permissions.ts`
  (115) is the TS mirror — the same 10 permission keys and 4 roles, `can()`,
  `effectiveRole()` (NULL → `super_admin`, so every pre-roles admin is a
  grandfathered Super Admin; unknown → `read_only`), and `NAV_AREAS` /
  `canEnter()`, which mirror the server's **area** rules rather than its
  regexes: `AccessGuardMiddleware` grants whole areas of `/api/admin`, so a
  Moderator sent to a `panel` page would get a 403 from the page's own first
  call. `components/PermissionsProvider.tsx` fetches `/api/admin/me` once and
  publishes it through `components/perms-context.ts`. The asymmetry in
  `navFor` is deliberate: for an *action* unknown means no (a gated button is
  never shown and then withdrawn), for *navigation* unknown means everything
  (the common case must not watch its sidebar appear).
- `api.ts` (2003) — **all** backend calls + TS interfaces; `imageUrl()` helper
  (plain URL, **no** Authorization header — case evidence and held photos are
  behind `case.view`, so they go through `AuthedImage`, not `imageUrl`); axios
  interceptor attaches the token and auto-logs-out on 401. `CasePatch` is a
  union whose branches carry `escalate?: never` / `status?: never`, because the
  server 400s if `escalate` arrives beside a status or priority.
- `pages/`: `Inbox.tsx` (**where the work is done**: the server's list on the
  left, one open item on the right, and finishing one opens the next; filters
  and the open item live in the address; `seen` keeps an answered item open
  after it leaves the list; clicks are ignored for a moment after a move, so a
  double click cannot decide the next item; shortcuts press the pane's own
  buttons). Its panes are `OpenCase` (`Moderation.tsx`), `ReportBody` and
  `AppealBody` (`Safety.tsx`), and its own `MessagePane` and `HeldPhoto`.
  `Moderation.tsx` (**All photo cases**: the searchable table, and `OpenCase`;
  9-button status segment with whole-table counts, quick filters, search,
  category/assignee filters, the filter mirrored in the query string; the case
  pane holds evidence, the two conversations, internal notes, the timeline, the
  photo decision, which resolves the case unless unticked, and the account action; 10 s poll that never swaps the view out
  on a failed tick), `Feedback.tsx` 1475 (**server-driven triage board**: the
  server filters, sorts, counts and pages, the browser holds one page; filter
  bar, sortable headers, bulk bar, detail sheet, CSV export fetched as a blob
  with the Authorization header), `Locations.tsx` 1181 (place
  CRUD + review approve/reject; "Enable trailheads" box),
  `components/TrailheadsPanel.tsx` (a spot's trailheads + routes, drift warning
  when a route no longer starts/ends where it should) and
  `components/RouteEditor.tsx` (OSM / GPX / paste / draw tabs, preview before
  Save; Leaflet map in lazy `RouteMap.tsx`, its own chunk; GPX parsed in the
  browser by `lib/trailPoints.ts`), `Safety.tsx` (**Safety records**: reports, actions,
  appeals**: evidence words only through an audited POST with a written reason,
  rendered as plain text; the action form says when a restriction can reach an
  offline phone; appeals flag self-review), `ContentManager.tsx` 597,
  `ModerationSettings.tsx` (**Inbox setup**, `/settings/moderation`: saved replies,
  sender names and report reasons — lists the whole panel reads, so a page of its own
  rather than a section of Settings; keys are read-only, editing needs
  `settings.moderation`), `Users.tsx` 455 (+ the panel-role `<select>`; an
  admin cannot change their own role), `Analytics.tsx` 423 (hand-built SVG
  charts, no charting dependency; "Active tester devices"), `Settings.tsx` 388,
  `Coins.tsx` 187,
  `Dashboard.tsx` 164 (real-time "Online Now" from WS presence, polls
  `/api/admin/stats` every 15 s), `DeletionRequests.tsx` 157, `Login.tsx` 146
  (emailed 6-digit code only: the password route refuses the Admin role),
  `NotFound.tsx` 39.
- `components/`: Layout, Sidebar (filters by `navFor`; a group whose every
  entry is hidden prints no heading), Topbar (the bell: one `api.attention()`
  through `pollWhileVisible` every 60 s and on every navigation, but not while it is open; opening it
  calls `attentionSeen` and takes that answer; a row is drawn only for a
  figure the server actually sent, so an absent group and a zero both print
  nothing), Modal, ConfirmDialog, Toast
  (+ `toast-context.ts`), Charts (+ `chart-colors.ts`), Pagination, Thumb,
  TravellerPhotosPanel, `MessageFiles` (+ `GoneTile`: the pictures sent with
  a support message — ours load at once,
  a traveller's wait to be activated because each fetch writes an
  `evidence_viewed` line), `AuthedImage` (280 — fetches a blob **with** the
  Authorization header, and **never** before it is activated, because the
  server writes an `evidence_viewed` audit line per file ref; `ref_`, not
  `ref`), `Transcript` (messages with the private notes in place) and
  `Composer` (reply and note as separate drafts, saved replies, pasted
  pictures, Ctrl+Enter), both shared by messages and cases, `Lightbox` (one picture, big enough to judge), `LoadError` (what a
  list shows when it failed to load: a failure is never drawn as an empty
  list).
- `lib/`: `permissions.ts`, `pager.ts` (the one place page arithmetic lives),
  `poll.ts`, `time.ts` (**a stamp with no zone is UTC**, the server's clock:
  read as local it was 5½ hours out in India), `draft.ts`, `photoReview.ts`, `trailPoints.ts`, `visitPhotos.ts`.
- **No tester email crosses the admin API** — feedback carries `from_account`
  (a boolean) and the pseudonymous `install_id`; the only address returned is an
  admin's own, for assignment.
- `public/`: only the GoYo favicons and the apple-touch icon that `index.html`
  links.
- Backend `release_upload(url)` removes the replaced image on every
  replace/delete once no other row holds it — no orphaned uploads, and a
  highlight's spot keeps the photo they share.
- Styling in `src/index.css`. **Every `className` must have a rule there**: for
  a long time `.card`, `.card-header` and `.btn-secondary` had none, so those
  boxes rendered unstyled and Photo review's Approve button rendered as a bare
  `.btn`, weaker than the ghost Reject beside it. The panel classes are
  `.panel` / `.panel-head` / `.panel-body`, and the only approve-coloured
  button is `.btn-success`.
- Tests: Vitest + Testing Library. `userEvent` deadlocks
  under fake timers (its inter-keystroke `setTimeout` never resolves) — use
  `fireEvent`, and `act`-based settling rather than `waitFor`, which does not
  recognise vitest's clock.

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
  `index.css` shows `[data-reveal]`, the hero lines and word reveals to no-JS visitors.

**Scroll-linked motion is CSS, not JS** (2026-11-05, `.claude/workflow/website-smooth/`).
- LivePhone, ParallaxMedia, the hero drift, the boarding pass, the story route and the phone
  rail are scroll-driven animations (`animation-timeline: view()`) in the "Scroll-linked
  motion" block of `index.css`, behind `@supports` and reduced motion. Never add
  `useScroll`/`useScrollProgress` per element: each one forced a layout every frame.
- Every view timeline sets `view-timeline-inset: 0` (the default takes the nav's
  `scroll-padding-top`). A clipping wrapper around a LivePhone or ParallaxMedia must be
  `overflow: clip`, not `hidden`, or the timeline measures the wrapper and freezes.
- The nav's scrolled state is an IntersectionObserver on `.nav-sentinel`.
- Lenis (`SmoothScroll.jsx`) runs on fine pointers only: `wheelMultiplier` 0.75, `lerp` 0.08.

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
avatar loads only when the chat opens; closed, it settles to rest and draws on demand
(r3f `frameloop`), so it costs nothing while the page scrolls. Legal copy lives in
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
(the redesign), `.claude/workflow/website-motion/` (motion and in-phone demos) and
`.claude/workflow/website-smooth/` (scroll performance).

`worker/index.js` (Share Place): `wrangler.jsonc` `main` + `assets.run_worker_first` send ONLY `/p/*` and the two `.well-known` files to it; it forwards GET/HEAD to `https://api.goyonders.com` with no cookies and returns the response unchanged. Everything else is static `dist/`. Tests `worker/index.test.js` (vitest include).

⚠️ `vite.config.js` is parsed by `wrangler deploy` — keep it free of
`node:url` / `import.meta.url`, and never put test config in it, or every
deploy silently fails while the site keeps serving the last good build.

---

## 6. CI/CD

Six path-filtered GitHub Actions workflows in `.github/workflows/`:
`ci-backend` (pytest over an explicit file list **plus** `itinerary/` and
`knowledge/` — 1,615 pass locally (2026-11-01) plus 9 Postgres-only tests that run only in
CI, against its `postgres:16` service; a new top-level `test_*.py` must be
added to that list by hand or it never runs) · `ci-flutter` (analyze +
1,096 tests + a debug APK compile, which the release-APK verifier must refuse) ·
`ci-admin` (tsc + eslint + build) · `ci-website` (lint + vitest + build) ·
`publish-backend` (multi-arch image → ghcr, on push to main and `v*` tags) ·
`cd` (GitHub Release on `v*` tags: publishes the owner's draft only once its Play-signed APK passes `scripts/verify-play-apk.sh`; never builds an APK). Every action is pinned to a commit SHA
(the tag stays in a comment; `.github/dependabot.yml` keeps them and the
dependencies current, grouped, never auto-merged), the CI workflows hold
`contents: read`, and only `cd`'s `release` job can write. The admin panel and the
website each ship a `public/_headers` (CSP and the rest) that Workers static assets
applies; the backend image runs as an unprivileged user on a digest-pinned base.

Runtime dependencies are pinned to an **exact closure including transitives** —
an unpinned `starlette` once floated to a release whose test client wanted a
different HTTP package and broke CI on unchanged code. To bump one: edit the
pin, build a fresh venv from `requirements-dev.txt`, and check that `pip check`
is clean and `pip freeze` differs from the old venv's in only the packages meant
to move; check a Linux wheel exists for each pin on amd64 AND arm64 (`pip
download --only-binary=:all: --platform manylinux2014_x86_64`, then
`..._aarch64`), since the image builds both and there is no Docker locally; and
scan the pins against OSV (api.osv.dev): 0 advisories on 2026-11-01, after the
audit-6 bump (`.claude/workflow/audit-fixes-6-7/`).

---

## 7. Known gotchas / current state

- **`create_all()` never adds a column.** It creates missing *tables* only. A
  model change without a matching guarded `ALTER TABLE` (`_ADDITIVE_COLUMNS`,
  main.py 1275) deploys cleanly and then fails on the first query. **This has taken
  production down once.** The block must run for Postgres, not only SQLite. The
  reverse holds too: a brand-new **table** must NOT go in `_ADDITIVE_COLUMNS`
  (it would ALTER a table that does not exist yet).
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
  `release_upload(url)` after their commit; personal paths (purge, replaced
  avatar/Connect photo, voice) call `enqueue_media_deletion` before theirs, and
  both check `_upload_in_use` first (`delete_upload` is gone). A new image column must be added to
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
- **Nearby on real radios:** iPhone ↔ Android chat worked on 2026-10-21 (owner,
  side by side). The 2026-10-22 rework (one conversation per person, Bluetooth
  off/on) is proven on fake links and the emulator only until the owner runs
  the two-phone checklist in `.claude/workflow/nearby-identity/`.
- **The offline-area downloader is gone** (`fd0b158`, 2026-09-12, shipped from
  +34): no area download and no offline route-finding (an unreachable OSRM
  falls back to a straight line). What works offline is narrower: map tiles
  already viewed (`TileCache`), the last place list (`ApiCache`), trips saved on
  the phone, queued check-ins, and BLE Nearby Chat. Store and website copy must
  not promise more.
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
- **Expensive and abusable routes are rationed through one scheme** (`_spend` /
  `_ration` / `_spend_budget`, stores in `_RATE_STORES`, beside `_ip_rate_limited`):
  plan, the three place searches, support messages, and service-wide caps on feedback
  and telemetry (stored bytes an hour). A signed-in caller is counted by account,
  anyone else by address, and `_ip_bucket` counts an IPv6 address as its /64. Audit
  rows an outsider can cause go through `_audit_limited` (beside `_audit`). All in
  memory and per worker. `backend/conftest.py` clears that state around every test, and
  looks `main` up lazily because importing it early would run it before each test
  file sets its own `GOYO_DATABASE_URL`. Design: `.claude/workflow/audit-fixes-9-10-11/`.
- **Connect names a traveller by profile handle, never an address.** Swipe, undo, intro,
  block, unblock, report and `/profile/{handle}/details` all go through
  `_resolve_subject(db, handle)` (the raw-email fallback is gone: an address was a
  404-or-not oracle for who is on Connect). A like, star or intro also passes
  `_refuse_if_unreachable`: a target who is not discoverable, or has a live
  `connect_restricted`/`suspended` action, answers as an unknown handle ("No such
  traveller"); a pass, block, unblock and report still work on anyone, and a shadowbanned
  target is deliberately NOT refused (that would reveal moderation).
- **A stored photo carries pixels and nothing else.** `save_upload_image` decodes and
  rewrites every JPEG, PNG and WebP (EXIF, XMP and PNG text are dropped; the colour
  profile is kept; the camera's rotation is baked into the pixels first); GIFs and
  animated WebPs stay as sent; unreadable pixels are a 400. Photos stored BEFORE that
  keep their metadata. A place submission is built from named fields
  (`save_app_place`: seed is zero, `image_url` only if `_own_upload_url`), the feedback
  CSV goes through `_csv_cell`, and a date of birth through `_checked_adult_dob` (sign-up
  and the update). Design: `.claude/workflow/audit-fixes-12-to-28/`.
- **Production database privileges** were tightened by hand, not by the app: the
  migration is `scripts/sql/2026-11-01_revoke_unused_api_role_privileges.sql` (with its
  rollback). `anon` and `authenticated` hold nothing in `public`; the backend still runs
  as `postgres`, the table owner.
- **Connect chat keys derive from `GOYO_KEY_WRAP_SECRET`,** which can never be
  rotated or lost, and `key_service.py` warns loudly while the dev default is
  in use.
