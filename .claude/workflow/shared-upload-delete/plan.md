# Shared upload deleted by one of its owners — plan

## Baseline (worktree `.worktrees/shared-upload-delete`, branch `fix/shared-upload-delete`, from `0d70600`)

`python -m py_compile main.py` OK. CI's explicit pytest list (ci-backend.yml), run with
`GOYO_DATABASE_URL=sqlite:///./_ci.db GOYO_SEED_SAMPLE=0`: **841 passed, 8 skipped** (the
skipped are Postgres-only tests that run in CI's postgres:16 service). No failures.

Built inline, test-first. The fix is about 30 lines, and the user asked last session for inline
work unless they ask for agents.

### Task 1 — RED: regression tests for a shared upload
- **Files:** `backend/test_image_variants.py` (append a section)
- **Change:** five tests that call the route functions directly with a `SessionLocal()`:
  1. Delete a highlight built from a place: the place's file and its derivatives are kept.
  2. Update that highlight with a new upload: the place's file is kept.
  3. Replace the place's image while a highlight shares it: the shared file is kept.
  4. Delete the place while a highlight shares it: kept. Then delete the highlight: removed.
  5. Delete a highlight with its own unshared upload: removed.
- **Verify:** `pytest test_image_variants.py -q`. Tests 1–4 fail and test 5 passes on the old code.
- **Done when:** the failures are pasted and are about missing files, not set-up errors.

### Task 2 — GREEN: `_upload_in_use` + `release_upload`
- **Files:** `backend/main.py`, after `delete_upload` (~line 398)
- **Change:** `_upload_in_use(db, url) -> bool` checks Place, Highlight, Destination,
  User.profile_image_url, ConnectProfile (main, profile, traveler), VisitPhoto, and the
  AppConfig `hero_image`. `release_upload(db, url)` returns early for a non-`/uploads/` value,
  skips when the path is in use, and otherwise calls `delete_upload`. A lookup that throws keeps
  the file (degrade, never fail: an orphan is cheaper than a lost photo).
- **Verify:** `python -m py_compile main.py`
- **Done when:** it compiles.

### Task 3 — GREEN: route the six content-admin deletes through it
- **Files:** `backend/main.py`: `update_highlight` (~3279), `delete_highlight` (~3290),
  `update_destination` (~3325), `delete_destination` (~3336), `update_admin_place` (~6522),
  `delete_admin_place` (~6540, plus the visit-photo loop ~6542)
- **Change:** `delete_upload(x)` becomes `release_upload(db, x)`. Nothing else changes.
- **Verify:** `pytest test_image_variants.py -q`, then the full CI list.
- **Done when:** all five new tests pass and the CI list is 841 + 5 passed, 8 skipped.

### Task 4 — Docs
- **Files:** `CODEBASE_MAP.md` (gotchas)
- **Change:** one line about the shared-upload rule.
- **Done when:** committed.
