# Feedback platform stage 1 — code review

Level: **high** (multi-component, touches admin auth). Reviewed the full branch
diff plus the uncommitted working tree: `backend/main.py` (+747/−203),
`admin_dashboard/src/pages/Feedback.tsx` (+1290/−120), `src/api.ts`,
`ci-backend.yml`.

State at review: **986 passed, 9 skipped**; admin `tsc`, `lint`, `build` clean.

## Severity table

| # | Severity | Where | Finding | Outcome |
|---|---|---|---|---|
| 1 | **Major** | `main.py:4884` | Full CSV export writes no audit record | **FIXED** |
| 2 | **Major** | `main.py:4610` | Search term not escaped for LIKE wildcards | **FIXED** |
| 3 | **Major** | `main.py:4620` | Unparseable date filter silently returns an empty queue | **FIXED** |
| 4 | Minor | `main.py:4663` | `page` unbounded, allowing a huge SQL OFFSET | deferred |
| 5 | Minor | `main.py:5024` | PATCH route lacks the `:int` converter the GET has | deferred |
| 6 | Minor | `Feedback.tsx:288` | SLA cell renders a negative duration for out-of-order stamps | deferred |

**Critical: none.** Phase 7 is not blocked once the majors are resolved.

## The three majors, with the evidence

All three were confirmed by running them, not by reading.

**1 — The export leaves no trace.** `admin_export_feedback` takes no
`admin_actor` and never calls `_audit`. Measured: `audit_logs` held 28 rows
before a full export and 28 after. Every mutation in this surface is audited,
and the Analytics page builds a Security panel on that trail — so the single
endpoint that can extract 50,000 rows of tester free-text, admin notes, device
models and install ids in one request is the only privileged action invisible
to it. Auth itself is fine: `AccessGuardMiddleware` 401s it without a Bearer
token, verified both ways.

**2 — `q` treats `%` and `_` as wildcards.** `q=%` returns all 242 rows;
`q=_` returns all 242; baseline is 242. Parameterised, so not an injection —
but an admin searching "100%" or a snake_case screen name gets a silently
wrong result set.

**3 — A malformed date empties the board.** `?from=not-a-date` returns
`total: 0` with HTTP 200. ISO timestamps sort lexicographically, so any string
above "9" — a typo, or a UK-format date pasted in — filters out every row. The
operator sees an empty triage queue and concludes there is no work.

## What the review did not find

Checked specifically, and clean:

- **No tester email anywhere.** `_feedback_row`, the 21 CSV columns and the
  detail response all carry `from_account` as a boolean and `install_id` as the
  identifier. The only addresses that cross are admins' own, via
  `/assignees` and `assignee_email`.
- **`sort` cannot be injected.** It is an allow-list dict lookup falling back
  to a default, never interpolated. The compiled `ORDER BY` for the ranked
  priority/severity case is fully parameterised.
- **The SLA null path is right.** `SlaCell` renders an em dash for a null
  stamp and `<1m` for a measured instant, so "nobody responded" and "responded
  immediately" are visibly different. Only the negative case (#6) slips.
- **`first_response_at` is written once** and never overwritten; `resolved_at`
  is cleared when a row reopens. Both pinned by tests.
- **Bulk is one request**, validates before writing so it cannot half-apply,
  and audits once with a count.
- **The migration is tested by running it**, not by reading its manifest:
  stubbing `_run_additive_migrations` turns three tests red, and reordering its
  two loops fails a fourth.

## Standing caveat, unchanged by this review

The Postgres variant of the migration test (`5c`) has still never executed —
there is no Postgres on this machine. It is the test covering the code path
that will touch the production schema on the next deploy. It must be green on
the first CI run before this is deployed.

## Outcome — the three majors fixed, 2026-10-17

Each was measured broken before the fix and measured working after, against
the running server, not only in tests.

| | before | after |
|---|---|---|
| `q=%` / `q=_` (242 rows in the table) | 242 / 242 | 0 / 0 |
| `?from=not-a-date` | HTTP 200, `total: 0` | **HTTP 400** |
| `feedback_export` audit rows across one export | 0 → 0 | **0 → 1** |

The audit record carries the actor, the filters that were applied
(`platform=ios`, or `no filter` for a whole-table pull) and `severity=warning`.

Backend **986 → 990 passed**, 9 skipped: four new tests, one per finding plus
the unfiltered-export case. New helpers `_like_escape` and `_feedback_bound`.

### The three minors, deferred with reasons

- **#4 unbounded `page`** — harmless at any volume this will see soon; the
  frontend clamps, and the cost is a slow query, not a wrong answer. Worth
  doing when the table is large enough for a deep offset to matter.
- **#5 PATCH converter** — cosmetic today; `/bulk` is POST, so nothing is
  actually shadowed. Fix it alongside the next route added here.
- **#6 negative SLA span** — needs clock skew or imported out-of-order rows to
  appear at all, and it misreads rather than misleads.
