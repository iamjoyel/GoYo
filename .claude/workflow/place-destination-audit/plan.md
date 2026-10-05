# Place & destination audit trail — plan

## Baseline (worktree `.worktrees/place-destination-audit`, branch `feat/place-destination-audit`, from `adb2b23`)

`py_compile` OK. CI explicit list with `GOYO_DATABASE_URL=sqlite:///./_ci.db GOYO_SEED_SAMPLE=0`:
**858 passed, 8 skipped** (the skipped are Postgres-only). Built inline, test-first.

### Task 1 — RED: tests over HTTP in `backend/test_admin_audit_filter.py`
- **Places:**
  - create detail `#id · lat, lon · image`
  - a partial edit naming only the changed fields
  - an untouched re-save reading `no changes`, through the dashboard's payload shape (`''`
    for empty text)
  - delete as a warning with its visit-photo and rating counts
  - an admin edit that keeps the traveller's `created_by`
- **Destinations:** create, update and delete.
- **Missing ids:** deleting a missing place or destination is a 404 and writes nothing.
- **Verify:** `pytest test_admin_audit_filter.py -q`. The new tests fail and the #17 ones pass.

### Task 2 — GREEN: `_audit_changes` + highlight refactor
- **Files:** `backend/main.py`, highlight helper block
- **Change:** a generic `_audit_changes(row_id, before, after, fields)`. `_highlight_changes`
  delegates to it with the same output.
- **Verify:** `pytest test_admin_audit_filter.py -k highlight`. The #17 tests stay green.

### Task 3 — GREEN: audit the six routes + keep `created_by`
- **Files:** `backend/main.py`: destinations CRUD (~3412) and admin places (~6597–6660)
- **Change:**
  - `actor` dependency on all six routes.
  - `_place_snapshot` and `_destination_snapshot`.
  - `_audit` after each commit.
  - `update_admin_place` excludes `created_by` unless the request set it.
- **Verify:** both touched test files, then the full CI list.

### Task 4 — direct callers
- **Files:** `backend/test_image_variants.py`. The place and destination route calls pass
  `actor`/`db` by keyword.
- **Verify:** the CI list is 858 + new tests passed, 8 skipped.
