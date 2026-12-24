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
