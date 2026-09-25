# Phone notifications (FCM push) — plan

Branch `feat/fcm-push`, worktree `.worktrees/fcm-push`. Design: `design.md`.

## Baseline (2026-09-25, before any change)

| Component | Command | Result |
|---|---|---|
| backend | `python -m py_compile main.py` | ok |
| backend | CI list from `ci-backend.yml` (with `GOYO_DATABASE_URL=sqlite:///./_ci.db GOYO_SEED_SAMPLE=0`) | **719 passed, 1 skipped** |
| flutter_app | `flutter analyze --no-fatal-infos` | No issues found |
| flutter_app | `flutter test` | **608 passed** |
| website | `npm run lint` · `npm run build` | clean (the >500 kB chunk warning was already there) |

The backend Python is `"O:/GoYo App/backend/venv/Scripts/python.exe"`, run from `.worktrees/fcm-push/backend`. The worktree has no `backend/.env`, so no test can reach R2 or FCM.

## One refinement to the approved design

`classify()` prunes a token only on **404 `UNREGISTERED`** and **403 `SENDER_ID_MISMATCH`**. A 400 `INVALID_ARGUMENT` is also what FCM returns for a malformed *message*, so pruning on it would delete every token the first time we ship a payload bug. A 400 is logged and the token kept. A genuinely bad token then ages out under the 60-day policy.

## Owner blockers

Two things must come from Joyel:
- **`google-services.json`** blocks F8 (the Gradle plugin) and the device test.
- **The service-account key** in `backend/.env` blocks only the live sends in the device test.

Every other task runs without either.

---

## Backend

### Task B1 — pure `push_service.py`, tests first
- **Files:** new `backend/push_service.py`, new `backend/test_push.py` (unit section).
- **Change:** no FastAPI, SQLAlchemy or `main` imports (doctrine rule 1).
  ```python
  FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging"
  CHANNEL_CONNECT, CHANNEL_UPDATES = "connect", "goyo_updates"
  def notification_copy(kind: str, payload: dict) -> tuple[str, str, str] | None
      # (title, body, channel); None for an unknown kind -> nothing is sent
  def build_message(token: str, kind: str, payload: dict) -> dict | None
      # {"message": {"token", "notification": {title, body},
      #   "data": {"type": kind, "match_id": str(id)?},
      #   "android": {"priority": "HIGH"|"NORMAL",
      #               "notification": {"channel_id", "tag"?}}}}
  def classify(status: int | None, body: dict | None) -> str   # sent|unregistered|failed
  def send_all(project_id: str, tokens: list[str], kind: str, payload: dict,
               post) -> dict[str, str]
      # post(url, json) -> (status, body); any exception -> "failed"
  ```
  - **Copy:**
    - match: "New connection" / "You have a new connection on GoYo. Say hi!"
    - message: "New message" / "You have a new message.", with tag `chat-{match_id}`
    - intro: "Someone said hi" / "You have a new intro message."
    - admin: the payload's own `title` (120 chars max) and `body` (240 chars max)
    - place_rejected: "Place not approved" / `"<place>" wasn't added to the map.`
  - **Channels and priority:** connect types use channel `connect` with HIGH priority. admin and place_rejected use `goyo_updates` with NORMAL.
- **Tests:**
  - the shape of each kind's message;
  - an unknown kind gives `None`;
  - **leak test:** match, intro and message built from payloads carrying a name, an email and text contain none of them anywhere in the JSON;
  - `classify`: 200 → sent, 404 UNREGISTERED → unregistered, 403 SENDER_ID_MISMATCH → unregistered, 400 → failed, 500/429/None → failed;
  - in `send_all`, a raising `post` gives "failed".
- **Verify:** `python -m pytest test_push.py -q -p no:cacheprovider`. It fails first because the module is missing, then passes.
- **Done when:** the unit tests are green and the commit is `feat(backend): pure FCM message builder and response classifier`.

### Task B2 — `PushDevice` model and register/unregister routes
- **Files:** `backend/main.py`: the model after `ConnectNotification` (~7089), the routes after `send_feedback` (~4060). `backend/test_push.py`, endpoint section.
- **Change:**
  - Model `PushDevice`, table `push_devices`: `id` PK, `user_email` String indexed, `token` String unique indexed, `platform` String, `created_at` String, `last_seen_at` String.
  - `PushRegisterSchema(token: str = "", platform: str = "")`.
  - `POST /api/app/push/register`:
    - `email = (bearer_email(request) or "").strip().lower()`, 401 when empty;
    - token stripped, 400 if empty or longer than 4096;
    - upsert by token: set `user_email` and `platform` (`android`/`ios`, anything else becomes `android`) and `last_seen_at=_now_str()`; set `created_at` on insert;
    - returns `{"status": "ok"}`.
  - `POST /api/app/push/unregister`: deletes the row with that token **and** `user_email == caller`. Always `{"status": "ok"}`, even without a session.
