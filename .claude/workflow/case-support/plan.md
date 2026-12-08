# Cases + GoYo Chat Support: task plan

The design is `design.md` in this folder, approved 2026-12-06. This file covers **PR 1, the server**. PR 2 (admin panel) and PR 3 (app) get their own task lists once PR 1's API is settled, because their tasks name its exact fields.

- **Branch:** `feat/case-support`, in worktree `.worktrees/case-support`.
- **Base:** main at f371452.
- **Rules:** surgical diffs; CRLF kept in `main.py`; no `sed -i` on `main.py`; tests first; one commit per red → green → refactor cycle.

## Baseline (phase 2)

Recorded below once the run finishes. Command (from `backend/`):

```
GOYO_DATABASE_URL=sqlite:///./_ci.db GOYO_SEED_SAMPLE=0 GOYO_NEARBY_DEV_CA=1 \
GOYO_R2_*= GOYO_RESEND_API_KEY= venv python -m pytest <ci-backend.yml list> -q
```

Result on 2026-12-06 at f371452: **2,680 passed, 53 skipped, 0 failed** (104 files plus `itinerary/ knowledge/ trails/`, 4 min 35 s). The skips are the Postgres-only tests, which need `GOYO_TEST_POSTGRES_URL`. Any new failure later is a regression.

## Decisions made while planning

- **Support inbox list.** One query grouped by (address, conversation). The general thread is the group whose `conversation_id` is NULL. It stays at five statements, so `test_admin_support`'s statement-count guard still holds.
- **General thread notes** are keyed by `users.id`, not the address, so no new MOVED column.
- **Appeals.** The app has no screen for `/api/moderation/restrictions` today. The owner's case conversation gets `POST …/conversations/{ref}/appeal`, which finds the case's own action on the server, so no action id is ever sent.
- **Admin bell.** A small `GET /api/admin/cases/attention` returns `{new, urgent}` for the Topbar, beside its pending-deletions fetch.
- **"Hidden" photos.** Shown to their owner with `status: "pending"` (what every app build already understands) plus `hidden: true` for new builds.
- **Evidence key binding.** The sealing key is derived from purpose `case-file` and the file's random storage name, so a blob copied onto another key opens nothing.

## Tasks

Each task: files → change → verify → done when. `T` means `backend/` and tests run with the baseline env. Line anchors are main.py at f371452.

### A. Roles

**A1. Sealing bytes in key_service**
- **Files:** `backend/key_service.py` (beside `wrap_evidence`, line 139); new `backend/test_case_files.py`.
- **Change:** `seal_file(name: str, raw: bytes) -> bytes` and `open_file(name: str, blob: bytes) -> Optional[bytes]`. Raw nonce plus ciphertext, no base64, key `_derive("case-file", name)`.
- **Verify:** `pytest test_case_files.py -k seal`.
- **Done when:** a round trip works; a blob under another name or a flipped byte gives None.

**A2. A pure permission table**
- **Files:** new `backend/admin_roles.py`; new `backend/test_admin_roles.py`.
- **Change:**
  - Roles: `ADMIN_ROLES = ("super_admin", "moderator", "support_agent", "read_only")`.
  - `PERMS = {role: frozenset(...)}`, with perms `case.view`, `case.manage`, `case.message`, `evidence.view`, `photo.moderate`, `photo.remove`, `account.restrict`, `account.suspend`, `settings.moderation`, `roles.manage`.
  - `effective(role)`: NULL means super_admin; unknown means read_only.
  - `has(role, perm)`.
  - `allows(role, method, path)`: regex rules, `super_admin` allows everything, `read_only` allows GET except the evidence and export paths, the other two roles have explicit allowlists, everything else is denied by default.
- **Verify:** `pytest test_admin_roles.py`.
- **Done when:** every cell of the design's role matrix is asserted.

**A3. The `users.admin_role` column**
- **Files:** `main.py`: `User` (1352) and `_ADDITIVE_COLUMNS` (2313).
- **Verify:** `pytest test_schema_migrations.py test_admin_roles.py`.
- **Done when:** the column exists on a migrated database and on a fresh one.

