# Nearby: one person, one conversation — review

`/code-review high` on `fix/nearby-identity` (2026-10-22), eight findings.
No critical findings. Every one was fixed or answered in the same branch.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Major | `enable()` started the radio outside the `_resuming` guard; an iPhone peripheral reporting poweredOn just after authorize could start it a second time underneath | Fixed: `enable()` holds `_resuming` around its start |
| 2 | Major | A message to someone out of reach was flooded to whoever was linked and marked sent, so "Waiting to send" vanished for a message that died at its last hop | Fixed: routing only to someone heard on the mesh (reach relayed); otherwise it stays pending, and an announce from a person with pending messages flushes them. Cost: after a direct link dies, the message waits for that person's next announce through another phone (≤ 15 s) |
| 3 | Minor | A connection that opened after its link was dropped (prune or suspend mid-connect) was never closed | Fixed: disconnected |
| 4 | Minor | A late disconnect event could drop a re-opened inbound link with the same id, leaving the peer writing into a link we cannot read | Fixed more generally: an inbound link whose first packet is not a handshake is closed, so the peer reconnects and handshakes. Also covers our app restarting while the peer stays connected |
| 5 | Plausible | A radio role reporting off for an instant (Android's peripheral around its GATT server) would suspend a mesh that had just started | Fixed: a suspend is confirmed after 1.5 s; a blip that recovers is ignored (tested) |
| 6 | Efficiency | Every advertisement republished "Nearby now" | Fixed: republished only when a row's person, name, reach or proximity band changes |
| 7 | Efficiency | The 5 s prune republished unconditionally | Fixed by 6 |
| 8 | Nit | Diagnostics gate written as an unindented collection-if | Fixed: the gate is the builder's early return |

## Accepted, recorded

- **No delivery receipts.** "Sent" means handed to a link. A message written
  into a link the other phone has just forgotten (its app restarted) is lost;
  finding 4 makes the link recover, not the message. Receipts need a wire
  change and were deferred in the design.
- Only two real phones can prove the radio paths; see the checklist in the
  plan. The harness proves the logic over fake links with 16-byte fragments,
  and three of its guards were checked by breaking them.

## Verification

- `flutter analyze --no-fatal-infos`: no issues.
- `flutter test`: **1,198 passed** (baseline 1,102 at `c2852fe`; main had 1,134
  after #30/#31).

## Emulator check (2026-10-22, Medium_Phone_API_36.1, debug build, temporary `-t` entry deleted after)

- A v4 `goyo_offline.db` (Asha ×3 messages, Tom ×1, `user_version` 4) was put
  under the app, and this build installed over it in place.
- The page showed **Conversations**: Asha once (her latest message, "2m") and
  Tom once; **Nearby now** with "Turn it on to see who is nearby"; no
  Diagnostics. Light and dark both render correctly.
- The database after launch: `user_version` 5, `msg_id` + `pending` columns,
  `ux_mesh_messages_msg`, rows `legacy-1..4`.
- Asha's chat: her three messages once each; subtitle "Not in range ·
  messages send when they are". A message sent with Nearby off showed
  "Waiting to send" and was still saved `pending = 1` after a force-stop and
  relaunch.
- The thread list orders by save order (row id), which is time order in real
  use; the seeded rows were inserted out of time order, which is why Tom first
  showed above Asha.
- Restored afterwards: the seeded database deleted (none existed before),
  night mode back to off. The emulator keeps this debug build in place of the
  throwaway +43 build, data otherwise untouched.
- Real radios (items 6 and 7) still need the owner's two phones.

## Two-phone checklist (owner, both phones on the new build)

Different nicknames, Nearby on. If a step fails, note the phone, the time and a
screenshot (release builds have no Diagnostics).

**One person, one conversation (report 6)**
1. Each phone shows the other exactly once under Nearby now.
2. A messages B; B's Conversations shows A once.
3. B replies from the conversation, then from the Nearby now row; both land in
   one thread on both phones.
4. Force-quit and relaunch both; nothing duplicated.
5. B changes nickname and toggles Nearby; A sees the new name on the same thread.
6. History from before the update is still there.

**Bluetooth off and on (report 7)**
1. A broadcasts; B receives it once.
2. B turns system Bluetooth off: "Bluetooth is off…" within ~2 s; B leaves A's
   Nearby now within ~60 s.
3. A messages B meanwhile: "Waiting to send".
4. B turns Bluetooth on: each reappears within ~20 s and the queued message
   arrives once.
5. New broadcasts each way arrive once; the earlier feed is still there.
6. Repeat with the other phone toggling; then the in-app switch with a chat
   open; then airplane mode on/off; then walk ~30 m apart and back.
