# Offline Nearby: new UI and acceptance-first rules — design

Requested 2026-10-23, after Secure Nearby PR 1 (iamjoyel/GoYo#34). The owner chose to have **the new UI
and the rules now, on today's Bluetooth link**. PR 2's stronger crypto (libsodium, Noise, signed
messages, wire v2) slots in underneath later without UI changes. Broadcast reaches **accepted
connections only**.

## Problem

Today, anyone in range can message anyone, and the message lands straight in a chat. Broadcast floods
open text to every phone within five hops. The nickname is advertised in clear to every scanner, and on
Android the plugin renames the phone itself to it, a rename that survives uninstall. There is no
acceptance step, no discovery mode, no mute or hide. The page is a long single column that still
carries the old Broadcast page and a nickname field at the top.

## Approach

### Rules on today's link

A new pure module, `services/nearby_rules.dart`, holds the policy. A persisted store,
`services/nearby_contacts.dart`, holds connections, requests, declines, hides, mutes and the mode.
`mesh_service.dart` asks the rules at every inbound and outbound point.

| Mode | What the radio does | Who sees you | Who can message you |
|---|---|---|---|
| **Invisible** (default) | Scans passively only: no advertising, no links, no handshakes | No one, connections included | No one; your messages wait |
| **Trusted** | Advertises and links; your handshake carries **no nickname** | Only your connections recognise you; strangers see an unnamed phone they do not list | Connections only. Stranger requests are dropped silently |
| **Discoverable** | Trusted, plus your nickname in the handshake | Anyone nearby sees your nickname | Connections. Strangers can only send a request (≤140 characters) |

- **Discoverable timeout:** Discoverable switches back to Trusted after 60 minutes, and a cold start never
  restores it.
- **Bluetooth switch:** the toggle starts and stops the whole feature, as it does today.

**Acceptance-first:**
- Messages go to connections only.
- Anything from a stranger becomes a **Message Request**: their first plain message from an old build,
  or a new request packet.
- Accept adds them as a connection and sends an accept signal. Their intro becomes the first message.
- Decline is silent, and that person cannot send another request for 30 days.
- Requests expire after 72 hours. Declined and expired requests never reopen by themselves.

**Limits:**
- Received: at most 20 pending, at most 5 new in any 10 minutes, one per person.
- Sent: at most one request per person per 24 hours, and at most 10 an hour.

**On the wire:**
- New packet type 5 carries requests and accepts. It is sealed with the link key that already exists.
  Phones on +44/+45 ignore unknown packet types, so nothing breaks for them.
- What older phones still can do: their messages arrive as requests, and once accepted the
  conversation works.
- What they cannot do: receive a request from a new phone. They need the update.

**Identity:**
- A person is still their node id: the hash of the X25519 key, with the link key derived by
  static-static DH.
- A stranger who reuses someone's nickname therefore cannot pass as that connection: they would need
  the private key.
- PR 2 replaces this with signed, Noise-authenticated identities.

### Radio and privacy fixes that come with it

- **Adverts carry no name.** This fixes the Android rename, and the scan list no longer requires a name.
- **A blocked person's handshake is never answered**, so they learn nothing about you.
- **Broadcast is removed:** no originating, showing or relaying of type-2 floods. "Broadcast to
  connections" sends one ordinary encrypted message to each connection in direct range.
- **Unchanged until PR 2:** routed delivery to connections (type 3/4).

### UI

The UI follows `anthropic-skills:apple-design` and is built from `soft.dart` on `GoYo.ground`, with
`action_popover.dart` menus. There is no bottom navigation (it is a pushed route).

**Main page, compact sections in order:**
1. **Header:** back, the title "Offline Nearby", and an **(i)** button. The (i) holds every warning and
   tip in one popover.
2. **Bluetooth card:** icon tile, live status line, switch, battery-saver pill.
3. **Discovery:** a three-way `SoftSegmented` (Invisible · Discoverable · Trusted), with one line saying
   what the chosen mode does. Discoverable shows the minutes left.
4. **"Broadcast to connections"** button. A form sheet holds the text. It is disabled, with a reason,
   when no connection is in range.
5. **Message Requests** (with count): name, intro (plain text, safety chip), time, **Accept** /
   **Decline**, and a `⋯` menu.
6. **Nearby users:** initial avatar, name, status ("Connection · Very close" / "Nearby"), **Profile**,
   **Chat** (or **Request** / **Requested**), and a `⋯` menu (Block, Report, Mute, Hide). Hidden people
   are not listed.
7. **Chats:** conversations with connections.
8. **Privacy & Safety:** your nearby name, Blocked (n), Hidden (n), Muted (n), pending reports, and
   "How Nearby keeps you safe".

**Elsewhere:**
- **Profile popover:** name, connection status, proximity, a short fingerprint to compare in person,
  and the actions.
- **Chat page (restyled):**
  - The header shows status: "Connection · encrypted", "Request sent", "Waiting".
  - The composer is locked until accepted, with an inline Accept/Decline for an incoming request.
  - Messages are plain text with warning chips for links, money and code requests.
  - The same `⋯` menu as the list.
- **Copy rules:** never claims "fully secure". Says that blocks and deletes act on this phone. Says that
  proximity is not identity.

Rejected:
- **Radio fully off in Invisible.** It would be the same as the switch. Passive scanning keeps a count
  ("phones nearby") without revealing anyone.
- **Hiding Trusted users with a pre-handshake probe.** That is PR 2's job. Here, strangers learn only an
  unnamed node id.

## Scope

**In:**
- the rules module, the contacts store and the mode controller;
- the type-5 control packets and the mesh service gates;
- the advert-name fix;
- removing broadcast floods;
- the new page, the new chat page, the profile popover, the menus, and the broadcast-to-connections
  sheet;
- tests.

**Out:**
- PR 2's crypto: libsodium, Noise, signatures, the encrypted store, the safe report queue, removing
  routed relay;
- PR 3's Connect merge and the "Send nearby" button in Connect chat;
- background operation.

## Touched surfaces

flutter_app only:
- **New:** `lib/services/nearby_rules.dart`, `nearby_contacts.dart`, `nearby_safety.dart`,
  `lib/widgets/nearby_widgets.dart` (rows, menus, profile card, broadcast sheet).
- **Rewritten:** `lib/nearby_mesh_page.dart`, `nearby_chat_page.dart`.
- **Changed:** `services/mesh_service.dart` (gates, type 5, modes, no advert name, no broadcast),
  `widgets/mesh_moderation_sheet.dart` (copy).
- **Deleted:** `lib/nearby_broadcast_page.dart`.
- **Tests:** `test/support/mesh_fakes.dart`, new tests.

## Data & API changes

- **No backend change** and no database migration.
- **New SharedPreferences keys:** `nearby_mode`, `nearby_contacts_v1` (JSON: connections, requests in
  and out, declines, hidden, muted).
- **Wire:** packet type 5, sealed JSON `{k: "req" | "acc", id, text?}`.

## Risks & unknowns

- **Interop with older builds:** phones on +44/+45 see new phones only after the new phone links to
  them (new adverts carry no name, and old builds filter unnamed results). Requests to them cannot
  complete. Both are stated in the (i) popover.
- **Limited identification:** with name-less adverts, at most 4 auto-links identify people, so in a
  crowd some phones stay unidentified. This is listed as a known limit.
- **Real radios:** only two real phones can prove them. The harness proves the rules over fake links.