- **Tests:**
  - 401 without a Bearer token;
  - an email in the body is ignored;
  - a second account registering the same token re-owns it (one row);
  - re-registering refreshes `last_seen_at`;
  - unregister by another account leaves the row;
  - an empty token gives 400.
- **Verify:** `pytest test_push.py -q`.
- **Done when:** green, and the commit is `feat(backend): register and unregister phone push tokens`.

### Task B3 — send from the five sources
- **Files:** `backend/main.py`: the setup block next to the other env reads, `_push_to_devices` after the `PushDevice` model, and the five call sites. `backend/test_push.py`, integration section.
- **Change:**
  - `_load_push_sender()`:
    - reads `GOYO_FCM_SERVICE_ACCOUNT_B64`;
    - base64 → JSON → `service_account.Credentials.from_service_account_info(info, scopes=[push_service.FCM_SCOPE])` → `AuthorizedSession`;
    - returns `(project_id, post)`, where `post` does `session.post(url, json=..., timeout=10)` and gives back `(status, json-or-None)`;
    - unset → one `logger.warning("[push] ... phone notifications are off")`, returns None. A bad value → `logger.error`, returns None.
  - `_PUSH_SENDER = _load_push_sender()`, `_PUSH_POOL = ThreadPoolExecutor(max_workers=2, thread_name_prefix="push")`.
  - `_push_to_devices(db, emails, kind, payload)` is wrapped whole in `try/except Exception` and logs on error:
    - returns if there is no sender or no emails;
    - selects tokens joined to `User` on `func.lower(User.email) == PushDevice.user_email`, keeping `User.status == "Active"` and `or_(User.notif_device.is_(None), User.notif_device == True)`;
    - submits `_deliver_push(tokens, kind, payload)` to the pool.
  - `_deliver_push` calls `push_service.send_all`, then deletes the "unregistered" tokens in its own `SessionLocal()`.
  - **Call sites:** one line each, after the existing `db.commit()` and before the WebSocket send:
    - admin notice (3964): `_push_to_devices(db, recipients, "admin", {"title": title, "body": body})`
    - place rejected (6283): `_push_to_devices(db, [db_place.created_by], "place_rejected", {"place_name": db_place.place_name})`
    - match (8386): `_push_to_devices(db, [data.swiper_email, target_email], "match", {"match_id": match.id})`
    - intro (8487, inside the not-shadowbanned branch): `_push_to_devices(db, [target_email], "intro", {})`
    - message (9097): `_push_to_devices(db, [other_email], "message", {"match_id": match_id})`
- **Tests:** a fixture monkeypatches `main._PUSH_SENDER` to a recording fake, and `main._PUSH_POOL` to an object whose `submit` runs inline.
  - A message to a registered user sends one push with type `message`.
  - `notif_device=False` sends nothing.
  - A suspended user gets nothing.
  - An unregistered outcome deletes the row; a failed outcome keeps it.
  - An admin notice reaches the registered users.
  - `_PUSH_SENDER=None` sends nothing and does not error.
  - A sender that raises still gives the endpoint a 200.
- **Verify:** `pytest test_push.py -q`, then the full CI list.
- **Done when:** green, and the commit is `feat(backend): push every notification to the recipient's phones`.

### Task B4 — revocation, purge and retention
- **Files:** `backend/main.py` `_bump_token_version` (1612) and `purge_personal_data` (5224); `backend/retention.py`; `backend/test_push.py`; `backend/test_retention.py`.
- **Change:**
  - `_bump_token_version` also runs `db.query(PushDevice).filter(PushDevice.user_email == (user.email or "").strip().lower()).delete(synchronize_session=False)`, with a why-comment: a dead session must not keep a lock screen.
  - The purge adds `_n("push_devices", ...delete...)`.
  - Retention adds `PUSH_DEVICE_RETENTION_DAYS = 60` and a `RetentionPolicy(name="push_devices", table="push_devices", age_field="last_seen_at", ...)` with its `why`.
