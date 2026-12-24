# Chat follow-ups — plan

Status: approved by the owner on 2026-12-24. Design approved 2026-12-24 (`design.md`).

Work happens on `feat/chat-followups`, from main 7f698d0, in `.worktrees/social-travel`. Nothing is pushed without a yes.

## Baseline (before any change)

Recorded 2026-12-24 at 7f698d0. No failures, nothing skipped.

- **Server:** 4,458 passed (2,370 + 2,088, in two halves side by side), on SQLite and a local Postgres.
- **App:** 2,561 passed; `flutter analyze` finds nothing.
- **Website:** lint clean, 160 tests passed.

## Rules for every task

- The failing test comes first, is run, and fails for the expected reason. Then the smallest change, then the area's tests, then a commit.
- `main.py` has CRLF line ends: edit by exact replacement, never `sed -i`. Never `dart format` an existing file. The nav bar is not touched.
- Every refusal to somebody outside a chat, or without the right to a link, is the same "not found".
- App screens: the apple-design skill, `soft.dart` components, `ActionPopover`, design tokens only.
- After each task a second pair of eyes checks the diff against the task alone; then I check the fit with the code around it.

Server tests run with `be.sh` (throwaway SQLite and Postgres, live credentials blanked). App tests run with `flutter test --no-pub <file>`.

## Part 1 — server and website

### Mute

**1. No bell for a muted one-to-one chat**
- Files: `backend/main.py` (`_chat_notify_message`, `connect_mute`), `backend/test_connect_mutes.py`
- Change: new `_chat_muted(db, email, match_id)`, the one rule, used by `_push_to_devices` too. When it says yes: no bell row, and `"quiet": true` in the live event. Muting deletes that chat's waiting `message` bell rows.
- Verify: message to a muted chat gives 0 bell rows, 0 pushes, 1 quiet event; an expired mute gives 1, 1 and a loud one; another chat of the same person is untouched.

**2. No bell for a muted group**
- Files: `main.py` (`_group_notify_message`, the group mute route), `test_groups_notify.py`
- Change: `_group_bell` gets only those who have not muted it. Muting clears that group's `group_message` bell rows. Invitations are untouched.
- Verify: as task 1, plus an invitation still rings.

**3. The chat list says which chats are muted**
- Files: `main.py` (`connect_matches`), `test_connect_mutes.py`, `test_query_growth.py`
- Change: `"muted": bool` on each match, one query for all of them.
- Verify: true, false and expired; the number of queries does not grow with the chats.

### Keeping a left group

**4. Store the cut-off**
- Files: `main.py` (`ConnectGroupMember`, `ConnectGroup`, `_LATE_ADDITIVE_COLUMNS`, `_end_membership`, `connect_group_accept`), `social/groups.py`, `test_groups_schema.py`, `test_groups_api.py`
- Change: columns `last_message_id`, `last_key_version`, `left_name`; `connect_groups.emptied_at`. `_end_membership` sets the first three under the group's lock: the "left" line's number, the version before it goes up, the name. Accepting an invitation clears them. A membership is *kept* when it is not active and has `last_message_id`.
- Verify: values after leaving, being removed and coming back; an older row without them is not kept; on Postgres, a message sent at the same moment lands on one side of the line only.

**5. One rule for who may read, and how far**
- Files: `main.py` (`_GROUP_NEEDS`, `_group_for(need="reader")`, `_group_messages_seen`, `_group_message_here`, the page and message-report routes), `test_groups_api.py`
- Change: "reader" = active or kept. Every read stops at `last_message_id`. All other routes keep needing an active member.
- Verify: a table test calls **every** group route as somebody who left: reading, keys, reporting and deleting the kept chat answer; everything else is 404. `before`, `after` and single numbers past the cut-off find nothing.

**6. What a kept chat shows of later changes**
- Files: `main.py` (`_group_message_out`, `_group_text_out`), `test_groups_api.py`
- Change: edited after they left: no words, `"changed_after": true`. Deleted: as deleted. Likes left out. Trips by others: a card that can't be opened; their own as before.
- Verify: one test for each.

**7. Keys end where they left**
- Files: `main.py` (`connect_group_key`), `test_group_keys.py`
- Change: a kept member gets versions from `first_key_version` to `last_key_version`, and never causes a new key to be made.
- Verify: after two later messages under a new version, that version is not in the answer.

**8. Kept chats in the list, and deleting one**
- Files: `main.py` (`connect_groups`, new `DELETE /api/connect/groups/{ref}/kept`), `test_groups_api.py`, `test_query_growth.py`
- Change: `"kept": [{ref, name, left_at, how, last_message}]`, no photo and no number of people. Also while an invitation waits. Deleting clears the cut-off, may be repeated, and leaves the open invitation alone.
- Verify: listed after leaving and being removed, gone after closing, deleting and rejoining.

