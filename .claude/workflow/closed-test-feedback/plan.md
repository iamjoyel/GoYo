# Closed-test feedback + active testers — plan

Branch `feat/closed-test-feedback`, worktree `.worktrees/closed-test-feedback`. Design: `design.md` (approved 2026-09-24).

**Conventions for every task:**
- Surgical diffs. Never run `dart format` or any formatter on an existing file.
- Match the surrounding comment density: this codebase writes *why* comments, not *what* comments.
- Run backend tests from `backend/` with `"/o/GoYo App/backend/venv/Scripts/python.exe" -m pytest`.
- Never `git add -A`. Stage named paths only.
- Commit with `git commit -F <file>` and end the message with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Baseline (phase 2, before any change)

All green on `75abf8a`, 2026-09-24:
- **backend:** `py_compile main.py` OK; the CI pytest list → **692 passed**, 192 warnings (utcnow deprecation, pre-existing).
- **flutter_app:** `flutter analyze --no-fatal-infos` → No issues found; `flutter test` → **595 passed**.
- **admin_dashboard:** `npm run lint` clean; `npm run build` OK.

---

## Backend

### Task 1 — AppFeedback model + retention policy (TDD)
- **Files:**
  - `backend/main.py`: add the model right after `class SupportMessage` (~line 760).
  - `backend/retention.py`: add a constant and a policy.
  - `backend/test_retention.py`
- **Change:**
  - Add `class AppFeedback(Base)`, `__tablename__ = "app_feedback"`, with the columns listed in design.md → Data & API changes. All timestamps are ISO strings, like `SupportMessage`. Docstring: anonymous by default; `user_email` only from a verified token; triage record for the closed test.
  - In `retention.py`, add `FEEDBACK_RETENTION_DAYS = 365` and a `RetentionPolicy(name="app_feedback", table="app_feedback", max_age_hours=FEEDBACK_RETENTION_DAYS*24, why=...)`.
- **Tests (red first):**
  - In `test_retention.py`, add `test_feedback_older_than_a_year_goes`: 400-day-old row is removed, 30-day-old row is kept.
  - Add `session.query(main.AppFeedback).delete()` to the `db` fixture.
- **Verify:** `pytest test_retention.py test_schema_migrations.py -q` → all pass.
- **Done when:** the new test goes red before the change and green after.

### Task 2 — `POST /api/app/feedback` (TDD)
- **Files:**
  - `backend/main.py`: add the endpoint after the support block (after `admin_support_reply`, ~3878).
  - New `backend/test_feedback.py`: scratch-DB header copied from `test_admin_stats_trend.py` lines 1–45, with its own `_test_feedback.db`.
- **Change:**
  - `FeedbackSendSchema(kind="other", text, screen="", install_id="", app_version="", platform="", os_version="", device_model="")`.
  - Constants: `FEEDBACK_KINDS = ("bug","idea","praise","other")`, `FEEDBACK_STATUSES = ("New","Planned","Fixed","Won't fix")`, `FEEDBACK_MAX_LEN = 2000`.
  - Per-IP limiter `_FEEDBACK_HITS`, 5 per 600 s, the same shape as `_TELEMETRY_HITS` at ~5760.
  - `text = sanitize_text(...).strip()[:2000]`; empty text → 400 `"Feedback is empty"`.
  - An unknown kind becomes `"other"`.
  - `user_email = (bearer_email(request) or "").strip().lower() or None`. The request body has no email field at all.
  - The other string fields are capped like telemetry (install_id 64, app_version 20, platform 20, os_version 40, device_model 60, screen 60).
  - `status="New"`, `created_at=datetime.now().isoformat()`.
  - Return `{"status": "received", "id": row.id}`.
- **Tests:**
  - `test_guest_feedback_is_stored_without_an_account`
  - `test_signed_in_feedback_carries_the_token_email`
  - `test_an_email_in_the_body_is_never_trusted`: body carries `"email":"victim@x.com"` with no token → the stored `user_email` is None.
  - `test_empty_feedback_is_rejected`
  - `test_unknown_kind_becomes_other`
  - `test_feedback_is_rate_limited_per_ip`: the 6th call → 429. Clear `main._FEEDBACK_HITS` at the start of each test.
- **Verify:** `pytest test_feedback.py -q`
- **Done when:** all of the above pass.

