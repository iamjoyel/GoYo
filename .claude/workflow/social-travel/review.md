# Social travel — code review

## PR 1 — Backend: groups

Every task was checked by a separate reviewer and read by me. Their findings
were fixed inside the task or in the commit after it. The whole branch then had
`/code-review` at level high, twice over, against `main` fd77a57.

| Severity | Found | Fixed | Open |
|---|---|---|---|
| Critical | 0 | | |
| Major | 3 | 3 | |

1. **Fixed (61632ad).** An account whose birth date is corrected to under 18 was
   refused by every group route, and still shown to the group and sent its
   messages. Groups now ask one question everywhere, `_takes_part()`.
2. **Fixed (61632ad).** Blocking somebody left the group invitations you had
   sent them open. Both routes that write a block now take them back.
3. **Fixed.** A closed group was out of everybody's reach, but its messages,
   keys and photo were kept for good. The owner chose to erase them: the daily
   sweep does so 30 days after it was closed (`erase_closed_groups`).

The review of account deletion (Task 18) found two more, fixed in 8a76d39: an
erasure asked about each group in turn while everybody's coins waited, and a
report filed at the same moment could outlive the account it was about.

### Known, and left as it is

- A refusal to invite somebody again within 7 days hints that they declined.
- A group can say it is full at 49 people shown, while a deleted account can
  still be restored.
- A reported group photo's file goes when the photo is replaced. The report then
  holds its address only.
- Reading a group does not clear its row in the bell.

### Checked at 61632ad

- The whole CI backend list with Postgres: 3,630 passed, none failed or skipped
  (2,980 before this work).
- A message to a group of 50 is answered in 35 ms (median of 25, worst 46),
  the same as in a group of 2. Measured on this computer with a local Postgres.
- Not checked: a real push reaching a phone, and anything in the app.

## PR 2 — Backend: trip sharing

Checked as PR 1 was: a separate reviewer for every task, my own reading, and
`/code-review` at level high, twice over, against PR 1's branch.

| Severity | Found | Fixed | Open |
|---|---|---|---|
| Critical | 0 | | |
| Major | 3 | 3 | |

1. **Fixed (3327ffc).** A report of a trip left out the themes of its days and
   the names of meals, breaks and free time, all of which the sender can write.
2. **Fixed (3327ffc).** One account could store 240 MB of trips a day. Now 60
   shares a day and 256 KB a copy: 15 MB.
3. **Fixed (3327ffc).** Two people connected through Nearby have no like from
   either, so a like between them sent a "New connection request".

The reviews of single tasks found these besides, all fixed:

- The exact hours of a few days placed a hidden stay to within 40 metres, and a
  spot named after the stay gave its position away.
- Somebody hidden from Connect could learn it from how long the answer to a like
  took. The notice also came after a match or a block that had settled the like.
- An erasure and somebody deleting a message could each wait for the other.
- A socket cancelled in the middle of its check stayed registered.
- A report in a one-to-one chat with no room for the trip left it out silently.

### Known, and left as it is

- With the stay hidden, a copy has no clock times, and lengths to a quarter hour.
- A trip stopped everywhere is kept 30 days for a report about it, then erased.
- A share sent again with the same `client_id` after that is sent once more to a
  one-to-one chat, and refused by a group.
- After a rollback to a release from before trips, a message deleted there leaves
  its copy, which nobody can open, until the sender's account or the chat goes.
- A trip stays open to a group that its sender has left. The app has to give them
  a place to stop it.
- An account stored with capitals gets no notice of a like, as "Liked you" does
  not open for it either.

### Checked at 3327ffc

- The whole CI backend list with Postgres: 4,329 passed, none failed or skipped
  (3,636 with PR 1 alone).
- Not checked: a real push reaching a phone, and anything in the app.

## PR 3 — Admin: reported groups

`/code-review` at high, 2026-12-23, on `feat/social-travel-2-trips-api...feat/social-travel-3-admin`
(756ac6a). The review found no important issues.

