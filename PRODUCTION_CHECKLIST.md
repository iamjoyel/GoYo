# GoYo — Production Readiness Report

Prepared 2026-07-20 for the first public launch. This covers the data
cleanse already done, plus every config change required to point the app at
isolated production infrastructure instead of the local dev setup.

---

## 1. Data cleanse — DONE ✅

Ran `backend/production_init.py --yes` (backups saved first). Result:

| Item | Before | After |
|---|---|---|
| Users | 27 | **2** (admin + 1 test user) |
| Places / spots | 123 | **0** |
| Uploaded images | 151 (49 MB) | **0** |
| Coin ledger (wallets) | 25 | reset — fresh sealed vault |
| Highlights / destinations / deletion requests | seeded demo | **0** |
| Saved itineraries / ratings / visits | populated | **0** |
| Connect profiles / matches / messages | 27 / … | **0** |
| Categories (functional) | 11 | **11 kept** |

> The script was deleted on 2026-10-15 (it is in git history). It wiped the
> local SQLite `goyo.db` and the local `uploads/` folder, so it could not
> reach the Postgres database or the R2 bucket production now runs on, and
> it shipped inside the production image with a hard-coded test password.

**Kept accounts**
- `admin@goyo.com` — operator account, **required** for the admin panel. Password is still the dev default `admin` → **change immediately** (see §7).
- `test@goyo.com` / `test1234` — the single test user. Change or remove before real traffic.

**Essential seed** (re-created clean on restart): category catalogue,
minimal home config (no placeholder images), reference constants
(`ref_countries`, `ref_languages` in `app_config`). The coin economy
re-initialised itself to a valid sealed vault and minted the test user's
baseline grant.

**Restarts stay clean**: seeding is now gated by `GOYO_SEED_SAMPLE`. Run
production with `GOYO_SEED_SAMPLE=0` so demo users/content never come back.

Backups of the pre-wipe DB, coin key and all 151 images are in the session
scratchpad (`prewipe_backup_*`). Move them somewhere durable if you might
need to restore.

---

## 2. Environment variables — set these before going public

All are read by `backend/main.py`; template in `backend/.env.example`.

| Variable | Dev default | Production value |
|---|---|---|
| `GOYO_DATABASE_URL` | bundled SQLite | **isolated managed DB** (see §3) |
| `GOYO_JWT_SECRET` | baked-in dev string ⚠️ | **strong random** (`secrets.token_urlsafe(48)`) |
| `GOYO_SEED_SAMPLE` | `1` | **`0`** |
| `GOYO_CORS_ORIGINS` | — | your admin dashboard's origin (the website makes no API calls) |
| `GOYO_ALERT_EMAIL` | — (no alerts) | where to email critical events, admin sign-ins, floods and error bursts (§9) |
| `GOYO_SESSION_MAX_DAYS`, `GOYO_ADMIN_SESSION_HOURS` | `180`, `12` | optional: how long a sign-in lasts however often it is renewed |
| `GOOGLE_CLIENT_IDS` | — | real OAuth client IDs (§8) |
| `APPLE_CLIENT_IDS` | `com.goyonders.goyo` | your Apple service ID |
| `WEB_CONCURRENCY` | `1` | `2`–`4` per host |

⚠️ The backend prints a **WARNING** at startup while the default JWT secret
is in use — do not launch until that's gone. The dev secret is in the public
repo, so anyone could forge admin sessions with it.

---

## 3. Database — switch off SQLite

Dev uses a single-file SQLite DB (`backend/goyo.db`). Fine for one device;
not for public traffic (write-locking, no network access, no backups).

**Do:**
1. Provision an **isolated** managed Postgres (Neon / RDS / Cloud SQL /
   Supabase). Never share it with dev or tests — use a separate instance (or
   at least a separate database) for staging vs prod.
2. Set `GOYO_DATABASE_URL=postgresql+psycopg2://…` and add `psycopg2-binary`
   to `requirements.txt`.
3. The code already adapts: SQLite-only PRAGMA/WAL and the in-place `ALTER
   TABLE` migrations are skipped for non-SQLite; `create_all()` builds the
   schema. For ongoing schema changes adopt **Alembic** rather than the
   startup migration block.
4. Keep automated backups + point-in-time recovery on the managed DB.

Note: the in-process places cache and OSRM route cache are per-worker
memory. With multiple workers/hosts each keeps its own (fine — they expire
in 30 s); if you later need shared caching, put **Redis** behind them.

---

## 4. API base URLs — currently hardcoded to localhost

Three clients point at `http://…:8000`. Change to your HTTPS API domain:

| File | Line | Change |
|---|---|---|
| `flutter_app/lib/api_config.dart` | 7/11/14 | `https://api.goyonders.com` for all platforms |
| `admin_dashboard/src/api.ts` | `API_ORIGIN` | `https://api.goyonders.com` |
| Marketing website | — | makes no backend calls (no change) |

The Flutter app talks to the dev backend over USB (`adb reverse`) today; a
released build must use the public HTTPS URL. Consider a build-time flag
(`--dart-define=API_BASE=…`) so dev and release differ without code edits.

---

## 5. TLS / HTTPS + SSL pinning

- Terminate **HTTPS** at a reverse proxy (nginx / Caddy / cloud LB) in front
  of uvicorn. The app must never talk to users over plain HTTP.
