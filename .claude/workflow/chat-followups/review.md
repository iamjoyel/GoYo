# Four chat changes — code review

Server and app were each read by a separate reviewer and by me, against
`origin/main` 7f698d0. No critical finding in either.

## Server and website

| Severity | Found | Fixed | Open |
|---|---|---|---|
| Critical | 0 | | |
| Major | 4 | 4 | |

Fixed in 2f96464: two travellers who had asked each other by links were not
connected; a mute that said nothing of its length was refused for an old row in
capitals; a trip report did not count against somebody whose address is spelled
with capitals; two erasures at once could wait for each other.

## App

| Severity | Found | Fixed | Open |
|---|---|---|---|
| Critical | 0 | | |
| Major | 2 | 2 | |

Fixed in 5091bd8:

1. A muted one-to-one chat still put up "New message" over the rest of Connect.
2. A link opened on a session that had ended was lost: signing in opened nothing.

The smaller ones about chats that end, "Discuss" and the list of links are fixed
in the same commit.

### Known, and left as it is

- Somebody taps a link while signed out, on a phone whose last session ended by
  itself, and then signs in with another account: the phone is wiped for the new
  account, the link with it. They tap it again.
- After installing GoYo from the link's page they have to tap the link again.
