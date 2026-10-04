# Highlight audit trail — review

`/code-review high` on `main...feat/highlight-audit` at `d46c902` (2026-10-04). It found five
issues: no critical, one major, four minor.

| # | Severity | Finding | Outcome |
|---|----------|---------|---------|
| 1 | Major | `toggle_highlight` built its audit detail after `db.commit()`. The row was expired and re-read, and the old state was inferred as `not hl.active`, so a second admin's toggle in between would record the wrong direction. It also cost an extra SELECT. | **Fixed.** `was` and `title` are captured before the commit. |
| 2 | Minor | Toggling a missing id answered 200 "success" (pre-existing, in a touched function). A stale dashboard reported a change that never happened, and nothing was logged. | **Fixed.** 404, like update and delete. The dashboard already toasts errors from this call. RED → GREEN: `test_a_change_to_a_missing_highlight_is_refused_and_writes_nothing`. |
| 3 | Minor | Place and destination edits, which also release images (the #16 path), are still unaudited. | **Skipped: out of the requested scope.** Offered to the user as a follow-up. |
| 4 | Minor | `old_img` duplicated `before["image_url"]` in `update_highlight`. | **Fixed.** `old_img` now reads from `before`, one source. The #16 release lines are unchanged. |
| 5 | Minor | The "no spot", "no image", "none -> N" and shown/hidden-on-edit formats were untested. | **Fixed.** `test_linking_a_bare_highlight_to_a_spot_reads_from_none`. |

After fixes: the CI explicit list is **858 passed, 8 skipped** (baseline 851 + 7 new).

Running `test_admin_audit_filter.py` and `test_image_variants.py` together in one process
without `GOYO_DATABASE_URL` set fails on main too: 6 failed and 7 errors there, versus 2 and 7
here. The first module's teardown deletes the scratch DB that `main` is bound to. This is the
known one-process isolation issue, and CI sets the URL explicitly.
