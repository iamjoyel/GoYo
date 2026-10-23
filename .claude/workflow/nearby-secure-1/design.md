# Secure Nearby, PR 1: backend + admin moderation — design

Approved in plan mode on 2026-10-23. Plan file:
`~/.claude/plans/upgrade-goyo-s-existing-offline-pure-canyon.md`, sections "Security design" and
"PR 1". This file keeps the PR 1 decisions with the code. PR 2 (Flutter security core) and PR 3 (new
Nearby UI + Connect merge) follow it and depend on its APIs and its certificate format.

## Problem

Offline Nearby reports reach `mesh_reports` and are never read again. No endpoint lists them, no
admin page shows them, nothing changes their status, and there is no restriction model and no appeal.

The report text is whatever the reporter's phone sends, so nobody can tell real evidence from
invented evidence.

Nothing links a Bluetooth identity to an account. That has two consequences:
- A report cannot reach the person who sent the message.
- An offline block cannot follow that person to their next phone or into Connect.

The new Nearby (PR 2 and PR 3) needs a backend that does six things:
- Attests device keys without telling peers who the account is.
- Verifies signed evidence.
- Keeps allegations, automated indicators and confirmed violations apart.
- Restricts accounts proportionately, with an appeal.
- Syncs blocks and mutes idempotently.
- Turns a both-sides offline consent into a Connect match.

## Approach

**Device keys.** Each phone registers an Ed25519 identity key and an X25519 static key against the
Bearer account.
- Registration checks two proofs:
  - An Ed25519 proof-of-possession over a server challenge.
  - An X25519 proof: an HMAC keyed by `X25519(x_priv, server_pop_pub)`.
- Together the two proofs stop anyone registering a key that belongs to someone else.

**Certificate.** The server answers registration with a certificate: an Ed25519 signature over
canonical TLV bytes `{v, ed_pub, x_pub, issued_at, expires_at, flags}`.
- It carries no account id or email.
- It lasts 14 days.
- It is issued only to Active, Connect-eligible accounts without a live `nearby_restricted` action.
- When a restriction stops renewal, the account's "verified" status lapses on peers' phones without
  any of them going online.

**Evidence.** Reports carry signed envelopes.
- The server verifies each envelope against the reported key (`sig_valid`) and the key against its
  registry (the resolved account).
- It stores the envelopes wrapped at rest by `key_service` (purpose `evidence`).
- Viewing evidence is admin-only. It needs a written reason, and it is audited.

**Three kinds of record, kept apart:**
- `safety_reports`: allegations.
- `risk_signals`: automated indicators.
- `moderation_actions`: confirmed violations and restrictions, with expiry, revoke, and one open
  appeal each.

**Old builds.** The legacy `/api/app/mesh-reports` route stays, because +44/+45 call it. Its rows also
enter the new queue as `nearby_legacy` with `sig_valid=false`.

**Admin dashboard.** One new Safety page in the Feedback triage-board style.

Rejected:
- **Reuse `mesh_reports` and `connect_reports` as the queue.** They hold no evidence model and no
  status lifecycle, and `connect_reports` is unique per pair, so a second report would overwrite the
  first.
- **Put the account id in the certificate.** Any phone in range could then link a stranger to an
  account.
- **In-memory rate limits.** They count per worker. Every new limit is a database count, like
  `DAILY_LIKE_LIMIT`.

## Scope

**In scope:**
- `backend/nearby_ca.py` and `backend/safety_evidence.py`: pure modules, no FastAPI, SQLAlchemy or
  Pydantic.
- `key_service.wrap_evidence` / `unwrap_evidence`.
- The new tables and the user routes.
- The admin routes under `/api/admin/safety/*`.
- A `_create_match` helper extracted from `connect_swipe`.
- Restriction checks on the Connect write paths, and mute in `_push_to_devices`.
- Retention and purge.
- The admin Safety page, plus `DetailDrawer` extracted from Feedback.
- Backend tests, added to the CI list.
- A shared vector fixture for PR 2.

