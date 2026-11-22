# Account-ID ownership: review

Two review passes:
- **Stage-A review** of the read switch (commit 5), by a fresh subagent that saw only that diff and its task.
- **`/code-review high`** over the whole branch against `fix/admin-email-change`.

Every finding is listed with its outcome. Each fix landed with a test that failed first.

## Stage A: the read switch (6d6d5e0)

| # | Severity | Finding | Outcome |
|---|---|---|---|
| A1 | Critical | A quarantined row kept its address under the legacy unique indexes on `user_email`. The account holding that address then got a 500 on `/progress` and on visit claims (wallet), a 500 on rating, saves that never listed, and learning that silently stopped. | **Fixed** 0003ace. The backfill moves a quarantined row's address into `ownership_reviews` and leaves a `quarantined:<table>:<id>` marker. `_address_blockers` still refuses the address while a review is open. |
| A2 | Major | An owed referral whose referrer has no account made `_get_coin_row` refuse inside every signup's settle step: every later signup returned 401. | **Fixed** 0003ace: skipped, and it stays owed. |
| A3 | Major | `_account_id` lower-cased before its exact match, so with `Joe@x` and `joe@x` both registered, one resolved to the other. The settle loop could pay the wrong wallet. | **Fixed** 0003ace: the address as given is tried first. |
| A4 | Minor | `purge_personal_data` found its owner by exact address. | **Already handled** in commit 6: the purge takes `deleted_accounts.user_id`. |

## `/code-review high` (whole branch)

| # | Severity | Finding | Outcome |
|---|---|---|---|
| R1 | Major | A rename moved the account's push devices to the new address before `_bump_token_version` looked for them under the old one, so revoked phones kept getting pushes. | **Fixed** aeea986: the sweep deletes them. The decisive test now checks it. |
| R2 | Major | `signup_complete` refused a second device finishing the same signup, because both tickets predate the account the first one creates. | **Fixed** aeea986: a ticket is refused only if the address was released after it was minted. |
| R3 | Major | The backfill loaded every settled row of all 11 tables at every worker start and daily, under the schema lock (956 MB VM). | **Fixed** aeea986: settled rows are counted in SQL, and only the one-owner keys are fetched. |
| R4 | Minor | Admin DAU and feedback `from_account` read a quarantine marker as a person. | **Fixed** aeea986. |
| R5 | Nit | `_address_blockers` runs about 45 unindexed `lower()` probes per signup or rename. | **Deferred.** Fine at today's sizes; a functional index or an exact-first probe is a follow-up. |
| R6 | Nit | Quarantined wallets don't appear on the admin coin page. | **Deferred.** The prod-check queries (B2, A7) show them; a follow-up can list them. |

## Found along the way, outside this branch

- **#92 can return a 500 for long addresses (reported to the #92 session).** `_issue_email_change_code` bcrypt-hashes `user_id|old|new|stage|code`, and bcrypt refuses more than 72 bytes. So start returns 500 when the two addresses are long, for example two 32-character ones. #92's own tests patch `get_password_hash`, so they never see it, and so does this branch's decisive test. **Fixed in #92** as 0c12cb5, which hashes a SHA-256 digest of the binding. It is merged into this branch (8b99d52), and the decisive test now runs real bcrypt.

## Zero critical findings open

The one critical finding (A1) is fixed. No major finding is deferred.
