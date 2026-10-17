# Support inbox — design

## Problem

`GET /api/admin/support` runs `db.query(SupportMessage).all()` — **every
message ever sent, with no limit of any kind** — builds every conversation with
its complete history into one response, and then runs **one more query per
thread** to look up the traveller's name. The page polls it every 30 seconds.

At a thousand travellers with ten messages each, one open admin tab pulls ten
thousand messages and fires a thousand user queries twice a minute. The
Feedback page at least had a 500-row cap before its rebuild; this has none.

Two things the page also cannot do: say a conversation is finished, or say who
is handling it. Both were asked for, and neither has anywhere to live, because
**a thread is not a record** — it is whatever you get by grouping
`support_messages` on `user_email`.

## Approach

**A thread becomes a row.** New `support_threads` table keyed on the
traveller's address, holding `status`, `assignee_email`, `resolved_at` and
`updated_at`. Everything else about a thread stays derived from its messages.

**Rows are created lazily, never backfilled.** A thread with no row is Open and
unassigned; the row appears the first time someone resolves or assigns it. The
list reads it through a LEFT JOIN with `COALESCE(status, 'Open')`. Chosen over
backfilling a row per existing conversation because the additive migration
block is explicitly "nullable and additive only — this must never move or
rewrite data", and a backfill is exactly that.

**The list stops carrying messages.** It returns one page of thread
*summaries* — address, name, last-message time, preview, unread count, status,
assignee. Messages arrive from a per-thread endpoint when a conversation is
opened. This is the change that actually fixes the problem: the response stops
scaling with total message volume and starts scaling with page size.

**The N+1 becomes a join.** `users` is joined in the same query instead of one
lookup per thread.

Rejected: keeping the single endpoint and capping it. That caps the symptom —
the admin would silently stop seeing older conversations, which is how the
Feedback list came to disagree with its own counts.

## Scope

**In scope**

- `support_threads` table; additive, lazily populated.
- `GET /api/admin/support` → paginated thread summaries, filterable by status
  and assignee, with whole-table `waiting` and status counts. No messages.
- `GET /api/admin/support/{email}` → one conversation's messages, capped,
  plus its thread record.
- `PATCH /api/admin/support/{email}` → status and assignee, audited.
- Reply keeps its current behaviour and additionally touches the thread row.
- Page rebuilt: paginated thread list, status filter, assignee picker,
  resolve/reopen, conversation loaded per thread.

**Out of scope** — asked about and not chosen, or deliberately deferred

- **Search across conversations** (offered, not chosen). The thread list is
  paginated without it, so finding an old conversation means paging. Worth
  revisiting.
- Internal notes, SLA/response-time tracking, canned replies, attachments.
- Marking read on open — reply continues to be what clears the unread count,
  unchanged.
- The broadcast notice composer is untouched.

## Touched surfaces

- `backend/main.py` — `SupportThread` model, `_ADDITIVE_COLUMNS` not needed
  (new table), the three endpoints, the reply path.
- `backend/test_admin_support.py` — new.
- `admin_dashboard/src/api.ts`, `src/pages/Support.tsx`.
- Flutter: **untouched**. The traveller-facing side of support is unchanged.

## Data & API changes

```
support_threads (new table — create_all makes it; no additive entry)
    user_email   (PK / unique, indexed)
    status       Open | Resolved          (absent row = Open)
    assignee_email                        (an Active Admin, or null)
    resolved_at  ISO, null unless Resolved
    updated_at   ISO
```

`GET /api/admin/support` response changes shape from
`{threads:[…with messages…], waiting}` to
`{threads:[…summaries…], total, page, page_size, waiting, counts}`.
**This is a breaking change to that endpoint**, and the admin page is its only
caller.

Index needed on `support_messages.user_email` for the GROUP BY — it already
has one.

## Risks & unknowns

- **The list query is a GROUP BY over `support_messages`.** Paging a grouped
  query is fine, but the per-page "last message preview" must not become a
  correlated subquery per row — it is a second bounded query over just the
  page's addresses.
- **`COALESCE(status,'Open')` must be used everywhere**, or filtering by Open
  silently omits every conversation nobody has touched — which is most of them.
- **Breaking the response shape** means the page and the endpoint must ship
  together. They are in one repo and one deploy, so this is a sequencing note,
  not a risk.
- **Assignment reuses the Feedback rule**: an Active Admin only, validated
  server-side, and the address returned is an admin's own. No traveller
  address is added to any response that does not already carry it — note that
  unlike Feedback, Support legitimately *does* carry the traveller's address,
  because replying to them is the entire point of the page.
- Production volume is small today, so none of this will feel different until
  it does. The correctness checks are what prove it, not the stopwatch.
