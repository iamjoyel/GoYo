# Feedback management platform — design (stage 1)

## Problem

The admin Feedback page was built for a closed test with a handful of testers.
`GET /api/admin/feedback` returns **up to 500 rows in a single payload** with no
pagination, filtering or sorting, and the page filters that array in the
browser. At a few thousand submissions the response gets heavy; past 500 rows
the page silently stops showing the rest, and the status counts (computed over
the whole table) stop agreeing with the list. There is also nowhere to record
what anyone did about a piece of feedback: no priority, no severity, no owner,
no resolution, no history. Triage happens in someone's head.

The goal is a feedback system that still works at a thousand times the volume,
and that turns a pile of reports into prioritised, owned, trackable work.

## Approach

**Server-side everything.** The browser asks for one page of rows matching a
filter set; the database does the filtering, sorting, counting and paging. The
page never holds more than `page_size` rows. Chosen over keeping the client-side
filter and simply raising the cap, which postpones the same wall, and over a
search-index service, which is a lot of infrastructure for a table that will not
need it for a long time.

**Staged.** This document covers **stage 1 only**: the schema, the query layer
and the triage workflow that everything else sits on. Analytics charts,
duplicate detection, spike detection, recurring-problem grouping and attachments
are stage 2+, and are listed as out of scope below rather than half-built.

**Deterministic, no AI** (user decision). No external calls, no API key, no cost,
and every behaviour is testable in CI.

**Pseudonymous identity** (user decision). `install_id` is already stored and
already indexed. It gives per-device feedback history and repeat-reporter
signals without the dashboard ever receiving an email address, preserving the
boundary `_feedback_row` deliberately draws today.

**Assignment targets existing Admin accounts** (user decision). No new role, no
change to `AccessGuardMiddleware`, which currently gates the whole
`/api/admin/*` surface as one unit.

## Scope

**In scope**

- Schema: `priority`, `severity`, `assignee_email`, `resolution`,
  `first_response_at`, `resolved_at`, `updated_at` on `app_feedback`, plus a
  `feedback_events` table for status/field history.
- Indexes for every filterable column.
- `GET /api/admin/feedback` with page, page_size, q, status, kind, priority,
  severity, platform, app_version, device_model, screen, assignee, date range,
  sort and order. Returns items + total + counts + filter facets.
- `GET /api/admin/feedback/{id}` — detail, event history, other feedback from
  the same install.
- `PATCH` extended to the new fields, writing an event per change.
- `POST /api/admin/feedback/bulk` — status, priority or assignee across a
  capped set of ids.
- `GET /api/admin/feedback/export.csv` — streamed, honouring the active filters.
- `GET /api/admin/feedback/assignees` — Active Admins for the picker.
- Rebuilt Feedback page: server-driven table, filter bar, sortable headers,
  row selection with a bulk action bar, detail drawer, CSV export, pagination.
- Computed priority suggestion from kind + severity + how many reports share
  the install or the screen. Overridable; the stored value always wins.

**Out of scope for stage 1** — named so they are not quietly dropped

- AI categorisation and sentiment. Duplicate and near-duplicate detection.
  Spike detection and recurring-problem grouping. The nine analytics charts and
  the metrics dashboard. Attachments and screenshots (needs a Flutter change to
  the submit form plus R2 upload). Configurable notifications. A
  Developer/Triager role. SLA *targets* and breach alerting — stage 1 records
  the timestamps that make them measurable later.

## Touched surfaces

- `backend/main.py` — model, `_ADDITIVE_COLUMNS`, a new guarded index block,
  the feedback endpoints, `_feedback_row`.
- `backend/test_admin_feedback.py` — new.
- `admin_dashboard/src/api.ts` — types and calls.
- `admin_dashboard/src/pages/Feedback.tsx` — rebuilt.
- `admin_dashboard/src/index.css` — only if a genuinely new primitive is needed.
- Flutter: **untouched** in stage 1.

## Data & API changes

New columns are **additive and nullable**, appended to `_ADDITIVE_COLUMNS` so
they are applied to SQLite and Postgres alike, one column per transaction.

```
app_feedback  + priority           VARCHAR   Low|Normal|High|Urgent
              + severity           VARCHAR   Cosmetic|Minor|Major|Critical
              + assignee_email     VARCHAR   an Active Admin, or null
              + resolution         VARCHAR   what was actually done
              + first_response_at  VARCHAR   ISO, set on the first admin action
              + resolved_at        VARCHAR   ISO, set on reaching Fixed/Won't fix
              + updated_at         VARCHAR   ISO

feedback_events (new)
    id, feedback_id (indexed), at, actor, field, from_value, to_value
```

`GET /api/admin/feedback` response grows to
`{items, total, page, page_size, counts, facets}`. `items` keeps its current
shape plus the new fields, so the existing page would not break mid-deploy.

**Indexes need their own guarded block.** `index=True` on a SQLAlchemy column
only creates the index when `create_all` creates the *table*; on a table that
already exists it does nothing. A `_ADDITIVE_INDEXES` list mirroring
`_ADDITIVE_COLUMNS` issues `CREATE INDEX IF NOT EXISTS` per index.

## Risks & unknowns

- **`create_all` never adds a column.** A model change without a matching entry
  in `_ADDITIVE_COLUMNS` deploys cleanly and then 502s on the first query. This
  has taken GoYo production down once. Every new column goes in that list, and
  a test asserts the columns exist after startup.
- **Unmeasured is not zero.** `first_response_at` and `resolved_at` are null for
  every row that predates them. Response and resolution time must render as "—"
  for those, never as 0. This is recurring bug shape #1 and the easiest mistake
  to make here.
- **Removing the 500 cap must not create an unbounded query.** `page_size` is
  clamped server-side; there is no "all" option.
- **Offset pagination** degrades at very high offsets on Postgres. Fine at the
  volumes in play; keyset pagination is the upgrade path if a deep page ever
  gets slow.
- **CSV export is the one unbounded read.** It streams in chunks and is capped,
  rather than materialising every row in memory.
- **Privacy:** no endpoint in this work returns `user_email`. `from_account`
  stays a boolean. `install_id` is pseudonymous but is still a device
  identifier, so it is admin-only and goes in the privacy inventory.
- Assumed: current production volume is a closed test. The design targets
  correctness at scale, not a load-tested throughput number, and no load test is
  claimed.
