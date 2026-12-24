# Trip sharing and group chat — design

Status: approved by the owner 2026-12-23. Written the same day against `main` at 5892271. No code has been written.

## Problem

A traveller can build a trip and can chat with one connected friend, but the two never meet. They cannot send a trip to anyone, and they cannot plan with more than one person. The owner asked for trip sharing from the Trip Planner to friends and groups, and for group chat with invitations, admins and member management.

## What exists today (from the code)

- **One-to-one chat is already live.** New messages arrive over a WebSocket (`_connect_ws`, `backend/main.py`), with a bell notice and a phone push. Edits, deletes and likes do not arrive live; the other phone sees them on its next refresh.
- **Chat encryption is recoverable by the server.** Messages are sealed on the phone, but GoYo's server holds the keys (wrapped with a server secret). It is not end-to-end; the Privacy Policy already says GoYo holds each conversation's key (`legal_pages.dart:292`). The next line (293) says GoYo "cannot play back" voice notes, which does not fit with holding that key, so the legal text change should correct it.
- **"Connected friend" means a `connect_matches` row.** There is no "disconnect"; a block closes the chat and is reversible.
- **A like tells nobody.** Only an intro message or a mutual match sends a notice today, so there is no friend-request notification to duplicate.
- **A trip's server row is not permanent.** History keeps the last 10 builds and drops the oldest by itself. The Save button writes to the phone only. A link to the original would break without anyone deleting it.
- **The saved request behind a trip is private.** It can hold the stay address, travel needs and diet.

## Approach

### 1. A shared trip is a snapshot

Sharing copies the trip as it is at that moment into a new table. The card and the full trip are read from that copy.

| Event | What recipients see |
|---|---|
| Sender edits or rebuilds the trip | The shared copy does not change. The sender can share again. |
| Sender deletes it from History, or it rolls off | Nothing changes. |
| Sender taps **Stop sharing** on the card, or deletes the message | The card stays as "No longer shared"; the trip cannot be opened. |
| Sender blocks the friend, or is blocked | The chat closes, and the trip with it. |
| Sender's account is deleted | Not available during the 30 days, back if restored, erased after. |
| Recipient taps **Save** | A copy on their phone, exactly like the Save button today. It is theirs: Stop sharing does not remove it, and the sender is told so. |

Rejected: a **live link**, because the source row disappears by itself, device-only and unsynced trips have no row, and a later edit could leak something the sender never chose to send. Rejected: **sending the trip inside the message**, because it could not be revoked.

**What is never sent:** travel needs, diet, party, budget, interests, avoided places, completed days, planner warnings, reasons and meal notes. The server builds the copy from a list of allowed fields, so a new field is private until someone adds it.

**The stay is hidden unless the sender turns it on.** When hidden, its name and coordinates go, and so do the distance and time of the travel legs that touch it, since those help locate it. The clock times of every day go too, and visits and meals are given to the nearest quarter of an hour: a review showed that the exact hours of a few days place the stay to within 40 metres. The order, the visit lengths and the journeys between the spots stay. The area is passed on for planning again only when it is a mapped region at least 2 km across, because an area search can also be for the hotel itself.

A walking trip for somebody who cannot walk far has transit legs that no other walking trip has. It is shared as a transit trip, so that the need is not given away.

Spot photos and links are looked up when the trip is opened, not stored, so a spot that was removed or is still private to its submitter never leaks a photo. The cover is the first approved spot's photo, with category art when there is none.

### 2. Groups

**Roles.** The creator is the first admin. Admins are equal, and the creator has no extra power afterwards.

| Action | Member | Admin |
|---|---|---|
| Read, send, reply, like, share a trip, mute, leave, report | yes | yes |
| Edit or delete own message (10 minutes, as today) | yes | yes |
| Delete another member's message | no | yes |
| Invite, cancel an invitation | no | yes |
| Remove a member, make or unmake an admin | no | yes |
| Change name or photo, close the group | no | yes |

**Invitations.** `invited → active | declined | cancelled`, then `active → left | removed`.

- An admin can invite only their own connected friends, and never across a block.
- An invitation shows the group's name, photo, who invited you, and how many people are in it. It shows no messages and no member list.
- If somebody you blocked is in the group, the invitation says so without saying who.
- Declining is silent: the inviter sees only that the person is not in the group. They can be invited again after 7 days; a second decline is final for that group.
- Someone who left can be invited again. Someone removed can be invited only by an admin.
- Repeated cancel-and-invite sends at most one notice per group per day.

