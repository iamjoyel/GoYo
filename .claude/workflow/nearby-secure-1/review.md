# Secure Nearby, PR 1: backend + admin moderation — review

The build followed the approved plan with one reviewer subagent per group of tasks. After that came the
branch-wide `/code-review high` and `/security-review`. Each finding below lists its outcome.

## Group A — crypto modules (Tasks 1–5): review of `eee8c86`, `1d1aa27`

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Major | OpenSSL, and so Python `cryptography`, accepts **small-order Ed25519 public keys**. Under the identity point, `pub ‖ 0³²` verifies for messages nobody signed, which would forge evidence, consents and proofs of possession. | Fixed in `47b12ee`. libsodium's `has_small_order` blocklist and a canonical-encoding check now apply wherever a key is trusted (issue, PoP, certificate, envelope, consent). The constants were checked: the two order-8 y-values sum to p, and every listed encoding forges in practice. That forging is the reason for the guard, and a test pins it. |
| 2 | Minor | Non-canonical X25519 encodings (bit 255 set, or u ≥ p) let one static key take two byte strings, which slips past `UNIQUE(x_pub)`. | Fixed in `47b12ee` (`x25519_key_ok`). |
| 3 | Minor | The kind↔domain rules (and text required or forbidden per kind) were enforced but not written into the contract. | Fixed: they are now in plan.md's contract, with accept and receipt vectors. |
| 4 | Minor | Five guards survived mutation testing. | Fixed: tests now reach the post-signature certificate checks and every domain/kind rule. |
| 5 | Nit | `load_ca` could raise at import, on a bad key id or half-set seeds. | Fixed: it never raises; misconfiguration fails closed with a warning. |
| 6 | Nit | Domains were compared as `str` in one module and `bytes` in the other. | Fixed: compared as bytes. |

## Group B — keys, certificates, match keys, blocks, mutes (Tasks 6–12): review of `0f663da`, `5da12c9`

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | **Critical** | Blocking a Nearby key wrote a `ConnectBlock`, so the Connect block list showed the owner's name, photo and handle. That made it a **key-to-account oracle** for anyone who heard a key over Bluetooth. | Fixed in `b744310`. A Nearby block reaches Connect only for a pair that is already matched. The reviewer suggested folding Nearby blocks into `_blocked_emails` instead, which was rejected: the person would then vanish from the blocker's search, and that answers the same question. A test plays the attack. |
| 2 | Major | `GET /api/nearby/blocks` returned *usable keys* of any account blocked on Connect, so anyone could block a Discover card to get keys for tracking. | Fixed in `b744310`. The list now returns the blocker's own blocked keys plus domain-separated **hashes** (`GoYoBlockHash/2`) of other keys. That is enough to refuse a contact, but not to probe for anyone. The security review then showed these hashes were still an oracle when built from Connect blocks; see below. |
| 3 | Major | Signals were accepted for any key the caller had ever blocked, so replays and empty calls added rows. | Fixed: signals are counted only with a block stored by that same call. |
| 4 | Major | match-keys checked only `nearby_restricted`, so suspended accounts still got keys or had theirs handed out. | Fixed: both sides must pass `_nearby_eligible`. |
| 5 | Minor | Mixed-case Connect rows were compared exactly. | Fixed in the new code (`_blocked_emails_ci`, `_matched`, lower-cased match lookups). **Pre-existing and not changed:** `_blocked_emails` and `_match_or_403` in the existing Connect routes still compare exactly. Noted as a follow-up. |
| 6 | Minor | The nonce was checked and then set in two steps, and the key caps were check-then-insert (races on Postgres). | Fixed: the nonce is spent with one conditional UPDATE, and the caps are counted under a `with_for_update()` lock on the user row. |
| 7 | Minor | Unique-key races returned a 500. | Fixed: they now answer as a replay (register, blocks, mutes, preferences). |
| 8 | Minor | One malformed key failed the whole block batch, and the phone retries forever. | Fixed: bad keys are skipped. |
| 9 | Minor | Mute `until` and report `captured_at` were compared as strings against naive local time. | Fixed: `_client_time` reads UTC (or an explicit offset) and converts to local. |
| 10 | Minor | Four guards survived mutation testing. | Fixed: tests now cover unblock-only-yours, revoked keys left out of the hashes, a mixed-case action subject, and a mixed-case account. |
| 11 | Nit | DELETE mute skips `_match_or_403`. The block list cap was silent, the client's `created_at` is ignored, and `blocked_email` wasn't refreshed on replay. | The cap now reports `truncated`, and `blocked_email` is filled on replay. DELETE mute is left as is: it only ever deletes the caller's own row. |

