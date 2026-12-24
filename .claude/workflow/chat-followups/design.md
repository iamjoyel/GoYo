# Chat follow-ups — design

Status: approved by the owner on 2026-12-24, with A, B and C as recommended. Branch `feat/chat-followups`, from main 7f698d0.

## Problem

The owner tried group chat and trip sharing on a phone (2026-12-24). It works, and they want four changes before a release:

> when user leave a group the group with message till he leave stay there no new messages receive and cant engage
> check the mute notification option and make it work proper
> In chat page text bar add a + icon to select saved trip from the chat
> also this ititnerary can share to other app like whatsapp it can only open by installing the app and accept friend request

## Choices for the owner

| # | Question | Recommended | Instead |
|---|---|---|---|
| A | Somebody an admin **removes**: do they keep the old messages too? | Yes, exactly like leaving. They had already read them. | The chat disappears for them, as today. |
| B | What does somebody see who opens a trip link and is **not connected** to the sharer? | The sharer's first name and photo, with "Ask to connect". Nothing about the trip. | "Someone shared a trip", with no name. They would be asking blind. |
| C | How long does a link work? | 30 days, or until the sharer stops it. | Until the sharer stops it. |

B also applies to anybody a link is forwarded to. They learn who shared it, and nothing else, unless the sharer accepts them.

## 1. Leaving a group

**Now:** the group disappears from the list and every route answers "not found".

**New:** the chat stays in the list, marked "You left", and opens read-only. It ends at the line "You left".

- **The cut-off is kept by the server.** Leaving stores the last message and the last key version the person may have. Every read stops there.
- **Nothing later reaches them:** no fetch, live event, push, bell notice or unread count. No key made after they left.
- **They cannot** send, like, reply, edit, delete, share a trip, open the group details, or see who is in it now.
- **They can** scroll, copy text, report a message, stop sharing their own trips there, and delete the chat from their list.
- **Later changes by others:**
  - The name is the one it had when they left. The photo is replaced by the plain group picture, since a new photo would be news from the group.
  - A message deleted later shows as deleted. One edited later says "Edited after you left" and not its new words. Likes are not shown.
  - Trips other people shared can no longer be opened. That is today's rule for leavers, and stays.
- **Invited back:** the old chat stays while the invitation waits, and if they decline. If they accept, the chat starts again from that moment, as today, and the old part goes. The invitation says so.
- **Last person leaves:** the group ends. Whoever kept a chat can read it for 30 days, then the group is erased. Today it is erased at once.
- **Group closed** by an admin or by GoYo: it disappears for everybody, kept chats too, and is erased 30 days later, as today.
- **Account erased:** their own kept chats go. Somebody else's erased account leaves "Message deleted" in everybody's copy, as today.
- **People who left before this release** have no cut-off stored, so they get nothing back.

Rejected: keeping a copy on the phone only. It would be lost on a new phone, and a deleted message would live on in it.

## 2. Mute

**What I found** (first two measured on a throwaway database):

1. **A muted group still raises the bell.** The server sends no push, but writes an unseen "New group message" notice, so the red count on Home goes up.
2. **So does a muted one-to-one chat.** Its live event does not say that it is muted either, so it raises the Chats count too.
3. **One-to-one chats have no mute switch.** The server has had one for a while; no screen in the app uses it.

What already works: a group's switch is stored on the server, so it survives a restart and a new phone, a timed mute ends by itself, and the server leaves muted people out of the push.

**New:**
- While a chat or group is muted, its messages raise no push, no bell notice and no Chats count. The chat still moves up the list, with a mute icon and a grey count.
- Muting also clears that chat's waiting bell notices. Unmuting brings none back.
- One-to-one chats get "Mute notifications" in the ⋯ menu, with the same three choices as groups: 8 hours, a week, until turned back on.
- Connection requests and group invitations are not affected.

**What can be proved here:** that the server picks the right people for a push, with a fake sender in tests, and everything on screen. A real push cannot be seen in the test app. It needs a build signed for the real app, so it stays on the checklist for the release build.

## 3. The + in the text bar

- A + left of the text field, in one-to-one chats and groups. It opens a popover listing the saved trips: name, dates, days.
- Choosing one opens the existing share page with this chat already chosen and no other chats to pick. Title, preview and "Include where we're staying" (off) are unchanged, and so are the server's checks and limits (20 an hour, 60 a day).
- After sending, they are back in the chat with the card in it.
- With no saved trips, the popover says so and offers "Plan a trip".
- No + while a message is being edited or a voice note recorded, or in a chat that was left.

## 4. Sharing a trip outside GoYo

**Sharing.** The share page gets "Share outside GoYo". It makes the same filtered copy of the trip, then opens the phone's share menu with: "I planned a trip on GoYo. Open it here: goyonders.com/t/…". The text names neither the trip nor the place.

