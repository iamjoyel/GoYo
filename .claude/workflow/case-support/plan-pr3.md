# Case support, PR 3 (app) — task plan

Branch `feat/case-support-app`, worktree `.worktrees/case-support-app`, based on
main at `517d49a` (PR 1 server merged + deployed, PR 2 panel merged).

Design: `design.md`, section **App**. The server contract below was read from
`backend/main.py` at `517d49a`, not from the design doc — where the two differ,
the code wins and the difference is noted in the task.

## Baseline (phase 2, recorded before any change)

| Check | Result |
|---|---|
| `flutter analyze --no-fatal-infos` | **No issues found** (32.1 s) |
| `flutter test` | **All tests passed** — 2,078 tests, 179 files, 2 min 58 s |

`flutter pub outdated` prints an advisory line before analyze; it is not a
failure and was there before this branch.

## The server contract this PR is written against

| Route | Sends | Gets back |
|---|---|---|
| `GET /api/app/report-categories` | — (no token needed) | `{categories:[{key,label}]}`, enabled only, in order |
| `POST /api/app/support/files` | multipart `file` | `{file_token,width,height,bytes}` · 30/hour/account · 10 MB |
| `POST /api/app/places/{p}/photos/{id}/report` | `{reason,description?,file_tokens?,client_ref?}` | `{status:"reported",case_ref,conversation_ref,status_label}` |
| `GET /api/app/support/conversations` | — | `{conversations:[item]}`, general first, then cases newest-first |
| `GET /api/app/support/conversations/{ref}/messages` | — | `{conversation:item,messages:[msg]}`, newest 200, oldest first; marks read |
| `POST .../messages` | `{text,file_tokens}` | `{message:msg}` · 3 files · 15/10 min, 60/day |
| `POST .../appeal` | `{text}` | 200, or 404 nothing to appeal / 409 already appealed |
| `GET /api/app/support/files/{ref}` | — | **raw image bytes**, `private, no-store` |

`item` = `{ref,kind,title,status,unread,last_at,last_text,last_from,case}` where
`case` is null on the general thread and otherwise
`{case_ref,place_name,category_label,status_label,solved,image,image_state,role,action?}`.
`msg` = `{key,from,sender_name,official,kind,text,files:[{ref,width,height,deleted}],created_at}`.

Four things in that table are easy to get wrong and each has a test below:

1. **`general` is a ref.** `GENERAL_REF = "general"` (main.py:7807) — the legacy
   thread is reached through the same two routes as a case, not the old
   `/api/app/support/messages/{email}` pair.
2. **File bytes need the session token and must not be cached.** The server
   sends `Cache-Control: private, no-store` and the object is sealed in the
   bucket, so `CachedNetworkImage` (disk cache) and `Image.network` (no token,
   no pinning) are both wrong. `secure_http` attaches the token to every call
   to our own API (`attachSession`, secure_http.dart:189), so a plain
   `http.get` is all that is needed — and the bytes stay in memory.
3. **`image_state`** is `null`, `"hidden"` or `"removed"`, and `image` is null
   for the last two. The reporter sees the photo only while the public wall
   would; the owner sees their own until it is deleted.
4. **The reporter's first message already exists.** Opening a case posts
   "Thanks for your report. Your case number is GY-…" into their conversation
   with `read=True` (main.py, `CASE_RECEIVED_TEXT`). The success screen must
   not post its own, or the thread opens with it twice.

---

# Group A — the service layer (no UI yet)

### Task A1 — the wire types
- **Files:** new `flutter_app/lib/services/support_service.dart`; new
  `flutter_app/test/support_service_test.dart`
- **Change:** immutable classes with `fromJson`: `SupportFileRef`
  (`ref,width,height,deleted`), `SupportMessageItem`
  (`key,fromMe,senderName,official,kind,text,files,createdAt`),
  `SupportCaseHeader`
  (`caseRef,placeName,categoryLabel,statusLabel,solved,image,imageState,role,action`),
  `OwnerCaseAction` (`kind,reason,expiresAt,canAppeal,appealStatus`),
  `SupportConversationSummary`
  (`ref,isCase,title,status,unread,lastAt,lastText,lastFrom,caseHeader`).
  Keys exactly as the table above. `kind` falls back to `'text'`, `from` to
  `'me'` only when the string is absent — an unknown value is kept, not
  guessed, so a newer server's message type renders as plain text rather than
  vanishing.
