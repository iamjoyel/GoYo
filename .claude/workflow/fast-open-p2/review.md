# Fast open PR 2 — review

## Per-task review (phase 4)
T1–T8, T12–T14 and T17 had a fresh implementer, a separate read-only stage-A reviewer, and a
stage-B fit check. Findings were fixed inside their task as follow-up commits (never amends).
The user then stopped the subagents ("stop test and start fix"). T8's review was finished
inline. T9–T11, T15, T16 and T18 were built inline, checked with analyze only, and covered by
the full suite plus new source guards at the end (fca23e5).

| Task | Stage-A verdict | Fixed in-task |
|---|---|---|
| T1 backend ETag | PASS | ETag test covers categories; `last_seen_at` comments (dbcc57f) |
| T2 ApiCache ETag / dedupe | **FAIL → fixed** | force fetches fresh; detached requests never write or notify; ETag tied to its URL (36029ad) |
| T3 one key per resource | PASS | comment rewording carried into T9 |
| T4 SavedSpotsStore core | **FAIL → fixed** | never joins another account's load (627a72b) |
| T5 store mutations | **FAIL → fixed** | loads merge under pending saves without losing either; stamps on fold (4bf8ddd) |
| T6 guest migration | **FAIL → fixed** | stops on a dead network, retries leftovers while signed in (cb65fbe) |
| T7 Explore on the store | PASS | open sheet not redrawn on refusal → T8 |
| T8 place sheet on the store | PASS (inline) | — (live mirror for hosts carried into T9/T10) |
| T12 ProgressSync.refresh | **FAIL → fixed** | freshness belongs to one account; a reply older than a claim is dropped (836807e) |
| T13 bell offline + pull refresh | PASS ×2 | replies older than a local change dropped, badge clears at once, honest failure state, TTL 0, peek on cold start, swipe by id (b576a0e); pending fence (71fa3b4) |
| T14 one push registration | PASS | token refresh after registering does not register again (2bb6ce1) |
| T17 unchanged body not rewritten | **FAIL → fixed** | the skip is only for TTL-zero answers (it slowed TTL-bound cold starts); a clock set back is not fresh (9b2ee91); pinning tests (cb5c051) |
| T9 Saved page | inline | — |
| T10 Profile count + route map | inline | — |
| T11 retire SavedSpotsSync | inline | — |
| T15 sign-out clears caches | inline | — |
| T16 stale avatar | inline | — |
| T18 add-spot sheet | inline | — |

## Recorded, not fixed in this PR
- A snack raised while a modal place sheet is open renders under the sheet and scrim. This is
  true of every sheet snack and predates PR 2. A refusal still un-fills the bookmark, which is
  visible. The fix would be giving the sheet its own ScaffoldMessenger.
- A guest save in flight across a sign-in can leave an open sheet filled until its next rebuild.
- A failed Clear all or swipe in the bell says nothing (pre-existing); the rows return on the
  next poll.
- The bell sheet waits on its forced fetch, up to 30 s on a stalled network.

## Suite after the inline tasks
966 passing once three tests were moved to follow renamed code (places_source_test → `_loadSaved`
/ `_showSaved`; profile_page_test routes SavedSpotsStore's client through its held mock), with new
source guards in `account_caches_test.dart` (fca23e5).

## Branch review (phase 6, /code-review high)

| Severity | Finding | Outcome |
|---|---|---|
| Correctness | Saved pruned itinerary selections against `ids` (with unanswered changes): a refused unsave / Clear all brought spots back unticked | **Fixed** — prune against `ids ∪ confirmedIds`; the store notifies when an accepted change folds in (a5884e0) |
| Correctness | GuestStore's saved list read and written behind separate awaits: migration and a signed-in unsave could interleave and re-add the unsaved spot | **Fixed** — one `_updateSaved` with no await between read and write (a5884e0) |
| Correctness | `AvatarCache.clear()` unawaited: a quick sign-in's avatar download landing mid-wipe was deleted under its read | **Fixed** — a load waits out a wipe in progress (a5884e0) |
| Efficiency | `SavedSpotsStore.load` had no freshness window: Profile → Saved → route map sent three GETs | **Fixed** — `maxAge` (`SavedSpotsStore.fresh`, 30 s) on page opens; Try again / force / default always ask (a5884e0) |
| Efficiency | Saved decoded the places list 2–3× per open on the UI thread | **Fixed** — identical body skipped (a5884e0) |
| Simplification | N6 branch cleared every account's in-flight load | **Fixed** — `_inFlight.remove(key)` (a5884e0) |
| Altitude | Three host mirrors of `store.ids` exist only to feed `PlaceSheetDeps.savedPlaceIds`; the sheet could read the store | **Skipped** — refactor across three hosts; follow-up |
| Test coverage | Inline T9/T10/T15/T16/T18 have source guards but few behaviour tests | **Partly** — store tests for `maxAge` and `confirmedIds` added (mutation-checked); widget tests for Saved's states and sign-out clearing remain a follow-up |

Final: 972 Flutter tests pass, analyze clean; backend CI list 841 passed / 7 skipped.
