# Password 72-byte limit — review

`/code-review medium` over `main...fix/password-72-bytes`, 2026-11-21.

| Severity | Finding | Outcome |
|---|---|---|
| Critical | none | — |
| Major | none | — |
| Minor (pre-existing) | `backend/seed_admin.py:40`: a `GOYO_ADMIN_PASSWORD` over 72 bytes crashes the seed script with bcrypt's ValueError | Left alone. Only an operator running the script by hand can hit it, and the default is a 24-byte token. Out of scope. |
| Nit | the 400 detail talks about bytes | Kept. A character count would be wrong for multi-byte input, and the message says accents and emoji count for more. |

Other `get_password_hash(` callers checked: the random OAuth filler (64 hex),
the 6-digit login and signup codes, and the sample-seed constants. None of them
takes a person's input, and none can pass 72 bytes.

Baseline before the change: 2074 passed, 10 skipped, 2 failed (the two known
local R2 failures in `test_r2_client.py`).
