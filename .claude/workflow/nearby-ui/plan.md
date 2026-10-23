# Offline Nearby: new UI and acceptance-first rules — plan

Branch `feat/nearby-ui` in `.worktrees/nearby-ui`, cut from `origin/main` at `18c8ca1`. The design is
in `design.md`. This is flutter_app only. All UI follows `anthropic-skills:apple-design` and
`soft.dart`, and menus use `action_popover.dart`. Never run `dart format` on an existing file.

## Baseline (2026-10-23, before any change)

| Command | Result |
|---|---|
| `flutter analyze --no-fatal-infos` | No issues found |
| `flutter test` | **1,198 passed** |

## Rules layer

### Task 1 — Pure rules
- **Files:** new `lib/services/nearby_rules.dart`; new `test/nearby_rules_test.dart`.
- **Change:** no Flutter or IO imports.
  - `enum NearbyMode { invisible, discoverable, trusted }` with `advertises`, `links` and
    `sharesName`.
  - `InboundVerdict inboundFor({mode, isConnection, isBlocked})` returns `deliver`, `request` or `drop`:
    - blocked → drop;
    - connection → deliver, in Trusted or Discoverable;
    - stranger → request in Discoverable, else drop;
    - in Invisible every message is dropped, because there are no links.
  - `RequestDecision admitRequest(...)` checks, in order: intro text ≤ 140 characters, not already
    pending, not declined in the last 30 days, at most 20 pending, at most 5 in 10 minutes.
  - `canSendRequest(...)` allows one per person per 24 hours and 10 an hour.
  - `isExpired(at, now)` is true after 72 hours.
  - `discoverableLeft(since, now)` counts down the 60-minute window.
- **Verify:** `flutter test test/nearby_rules_test.dart`.
- **Done when:** every mode × connection × block case passes, plus every limit and expiry boundary.

### Task 2 — Contacts store
- **Files:** new `lib/services/nearby_contacts.dart`; `test/nearby_contacts_test.dart`.
- **Change:** a `NearbyContacts` singleton holding ValueNotifiers for connections, incoming requests,
  outgoing requests, hidden, muted and mode.
  - Persisted in SharedPreferences: `nearby_contacts_v1` and `nearby_mode`. Discoverable is never
    restored; it loads as Trusted.
  - Methods: `addRequest`, `accept`, `decline` (records the 30-day decline), `markRequested`,
    `connect`, `hide`/`unhide`, `mute`/`unmute`, `setMode`, `expireOld`, and `resetForTest`.
- **Verify:** `flutter test test/nearby_contacts_test.dart`. Covers persistence round-trips,
  Discoverable not being restored, and decline then re-request being refused.

### Task 3 — Safety text detectors
- **Files:** new `lib/services/nearby_safety.dart`; `test/nearby_safety_test.dart`.
- **Change:**
  - `cleanText(s)` strips control characters, bidi overrides and runs of zero-width characters, and
    caps the length.
  - `warningsFor(text)` returns a set of `link`, `money` and `code`. Links include bare domains, raw
    IPs and shorteners. Money covers UPI, gift cards, transfers and amounts. Codes cover OTPs,
    verification codes and passwords.
- **Verify:** a table of examples, both positive and negative.

### Task 4 — Mesh service gates and modes
- **Files:** `lib/services/mesh_service.dart`; `test/support/mesh_fakes.dart`;
  `test/mesh_service_harness_test.dart` plus a new `test/nearby_acceptance_test.dart`.