- **Tests:**
  - `/api/auth/logout` removes the caller's rows and leaves another user's;
  - the admin suspend path removes them;
  - the purge removes them;
  - retention sweeps a 90-day-old `last_seen_at` and keeps a 5-day-old one (add `PushDevice` to the `db` fixture's clear list).
- **Verify:** `pytest test_push.py test_retention.py -q`.
- **Done when:** green, and the commit is `feat(backend): drop push tokens with the session, on purge and after 60 days`.

### Task B5 — CI list and map
- **Files:** `.github/workflows/ci-backend.yml` (the `pytest` line) and `CODEBASE_MAP.md`.
- **Change:**
  - Add `test_push.py` after `test_feedback.py`.
  - The map gets the new table, routes and module, `push_service.dart`, and `GOYO_FCM_SERVICE_ACCOUNT_B64` under env.
- **Verify:** the full CI list is green.
- **Done when:** the commit is `docs(backend): push in the CI list and codebase map`.

## Flutter app

### Task F1 — one notification→destination mapping, tests first
- **Files:** `flutter_app/lib/services/app_routing.dart`, `flutter_app/lib/home_page.dart` (`_openNotification`, 761), new `flutter_app/test/app_routing_test.dart`.
- **Change:**
  - Add `enum NotificationTarget { connect, profile, stay }`.
  - Add `static NotificationTarget openFromNotification(String? type, Object? matchId)`. It accepts an int or a numeric string, because FCM data values are strings, and sets `goToChat` or `goToChatsList` exactly as today.
  - Add `static final ValueNotifier<NotificationTarget?> openTab` plus `consumeTab()`.
  - `_openNotification` switches on the result: connect → `onOpenConnect`, profile → `onOpenProfile`, stay → return. Then `maybePop()` as now.
- **Tests:**
  - message with an int match_id sets the chat;
  - `"42"` sets 42;
  - intro sets the chats list;
  - place_rejected gives profile;
  - admin and unknown give stay and set nothing.
- **Verify:** `flutter test test/app_routing_test.dart`, then `flutter analyze`.
- **Done when:** the commit is `refactor(flutter): one mapping from a notification to where it leads`.

### Task F2 — Connect opens the chat on its very first build
- **Files:** `flutter_app/lib/connect_page.dart` (`_handleChatIntent`, 90).
- **Change:** `_handleChatIntent` runs from `initState` before `_init` has set `_email`, so the first intent of a session lands on the Chats list. That first intent is exactly the cold-start push tap. The fix is `final email = _email ?? (await SharedPreferences.getInstance()).getString('user_email');`, with a why-comment.
- **Verify:** `flutter analyze`. The device check comes in the final verification.
- **Done when:** the commit is `fix(flutter): the first chat intent of a session opens the chat`.

### Task F3 — packages, version, and `PushService`
- **Files:** `flutter_app/pubspec.yaml`, new `flutter_app/lib/services/push_service.dart`.
- **Change:**
  - Run `flutter pub add firebase_core firebase_messaging`, then add a comment block in the pubspec's style saying why, and that there is no analytics SDK. Set `version: 1.0.0+40`.
  - `PushService.instance`:
    - `init()`: `Firebase.initializeApp()` in try/catch → `_ready`. It wires `onMessageOpenedApp` and `getInitialMessage()` to `_openTapped(RemoteMessage)`, which calls `AppRouting.openFromNotification(data['type'], data['match_id'])` and, when that is not `stay`, sets `AppRouting.openTab`.
    - `onSignedIn()`: when ready, it runs `requestPermissionOnce()` (a SharedPreferences flag `push_permission_asked`) and `_register(await getToken())`, and subscribes `onTokenRefresh` → `_register` once.
    - `_register(token)`: POSTs `{token, platform}` to `/api/app/push/register` with `AuthService.authHeaders()`. Failures are silent, because the next launch retries.
    - `signOut()`: `unawaited(FirebaseMessaging.instance.deleteToken())`, guarded by `_ready`.
    - `Future<bool> blockedBySystem()`: `Permission.notification.isDenied || isPermanentlyDenied`.
- **Verify:** `flutter analyze` and `flutter test` (608 + F1 tests).
- **Done when:** the commit is `feat(flutter): PushService registers the phone and routes taps`.

### Task F4 — wire it into the shell
- **Files:** `flutter_app/lib/main.dart`: `main()` (~75), `_MainScreenState` `initState`/`dispose` (216–226), `_checkAuth` (304), `_logOut` (494).
- **Change:**
  - `main()`: `unawaited(PushService.instance.init())` after the queues start.
  - `initState`: `AppRouting.openTab.addListener(_onOpenTab)` (removed in `dispose`). It also checks once after the first frame for a cold-start tap.
  - `_onOpenTab`: connect → `setState(() => _selectedIndex = _connectTab); _challengeForConnect();`; profile → `_selectedIndex = 3`; then `AppRouting.consumeTab()`. It only acts when `_isAuthenticated`.
  - `_checkAuth`, when authenticated: `unawaited(PushService.instance.onSignedIn())`.
  - `_logOut`: `PushService.instance.signOut();` next to `ConnectService.instance.disconnect()`.
- **Verify:** `flutter analyze` and `flutter test`. `test/route_rebuild_test.dart` must stay green.
- **Done when:** the commit is `feat(flutter): push taps open the right tab; register on sign-in, forget on sign-out`.

### Task F5 — Android manifest, channels, icon, colour
- **Files:**
  - `flutter_app/android/app/src/main/AndroidManifest.xml`
  - `.../kotlin/com/goyonders/goyo/MainActivity.kt`
  - `.../res/values/colors.xml`
  - new `.../res/drawable-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_stat_goyo.png`
- **Change:**
  - **Manifest:** `POST_NOTIFICATIONS`, with a why-comment. Inside `<application>`: meta-data `com.google.firebase.messaging.default_notification_channel_id` = `connect`, `...default_notification_icon` = `@drawable/ic_stat_goyo`, `...default_notification_color` = `@color/goyo_accent`.
  - **`colors.xml`:** `<color name="goyo_accent">#78C7B7</color>`.
  - **`MainActivity.onCreate`:** on API 26+, create `connect` ("Messages and connections", IMPORTANCE_HIGH) and `goyo_updates` ("News from GoYo", IMPORTANCE_DEFAULT). This is idempotent.
  - **Icon:** a scratchpad script crops the pin glyph out of `assets/icon/goyo_foreground.png`. Teal becomes opaque white, white becomes transparent, so the sparkle is a cut-out. It writes 24/36/48/72/96 px squares. The script stays in the scratchpad.
- **Verify:** look at the xxxhdpi PNG (a white pin with a star hole), then `flutter analyze`.
- **Done when:** the commit is `feat(android): notification permission, channels and status-bar icon`.

### Task F6 — Notifications page tells the truth when Android blocks it
- **Files:** `flutter_app/lib/notification_settings_page.dart`.
- **Change:** invoke **`anthropic-skills:apple-design`** first.
  - In `_load()`, also read `PushService.instance.blockedBySystem()`.
  - When `device` is on and it is blocked, show one quiet row under the group, using the existing `soft.dart` components and no new sheet: "Android is blocking GoYo's notifications", with an "Open settings" action calling `openAppSettings()`.
  - Re-check on `AppLifecycleState.resumed`.
- **Verify:** `flutter analyze` and `flutter test`.
- **Done when:** the commit is `feat(flutter): say when Android is blocking notifications`.

### Task F7 — correct the docstring that called push a deployment concern
- **Files:** `flutter_app/lib/services/connect_service.dart:15-18`.
- **Change:** say the socket is the foreground channel and closed-app delivery is FCM, with a pointer to `PushService`.
- **Verify:** `flutter analyze`.
- **Done when:** it goes into the F4 commit or a `docs(flutter): ...` commit.

### Task F8 — google-services (BLOCKED on the owner's file)
- **Files:** `flutter_app/android/settings.gradle.kts`, `flutter_app/android/app/build.gradle.kts`, and `flutter_app/android/app/google-services.json`, which is committed.
- **Change:**
  - `settings.gradle.kts`: `id("com.google.gms.google-services") version "<current>" apply false`.
  - `app/build.gradle.kts`: `id("com.google.gms.google-services")`, with a comment that the file is not a secret and CI needs it.
- **Verify:** `flutter build apk --debug` succeeds.
- **Done when:** the commit is `build(android): Firebase config for push`.

## Legal

### Task L1 — privacy policy, both copies
- **Files:** `GoYo website/frontend/src/lib/legalContent.js` (the automatic-collection bullets ~41-48, sub-processors ~87-95, retention ~114-117, `LAST_UPDATED` line 13) and `flutter_app/lib/legal_pages.dart` (the same three places, with `_kLastUpdated` at line 55).
- **Change:**
  - **Collection bullet:** if you allow notifications, a push token, platform and last-used time, so we can send notifications to your phone.
  - **Sub-processor:** "Google Firebase Cloud Messaging — delivers notifications to your phone. A notification says what happened ('New message') but never carries message text or other travellers' names."
  - **Retention:** the token is deleted when you sign out, when your account is deleted, and after 60 days without the app being opened.
  - **Last updated:** "September 25, 2026" in both.
- **Verify:** website `npm run lint && npm run build`; flutter `flutter analyze`.
- **Done when:** the commit is `docs(legal): push notifications in the privacy policy`.

## Order

B1 → B2 → B3 → B4 → B5 → F1 → F2 → F3 → F4 → F5 → F6 → F7 → L1 → F8 (when the file arrives) → phase 6 review → device verification → phase 7.

B tasks share `main.py`, so they run in sequence. L1 touches disjoint files and may run in parallel with the F tasks.