**9. The last person leaves**
- Files: `main.py` (`_leave_group`, `erase_closed_groups`, `_erase_from_groups`), `test_groups_deletion.py`
- Change: instead of erasing at once, set `emptied_at`, cancel open invitations, erase after 30 days, or as soon as nobody keeps a copy. Erasing the last member's account leaves other people's kept copies readable for the same 30 days.
- Verify: kept readers can read on day 29 and nothing is left on day 31; the photo file is queued for deletion.

**10. Moderation reaches kept chats**
- Files: `main.py` (reset name, close group), `test_groups_reports.py`
- Change: resetting a group's name also resets `left_name`; closing a group closes the kept copies.
- Verify: both.

### Trip links

**11. Tables and making a link**
- Files: `main.py` (`SharedTripLink`, `SharedTripLinkOpener`, `POST /api/connect/trip-links`), `test_trip_links.py` (new, added to `ci-backend.yml`)
- Change: the building of the copy moves out of `connect_trip_share` into a helper that both use, so the hidden stay, title and word checks are the same code. The token is `secrets.token_urlsafe(16)`. It expires after 30 days. Counted with the 20 an hour and 60 a day. The same `client_id` again gives the same link.
- Verify: the stay is not in the copy; the 21st share in an hour is refused, chats and links together; retry safe.

**12. List and stop links**
- Files: `main.py` (`GET /api/connect/trip-links`, `DELETE /api/connect/trip-links/{token}`), `test_trip_links.py`
- Change: only the caller's own working links: title, made, ends. Stopping needs the session only, like stopping a share in a chat.
- Verify: somebody else's link is 404 and stays working.

**13. Opening a link**
- Files: `main.py` (`POST /api/connect/trip-links/{token}/open`, `_trip_can_be_read`), `test_trip_links.py`
- Change: answers `open` with the trip's ref, `ask` or `waiting` with the sharer's first name and photo, or 404. The existing trip route then serves the trip to somebody who opened a working link **and** is connected and not blocked, asked again at every read.
- Verify: a table of who against what: connected, not connected, asked, blocked each way, stopped, expired, made up, sharer deleted or suspended, own link, under 18. All refusals are byte for byte the same.

**14. Asking to connect through a link**
- Files: `main.py` (`POST /api/connect/trip-links/{token}/ask`, `_waiting_likes`, `_connect_notify_request`, `_create_match`), `test_trip_links.py`, `test_connect_request_notice.py`
- Change: an ordinary Connect request with a limit of its own (10 a day), which `/swipe` cannot use. It reaches a sharer who is hidden from Discover, for a working link only. If the sharer passed on this person before making the link, that pass no longer counts. "Liked you" rows gain `"wants_trip": true`. The asker's "New connection" bell row and push carry the trip's ref. If the sharer had liked them already, they are connected at once.
- Verify: each of these, plus: a pass made after the request stays final and is not told; a shadowbanned asker sees "waiting" and reaches nobody.

**15. Reporting a trip opened by link**
- As built: `POST /api/connect/trips/{ref}/report`, by the trip and not the link, because somebody who opens it from the "New connection" notice has no link at hand. It works for as long as the trip is kept, also after a stop or a block.
- Files: `main.py` (`POST /api/connect/trip-links/{token}/report`), `test_trip_links.py`, `test_admin_inbox.py`
- Change: into the Safety queue with the evidence `_trip_evidence` builds. Only for somebody who can open the trip.
- Verify: the report shows in the Inbox with its title and stops, and never the stay.

**16. Clearing up**
- Files: `main.py` (`_sent_nowhere`, `_unshared_trips`, `_erase_unshared_trip`, `_erase_trips_of`, `purge_personal_data`), `test_trip_links.py`, `test_groups_deletion.py`
- Change: a trip with a working link is not "sent nowhere". Links stopped or expired 30 days ago go, with who opened them. Erasing an account erases its links and its traces in other people's.
- Verify: the sweep on day 29 and day 31, on SQLite and Postgres; the test that every table with a user in it is purged.

**17. The public page**
- Files: `share_page.py`, `main.py` (`/t/{token}`), `test_share_page.py`, `test_trip_links.py`
- Change: one fixed page, status 200, for any token of the right shape, with no database look-up; "Installed GoYo? Come back and tap the link again."; the iPhone link file gains `/t/*`.
- Verify: a real, a stopped and a made-up token give the same bytes apart from the link itself; no query is run; `/p/` pages are unchanged.

**18. Website**
- Files: `GoYo website/frontend/worker/index.js`, `wrangler.jsonc`, `worker/index.test.js`, `src/lib/legalContent.js` and its test
- Change: pass `/t/<token>` through as `/p/` is; the approved privacy wording and the new date.
- Verify: lint, tests, build.

**19. Part 1 as a whole**
- Full server suite on SQLite and Postgres, website checks, code review at high, all important findings fixed. `CODEBASE_MAP.md` brought up to date.

