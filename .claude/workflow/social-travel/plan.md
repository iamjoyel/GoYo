# Trip sharing and group chat — plan

Status: approved by the owner 2026-12-23. Design approved the same day (`design.md`). Base: `main` at 5892271.
Worktree: `.worktrees/social-travel`. Line numbers are at 5892271; search for the symbol if they have moved.

## Baseline

Recorded 2026-12-23 in this worktree, before any change.

| Component | Result |
|---|---|
| backend | `py_compile` ok; the CI list: **2,927 passed, 53 skipped**, 0 failed. All 53 skips are the tests that need Postgres. With Task 0's local Postgres: **2,980 passed, 0 skipped**, 0 failed. |
| flutter_app | `flutter analyze --no-fatal-infos`: no issues; `flutter test`: **2,386 passed** |
| admin_dashboard | lint clean; **474 passed**; production build ok |
| website | not run yet; it is recorded at the start of Task 46, the only task that touches it |

One trap: `test_admin_feedback.py` failed 5 of its tests once, when it was run first in a hand-picked group of files beside another run. It passes alone, in smaller groups and in CI's order, so the full list is always run in CI's order.

Running it: this computer has 7.8 GB of memory and about 1 GB free, so heavy suites do not run side by side. The backend list runs in two halves. `flutter test` runs as one process with `--concurrency=3`; two processes in one checkout break each other's `build/` folder. `flutter pub get` rewrites four generated plugin files, which are never committed.

## How every task works

- **Test first.** Write the test, run it, see it fail for the right reason, then write the smallest change that passes. One commit per task, `git commit -F`.
- **Each task:** one fresh subagent builds it, a second read-only one checks the diff against the task text, then I review the fit. At most two agents at a time.
- **Backend tests** run through the scratch runner (`be.sh`): throwaway SQLite, R2, Resend and Firebase blanked. "BE" below means that runner with the named file.
- **App tests:** "APP" means `flutter test <file>`, then `flutter analyze --no-fatal-infos`.
- **Never:** `dart format` or `sed -i` on existing files, bare `git stash`, a nav bar change, production data, push, PR, merge, deploy or build without a yes.
- **UI tasks** load `apple-design:apple-design` first and use `lib/widgets/soft.dart`, `ActionPopover` and tokens only. Loading, empty and failed are three different states on every new screen.

