# Retention batch filter — review (`/code-review high`)

| Severity | Finding | Outcome |
|---|---|---|
| Critical | none | — |
| Major | none | — |
| Pre-existing | `retention.py` `_expire`: a stamp with a UTC offset raised TypeError against the naive cutoff, which failed the whole policy on every run | Fixed: converted to local naive; test `test_a_stamp_with_a_utc_offset_does_not_stop_the_sweep` is red on the old code |
| Nit | The comment claimed SQLite cannot interleave between the re-check and the cascade | Fixed: the comment now states the SQLite gap |
| Nit | The Postgres test dropped shared CI tables | Fixed: it now deletes its rows instead |
| Nit | Rows shaped like a date that don't parse (e.g. `2026-13-01`) still take batch slots | Skipped: no writer produces them; recorded in design.md |
| Nit | The Postgres SQL is verified only in CI | Skipped: no local Postgres; the CI job runs the test |

## Red against the old code (`a9140c1`)
- `test_a_batch_of_older_saved_plans_does_not_hide_an_expired_unsaved_one`: the expired plan was left in place.
- `test_legacy_and_iso_stamps_are_compared_as_times_not_as_text`: the expired ISO plan was left in place.
- `test_rows_with_a_blank_age_do_not_hide_the_expired_ones`: the "Old" row was left in place.
- `test_a_plan_saved_while_the_sweep_runs_is_kept`: the saved plan was deleted.
- `test_a_stamp_with_a_utc_offset_does_not_stop_the_sweep`: the policy failed with TypeError.
- `test_an_old_saved_plan_is_never_touched`: green on the old code too. It guards the rewrite.