**A4. AccessGuard enforces the role**
- **Files:** `main.py`: `_admin_refusal` (2709).
- **Change:**
  - Read `u.admin_role` and put the effective role on `request.state.admin_role`.
  - When `admin_roles.allows` is false, answer **403** `"Your admin role can't do this"` and write `_audit_limited(..., "admin_permission_denied")`.
  - The 401 path is unchanged.
- **Verify:** tests for the grandfathered NULL admin (all allowed), read_only (POST is 403, GET is 200), moderator on `/api/admin/users` (403), and that the 403 never signs the panel out.
- **Done when:** those tests and the existing admin suites pass.

**A5. A test walks every admin route**
- **Files:** `test_admin_roles.py`.
- **Change:** walk every route in `main.app.routes` under `/api/admin`, turning its template into a sample path, and assert each role's outcome against an explicit expected-access map. A new route nobody classified fails the test.
- **Verify / done when:** green.

**A6. `/me`, the role editor, and the login response**
- **Files:** `main.py`.
- **Change:**
  - `require_perm(perm)` dependency.
  - `GET /api/admin/me` returns `{email, user_name, admin_role, permissions}`.
  - `PUT /api/admin/users/{id}/admin-role` needs `roles.manage`. It refuses changing your own role, and refuses demoting the last effective super admin (409).
  - The existing `PUT …/role` (6069) sets `admin_role = "read_only"` when it promotes someone to Admin and clears it on demotion.
  - verify-code (5638) returns `admin_role`.
  - Audit `admin_role_change`.
- **Verify:** tests for each refusal and for the default on promotion.
- **Done when:** green.

### B. Data model

**B1. New tables**
- **Files:** `main.py`, beside `PhotoReport` (1958).
- **Change:** `ReportCategory`, `SupportConversation` (unique `ref`; unique `(case_id, party)`; `user_id` FK CASCADE; `case_id` FK CASCADE), `CaseFile` (unique `ref`, unique `storage_key`), `CaseEvent`, `InternalNote`, `SupportIdentity`. Each gets a docstring saying what it is for and what must never leak.
- **Verify:** `py_compile`, then `pytest test_schema_migrations.py`.
- **Done when:** create_all builds them on a fresh database.

**B2. New columns on existing tables**
- **Files:** `main.py`: `_ADDITIVE_COLUMNS`, `_ADDITIVE_INDEXES`, and a guarded `CREATE UNIQUE INDEX IF NOT EXISTS ux_photo_reports_case_ref … WHERE case_ref IS NOT NULL`.
- **Change:**
  - `photo_reports`: case_ref, description, client_ref, owner_id, status, priority, assignee_email, duplicate_of, updated_at.
  - `support_messages`: conversation_id, identity, author_email, kind.
  - `moderation_actions`: case_id.
  - Model attributes to match.
- **Verify:** `pytest test_schema_migrations.py test_photo_review.py test_admin_support.py`.
- **Done when:** green; old rows read as NULL.

**B3. Address columns classified**
- **Files:** `main.py`: `ACCOUNT_EMAIL_COLUMNS` (14277).
- **Change:** `PhotoReport.assignee_email` and `SupportConversation.assignee_email` are MOVED. `SupportMessage.author_email`, `CaseEvent.actor` and `InternalNote.author_email` are HISTORY.
- **Verify:** `pytest test_account_ownership.py`.
- **Done when:** green.

**B4. Seeds and readers**
- **Files:** `main.py`.
- **Change:**
  - Seeds, insert-if-missing under the schema lock: the six categories (labels from `PHOTO_REPORT_REASONS`; hides_photo for the four in `PHOTO_REPORT_HIDING_REASONS`; default priority High for explicit and hate_violence) and the two identities.
  - Constants: `CASE_STATUSES`, `CASE_PRIORITIES`, `CASE_SOLVED = ("Resolved", "Rejected", "Closed")`, and `CASE_STATUS_LABELS` (the user-facing wording).
  - Readers: `_case_status_expr()` and `_case_priority_expr()` (COALESCE with the legacy rule), `_new_case_ref(db)` (`GY-` + 6 Crockford characters, retried on collision), and `_opaque_ref()`.
- **Verify:** a test that seeding twice changes nothing and keeps an admin's label edit; a test of how legacy rows read.
- **Done when:** green.

### C. Evidence files

