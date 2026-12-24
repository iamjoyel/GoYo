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

## Tried live, 2026-12-24

On an emulator with made-up accounts against a local server: leaving and being
removed, a message sent afterwards, deleting the kept chat, mute in a one-to-one
chat, the + in both kinds of chat, making and stopping a link, asking and being
accepted by link, a dead link, a link held while signed out. The new screens in
dark mode and at 720x1280, 1080x2400, 1344x2992 and 1200x1920.

| Severity | Found | Fixed | Open |
|---|---|---|---|
| Major | 1 | 1 | |

Fixed in 31b9d05: whoever asked to connect through a link saw nothing when they
were accepted, until they left the app and came back.

App suite after it: 2,629 passed, analyze clean.

Not tried: signing in by hand with a link waiting (the session was put in place
instead), a real push, the app opening from WhatsApp or WhatsApp's preview, an
iPhone.

## Added after the owner tried it, 2026-12-24

The owner asked for a small picture of the trip with an outside link, and for
sharing outside from a held trip message.

- The picture is drawn on the phone and sent as an image beside the words. The
  link's own page still shows nothing of the trip, so WhatsApp's preview of the
  bare link does not either.
- Android only. Some iPhone apps keep the picture and drop the words, and the
  link is in the words.
- From a held message only one's own trip can be sent outside, and never with
  the stay, even where the chat was shown it.

| Severity | Found | Fixed | Open |
|---|---|---|---|
| Major | 1 | 1 | |

The picture named the destination as the phone had it. The server leaves one out
that says where a hidden stay is; the answer to making a link now carries the
stored destination, and the picture uses that.

Checks at 9751756: app 2,640 passed, analyze clean; website 162 passed; server
4,638 passed. Tried on the emulator: the
share page, a held message in a chat of two (light and dark, twice, the same
link) and in a group. The share menu showed the picture and the link. Not tried:
what WhatsApp itself does with them.

The owner approved the privacy sentence about the picture on 2026-12-24.
