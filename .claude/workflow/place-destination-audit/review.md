# Place & destination audit trail — review

`/code-review high` on `main...feat/place-destination-audit` at `421ae0d` (2026-10-05). It found
six issues: no critical, two major, four minor. All are fixed in the follow-up commit, which
adds 3 tests (10 new in total).

| # | Severity | Finding | Outcome |
|---|----------|---------|---------|
| 1 | Major | `place_delete` didn't record the highlights a spot delete unlinks (FK `ON DELETE SET NULL`), which is the place-highlight link #16 turned on. SQLite didn't unlink them at all. | **Fixed.** The route nulls the links itself (parity with Postgres) and appends `unlinked highlight(s) #N`. RED → GREEN: `test_deleting_a_spot_unlinks_and_names_its_highlights`. |
| 2 | Major | The `created_by` fix special-cased one field of bug shape 6 (rebuild from defaults), so any other omitted field, and an omitted `category_ids` (`[]`), was still reset. | **Fixed.** `model_dump(exclude_unset=True)`, and categories are written only when sent. Explicit nulls still count as sent; the hours/seed validator always sets its four fields. RED → GREEN: `test_an_edit_only_writes_the_fields_it_sends`. |
| 3 | Minor | The category diff (order-insensitive) and an explicitly sent contributor were untested. | **Fixed.** `test_categories_and_an_explicit_contributor_are_diffed`. |
| 4 | Minor | The new test used the legacy `Query.get` (a `LegacyAPIWarning` on SQLAlchemy 2.0). | **Fixed.** `db.get(...)`. The file passes with `-W error::sqlalchemy.exc.LegacyAPIWarning`. |
| 5 | Minor | The text-equality shortcut in `_audit_changes` would treat a literal value "none" as `None`. | **Fixed.** Flags are compared as flags (a NULL flag equals False). There's no text comparison any more. |
| 6 | Nit | A whitespace-only change to an untouched line in `update_admin_place`. | **Fixed.** Restored. |

After fixes: the CI explicit list is **868 passed, 8 skipped** (baseline 858 + 10 new).
