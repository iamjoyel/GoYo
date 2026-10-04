# Shared upload deleted by one of its owners — review

`/code-review high` on `main...fix/shared-upload-delete` at `aab7fa6` (2026-10-04). It found five
issues: no critical, two major, three minor. All are fixed in the follow-up commit, which adds 5
tests (17 in `test_image_variants.py`).

| # | Severity | Finding | Outcome |
|---|----------|---------|---------|
| 1 | Major | `release_upload` called `db.rollback()` on the request session when the lookup failed. That expired `db_hl`/`db_place`/`db_dest`, which the route then serialises, so a pooler hiccup turned an already-committed edit into a 500. | **Fixed.** The lookup runs on its own `SessionLocal()`, like `_audit`, and the `db` argument is gone. Pinned by `test_a_failed_lookup_keeps_the_file_and_the_saved_edit`. |
| 2 | Major | An exact-string match missed the same key written absolute (`<api>/uploads/<key>`, `<cdn>/<key>`), so a row holding that form would lose its file. | **Fixed.** Matches on the `/<key>` tail (`endswith(..., autoescape=True)`). Over-matching can only keep a file. RED → GREEN: `test_the_same_key_written_as_an_absolute_url_still_counts`. |
| 3 | Minor | The column list was hand-kept: a new image column would silently re-open the bug. | **Fixed.** `_upload_columns()` plus `test_every_image_column_is_checked_before_a_shared_file_is_deleted`, which walks `Base.metadata` for `*image_url` columns (RED → GREEN). |
| 4 | Minor | Destinations and the visit-photo loop in `delete_admin_place` were untested. | **Fixed.** Two tests: a destination sharing a spot's file is kept, and a deleted spot's visit photos are still removed. |
| 5 | Minor | Up to nine sequential pooler round trips per release. | **Fixed.** One `SELECT (EXISTS …) OR (EXISTS …)`. Compiled for the Postgres dialect, then run read-only on production: the shared file, the museum key and the hero are in use, and a made-up key is not. |

After fixes: `test_image_variants.py` 17 passed. CI's explicit list: **851 passed, 8 skipped**
(baseline 841 + 10 new). The 8 skipped are the Postgres-only tests, which run in CI.