## Found while building

| Severity | Finding | Outcome |
|---|---|---|
| Major | `retention._expire` ordered by the age column and took 5,000 rows. SQLite sorts NULL first, so a backlog of open cases would have filled every batch. | Fixed in `0739c80`: ageless rows are filtered out of the batch. A test fails without the filter. |
| Major | `x NOT IN (…, NULL)` is never true, so **one subject-less moderation row would have emptied every Connect deck**. | Fixed in `81cd704`. A test fails without the guard. |
| Minor | The Safety table reused `.list-row` (`display:flex`) on `<tr>`, so the cells didn't line up with the headers. Seen in the browser check. | Fixed in `1c286d4`. |

## Group C — reports, links, restrictions, admin routes, retention (Tasks 13–21)

All fixed in `12842bc` unless noted. Every fix has a test. The retired-key and purge-collision tests were mutation-checked: each fails without its fix.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Major | A link consent resolved **retired** keys, so the holder of a stolen phone could link its owner to a stranger and learn their handle. | Fixed: consents resolve active keys only (`_active_key_owner`). Reports can still use retired keys, because they arrive late. |
| 2 | Major | **A timed suspension never lifted.** Nothing restored Active, and the person could neither sign in nor appeal. Revoke could also undo a suspension an admin had set by hand. | Fixed: `ModerationAction.applied_status` records that moderation set the status. `_lift_suspension_if_due` runs on every sign-in attempt, in the daily sweep and on revoke. A status set by hand on the Users page clears that ownership, so no expiry ever undoes it. |
| 3 | Major | **One purge could stop every later purge.** Anonymising two reporters who chose the same `client_report_id` collided on the unique key, and `run_deletion_maintenance` had no per-account isolation. | Fixed: anonymised reports get `anon-<id>`, and each account purges in its own try/rollback, with a critical audit row on failure. |
| 4 | Minor | Purge missed mixed-case addresses and rows that name only a key. | Fixed: case-insensitive throughout. The person's keys are collected first, then reports, signals, blocks and consents are deleted by key. The queue feed stores addresses in lower case. |
| 5 | Minor | A consent's `created_at` had no upper bound. | Fixed: both bounds are enforced. |
| 6 | Minor | The link route could 500: a simultaneous upload, an answer after the match was deleted, and mixed-case lookups. | Fixed: IntegrityError is caught and the row re-read; the answer is None-safe (`not_linked`); `_create_match` finds an existing match in any case, so a swipe match is reused, not duplicated. |
| 7 | Minor | Link eligibility ignored account status. | Fixed: deleted or suspended accounts are never linked. |
| 8 | Minor | The NULL-subject deck test failed in CI's shared database, because a deck is one page of 25. | Fixed: the test asserts on the filter itself. |
| 9 | Nit | Two guards had no test: the edit restriction and the queue-feed isolation. | Tests added. |

The reviewer checked these and found them sound:
- Reports reveal nothing about the reported account.
- The old routes answer exactly as before.
- The `_create_match` extraction is identical.
- AccessGuard covers every `/api/admin/safety/*` route.
- `internal_note` never reaches a user.
- The retention `isnot(None)` change is safe for the existing policies.

## Group D — admin Safety page (Tasks 22–25)

