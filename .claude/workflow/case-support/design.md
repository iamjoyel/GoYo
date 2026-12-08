# Photo reports become cases, plus GoYo Chat Support

## Context

Today a photo report is one tap: pick a reason and it's sent. There is no description, no screenshots and no case number. An admin can reply once, as a bell notice, from Photo review › Reports.

Support chat already exists (`help_page.dart` plus `support_messages`/`support_threads`), but it has gaps:
- it's text only, one thread per person;
- a traveller learns about a reply only by opening Get help: no push, no bell, no live update;
- a user without a Connect card can't reach anything chat-like on the Connect tab.

The admin panel has a single Admin role, and pages poll the server for updates; nothing pushes live.

You asked for a complete reporting, moderation, case-management and support system across the app, the server, the database, notifications and the admin panel. It must reuse what exists, never reveal who reported whom, and never penalise anyone automatically.

**Your decisions (asked 2026-12-06):**
- Support pushes say only "GoYo Chat Support sent you a message", never the text.
- Senders: GoYo Chat Support (the default) and GoYo Team; admins can add more later. No promotion sender.
- Evidence is images only: up to 5, 10 MB each. Evidence images are deleted from the bucket once the issue is solved.
- The Support chat opens without the fingerprint/PIN check.

## Shape: three stacked PRs, backend first

1. **Server:** cases, evidence, support conversations, roles, push, tests.
2. **Admin panel:** Moderation Centre, upgraded Support inbox, roles, settings.
3. **App:** report form with evidence, GoYo Chat Support screens, entry points, push routing.

Each PR leaves everything working. Older app builds keep working against the new server (see "Older app builds"). I follow the 7-phase /dev-workflow: I write design.md plus a task-level plan.md in a worktree and show you the task list before building. Merging, deploying and building happen only when you say so.

## Data (no Alembic: new tables via create_all; new columns nullable via `_ADDITIVE_COLUMNS`; nothing backfilled or rewritten)

**`photo_reports` becomes the case record.** No duplicate reports table. New columns:
- `case_ref`: a random `GY-XXXXXX` reference (Crockford base32, unique index), shown to travellers in place of any id.
- `description` (up to 1,000 characters) and `client_ref` (idempotency key).
- `owner_id`: the photo's owner at report time. Older rows read it through the photo.
- `status`, read through `_case_status_expr()` like `_support_status_expr`. Older rows read as New, or Resolved if already settled or closed.
- `priority`, `assignee_email`, `duplicate_of`, `updated_at`.

The values allowed in `status`, `priority` and the categories are listed in the next table. The unique constraint on (photo, reporter) stays, so one report per photo per account.

**New tables:**

| Table | Holds |
|---|---|
| `report_categories` | key, label, enabled, hides_photo, default_priority, sort. The six current keys are seeded once and never renamed; admins add, edit and disable categories. A seeded "hides photo" flag replaces `PHOTO_REPORT_HIDING_REASONS` (same four). |
| `support_conversations` | One row per case and party (reporter or owner), owned by `user_id` (CASCADE), with an opaque `ref`, status, assignee and resolved_at. The general "GoYo Chat Support" thread stays as today: messages with no conversation, plus the lazy `support_threads` row. |
| `case_files` | Evidence and chat attachments. Opaque `ref`, conversation, case, uploader (reporter / owner / admin), storage key, type, size, dimensions, sha256, deleted_at. |
| `case_events` | The timeline. One row per change: created, status, assign, priority, message, evidence, photo action, account action, duplicate, reopen, evidence deleted. Each row has the admin, the time and an optional internal note. |
| `internal_notes` | Notes on a case, a conversation, or a traveller's general thread (by user_id). Never in any app response. |
| `support_identities` | Sender names: `goyo_support` "GoYo Chat Support" (default) and `goyo_team` "GoYo Team". Super Admins can add, rename or disable one, never delete it. |

**Other new columns:**
- `support_messages`: `conversation_id`, `identity`, `author_email` (the admin, internal only), `kind` (text / status).
- `users`: `admin_role`.
- `moderation_actions`: `case_id`.

New address columns are classified in `ACCOUNT_EMAIL_COLUMNS`: assignees are MOVED, authors and actors are HISTORY.

Values:
- **Status:** New, Under Review, Awaiting More Information, Action Required, Resolved, Rejected, Closed.
- **Priority:** Low, Normal, High, Urgent. A new case takes its category's default; explicit and hate/violence default to High.