**Limits.** 50 people including open invitations, 10 new groups and 50 invitations per account per day, 30 messages per person per minute.

**Last admin.** A sole admin who leaves picks a successor. If none is given (or their account is deleted), the longest-standing active member becomes admin. When the last person leaves, the group, its messages and its photo are erased. A closed group is erased the same way 30 days after it was closed.

**What a new member can read.** Only messages from the moment they join. Someone who comes back starts again from their new joining point.

**Keys.** Each group has one key per *version*, held by the server under its own purpose (`goyo:group:<id>:<version>`), so it can never collide with a one-to-one chat key. A phone gets a key only while its account is an active member, and only for versions used since it joined. Leaving, removal or account deletion starts a new version for the next message. This matches today's one-to-one promise and no more; the app's wording must not call it end-to-end.

Rejected: wrapping the key separately for each member, as one-to-one chat does. The server can open both, so it adds joining failures without adding protection.

**Blocks inside a shared group.** Blocking someone does not remove either person. The blocker sees "Message from someone you blocked" in place of that person's messages and trips. Nothing changes for the blocked person, so the group never reveals a block. New invitations across a block are refused, and blocking somebody takes back the open ones you sent them.

**Messages in this release:** text, replies, likes, edit, delete, trip cards and system lines ("Asha joined"). They load in pages. **Voice notes in groups are left out** and can follow; one-to-one voice notes are untouched.

### 3. Notifications

Pushes keep the house rule: they say that something happened, never who or what.

| Event | Push wording | Opens |
|---|---|---|
| Someone likes you (friend request) | "New connection request" | Chats, at "Liked you" |
| Friend request accepted | today's "New connection", unchanged | the chat |
| Group invitation | "Group invitation" | Chats, at the invitation |
| Trip shared with you one-to-one | "Someone shared a trip with you" | the chat |
| Group message or trip | "New group message" | the group |

- **Friend requests:** at most one open notice at a time and one push every 6 hours. It follows the same rules as "Liked you" (no notice for blocked, hidden or shadowbanned people), and a like that completes a match sends only the match notice.
- **Declines are not notified.** Muted groups send no push. Group messages keep one unseen bell row per group.

### 4. Older installed versions

- **Trip in a one-to-one chat:** shown as an ordinary message: "Shared a trip: Edinburgh, 3 days. Update GoYo to open it."
- **Pushes:** carry a `type` old builds already know (`message` or `intro`), so a tap opens the chat or the Chats list. A separate `kind` tells new builds more.
- **Bell:** follows the support-notice pattern: row type `admin` plus a `kind`. Old builds show the title and "Update GoYo to see it".
- **Live events:** use new names, which old builds ignore. Reusing `message` would inflate their unread badge.
- **Groups:** invisible to old builds; no existing response changes shape except added keys.

### 5. Safety and privacy

- Connect's 18+ rule, traveller card, restrictions and bans apply to every group and sharing route. An account found to be under 18 later keeps its place in its groups, but is not shown, counted or told of anything.
- Group names that read as GoYo's own team ("GoYo Support") are refused, as they are for people.
- Group names, trip titles and messages go through the existing banned-word check; group photos through the existing photo check.
- Members see each other's first name, photo and handle. Full profiles still need a match. No response carries an email address.
- A message, a group (name or photo) or a trip can be reported. The server reads the reported message itself, so the evidence cannot be altered by the reporter. Reports land in the existing Safety queue.
- Moderators can reset a group's name or photo, or close it. They see only what was reported.
- Someone outside a group, or who was never sent a trip, gets the same "not found" as for one that does not exist.
- **Shared trips are not sealed like messages.** They are stored readable, as saved trips are today. The Privacy Policy and Terms (app and website copies) need a short addition about groups and shared trips; the owner approves the wording.

### 6. Account deletion

- **During the 30 days:** the person drops out of member lists and gets nothing; their trips cannot be opened. A sole admin's group gets a new admin at once. Restoring brings the membership back.
- **After erasure:** memberships, likes, shares and trip copies are deleted, their group messages become "Message deleted" with no sender, and a group photo they uploaded is deleted. Other people's messages stay.
- **5-year deletion records:** nothing from the new tables is added to them.

## Scope

In: everything above, plus live edits, deletes and likes in one-to-one chat, since the owner asked for real-time individual messaging.

Out: voice notes and photos in groups, joint editing of one trip, invitation links, "seen by" receipts, a disconnect button, sharing outside GoYo, sharing from a guest account (guests are asked to sign in), and building or releasing an app version.

