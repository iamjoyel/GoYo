# Secure Nearby, PR 1: backend + admin moderation — plan

Branch `feat/nearby-secure-1` in `.worktrees/nearby-secure-1`, cut from `origin/main` at `18c8ca1`.
The design is in `design.md`.

## Baseline (2026-10-23, before any change)

| Component | Command | Result |
|---|---|---|
| backend | `python -m py_compile main.py` | OK |
| backend | pytest over the `ci-backend.yml` list (SQLite `_ci.db`, `GOYO_SEED_SAMPLE=0`, `GOYO_R2_*` and `GOYO_RESEND_API_KEY` blank) | **1046 passed, 9 skipped**, 1881 warnings, 83.7 s. The 9 skipped are the Postgres-only tests (no `GOYO_TEST_POSTGRES_URL` locally); CI runs them. |
| admin_dashboard | `npm ci && npm run lint && npm run build` | lint clean; build OK (421.98 kB JS) |

Backend test env used throughout (Git Bash, from `backend/`):
```bash
export GOYO_DATABASE_URL="sqlite:///./_ci.db" GOYO_SEED_SAMPLE=0 GOYO_NEARBY_DEV_CA=1 \
  GOYO_R2_ACCOUNT_ID= GOYO_R2_ACCESS_KEY_ID= GOYO_R2_SECRET_ACCESS_KEY= GOYO_R2_BUCKET= \
  GOYO_R2_PUBLIC_URL= GOYO_RESEND_API_KEY=
```

## The byte contract with PR 2

The Flutter side (PR 2) must produce and accept exactly these bytes.
`flutter_app/test/fixtures/nearby_wire_vectors.json` pins them (Task 4).

**TLV encoding**
- Each field is `tag u8 ‖ len u16 big-endian ‖ value`.
- The parser is strict:
  - tags must be strictly ascending, so a duplicate is rejected;
  - an unknown tag is rejected;
  - a missing required tag is rejected;
  - a length running past the buffer is rejected;
  - trailing bytes are rejected;
  - a whole buffer over 4096 bytes is rejected.

**Signed structures and their domains**

| Structure | Fields (tag value) | Signed by / wrapped as |
|---|---|---|
| `GoYoCert/2` | 0x00 domain, 0x01 version=1 (u8), 0x02 ca_key_id (u8), 0x03 ed_pub (32), 0x04 x_pub (32), 0x05 issued_at (u64 s), 0x06 expires_at (u64 s), 0x07 flags (u16, 0 for now) | Wire: `0x01 body ‖ 0x02 sig(64)`, the CA's Ed25519 over body |
| `GoYoMsg/2` / `GoYoReq/2` envelope | 0x00 domain, 0x01 version=1, 0x02 kind (u8: 1 message, 2 request, 3 accept, 4 receipt), 0x03 msg_id (16), 0x04 sent_at (u64 ms), 0x05 sender_pub (32), 0x06 recipient_pub (32, `GoYoMsg/2` only), 0x07 handshake_hash (32, `GoYoReq/2` only), 0x08 text (UTF-8, ≤1500 bytes; absent for a receipt) | Wire: `0x01 body ‖ 0x02 sig`, the sender's Ed25519 |
| `GoYoPoP/2` | 0x00 domain, 0x01 version, 0x02 ed_pub, 0x03 x_pub, 0x04 nonce (32) | See the two proofs below |
| `GoYoLink/2` | 0x00 domain, 0x01 version, 0x02 consent_id (16), 0x03 key_lo (32), 0x04 key_hi (32) (the two ed_pubs sorted bytewise), 0x05 nonce (16), 0x06 created_at (u64 s), 0x07 expires_at (u64 s) | Each side signs the same bytes |

**Kinds and domains** (found missing by the Group A review; the parser enforces exactly this):

| Domain | Kind | Text | Recipient field |
|---|---|---|---|
| `GoYoMsg/2` | 1 message | required | `0x06 recipient_pub` required |
| `GoYoMsg/2` | 3 accept | optional (a greeting) | `0x06 recipient_pub` required |
| `GoYoMsg/2` | 4 receipt | forbidden; `msg_id` is the id of the message it acknowledges | `0x06 recipient_pub` required |
| `GoYoReq/2` | 2 request | required | none; `0x07 handshake_hash` instead |

The vectors include one of each.

**Key validity** (also from that review). Both sides refuse these keys:
- An Ed25519 key whose y-coordinate is non-canonical (≥ p).
- An Ed25519 key that is a small-order point. This is libsodium's `has_small_order` blocklist, compared with the sign bit cleared. OpenSSL accepts these keys, and under one of them `pub ‖ 0³²` verifies for unsigned messages.
- An X25519 key with bit 255 set, or u ≥ p.