- **Verify:** `flutter test test/support_service_test.dart`
- **Done when:** a captured payload of one general item and one case item
  parses into the typed values, and a message with `files: []` and a missing
  `sender_name` parses without throwing.

### Task A2 — the calls
- **Files:** `lib/services/support_service.dart`; `test/support_service_test.dart`
- **Change:** `class SupportService` with
  `static http.Client client = http.pinnedClient;` (the app's seam idiom —
  `HomePage.bellClient`, `ProfilePage.uploadClient`, `GuestStore.client`) and
  `conversations()`, `messages(ref)`, `send(ref, text:, fileTokens:)`,
  `appeal(ref, text)`, `reportCategories()`. Every failure becomes a
  `SupportFailure` carrying the message to show, built from `detailFrom`
  (json_body.dart) so the server's own wording reaches the traveller; a
  timeout or socket error becomes the house "Check your connection" line.
- **Verify:** `flutter test test/support_service_test.dart`
- **Done when:** a `MockClient` returning 200 yields typed values; a 429 with
  a detail surfaces that detail; a `SocketException` surfaces the connection
  line and does not throw out of the call.

### Task A3 — the upload call
- **Files:** `lib/services/support_service.dart`; `test/support_service_test.dart`
- **Change:** `uploadFile(Uint8List bytes, {String filename})` →
  `SupportFileRef`-ish token result, as a `http.MultipartRequest` sent through
  `client.send` (the shape `uploadCheckedVisitPhoto` uses). Field name `file`.
  60 s timeout, like `_uploadTimeout`, because this is an image on a phone
  connection.
- **Verify:** `flutter test test/support_service_test.dart`
- **Done when:** the request is a POST to `/api/app/support/files` with one
  file part named `file`, and a 413 or 429 surfaces the server's detail.

### Task A4 — `CaseImage`: an authed, memory-only image
- **Files:** new `lib/widgets/case_image.dart`; new `test/case_image_test.dart`
- **Change:** a widget that takes a `SupportFileRef`, fetches
  `/api/app/support/files/{ref}` once through its own
  `static http.Client client`, keeps the bytes in a bounded
  `Map<String,Uint8List>` (memory only, evicting oldest past ~24 refs), and
  paints them with `Image.memory`. `deleted: true` paints the "no longer
  available" placeholder and **makes no request**. A failure paints a tap-to-
  retry tile (PR 2's `AuthedImage` shipped without one and a single dropped
  request cost the whole evidence grid until the page was left and reopened).
- **Verify:** `flutter test test/case_image_test.dart`
- **Done when:** mounting the same ref twice makes one request; a deleted ref
  makes none; a 503 shows the retry tile and tapping it re-requests.

---

# Group B — reporting a photo

Invoke `apple-design` before B3. Popovers, never bottom sheets; `soft.dart`
components only; the nav bar is not touched.

### Task B1 — the report call carries the new fields
- **Files:** `lib/services/visit_photos.dart:240-270`;
  `test/photo_report_send_test.dart` (new)
- **Change:** `reportVisitPhoto` gains `description`, `fileTokens` and
  `clientRef` and returns a `PhotoReportReceipt?` (`caseRef`,
  `conversationRef`, `statusLabel`) instead of `bool`. A 409 keeps today's
  meaning (already reported — the report is in) and returns a receipt with no
  refs, so the caller can still say so. The body omits a field that is null,
  so an unchanged one-tap call still sends `{reason}` alone.
- **Verify:** `flutter test test/photo_report_send_test.dart`
- **Done when:** a report with two tokens and a description posts exactly
  those keys; one without them posts `{reason}` only; a 200 receipt carries
  the case ref.

### Task B2 — the reasons come from the server
- **Files:** new `lib/services/report_categories.dart`;
  `lib/models/photo_report_reason.dart` (unchanged, used as the fallback);
  new `test/report_categories_test.dart`
- **Change:** `reportCategories()` (A2) mapped onto `PhotoReportReason`, with
  the icon looked up from `kPhotoReportReasons` by key and
  `Icons.flag_outlined` for a key this build has never heard of (admins can
  add categories). A failed or empty fetch falls back to the shipped list, so
  reporting never depends on the call.
- **Verify:** `flutter test test/report_categories_test.dart`
- **Done when:** a server list with an unknown key renders with the fallback
  icon and the server's label; a failure yields exactly `kPhotoReportReasons`.