## Privacy and security rules (each one gets a test)

**What the app API carries:**
- Only case refs, conversation refs and file refs, which are random tokens.
- Never a photo, place, user or message database id, reporter details, internal notes, admin addresses, or the other party's evidence.
- The report form shows the place name and the photo only.

**The two parties are kept apart:**
- Reporter and owner each have their own conversation. Both link to the case internally, and they can never reach each other.
- The owner never sees the reporter's name, description or files. To show the owner something, an admin attaches it to their own message.
- The reporter sees the reported photo only while it is publicly visible; otherwise a "Photo removed" or "Hidden while we review it" placeholder.

**Evidence is private:**
- Each file is re-encoded on the server, which strips EXIF and GPS data.
- It is then sealed with `key_service` (ChaCha20-Poly1305 under a key derived from the existing `GOYO_KEY_WRAP_SECRET`, bound to the file's key) and stored under `evidence/` in the existing bucket. Fetching that object from the CDN gives only ciphertext.
- It is served only through authenticated routes with `Cache-Control: private, no-store` and `nosniff`.
- In local development it goes to `private_uploads/`, which is never mounted.
- The photo safety check does not refuse evidence (proof of explicit content has to get through). The admin viewer blurs evidence on explicit and hate/violence cases until an admin clicks it.

**Uploads and rate limits:**
- Magic bytes are checked before decoding, and pixel and size caps apply.
- Allowed types: JPEG, PNG, WebP. HEIC is converted to JPEG on the phone.
- Limits: 10 MB per file (the body cap rises to 11 MB on the two upload routes only); 5 files per report; 3 per message; 30 uploads an hour per account.
- Reports are rationed as now. Support messages share the existing 15 per 10 minutes and 60 per day.

**No automatic penalties.** Nothing happens to an account because of reports. The existing "three serious reports hold the photo for review" rule stays; it hides the photo and does nothing to the account.

**Names and pushes:**
- New usernames and Connect names containing "GoYo Support", "GoYo Team" or "GoYo Official" are refused. Existing names are untouched.
- Push payloads carry only `type` plus an opaque `ref`. The text is generic, as you chose.

## Roles (enforced on the server, in `AccessGuardMiddleware`, with a new pure `backend/admin_roles.py` table)

| | Super Admin | Moderator | Support Agent | Read-only |
|---|---|---|---|---|
| View cases and conversations | ✓ | ✓ | ✓ | ✓ |
| View evidence images | ✓ | ✓ | — | — |
| Message travellers, internal notes, status, priority, assign | ✓ | ✓ | ✓ | — |
| Keep / hide / restore a photo | ✓ | ✓ | — | — |
| Remove a photo permanently (confirm) | ✓ | ✓ | — | — |
| Warning, upload restriction, Connect restriction | ✓ | ✓ | — | — |
| Suspend an account | ✓ | — | — | — |
| Categories, sender names, admin roles | ✓ | — | — | — |
| The rest of the panel (places, users, content, analytics…) | ✓ | — | — | view only |

**How it is applied:**
- Every existing admin is grandfathered as Super Admin (`admin_role` NULL), so nobody is locked out.
- A new promotion to Admin must name a role; Read-only is the default.
- The last Super Admin can't be demoted, and nobody can change their own role.
- A refusal is a **403** (the panel signs out on a 401) and is audited.
- A test walks every `/api/admin` route against the table. Non-super roles are denied by default, so a new route nobody classified is refused rather than opened.

## Server API (all in `backend/main.py` unless noted)

**App:**
- `GET /api/app/report-categories`: enabled categories, in order.
- `POST /api/app/support/files`: one image; returns a file token. Tokens no report or message claims are swept after 24 hours.
- `POST /api/app/places/{p}/photos/{id}/report` takes `{reason, description?, file_tokens?, client_ref?}` and now returns `{case_ref, conversation_ref, status_label}`.
  - The old `{reason}` body still works.
  - A retry with the same `client_ref` returns the same case instead of a 409.
  - Creating a case also posts an automatic "We've received your report" message from GoYo Chat Support into the reporter's conversation.
- `GET /api/app/support/conversations`: the general thread plus one per case. Each has place name, photo (when visible), category, status label, case ref, unread count and last activity.
- `GET` / `POST /api/app/support/conversations/{ref}/messages`: text and/or file tokens. `general` is the legacy thread, and opening a conversation marks it read.
- `GET /api/app/support/files/{ref}`: only your own files, or files an admin sent into your conversation.
- The existing `GET /api/app/support/unread/{email}` now counts every conversation.
- The existing appeal route stays; the owner's case screen links to it when an action exists.

**Admin:**
- `GET /api/admin/me` (role and permissions); `PUT /api/admin/users/{id}/admin-role`.
- `/api/admin/report-categories` and `/api/admin/support-identities` (list, add, edit).
- `GET /api/admin/cases`:
  - Filters: status, priority, category, assignee, unassigned, mine, date range, and a search over case ref, place, username or user id.
  - Paged 25, with whole-table counts.
- `GET /api/admin/cases/{id}`: the full case view.
  - The photo and place.
  - Reporter: name, id, status, reports made / upheld.
  - Owner: name, id, status, uploads, past cases and actions.
  - Evidence, both conversations, the timeline, notes and actions.
- `PATCH /api/admin/cases/{id}`: status, priority and assignee, each with an optional internal note and its own event.
- Case actions:
  - `POST …/notes`
  - `POST …/photo` `{keep|hide|restore|remove}`
  - `POST …/account-action` `{warning|photos_restricted|connect_restricted|suspended, days, message, note}`
  - `POST …/duplicate`
  - `POST …/messages` `{party, identity, text, file_tokens}`. The owner's conversation is created on the first message.
- `POST` / `GET /api/admin/support/files…`
- Support inbox:
  - `GET /api/admin/support` now lists case conversations too: one GROUP BY over `(user_email, conversation_id)`, staying within the statement-count guard.
  - New `/api/admin/support/conversations/{id}` routes for detail, PATCH, messages and notes, declared above the `{email}` routes.

**The new actions and states:**
- **Photo:** "hide" is a new `moderation_status = "hidden"`. The public wall already shows only NULL or approved; older app builds see it as "pending". "Remove" is the existing `_delete_visit_photo`.
- **Account:** `photos_restricted` is a new `ModerationAction` kind, enforced on spot-photo add and replace. Evidence and chat attachments stay allowed, so the traveller can still answer. Connect restriction and suspension reuse the existing kinds and appeals.
- **Telling the traveller:**
  - Photo and account actions taken from a case come with an editable, prefilled message for the owner's conversation. It is required for warnings and restrictions, where it doubles as the reason shown to the person.
  - Status changes post a plain status line into the reporter's conversation, using user-facing labels (Received / Under review / We need more information / Resolved / Reviewed – no action taken / Closed).
  - Only "need more information" and final outcomes send a push.
- **Escalate** sets the case to Urgent and Action Required, records an event, and counts on the admin bell.

## Notifications and live updates

**Push:**
- New push kind `support` in `backend/push_service.py`. The title is the sender name (GoYo Chat Support / GoYo Team); the body is the fixed "Sent you a message."
- It uses the existing `goyo_updates` channel, and data carries `type` and `ref`.
- An Android tag per conversation collapses a burst into one notification.
- It respects the phone-notification switch. Sent after the commit and never raises (`_push_to_devices`).

**Bell:** one row per conversation: `type: admin`, `kind: support_message`, generic text. An unseen row is refreshed rather than duplicated. Older builds show it as a notice.

**Live:**
- `_connect_ws.push(email, {"type": "support", "ref": …})` when the socket is open; the app's `unreadCount` ignores it.
- The open chat also polls every 10 seconds while it's on screen.
- The admin panel polls (it has no websocket, and the CSP blocks one): the open conversation every 10 seconds and the list every 30, paused while the tab is hidden (`pollWhileVisible`).

**Tap routing:** `AppRouting` gets a `support` target and `openSupportRef`. `main.dart` pushes the chat page from the root after sign-in is known (cold start is parked the way `_onOpenTab` already parks), so it never switches to Connect, never meets its profile gate and never meets its lock. A tap that arrives signed out is dropped.

## Admin panel (`admin_dashboard/src/`)

**Roles and pages:**
- `/me` loads on start. Nav entries and routes carry a permission, and buttons follow the role; the server is the real check.
- Users gets an admin-role picker for Super Admins.
- New Settings › Moderation for categories and sender names.

**Moderation Centre** (`/moderation`, `/moderation/:id`; `titleFor` learns prefix matches):
- **Left:** a filterable, paged case list. Status buttons with counts, quick filters (High priority, Unassigned, Mine), category / assignee / date, and search. Built on the Safety list patterns (sequence guard, last-page jump).
- **Right:** the case in sections:
  - Overview: the photo, a new **Lightbox** (full size), the place, reporter and owner panels, the description, an evidence grid fetched as blobs with the auth header, and duplicates.
  - Conversations: Reporter and Owner tabs, each a chat with a sender-name picker and image attach.
  - Notes.
  - Timeline.
- Action bar grouped by Photo / Account / Case. Destructive steps use `ConfirmDialog`, and buttons the role can't use are hidden.

**Support inbox:**
- Case conversations appear alongside general threads, with case ref and category chips.
- Filters by status, kind, case ref or user, plus search.
- Attachments, the sender-name picker, a private notes tab, and a case side panel with status, priority and assign. It links to the full case.
- The `openThread` guard keeps working, now keyed by conversation.

**Photo review and the bell:**
- Photo review keeps its Photos queue (photos the safety check held).
- Its Reports tab is replaced by a link to the Moderation Centre. The old reply/settle routes stay on the server, unused.
- The Topbar bell also counts New + Urgent cases.

## App (`flutter_app/lib/`, apple-design skill first; popovers for menus; tokens only)

**Report flow:**
1. The existing reason popover (fed by the server's categories, falling back to `kPhotoReportReasons`).
2. A full-screen **Report photo** page: photo + place name at the top, category (changeable), description, and an attachment strip. Up to 5; add from gallery or camera through a popover; remove with ×; previews.
3. A Review step.
4. Send. Files upload one at a time with a byte-level progress bar each, then the report goes with their tokens.
5. A success state shows "Case GY-XXXXXX" and an **Open conversation** button.

- Send is disabled while sending, and the `client_ref` makes a retry safe.
- Phone-side checks: type, size, count.

**GoYo Chat Support:**
- `SupportInboxPage` lists the general thread plus "Your reports"; with only one conversation it opens straight into the chat.
- `SupportChatPage(ref)`:
  - Header: "GoYo Chat Support", a verified badge and "Official Support", with the GoYo mark as the avatar (a new small asset cut from the launcher icon).
  - On a case: a case card with place, photo if visible, category, status and case ref.
  - Support bubbles carry the sender name. Status lines sit centred. Attachments open full screen.
  - Composer with attach. Marks read on open.
- No Connect profile, crypto or lock involved.

**Ways in:**
- Profile › Get help: HelpPage keeps its FAQ, and its chat becomes `SupportChatPage(general)`. `HelpPage(draft:)` still pre-fills it, for the DOB flow.
- A pinned "GoYo Chat Support" row at the top of Connect › Chats, and also on the no-card, under-18 and load-failed screens when the user has a conversation.
- The bell (`support_message`), the push, and the report success screen.
- Unread pill on the support row and a dot on Get help. **The nav bar is not touched.**

## Deletion and retention

- **Evidence and attachments:** deleted from the bucket **7 days after** their case or conversation is solved (Resolved, Rejected or Closed), through the existing durable `enqueue_media_deletion` jobs on the maintenance thread.
  - The week lets a case reopened by mistake keep its proof. Say if you want it deleted at once instead.
  - The file row stays with `deleted_at`, and the timeline shows "Evidence deleted".
  - An orphan sweep over `evidence/`, like the voice one, catches anything left behind.
- **Account purge:** `purge_personal_data` deletes the person's conversations, messages, files and notes, and blanks `owner_id` on cases about their photos. Cases go with the reporter's account, as today, together with their children.
- **Retention:** photo reports still go 730 days after closing, and their children go with them. No retention is added for existing support messages; I won't delete existing data.

## Older app builds (1.0.5 and earlier)

- The one-tap report still works and still creates a case.
- The old Help endpoint returns the general thread plus case messages, each prefixed "[Report GY-XXXXXX]", so those builds can still read replies. Their replies land in the general thread.
- Support pushes and bell rows show as generic notices; a tap does nothing on those builds.
- The `photo_report_reply` bell kind keeps working.

## Critical files

**Server:**
- `backend/main.py`: models, `_ADDITIVE_COLUMNS` / `_ADDITIVE_INDEXES`, `ACCOUNT_EMAIL_COLUMNS`, AccessGuard, routes, purge, maintenance sweeps, RequestBodyGuard.
- New `backend/admin_roles.py`.
- `backend/key_service.py`: byte-level `seal_file` / `open_file` beside `wrap_evidence`.
- `backend/push_service.py` and `backend/retention.py`.
- New tests: `test_cases.py`, `test_case_files.py`, `test_support_conversations.py`, `test_admin_roles.py`. Updated: `test_photo_review.py`, `test_admin_support.py`, `test_push.py`, `test_account_ownership.py` expectations. The new files are added to `.github/workflows/ci-backend.yml`.

**Admin:**
- `api.ts`, `auth.ts`, `nav.tsx`, `App.tsx`, `pages/Support.tsx`, `pages/PhotoReview.tsx`, `pages/Users.tsx`, `components/Topbar.tsx`.
- New `pages/Moderation.tsx`, `components/Lightbox.tsx`, `components/AuthedImage.tsx`, `lib/permissions.ts`, `pages/ModerationSettings.tsx`.
- Tests beside each.

**App:**
- `widgets/photo_viewer.dart`, `widgets/place_sheet.dart`, `services/visit_photos.dart`, `models/photo_report_reason.dart`, `help_page.dart`, `connect_page.dart`, `home_page.dart`, `profile_page.dart`, `services/app_routing.dart`, `services/push_service.dart`, `main.dart` (routing only).
- New `photo_report_page.dart`, `support_inbox_page.dart`, `support_chat_page.dart`, `services/support_service.dart`, `widgets/support_identity.dart`.
- Tests beside each.

**Reused, not rebuilt:**
- Server: `_store_upload` / `_check_image_bytes`, `key_service._derive` / `_seal`, `enqueue_media_deletion`, `_delete_visit_photo`, `_close_photo_reports`, `ModerationAction` / `ModerationAppeal` / `_live_action`, `_push_to_devices`, `_connect_ws.push`, the `support_threads` lazy pattern, `FeedbackEvent`-style events, `_active_admin_addresses`, `_ration` / `_spend`, `sanitize_text`, `_audit`.
- Panel: Safety's list and detail patterns, `pollWhileVisible`, `strictApi`.
- App: `multiPickSeam`, `ActionPopover`, `PhotoCheckPopover` thumbnails, `pinnedClient.send`, `ApiCache`, and the soft.dart components.

## Verification

**Automated:**
- The server suite with the CI env (throwaway SQLite, `GOYO_R2_*` blanked), plus the Postgres job.
- `flutter analyze` + `flutter test`; the panel's lint + vitest + build.
- Tests are written first, per the workflow.

**Your nine scenarios, each as tests and then by hand** (local backend on `dev_sqlite.py`, the panel in the browser pane, the app on the emulator with the signed-in recipe):
1. **Report:** reason → details + 2 screenshots → review → send → case ref → it appears in the Moderation Centre with evidence.
2. **Investigate:** filter, open, full-size photo and evidence, assign, change status with a note, and the timeline shows each change.
3. **Reporter:** an admin message reaches the reporter's chat (push + bell), and the reporter replies with an image.
4. **Owner:** first message creates their conversation with no reporter detail in it; the owner replies.
5. **No Connect card:** a fresh account opens support from Get help, the push and the bell; Connect stays unchanged.
6. **Privacy:** the owner's API responses and screens contain no reporter id, name, description or file; push payloads contain only type and ref.
7. **Moderation:** hide → reason recorded → owner told → restore; also remove permanently; no account action without an admin.
8. **Roles:** each role against the matrix through the API (403s audited), and the panel hides what the role can't do.
9. **Push** with the app open, in the background and closed. This runs on the OnePlus test copy against the local backend with the FCM key, via the existing test-push recipe; installing that copy needs your yes.

**Then:** `/code-review high` before any PR (auth, uploads and moderation are touched).

## Not included / limits

- No promotion sender and no marketing opt-out (your choice).
- No live socket in the admin panel; it polls.
- Admin-side real-time is 10 to 30 seconds.
- No sharing of the reporter's files with the owner; an admin attaches what they choose.
- HEIC is accepted only through the phone's conversion.
- Noticed, not fixed: Photo review uses `.card` classes that aren't in `index.css`, so its boxes render unstyled.

**Size:** large. Three PRs over several sessions. The server can be deployed before any new app build, because older builds keep working. Everything app-side reaches travellers only with the next build (1.0.6).