**The web page is the same for every link**, real, expired or made up: "Someone shared a trip with you on GoYo", an Open button and the store buttons. No title, place, date, picture or name, there or in the WhatsApp preview. The server does not even look the link up, so the page cannot leak whether it is real.

**Opening it in the app:**

| Who | What happens |
|---|---|
| Not signed in, or no Connect card | They do that first; the app remembers the link for a day |
| Already connected to the sharer | The trip opens, with Save |
| Not connected | "Ada shared a trip with you", Ada's first name and photo, **Ask to connect** |
| Asked, not answered yet | "Waiting for Ada to accept" |
| Blocked either way, stopped, expired, or made up | One same answer: "This link doesn't work any more" |
| Under 18 | Connect's usual refusal |

- **Who asks whom:** the person opening the link asks; the sharer accepts under "Liked you" in Chats, where the row says "Wants to open your trip". This is Connect's existing request, not a second kind.
- **After acceptance:** the "New connection" notice opens the trip when tapped. Opening the link again works too. Nothing is written in the chat in either person's name.
- **If the sharer passes,** the opener is not told. They keep seeing "Waiting".
- **Hidden from Discover:** making a link counts as agreeing to be asked, through that link only.
- **Stopping:** the share page lists the trip's working links with their end date and "Stop link". Stopping or expiring closes the trip for everybody who came by it. Copies already saved stay, as with sharing in a chat.
- **Disconnecting by a block** closes it at once.
- **Before installing:** neither store hands a link on to a newly installed app, so the page says "Installed GoYo? Come back and tap the link again."
- **Limits:** making links counts toward the 20 trips an hour. Requests through links have their own daily limit (10).
- **Reporting:** a trip opened by link can be reported, like one in a chat.

Rejected:
- **Connecting people automatically when they open a link.** A forwarded link would connect strangers.
- **A page showing the trip's name and picture,** as Share Place does. A place is public; a trip says where somebody will be, and when.

## Scope

In: the four changes, their tests, the privacy wording below, `CODEBASE_MAP.md`.
Out: a disconnect button, carrying a link through a store install, muting Nearby chats (it has its own), the nav bar, any release build.

## Touched surfaces

- **Backend:** `main.py`, `share_page.py` (the /t/ page, and /t/* in the iPhone link file), `social/groups.py`, `social/shared_trip.py`, and tests.
- **App:** `groups/`, `trips/`, `connect_page.dart`, `services/connect_service.dart`, `services/share_links.dart`, `main.dart`, `home_page.dart`, `legal_pages.dart`, `AndroidManifest.xml`. Popovers only, `soft.dart` components, the apple-design skill for each screen.
- **Website:** `worker/index.js` and `wrangler.jsonc` pass /t/* through, as they do /p/*; the legal text.
- **Admin:** nothing new; link reports land in the existing Safety queue.

## Data & API changes

Only new tables and nullable columns, with no backfill.

- `connect_group_members`: `last_message_id`, `last_key_version`, `left_name`. They are cleared by coming back or deleting the chat.
- `connect_groups`: `emptied_at`, for the 30 days after the last person leaves.
- `shared_trip_links`: trip, a random 128-bit token, created, expires, stopped.
- `shared_trip_link_openers`: link, account, when they asked. It lets the notice open the right trip, and goes with the link or the account.
- `GET /api/connect/groups` gains a separate `kept` list; matches gain `muted`. No published app version reads groups.
- New routes: delete a kept chat; make, list, stop, open and ask through a trip link; the public page `/t/{token}`.

## Privacy wording (needs approval with this design)

App and website, under groups and shared trips:

> If you leave a group, or are removed from it, you keep a read-only copy of the chat up to that moment until you delete it. Others who leave keep theirs. When the last person leaves, the group and its messages are erased 30 days later.

> You can also make a link to a trip and send it outside GoYo. The link and its page show nothing about the trip. A GoYo member who opens it sees your first name and photo and can ask to connect; the trip opens only for people you are connected with. A link works for 30 days or until you stop it.

If the owner picks the other answer to A, B or C, the matching sentence changes.

## Risks & unknowns

- **Kept chats touch every group read.** The rule for what a person may read stays in one place, and each route is tested as someone who left.
- **Old installed versions** (1.0.5+57) don't know /t/ links: the browser shows the page, and its button leads to the store to update.
- **Links that open the app by themselves** can only be proved once goyonders.com serves /t/. Before that I can send the link to the test app directly.
- **iPhone:** untested here, and links need Associated Domains switched on in the Apple account first, as for Share Place.
- **Order of release:** server, then website, then the app version.

## Delivery

Two pull requests: the server and website part, then the app part. When both are built, the test app goes on the OnePlus as before, with the made-up accounts, for the owner to try.
