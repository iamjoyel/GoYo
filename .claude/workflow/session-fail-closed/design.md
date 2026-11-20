# Session revocation fails closed — design

## Problem
`_current_token_version` answered `-1` when the database read failed and no
cache entry existed (stale entries were also accepted), and
`decode_session_token` then skipped the version comparison. During a database
blip a revoked but unexpired token (a signed-out phone, a suspended account, a
password changed against a thief) was accepted on every protected route, the
admin API, `/api/auth/refresh` and the Connect socket.

## Approach
The lookup returns an explicit result, `TokenVersionLookup(state, version)`
with `state` one of `ok`, `missing` (no users row) or `unavailable` (the read
failed and no entry younger than `_TV_TTL_S` vouches for it). The database
read is split into `_read_token_version` so tests can force it to raise.

- `ok` + matching `tv` → the email, as before.
- `ok` + mismatched `tv`, or `missing` → `None` → 401, as before (a missing
  account used to read as version 0 and pass the decode; it no longer does).
- `unavailable` → `decode_session_token` raises `SessionCheckUnavailable`, an
  `HTTPException` subclass (503, `{"detail": ...}`, `Retry-After`). Routes get
  it from FastAPI's handler with no change; the two `BaseHTTPMiddleware`
  guards (Ownership, Access) catch it and answer the same 503 themselves. The
  admin guard's own role read and refresh's own `FOR UPDATE` read answer the
  same 503 when they fail, instead of a 500.
- The Connect socket **pauses**: a token that cannot be checked (at the first
  frame or at a `WS_RECHECK_S` re-check) is unregistered, so nothing is
  delivered, but the socket stays open and the next check that succeeds
  registers it again (or closes it 1008 if it turned out revoked). Closing
  with 1013 was the first version; review showed `ConnectService` resets its
  backoff once a socket opens, so a close would bring every phone back every
  5 s for the whole outage, each reconnect another database read. The check
  now runs in `asyncio.to_thread` so a hung pooler cannot stall the loop.
- A fresh cache entry (inside `_TV_TTL_S`) never touches the database, so a
  live session keeps working through a blip exactly as today. A stale entry is
  no longer trusted when the read fails (the owner's rule: "cache entry has
  expired" → 503).
- `missing` is not cached: it is rare (needs a validly signed token), and a
  cached miss could refuse a re-created account for 30 s.

Rejected: a separate `optional_bearer_email` that degrades to "guest" on
unavailable for the optional-auth routes (photos, hours, trailheads, planner,
feedback, `_ration`). Every one of them reads the database anyway, so in a real
outage they fail regardless; one rule everywhere is simpler to audit.

## Scope
In: `_current_token_version`, `_read_token_version` (new),
`SessionCheckUnavailable` (new), `decode_session_token`,
`_log_session_refusal`, `OwnershipGuardMiddleware.dispatch`,
`AccessGuardMiddleware.dispatch`, `connect_websocket`, `_socket_session_live` (new), `refresh_session`'s row
read. New test file; four existing tests minted tokens for accounts with no
users row and now create the row (or expect the 401).
Out: re-reading the row when a token's `tv` is above the cached version
(the logout re-issue on another worker; noted as a follow-up), mapping other
database errors in routes to 503, the app's socket backoff reset.

## Touched surfaces
backend/main.py, backend/test_session_fail_closed.py,
.github/workflows/ci-backend.yml. No app change: the app ends a session only
on a 401 (`SessionGuard`, `passkeyVerdictFor`, `secure_http`), the admin panel
only on a 401, and the Connect socket reconnects on any close.

## Data & API changes
No schema change. New response: 503 `{"detail": "..."}` + `Retry-After: 5`
on any route that checks a session, when the check cannot be made. No new socket close code (paused
sockets stay open, unregistered).

## Risks & unknowns
- A real DB outage now shows as 503 on protected routes for accounts whose
  cache entry is older than 30 s, instead of letting the token through. Those
  routes read the database anyway, so users see a failure either way.
- A token for an account with no users row now 401s at decode instead of at
  the route. Any test or flow minting tokens for row-less emails changes.
