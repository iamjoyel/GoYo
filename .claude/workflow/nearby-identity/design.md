# Nearby: one person, one conversation — design

Approved in plan mode on 2026-10-21 (owner reports 5, 6 and 7; plan file
`~/.claude/plans/1-on-ios-it-asking-harmonic-thacker.md`, section "PR A").
This file keeps the decisions with the code.

## Problem

Offline Nearby (the Bluetooth mesh) showed one traveller in up to four
sections, split one person's messages across several chat screens, showed a
raw diagnostics log to everyone (including the user's own broadcast text), and
stopped working after Bluetooth was switched off and on: the phone stopped
advertising, kept dead links, and the in-app switch wiped the broadcast feed
and orphaned open chat screens.

## Approach

A person is their **node id** (12 hex characters of SHA-256 over the persisted
X25519 public key). It is stable across app restarts, Bluetooth restarts and
address rotation. Bluetooth link ids are plumbing and are never shown.

- `MeshConversation` (new `mesh_conversations.dart`): one per node id. Direct
  and routed messages both land in it, de-duplicated by message id. Sending
  picks a ready direct link to that node, else routes, else queues the message
  as pending until a handshake, a key or a resume lets it go.
- Links are keyed by role (`c:` we opened it, `p:` it was opened to us), and
  each link's packets are handled strictly in order.
- "Nearby now" is a pure function over links, announces and scans: one row per
  node id; a phone seen but not yet identified is listed until its handshake
  names it, unless a person with the same name is already directly linked.
- Storage v5: `msg_id` + `pending` columns, unique `(peer_node, msg_id)`,
  legacy rows backfilled `legacy-<id>`. History merges by id, never prepends.
- Bluetooth state: adapter and connection events on both radio roles. Power
  off suspends (links, routes and presence cleared, truthful status); power on
  resumes (service, advertising, scanning, announce). A failed or timed-out
  write drops the link. Announces are accepted only when the node id matches
  the key.
- The in-app switch keeps conversations, the broadcast feed, seen-ids and
  verified keys, so open screens keep working.
- Diagnostics only in debug builds; no log line carries message text.

Rejected: putting the node id in the advertisement (iOS cannot advertise
service data; it would also break phones already in the field); keying the UI
by name (free text, not unique).

## Scope

In: items above, page layout "Conversations" + "Nearby now" + Blocked.
Out (deferred): delivery receipts (wire change), persisting broadcasts across
app restarts, one link per pair of phones, background operation, key
verification (keys are trusted on first use).

## Touched surfaces

flutter_app only: `lib/services/mesh_service.dart`, new
`lib/services/mesh_conversations.dart`, `mesh_crypto.dart`,
`offline_store.dart`, `lib/nearby_mesh_page.dart`, `nearby_chat_page.dart`,
`nearby_broadcast_page.dart`, tests under `test/mesh_*`, `test/nearby_*`,
`test/support/mesh_fakes.dart`. The wire format is unchanged.

## Data & API changes

`goyo_offline.db` v5: `mesh_messages` gains `msg_id TEXT`, `pending INTEGER
NOT NULL DEFAULT 0`, unique index `ux_mesh_messages_msg(peer_node, msg_id)`.
No backend change.

## Risks & unknowns

Only two real phones can prove the radio paths; the harness proves the logic
over fake links with 16-byte fragments. Android reports adapter states one
step late and its peripheral reports poweredOn only after the GATT server
reopens, so resume waits for both roles. On iOS the peripheral connection
stream throws, so it is never read there.
