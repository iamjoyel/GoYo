# Highlight audit trail — plan

## Baseline (worktree `.worktrees/highlight-audit`, branch `feat/highlight-audit`, from `e2cb81c`)

`python -m py_compile main.py` OK. CI's explicit pytest list, run with
`GOYO_DATABASE_URL=sqlite:///./_ci.db GOYO_SEED_SAMPLE=0`: **851 passed, 8 skipped** (the
skipped are the Postgres-only tests, which run in CI). Built inline, test-first.

### Task 1 — RED: highlight audit tests over HTTP
- **Files:** `backend/test_admin_audit_filter.py`. Blank `GOYO_R2_*` before `import main`, as
  `test_image_variants.py` does, so a released upload never reaches the real bucket. Add a
  highlight section.
- **Change:** create a spot, then through `client` with `_headers()`:
  - POST a highlight → `highlight_create`
  - PUT a new image and title → `highlight_update` with `old -> new` for exactly those fields
  - toggle → `highlight_toggle` with `shown -> hidden`
  - DELETE → `highlight_delete`, severity warning
  - DELETE of a missing id writes nothing

  Each row's actor is the admin email; target is the title; detail carries `#<id>`, the spot
  and the image.
- **Verify:** `pytest test_admin_audit_filter.py -q`. The new tests fail on missing rows.

### Task 2 — GREEN: audit the four routes
- **Files:** `backend/main.py`, highlights CRUD block
- **Change:**
  - Add `actor: str = Depends(admin_actor)` before `db` on all four routes.
  - Add `_highlight_detail(hl)`, which returns `#id · spot N · <image>`.
  - `_audit(...)` after each commit. Update diffs title/spot/image/active; toggle reports
    `shown -> hidden`.
- **Verify:** `pytest test_admin_audit_filter.py test_image_variants.py -q`

### Task 3 — Keep the #16 tests calling correctly
- **Files:** `backend/test_image_variants.py`: the seven `create/update/delete_highlight` calls
  pass `actor=` and `db=` by keyword.
- **Verify:** the full CI list is 851 + new tests passed, 8 skipped.