**C1. Storing a file**
- **Files:** `main.py`, near `_store_upload` (519).
- **Change:**
  - `CASE_FILE_MAX_BYTES = 10 MB` and `_store_case_file(data, uploader, uploader_id) -> CaseFile`.
  - Check the bytes, allowing JPEG, PNG and WebP only. Re-encode, dropping metadata and keeping orientation, with a 2400 px cap. Seal with `seal_file`.
  - Store at R2 `evidence/<uuid>.bin` with `CacheControl: private, no-store`, or `private_uploads/` locally. The row is unclaimed: no conversation yet.
  - `RequestBodyGuard` gets an 11 MB limit for `/api/app/support/files` and `/api/admin/support/files` only.
- **Verify:** tests that EXIF/GPS is gone, a GIF is refused, more than 10 MB is refused, and the stored bytes are not an image.
- **Done when:** green.

**C2. Upload routes**
- **Change:** `POST /api/app/support/files` (bearer account, `_ration` 30 an hour) and `POST /api/admin/support/files` (`case.message`). Both return `{file_token, width, height, bytes}`.
- **Verify / done when:** tests green.

**C3. Reading a file**
- **Change:**
  - `GET /api/app/support/files/{ref}`: your own upload, or an admin file in your own conversation; everything else is 404.
  - `GET /api/admin/support/files/{ref}`: a reporter's or owner's file needs `evidence.view`; an admin's own files need `case.view`. Headers: `private, no-store` and `nosniff`.
  - Each admin evidence view writes a case event.
- **Verify:** tests that the owner can't open the reporter's file, a stranger gets 404, and a support_agent gets 403 on evidence.
- **Done when:** green.

**C4. Deletion knows `evidence/`**
- **Files:** `media_object_keys` (680) and `_media_in_use` (786).
- **Change:** `/uploads/evidence/<name>` is one object; it is in use while a CaseFile with that key has no `deleted_at`.
- **Verify:** `pytest test_media_erasure.py test_case_files.py`.
- **Done when:** green.

### D. Reports become cases

**D1. Report route v2**
- **Files:** `report_visit_photo` (11839).
- **Change:**
  - The category comes from `report_categories` (enabled only; 400 otherwise), and `hides_photo` from that row.
  - New optional fields: `description` (sanitised, at most 1,000), `file_tokens` (at most 5, your own and unclaimed), `client_ref`.
  - The route sets owner_id, case_ref, default priority and status New; creates the reporter's conversation; claims the files; writes the automatic "We've received your report" message (identity goyo_support, no push, because the sender is right there); and writes `case_events` "created".
  - Returns `{status: "reported", case_ref, conversation_ref, status_label}`.
  - A duplicate with the same client_ref returns 200 and the same case; otherwise it stays a 409.
  - The old `{reason}` body still works.
- **Verify:** `pytest test_photo_review.py test_cases.py -k report`.
- **Done when:** green, including the existing auto-hide tests.

**D2. `GET /api/app/report-categories`**
- **Change:** enabled categories in order, `[{key, label}]`.
- **Verify / done when:** test green.

### E. Support conversations: shared core, push, app routes

**E1. Push kind `support`**
- **Files:** `backend/push_service.py`; `test_push.py`.
- **Change:** the title is the identity name (clipped, falling back to "GoYo Chat Support") and the body is the fixed "Sent you a message.". Channel `goyo_updates`. Data `{type: "support", ref}`; the ref must match `^[A-Za-z0-9_-]{8,40}$` or it is dropped. Android tag `support-<ref>`.
- **Verify:** `pytest test_push.py`.
- **Done when:** green, with tests that no other payload key leaks.

**E2. One function posts every support message**
- **Files:** `main.py`.
- **Change:** `_post_support_message(db, *, user, conversation, sender, text, file_tokens, identity, author, kind, notify)`.
  - Writes the message, with `conversation_id` NULL for general.
  - Claims at most 3 files.
  - Touches the conversation or thread.
  - On a support → user message: one bell row per conversation (`type admin`, `kind support_message`, generic title and body, a refreshed unseen row rather than a new one, and only if in-app notifications are on); then, after the commit, `_push_to_devices(…, "support", {title, ref})` and `_connect_ws.push(email, {type: "support", ref})`.
  - Returns the app-shaped message.
