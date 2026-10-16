# Feedback platform stage 1 — plan

Worktree `.worktrees/feedback-platform`, branch `feat/feedback-platform`
(branched off `fix/admin-panel-audit`, which is committed but unmerged and
touches the same page).

## Recorded baseline — all green, 2026-10-16

| Component | Command | Result |
|---|---|---|
| backend | `python -m py_compile main.py` | OK |
| backend | pytest over the `ci-backend.yml` file list, that workflow's env plus `GOYO_R2_*` and `GOYO_RESEND_API_KEY` blanked | **917 passed, 8 skipped** |
| admin_dashboard | `npm run lint` | clean |
| admin_dashboard | `npm run build` | clean |

Anything newly red later is a regression. The worktree has its own
`node_modules` (`npm ci`); the backend uses the main checkout's venv at
`O:/GoYo App/backend/venv/Scripts/python.exe`.

**Corrected 2026-10-16.** This row first read "692 passed", measured with a
**stale 18-file list** carried over from an earlier session; the workflow's
real list is **31 files**. Two implementers flagged the mismatch and the first
was wrongly dismissed. The omitted files included `test_feedback.py`, where
package B then found and fixed a genuine regression — a gate built on the short
list would have missed it. Re-measured at the branch point (`81dcb2a`) with the
full list: **917 passed, 8 skipped** (the 8 are Postgres-only lock tests that
skip without `GOYO_TEST_POSTGRES_URL`). Running totals: +8 package A = 925,
+27 package B = 952. **Always re-read `ci-backend.yml` before quoting a
baseline; never copy the list from memory.**

Backend test command used throughout (one line, from
`.worktrees/feedback-platform/backend`):

```
GOYO_DATABASE_URL="sqlite:///<abs>/backend/_t.db" GOYO_SEED_SAMPLE=0 \
GOYO_R2_ENDPOINT= GOYO_R2_ACCESS_KEY_ID= GOYO_R2_SECRET_ACCESS_KEY= \
GOYO_R2_BUCKET= GOYO_R2_PUBLIC_BASE= GOYO_RESEND_API_KEY= \
"O:/GoYo App/backend/venv/Scripts/python.exe" -m pytest <files> -q
```

---

## A · Schema and migration (backend)

### Task 1 — Add the seven triage columns to the model
- **Files:** `backend/main.py` (`class AppFeedback`, ~line 850)
- **Change:** add nullable columns `priority`, `severity`, `assignee_email`,
  `resolution`, `first_response_at`, `resolved_at`, `updated_at` (all
  `Column(String, nullable=True)`; `priority`, `severity`, `assignee_email`
  also `index=True`). Add module constants next to `FEEDBACK_STATUSES`:
  `FEEDBACK_PRIORITIES = ("Low", "Normal", "High", "Urgent")` and
  `FEEDBACK_SEVERITIES = ("Cosmetic", "Minor", "Major", "Critical")`.
- **Verify:** `python -m py_compile main.py`
- **Done when:** compiles and the model lists the new columns.

### Task 2 — Register the columns in `_ADDITIVE_COLUMNS`
- **Files:** `backend/main.py` (`_ADDITIVE_COLUMNS`, ~line 1239)
- **Change:** append seven `("app_feedback", <col>, "VARCHAR", "VARCHAR")`
  rows. **This is the step that prevents a production 502** — `create_all`
  never adds a column to an existing table.
- **Verify:** start against a pre-existing SQLite file that lacks the columns
  and confirm startup adds them.
- **Done when:** `PRAGMA table_info(app_feedback)` lists all seven.

### Task 3 — Add a guarded `_ADDITIVE_INDEXES` block
- **Files:** `backend/main.py`, directly after the `_ADDITIVE_COLUMNS` loop
- **Change:** a list of `(index_name, table, column)` and a loop issuing
  `CREATE INDEX IF NOT EXISTS` (same statement works on SQLite and Postgres),
  one commit per index, mirroring the column loop's comment about why. Cover
  `platform`, `device_model`, `screen`, `priority`, `severity`,
  `assignee_email`. **`index=True` does nothing on a table that already
  exists** — without this the new filters have no index behind them.
- **Verify:** `PRAGMA index_list(app_feedback)` shows them.
- **Done when:** six indexes exist and a second startup is a no-op.

### Task 4 — Add the `FeedbackEvent` model and its table
- **Files:** `backend/main.py` (after `AppFeedback`)
- **Change:** `class FeedbackEvent(Base)` with `id`, `feedback_id`
  (Integer, index=True), `at`, `actor`, `field`, `from_value`, `to_value`.
  New table, so `create_all` does create it; no additive entry needed.
