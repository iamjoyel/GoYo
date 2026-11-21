# Session revocation fails closed — plan

Gates 1 and 3 were taken from the brief the parent session gave (owner's
report, verbatim, plus a numbered "what done looks like"); no further owner
questions changed the design.

## Baseline (worktree at a9140c1, before any change)
`pytest <ci-backend.yml list> -x`: 1282 passed, 10 skipped, then stopped at
`test_r2_client.py::test_config_checksums_only_when_required` (TypeError) —
one of the two R2 failures that are known locally (CI passes them).

### Task 1 — split the database read out of the lookup
- **Files:** backend/main.py `_current_token_version` (~2421)
- **Change:** new `_read_token_version(email) -> Optional[int]` (None = no row,
  raises on DB error); `_current_token_version` calls it. No behaviour change.
- **Verify:** `pytest test_session_fail_closed.py` red for the right reason
  (revoked token + DB down → 200).

### Task 2 — explicit lookup result and the 503
- **Files:** backend/main.py `TokenVersionLookup`, `SessionCheckUnavailable`,
  `session_unavailable_response` (new), `_current_token_version`,
  `decode_session_token`, `_log_session_refusal`
- **Change:** OK / MISSING / UNAVAILABLE; decode returns None on MISSING or a
  mismatch, raises the 503 on UNAVAILABLE. Stale cache never vouches; misses
  are not cached.

### Task 3 — middlewares and socket
- **Files:** `OwnershipGuardMiddleware.dispatch`, `AccessGuardMiddleware.dispatch`,
  `connect_websocket` (first frame and the WS_RECHECK_S re-check)
- **Change:** catch `SessionCheckUnavailable` → `session_unavailable_response()`;
  socket closes 1013 after unregistering.
- **Verify:** `pytest test_session_fail_closed.py` → 16 passed.

### Task 4 — register and run CI list
- **Files:** .github/workflows/ci-backend.yml (after test_session_refresh.py)
- **Verify:** full CI list; only the known local R2 failures.

### Task 5 — app check (no change expected)
- `SessionGuard._verify/renewIfDue` end only on 401; `passkeyVerdictFor` keeps
  on anything but 401/404 "User not found"; `classifyStatus` maps 503 to
  `server`; `ConnectService` reconnects on any close. Admin panel signs out on
  401 only (`admin_dashboard/src/api.ts`).
