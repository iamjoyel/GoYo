# Connect chat key race — plan

Design and plan approved through the brief from the session that started this
one (the task named the fix shape, the lock pattern, and the test style).
Phase-4 subagents are not used: the change is one function and one helper.

## Baseline (phase 2)
Worktree `.worktrees/chat-key-race`, branch `fix/chat-key-race` from
origin/main dfeb003. `python -m py_compile main.py` OK. CI pytest list with
SQLite + blanked R2/Resend env: see "Baseline result" below.

### Task 1 — failing tests
- **Files:** `backend/test_chat_key_races.py` (new)
- **Change:** hermetic tests (first request writes the same key for both
  sides; a forced interleaving where the other side mints between our check
  and our insert still ends with one key; an existing one-sided row is reused
  untouched) and a postgres-only barrier race over many fresh matches.
- **Verify:** `pytest test_chat_key_races.py` → the hermetic ones fail on main.

### Task 2 — the fix
- **Files:** `backend/main.py` key custody block (`connect_chat_key`, new
  `_lock_chat_key`, `_existing_master_key`)
- **Verify:** `pytest test_chat_key_races.py test_connect_limits.py` green.

### Task 3 — CI list
- **Files:** `.github/workflows/ci-backend.yml` — add `test_chat_key_races.py`
  after `test_coin_races.py`.
- **Verify:** full CI list locally; only the known R2 failures.