Every new route takes the account from the token (`_caller`, then the account's id) and never from the request.

---

## Setup

### Task 0 — Local Postgres for the locking tests
- **Files:** scratchpad only, nothing in the repo
- **Change:** download `pgserver-0.1.4-cp312-cp312-win_amd64.whl` from PyPI (12.8 MB, SHA-256 `406e9355…ed2d`), check the hash, unpack it, run it on 127.0.0.1 with an empty database, and point `GOYO_TEST_POSTGRES_URL` at it.
- **Verify:** BE `test_chat_key_races.py test_checkin_races.py`: the Postgres tests pass instead of skipping
- **Done when:** the baseline skips are re-run on Postgres and recorded above

---

## PR 1 — Backend: groups (`feat/social-travel-1-groups-api`)

**Tasks 1–18 are done** (see the commits on the branch). Added on the way: a DELETE route for the photo, 30 name or photo changes an hour, time limits on dead database connections, and notices sent after the answer on two threads.

### Task 1 — Group rules as a pure module
- **Files:** new `backend/social/__init__.py`, `backend/social/groups.py`, `backend/social/test_groups.py`
- **Change:** constants `MAX_PEOPLE=50`, `GROUPS_PER_DAY=10`, `INVITES_PER_DAY=50`, `MESSAGES_PER_MINUTE=30`, `REINVITE_AFTER_DAYS=7`, `MAX_DECLINES=2`; `can(role, action) -> bool`; `may_invite(status, declines, responded_at, now) -> refusal|None`; `next_admin(members) -> user_id|None` (longest-standing); `clean_name(raw)` (trim, 1–60 characters, control characters out)
- **Verify:** BE `social/`: every cell of the design's role table and every invitation move, legal and illegal
- **Done when:** the module imports only the standard library

### Task 2 — Ship the package
- **Files:** `backend/Dockerfile` (after line 45), `.github/workflows/ci-backend.yml` (test list)
- **Change:** `COPY --chown=goyo:goyo social/ ./social/`; add `social/` to the pytest list
- **Verify:** `git diff` shows two lines; BE `social/`
- **Done when:** both files name the package. (Without the `COPY` line, production would fail at import.)

### Task 3 — Group tables
- **Files:** `backend/main.py` (after `PushDevice`, ~16846), `backend/test_groups_schema.py`
- **Change:** `ConnectGroup`, `ConnectGroupMember`, `ConnectGroupKey`, `ConnectGroupMessage`, `ConnectGroupMessageLike` as in the design. Unique: `(group_id, user_id)`, `(group_id, version)`, `(group_id, sender_id, client_id)`, `(message_id, user_id)`. Foreign keys to `users.id`: CASCADE for memberships and likes, SET NULL for senders and "set by". `safety_reports.group_id` in `_LATE_ADDITIVE_COLUMNS` (2739).
- **Verify:** BE `test_groups_schema.py test_schema_migrations.py test_schema_lock.py test_account_ownership.py`
- **Done when:** a database made by the old code gains the tables and column at startup on both databases, and no new column holds an address

### Task 4 — Group keys
- **Files:** `backend/key_service.py` (after `unwrap_chat_key`), `backend/test_group_keys.py`
- **Change:** `wrap_group_key(group_id, version, raw)`, `unwrap_group_key(group_id, version, wrapped)` with `_derive("group", f"{group_id}:{version}")`
- **Verify:** BE `test_group_keys.py`: opens its own; refuses another group, another version, and a chat key of the same number
- **Done when:** those four cases pass

### Task 5 — Who may see a group
- **Files:** `backend/main.py` (new "Groups" section after `connect_chat_send`), `backend/test_groups_api.py`
- **Change:** `_group_for(db, uid, ref, *, need="member"|"admin"|"invited")` returns `(group, membership)` or the same 404 for unknown, closed, not a member and removed; 403 only for a member who lacks admin. `_lock_group(db, id)` with `with_for_update().populate_existing()`. `_people(db, uids)` returns first name, photo and `public_id`, never an address, and leaves out accounts that are not Active.
- **Verify:** BE `test_groups_api.py -k gate`
- **Done when:** an outsider's answer is byte-for-byte the same as for a made-up ref

### Task 6 — Create a group
- **Files:** same two
- **Change:** `POST /api/connect/groups` `{name, invite_ids[], client_id}`. Order: `_caller`, `_my_profile_or_404` (18+), `_refuse_if_restricted`, daily limit, name through `sanitize_text` + `contains_banned_words`, each invitee through `_resolve_subject` + `_matched` + block check, then group, creator as admin, invitations and a system line in one commit
- **Verify:** BE `-k create`: creator is admin; stranger, blocked and duplicate invitees refused with nothing written; a repeated `client_id` returns the same group
- **Done when:** a refusal leaves zero rows

### Task 7 — List groups and invitations
- **Files:** same two, `backend/test_query_growth.py`
- **Change:** `GET /api/connect/groups` → `{groups:[{ref,name,photo_url,people,role,muted,unread,last_message}], invitations:[{ref,name,photo_url,people,invited_by,has_blocked}]}`
- **Verify:** BE `-k list`; the query count is the same for 1 and 20 groups
- **Done when:** an invitation shows no messages and no member list

### Task 8 — Invite and cancel
- **Files:** same two
- **Change:** `POST …/{ref}/invites` `{ids[]}`, `DELETE …/{ref}/invites/{public_id}`. Under `_lock_group`; counts open invitations towards 50; `may_invite` for re-invites
- **Verify:** BE `-k invite`: only admins; only their own friends; person 51 refused; 7-day wait; second decline final; across a block refused
- **Done when:** all pass, plus on Postgres two admins inviting into the last place → one succeeds

### Task 9 — Accept and decline
- **Files:** same two
- **Change:** `POST …/{ref}/accept` and `/decline`. Accept sets `joined_at` and `first_message_id = newest + 1`, and adds a system line. Declining is silent.
- **Verify:** BE `-k "accept or decline"`: accepting a cancelled, declined or closed invitation is the plain 404; accepting twice is harmless
- **Done when:** the joining point is set in the same commit as the status

### Task 10 — Leave, remove, change role
- **Files:** same two
- **Change:** `POST …/leave` `{successor_id?}`, `DELETE …/members/{public_id}`, `PUT …/members/{public_id}/role`. Each raises `key_version`. A sole admin leaving gives admin to the successor, else to `next_admin`. The last person out erases the group.
- **Verify:** BE `-k "leave or remove or role"`; on Postgres the last two admins leaving at once → exactly one admin remains
- **Done when:** no sequence in the tests leaves a group with people and no admin

### Task 11 — Details, name, photo, mute, close
- **Files:** same two, `_upload_columns()` (861)
- **Change:** `GET` and `PATCH …/{ref}`, `POST …/{ref}/photo` (`_store_upload` + `_own_photo_gate("group")`), `PUT` / `DELETE …/mute`, `DELETE …/{ref}` (close). A replaced photo goes through `enqueue_media_deletion` before the commit. `ConnectGroup.photo_url` joins `_upload_columns()`; extend the column-name check to `*photo_url`.
- **Verify:** BE `-k "details or photo or mute or close"` + `test_image_variants.py test_media_erasure.py`
- **Done when:** the old photo is queued for deletion exactly once and only if nothing else uses it

### Task 12 — The group key route
- **Files:** same two
- **Change:** `POST …/{ref}/key` → `{version, keys:{version: key}}` for the versions used since the caller joined. The first key of a version is made under `_lock_group`.
- **Verify:** BE `-k key`: a newcomer does not get older versions; a removed person gets 404; on Postgres two first requests → one key
- **Done when:** those pass

### Task 13 — Send
- **Files:** same two
- **Change:** `POST …/{ref}/messages` `{text, encrypted, key_version, reply_to_id, client_id}`. Order as `connect_chat_send`, plus 30 a minute. An old `key_version` → 409 `{"code":"key_changed"}`. The server opens the text only for the word check. A reply must be to a message this member can see.
- **Verify:** BE `-k send`: outsider, removed and invited people refused; repeated `client_id` → one message; banned word refused in sealed text; reply to a message from before joining refused
- **Done when:** all pass

### Task 14 — Read, page, mark read
- **Files:** same two
- **Change:** `GET …/{ref}/messages?before=&after=&limit=50` (cap 100) and `POST …/read` `{message_id}`. Never returns anything below `first_message_id`. A blocked person's message arrives as `{hidden:true}` with no text; the person who was blocked sees no difference.
- **Verify:** BE `-k "page or read or blocked"`; fixed query count for 10 and 100 messages
- **Done when:** a newcomer cannot reach an earlier message by any parameter

### Task 15 — Edit, delete, like
- **Files:** same two
- **Change:** `PATCH` / `DELETE …/messages/{id}` and `POST …/{id}/like`. Own messages within `EDIT_WINDOW`; admins may delete anyone's at any time. A deleted message keeps its row and loses its text and likes.
- **Verify:** BE `-k "edit or delete or like"`: a member cannot delete another's; an edit gets the same word check
- **Done when:** all pass

### Task 16 — Live events, pushes and bell
- **Files:** `backend/push_service.py`, `backend/main.py` (`_push_to_devices`, group section), `backend/test_push.py`, `backend/test_groups_notify.py`
- **Change:** push kinds `group_invite` and `group_message` with fixed wording and `data = {type:"intro", kind, ref}` and tag `group-<ref>`. `_group_event()` sends live `group_message`, `group_changed` and `group_invite` to active members only. Bell rows use type `admin` + `kind`, one unseen row per group. Muted members and blockers get no push.
- **Verify:** BE both files: no name, group name or text in any push; an old build's `type` always routes to Chats; one invitation notice per group per day
- **Done when:** all pass and every existing `test_push.py` test is unchanged

### Task 17 — Report a message or a group
- **Files:** `backend/main.py` (`_feed_safety_queue`, `REPORT_CONTEXTS`), `backend/test_groups_reports.py`
- **Change:** `POST …/messages/{id}/report` and `POST …/{ref}/report` `{reason}`. The server reads the message itself as evidence. A group report is filed against whoever last set the reported name or photo. `_feed_safety_queue` accepts `group_id`.
- **Verify:** BE `test_groups_reports.py test_safety_reports.py`
- **Done when:** the reporter cannot change the quoted words, and is never named to the group

### Task 18 — Account deletion, restore and erasure
- **Files:** `backend/main.py` (`_soft_delete_account` ~11670, `purge_personal_data` 12039), `backend/test_groups_deletion.py`
- **Change:** soft delete: give admin to `next_admin` if they were the only one, and raise the key version. Erasure: cancel their open invitations, delete memberships and likes, blank their messages with no sender, delete a photo they set, erase groups left empty.
- **Verify:** BE `test_groups_deletion.py test_deletion_identity.py test_deletion_settlement.py test_media_erasure.py test_account_ownership.py`
- **Done when:** after erasure no new table names the account, other people's messages remain, and `deleted_accounts` has no new fields

### Task 19 — PR 1 wrap-up
- **Files:** `.github/workflows/ci-backend.yml` (new test files), `CODEBASE_MAP.md`
- **Verify:** the full backend list against the baseline; a 50-person send is timed and recorded
- **Done when:** nothing is newly red

---

## PR 2 — Backend: trip sharing (`feat/social-travel-2-trips-api`)

### Task 20 — What may be shared, as a pure module
- **Files:** new `backend/social/shared_trip.py`, `backend/social/test_shared_trip.py`
- **Change:** `build_copy(plan, payload, *, include_stay) -> SharedTrip` from allowed fields only: days, dates, themes, leg type, name, position, times, durations, place id, meal kind, travel mode; for a rebuild only area, dates, daily windows, pace, travel mode and `include_meals`. A hidden stay loses its name and position, the travel legs beside it lose distance and time, and the copy loses its clock times and daily windows. Limits: 30 days, 60 legs a day, 512 KB, clipped strings, finite numbers.
- **Verify:** BE `social/`: a plan stuffed with needs, diet, party, budget, reasons, warnings and unknown keys comes out with none of them; both plan shapes; NaN refused; the stay's position appears nowhere in the output text
- **Done when:** an unknown field can never pass through

### Task 21 — Trip tables
- **Files:** `backend/main.py`, `backend/test_shared_trips_api.py`, `backend/test_groups_schema.py`
- **Change:** `SharedTrip`, `SharedTripTarget`; `connect_messages.shared_trip_id` in `_LATE_ADDITIVE_COLUMNS`; `connect_group_messages.shared_trip_id`
- **Verify:** BE `test_groups_schema.py test_schema_migrations.py`
- **Done when:** an existing database gains them at startup

### Task 22 — Share a trip
- **Files:** same two
- **Change:** `POST /api/connect/trips` `{client_id, title, destination, plan, payload, include_stay, targets:[{match_id|group_ref, text, encrypted, key_version}]}`, 1–10 targets. All targets are checked first; then one copy, and one message with one target row per chat, in one commit. The title gets the word check; a place name, theme or destination that fails it is left out, because real places fail it too ("Dickens Museum").
- **Verify:** BE `-k share`: someone else's chat, a blocked pair and a group they left are refused with nothing sent; repeated `client_id` sends once
- **Done when:** a refusal leaves zero rows

### Task 23 — The card in chat
- **Files:** `backend/main.py` (`connect_chat_messages` 19454, `connect_matches` 19280, group page), same tests
- **Change:** messages gain `trip: {ref,title,destination,start_date,end_date,days,cover_url,shared,mine}` only when there is one. The cover is looked up from approved spots at read time.
- **Verify:** BE `-k card`; an ordinary message's keys are exactly as before; fixed query count
- **Done when:** a chat without trips answers byte-for-byte as before

### Task 24 — Open and stop sharing
- **Files:** same two
- **Change:** `GET /api/connect/trips/{ref}` and `DELETE …/{ref}/targets/{message}`. Opening needs the owner, or a live target in a chat the caller can read now (block, membership, joining point), and an Active owner. Everything else is one 404. Spots use `_place_visible`. Deleting the message also stops sharing.
- **Verify:** BE `-k "open or stop"`: outsider, removed member, blocked friend, stopped share and deleted owner all get the same 404; restoring the owner brings it back; stopping in one chat leaves the others
- **Done when:** all pass

### Task 25 — Trip notifications
- **Files:** `backend/push_service.py`, `backend/main.py`, `backend/test_push.py`
- **Change:** one-to-one: copy "Someone shared a trip with you", `data = {type:"message", match_id, kind:"trip"}`, bell type `message` + `kind:"trip"`, one notice rather than two. In groups it counts as a group message.
- **Verify:** BE `test_push.py`; a muted chat sends none
- **Done when:** an old build's tap opens the chat

### Task 26 — Friend-request notice
- **Files:** `backend/main.py` (`connect_swipe` 19049), `backend/push_service.py`, `backend/test_connect_request_notice.py`
- **Change:** after a like that did not match: one open bell row, at most one push per 6 hours, same visibility rules as `connect_likes`
- **Verify:** BE new file + `test_connect_limits.py`: none for a pass, a repeated like, a blocked, hidden, restricted or shadowbanned liker; a like that matches sends only the match notice; the liker's answer is unchanged
- **Done when:** the liker cannot tell whether a notice was sent

### Task 27 — Live edits, deletes and likes in one-to-one chat
- **Files:** `backend/main.py` (19549, 19581, 19841), `backend/test_connect_websocket.py`
- **Change:** push live `message_changed` `{match_id, message_id}` to the other person
- **Verify:** BE `test_connect_websocket.py`
- **Done when:** the event arrives and its type is not `message`

### Task 28 — Trip reports, deletion and PR 2 wrap-up
- **Files:** `backend/main.py`, `backend/test_groups_deletion.py`, `ci-backend.yml`, `CODEBASE_MAP.md`
- **Change:** a reported trip message carries its title and place names as evidence. Erasing an account deletes its trip copies and targets; erasing a chat or group deletes its targets, and copies left with none.
- **Verify:** the full backend list against the baseline
- **Done when:** nothing is newly red and no trip copy is left without an owner

---

## PR 3 — Admin panel (`feat/social-travel-3-admin`)

### Task 29 — Moderator actions on the server
- **Files:** `backend/main.py` (after 21900), `backend/test_groups_reports.py`, `backend/test_admin_role_routes.py`
- **Change:** `POST /api/admin/safety/groups/{id}/reset-name`, `/reset-photo`, `/close`, each `{report_id, reason}`, audited, with a system line in the group. The report detail gains `group: {name, photo_url, people, closed}`. Permission: `account.restrict`, the one moderators already need to restrict someone.
- **Verify:** BE both files: support agents and read-only admins refused
- **Done when:** every action writes an audit row

### Task 30 — The panel
- **Files:** `admin_dashboard/src/api.ts`, `admin_dashboard/src/pages/Safety.tsx`, `Safety.test.tsx`
- **Change:** a "Group" block in the report window with the three actions, each confirmed; labels for the new contexts; no message text beyond the evidence
- **Verify:** `npm run lint`, `npm run test:run`, `VITE_API_ORIGIN=https://api.goyonders.com npm run build`
- **Done when:** a report without a group looks exactly as before

---

## PR 4 — App: groups (`feat/social-travel-4-groups-app`)

### Task 31 — Models and API
- **Files:** new `flutter_app/lib/groups/group_models.dart`, `group_api.dart`, `test/group_models_test.dart`
- **Change:** typed group, invitation, person and message; one function per route, each returning a result that keeps "failed" apart from "empty"
- **Verify:** APP `test/group_models_test.dart`
- **Done when:** a missing or wrong field never throws

### Task 32 — Group encryption on the phone
- **Files:** `lib/services/connect_crypto.dart`, `test/connect_crypto_test.dart`
- **Change:** `encryptGroup(ref, text) -> (text, version)`, `decryptGroup(ref, version, blob)`; keys kept per `(ref, version)` in memory and the keystore; dropped by `lock()`, `forgetCachedKeys()` and an account change; same lock check as one-to-one. Message sending never falls back to readable text for groups.
- **Verify:** APP `test/connect_crypto_test.dart`
- **Done when:** existing tests are unchanged and a locked phone reads nothing

### Task 33 — Live events and badge
- **Files:** `lib/services/connect_service.dart`, new `test/connect_service_events_test.dart`
- **Change:** `group_message` counts towards the badge; `group_changed`, `group_invite` and `message_changed` do not; expose a "reconnected" event so an open chat catches up
- **Verify:** APP the new test
- **Done when:** existing `match` and `message` behaviour is unchanged

### Task 34 — Where taps go
- **Files:** `lib/services/app_routing.dart`, `push_service.dart`, `lib/main.dart` (~420), `lib/home_page.dart` (`_describeNotification` ~1045), `test/app_routing_test.dart`, `test/home_bell_test.dart`
- **Change:** `openGroupRef` intent, consumed once and cleared on sign-out; `kind` read before `type`; bell wording and icons for `group_invite`, `group_message`, `trip` and `connection_request`
- **Verify:** APP both tests, cold start included
- **Done when:** each row of the design's notification table opens its screen, and unknown kinds still stay put

### Task 35 — Groups in Chats
- **Files:** `lib/connect_page.dart` (`_ChatsViewState` 3911), new `lib/groups/group_tiles.dart`, `test/connect_groups_list_test.dart`
- **Change:** a fourth request beside matches, intros and likes; invitations above the list with Accept and Decline; groups and chats in one list by newest message; Create group in Chats, also in the empty state (its wording changes, because there is now something to do). A failed groups request shows a retry line and never hides the chats.
- **Verify:** APP the new test + `connect_chats_lazy_test.dart connect_support_row_test.dart nav_bar_lock_test.dart`
- **Done when:** an account with no groups sees today's list plus the Create action

### Task 36 — Create a group
- **Files:** new `lib/groups/create_group_page.dart`, `lib/groups/friend_picker.dart`, `test/create_group_page_test.dart`
- **Change:** name, optional photo (existing crop and safety check), searchable friends, 50 limit shown, one `client_id` per attempt
- **Verify:** APP the test at 360 dp, tablet width and largest text
- **Done when:** a failed create keeps what was typed and a retry makes one group

### Task 37 — Bubbles that work in both chats
- **Files:** `lib/widgets/message_bubble.dart`, `test/message_gestures_test.dart`
- **Change:** `MessageBubble` takes an optional sender name, colour and photo, and the "blocked" and system-line looks; one-to-one use is unchanged
- **Verify:** APP that test with every existing case untouched
- **Done when:** a one-to-one bubble builds the same tree as before

### Task 38 — The group chat
- **Files:** new `lib/groups/group_chat_page.dart`, `test/group_chat_page_test.dart`
- **Change:** newest 50 then older on scroll, live updates, reply, like, edit, delete, report, resend, lock panel, catch-up after reconnecting and coming back to the app; 409 `key_changed` fetches the key and sends again once; being removed closes the page with a plain message
- **Verify:** APP the test
- **Done when:** a send that fails stays on screen as "Not sent. Tap to retry", and is never posted twice

### Task 39 — Group details
- **Files:** new `lib/groups/group_details_page.dart`, `test/group_details_page_test.dart`
- **Change:** people and roles, invite, cancel, remove, make admin, rename, photo, mute, report, leave (with successor), close. Admin actions are absent for members. Destructive actions are confirmed.
- **Verify:** APP the test as admin, member and sole admin
- **Done when:** a server refusal is shown in its own words and the list reloads

### Task 40 — PR 4 wrap-up
- **Files:** `test/route_rebuild_test.dart` (new pages), `CODEBASE_MAP.md`
- **Verify:** `flutter analyze --no-fatal-infos`; the full `flutter test`
- **Done when:** nothing is newly red against the baseline

---

## PR 5 — App: trip sharing and legal text (`feat/social-travel-5-trips-app`)

### Task 41 — Trip API and models
- **Files:** new `lib/trips/shared_trip.dart`, `lib/trips/trip_share_api.dart`, `test/shared_trip_test.dart`
- **Change:** the card, the shared trip as `ItineraryPlan` + payload, share, open, stop. Shared trips are never written to the disk cache.
- **Verify:** APP the test
- **Done when:** "no longer shared" and "couldn't load" are different results

### Task 42 — Share page
- **Files:** new `lib/trips/share_trip_page.dart`, `lib/saved_page.dart` (`TripHeaderBar` 58, `_buildItineraryTab` 2012), `test/trip_header_test.dart`, `test/share_trip_page_test.dart`
- **Change:** a Share button; card preview; "Include where we're staying" off by default, with one line on what is never shared; friends and groups, up to 10; Send. Guests are asked to sign in, and people without a traveller card are sent to make one.
- **Verify:** APP both tests; the header wraps at 360 dp and largest text
- **Done when:** a failed send keeps the choices and a retry sends once

### Task 43 — The card
- **Files:** new `lib/trips/trip_card.dart`, `lib/connect_page.dart` (`_ChatScreen` message list), `lib/groups/group_chat_page.dart`, `test/trip_card_test.dart`
- **Change:** cover through `ApiConfig.mediaUrl` with category art behind it, title, destination, dates, days, **View itinerary**; "No longer shared" look; long-press popover with Reply, Save, Report and, for the sender, Stop sharing (which says saved copies stay)
- **Verify:** APP the test in light and dark, both sides of the chat
- **Done when:** the text on every fill passes the existing contrast checks

### Task 44 — The full itinerary
- **Files:** new `lib/trips/shared_trip_page.dart`, `test/shared_trip_page_test.dart`
- **Change:** read-only days and stops, Map (`ItineraryMapPage` with nothing completed), **Save** through `LocalItineraryStore.save`, **Discuss** back to the chat with the card quoted. It never touches `ItineraryGlobalState`.
- **Verify:** APP the test, including that the traveller's own open trip is unchanged after viewing and saving
- **Done when:** a saved copy opens from Saved offline and can be edited without a stay

### Task 45 — Live edits in one-to-one chat
- **Files:** `lib/connect_page.dart` (`_ChatScreen` listener), `test/connect_live_edit_test.dart`
- **Change:** `message_changed` for the open chat reloads it without moving the scroll position or the typed text
- **Verify:** APP the test
- **Done when:** the other phone's edit shows without leaving the chat

### Task 46 — Legal text
- **Files:** `lib/legal_pages.dart`, `GoYo website/frontend/src/lib/legalContent.js`, new `test/legal_social_test.dart`
- **Change:** groups, shared trips (what is and is not included, stored readable, saved copies stay), and the corrected voice-note sentence, the same words in both copies. **I show the owner the wording before committing it.**
- **Verify:** APP the test + the three existing `legal_*` tests; website `npm run lint` and `npm run build`
- **Done when:** the owner has approved the words

### Task 47 — Whole suite and two-account check
- **Files:** none in the repo; temporary debug entry and `launch.json` changes are reverted
- **Change:** a local backend and two local test accounts. A is the Android emulator or the `.nearbydev` test app; B is a second emulator if memory allows, otherwise driven through the API. Go through: share to a friend; share to a group; open; save; discuss; stop sharing; create, invite, reject, accept, message, rename, promote, remove, leave; block inside a group; report; delete and restore an account.
- **Verify:** screenshots, plus the full backend, app and admin suites against the baseline
- **Done when:** each step's result is written in `review.md`, including anything not checked

### Task 48 — Review and records
- **Files:** `review.md`, `CODEBASE_MAP.md`, memory
- **Change:** `/code-review high` before each PR, zero critical findings; a memory note with the rules and traps found
- **Done when:** I ask the owner how to finish: PRs, merge or keep

## Order and stops

Branches are stacked in the order above, and each PR is reviewed (Task 48's review step) before the next begins. I stop and ask before: pushing or opening any PR, merging, deploying, the legal wording, and any app build. If a task needs a rule the design doesn't have, I come back with the question rather than choosing.
