# Closed-test feedback + active testers — design

## Problem

Google Play refused production access on 2026-09-05 for two reasons: testers weren't engaged, and there was no evidence of "gathering and acting on user feedback through updates". A second 14-day closed test started on 2026-09-24. Today:

- A tester using GoYo **signed out** has no way to send feedback in the app. The Help chat requires an account, and guests only see an email address.
- Nothing records which build or device a report came from.
- The admin DAU counts `LoginEvent` rows only, so guest testers are invisible. There is no measure of whether the testers are actually opening the app.
- Nothing links "a tester said X" to "build N fixed X", which is the evidence the re-application needs.

## Approach

Build a small first-party **feedback inbox** and an **active-installs count**. Both reuse what already exists:

- **Feedback:** a new anonymous-capable endpoint, rate-limited the same way `/api/app/telemetry` is. If a valid Bearer token is present, the account email is attached (via `bearer_email`), never taken from the request body. Admin can triage each item (status, `fixed_in`, note). A release-notes generator turns the items fixed in a build into "Based on tester feedback: …" lines for Play.
- **Active testers:** distinct non-debug telemetry `install_id`s per day, over the same 14-day window the analytics already uses. Every cold start already sends `app_start`, so nothing new is collected.
- **Version tagging:** `GOYO_APP_VERSION` is already a dart-define. Release builds pass `1.0.0+39` so telemetry and feedback carry the real build number.

Rejected:
- **Reusing the support chat.** It is account-bound and conversational, and adding guest threads would mean inventing an identity for them.
- **A Google Form.** It sits outside the app, carries no version or device, and gives testers one more step to skip.
- **Firebase or other SDKs.** The Data safety form declares no analytics SDKs, and this plan keeps it that way.

## Scope

**In scope:**
- `AppFeedback` model + `POST /api/app/feedback`, `GET /api/admin/feedback`, `PATCH /api/admin/feedback/{id}`.
- Purge and retention for the new table.
- `active_installs_by_day` / `active_installs_7d` in `/api/admin/analytics`.
- The Flutter feedback popover, with entry points in Profile › Support and on HelpPage (which guests can reach).
- Public getters on `TelemetryService` for the install id, version and device fields.
- The admin Feedback page (triage + release notes) and an Active devices chart on Analytics.
- The version bump to 1.0.0+39.
- **Included fix:** `purge_personal_data` never deletes `support_messages`, so a deleted account's support chat survives the purge, contrary to the delete-account promise. The same function gains `app_feedback` in this change, so the gap is closed in the same edit.

**Out of scope:**
- Replying to guest feedback. There is no address to reply to; the reply channel for signed-in testers stays the support chat and admin notices.
- Attaching screenshots.
- Push notifications.
- Any nav bar change.

## Touched surfaces

- **backend:**
  - `main.py`: new model near `SupportMessage` (~760), endpoints near the support block (~3738), `get_analytics` (~2697), `purge_personal_data` (~4996).
  - `retention.py`: new policy.
  - New `test_feedback.py`; extend `test_admin_stats_trend.py`, `test_retention.py` and the purge tests.
- **flutter_app:**
  - `lib/services/telemetry_service.dart`: getters.
  - New `lib/widgets/feedback_popover.dart`, in the `TripNotesPopover`/`ActionPopover` house pattern.
  - `lib/profile_page.dart` (Support section ~509) and `lib/help_page.dart` (~249).
  - **Correction found in build (Task 9):** signed out, the Profile tab *is* `LoginPage` (`main.dart:467`), and Help opens only from Profile. So neither of those entry points reaches a guest. `lib/login_page.dart` gains a quiet tertiary "Send feedback" under the legal line, which is the one door a guest tester has.
  - `pubspec.yaml`: `1.0.0+39`.
  - Tests in `test/feedback_popover_test.dart`.
- **admin_dashboard:**
  - `src/api.ts`, new `src/pages/Feedback.tsx`, `src/components/Sidebar.tsx`, `src/App.tsx`.
  - `src/pages/Analytics.tsx`, using the existing `Charts.tsx`.

## Data & API changes

New table `app_feedback`, created by `Base.metadata.create_all` on startup like other new tables. Confirm during planning whether production uses a schema-migration list (`test_schema_migrations.py`).

```
id PK · install_id str(64) idx · user_email str null idx · kind str idx (bug|idea|praise|other)
text str(≤2000) · screen str(≤60) null · app_version str(≤20) idx · platform · os_version · device_model
created_at str idx · status str idx default "New" (New|Planned|Fixed|Won't fix) · fixed_in str null · admin_note str null
```

**`POST /api/app/feedback`**
- Body: `{kind, text, screen?, install_id, app_version, platform, os_version, device_model}`
- Returns `200 {"status":"received","id":N}`
- Returns `400` when the text is empty, `429` over 5 per 10 minutes per IP.
- An unknown `kind` becomes `other`.

**`GET /api/admin/feedback`**
- Returns `{items:[…newest first], counts:{New:n,…}, versions:[…distinct fixed_in]}`

**`PATCH /api/admin/feedback/{id}`**
- Body: `{status?, fixed_in?, admin_note?}`
- Returns `200 {item}`, `404` if the id doesn't exist, `400` for an unknown status.
- Audited as `feedback_update`.

**`/api/admin/analytics` additions**
- `active_installs_by_day: [{date,count}]` (14 days, non-debug)
- `client.active_installs_7d`

**Retention:** `app_feedback` rows older than 365 days are swept (the same window as audit logs). They are triage records, and a year covers any release history anyone will ask about.

**Purge:**
- `app_feedback` rows for the email are **anonymised** (`user_email` set to null). This matches how reports filed by the user keep their substance, and the text is product feedback rather than an account record.
- `support_messages` rows are **deleted**. They are a private conversation.

## Risks & unknowns

- **Abuse:** the endpoint is unauthenticated, so anyone can post junk. This is bounded by the per-IP limit, the length cap and `sanitize_text`. Admin can mark junk "Won't fix".
- **The active-installs count is a floor.** Testers who switched off telemetry are not counted, and the UI says so.
- **Reinstalls count twice.** A reinstall gets a new `install_id`, so one tester may briefly count as two. This is acceptable for an engagement signal.
- **Help needs a feedback entry that stays inside a scrolling `ListView`.** It must not add another transparent `Material` wrapper (recurring bug shape #7).
- **The Data safety form needs updating in Play Console.** This is a manual step for the owner: "App activity → Other user-generated content", optional, not shared.
