# Admin inbox: design (version 2)

Status: waiting for the owner's approval. Nothing is built.
Mock-up: `mockup.html` (sample data, working). Version 1 is `mockup-v1.html`;
the owner asked for a simpler design with professional features, 2026-12-24.

## Problem

One job is spread over five pages: Support, Moderation Centre, Safety, Photo
review and Moderation setup. A case's chat is drawn on two of them, a reported
photo is listed on two, and an appeal has no link to its case.

## Design

**One page, two parts: a list of what is waiting, and the item you picked.**

- The list opens on **To do**: every kind of work together, urgent first, then
  the longest wait. Tabs narrow it: Mine, Messages, Reports, Photos.
- The item shows its decision buttons at the top, the chat below, and the reply
  box at the bottom. Anything less often needed is behind Details or More.
- Only the buttons that apply are shown. Reports about people, appeals and held
  photos have no chat, so they have no reply box.
- Same dark theme and font. Colour is kept for three things: blue for what is
  selected and the main button, amber for a wait over a day, red for urgent and
  for actions that remove something.

## Professional features

| Feature | Server today |
|---|---|
| One to-do list, by urgency and waiting time | new read-only route |
| Moves to the next item when one is finished | nothing needed |
| Assign, and a Mine tab | exists |
| Private notes, written in the same box as replies | exists |
| Send and resolve in one click, with Reopen | exists |
| Attach pictures in every chat | exists, the panel never used it |
| Saved replies that fill in the traveller's name | new table |
| Search by name, case number or place | exists per kind, joined by the new route |
| Keyboard shortcuts | nothing needed |
| Full history: every step, who and when | exists |

Removing a photo asks to confirm. A warning, a restriction or an appeal decision
asks for the reason, because the person reads it. None of those offer an undo.

## Data and API

- `GET /api/admin/inbox`: a bounded list of open items across the kinds. Each
  kind is included only if the admin's role can open it today.
- Table `support_saved_replies`: title, text, order, active. Every role that can
  reply may use them. Super Admins edit them in Settings.
- No existing table changes.

## Scope

Three pull requests, each usable on its own:

1. **Inbox page:** list, item, decisions, assign, notes, shortcuts, redirects
   from the old addresses, Moderation setup moved into Settings.
2. **Chat tools:** saved replies, pictures in every chat, send and resolve.
3. **Look:** the same spacing and simpler tables on the other pages.

The old pages stay reachable until pull request 2 is live, then they go.

Out of scope: automatic replies, reply-time targets, email alerts, new roles,
Feedback, the phone app.

## Risks

- **Permissions:** each kind keeps its present gate, tested for every role.
- **Evidence:** listing or opening an item must not fetch a traveller's picture,
  because each view is recorded against the admin.
- **Wrong item:** after moving to the next item, a second quick click must not
  act on it. Decision buttons ignore clicks for a moment after a move.
- **Size:** Support and Moderation are 1,615 and 2,567 lines. Code moves first
  and changes second, so the present tests keep guarding it.