- **Verify:** `python -m py_compile main.py`; table appears in
  `inspect(engine).get_table_names()`.
- **Done when:** the table exists after startup.

### Task 5 — RED: migration test
- **Files:** `backend/test_admin_feedback.py` (new)
- **Change:** test that after importing `main` against a database created
  *without* the new columns, all seven exist, the six indexes exist, and
  `feedback_events` exists. Follow the scratch-DB preamble used by
  `test_admin_stats_trend.py`.
- **Verify:** run it; it must fail first against a stubbed-out migration, then
  pass.
- **Done when:** green, and registered in `.github/workflows/ci-backend.yml`.

## A-follow-up · Stage-A review findings (added 2026-10-16)

Three majors from the stage-A review of package A. The shipped code is correct
today; all three are gaps that would let a future break go undetected, in the
one subsystem with a production outage already in its history. Must land before
package C touches the same file.

### Task 5a — Make the migration testable by calling it, not copying it
- **Files:** `backend/main.py` (the `with engine.connect()` block, ~1239–1400),
  `backend/test_admin_feedback.py`
- **Change:** extract the `_ADDITIVE_COLUMNS` and `_ADDITIVE_INDEXES` loops into
  one module-level `def _run_additive_migrations(conn, is_sqlite):` that the
  startup block calls, and have the test call **that function** instead of
  `_run_startup_migration`'s hand-rolled copy. Keep the per-statement commit and
  the print-and-rollback handling exactly as they are — this is a move, not a
  rewrite.
- **Why:** today, commenting out the real column loop leaves all nine tests
  green. The test asserts the *manifest* is right, never that the *code* runs.
- **Verify:** stub the body of the extracted function, run
  `pytest test_admin_feedback.py` → the old-database tests must FAIL. Restore,
  re-run → green. Paste both.
- **Done when:** a stubbed migration turns the suite red.

### Task 5b — Assert the block order that fails silently
- **Files:** `backend/test_admin_feedback.py`
- **Change:** a test that the column migration runs **before** the index
  migration. With 5a done this can be a behavioural test (run the function
  against the pre-triage fixture and assert all six indexes exist); without it,
  a source-order assertion in the style of `test_schema_lock.py`.
- **Why:** if the index block were moved above the column loop, `CREATE INDEX
  ON app_feedback(priority)` would raise against a table without that column,
  main.py prints and swallows it, the API boots, and three indexes are never
  created on any existing database — while the live-engine test still passes,
  because platform/device_model/screen succeed.
- **Verify:** reorder the two loops locally → the new test fails. Restore.
- **Done when:** the ordering is pinned by a test, not by luck.

### Task 5c — Exercise the Postgres branch in CI
- **Files:** `backend/test_admin_feedback.py`
- **Change:** a `@pytest.mark.skipif(not os.getenv("GOYO_TEST_POSTGRES_URL"))`
  variant of the old-database test that builds the pre-triage `app_feedback` in
  that database and runs `_run_additive_migrations(conn, is_sqlite=False)`,
  asserting the columns and indexes appear. Follow `test_schema_lock.py`'s use
  of the same env var.
- **Why:** `.github/workflows/ci-backend.yml` already runs a `postgres:16`
  service and sets `GOYO_TEST_POSTGRES_URL`, but every migration test is
  SQLite. The Postgres `ADD COLUMN IF NOT EXISTS` path therefore runs for the
  first time **in production**. A wrong pg type deploys green, prints a
  swallowed warning, boots, and 502s on the first triage query.
- **Verify:** runs and passes where the env var is set; skips cleanly where it
  is not.
- **Done when:** the branch that actually runs in production has a test.

### Task 5d — Minor corrections from the same review
- `admin_dashboard/src/api.ts`: `install_id` is `string | null` — the column is
  nullable and the submit schema defaults it to `""`.
- `admin_dashboard/src/api.ts`: add
  `export type FeedbackListResponse = FeedbackResponse;` — tasks 17–22 were
  written against that name. **My plan's error, not the implementer's.**
- `backend/main.py` ~1328: either give `platform`, `device_model`, `screen`
  `index=True` on the model, or drop the half of the comment claiming a fresh
  and a migrated table converge — for those three, SQLAlchemy creates nothing,
  so the claim is untrue as written.
- `api.ts`: drop the trailing `?` when the query is empty.

## B · Query layer (backend)

### Task 6 — Extend `_feedback_row`
- **Files:** `backend/main.py` (~line 4399)
- **Change:** add `priority`, `severity`, `assignee_email`, `resolution`,
  `first_response_at`, `resolved_at`, `updated_at`, `install_id`. **Do not add
  `user_email`** — `from_account` stays a boolean.
