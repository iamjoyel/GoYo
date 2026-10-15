# Codebase cleanup — audit report and proposed plan

**Phase 1 (brainstorm / audit) of the dev workflow.** Nothing has been deleted or
modified in the working tree. This document is the gate: approve, trim or reject
items below before anything changes.

- Audited: `main` at `f8cd039` (= `origin/main`), 2026-10-15.
- Working tree at audit time: clean apart from two **untracked** files that are
  preserved and untouched: `QA_REPORT_1.0.0+36.md` (deliberately never committed)
  and `.claude/workflow/closed-test-2/application-answers.md`.
- Pass 2 ran in a **throwaway detached worktree** (`.worktrees/cleanup-verify`),
  never in the main checkout. It is removed once this report is read.

## Headline

The codebase is already lean. There are **no orphan source files** in any of the four
components. Every Flutter `lib/` file is reachable from `main.dart`, every admin and
website module is imported, every Flutter asset and every backend runtime dependency is
used. What's left is a small set of dead symbols, template leftovers, stale config and
docs, and local git debris. The safe cleanup removes about **130 lines of code, one
package, four files and three public assets**. A smaller, cleaner GoYo here means less
misleading code, not a smaller app: none of this changes what the app does.

## Baseline (before any change)

| Component | Command | Result |
|---|---|---|
| flutter_app | `flutter analyze --no-fatal-infos` | **No issues found** |
| flutter_app | `flutter test` | **1,095 passed** |
| backend | `python -m py_compile main.py` | ok |
| backend | CI file list (`ci-backend.yml`), isolated from `backend/.env` the way `dev_sqlite.py` does it | **915 passed, 8 skipped**, 1,005 warnings. The 8 skips are the Postgres-only lock/race tests: no local Postgres. CI runs them. |
| admin_dashboard | `npm run lint` · `npm run build` | both pass |
| GoYo website | `npm run lint` · `npm test` | lint passes · **20/20** |
| GoYo website | `npm run build` | **FAILS — pre-existing, environmental.** `Rolldown failed to resolve import "motion/react"`: the local `node_modules` has no `motion` although `package-lock.json` pins 13.4.4. `npm ci` fixes it. CI installs fresh, so it is unaffected. |

Not available locally: **Docker** (not installed, so `docker build` is CI-only),
**Postgres** (8 tests skip), **iOS toolchain** (Windows host). No Python linter or
type checker is configured in the backend (`requirements-dev.txt` has pytest + httpx only).

## Method

**Pass 1: dependency and usage.**
- Dart: a full import graph from `lib/main.dart` (plus `lib/dev/gallery_main.dart`, the
  dev-only gallery entry) and a declaration/reference count across `lib/` and `test/`.
- Python: an AST scan of every definition against every load-context name and attribute,
  string literals counted separately for `getattr`-style access.
- TS/JS: an export/import graph per app.
- Assets: pubspec entries, dynamic paths (`assets/categories/$key.png`,
  `/categories/${key}.webp`, `${base}-p`), HTML and the built bundles.
- Dependencies: every manifest entry against real imports.
- Routes: all 134 FastAPI routes matched against path patterns in the app and admin
  clients.

**Pass 2: impact and regression (independent).**
- Whole-repo `git grep`, which also covers docs, CI, Dockerfiles and config.
- `codebase-memory` inbound call traces (reliable for Python, checked against
  `run_retention`; unreliable for Dart static calls, so not trusted there).
- git history: when and why each item stopped being used.
- **Then the candidates were actually removed** in the scratch worktree, and the
  compiler and test suites ran there. Dart has no runtime reflection in Flutter, so a
  clean `flutter analyze` after removal proves there is no remaining static reference.

