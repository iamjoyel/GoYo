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