- **Verify:** unit tests through the routes below.
- **Done when:** green.

**E3. App routes**
- **Change:**
  - `GET /api/app/support/conversations` and `GET`/`POST /api/app/support/conversations/{ref}/messages`. `general` is the legacy thread. The GET marks messages read and returns the newest 200.
  - Message shape: `{key, from, sender_name, official, kind, text, files: [{ref, width, height}], created_at}`, where `key` is an HMAC of the id.
  - Case header: `{case_ref, place_name, category_label, status_label, image}`. `image` only while the photo is publicly visible for the reporter; always for the owner unless deleted.
  - `GET /support/unread/{email}` counts every conversation.
  - The old `GET /support/messages/{email}` adds case messages prefixed `[Report GY-…] `.
  - Posting reuses the `support` and `support_day` budgets.
- **Verify:** `pytest test_support_conversations.py`. It includes privacy tests that no int id, no reporter field, no description, no other party's file and no admin address appears anywhere in the owner's JSON.
- **Done when:** green.

**E4. Appeal from a case**
- **Change:** `POST /api/app/support/conversations/{ref}/appeal {text}`. Owner conversations only; it files a `ModerationAppeal` on the case's live action, through the same rules as `/api/moderation/appeals`.
- **Verify / done when:** test green.

### F. Admin cases

**F1. `GET /api/admin/cases`**
- **Change:**
  - Filters: status, priority, category, assignee, unassigned, mine, from/to, and `q` (case ref, place name, username, or a numeric user id).
  - Paged 25; `counts` per status over the whole table.
  - Rows: case_ref (or `#id` for legacy), category label, priority, status, assignee, created/updated, place_name, thumbnail, the reporter's and owner's names and ids, evidence count, unread.
- **Verify:** tests, including a statement-count guard.
- **Done when:** green.

**F2. `GET /api/admin/cases/{id}`**
- **Change:** the full view. Reporter: reports made and reports upheld. Owner: photos, past cases and live actions. Both conversations' refs and ids, events, notes, actions and duplicates. Emails are left out, as in the photo reports list today.
- **Verify / done when:** test green.

**F3. `PATCH /api/admin/cases/{id}`**
- **Change:**
  - `{status?, priority?, assignee_email?, note?, escalate?}`, needing `case.manage`. One event per changed field; the note is attached to the event.
  - The assignee must be an active admin.
  - A status change posts a status line into the reporter's conversation, pushing only for "Awaiting More Information" and the solved statuses.
  - Escalate means Urgent plus Action Required plus an "escalated" event.
  - Solving sets the conversations Resolved and stamps when evidence becomes due for deletion; reopening clears both.
- **Verify / done when:** tests green.

**F4. Notes**
- **Change:** `POST /api/admin/cases/{id}/notes`, needing `case.message`.
- **Verify / done when:** test green.

**F5. Photo actions**
- **Change:**
  - `POST /api/admin/cases/{id}/photo {action, note, owner_message?}`.
  - keep → approved; hide → `moderation_status="hidden"`; restore → approved. All three need `photo.moderate`.
  - remove → `_delete_visit_photo`, needing `photo.remove`.
  - Each writes an event and an audit row. An `owner_message` goes into the owner's conversation, which is created if needed.
  - The public wall leaves "hidden" out (it already shows only NULL or approved). The owner's row reads `status: "pending"` plus `hidden: true`.
- **Verify:** `pytest test_cases.py test_visit_photo_edit.py`.
- **Done when:** green.

**F6. Account actions**
- **Change:**
  - Extract `_issue_moderation_action(...)` from `admin_issue_action` (18778), with no change in behaviour.
  - Add `photos_restricted` to `ACTION_KINDS`.
  - `POST /api/admin/cases/{id}/account-action {kind, days, message, note}`. `suspended` needs `account.suspend`; the others need `account.restrict`. `message` is the reason shown to the person and is also posted into the owner's conversation; `case_id` is set.
  - Visit photo add and replace refuse with 403 under a live `photos_restricted` or `suspended`.
- **Verify:** `pytest test_moderation_actions.py test_cases.py test_visit_photo_edit.py`.
- **Done when:** green.