**Out of scope:**
- Every Flutter change (PR 2 and PR 3).
- Legal and help copy (PR 3).
- Deploying (the owner's step, after merge).
- Real-time delivery of restrictions to offline phones (impossible; the copy says so).

## Touched surfaces

**Backend:**
- `backend/main.py` (models, routes, wiring)
- `backend/nearby_ca.py` (new)
- `backend/safety_evidence.py` (new)
- `backend/key_service.py`
- `backend/retention.py`
- `backend/.env.example`
- New tests
- `.github/workflows/ci-backend.yml`

**Admin dashboard:**
- `src/components/DetailDrawer.tsx` (new)
- `src/pages/Safety.tsx` (new)
- `src/pages/Feedback.tsx` (imports the extracted drawer)
- `src/api.ts`
- `src/nav.tsx`
- `src/App.tsx`

**Flutter:** `flutter_app/test/fixtures/nearby_wire_vectors.json` only. It is shared and pins the
bytes PR 2 must produce.

## Data & API changes

**New tables.** These are created through `create_all` and are **not** added to `_ADDITIVE_COLUMNS`.
No existing column changes.

| Table | Purpose |
|---|---|
| `nearby_device_keys` | user_id, user_email, ed_pub UNIQUE, x_pub UNIQUE, platform, created_at, last_cert_at, revoked_at |
| `nearby_key_challenges` | user_email, nonce, created_at, used; single use, 10-minute life |
| `nearby_blocks` | blocker_email, blocked_key, blocked_email (resolved, never returned), created_at; unique (blocker, key) |
| `connect_mutes` | user_email, match_id, until; unique (user, match) |
| `nearby_link_consents` | consent_id UNIQUE, a_key, b_key, both signatures, expires_at, match_id, created_at |
| `safety_reports` | client_report_id (unique per reporter), source, reporter_email, reported_email (nullable), reported_key, reason, note, context, captured_at (clamped), created_at, status, assigned_to, resolution, resolved_at, evidence_count, evidence_verified |
| `safety_evidence` | report_id, wrapped, sig_valid, recipient_bound, sha256, sent_at, created_at |
| `risk_signals` | subject_email (nullable), subject_key, kind, weight, source, report_id, created_at |
| `moderation_actions` | subject_email, kind, category, reason, report_ids, actor, created_at, expires_at, revoked_at, revoked_by, revoke_reason |
| `moderation_appeals` | action_id, user_email, text, status, created_at, decided_by, decided_at, decision_note; one open appeal per action |

**User routes.** The account always comes from the Bearer token.

| Route | Answer |
|---|---|
| `POST /api/nearby/device-keys/challenge` | `{nonce, pop_pub}` |
| `POST /api/nearby/device-keys` `{ed_pub, x_pub, platform, nonce, ed_sig, x_mac}` | `{key_id, certificate, expires_at}` |
| `GET /api/nearby/certificate?ed_pub=` | a renewed certificate, or a 403 that gives the reason |
| `DELETE /api/nearby/device-keys/{key_id}` | revokes the key |
| `GET /api/nearby/match-keys` | `{matches: [{match_id, public_id, keys: [{ed_pub, x_pub}]}]}` |
| `POST /api/nearby/blocks` `{blocks: [{key, created_at}], signals?}` | idempotent |
| `DELETE /api/nearby/blocks` `{key}` | removes the block |
| `GET /api/nearby/blocks` | `{keys: [...]}`: your blocks, expanded to every active key of each blocked account |
| `POST /api/nearby/reports` `{client_report_id, reason, note, context, reported_key, reported_cert?, captured_at, evidence: [envelope b64], signals?}` | `{report_id, status, evidence_verified}`; 200, with a replay returning the same body |
| `GET /api/nearby/reports/mine` | your reports and their statuses only |
| `POST /api/nearby/link-consents` `{consent_id, a_key, b_key, nonce, created_at, expires_at, a_sig, b_sig}` | `{status: linked\|pending\|not_linked, match_id?, public_id?}` |
| `PUT /api/connect/mutes/{match_id}`, `DELETE /api/connect/mutes/{match_id}` | sets or clears a mute |
| `GET /api/moderation/restrictions` | your live actions, plus the state of any appeal |
| `POST /api/moderation/appeals` `{action_id, text}` | files an appeal |

**Admin routes.** All live under `/api/admin/safety/` and every write is audited.

| Route | Answer |
|---|---|
| `GET reports?status&source&reason&verified&q&page&page_size` | `{items, total, page, page_size, counts}` |
| `GET reports/{id}` | `{report, evidence_meta, subject_summary}` |
| `PATCH reports/{id}` | assign, status and resolution |
| `POST evidence/{id}/view` `{reason}` | decrypted envelopes; audited `evidence_view` |
| `GET actions`, `POST actions`, `POST actions/{id}/revoke` | list, issue and revoke |
| `GET appeals`, `PATCH appeals/{id}` | list and decide |

**Wiring:**
- The legacy `POST /api/app/mesh-reports` route also writes a `safety_reports` row.
- Connect's `report` and `report-message` also write `safety_reports` rows (source `connect`).

**Environment** (added to `.env.example`):
- `GOYO_NEARBY_CA_SEED`: a 32-byte base64 Ed25519 seed.
- `GOYO_NEARBY_POP_SEED`: a 32-byte base64 X25519 seed.
- Both are required outside dev. With them missing, certificate issue fails closed (503) and the rest
  of the app keeps working.

## Risks & unknowns

- **`main.py` is about 11.5k lines.** The new routes are added as one block next to the existing
  Connect safety routes, so the diff stays reviewable. The new pure modules carry the crypto.
- **The certificate's TLV bytes are a contract with PR 2.** The shared vector fixture pins them, and
  both sides test against it.
- **Rate limits per worker.** The existing in-memory report limit counts per worker. The new routes use
  database counts.
- **Restriction checks on Connect write paths could refuse a legitimate user** if an action's expiry is
  read wrongly. Every check goes through one `_live_action(db, email, kind)` helper, which is tested at
  its boundaries.
- **`audit_logs` is not purged with accounts** (an existing gap). The new audit rows record report ids,
  not message text.
