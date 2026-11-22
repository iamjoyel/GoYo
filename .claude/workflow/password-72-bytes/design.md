# Password 72-byte limit — design

## Problem
bcrypt 5.0.0 (pinned since the first commit) raises
`ValueError: password cannot be longer than 72 bytes` instead of truncating.
`get_password_hash` calls `bcrypt.hashpw` directly, and two routes feed it a
user-supplied password with only a 6-character floor: `POST /api/admin/users`
(`register_user`) and `POST /api/auth/reset-password` (`reset_password`). A
password over 72 UTF-8 bytes therefore comes back as a 500 rather than a reason
the person can act on. Multi-byte text hits the limit sooner: 25 copies of a
3-byte character is 25 characters but 75 bytes.

## Approach
Refuse it up front with a 400. One helper, `require_password_fits(password)`,
sits next to `get_password_hash`, counts `len(password.encode("utf-8"))`, and
raises `HTTPException(400, PASSWORD_TOO_LONG)` above `PASSWORD_MAX_BYTES = 72`.
Both routes call it right after their existing 6-character check, so the two
messages read the same way and the cheap checks still run before any database
work (and, on reset, before the current password is checked).

Rejected: pre-hashing (SHA-256 then bcrypt). It changes what every stored hash
means, so every existing hash would need a dual-verify path and a migration
story, for passwords nobody can set today anyway. Silent truncation: two
different passwords would become the same password.

Login side: `verify_password` already turns bcrypt's `ValueError` into False.
Because bcrypt has always been 5.0.0 here, no stored hash was ever made from a
>72-byte password (the hash call would have raised first), so returning False
for one is the correct answer, not a lockout. Unchanged.

## Scope
In: the helper, the two route calls, tests.
Out: `_email_change_secret` and the email-change routes (PR #92 handles its
own 72-byte case); the fixed-input callers (random OAuth filler, the 6-digit
codes, the sample seed passwords, `seed_admin.py`'s env or 24-byte token),
which can never exceed 72 bytes.

## Touched surfaces
backend only: `backend/main.py`, new `backend/test_password_length.py`,
`.github/workflows/ci-backend.yml` (register the test file).

## Data & API changes
No schema change. Both routes gain a 400 with detail
"Password must be at most 72 bytes — fewer characters if it uses accents or
emoji" for an over-long password. Nothing that worked before changes.

## Risks & unknowns
The admin panel and the app show the server's `detail`, so the message must be
readable to a person. The app's own password fields have no matching client
cap, which is fine: the server answer is now a 400 with a reason.
