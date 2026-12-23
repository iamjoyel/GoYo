# Social travel — code review

## PR 1 — Backend: groups

Every task was checked by a separate reviewer and read by me. Their findings
were fixed inside the task or in the commit after it. The whole branch then had
`/code-review` at level high, twice over, against `main` fd77a57.

| Severity | Found | Fixed | Open |
|---|---|---|---|
| Critical | 0 | | |
| Major | 3 | 2 | 1, for the owner |

1. **Fixed (61632ad).** An account whose birth date is corrected to under 18 was
   refused by every group route, and still shown to the group and sent its
   messages. Groups now ask one question everywhere, `_takes_part()`.
2. **Fixed (61632ad).** Blocking somebody left the group invitations you had
   sent them open. Both routes that write a block now take them back.
3. **Open, the owner's to decide.** A closed group is out of everybody's reach,
   but its messages, keys and photo are kept for good. Recommended: erase it 30
   days after it was closed.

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