**Block hashes** (from the Group B review). `GET /api/nearby/blocks` returns two lists:
- `keys`: the keys the caller blocked themselves.
- `key_hashes`: `SHA-256("GoYoBlockHash/2" ‖ ed_pub)` in hex, one for every other active key of an account the caller blocked **on Nearby**, or **on Connect while matched**. The domain is public, so a hash is a recognition list, not a secret. Hashes from unmatched Connect blocks would be a key-to-account oracle; the security review caught that.

The phone refuses any peer whose revealed key hashes to one of these. The list holds hashes, never keys, so a blocker cannot probe for or follow the blocked person. A Nearby block on a stranger never writes a Connect block. Writing one would turn blocking into a way to find out whose key it is.

The two `GoYoPoP/2` proofs:
- `ed_sig` = Ed25519 over the transcript.
- `x_mac` = HMAC-SHA256 over the transcript, keyed by
  `HKDF-SHA256(ikm = X25519(x_priv, pop_pub), salt = nonce, info = "GoYoPoP/2 x", 32)`.

---

## Backend tasks

### Task 1 — TLV codec
- **Files:** new `backend/nearby_ca.py`; new `backend/test_nearby_certs.py`.
- **Change:**
  - The module is pure: no FastAPI, SQLAlchemy or Pydantic imports. Its docstring records why TLV and
    not JSON: canonical bytes, and no parser ambiguity.
  - `def tlv(fields: list[tuple[int, bytes]]) -> bytes` raises `ValueError` on a tag that is not
    ascending or a value over 65535 bytes.
  - `def parse_tlv(buf: bytes, required: set[int], optional: set[int] = frozenset(), max_len=4096) -> dict[int, bytes]`
    raises `TlvError(ValueError)` on every rule in the contract above.
  - `u8/u16/u64` pack and unpack helpers.
- **Verify:** `pytest test_nearby_certs.py -q -k tlv`. The tests cover round-trip, duplicate tag,
  descending tags, unknown tag, truncated length, trailing byte, and an oversized buffer.
- **Done when:** all the TLV tests pass, and `grep -E "fastapi|sqlalchemy|pydantic" nearby_ca.py`
  prints nothing.

