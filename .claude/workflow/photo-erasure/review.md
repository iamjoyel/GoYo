# Photo erasure — review

## Baseline (phase 2, before any change, at a9140c1)

CI file list, SQLite, `GOYO_R2_*`/`GOYO_RESEND_API_KEY` blank:
**2074 passed, 10 skipped, 2 failed** — the two known local-only failures,
`test_r2_client.py::test_config_checksums_only_when_required` and
`::test_put_object_is_a_plain_put_with_no_crc_trailer` (boto3 1.35.99 here).

## TDD

`test_media_erasure.py` was red first (collection error: no `cdn_purge`, no
`MediaDeletionJob`). The review-fix tests were each run alone against the first
commit's `main.py` and each failed there for the reason it names
(erased vs unverified, missing audit, early retry, AttributeError on a non-dict
response, CDN purge on the request path).

## /code-review high — findings and outcomes

| # | Sev | Finding | Outcome |
|---|-----|---------|---------|
| 1 | Major | `account_media_state` read nowhere an admin looks | Fixed: purge-deleted response names `accounts_pending` (`accounts_with_media_pending`) |
| 2 | Major | A second worker could retry a job inside another's backoff | Fixed: `next_attempt_at` re-read under the lock |
| 3 | Minor | `account_media_erased` audit lost if the job closed before `purged_at` was stamped | Fixed: audit keyed on "no open job", not on `purged_at` |
| 4 | Minor | Admin endpoint ran up to 200 jobs inline | Fixed: `limit=20`; the hourly sweep does the rest |
| 5 | Minor | Replace routes waited on Cloudflare | Fixed: inline runs are storage-only (`purge_cdn=False`) |
| 6 | Minor | Job transaction open across R2/CDN calls on Postgres | Skipped: one short transaction per job, needed to hold the advisory xact lock; R2 deletes are tens of ms; a lease column would be the next step if the backlog is ever large |
| 7 | Major | Pre-change purges read "erased" | Fixed: every purge writes a job (empty if no media); a purge with no job reads `unverified` |
| 8 | Minor | `_storage_not_found` assumed a dict | Fixed |
| 9 | Minor | An in-use query error now fails an avatar replace | Skipped: intended, the job and the reference change are one transaction; the orphaned new upload is what `reconcile_media.py` reports |
| 10 | Nit | Tangled outcome logic | Fixed: one status pass, one outcome decision |

Also found while proving the guards: `main` starts its maintenance thread at
import and it wakes within a minute, so mid-test it could purge test accounts and
run jobs against the stubs. `test_media_erasure.py` idles it per test.

Critical: none.

## Final (phase 7)

See the PR body for the final CI run.