| Pass 2 run (all candidates applied) | Result |
|---|---|
| `flutter pub get` | ok; `pubspec.lock` loses only the 8-line `cupertino_icons` entry |
| `flutter analyze --no-fatal-infos` | **No issues found** |
| `flutter test` | **1,095 passed**, identical to baseline |
| backend `py_compile` + CI list | **915 passed, 8 skipped**, identical to baseline (warnings 1,005 → 1,004: the removed schema's old-style `class Config`) |

---

## A. Confirmed unused, proposed for removal (low risk)

### Batch 1: Flutter app

| ID | What | Purpose / evidence | Pass 1 | Pass 2 | Risk |
|---|---|---|---|---|---|
| F1 | `cupertino_icons` in `pubspec.yaml` (+ lock entry) | Template default for the Cupertino icon font. Zero `CupertinoIcons` uses in `lib/` or `test/`, zero `package:cupertino_icons` imports, and nothing depends on it transitively. | unused | removed: analyze clean, lock diff is only this package | Low. Drops one bundled font. Confirm with `flutter build apk --debug`. |
| F2 | `lib/placeholder_page.dart` (38 lines) + `Widget? targetPage` → `Widget targetPage` in `account_settings_page.dart` | Only reachable as the `?? PlaceholderPage(...)` fallback. All four `_item` call sites pass a non-null `const` page, and `account_settings_page.dart:169` records that the placeholder rows were removed on purpose. | unreachable at runtime | the non-nullable type now *proves* no caller passes null; analyze clean | Low |
| F3 | `ConnectService.isConnected` (`connect_service.dart:36`) | Getter with no reader anywhere. | 1 occurrence (its own) | analyze clean | Low |
| F4 | `SettingsService.isEnabledCached` (`settings_service.dart:148`) + rewording the comment at :119 that names it | `proximity_alert_service.dart:77` now reads `notif_device` directly. The comment's claim that it reads `isEnabledCached` is out of date. | unused | analyze clean | Low |
| F5 | `BiometricAvailability.hasEnrolledBiometrics` (`biometric_auth_sheet.dart:42`) | "Used only to word the UI" — the UI no longer does. `isAvailable()` is the live check. | unused | analyze clean | Low |

### Batch 2: Backend

| ID | What | Purpose / evidence | Pass 1 | Pass 2 | Risk |
|---|---|---|---|---|---|
| B1 | `purge_old_telemetry` (`main.py:6767`) + its `from retention import TELEMETRY_RETENTION_DAYS` (`main.py:6674-6676`) | Superseded: `run_scheduled_maintenance` → `run_retention` owns `telemetry_events` at 30 days (`main.py:6417` says so). The docstring still says 90 days, and the import's comment ("kept for the admin analytics copy that quotes it") is false: nothing quotes it. | 0 refs (AST), 0 string refs | 0 callers in the call graph; whole-repo grep 1 hit; tests identical | Low. Dead code only, nothing is deleted from the database. |
| B2 | `DeletionRequestSchema` (`main.py:2038`) | Pydantic schema no route uses as a model. | 0 refs | grep 1 hit; tests identical | Low |
| B3 | `_ConnectWSManager.online_count` (`main.py:10425`) | Property never read. Admin stats use `online_emails`. | 0 refs | 0 callers | Low |
| B5 | `LLM_REQUEST_RETENTION_DAYS` (`retention.py:54`) | A window for an `llm_requests` table that doesn't exist. No policy uses it. | 0 refs | grep 1 hit | Low |
| B6 | `ExternalPlace.all_names` (`knowledge/types.py:32`) | Two-line helper. `matching.py` reads `alternative_names` itself. | 0 refs | 0 callers | Low |
| B7 | `test_itinerary_engine.py` line in `backend/.dockerignore` | That file went with the legacy engine, and `test_*.py` already covers the top-level tests. (Correction from review: `.dockerignore` patterns match from the build-context root, so the 18 tests in `itinerary/` and `knowledge/` still ship via their `COPY` lines. That predates this branch; see follow-ups.) | — | `.dockerignore` only | Low |

### Batch 3: Admin dashboard

| ID | What | Evidence | Risk |
|---|---|---|---|
| A1 | `public/favicon.svg` | Vite's default purple logo. Its last `<link>` was removed in `796482a` (2026-07-25). | Low |
| A2 | `public/icons.svg` | Vite template social-icon sprite (Bluesky, …), never referenced. | Low |
| A3 | `public/goyo-icon-512.png` | Added in `796482a`, never referenced (no manifest, no `<link>`). | Low |

Pass 1: zero references in `index.html` / `src/`. Pass 2: the production build's
`dist/` (index + every JS/CSS chunk) has **0** references to any of the three.
The website's own `goyo-icon-512.png` is a different file, is used, and is **not** touched.

### Batch 4: Stale config and docs (no runtime effect)

| ID | File | Stale because |
|---|---|---|
| R1 | `.github/workflows/cd.yml` | A commented-out `deploy:` job `needs: backend-image`, a job that no longer exists, and the header still says this workflow pushes the backend image (it says itself, further down, that it doesn't). Remove the dead block and fix the header line. |
| R2 | `.claude/skills/dev-workflow/SKILL.md:75` | The backend baseline row runs `pytest test_itinerary_engine.py`, which was deleted. Point it at the `ci-backend.yml` file list. |
| R3 | `scripts/build-release.sh:8,69` + `release-symbols/README.md` | They say "commit `release-symbols/<build>` before uploading". Since +14 that directory is gitignored (`.gitignore` says archive off-machine), so following the instruction silently does nothing. Reword only: **no behaviour change, no symbol file touched.** |
| R4 | `CODEBASE_MAP.md` | Lists `offline_maps_page.dart` and `offline_router.dart` (both deleted 2026-09-12) and says `google-services.json` "is not committed yet" (it is). File counts are stale. Refresh after the batches land, including the removals above. |

---

## B. Needs your explicit approval (security, production, data or outward-facing)

| ID | Item | Recommendation | Why it is gated |
|---|---|---|---|
| P1 | **F6:** `InputSanitizer.clean` and `.isValidEmail` + the three regexes only they use (`secure_http.dart:298-317`) | Remove. Nothing calls either one. The live username check (`isValidUsername`) and the backend's `SanitizationMiddleware` stay. Verified in Pass 2: analyze clean. | Security-adjacent. Removing uncalled code weakens nothing, but you asked to gate security items. |
| P2 | `backend/production_init.py` | **Delete**, and update `PRODUCTION_CHECKLIST.md:11` and the map. It is a destructive SQLite-only wipe script (`goyo.db`). Production is Postgres, so it cannot even reach the real database. It hard-codes `admin@goyo.com` and `test@goyo.com` / `test1234`, and `COPY *.py` ships it **inside the production image**. Still in git history. | Production and data related |
| P3 | `run_with_usb.bat` starts `python main.py` | **Modify** it to run `venv\Scripts\python.exe dev_sqlite.py`. `dev_sqlite.py`'s own docstring explains that `main.py` loads `backend/.env`, i.e. the **live Supabase pool and R2 bucket**, so this "dev" script points a phone at production data. | Behaviour change to a dev entry point |
| P4 | `GoYo_App_Technical_Audit.pdf` (root) and `GoYo website/GoYonder_App_Details.pdf` | Delete. Both are from the 2026-07-19 initial commit, describe the SQLite-era stack, and are referenced nowhere. `CODEBASE_MAP.md` supersedes them, and git history keeps them. | Your documents |
| P5 | Local git debris | `git branch -d` the three fully merged `claude/*` branches; `git branch -D tmp/merge-check` (a throwaway merge check of the already-merged iamjoyel/GoYo#20). `git worktree remove .claude/worktrees/eloquent-einstein-5434e5`: clean, detached at a merged commit, **277 MB**. Remove the empty `.worktrees/fcm-push` and `.worktrees/session-expiry` dirs. **Keep** `.claude/worktrees/cranky-pike-470859`: it holds the unmerged website-prerender branch (5 commits). | Irreversible for the branch refs (commits stay reachable from `main`) |
| P6 | Merged **remote** branches `origin/feat/prefs-category-pills`, `origin/perf/fast-open-p1` | Delete on GitHub. **Keep** `origin/cloudflare/workers-autoconfig` (your 2026-09-27 decision). | Outward-facing (push) |
| P7 | Ignored local test leftovers in `backend/`: `_test_*.db*`, `_var.db*` (6.4 MB, untracked) | Delete. Keep `dev_local.db`, `coin_secret.key` and `.env`. | Local files outside git |

## C. Obsolete but potentially required: keep (not proposed)

- **API routes no current client calls.** Removing a route breaks older installed builds.
  Revisit once every tester is on +42 or later.
  - `GET /api/app/places/in-bounds`: last client use was removed 2026-09-12 with the offline downloader.
  - `GET /api/connect/likes/{email}`: the app stopped calling it 2026-10-04, so **builds ≤ +41 still do**.
  - `GET /api/app/support/unread/{email}`: no client call found.
  - `GET /api/app/user/{email}/preference-profile`: covered by `test_learning.py`.
  - `POST /api/admin/maintenance/purge-deleted`: operator endpoint.
- `backend/backfill_image_variants.py`: re-runnable R2 maintenance for pre-variant uploads.
- `backend/seed_admin.py`, `dev_sqlite.py`: dev entry points (`.claude/launch.json` uses the latter).
- **Flutter `linux/`, `macos/`, `web/` (~40 files).** Not built by CI or release, but the code
  has macOS and web branches (`auth_config.dart`, `login_page.dart`, `push_service.dart`) and
  `flutter_launcher_icons` regenerates web icons. Dropping them is a product decision, not cleanup.
- `release-symbols/1.0.0+1…+13` (156 MB tracked): decodes crashes from shipped builds, and
  removing it from the tree would not shrink history.
- Root store-listing PNGs, the brand masters (`icon light/dark theme.PNG`) and
  `assets/icon/goyo_icon_dark.png` (source of `ic_launcher_dark`).
- `.agents/skills/` + `skills-lock.json`: agent tooling installed by the skills CLI, not app code.
- **Test-only seams kept on purpose:**
  - `choose_composer` / `LLMComposer`: doctrine rule 5's optional AI seam.
  - `preferences.profile_from_events`, `knowledge.scoring.final_candidate_score`,
    `key_service.unb64`, `PushService.registerForTest`, `countSpotLegs`,
    `SavedSpotsStore.lastLoadFailed`, `resetLocationSession`, `MeshRoutes.hopsTo`,
    `privacyPolicyPlainText`: exercised by tests.
- **Vocabulary entries unused today:** `GoYoMotion.momentumCurve`, `FieldLimits.locationName`.
- **Website `public/photos/saved-p-*`** (6 files, 552 KB): never requested, because the
  `saved` photo is not portrait. But `scripts/optimize-images.mjs` regenerates every
  portrait crop on each run, so deleting them would be undone.

## D. Uncertain: keep, needs a decision

| Item | Note |
|---|---|
| F7 `OfflineStore.deleteMeshThread` | Uncalled, but mesh chat has never run on two real phones and "delete conversation" is the obvious next feature. Removing it passed Pass 2. Keep unless you say otherwise. |
| B4 `_build_hog` (`main.py:8292`) | Uncalled. Its docstring argues for keeping it as a named rebuild hook. Removing it passed Pass 2. Your call. |
| `VISITED_PLACE_WEIGHT` (`preferences.py:77`) | Declared ("completing a place is stronger than saving one"), never read: visits teach the profile nothing. This is **missing wiring** (recurring bug shape 5), not dead code. **Do not delete.** Decide whether visits should feed learning. |

## E. Found during the audit — not cleanup, no change proposed here

1. **P3 above** (`run_with_usb.bat` → production data) is the one real hazard.
2. The Privacy Policy (`legal_pages.dart:272`, `legalContent.js:46`) says diagnostics are kept
   **90 days**; `retention.py` deletes them at **30**. Keeping less than promised is compliant,
   but the texts disagree.
3. `backend/.env.example` documents 11 of ~25 `GOYO_*` variables. Missing: R2, FCM,
   `KEY_WRAP`, `KNOWLEDGE_*`, `PUBLIC_DOCS`.
4. The website's local `node_modules` is stale (see baseline).
5. ~1,000 Pydantic v2 / `utcnow` deprecation warnings in backend tests. This is a migration,
   not a cleanup.

---

## Proposed execution (after approval)

Run under the dev workflow: worktree `.worktrees/codebase-cleanup` on branch
`chore/codebase-cleanup`, **one commit per batch**, then a PR to `main`. Edits use the
Edit tool or exact-match scripts with a per-edit "matched once" assertion. **No `dart
format` / whole-file formatter on existing files** (house rule: surgical diffs), so
"formatting" means `git diff --stat` stays proportional and nothing is reflowed.

| Batch | Contents | Checks after the batch |
|---|---|---|
| 1 Flutter | F1–F5 (+ P1 if approved) | `flutter pub get` · `flutter analyze --no-fatal-infos` · `flutter test` · `flutter build apk --debug` (CI's compile check) |
| 2 Backend | B1, B2, B3, B5, B6, B7 (+ P2 if approved) | `py_compile` · CI pytest list, env-isolated · `docker build` runs in CI on the PR (no local Docker) |
| 3 Admin | A1–A3 | `npm run lint` · `npm run build` · grep `dist/` for the removed names |
| 4 Config/docs | R1–R3 (+ P3) | YAML parse of `cd.yml` · `bash -n scripts/build-release.sh` |
| 5 Map | R4 `CODEBASE_MAP.md` refresh | — |
| Local housekeeping | P5, P7 (and P6 only on an explicit yes) | `git worktree list`, `git branch -vv` before/after |

After every batch: review `git diff`, compare test counts with the baseline (any
change in counts is investigated, not explained away), and revert the batch on any
failure that is not understood. Final: an independent read-only review of the whole
diff (phase 6), then the PR. CI provides the Docker build and the Postgres-only tests.

## Limitations

- No local Docker, Postgres or iOS build, so those checks rely on CI after the PR opens.
- Dart symbol scanning used regex declaration matching. Its blind spot is false
  *negatives* (a dead method sharing a name with a live one), never false positives.
  Every proposed item was compile-checked.
- Route usage was matched against the current app and admin source. Older installed
  builds can call routes the current source doesn't, which is why no route is proposed.

## Execution log (2026-10-15)

Approved: batches 1–4, P1–P7. Kept by decision: F7 `deleteMeshThread`, B4 `_build_hog`.
Base moved during the audit to `5aba5ec` (PR #22 touched only `ci-flutter.yml`).

| Batch | Commits | Checks (actual) |
|---|---|---|
| 1 Flutter + P1 | `ff7e3f4`, `05b4a2d` | analyze 0 issues · 1,095 tests passed · `flutter build apk --debug` built |
| 2 Backend + P2 | `21bb851`, `51490ff` | py_compile ok · CI list 915 passed, 8 skipped (= baseline) |
| 3 Admin | `a1939e3` | lint ok · build ok, JS/CSS hashes identical · 0 refs in dist |
| 4 Config/docs, P3, P4 | `e134f1f`, `d8ff5a0`, `bfc54ed` | `bash -n` ok · cd.yml parses to the same job graph |
| 5 Map | `97c7830` | — |

Housekeeping: P5 done (4 local branches, eloquent-einstein worktree, `.worktrees/fcm-push`);
`.worktrees/session-expiry` is empty but held open by another process, left in place.
P6 needed nothing: GitHub had already deleted both branches. P7 done, plus the 18 test
images my own baseline run wrote to `backend/uploads/`.

**Not done:** the independent phase-6 review was started and stopped at the usage
limit, so it has not run. Branch not pushed, no PR.

## Phase 6 review (independent, read-only)

Result: **0 critical, 0 major.** Every removed symbol, file and asset has no live
reference left anywhere, telemetry is still purged by `retention.py`, diff hygiene is
clean, and `flutter analyze` is clean again.

Fixed on the branch:
- **Map:** the `reload=True` claim, `main.py` line count and last anchor, and the §6 test counts.
- **Checklist:** the note now says the script also wiped local `uploads/`, and sits below the table.
- **Skill:** the env description now includes `GOYO_SEED_SAMPLE=0`.
- **`run_with_usb.bat`:** checks for `dev_sqlite.py` and pins `GOYO_DEV_PORT=8000`.
- **This record:** the B7 rationale is corrected.

Left as follow-ups (outside the approved scope):
- `cd.yml` still grants an unused `packages: write`.
- `.dockerignore` should add `**/test_*.py`, which changes image contents.
- `account_settings_page.dart` passes `const XPage()` into `_item`. Its builder then
  returns one const instance: the frozen-palette case `route_rebuild_test.dart` forbids,
  which slips past the test's regex. Behaviour is unchanged by this branch.

Behaviour notes for `run_with_usb.bat` → `dev_sqlite.py`: no auto-reload, and a
`127.0.0.1` bind means USB or the emulator only, not Wi-Fi. The local DB and dev JWT
secrets mean a phone signs in again against the local backend.
