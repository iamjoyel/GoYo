# Edit, replace and delete visit photos — review

`/code-review high` on `feat/visit-photo-edit` (0536a88 + fa4d8e3), 2026-11-22. No CLAUDE.md
governs these paths. No critical findings.

| # | Severity | Where | Finding | Outcome |
|---|----------|-------|---------|---------|
| 1 | Major | `place_sheet.dart` `replaceOne` | A replace the server accepted, followed by a reload that failed, left the OLD picture on the wall (the file the server had just queued for deletion) under a "Photo replaced" snack. | **Fixed.** `replacePhoto` now returns the new image path from the PUT response and the tile swaps it in at once; the reload still follows. The success test now makes the reload fail. |
| 2 | Minor | `place_sheet.dart` `deleteOne` | A delete answered 404 (deleted from another device) never reloaded, so the stale tile stayed. | **Fixed.** Reloads whatever the answer. |
| 3 | Minor | `main.py` add / replace | The read-only pre-checks' transaction stayed open, idle, through the R2 upload (pre-existing in add, copied into replace). | **Fixed.** `db.rollback()` before `save_upload_image` in both; the lock re-reads afterwards. |
| 4 | Nit | `place_sheet.dart` `replaceOne` | A cancelled pick still dims the tile briefly and sends one GET. | Left: harmless, and telling a cancel from a failure would widen the dep's return for no user-visible gain. |
| 5 | Nit | `visit_photos.dart` fetch | `cast<…>()` is lazy, so a list of non-maps would throw in build, outside the try. | **Fixed.** Built eagerly with `whereType<…>().toList()` inside the try. |
| 6 | Pre-existing | `main.py` count | Rows with no account id (quarantined or pre-backfill) don't count toward the 3 and can't be edited from the app. | Left: by design of #99 (nobody can prove they own them). The 2026-11-22 restore left 0 open reviews; worth a `SELECT count(*) FROM visit_photos WHERE user_id IS NULL` on prod. |

After the fixes: backend `test_visit_photo_edit.py` 15 passed; full CI list and `flutter test`
re-run before the PR (results in the PR body).