- **Change:**
  - **The radio interface:** `MeshLinkIO.startRadio(String name)` becomes
    `startRadio({required bool advertise})`. The advert carries the service UUID only; there is no
    `name:` field, which fixes the Android rename. The scan no longer drops results that have no name.
  - **Modes:** Invisible does not advertise or auto-link and keeps scanning for a count only. Trusted
    and Discoverable advertise and link. The handshake name is the nickname only in Discoverable mode.
  - **Inbound handshakes:** one from a blocked node is not answered.
  - **The gate:** `_receive`, for type 1 and type 3, passes through `inboundFor`. A request is stored
    through `NearbyContacts.addRequest`; it is not added to the conversation.
  - **Type 5 control:**
    - `requestTo(nodeId, text)` sends `{k: req}`.
    - `accept(nodeId)` sends `{k: acc}`, queued until a link exists.
    - Incoming `acc` counts only when there is an outgoing request to that node.
    - Incoming `req` goes through the gate and `admitRequest`.
  - **Sending:** `sendTo` refuses anyone who is not a connection.
  - **Broadcast:** `broadcastToConnections(text)` sends to every connection with a direct link and
    returns the count. The flood broadcast is removed: type 2 is neither sent, shown nor relayed, and
    `broadcasts` goes away.
  - **Nearby list:** `nearby` lists connections, plus named strangers when this phone is
    Discoverable. Unnamed strangers are left out.
- **Verify:** the full harness on fake phones:
  - request → accept → chat;
  - a stranger's plain message becomes a request;
  - Trusted drops strangers;
  - Invisible never links;
  - decline → no reopen;
  - broadcast reaches only connections;
  - a blocked node gets no handshake.
  - Plus every existing harness test still passes.

## UI

### Task 5 — Shared widgets
- **Files:** new `lib/widgets/nearby_widgets.dart`.
- **Change:**
  - `NearbyAvatar` (initial in a soft circle).
  - `NearbyPersonRow` (name, status, Profile, Chat/Request/Requested, `⋯`).
  - `NearbyRequestRow` (intro, Accept/Decline, `⋯`).
  - `showNearbyActions()`, an ActionPopover with Block, Report, Mute/Unmute and Hide/Unhide.
    Destructive items come last, in red.
  - `showNearbyProfile()`, a popover card.
  - `showBroadcastSheet()`.
  - `SafeMessageText`, plain text with a warning chip.

### Task 6 — New Nearby page
- **Files:** rewrite `lib/nearby_mesh_page.dart`; delete `lib/nearby_broadcast_page.dart`;
  `test/nearby_mesh_page_test.dart`.
- **Change:** the section order from `design.md`:
  - the (i) info popover;
  - the Bluetooth card;
  - the mode `SoftSegmented`;
  - the broadcast button;
  - Message Requests, Nearby users, Chats, Privacy & Safety;
  - Diagnostics, kept for debug builds only.
- **Verify:** widget tests:
  - every section renders;
  - mode change updates the status line;
  - Accept moves a request into Chats;
  - Decline removes it;
  - a `⋯` menu shows Block, Report, Mute and Hide;
  - the Chat button is "Request" for a stranger and "Requested" after sending;
  - no bottom navigation is present.
  - `design_tokens_test` stays green.

### Task 7 — Chat page
- **Files:** rewrite `lib/nearby_chat_page.dart`; `widgets/mesh_moderation_sheet.dart` (copy only).
- **Change:**
  - The header shows name and status, with a `⋯` menu.
  - Messages use `SafeMessageText`.
  - The composer is locked for anyone who is not a connection: "Waiting for X to accept" or an inline
    Accept/Decline.
  - States: "Waiting to send" and "Muted".
  - The block confirmation says what really happens.
- **Verify:** widget tests for a locked composer, inline accept, and warning chips.

## Finish

### Task 8 — Review and verification
- **Checks:**
  - `flutter analyze --no-fatal-infos` and `flutter test` against the baseline;
  - a reviewer subagent per group;
  - `/code-review high` and `/security-review`.
- **Emulator** (debug, `-t` entry to the page): the page in light and dark, a small phone and a
  tablet, the mode control, the request rows (seeded), and the menus.
- **Real radios:** a two-phone checklist for the owner.
- **Then:** push and open the PR.