### Task B3 — the Report photo page
- **Files:** new `lib/photo_report_page.dart`; new `test/photo_report_page_test.dart`
- **Change:** a full-screen page: the photo and place name at the top, the
  chosen category (changeable through `ActionPopover`), a `SoftField`
  description capped at `CASE_DESCRIPTION_MAX` = 1,000 with a live count, and
  the attachment strip (empty for now — B4 fills it). Send is disabled while
  sending and while the category is unset.
- **Verify:** `flutter test test/photo_report_page_test.dart` · `flutter analyze`
- **Done when:** the page renders photo, place and category, the description
  stops at 1,000 characters, and Send is disabled while a send is in flight.

### Task B4 — attachments: pick up to five, no safety gate
- **Files:** `lib/photo_report_page.dart`; `test/photo_report_page_test.dart`
- **Change:** add through a popover (gallery / camera) using `multiPickSeam`
  (visit_photos.dart:96, already a test seam: `pickMultiImage` at 1600 px,
  quality 85, so HEIC arrives as JPEG under the 10 MB cap), with × to remove
  and a thumbnail for each. Count capped at `CASE_FILES_PER_REPORT` = 5.
  **The on-device NSFW check is deliberately not run here**, and a comment
  says why: evidence of explicit content is the point of an explicit-content
  report, and `PhotoCheckPopover`/`PhotoSafety` would refuse exactly the
  reports that matter most. The server agrees (`_store_case_file` does not
  call the safety check).
- **Verify:** `flutter test test/photo_report_page_test.dart`
- **Done when:** five picks fill the strip and a sixth is refused with a
  message; removing one frees a slot; the test asserts `PhotoSafety` is never
  consulted.

### Task B5 — send: files first, then the report
- **Files:** `lib/photo_report_page.dart`; `test/photo_report_page_test.dart`
- **Change:** on Send, upload each file in turn with its own
  `SoftProgressBar`, collect the tokens, then post the report with
  `clientRef` (a random 16-char `[A-Za-z0-9_-]` value made **once per page**,
  not per attempt, so a retry after a lost answer returns the same case
  instead of a 409 — `_CLIENT_REF_RE`, main.py:13581). A file that fails to
  upload stops the send and says which one, leaving the others' tokens
  unused (the server sweeps unclaimed tokens after a day).
- **Verify:** `flutter test test/photo_report_page_test.dart`
- **Done when:** two files upload before one report call; the report carries
  both tokens and the same `client_ref` on a retry; a failed upload sends no
  report.

### Task B6 — the receipt
- **Files:** `lib/photo_report_page.dart`; `test/photo_report_page_test.dart`
- **Change:** on success the page becomes a receipt: "Case GY-XXXXXX", the
  `status_label` the server sent, and **Open conversation** pushing
  `SupportChatPage(ref: conversationRef)` (C1) — replacing the report page in
  the stack, so Back from the chat returns to the photo, not to a sent form.
  It posts no message of its own (the server already posted the receipt line).
- **Verify:** `flutter test test/photo_report_page_test.dart`
- **Done when:** the case ref is on screen, Open conversation routes with the
  ref the server returned, and no `POST .../messages` is made.

### Task B7 — the viewer opens the page
- **Files:** `lib/widgets/photo_viewer.dart:325-352`,
  `lib/widgets/place_sheet.dart:57,130-133`; `test/photo_viewer_test.dart`