### Task 2 — CA keys, certificates and the device-key proofs
- **Files:** `backend/nearby_ca.py`, `backend/test_nearby_certs.py`.
- **Change:**
  - **`load_ca(env=os.environ) -> CA | None`:**
    - Production reads `GOYO_NEARBY_CA_SEED` and `GOYO_NEARBY_POP_SEED` (base64, 32 bytes each), plus
      `GOYO_NEARBY_CA_KEY_ID` (default 1).
    - If they are unset and `GOYO_NEARBY_DEV_CA` is in `1/true/yes/on`, it uses fixed public dev seeds
      (`b"goyo-dev-nearby-ca-seed-32-bytes"` and its PoP twin) and logs a WARNING.
    - Otherwise it returns `None`: fail closed, the same rule as `public_docs_enabled`.
  - **`CA.issue(ed_pub, x_pub, now_s, days=14, flags=0) -> bytes`**: the certificate wire bytes.
  - **`verify_certificate(cert: bytes, ca_pubs: dict[int, bytes], now_s, grace_s=86400) -> CertInfo`**
    raises `CertError` on a bad signature, an unknown ca_key_id, a key length that is not 32, or an
    expiry beyond the grace.
  - **`CA.pop_pub`** and **`CA.verify_pop(ed_pub, x_pub, nonce, ed_sig, x_mac) -> bool`.**
    - It uses `cryptography` Ed25519 and X25519.
    - It rejects an all-zero exchange (the library's `ValueError`) and compares MACs in constant time
      (`hmac.compare_digest`).
- **Verify:** `pytest test_nearby_certs.py -q`. The tests cover:
  - issue then verify;
  - one flipped byte rejected;
  - expired past the grace rejected and within the grace accepted;
  - a PoP over someone else's `x_pub` (whose private key we lack) rejected;
  - a small-order `x_pub` rejected;
  - **no email or user id appearing in the certificate bytes**;
  - `load_ca({})` returning None.
- **Done when:** all of those pass.

### Task 3 — Evidence and link-consent verification
- **Files:** new `backend/safety_evidence.py`; new `backend/test_safety_evidence.py`.
- **Change** (pure module):
  - **`parse_envelope(wire: bytes) -> Envelope`**: domain, kind, msg_id, sent_at_ms, sender_pub,
    recipient_pub|None, handshake_hash|None, text, sig. It enforces the domain-to-field rules and
    `text ≤ 1500` UTF-8 bytes, rejects invalid UTF-8, and raises `EvidenceError` on anything else.
  - **`verify_envelope(env) -> bool`**: Ed25519 with `sender_pub`.
  - **`parse_link_consent(stmt) -> LinkConsent`** and
    **`verify_link_consent(lc, sig_lo, sig_hi) -> bool`**: both signatures must verify, and
    `key_lo < key_hi`.
- **Verify:** `pytest test_safety_evidence.py -q`. The tests cover:
  - a valid envelope;
  - tampered text, a wrong signer and the wrong domain all rejected;
  - a `GoYoReq/2` with a `recipient_pub` rejected;
  - 1501 bytes of text rejected;
  - a link consent with one forged signature rejected;
  - unsorted keys rejected.
- **Done when:** all of those pass.

### Task 4 — Shared vectors for PR 2
- **Files:** `backend/test_nearby_certs.py` (add `build_vectors()` and a test), new
  `flutter_app/test/fixtures/nearby_wire_vectors.json`.
- **Change:**
  - `build_vectors()` derives everything from fixed seeds: a certificate, a PoP transcript plus its
    `ed_sig` and `x_mac`, a message envelope, a request envelope and a link consent. Ed25519 is
    deterministic, so the output is stable.
  - The test asserts the committed JSON equals `build_vectors()`. To regenerate:
    `python -c "import test_nearby_certs as t; t.write_vectors()"`.
- **Verify:** `pytest test_nearby_certs.py -q -k vectors`.
- **Done when:** the fixture is committed and the test passes.

### Task 5 — Evidence wrapping at rest
- **Files:** `backend/key_service.py`; `backend/test_safety_evidence.py`.
- **Change:**
  - `wrap_evidence(report_id: int, raw: bytes) -> str` = `_seal(_derive("evidence", str(report_id)), raw)`.
  - `unwrap_evidence(report_id: int, wrapped: str) -> Optional[bytes]`.
  - The docstring says the wrap is bound to the report id, so a blob cannot be moved between reports.
- **Verify:** `pytest test_safety_evidence.py -q -k wrap`. The tests cover a round trip, and
  unwrapping under another report id returning None.
- **Done when:** both pass.

### Task 6 — Models
- **Files:** `backend/main.py`. The new classes go immediately before
  `_schema_lock = _begin_schema_lock(engine)` (around line 9022), so the existing second `create_all`
  creates them. Nothing goes into `_ADDITIVE_COLUMNS`.
- **Change:** the classes `NearbyDeviceKey`, `NearbyKeyChallenge`, `NearbyPreference`, `NearbyBlock`,
  `ConnectMute`, `NearbyLinkConsent`, `SafetyReport`, `SafetyEvidence`, `RiskSignal`,
  `ModerationAction` and `ModerationAppeal`, with the columns in `design.md`, plus:
  - `NearbyPreference`: `user_email` unique, `share_with_matches` (Boolean, default True),
    `excluded_match_ids` (Text, a JSON list), `updated_at`.
  - `SafetyEvidence`: a `purge_after` column (nullable ISO). It is set when the case closes, and is
    what the retention policy keys on.
  - `ModerationAction`: `reason` (shown to the person) and `internal_note` (never shown).
  - Unique constraints: `ed_pub`; `x_pub`; `(reporter_email, client_report_id)`;
    `(blocker_email, blocked_key)`; `(user_email, match_id)`; `consent_id`.
  - Indexes: `status`, `reported_email`, `reported_key`, `subject_email`.
  - Timestamps are ISO strings via `datetime.now().isoformat()`, as in `AuditLog`.
- **Verify:** `python -m py_compile main.py`, then `pytest test_schema_migrations.py -q`. The latter
  already checks that every model column exists.
- **Done when:** both are green, and the import creates the 11 tables in a fresh SQLite database.

### Task 7 — Restriction and eligibility helpers
- **Files:** `backend/main.py` (a new section header `# ── Secure Nearby & safety ──` after the
  mesh-reports route, around line 11260); new `backend/test_moderation_actions.py`.
- **Change:**
  - `_live_action(db, email, kind) -> ModerationAction | None`: not revoked, and `expires_at` either
    null or in the future.
  - `_nearby_eligible(db, email) -> tuple[bool, str]`: the user is Active, has a Connect profile, and
    has no live `nearby_restricted` or `suspended` action.
  - `_ca = nearby_ca.load_ca()` at module level.
  - DB-counted rate limiting: `_count_since(db, model, field, value, since_iso) -> int`.
- **Verify:** `pytest test_moderation_actions.py -q -k live`. The tests cover expiry in the past and in
  the future, a revoked action, a missing profile, and a suspended user.
- **Done when:** all pass.

### Task 8 — Device-key challenge and registration
- **Files:** `backend/main.py`; new `backend/test_nearby_device_keys.py`.
- **Change:**
  - **`POST /api/nearby/device-keys/challenge`:**
    - `email = bearer_email(request)`, or 401 with the `require_self` message.
    - At most 10 challenges an hour, DB-counted.
    - Stores a 32-byte nonce for 10 minutes and returns `{nonce, pop_pub}`.
    - Returns 503 when `_ca is None`.
  - **`POST /api/nearby/device-keys`** (`DeviceKeySchema`):
    - The nonce must be unused, unexpired, and issued to this caller.
    - `_ca.verify_pop`.
    - Eligible, or 403 with the reason.
    - An `ed_pub` or `x_pub` already registered to another account gets 409; re-registering the
      caller's own key is idempotent and returns a fresh certificate.
    - At most 3 new keys per 7 days, or 429 naming the date.
    - Over 3 active keys, the oldest is revoked.
    - Returns `{key_id, certificate (b64), expires_at}`.
    - Audits `nearby_key_register` (target email; the detail is the first 8 hex characters of
      `ed_pub`).
- **Verify:** `pytest test_nearby_device_keys.py -q`. The tests cover:
  - the happy path;
  - a reused nonce;
  - another account's nonce;
  - a bad `ed_sig`;
  - a bad `x_mac`;
  - an `x_pub` already owned by someone else (409);
  - the fourth key in a week (429);
  - a fourth active key revoking the oldest;
  - a restricted user (403);
  - CA missing (503).
- **Done when:** all pass.

### Task 9 — Certificate renewal and revoking a key
- **Files:** `backend/main.py`; `backend/test_nearby_device_keys.py`.
- **Change:**
  - **`GET /api/nearby/certificate?key_id=`:** the key must be the caller's and active, and the caller
    eligible; otherwise 403 `{"detail": "...", "reason": "restricted" | "revoked" | "ineligible"}`.
    It sets `last_cert_at`.
  - **`DELETE /api/nearby/device-keys/{key_id}`:** the caller's own key only, and only sets
    `revoked_at`.
- **Verify:** `pytest test_nearby_device_keys.py -q -k "renew or revoke"`. The tests cover renewal,
  another person's key (404), a revoked key (403), and a restriction stopping renewal.
- **Done when:** all pass.

### Task 10 — Preferences and match keys
- **Files:** `backend/main.py`; new `backend/test_nearby_sync.py`.
- **Change:**
  - **`GET` and `PUT /api/nearby/preferences`:** `{share_with_matches, excluded_match_ids}`. The ids
    are validated as the caller's own matches.
  - **`GET /api/nearby/match-keys`:** for each `ConnectMatch` of the caller, it skips:
    - the other person when blocked either way (`_blocked_emails`);
    - the other person when `share_with_matches` is false, or when they excluded this match;
    - a shadowbanned other person.
    It returns `{matches: [{match_id, public_id, keys: [{ed_pub, x_pub}]}]}` with active keys only,
    and never an email.
- **Verify:** `pytest test_nearby_sync.py -q -k "match_keys or preferences"`. The tests cover a block
  hiding the keys, an opt-out, a per-match exclusion, revoked keys omitted, and no `@` anywhere in the
  response body.
- **Done when:** all pass.

### Task 11 — Block sync
- **Files:** `backend/main.py`; new `backend/test_nearby_blocks.py`.
- **Change:**
  - **`POST /api/nearby/blocks`** `{blocks: [{key, created_at}], signals: [...]?}`, at most 50 per
    call.
    - It upserts `NearbyBlock` (idempotent).
    - It resolves the key through `NearbyDeviceKey`, revoked keys included. When the key belongs to an
      account other than the caller, it also inserts a `ConnectBlock` (idempotent), so the block
      covers Connect too.
    - Signals are stored as `RiskSignal` rows. The `kind` vocabulary is fixed: `duplicate_messages`,
      `rate_limited`, `link_warning`, `money_request`, `code_request`, `malformed_packets`. `count`
      is capped at 1000.
  - **`DELETE /api/nearby/blocks`** `{key}` removes the `NearbyBlock` only. The doc says the Connect
    block stays until it is undone in Connect.
  - **`GET /api/nearby/blocks`** returns `{keys}`: the caller's blocked keys, plus every active key of
    each resolved blocked account, base64 only.
- **Verify:** `pytest test_nearby_blocks.py -q`. The tests cover idempotent replays, a `ConnectBlock`
  being created, the expansion to a blocked account's new key, an unknown key stored without an
  account, a bad signal kind dropped, and cap enforcement.
- **Done when:** all pass.

### Task 12 — Connect mutes
- **Files:** `backend/main.py` (the routes, plus `_push_to_devices` at around line 8918); new
  `backend/test_connect_mutes.py`.
- **Change:**
  - **`PUT /api/connect/mutes/{match_id}`** `{until?: iso}` and
    **`DELETE /api/connect/mutes/{match_id}`**. Both go through `_match_or_403`.
  - In `_push_to_devices`: when `kind == "message"` and `payload.get("match_id")`, drop from `wanted`
    every email with a live mute on that match. The query sits inside the existing try.
  - The bell row and the WS message are unchanged, because mute silences notifications only.
- **Verify:** `pytest test_connect_mutes.py -q test_push.py -q`. The tests cover:
  - a muted match not pushing, by calling `_push_to_devices` with a fake `_PUSH_SENDER`;
  - an expired mute pushing;
  - other matches pushing;
  - a non-member getting 403.
- **Done when:** all pass, and `test_push.py` stays green.

### Task 13 — Nearby reports and evidence
- **Files:** `backend/main.py`; new `backend/test_safety_reports.py`.
- **Change:** **`POST /api/nearby/reports`**, with:
  - **Input limits:**
    - `reason` must be in `{harassment, spam, impersonation, suspicious, threats, other}`.
    - `note` is at most 500 characters after `sanitize_text`.
    - `context` must be in `{request, chat, profile}`.
    - `captured_at` is clamped to between now − 30 days and now + 5 minutes.
    - At most 10 evidence items, each at most 4096 base64-decoded bytes.
  - **Idempotency:** on `(reporter, client_report_id)`. A replay returns the same body.
  - **Rate limits:** 10 reports per 24 h per reporter, DB-counted, else 429; and at most 3 open
    reports per reporter about the same key.
  - **Per evidence item:**
    - `parse_envelope` and `verify_envelope`.
    - `sig_valid` requires a valid signature **and** `sender_pub == reported_key`.
    - `recipient_bound` is true only when `recipient_pub` is one of the reporter's registered keys.
    - It is stored wrapped with `wrap_evidence(report.id, wire)`.
  - **Subject:** `reported_email` is resolved from `NearbyDeviceKey`.
  - `evidence_verified` = any item has `sig_valid` and `recipient_bound`.
  - **Audit:** `nearby_report` (the target is the report id, never text).
  - **Response:** `{report_id, status: "received", evidence_verified}`.
  - **`GET /api/nearby/reports/mine`:** `[{report_id, client_report_id, created_at, status}]`, where
    the status is one of `Received`, `Under review`, `Reviewed — action taken`, `Reviewed — no action`.
    It never names the other person or the action.
- **Verify:** `pytest test_safety_reports.py -q`. The tests cover:
  - a valid report;
  - forged evidence giving `sig_valid` false;
  - evidence from a third party's key giving false;
  - a replay giving the same id;
  - the eleventh report in a day (429);
  - oversized evidence (422);
  - an unknown reason (422);
  - `mine` showing only the caller's reports;
  - no evidence text in `audit_logs`.
- **Done when:** all pass.

### Task 14 — Legacy and Connect reports feed one queue
- **Files:** `backend/main.py` (`create_mesh_report` around line 11217, `connect_report` around line
  11175, `connect_report_message` around line 10183); `backend/test_safety_reports.py`.
- **Change:**
  - **Legacy mesh reports:** after the existing `MeshReport` insert, add a `SafetyReport` with
    `source="nearby_legacy"`, `reported_key=node_id`, the reason mapped to the nearest vocabulary word
    (`other` when unknown), and the message text stored as one `SafetyEvidence` with
    `sig_valid=False`.
  - **Connect reports:** `connect_report` and `connect_report_message` add a `SafetyReport` with
    `source="connect"` and the resolved `reported_email`. The quoted text in `report-message` becomes
    unverified evidence.
  - The responses stay byte-for-byte the same: `{"status":"received"}`.
- **Verify:** `pytest test_safety_reports.py -q -k legacy test_connect_limits.py -q`.
- **Done when:** the old tests are green, and each legacy route produces exactly one `SafetyReport`
  (or none on its idempotent or throttled paths).

### Task 15 — Extract `_create_match` and add link consents
- **Files:** `backend/main.py` (`connect_swipe` around lines 10293–10320); new
  `backend/test_nearby_link_consent.py`.
- **Change:**
  - **Extract:** move the "create the match + bell rows + push + WS" block into
    `async def _create_match(db, email_x, prof_x, email_y, prof_y) -> ConnectMatch`. It keeps the
    sorted `user_a`/`user_b` and returns an existing match unchanged. `connect_swipe` calls it, with no
    other behavioural change.
  - **`POST /api/nearby/link-consents`:**
    - `verify_link_consent`.
    - The caller must own `key_lo` or `key_hi`, through an active `NearbyDeviceKey`, else 403.
    - `consent_id` is unique (a replay returns the stored result).
    - `expires_at` must be in the future and at most 72 h after `created_at`.
    - Both keys must resolve to two different accounts.
    - Refused when there is a block either way, or a live `nearby_restricted` or `connect_restricted`
      action on either side: `{status: "not_linked"}`.
    - A shadowbanned account on either side: the same silent `not_linked`.
    - Either side missing a Connect profile: `{status: "pending", detail: "Needs a traveller card"}`.
    - Otherwise `_create_match` → `{status: "linked", match_id, public_id}`, where `public_id` is the
      other person's.
- **Verify:** `pytest test_nearby_link_consent.py -q test_connect_limits.py -q`. The tests cover:
  - linked;
  - a replay;
  - one forged signature;
  - an uploader who signed neither;
  - an expired consent;
  - an existing block;
  - a restricted account;
  - a shadowbanned account (silent);
  - a missing card;
  - the match bell row being created exactly as by a swipe.
- **Done when:** all pass, and the swipe tests stay green.

### Task 16 — Enforce restrictions on Connect write paths
- **Files:** `backend/main.py`:
  - `connect_swipe`, for like and star;
  - `POST /api/connect/intro` (around line 10357);
  - the chat send route (around line 10953);
  - the discovery and search queries, which exclude subjects with a live `connect_restricted`;
  - `backend/test_moderation_actions.py`.
- **Change:**
  - A live `connect_restricted` action, or a `suspended` one (which is already refused by token
    version), gets 403 `"Your account can't do this right now. Open Account → Safety for details."`.
  - Reading stays allowed.
  - One helper, `_refuse_if_restricted(db, email, kind)`, does the check.
- **Verify:** `pytest test_moderation_actions.py -q test_connect_limits.py -q`.
- **Done when:** a restricted user gets 403 on all three sends, is absent from another user's deck,
  and every existing Connect test is green.

### Task 17 — User view of restrictions, and appeals
- **Files:** `backend/main.py`; new `backend/test_moderation_appeals.py`.
- **Change:**
  - **`GET /api/moderation/restrictions`:**
    `[{action_id, kind, reason, created_at, expires_at, appeal: {status, created_at, decided_at, decision_note} | null}]`,
    live actions only, never `internal_note`.
  - **`POST /api/moderation/appeals`** `{action_id, text ≤ 1000}`:
    - the action must be the caller's own and live;
    - one appeal per action ever, a 409 after that;
    - audits `moderation_appeal_filed`.
- **Verify:** `pytest test_moderation_appeals.py -q -k user`. The tests cover:
  - only the caller's own actions being listed;
  - `internal_note` absent;
  - a second appeal (409);
  - another person's action (404);
  - an expired action (404).
- **Done when:** all pass.

### Task 18 — Admin: reports queue, detail and evidence
- **Files:** `backend/main.py`; `backend/test_safety_reports.py`.
- **Change:** all under `/api/admin/safety/` (covered by `AccessGuardMiddleware`, with the actor from
  `admin_actor`).
  - **`GET reports`:**
    - Filters: `status`, `source`, `reason`, `verified`, `q` (matching email or key prefix).
    - Paging: `page`, `page_size` ≤ 100.
    - Returns `{items, total, page, page_size, counts}`. `counts` is per status, over the whole
      table.
    - Items carry `reporter` masked (`a***@domain`) and the full `reported_email`, because the admin
      needs it.
  - **`GET reports/{id}`:**
    - `{report, evidence: [{id, kind, sent_at, sig_valid, recipient_bound}]}`, with no text.
    - `subject`:
      - distinct reporters at 30 and 90 days;
      - verified evidence count;
      - signal counts by kind;
      - previous actions;
      - open appeals.
  - **`PATCH reports/{id}`** `{status?, assigned_to?, resolution?}`:
    - Closing (Actioned or Dismissed) sets `resolved_at` and each evidence row's `purge_after`:
      - Dismissed → resolved + 90 d.
      - Actioned → max(resolved + 90 d, the latest linked action's `expires_at` + 30 d), capped at
        resolved + 365 d. A permanent action gives resolved + 365 d.
    - Audits `safety_report_update`.
  - **`POST evidence/{report_id}/view`** `{reason ≥ 10 characters}` → decrypted
    `[{sent_at, kind, text, sig_valid, recipient_bound}]`. It audits `evidence_view` with severity
    `warning`; the detail is the report id plus the reason, and never any text.
- **Verify:** `pytest test_safety_reports.py -q -k admin`. The tests cover:
  - a non-admin getting 401/403;
  - filters and counts;
  - the mask;
  - evidence text absent from the detail;
  - a short view reason (422);
  - the view writing one audit row with no text;
  - `purge_after` set on close.
- **Done when:** all pass.

### Task 19 — Admin: actions and appeals
- **Files:** `backend/main.py`; `backend/test_moderation_actions.py`;
  `backend/test_moderation_appeals.py`.
- **Change:**
  - **`GET actions?subject=&live=`.**
  - **`POST actions`** `{subject_email, kind, category, reason, internal_note?, duration_days?, report_ids?}`:
    - `reason` is required, at least 10 characters.
    - A `suspended` action on an Admin is refused.
    - `suspended` sets `User.status="Suspended"` and calls `_bump_token_version`. This is the same
      path as `update_user_status`, so the shared lines are factored into
      `_set_user_status(db, user, status)`.
    - Linked reports are set to Actioned.
    - Audits `moderation_action_issue` (severity `warning`).
  - **`POST actions/{id}/revoke`** `{reason}`: sets `revoked_*`. A `suspended` action restores
    `Active`, but only when no other live suspension remains. Audited.
  - **`GET appeals?status=`.**
  - **`PATCH appeals/{id}`** `{status: Upheld|Overturned, decision_note}`. Overturned revokes the
    action with the reason `"appeal overturned"`. The response carries
    `same_admin: bool` (the decider issued the action), so the UI can warn. Audited.
- **Verify:** `pytest test_moderation_actions.py test_moderation_appeals.py -q`. The tests cover:
  - suspending, then revoking, restoring Active;
  - two suspensions with one revoked staying Suspended;
  - Admin protection;
  - an overturned appeal revoking the action;
  - non-admins refused;
  - audit rows.
- **Done when:** all pass, and the `update_user_status` tests in `test_app_security.py` stay green.

### Task 20 — Retention and purge
- **Files:** `backend/retention.py`; `backend/main.py` (`purge_personal_data` around line 6882);
  `backend/test_retention.py`.
- **Change:**
  - **New policies:**

    | Table | `age_field` | Removed after | Also |
    |---|---|---|---|
    | `nearby_key_challenges` | `created_at` | 24 h | |
    | `safety_evidence` | `purge_after` | immediately (`max_age_hours=0`) | only rows where `purge_after` is set |
    | `risk_signals` | `created_at` | 180 d | |
    | `nearby_device_keys` | `revoked_at` | 365 d | only revoked rows |
    | `nearby_link_consents` | `expires_at` | 30 d | |
    | `safety_reports` | `resolved_at` | 730 d | only closed rows; cascade deletes their evidence |

    Each policy carries a `why`.
  - **Purge.** The rows are deleted when they are the person's own, or about them:
    - device keys, challenges, preferences;
    - Nearby blocks, either way;
    - mutes and link consents;
    - safety reports about them, with their evidence;
    - their actions and appeals.

    Their own reports keep their substance: `reporter_email` → `ANONYMOUS_ACTOR`.
- **Verify:** `pytest test_retention.py -q`. The tests cover:
  - evidence with `purge_after` in the past going;
  - an open report's evidence staying;
  - revoked keys going after 365 d and active keys staying;
  - purge leaving no row that holds the email.
- **Done when:** all pass.

### Task 21 — Config and CI
- **Files:** `backend/.env.example`; `backend/dev_sqlite.py`; `.github/workflows/ci-backend.yml`.
- **Change:**
  - `.env.example`: add `GOYO_NEARBY_CA_SEED`, `GOYO_NEARBY_POP_SEED` and `GOYO_NEARBY_CA_KEY_ID`, with
    a `python -c` one-liner that generates the seeds and a warning that the CA public key is pinned in
    the app.
  - `dev_sqlite.py`: set `GOYO_NEARBY_DEV_CA=1`.
  - `ci-backend.yml`:
    - Add `GOYO_NEARBY_DEV_CA: '1'` to the env.
    - Add the new test files to the explicit list: `test_nearby_certs.py`, `test_safety_evidence.py`,
      `test_nearby_device_keys.py`, `test_nearby_sync.py`, `test_nearby_blocks.py`,
      `test_connect_mutes.py`, `test_safety_reports.py`, `test_nearby_link_consent.py`,
      `test_moderation_actions.py`, `test_moderation_appeals.py`.
- **Verify:** the full baseline command with the new list.
- **Done when:** the result is green, and the count is 1046 plus the new tests, with nothing newly
  skipped.

## Admin dashboard tasks

`anthropic-skills:apple-design` does not apply here: the dashboard has its own `index.css` system, and
the new page reuses its classes as they are.

### Task 22 — API client
- **Files:** `admin_dashboard/src/api.ts`.
- **Change:**
  - Types: `SafetyReport`, `SafetyReportDetail`, `SafetyEvidenceItem`, `ModerationAction` and
    `ModerationAppeal`, plus the `SAFETY_STATUSES`, `SAFETY_REASONS` and `ACTION_KINDS` constants.
  - Calls: `safetyReports(query)`, `safetyReport(id)`, `updateSafetyReport(id, patch)`,
    `viewEvidence(id, reason)`, `moderationActions(query)`, `issueAction(body)`,
    `revokeAction(id, reason)`, `appeals(query)` and `decideAppeal(id, body)`.
  - All list calls go through `queryString`.
- **Verify:** `npm run build`.
- **Done when:** it compiles.

### Task 23 — Safety page: the reports queue
- **Files:** new `admin_dashboard/src/pages/Safety.tsx`; `src/nav.tsx` (an entry at `/safety` named
  "Safety", with the lucide `ShieldAlert` icon, group Content); `src/App.tsx` (the route).
- **Change:**
  - Tabs: Reports, Appeals, Actions.
  - The Reports tab reuses Feedback's patterns:
    - `requestSeq` to drop stale responses;
    - a 300 ms debounced search;
    - `.seg` status counts;
    - source, reason and verified filters;
    - `.pagination` with 25 rows;
    - `LoadError` with a retry.
  - Each row shows: created, source badge, reason, reporter (masked), subject, a
    "Verified evidence" badge, status and assignee.
- **Verify:** `npm run lint && npm run build`.
- **Done when:** both are clean.

### Task 24 — Safety page: report detail, evidence and actions
- **Files:** `admin_dashboard/src/pages/Safety.tsx`.
- **Change:**
  - The detail opens in `components/Modal.tsx` at 720 px.
  - **Allegation:** the reason, note, context, `captured_at`, and the evidence list (signature
    badges, no text).
  - **"View evidence":**
    - a reason input (at least 10 characters), then the decrypted messages, shown as plain text
      (never `dangerouslySetInnerHTML`, never linkified);
    - the line "This view is recorded in the audit log".
  - **Subject panel:** the repeat-offender counts, previous actions, and the open appeal.
  - **Actions:**
    - Status and assignee, saved through PATCH.
    - An "Issue action" form: kind, category, a reason shown to the person, an internal note, a
      duration, and a confirmation for `suspended`.
    - The copy: "Takes effect when their phone next connects; other phones stop trusting their
      certificate by <expiry> at the latest."
- **Verify:** `npm run lint && npm run build`.
- **Done when:** both are clean.

### Task 25 — Safety page: appeals and actions tabs
- **Files:** `admin_dashboard/src/pages/Safety.tsx`.
- **Change:**
  - **Appeals:** a list filtered by status. Its detail shows the action, the appeal text and the
    Uphold/Overturn buttons with a decision note. When `same_admin` is true it warns "You issued this
    action — a second reviewer is fairer".
  - **Actions:** live and expired filters, and Revoke with a reason.
- **Verify:** `npm run lint && npm run build`.
- **Done when:** both are clean.

## Finish

### Task 26 — Runtime check against a local backend
- Start `dev_sqlite.py` on port 8000, after killing any orphaned `python.exe` on it.
- With a throwaway `@goyo.test` user and Python `cryptography` generating keys in a scratch script
  (in the scratchpad, never committed), walk this flow:
  1. challenge
  2. register
  3. certificate
  4. a report carrying one signed and one forged evidence item
  5. admin list
  6. admin evidence view
  7. action
  8. the user's restrictions
  9. appeal
  10. decide
- Confirm the audit rows through `GET /api/admin/audit`.
- **Done when:** every step returns the expected status, and the audit holds `evidence_view` with no
  message text.

### Task 27 — Admin UI check
- Drive the Safety page with puppeteer-core and the installed Chrome against that backend: the queue,
  the detail, evidence view, issue action and an appeal decision.
- **Done when:** screenshots show each state, and the console has no errors.

### Task 28 — Review gate, then the PR
- Run `/code-review high` and `/security-review`, and write `review.md` grouped by severity. Any
  critical finding blocks.
- Re-run the full baseline.
- Push, then `gh pr create`. The PR body says it **deploys before the app update**, and that
  `GOYO_NEARBY_CA_SEED` and `GOYO_NEARBY_POP_SEED` must be set in production before PR 2 ships (until
  then, certificate issue answers 503 and nothing else changes).
- Bind the PR.