**F7. Duplicates**
- **Change:** `POST /api/admin/cases/{id}/duplicate {of}`, taking a case ref or id. Sets `duplicate_of`, Closed, and an event on both cases.
- **Verify / done when:** test green.

**F8. Case messages**
- **Change:** `POST /api/admin/cases/{id}/messages {party, identity, text, file_tokens}`, needing `case.message`. The owner's conversation is created on the first message. A disabled or unknown identity is a 400.
- **Verify / done when:** test green.

**F9. The admin bell**
- **Change:** `GET /api/admin/cases/attention` returns `{new, urgent}`.
- **Verify / done when:** test green.

### G. Admin support inbox and settings

**G1. The list**
- **Change:** `admin_support_threads` (7156) groups by (address, conversation), with new filters `kind` (general|case), `case_ref` and `q`. Each row adds `kind`, `conversation_id`, `case_ref`, `category_label`. `waiting` and `counts` are per conversation. Still five statements.
- **Verify:** `pytest test_admin_support.py`, with its existing tests unchanged in meaning.
- **Done when:** green.

**G2. Conversation routes**
- **Change:**
  - Detail, PATCH (status and assignee), messages and notes at `/api/admin/support/conversations/{id}`, declared above `{email}`.
  - General-thread notes at `/api/admin/support/notes/{email}`, stored by users.id.
  - The existing general reply now goes through `_post_support_message`, so the traveller gets a push and a bell row. Status is still unchanged, and the 404 rule is kept.
- **Verify:** `pytest test_admin_support.py test_support_conversations.py`.
- **Done when:** green.

**G3. Settings**
- **Change:** `GET`/`POST`/`PATCH /api/admin/report-categories` and `/api/admin/support-identities`, needing `settings.moderation` to write. A key is generated from the label and never changes; seeded keys can be relabelled and disabled but never deleted.
- **Verify / done when:** tests green.

### H. Lifecycle

**H1. Sweeps**
- **Change:** in `run_scheduled_maintenance` (11102):
  - Evidence of cases and conversations solved more than 7 days ago is queued with `enqueue_media_deletion`, the rows get `deleted_at`, and an "evidence deleted" event is written.
  - Unclaimed files older than 24 hours are deleted.
  - `sweep_orphaned_case_files` over `evidence/`, modelled on the voice sweep.
- **Verify:** tests with a fake R2.
- **Done when:** green.

**H2. Purge and retention**
- **Change:**
  - `purge_personal_data` (10879): the person's conversations, messages, files (keys queued in the purge's one media job) and notes; `owner_id` set NULL on cases about their photos; the children of the cases they reported.
  - retention.py's photo_reports policy gets a cascade that removes case children and queues their files.
- **Verify:** `pytest test_retention.py test_media_erasure.py test_cases.py`.
- **Done when:** green.

**H3. Reserved names**
- **Change:** `validate_username` (247) and the first-name and Connect-name setters refuse names whose letters contain goyosupport, goyochatsupport, goyoteam or goyoofficial. Existing names are untouched.
- **Verify / done when:** test green.

**Progress (2026-12-06).** A–G and H1–H3 are built and committed; the full suite is 2,904 passed, 53 skipped, 0 failed. Two choices made while building H:
- A file is deleted only once its case (or general thread) has been solved for 7 days **and** the file itself is 7 days old, so an image sent after solving still gets its week.
- Sign-up's first and last name are checked as well as the setters named above (sign-up has one path, `signup_complete`).

A verification pass before H also found that a Moderator could lift a Super Admin's suspension (revoke it, or decide its appeal). Fixed in 1eb6842: both need `account.suspend` when the action is a suspension.

**H4. Finish**
- **Change:** add the new test files to `.github/workflows/ci-backend.yml`; update the main.py sections in `CODEBASE_MAP.md`; run the full baseline command; run `/code-review high` and write `review.md`.
- **Done when:** the suite is green, apart from the baseline's recorded failures.
- **Status (2026-12-06):** done. `/code-review high` found 3 major and 4 minor issues, all fixed test-first; one pre-existing item was left for old builds. The details and the deploy notes are in `review.md`, and `CODEBASE_MAP.md` has a case-support section.

## Then

1. PR 1 opened on your word.
2. PR 2's task list (admin panel), against PR 1's API.
3. PR 3's task list (app), with the apple-design skill first.