- **Verify:** existing feedback tests still pass.
- **Done when:** the row carries the new fields and no address.

### Task 7 — RED: list filtering, sorting, pagination
- **Files:** `backend/test_admin_feedback.py`
- **Change:** tests for `page`/`page_size` (and its clamp), `q` across
  text/screen, each equality filter, `from`/`to` date range, `sort`+`order`,
  and that `total` counts the filtered set while `counts` stays whole-table.
- **Verify:** run; must fail against today's endpoint.
- **Done when:** red for the right reason.

### Task 8 — GREEN: rewrite `GET /api/admin/feedback`
- **Files:** `backend/main.py` (~line 4410)
- **Change:** accept the query params above, build one filtered query, apply
  `order_by` from an allow-list (never interpolate `sort` into SQL), paginate
  with `limit/offset`, `page_size` clamped 1..100. Return
  `{items, total, page, page_size, counts, facets}` where `facets` are the
  distinct values for platform, app_version, device_model and screen.
- **Verify:** task 7 tests pass; full backend suite still 692+.
- **Done when:** green, and the 500-row cap is gone without any unbounded query.

### Task 9 — Detail endpoint
- **Files:** `backend/main.py`, `backend/test_admin_feedback.py`
- **Change:** `GET /api/admin/feedback/{id}` returning
  `{item, events, install_history}` where `install_history` is other feedback
  from the same `install_id`, newest first, capped at 20. 404 on unknown id.
- **Verify:** test covers found, not-found, and that history excludes the item
  itself.
- **Done when:** green.

## C · Workflow (backend)

### Task 10 — RED: PATCH, events and SLA stamps
- **Files:** `backend/test_admin_feedback.py`
- **Change:** tests that a PATCH writes one `FeedbackEvent` per changed field;
  that `first_response_at` is set on the first admin change **and never
  overwritten**; that `resolved_at` is set when status becomes Fixed or
  Won't fix and **cleared** if it moves back to New/Planned; that
  `assignee_email` is rejected unless it is an Active Admin; that unchanged
  fields write no event.
- **Verify:** red.
- **Done when:** red for the right reason.

### Task 11 — GREEN: extend PATCH
- **Files:** `backend/main.py` (`FeedbackUpdateSchema`, `admin_update_feedback`)
- **Change:** accept `priority`, `severity`, `assignee_email`, `resolution`;
  validate against the constants and the Admin list; write events; maintain the
  SLA stamps and `updated_at`. Keep the existing `_audit` call.
- **Verify:** task 10 green; full suite.
- **Done when:** green.

### Task 12 — Bulk endpoint
- **Files:** `backend/main.py`, `backend/test_admin_feedback.py`
- **Change:** `POST /api/admin/feedback/bulk` taking `{ids: [...], patch: {...}}`,
  ids capped at 200, applying the same validation and events as PATCH, returning
  `{updated: n}`. Audited once with the count.
- **Verify:** test covers the cap, a partial unknown id, and event count.
- **Done when:** green.

### Task 13 — Assignees endpoint
- **Files:** `backend/main.py`, `backend/test_admin_feedback.py`
- **Change:** `GET /api/admin/feedback/assignees` → Active Admin
  `{email, user_name}` list. This is the one place an email legitimately
  crosses, and it is an admin's own address, not a tester's.
- **Verify:** test asserts non-admins and suspended admins are excluded.
- **Done when:** green.

### Task 14 — Priority suggestion helper
- **Files:** `backend/main.py`, `backend/test_admin_feedback.py`
- **Change:** pure function `suggest_priority(kind, severity, same_screen_count)`
  → one of `FEEDBACK_PRIORITIES`. Deterministic, no AI. Exposed on the detail
  response as `suggested_priority`; **never auto-written** — a stored value
  always wins.
- **Verify:** table-driven test over the matrix.
- **Done when:** green.

### Task 15 — CSV export
- **Files:** `backend/main.py`, `backend/test_admin_feedback.py`
- **Change:** `GET /api/admin/feedback/export.csv` honouring the same filters,
  `StreamingResponse` over a generator yielding rows in chunks, hard cap 50,000,
  `Content-Disposition` attachment. No email column.
- **Verify:** test asserts the header row, that a filter narrows the output, and
  that no `@` appears outside the assignee column.
- **Done when:** green.

## D · Admin dashboard

### Task 16 — API client
- **Files:** `admin_dashboard/src/api.ts`
- **Change:** `FeedbackQuery`, `FeedbackListResponse`, `FeedbackDetail`,
  `FeedbackEvent` types; `feedback(query)`, `feedbackDetail(id)`,
  `updateFeedback(id, patch)` (extended), `bulkFeedback(ids, patch)`,
  `feedbackAssignees()`, and a `feedbackExportUrl(query)` helper.
