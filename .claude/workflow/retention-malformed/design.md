# Retention: unreadable stamps must not starve the sweep

## Problem

`retention._expire` picks the oldest rows whose stamp looks like a date and is older than the
cutoff (SQL), then parses each one (Python). A stamp like "2001-02-30 99:00:00" passes the SQL
filter and fails the parse. These sort first, so a full batch of them (5,000) was chosen by every
daily sweep, kept, and chosen again, and the expired rows behind them were never deleted.

The same thing happens with readable rows that the parse places after the cutoff, such as an
offset stamp that lands on the cutoff's day.

## Approach

- **Read past what can't go, within a sweep.** Each policy reads up to `SWEEP_MAX_BATCHES` (4)
  batches of `SWEEP_BATCH_SIZE`. The batches are chained by a keyset cursor on
  `(age key, id)`, the same order the query sorts by, rather than by an offset. Rows a batch had
  to keep are passed, not met again, and each batch deletes its own due rows.
- **Remember what can't be read, across sweeps.** Unreadable rows are recorded in the new
  `retention_review_rows` table (table, row id, the raw stamp, when found). They are never
  deleted. Later sweeps exclude a recorded row while its stamp is unchanged
  (`NOT EXISTS ... raw_value = column`).
  - If someone corrects the stamp, the row is the sweep's again and its entry is dropped
    (`_forget_corrected`). The same happens when the row is gone.
  - The raw-value match also keeps SQLite's id reuse from hiding a new row.
- **Bounded:** at most `SWEEP_BATCH_SIZE × SWEEP_MAX_BATCHES` rows read per policy per sweep.
  The review table holds one entry per unreadable row.

Rejected:
- *An offset-based next page.* Deleting rows shifts the offsets.
- *Deleting unreadable rows.* The house rule is "better a stray row forever than deleting one on
  a guess."
- *A cursor alone, with no record.* Each sweep would still spend its first batches on the same
  unreadable rows, and more than four batches of them would starve the sweep for good.

## Touched surfaces

- **backend:**
  - `retention.py`: `_expire`, `_record_unreadable`, `_forget_corrected`, and `_delete_due`
    (the old tail of `_expire`, unchanged).
  - `main.py`: the `RetentionReviewRow` model. It is a new table, so `create_all` makes it.
  - `test_retention.py`: four tests.

## Risks

- **Postgres:** the correlated `NOT EXISTS` and the keyset comparison are new SQL. The existing
  Postgres retention test runs `_expire` against real Postgres in CI.
- **Review:** there's no admin screen for `retention_review_rows`. The sweep prints a count per
  policy, and the table is for a person to query.