The reviews of the two tasks found these, all fixed in 664c8af and e263000:

- The audit row was written after the change, and a failure to write it was
  passed over. It is saved with the change now.
- A name or photo that was put right while the moderator was writing a reason
  would have been taken off unseen. The panel now says what it was showing.
- A read-only admin was shown the name and photo of a reported group.
- A reason could be made of characters nobody can see.
- A report that could not be loaded again took the open dialog, and the refusal
  in it, off the screen.
- Escape could close the report along with the dialog over it.
- A message the server could not open was said to be read by it.

### Known, and left as it is

- Admins who may view evidence see the group's current name and photo as soon as
  they open the report. What was reported stays behind the audited button.
- A name is reset to "Group", which the group's own admins may change again.
- Acting on the group leaves the report as it is, for the moderator to settle.
- Resetting a photo deletes its file, so the report can no longer show it. The
  dialog says so.

### Checked at 756ac6a

- The whole CI backend list with Postgres: 4,371 passed, none failed or skipped
  (4,329 with PR 2).
- Admin panel: lint clean, 523 passed (474 before), production build ok.
- By hand in a browser against a local server, at 89aa207: the report window, the
  evidence, all three actions, a read-only admin, and 375 px width.

## PR 4 — App: groups

`/code-review` at high, 2026-12-23, on `feat/social-travel-3-admin...feat/social-travel-4-groups-app`
(cfb5bb6). It found 15 bugs, none of them critical. All are fixed in 4011f03, each
with a test that failed before:

- Reading a chat again could drop a message, show it twice, or put back words that
  had been edited or deleted. Five findings, in both kinds of chat.
- A group opened from a notification with the app closed could stay locked, and
  Unlock did nothing.
- Older messages could not be reached when a live one came before the first page.
- Back during Leave left a dead chat open; Back during an invitation closed one
  page too many.
- The Chats list waited for every group's key, could be starved by a lively group,
  and read four lists again behind an open chat.
- What was changed after a create that got no clear answer was lost.
- An unsent message, an edit of a deleted message and a report from a closed
  group were not told of.

### Known, and left as it is

- Without the new server the Chats list says that groups could not be loaded, so
  the server has to be deployed first.
- A photo in the group's details and one in a report are the only pictures: groups
  take words only.

### Checked at 4011f03

- `flutter analyze`: no issues. `flutter test`: 2,510 passed, none failed (2,386 before any of this).
- Backend at cfb5bb6: 4,373 passed, none failed or skipped.
- Not checked: anything on a phone, which is Task 47.

## PR 5 — App: trip sharing

`/code-review` at high, 2026-12-24, on `feat/social-travel-4-groups-app...feat/social-travel-5-trips-app`
(7f5f2ed). Nothing critical. Three bugs, all fixed in 62edfcb, each with a test that failed before:

- A copy that came without its area cannot be planned again. A spot swiped away in
  one vanished from the screen and stayed in the trip.
- A copy that was changed and saved again lost its mark, so opening it later could
  plan it around the reader's own last hotel.
- A group's key that could not be fetched was told as "may have been sent already",
  and nothing on the page could be changed.

### Known, and left as it is

- With the stay hidden there are no clock times, and some copies cannot be planned
  again until an area and dates are chosen in Edit.
- Once somebody has left a group they cannot stop sharing a trip there from the app.
  Leaving says so first.
- Older apps show a line of text in place of the card.

### Checked at 62edfcb

- `flutter analyze`: no issues. `flutter test`: 2,554 passed, none failed (2,510 with PR 4).
- On an emulator against a local server with three made-up accounts, at 7f5f2ed:
  sharing to a friend and a group, the card, the whole trip, its map, saving, editing
  and planning a copy again, Discuss, Stop sharing, and people who may not open it;
  groups from making one to closing it; the notices for invitations and requests;
  a 360 x 640 screen.
- Not checked: iOS, a real push reaching a phone, any real phone.
