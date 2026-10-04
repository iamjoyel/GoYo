# Highlight audit trail — design

Approved 2026-10-04 (in chat; the user also chose to audit the toggle).

## Problem

Home highlights can be created, edited, shown/hidden and deleted from the dashboard with no record.
When National Museum of Scotland's photo vanished (iamjoyel/GoYo#16), production showed only that
highlight 1 had been deleted. Nothing recorded who deleted it, when, or which spot and image it
held, so the cause could not be proven.

## Approach

Follow the category CRUD pattern: each route takes `actor: str = Depends(admin_actor)` (before
`db`, like every admin route) and calls `_audit(actor, "highlight_<verb>", target=<title>,
detail=...)` after its commit. The detail records what cannot be recovered later: the highlight
id, the linked spot and the image path. An update records only what changed, as `old -> new`
(the `user_status_change` style). A delete is `severity="warning"`, like `category_delete` and
`user_delete`. The toggle records `shown -> hidden`.

Rejected: a generic middleware that audits every `/api/admin` write. It has no access to the
row's before/after state, so it could not answer "which spot and image".

## Scope

In: `create_highlight`, `update_highlight`, `delete_highlight` and `toggle_highlight` in
`backend/main.py`.

Out:
- Places and destinations CRUD, which aren't audited either (to offer separately).
- Any dashboard change: the audit page derives its action filter from the data
  (`get_audit_actions`).

## Touched surfaces

- backend only: `backend/main.py` (the highlights CRUD block, ~3307–3360).
- Tests:
  - `backend/test_admin_audit_filter.py` (in CI's list) gains a highlight section.
  - `backend/test_image_variants.py` direct calls pass `actor=` / `db=` by keyword.

## Data & API changes

None. The routes take a new dependency-injected `actor`, so request and response shapes are
unchanged, and the new rows go in the existing `audit_logs` table.

## Risks & unknowns

- Direct callers of these functions (only tests) must pass `actor` by keyword: a positional `db`
  would land in `actor`.
- `_audit` swallows its own failures, so an audit outage never fails a highlight edit (intended).