All fixed in `4330b44` and re-checked in the browser, except where the outcome says otherwise.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Major | **A double-click suspended an account**, because the confirmation sat on the same button. | Fixed: a `ConfirmDialog` that states the duration, portalled to `<body>` (inside the case dialog it was trapped by the backdrop filter). In the browser, a double-click opens and then closes the dialog, and nothing is issued (checked in the DB). |
| 2 | Minor | Closing the last case on the last page showed a false empty state. | Fixed: clamped to the last real page, the same clamp Support and Feedback use. |
| 3 | Minor | The certificate line showed for every action kind. | Fixed: it shows for `nearby_restricted` and `suspended` only. |
| 4 | Minor | Revoke had no busy flag. | Fixed. |
| 5 | Minor | Escape closed dialogs that hold typing. | Fixed in `Modal`: no Escape while focus is in an input or textarea, or during IME composition, and only the topmost dialog responds. |
| 6 | Minor | Appeals and Actions silently stopped at 100 rows. | Now says "Showing the newest N of total". Real pagination is left for later. |
| 7 | Minor | The queue search matched reporters' addresses, which defeated the masking. | Fixed in `12842bc` (backend), with a test. |
| 8–13 | Nits | Detail reloads could answer out of order; no loading state; "not valid" shown for unreadable items; a status change resent the resolution note; width; self-review was case-sensitive. | All fixed. |

## Branch review — `/code-review high` (`38aadea`)

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Major | A suspension took over any non-Suspended status. When it ended, the account became Active, which could reactivate a deleted or pending account. | Fixed: a suspension takes over only an Active status. |
| 2 | Minor | A Nearby block skipped the caller's own Connect block whenever the other person had blocked first, so the caller's block was lost once they unblocked. | Fixed. |
| 3 | Minor | Purge deleted *other people's* blocks on the deleted person's keys. Those keys can outlive the account on a phone. | Fixed: those blocks stay, and only the address in them is cleared. |
| 4 | Minor | The Nearby daily report cap counted reports fed in from Connect. | Fixed: Nearby reports only. |
| 5 | Efficiency | The admin actions list loaded the whole table for every page. | Fixed: filtered and paged in SQL. |
| 6 | Efficiency | match-keys made N+1 eligibility queries. | Fixed: two queries cover the whole set. |

## Branch review — `/security-review`

One finding passed the false-positive filter (confidence 8/10). It is fixed in the commit after this record.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | High | **Block hashes from Connect blocks were an account oracle.** `GET /api/nearby/blocks` hashed the keys of any account blocked on Connect, and the hash's domain is public. Someone who heard a key over Bluetooth could block a Discover card, fetch the list, test `block_hash(K)`, and unblock, which answers "is this the account behind that key?". Keeping the hashes would also let them recognise that person's phone later. | Fixed: a Connect block becomes key hashes **only for a matched pair**, who already know each other's accounts. Hashes for a Nearby block remain; they reveal only that several phones are one person's. A test plays the attack. |

The review also checked these and found nothing at the bar:
- Admin routes are all behind AccessGuard.
- User routes are all scoped to the caller, with no IDOR.
- Key registration requires both proofs of possession.
- Link consents need two signatures.
- Reports reveal nothing to the reporter.
- The dev CA must be enabled explicitly.
- Evidence is wrapped and audited.
- There is no string-built SQL and no `dangerouslySetInnerHTML`.


## Verification so far

- **Backend, the full CI list on one shared SQLite DB:** 1,266 passed, 9 skipped. The baseline was 1,046 passed and 9 skipped. The 9 skips are the Postgres-only tests, and CI runs them.
- **Admin:** `npm run lint` is clean and `npm run build` is OK.
- **Runtime against `dev_sqlite.py` (a scratch script, not committed): 17/17 steps passed.**
  1. Register two phones.
  2. The certificate verifies against the dev CA.
  3. Renewal.
  4. A report with one genuine and one forged message: verified.
  5. A replay returns the same report.
  6. Admin list, with the reporter masked.
  7. Detail with no text.
  8. Evidence view: refused without a reason; with one, it shows the text and re-checks the signature.
  9. Action issued.
  10. The person sees the reason but not the internal note.
  11. Their intro is refused.
  12. Appeal filed.
  13. Appeal overturned, with self-review flagged.
  14. Restriction lifted.
  15. The reporter sees a coarse status.
  16. The audit log holds every step.
  17. The audit log never holds the evidence text.
- **Admin UI in the browser pane, against that backend:**
  - The queue, the case view, the evidence view (plain text, no `<a>`, re-check valid), the appeal decision with the self-review prompt, and the actions tab all render.
  - No console errors.
