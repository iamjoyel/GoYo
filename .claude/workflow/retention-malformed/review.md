# Code review: retention-malformed

Reviewed inline at high effort on the branch diff. No findings to fix.

| Checked | Result |
|---|---|
| Cursor key against ORDER BY | Both use `replace(col,'T',' ')`. Python's `str.replace` matches SQL `replace` (every T), and the comparison and ORDER BY share the column's collation on Postgres, so the cursor never skips or repeats a row. |
| Correlated `NOT EXISTS` | It correlates to the model's table; `retention_review_rows` has the `(table_name, row_id)` unique index for the probe. The existing Postgres retention test runs `_expire` against real Postgres in CI. |
| Concurrent sweeps | `run_scheduled_maintenance` holds the database-backed maintenance claim, so only one worker sweeps. The unique constraint backs that up. |
| SQLite id reuse | An entry excludes a row only while the raw stamp matches, so a reused id with a new stamp is read, and `_forget_corrected` drops the stale entry. |
| Address-write guard | `RetentionReviewRow` is in no `ACCOUNT_EMAIL_COLUMNS` kind, so `_guard_address_writes` ignores it. It holds no address. |
| Readable stamps not yet due | They are passed within a sweep and read again on the next one, but they become due within hours, so they can't starve the sweep for long. They are not "for review". |

Plan note: a single-file change, done inline (no per-task subagents).
