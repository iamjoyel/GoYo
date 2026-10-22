# Nearby: one person, one conversation — plan

## Baseline (phase 2, 2026-10-21, worktree `.worktrees/nearby-identity`, branch `fix/nearby-identity` from `c2852fe`)

- `flutter analyze --no-fatal-infos` — No issues found.
- `flutter test` — **1,102 passed**, 0 failed.

## Build mode

Built inline rather than one subagent per task: tasks 4–8 all edit the one
service file (`mesh_service.dart`) and each depends on the previous, so a
fresh agent per task would re-derive the same 1,000 lines every time. Stage A
review (a separate read-only reviewer against this plan) runs per chunk;
stage B is mine.

## Tasks

1. `mesh_crypto.dart`: `keyPairFromSeed`, `sessionKeyWith`; `sessionKey` uses
   them. Test: symmetric session keys from two seeds (`mesh_crypto_test.dart`).
2. New `mesh_conversations.dart`: `ChatMessage` (id, pending), `MeshReach`,
   `mergeMessages`, `MeshConversation`. Test first: `mesh_conversation_test.dart`.
3. Presence: `NearbyPerson`, `nearbyNow(...)`. Test first: `mesh_presence_test.dart`.
4. Radio policy: `RadioAction`, `radioActionFor(...)`,
   `peripheralLinkEventsSupported`. Test first: `mesh_radio_lifecycle_test.dart`.
5. `offline_store.dart` v5 + `MeshHistory` interface + `markMeshMessageSent`
   + `meshPendingNodes`.
6. `mesh_service.dart` seams: `MeshLinkIO` / `_PluginLinkIO`, `MeshKeys`,
   `MeshService.forTest`, debug hooks; `test/support/mesh_fakes.dart`.
7. Service rework: role-keyed `MeshLink`s with an ordered inbox; one
   conversation per node; send/receive/pending; handshake seeds keys and
   presence; announce verification; write timeouts and `_dropLink`; adapter and
   connection listeners with suspend/resume; `disable()` keeps conversations,
   feed, seen-ids and keys; block keeps relay links; logs without text.
   Test: `mesh_service_harness_test.dart` (fake phones, 16-byte fragments).
8. `nearby_mesh_page.dart`: notice copy, switch card follows `active`,
   Conversations, Nearby now, Blocked, Diagnostics in debug only; nickname
   race. `nearby_chat_page.dart` takes a `MeshConversation`; reach subtitle;
   "Waiting to send". `nearby_broadcast_page.dart`: "No one in range".
   Test: `nearby_mesh_page_test.dart`. UI per `anthropic-skills:apple-design`.
9. Full `flutter analyze` + `flutter test`; `/code-review`; `review.md`.