## Touched surfaces

- **Backend:** `main.py` (tables, routes, purge, reports), `key_service.py`, `push_service.py`, and a new pure package `social/` for the invitation and permission rules and the trip copy. It needs its own `COPY` line in the Dockerfile, and new tests in `ci-backend.yml`.
- **App:** new `lib/groups/` and `lib/trips/` files; small edits to `connect_page.dart` (group rows, invitations, Create group), `connect_crypto.dart`, `connect_service.dart`, `push_service.dart`, `app_routing.dart`, `main.dart`, `home_page.dart`, `saved_page.dart` (Share in the trip header), `message_bubble.dart`. The nav bar is not touched.
- **Admin panel:** `Safety.tsx`, group context and the three group actions.
- **Website and app legal text:** the short addition above.

### Screens

- **Share trip:** a full page from a new Share button beside Save, Edit and Full: card preview, "Include where we're staying" (off), friends and groups to pick (up to 10), Send.
- **Trip card in chat:** cover, title, destination, dates, number of days, **View itinerary**. Its own actions: Save, Reply, Stop sharing (sender).
- **Shared trip:** read-only, day by day, with the map, **Save** and **Discuss** (back to the chat with the card quoted).
- **Chats:** a Create group action, invitations above the list, and groups beside one-to-one chats.
- **Create group, group chat, group details:** built from the existing `soft.dart` components, with popovers for action lists.

## Data & API changes

New tables only, owned by `users.id`, plus nullable columns. No backfill and no changed column types.

| Table | Holds |
|---|---|
| `connect_groups` | opaque `ref`, name, photo, who set each, key version, created, closed |
| `connect_group_members` | group, user, role, status, inviter, dates, declines, first readable message, last read, muted until; one row per person per group |
| `connect_group_keys` | group, version, wrapped key |
| `connect_group_messages` | group, sender (or, for a system line, the account it is about, so an erased name is not left behind), kind, sealed text, key version, reply, trip, client id (a retry never posts twice), edited, deleted |
| `connect_group_message_likes` | message, user |
| `connect_group_actions` | account, "create" or "invite", when; the daily limits count these, because a group erased by its last member takes its own rows with it (added while building) |
| `shared_trips` | opaque `ref`, owner, title, destination, dates, days, cover place, the filtered trip copy |
| `shared_trip_targets` | trip, the chat or group, the message, revoked date |

New nullable columns: `connect_messages.shared_trip_id`, `safety_reports.group_id`.

Routes take the account from the session token only:

- `/api/connect/groups`: create, list, details, edit, close, key, members (invite, cancel, role, remove), accept, decline, leave, mute, report
- `/api/connect/groups/{ref}/messages`: page, send, edit, delete, like, read
- `/api/connect/trips`: share to several chats at once (safe to retry), open, stop sharing
- `/api/admin/safety/...`: reset name, reset photo, close group

Two simultaneous actions on one group (two people accepting the last place, the last two admins leaving) are settled under a lock on the group row, tested on Postgres.

## Delivery: five PRs

1. Backend: groups, keys, invitations, messages, reports, deletion
2. Backend: trip sharing, friend-request notice, live edits in one-to-one chat
3. Admin panel: group reports and actions
4. App: groups
5. App: trip sharing, legal text

Each works without the next one. The backend must be deployed before an app build that uses it. Friend-request notices would start reaching installed versions as soon as PR 2 is deployed.

## Risks & unknowns

- **iOS** cannot be tested here; it needs the owner's Codemagic build.
- **Real push delivery** cannot be tested with local accounts, which have no Firebase credential. Wording, recipients and tap routing are tested; delivery needs one check after deployment.
- **A group message fans out to up to 49 phones** on a single server process. The work happens after the reply is sent, and will be measured at 50 members.
- **A hidden stay is not a guarantee.** The first and last stops of each day can still suggest an area.
- **Rollback:** an older backend ignores the new tables, so groups disappear until it is redeployed; nothing is lost. An account erased during such a window would leave its rows in the new tables, so any rollback must be followed by a check.

## Decisions the owner is approving

Approving the design accepts these defaults; any can be changed first.

1. A shared trip is a snapshot with Stop sharing, not a live link.
2. The stay is hidden unless the sender includes it.
3. A like sends a nameless "New connection request" notice.
4. Up to 50 people; only admins invite; new members see messages from when they join.
5. Voice notes in groups wait for a later release.