- **Enable SSL pinning**: add your production cert's SHA-256 fingerprint(s)
  to `_pinnedSha256` in `flutter_app/lib/services/secure_http.dart:38`
  (currently empty → pinning dormant). Pin the leaf **and** an intermediate
  so cert rotation doesn't brick the app.
- Backend security headers, admin Bearer-auth, auth rate-limiting and CORS
  allow-list are already in place from the hardening pass.

---

## 6. Image storage — move off local disk

Uploads currently save to `backend/uploads/` on the app server (images are
downscaled to 1600 px on ingest, served with a 1-year immutable cache).

For production:
- Put uploads in **object storage** (S3 / Cloud Storage / R2) and serve via
  **CDN**. Local disk doesn't survive container restarts or scale to
  multiple hosts.
- `save_upload_image()` in `main.py` is the single write point — swap its
  final `open(...).write()` for an SDK `put_object`, and store the CDN URL.
- Until then, if you stay on disk, mount a **persistent volume** at
  `/app/uploads` (the Dockerfile expects this) and back it up.

---

## 7. Secrets & credentials to change

1. **Admin password** — no longer a way in: an admin signs in with the emailed
   code only (`/api/auth/login` refuses the Admin role, 2026-10-31). The seeded
   password is moot, but a seeded `admin@goyo.com` should still not exist in
   production.
2. **Test user** — remove `test@goyo.com` or reset its password.
3. **`GOYO_JWT_SECRET`** — set a strong random value (§2).
4. **`coin_secret.key`** — the HMAC key sealing the coin ledger. It's
   gitignored; keep the production copy backed up securely and **never**
   commit it. Losing it invalidates every coin signature.
5. Rotate any key that ever sat in the repo or dev machine before launch.

---

## 8. OAuth (Google / Apple sign-in)

Sign-in is code-complete but needs real client IDs:
- Fill `GOOGLE_CLIENT_IDS` / `APPLE_CLIENT_IDS` (backend, §2) with your
  production OAuth credentials.
- Fill the client-side IDs in `flutter_app/lib/services/auth_config.dart`
  and the native Google/Apple platform config.
- Until set, the backend still verifies token signatures but can't scope to
  your app — so complete this before enabling the social buttons.

---

## 9. Deploy & scale

- **Container**: `backend/Dockerfile` builds the API (uvicorn, 2 workers).
  `docker build -t goyo-backend backend/` then run with `--env-file .env`
  and a volume for uploads (until §6 is done).
- **CI/CD** (already wired, `.github/workflows/`): push to a GitHub remote to
  activate CI; tag `v*` to build the image → ghcr.io and cut a Release.
  Uncomment the SSH deploy job + add `DEPLOY_*` secrets to auto-ship.
- **Load balancing**: run 2–4 workers per host (`WEB_CONCURRENCY`) behind
  nginx/cloud LB; scale horizontally to more hosts once on Postgres.
- **Monitoring**: with `GOYO_ALERT_EMAIL` set, the backend emails on critical
  audit events (a locked admin sign-in, a promotion to Admin, a failed purge, a
  chat key that will not open), every admin sign-in, a flood of refused admin
  calls and a burst of server errors; each kind is capped. Not wired, and not
  something the repo can do: an uptime check on `https://api.goyonders.com/`
  (it answers 200 with the service name), and error tracking such as Sentry.

---

## 10. Pre-launch checklist

Verified against the live server on 2026-08-31 (`backend/.env` on the VM and
the container's startup output), not from memory.

- [x] `GOYO_DATABASE_URL` → Supabase Postgres, session pooler
- [x] `GOYO_JWT_SECRET` set — no startup warning in the running container
- [x] `GOYO_SEED_SAMPLE=0`
- [x] `GOYO_CORS_ORIGINS` set
- [x] `GOYO_KEY_WRAP_SECRET` and `GOYO_COIN_SECRET` set (both warn loudly if not)
- [x] API base URLs on HTTPS — api.goyonders.com behind Caddy
- [x] Uploads on Cloudflare R2 (media.goyonders.com), five `GOYO_R2_*` vars set
- [x] OAuth client IDs filled
- [x] Transactional email configured (`GOYO_RESEND_API_KEY`, from-addresses)
- [x] Account deletion erases every personal table — audited 2026-08-31, all 18
      including behaviour_events and user_preference_profiles
- [x] Biometric gate uses the real `local_auth` platform check, not a look-alike

**SSL pinning is deliberately OFF and should stay off for launch.** Ordinary
TLS validation is fully enforced (`withTrustedRoots` on, invalid certificates
refused). Let's Encrypt rotates roughly every sixty days, so a pinned LEAF
fingerprint in a shipped build locks out every traveller who has not updated,
on a schedule, with no way to push a fix. See the note in
`flutter_app/lib/services/secure_http.dart` before enabling it.

Still open:

- [ ] Confirm no seeded or test users remain (admins sign in with the emailed code)
- [ ] `coin_secret.key` backed up somewhere off this repo
- [ ] DB backups + error tracking enabled
- [ ] Load test the itinerary build at expected traffic. A cold build is ~9.5s
      and a warm one ~3s (down from 66s), but the venue and route caches are
      per-worker, so every worker pays the cold cost once.
