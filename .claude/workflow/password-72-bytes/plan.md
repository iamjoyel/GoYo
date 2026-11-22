# Password 72-byte limit — plan

Baseline (phase 2): see the "Baseline" line at the bottom, recorded before any change.

### Task 1 — failing tests
- **Files:** `backend/test_password_length.py` (new), `.github/workflows/ci-backend.yml`
- **Change:** tests against the real bcrypt: the installed bcrypt refuses 73
  bytes; `POST /api/admin/users` and `POST /api/auth/reset-password` answer 400
  for a 73-byte ASCII password and for 25 × "€" (75 bytes, 25 characters), with
  the same detail, and write nothing; exactly 72 bytes (ASCII and 24 × "€")
  is accepted and then signs in; a >72-byte login attempt is a 401, not a 500.
  Register the file in the workflow's pytest list.
- **Verify:** `pytest test_password_length.py` → the route tests fail (500s).
- **Done when:** red is pasted.

### Task 2 — the guard
- **Files:** `backend/main.py` next to `get_password_hash` (~line 156), `register_user` (~3233), `reset_password` (~3588)
- **Change:** `PASSWORD_MAX_BYTES = 72`, `PASSWORD_TOO_LONG` detail, `require_password_fits(password)` raising 400 on `len(password.encode("utf-8")) > 72`; call it after each route's 6-character check.
- **Verify:** `pytest test_password_length.py test_auth_hardening.py test_admin_create_user.py` → all pass.
- **Done when:** green, then the full CI list matches the baseline.
