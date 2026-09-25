# Phone notifications (FCM push) — design

## Problem

A traveller gets a match, a message or a notice from the GoYo team, and nothing happens on their phone. The bell inside the app shows it, but only once they open GoYo and look. Android's notification shade never hears about it, so anyone who is not staring at the app misses it. In closed test #2 that means the "Send notice" channel, the one way to nudge testers, reaches nobody who has the app closed.

The backend is not at fault. Each of the five sources writes a `ConnectNotification` row and calls `_connect_ws.send`:
- admin notice, `main.py:3961`
- place rejected, `:6277`
- match, `:8384`
- intro, `:8475`
- message, `:9085`

`_connect_ws.send` only reaches a socket that is open at that moment, and Android kills it once the app is backgrounded. The app has no OS notification path at all. It has no FCM and no local-notifications plugin, and the manifest has no `POST_NOTIFICATIONS`. `connect_service.dart:15-18` records this as "a deployment concern". The "Device notifications" toggle is saved to `users.notif_device` and never read by the backend.

## Approach

**Firebase Cloud Messaging, and only `firebase_core` + `firebase_messaging`.** It is the only transport that wakes an Android phone whose app is closed. There is no Analytics and no Crashlytics, so the "no analytics SDKs" answer on the store form stays true. Data safety gains an FCM entry.

- **Backend.** A pure `push_service.py` builds and classifies FCM HTTP v1 messages. `main.py` gets:
  - a `PushDevice` table and two routes, register and unregister;
  - one `_push_to_devices(...)` call after the commit at each of the five sources;
  - token cleanup wherever sessions are revoked.
- **Sending.** Sends go through a small thread pool, so a slow or failing FCM never slows or fails a request. It uses `google-auth` and `requests`, which are already pinned, so there are no new backend dependencies.
- **Push text is generic.** A push carries no names and no message or intro text, because it transits Google and Connect chats are end-to-end encrypted. Team notices and "place not approved" keep their own wording, since that wording is ours or the traveller's own.
- **Taps.** A tap routes exactly like tapping the same item in the bell. The mapping moves into `AppRouting` so the two cannot drift.

Rejected:
- **Local notifications off the WebSocket.** Dies with the socket, which is exactly the case that is broken today.
- **UnifiedPush or ntfy.** Every tester would need a distributor app.
- **`firebase-admin` on the backend.** A large dependency closure for one HTTP call.
- **Names or previews in the push.** Leaks personal data and message content through FCM.

## Scope

**In scope:**
- **Backend:**
  - the `PushDevice` model;
  - `POST /api/app/push/register` and `/api/app/push/unregister`;
  - `push_service.py`;
  - sending from all five sources;
  - honouring `notif_device`;
  - token deletion in `_bump_token_version` (logout, password change, suspend, delete) and in `purge_personal_data`;
  - a 60-day retention policy on `last_seen_at`.
- **Android app:**
  - Firebase init that degrades if missing;
  - token registration and refresh;
  - asking for the notification permission once;
  - two notification channels, a monochrome small icon and the accent colour;
  - tap routing;
  - `deleteToken()` on logout;
  - a "blocked in Android settings" note on the Notifications page.
- **Other:**
  - Privacy Policy, in both the website and app copies;
  - `CODEBASE_MAP.md`;
  - the CI test list;
  - version 1.0.0+40.

**Out of scope:**
- iOS/APNs. iOS does not ship; it must still compile, and Firebase init failing there is caught.
- Topic broadcasts or batching. At tester scale, sending per token is fine.
- Foreground banners. The bell and the WebSocket already cover an open app.
- Admin analytics for push.
- Any nav bar change.

## Touched surfaces

- **backend:**
  - `main.py`:
    - model near `ConnectNotification` (~7067);
    - `_bump_token_version` (1612);
    - the five sources (3961, 6277, 8384, 8475, 9085);
    - routes near `/api/app/feedback` (~4025);
    - `purge_personal_data` (5224).
  - New `push_service.py`.
  - `retention.py`.
  - New `test_push.py`; extend `test_retention.py`.
  - `.github/workflows/ci-backend.yml`.
- **flutter_app:**
  - `pubspec.yaml`
  - `android/settings.gradle.kts` and `android/app/build.gradle.kts`
  - `android/app/google-services.json` (owner-supplied)
  - `AndroidManifest.xml`
  - `MainActivity.kt`
  - `res/drawable-*/ic_stat_goyo.png`
  - new `lib/services/push_service.dart`
  - `lib/services/app_routing.dart`
  - `lib/home_page.dart` (`_openNotification`, 761)
  - `lib/main.dart` (`_logOut`, 494, plus the tab intent)
  - `lib/notification_settings_page.dart`
  - `lib/services/connect_service.dart` (docstring)
  - `lib/legal_pages.dart`
- **website:** `frontend/src/lib/legalContent.js`.

## Data & API changes

- **Table `push_devices`:** `id` PK, `user_email` (indexed), `token` (unique, at most 4096), `platform` (`android`/`ios`), `created_at`, `last_seen_at`.
  - It is a new table, so `create_all` makes it under the schema lock, with no `_ADDITIVE_COLUMNS` entry.
- **`POST /api/app/push/register`** with `{token, platform}`:
  - The Bearer token is required; the email comes from `bearer_email` only.
  - It upserts by token, re-owning it to the caller, and stamps `last_seen_at`.
  - Responses: `{"status": "ok"}`; 401 without a session; 400 on an empty or oversized token.
- **`POST /api/app/push/unregister`** with `{token}`: deletes only the caller's row. Always `{"status": "ok"}`.
- **FCM v1 message:**
  - `notification` holds the title and body.
  - `android` holds `priority: high`, plus `notification` with `channel_id` (`connect` | `goyo_updates`) and `tag`.
  - `data` holds `type`, and `match_id` where there is one.
- **Environment:** `GOYO_FCM_SERVICE_ACCOUNT_B64` is the base64 service-account JSON. When it is unset, push is off with one startup warning.

## Risks & unknowns

- **Firebase must exist first.** Owner steps: create the Firebase project, provide `google-services.json`, and put the service-account key in `backend/.env` locally and on the VM. Without `google-services.json`, applying the google-services Gradle plugin fails the build, CI included.
- **Data safety.** The form must be updated before +40 is uploaded, or the release is non-compliant.
- **Permission.** Android 13+ drops notifications silently until the permission is granted. The dialog can only be shown about twice, so the timing matters.
- **Small icon.** A non-monochrome icon renders as a white square. It has to be checked on the device.
- **Password change.** The device that changed the password loses its registration until it re-registers. `register()` must also run when a new session token is saved.
- **Multiple workers.** Each uvicorn worker has its own executor. That is fine, because sends are independent HTTP calls.