- **Change:** choosing a reason now opens the report page instead of sending.
  `PlaceSheetDeps.reportPhoto` becomes
  `Future<bool> Function(BuildContext, int placeId, int photoId, String reason)`
  (the page sends; the bool is "a case was opened", which is what the viewer
  already uses to mark the photo reported). The reasons come from B2, with
  `kPhotoReportReasons` still the fallback. `_Fly`'s tree shape is left
  exactly as it is (photo-viewer trap, #124).
- **Verify:** `flutter test test/photo_viewer_test.dart test/place_sheet_photos_test.dart`
- **Done when:** picking a reason pushes the report page with that reason
  preselected, and the existing viewer tests still pass unchanged in intent.

---

# Group C — GoYo Chat Support

### Task C1 — the chat page shell
- **Files:** new `lib/support_chat_page.dart`; new `test/support_chat_page_test.dart`
- **Change:** `SupportChatPage({required String ref})` — `'general'` for the
  legacy thread. Loads `messages(ref)`, shows the header "GoYo Chat Support"
  with a verified mark and "Official Support", renders the list oldest-first,
  and keeps a `SupportService` seam for tests. Marks read by the act of
  loading (the server does it).
- **Verify:** `flutter test test/support_chat_page_test.dart`
- **Done when:** the page loads a thread, shows both parties' messages in
  order, and a load failure shows a retry rather than an empty thread.

### Task C2 — bubbles, sender names and status lines
- **Files:** `lib/support_chat_page.dart`, new `lib/widgets/support_identity.dart`;
  `test/support_chat_page_test.dart`
- **Change:** the traveller's words in `GoYo.ctaFill`, support's on
  `GoYo.floatSurface` with the **sender name the server sent**
  (`sender_name`: GoYo Chat Support or GoYo Team — never hard-coded), and
  `kind == 'status'` messages centred as a quiet line rather than a bubble.
  `support_identity.dart` holds the avatar and the verified badge so the
  chat, the inbox row and the pinned Connect row cannot drift apart.
- **Verify:** `flutter test test/support_chat_page_test.dart`
- **Done when:** a message from `goyo_team` shows "GoYo Team", a `status`
  message renders centred with no bubble, and nothing on screen says
  "GoYo support" (today's hard-coded string in `help_page.dart`).

### Task C3 — the GoYo mark asset
- **Files:** new `flutter_app/assets/brand/goyo_mark.png` (+ `2.0x/`, `3.0x/`),
  `flutter_app/pubspec.yaml`; `lib/widgets/support_identity.dart`
- **Change:** a 96 px mark downscaled from the existing
  `assets/icon/goyo_foreground.png` (1024², already in the repo) with the
  `image` package in a throwaway script run from the scratchpad, committed as
  three densities. `assets/brand/` is already declared in `pubspec.yaml`, so
  no new asset line is needed — but confirm it, because `assets/icon/` is
  **not** declared and loading from there would fail at runtime while passing
  every test.
- **Verify:** `flutter test test/support_chat_page_test.dart` · `flutter analyze`
- **Done when:** the three files exist at 96/192/288 px, and a widget test
  pumping the avatar finds the asset through `rootBundle`.

### Task C4 — the case card
- **Files:** `lib/support_chat_page.dart`; `test/support_chat_page_test.dart`
- **Change:** on a case conversation, a card above the thread: place name,
  category label, the traveller-facing `status_label`, the case ref, and the
  photo. **The case photo goes through `PlaceImage`, not `CaseImage`**:
  `image` is an ordinary public media path, the same one the spot wall
  paints, so it wants the variant picking and the disk cache every other
  spot photo gets. `CaseImage` is only ever for `/api/app/support/files`.
  When `image_state` is `hidden` or `removed`, the card says “Hidden while
  we review it” or “Photo removed” in place of the picture.
- **Verify:** `flutter test test/support_chat_page_test.dart`
- **Done when:** a case thread shows ref, place, category and status; a
  hidden state shows the placeholder and requests no image.

### Task C5 — attachments in the thread
- **Files:** `lib/support_chat_page.dart`; `test/support_chat_page_test.dart`
- **Change:** a message's `files` render as `CaseImage` thumbnails, tapping
  one opens it full screen (reusing `PhotoViewer`'s full-screen treatment
  where it fits, else a plain full-screen `Image.memory` route — decided in
  the task, not guessed here), and a `deleted` file shows the placeholder.
- **Verify:** `flutter test test/support_chat_page_test.dart`
- **Done when:** a message with two files shows two thumbnails and one
  request each; a deleted one shows the placeholder.

### Task C6 — the composer
- **Files:** `lib/support_chat_page.dart`; `test/support_chat_page_test.dart`
- **Change:** text (capped at the server's `SUPPORT_MAX_LEN`) plus attach, up
  to `SUPPORT_FILES_PER_MESSAGE` = 3, uploaded through A3 before the message
  is posted. Send is disabled while in flight; the posted message is appended
  from the server's answer, not from the local draft, so its key and time are
  the server's.
- **Verify:** `flutter test test/support_chat_page_test.dart`
- **Done when:** a message with one image posts one token; a fourth
  attachment is refused; the appended bubble carries the server's `key`.

### Task C7 — the owner's action and appeal
- **Files:** `lib/support_chat_page.dart`; `test/support_chat_page_test.dart`
- **Change:** when `case.action` is present (the owner's side only), the card
  shows what was done and its reason as written for them, and — while
  `can_appeal` — an **Appeal** entry that posts to `.../appeal`. An appeal
  already filed shows its status instead. 404 and 409 are shown as the
  server's own words, because both mean the screen is out of date.
- **Verify:** `flutter test test/support_chat_page_test.dart`
- **Done when:** an owner thread with a live action offers Appeal once, and a
  409 turns it into the "already appealed" state rather than an error snack.

### Task C8 — live while on screen
- **Files:** `lib/support_chat_page.dart`; `test/support_chat_page_test.dart`
- **Change:** a `ForegroundPoller` (period 10 s) refreshing the thread while
  the page is on screen and the app is in front, disposed with the page
  (recurring bug shape: timers in never-disposed tab pages — this is a pushed
  route, so it *is* disposed, and the test pins that). New messages are
  merged by `key`, so a poll landing beside a send cannot duplicate a bubble.
- **Verify:** `flutter test test/support_chat_page_test.dart`
- **Done when:** ten seconds of fake time makes one extra request, a
  backgrounded app makes none, and disposing the page stops the timer.

### Task C9 — the inbox
- **Files:** new `lib/support_inbox_page.dart`; new `test/support_inbox_page_test.dart`
- **Change:** `conversations()` as a list: the general thread first, then
  "Your reports" with case ref, category and status chips and an unread pill.
  **With only the general conversation it opens straight into the chat**
  (design), replacing itself in the stack so Back does not land on an empty
  list.
- **Verify:** `flutter test test/support_inbox_page_test.dart`
- **Done when:** two conversations list with their chips; one conversation
  lands on the chat with no list frame behind it.

---

# Group D — the ways in

### Task D1 — Get help keeps its FAQ and gains the real chat
- **Files:** `lib/help_page.dart`; new `test/help_page_support_test.dart`
- **Change:** the FAQ stays exactly as it is. The hand-rolled thread
  underneath (`_Msg`, `_load`, `_send`, `_bubble`, the old
  `/api/app/support/messages` pair) is replaced by a row that opens
  `SupportInboxPage`, and `HelpPage(draft:)` still works — the draft is
  carried into `SupportChatPage('general')` as the composer's starting text,
  which is what `personal_info_page.dart:617` and `connect_page.dart:1574`
  rely on for the date-of-birth request.
- **Verify:** `flutter test test/help_page_support_test.dart test/dob_via_support_test.dart`
- **Done when:** `dob_via_support_test` still passes, the draft reaches the
  new composer, and the old endpoints appear nowhere in `help_page.dart`.

### Task D2 — the unread dot on Get help
- **Files:** `lib/profile_page.dart:645-665`; new `test/profile_support_dot_test.dart`
- **Change:** the existing `GET /api/app/support/unread/{email}` (which now
  counts every conversation) puts a dot on the Get help row. Read through the
  page's existing client seam; a failed count shows no dot rather than a
  wrong one (recurring bug shape: network failure as fact).
- **Verify:** `flutter test test/profile_support_dot_test.dart`
- **Done when:** `{"unread":2}` shows the dot, `{"unread":0}` and a failure
  show none.

### Task D3 — the pinned row in Connect › Chats
- **Files:** `lib/connect_page.dart:4265-4280` and its three fallback screens
  (no card, under 18, load failed); new `test/connect_support_row_test.dart`
- **Change:** a pinned "GoYo Chat Support" row at the top of the Chats list.
  **The early return at 4270 is the trap**: today an account with no matches,
  intros or likes gets a bare `SoftEmptyState` and nothing else, so the one
  screen most likely to need support would be the one without it — the row
  must sit above the empty state, not inside the branch that skips it. Also
  on the no-card, under-18 and load-failed screens, where the design asks for
  it and where Connect otherwise offers no way to reach a person.
- **Verify:** `flutter test test/connect_support_row_test.dart test/connect_chats_lazy_test.dart test/connect_adults_only_test.dart`
- **Done when:** the row shows with no matches, with matches, and on all
  three fallback screens, and opens the inbox.

---

# Group E — routing a tap

### Task E1 — `AppRouting` learns about support
- **Files:** `lib/services/app_routing.dart`; `test/app_routing_test.dart`
- **Change:** `NotificationTarget.support`, `openSupportRef`
  (`ValueNotifier<String?>`), `goToSupport(ref)` / `consumeSupport()`, and
  `openFromNotification` gains named `kind` and `ref`. A bell row arrives as
  `type: 'admin'` with `payload.kind == 'support_message'`; a push arrives as
  `type: 'support'` with `data.ref`. Both set `openSupportRef` and return
  `support`. An `admin` row with no support kind still returns `stay`, so
  ordinary team notices are untouched.
- **Verify:** `flutter test test/app_routing_test.dart`
- **Done when:** both shapes produce the ref; a plain team notice still
  returns `stay`; an intent is consumed once.

### Task E2 — the push tap
- **Files:** `lib/services/push_service.dart:105-112`; `test/push_support_tap_test.dart` (new)
- **Change:** pass `message.data['ref']` and `message.data['type']` through
  `openFromNotification`. FCM delivers every value as a string, and the
  server sends `{"type":"support","ref":…}` (`build_message`,
  push_service.py:140-160), so no parsing is needed — but the test pins the
  exact data block the server builds.
- **Verify:** `flutter test test/push_support_tap_test.dart`
- **Done when:** a support push sets the ref and asks for the support target;
  a message push still opens its chat.

### Task E3 — the bell row
- **Files:** `lib/home_page.dart:1044-1120`; `test/home_bell_test.dart`
- **Change:** `_describeNotification` gives a `support_message` row the chat
  icon and keeps the server's generic title and body (never the message
  text). `_openNotification` passes `payload['kind']` and `payload['ref']`
  into `openFromNotification` and, on `support`, pushes the chat.
- **Verify:** `flutter test test/home_bell_test.dart`
- **Done when:** a support row opens that conversation, an ordinary admin
  notice still stays put, and no row shows message text.

### Task E4 — the shell opens the chat
- **Files:** `lib/main.dart:393-440`; new `test/support_route_test.dart`
- **Change:** `_onOpenTab` handles `support` by popping to the first route
  and pushing `SupportChatPage(ref)` on the **root** navigator — no tab
  change, so it never meets Connect's profile gate or its lock (design). A
  cold-start tap is parked on `AppRouting` exactly as today, because
  `_isLoadingAuth` returns early and `_checkAuth` calls `_onOpenTab` again; a
  tap that arrives signed out is dropped along with the chat intents.
- **Verify:** `flutter test test/support_route_test.dart`
- **Done when:** a support intent while signed in pushes the chat and leaves
  the tab alone; while signed out it is dropped; while auth is loading it
  survives until auth lands.

---

# Group F — finish

### Task F1 — version
- **Files:** `flutter_app/pubspec.yaml:19`
- **Change:** `1.0.5+56` → `1.0.6+57`. 56 belongs to the globe branch's
  TestFlight build, so 57 is the next free code; the name goes to 1.0.6
  because everything in groups B–E reaches travellers only with this build.
- **Done when:** `flutter pub get` still resolves and the suite passes.

### Task F2 — the map
- **Files:** `CODEBASE_MAP.md` (the flutter_app section)
- **Change:** the new pages, services and widget, and the changed entry
  points, with refreshed line anchors.

### Task F3 — the full baseline again
- **Change:** `flutter analyze --no-fatal-infos` and `flutter test`, compared
  against the figures at the top of this file. Anything newly red is a
  regression and blocks finishing.

### Task F4 — review
- **Change:** `/code-review high` (uploads, privacy and moderation are all
  touched), fix the findings with a test each, and write the outcome into
  `review.md` below PR 2's section.

---

## Risks I already know about

- **`connect_page.dart` is 6,065 lines** and D3 touches four places in it.
  That group is last so it can be dropped without unpicking anything else.
- **The old help thread is replaced, not kept.** Travellers on 1.0.5 keep
  reading replies through `/api/app/support/messages/{email}`, which the
  server still answers with case messages prefixed `[Report GY-…]`. Nothing
  about D1 changes that; it only stops *this* build from using it.
- **Evidence images are never cached to disk.** If a future task reaches for
  `CachedNetworkImage` for a support file, it will work locally against a dev
  backend with no sealing and fail in production. The comment in
  `case_image.dart` says so.
- **28 tasks is large for one PR.** Groups A–B (reporting) and C–E (chat and
  routing) are separable if you would rather land them apart; say so before
  group C starts, because after that the entry points reference both.