## Part 2 — app

### Mute

**20. Quiet one-to-one chats and their switch**
- Files: `lib/services/connect_service.dart` (`isUnread`), `lib/connect_page.dart` (chat ⋯ menu, `_matchTile`), new `lib/widgets/mute_actions.dart` shared with `group_details_page.dart`; tests `connect_service_events_test.dart`, new `connect_mute_test.dart`
- Change: a quiet `message` is not counted. ⋯ gains "Mute notifications" with the three choices, or "Unmute". The row shows the mute mark and the grey count groups have.
- Verify: the choice sent for each, back to the old state with a message when it fails, large text.

### Kept chats

**21. Models and calls**
- Files: `lib/groups/group_models.dart`, `group_api.dart`, `test/fake_group_server.dart`, `group_models_test.dart`
- Change: `KeptGroup`, `changedAfter`, `deleteKept`. An answer without `kept` reads as none.

**22. The list**
- Files: `lib/groups/group_tiles.dart`, `lib/connect_page.dart`, `connect_groups_list_test.dart`
- Change: a kept chat has a muted row marked "You left" or "You were removed", in its place by date. Press and hold offers "Delete chat". The invitation card says that joining starts the chat afresh when a kept one exists.

**23. The read-only chat**
- Files: `lib/groups/group_chat_page.dart`, `group_details_page.dart`, `group_chat_page_test.dart`
- Change: no text bar; in its place "You left this group. You can read it up to then." and "Delete chat". The title does not open the details. The message menu has Copy, Report and, on their own trips, Stop sharing. No read marks are sent. If they are removed while it is open, it turns read-only where it is instead of closing. The leave and remove questions say what now happens.
- Verify: no call but reading, key, report, stop and delete is ever made, checked against the fake server's log.

### The + button

**24. Picking a saved trip**
- Files: new `lib/trips/saved_trip_picker.dart`, `lib/trips/share_trip_page.dart` (optional `only: TripChat`), new `test/saved_trip_picker_test.dart`, `share_trip_page_test.dart`
- Change: a popover of saved trips, newest first, scrolling when long, with "Plan a trip" when there are none. The share page given one chat shows "Sharing with <name>" and no list. The page of a saved trip that can't be read says so.

**25. The + in both text bars**
- Files: `lib/connect_page.dart`, `lib/groups/group_chat_page.dart`, their tests
- Change: a + left of the text field, 44 px. Hidden while editing, recording, locked or kept. After sending, the chat is at its newest message with the card.
- Verify: at 320 px and at the largest text size nothing overflows and the field stays usable.

### Trip links

**26. Making and managing links**
- Files: new `lib/trips/trip_link_api.dart`, `lib/trips/share_trip_page.dart`, new `lib/trips/trip_links_section.dart`, tests
- Change: "Share outside GoYo" makes the link and opens the phone's share menu. Below it, "Working links" with end date and "Stop link".
- Note: saved trips exist only on the phone, so the server cannot tell which one a link came from. The section therefore lists **all** your working links, by title, not only this trip's.

**27. Opening a link**
- Files: `lib/services/share_links.dart`, `lib/services/app_routing.dart`, `lib/main.dart`, `AndroidManifest.xml`, `share_links_test.dart`
- Change: `/t/<token>` beside `/p/<token>`. The link waits, for a day, through sign-in and making a Connect card. Signing out drops it.

**28. The page behind a link**
- Files: new `lib/trips/trip_link_page.dart`, `lib/trips/shared_trip_page.dart` (no "Discuss" without a chat, "Report" in its menu), tests
- Change: opens the trip, or shows the sharer with "Ask to connect", then "Waiting for <name> to accept", or "This link doesn't work any more". It looks again when the app comes back and on a new connection.

**29. The sharer's side and the notice**
- Files: `lib/connect_page.dart` ("Liked you": "Wants to open your trip"), `lib/services/push_service.dart`, `app_routing.dart`, `lib/home_page.dart`, tests
- Change: the "New connection" notice that carries a trip opens it; any other opens the chat as today.

**30. Privacy text in the app**
- Files: `lib/legal_pages.dart`, `test/legal_social_test.dart`
- Change: the approved wording, word for word the website's.

**31. Part 2 as a whole**
- Full app suite, analyze, code review at high, all important findings fixed. A check with three made-up accounts on the emulator, on the three sizes used before, light and dark. `CODEBASE_MAP.md`, `review.md` and memory brought up to date.

**32. On the OnePlus**
- The test app ("GoYo TEST") with a local server and made-up accounts, as last time, for the owner to try. The link is handed to the test app directly, because goyonders.com does not serve `/t/` until this is deployed.

## What will not be proved before release

- A real push arriving, or being held back, on a phone.
- A link opening the app by itself from WhatsApp, and WhatsApp's own preview: both need the live website.
- Anything on an iPhone.