### Task 3 — admin list + patch (TDD)
- **Files:** `backend/main.py` (right after Task 2's endpoint), `backend/test_feedback.py`
- **Change:**
  - `GET /api/admin/feedback` returns:
    - `items`: newest first, each with id, kind, text, screen, app_version, platform, os_version, device_model, `from_account` (bool, never the email itself), created_at, status, fixed_in, admin_note.
    - `counts`: for each status.
    - `versions`: sorted distinct non-empty `fixed_in`.
    - Limit 500.
  - `FeedbackUpdateSchema(status: Optional[str]=None, fixed_in: Optional[str]=None, admin_note: Optional[str]=None)`.
  - `PATCH /api/admin/feedback/{feedback_id}`, with `actor: str = Depends(admin_actor)`:
    - 404 if the id is missing; 400 for a status not in `FEEDBACK_STATUSES`.
    - `fixed_in` is capped at 20 and `admin_note` at 500, both through `sanitize_text`.
    - `_audit(actor, "feedback_update", target=str(id), detail=status)`.
    - Returns `{"item": {...}}`.
  - Put the admin serialiser in a small `_feedback_row(r)` helper shared by both endpoints.
- **Tests:**
  - `test_admin_lists_feedback_newest_first_with_counts`
  - `test_admin_list_requires_admin`: no token → 401 from AccessGuard.
  - `test_admin_can_mark_fixed_in_a_version`
  - `test_unknown_status_is_rejected`
  - `test_patch_missing_id_404`
  - `test_admin_list_never_exposes_the_email`
- **Verify:** `pytest test_feedback.py -q`

### Task 4 — purge: anonymise feedback, delete support chat (TDD)
- **Files:** `backend/main.py` `purge_personal_data` (~4996, next to the "Reports … anonymised" block), `backend/test_feedback.py`
- **Change:**
  - `_n("app_feedback_anonymised", db.query(AppFeedback).filter(AppFeedback.user_email == email).update({AppFeedback.user_email: None}, synchronize_session=False))`
  - `_n("support_messages", db.query(SupportMessage).filter(SupportMessage.user_email == email).delete(synchronize_session=False))`
  - One comment line for each, explaining why: feedback is product input, kept anonymised; a support chat is a private conversation.
- **Tests:**
  - `test_purge_anonymises_feedback_but_keeps_its_text`
  - `test_purge_deletes_the_support_conversation`
- **Verify:** `pytest test_feedback.py test_connect_limits.py -q`

### Task 5 — active installs per day in analytics (TDD)
- **Files:** `backend/main.py` `get_analytics` (~2697–2890), `backend/test_admin_stats_trend.py`
- **Change:**
  - After the `dau_by_day` block, query `(TelemetryEvent.install_id, TelemetryEvent.created_at)` with `created_at >= days[0]`, `debug == False` and `install_id != ""`.
  - Bucket `ts[:10]` into sets. Output `active_installs_by_day = [{"date": d, "count": n}]` over `days`.
  - Add `"active_installs_7d"` to `client`: distinct install_ids in `tq`, with empty strings excluded.
  - Add `active_installs_by_day` to the returned dict at ~2883.
- **Tests:**
  - `test_active_installs_count_devices_not_events`: 2 events from install A and 1 from B on the same day → 2.
  - `test_debug_builds_are_not_testers`
  - `test_active_installs_series_spans_the_same_fourteen_days_as_dau`
- **Verify:** `pytest test_admin_stats_trend.py -q`

### Task 6 — CI list
- **Files:** `.github/workflows/ci-backend.yml` line 40
- **Change:** append `test_feedback.py` after `test_docs_gate.py`.
- **Verify:** `grep -c test_feedback.py .github/workflows/ci-backend.yml` → 1

---

## Flutter (invoke `anthropic-skills:apple-design` before Task 8)

### Task 7 — TelemetryService getters + FeedbackService (TDD)
- **Files:**
  - `flutter_app/lib/services/telemetry_service.dart`: add public read-only getters next to `_installId` (~61).
  - New `flutter_app/lib/services/feedback_service.dart`
  - New `flutter_app/test/feedback_service_test.dart`
- **Change:**
  - Add `String get installId => _installId;` and `Map<String, String> get device => _device;`. Find how `_device` is filled and reuse it, without duplicating the device lookup.
  - `enum FeedbackKind { bug, idea, praise }` with `wire` strings.
  - `class FeedbackService` with:
    - `static Map<String, dynamic> payload({required FeedbackKind kind, required String text, String screen = ''})`, built from `TelemetryService.appVersion`, `installId` and `device` (the same keys the telemetry batch uses).
    - `static Future<bool> send(...)`, which POSTs `/api/app/feedback` with `AuthService.authHeaders()` when signed in, a 20 s timeout, and returns `res.statusCode == 200`. Any throw → false.
- **Tests:** `payload` carries kind, trimmed text, app_version, and no `email` key.
- **Verify:** `flutter test test/feedback_service_test.dart`

### Task 8 — FeedbackPopover widget (TDD)
- **Files:** new `flutter_app/lib/widgets/feedback_popover.dart`, new `flutter_app/test/feedback_popover_test.dart`
- **Change:**
  - `FeedbackPopover.show({required BuildContext context, String screen = '', Future<bool> Function(FeedbackKind, String)? send})`, where `send` defaults to `FeedbackService.send`.
  - Presented with `showGeneralDialog` in the `TripNotesPopover` pattern: blurred scrim, translucent card, `GoYoMotion.quick`, calm under reduced motion.
  - The card is centred horizontally and sits in the space **above the keyboard**: use `MediaQuery.viewInsetsOf(context).bottom` so the field is never covered. Scrollable inside.
  - Contents:
    - Title "Send feedback" with a close button.
    - `SoftSegmented<FeedbackKind>`: Problem / Idea / Something I liked.
    - `SoftField(maxLines: 5, maxLength: 2000, hint: "What happened, and on which screen?")`
    - `SoftButton.primary('Send', loading: sending)`, disabled while the text is empty.
  - On success, the card's body swaps to a thank-you state ("Thanks — we read every one. Fixes show up in the next update's notes.") with a Done button.
  - On failure, show `SoftNotice.error("Couldn't send that. Check your connection and try again.")` and keep the text.
  - Exactly **one** `Material(type: MaterialType.transparency)` at the layer root, as TripNotesPopover does. Never a transparent Material around a tappable subtree (bug shape #7).
- **Tests:**
  - Send is disabled while the field is empty.
  - A fake send that returns true → the thank-you state shows.
  - A fake send that returns false → the error shows and the typed text survives.
  - The kind picker passes the chosen kind to `send`.
- **Verify:** `flutter test test/feedback_popover_test.dart`

### Task 9 — entry points
- **Files:**
  - `flutter_app/lib/profile_page.dart`: the Support `_menuCard` (~512).
  - `flutter_app/lib/help_page.dart`: the "Still stuck? Ask us" section (~249).
  - Tests in `test/feedback_popover_test.dart`.
- **Change:**
  - Profile: a second `_menuItem(Icons.rate_review_rounded, 'Send feedback', 'Tell us what to fix or add', () => FeedbackPopover.show(context: context, screen: 'profile'))`.
  - Help: under the caption, a `SoftButton.secondary(label: 'Send feedback', icon: Icons.rate_review_rounded, onPressed: ...)` with `screen: 'help'`.
  - This button is shown to guests **and** signed-in users. Change the guest caption to "Sign in to chat with us, send feedback below, or email $kSupportEmail."
- **Tests:** HelpPage pumped signed out shows a "Send feedback" button that opens the popover. Mock prefs via `SharedPreferences.setMockInitialValues({})`.
- **Verify:** `flutter test test/feedback_popover_test.dart`, then `flutter analyze --no-fatal-infos`

### Task 10 — version 1.0.0+39
- **Files:** `flutter_app/pubspec.yaml` line 19
- **Change:** `version: 1.0.0+39`
- **Verify:** `grep -n "^version:" flutter_app/pubspec.yaml` → `1.0.0+39`
- **Note:** release builds must pass `--dart-define=GOYO_APP_VERSION=1.0.0+39`.

---

## Admin dashboard

### Task 11 — api.ts types + calls
- **Files:** `admin_dashboard/src/api.ts`: add the `Analytics` interface (~220) and methods near `supportThreads` (~346).
- **Change:**
  - `active_installs_by_day: DayPoint[]`, plus `active_installs_7d: number` inside the client type.
  - `export interface FeedbackItem {...}`
  - `export type FeedbackStatus = 'New' | 'Planned' | 'Fixed' | "Won't fix"`
  - `feedback: () => axios.get<{items: FeedbackItem[]; counts: Record<string, number>; versions: string[]}>(\`${ADMIN}/feedback\`).then(r => r.data)`
  - `updateFeedback: (id: number, patch: Partial<Pick<FeedbackItem,'status'|'fixed_in'|'admin_note'>>) => axios.patch(...)`
- **Verify:** `npm run build`

### Task 12 — Feedback page + route + sidebar
- **Files:**
  - New `admin_dashboard/src/pages/Feedback.tsx`, following `pages/Support.tsx` for layout, toast use and `errorMessage`.
  - `src/App.tsx`: add `<Route path="feedback" …>`.
  - `src/components/Sidebar.tsx`: add `{ name: 'Feedback', icon: <MessageSquareHeart/> or <Inbox/>, path: '/feedback' }` after Support.
- **Change:**
  - Status filter chips showing counts.
  - A table with: date, kind, text, version, device, account or guest, a status `<select>`, a `fixed_in` input (saved on blur) and a note (saved on blur).
  - A **Release notes** panel: choose a version from `versions`, and it builds `Based on tester feedback:\n• <text trimmed to 80 chars>` for items where `status === 'Fixed' && fixed_in === v`, with a Copy button.
- **Verify:** `npm run lint && npm run build`

### Task 13 — Active tester devices series on Analytics
- **Files:** `admin_dashboard/src/pages/Analytics.tsx` lines 7–12, plus the KPI row (~83).
- **Change:**
  - Add `'active_installs_by_day'` to `Series`, with the label `'Active tester devices'`.
  - Add a KPI `{ label: 'Active devices (7 days)', value: data.client.active_installs_7d, trend: data.active_installs_by_day }`.
  - Add a small caption: "Counts installs with crash reporting on — a floor, not a total."
- **Verify:** `npm run lint && npm run build`

---

## Final verification (phase 7)
- Re-run the baseline set for backend, flutter_app and admin_dashboard.
- Runtime checks:
  - Local backend (`dev_sqlite.py`): send feedback over HTTP as a guest, with a token, and with a spoofed email; hit the rate limit.
  - Admin in the preview: triage an item and generate release notes.
  - Emulator on a debug build: send feedback from Profile and from Help, both signed in and signed out; try it offline.