- **Verify:** `npx tsc -b --noEmit`
- **Done when:** types compile.

### Task 17 — Server-driven table and pagination
- **Files:** `admin_dashboard/src/pages/Feedback.tsx`
- **Change:** replace the client-side `visible` memo with a fetch keyed on the
  query state; render `total`, page controls, and `page_size`. Keep the
  existing status segment, the `LoadError` path and the release-notes builder
  working.
- **Verify:** build; browser shows page 1 of N and the count matches the API.
- **Done when:** the browser never holds more than `page_size` rows.

### Task 18 — Filter bar
- **Files:** `admin_dashboard/src/pages/Feedback.tsx`
- **Change:** search box (debounced 300 ms), and selects for kind, priority,
  severity, platform, app version, device, screen, assignee, plus a date range.
  Populated from `facets`. A Clear button when any filter is set.
- **Verify:** each filter narrows `total` in the browser.
- **Done when:** every filter round-trips to the server.

### Task 19 — Sortable headers
- **Files:** `admin_dashboard/src/pages/Feedback.tsx`
- **Change:** click a header to set `sort`/`order`, with a direction caret on
  the active column.
- **Verify:** order changes and survives a page change.
- **Done when:** sorting is server-side.

### Task 20 — Selection and bulk actions
- **Files:** `admin_dashboard/src/pages/Feedback.tsx`
- **Change:** per-row checkbox, header select-all (page only, labelled as such),
  and a bulk bar offering status, priority and assignee, with a confirm for
  anything over 20 rows.
- **Verify:** bulk change updates the list and the counts.
- **Done when:** one request per bulk action, not one per row.

### Task 21 — Detail drawer
- **Files:** `admin_dashboard/src/pages/Feedback.tsx` (+ `index.css` only if a
  new primitive is genuinely needed)
- **Change:** clicking a row opens a panel with the full message, device and app
  info, screen, suggested vs set priority, severity, assignee, resolution,
  internal note, the event history, and the same install's other feedback.
  Invoke `anthropic-skills:apple-design` before styling it.
- **Verify:** opens, edits save, history grows.
- **Done when:** every field in the design's detail list is present or
  explicitly marked stage 2.

### Task 22 — Export button and SLA columns
- **Files:** `admin_dashboard/src/pages/Feedback.tsx`
- **Change:** Export CSV button passing the active filters. Response and
  resolution time columns rendering **"—" when the stamp is null**, never 0.
- **AMENDED 2026-10-16, after task 16.** The export must be fetched with
  `axios.get(url, { responseType: 'blob' })` and saved from an object URL —
  **not** used as an `<a href>`. An href sends no `Authorization` header and
  `AccessGuardMiddleware` rejects every `/api/admin/*` request without one, so
  a link would 401. `feedbackExportUrl` is the URL builder for that fetch.
  A token in the query string was considered and rejected: it would leak a
  30-day admin credential into browser history, access logs and Referer
  headers. Task 15 is unchanged — the endpoint stays a normal authenticated GET.
- **Verify:** a pre-existing row shows "—"; a newly actioned row shows a
  duration.
- **Done when:** no row claims a zero it did not measure.

### Task 23 — Responsive and regression pass
- **Files:** none expected
- **Change:** walk the page at 375, 768 and 1440; check overflow, contrast and
  console; re-walk the other nine admin routes for regressions.
- **Verify:** 0 horizontal overflow, 0 console errors.
- **Done when:** measured, not eyeballed.

---

## Stage 2 follow-up — release notes

Task 17 gave the release-notes panel its own bounded request
(`status=Fixed, page_size=100`) because it previously derived notes from the
whole table, and feeding it one page would have silently rebuilt the notes on
every page change. Accepted for stage 1: it is capped, and past 100 fixes the
panel says "Built from the N most recent fixes of M" rather than quietly
truncating. The proper fix is a dedicated endpoint that aggregates by
`fixed_in` server-side, which also removes the second request per page view.

## Phase 7 cleanup — do not forget

`.claude/launch.json` in this worktree has its `backend-local-sqlite`
`runtimeExecutable` changed to the **absolute** path of the main checkout's
venv, because a worktree has no `venv/` of its own. That line must be reverted
before this branch merges, or `main` ships a path that only exists on one
machine.

## Order and risk

Backend first, so the tree compiles after every task. Tasks 1–5 are the
migration and must land together before anything queries the new columns.
Task 8 removes the 500-row cap; it must not ship before pagination exists.

Parallelisable on disjoint files: none of D may run against the browser at the
same time as another browser-driving agent.
