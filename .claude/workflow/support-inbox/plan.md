# Support inbox — plan

Worktree `.worktrees/support-inbox`, branch `feat/support-inbox`, from `main`
at `09081f2`.

## Recorded baseline — green, 2026-10-17

| Component | Command | Result |
|---|---|---|
| backend | `python -m py_compile main.py` | OK |
| backend | pytest, **30 entries read from `.github/workflows/ci-backend.yml`** | **990 passed, 9 skipped** |
| admin_dashboard | `npm run lint` | clean |
| admin_dashboard | `npm run build` | clean |

The 9 skips are the Postgres-gated tests; CI runs them and reports 999.
**Re-read the workflow file for the list — never quote one from memory.** A
stale 18-file list was used as a gate earlier in this project and missed the
file where a regression later turned up.

Backend test command, from `.worktrees/support-inbox/backend`:

```
GOYO_DATABASE_URL="sqlite:///<abs>/backend/_t.db" GOYO_SEED_SAMPLE=0 \
GOYO_R2_ENDPOINT= GOYO_R2_ACCESS_KEY_ID= GOYO_R2_SECRET_ACCESS_KEY= \
GOYO_R2_BUCKET= GOYO_R2_PUBLIC_BASE= GOYO_RESEND_API_KEY= \
"O:/GoYo App/backend/venv/Scripts/python.exe" -m pytest <files> -q
```

---

## A · The thread record

### Task 1 — `SupportThread` model
- **Files:** `backend/main.py`, after `SupportMessage` (~line 850)
- **Change:** `class SupportThread(Base)`, `__tablename__ = "support_threads"`:
  `user_email` (String, primary key — one thread per traveller),
  `status` (String, default `"Open"`), `assignee_email` (String, nullable),
  `resolved_at` (String, nullable), `updated_at` (String, nullable). Add
  `SUPPORT_STATUSES = ("Open", "Resolved")` beside `SUPPORT_MAX_LEN`.
  A new table, so `create_all` builds it — **do not** add it to
  `_ADDITIVE_COLUMNS`. Docstring states the lazy rule: no row means Open and
  unassigned, and rows are never backfilled.
- **Verify:** `python -m py_compile main.py`
- **Done when:** compiles; `inspect(engine).get_table_names()` includes it.

### Task 2 — Pin the lazy semantics
- **Files:** `backend/test_admin_support.py` (new)
- **Change:** scratch-DB preamble copied from `test_admin_feedback.py`. Tests:
  the table exists; a conversation with no `support_threads` row reads as
  `status="Open"` and `assignee_email=None` from the list endpoint; no row is
  created merely by listing or reading a thread.
- **Verify:** run it; register the file in `.github/workflows/ci-backend.yml`.
- **Done when:** green and in CI's list.

## B · The list stops carrying messages

### Task 3 — RED: thread-list tests
- **Files:** `backend/test_admin_support.py`
- **Change:** write before changing the endpoint and confirm the failure.
  Cover: `page`/`page_size` and the clamp; threads ordered by last activity,
  newest first; **the response contains no `messages` key at all**; `unread`
  counts only unread *user* messages; `last_at` is the newest message's time;
  `preview` is that message's text; `waiting` and `counts` are **whole-table**,
  not the page; `status` filter matches rows with no thread record via
  `COALESCE`; `assignee` filter; `user_name` resolves from `users` and falls
  back to the address.
- **Verify:** red for the right reason; paste it.

### Task 4 — GREEN: rewrite `GET /api/admin/support`
- **Files:** `backend/main.py` (~line 4322)
- **Change:** one grouped query over `support_messages` —
  `MAX(created_at) AS last_at`, `SUM(CASE WHEN sender='user' AND NOT read …)
  AS unread` — `GROUP BY user_email`, **LEFT JOIN `support_threads`** (filter
  on `func.coalesce(SupportThread.status, "Open")`) and **LEFT JOIN `users`**
  for the name, which kills the per-thread lookup. Paginate; `page_size`
  clamped 1..100. Previews come from **one second bounded query** over just
  the page's addresses — not a correlated subquery per row. Response:
  `{threads, total, page, page_size, waiting, counts}`; `waiting` and `counts`
  computed over the whole table.
- **Verify:** task 3 green; full suite ≥ 990.
- **Done when:** no response path loads every message, and nothing queries per
  thread.

### Task 5 — `GET /api/admin/support/{email}`
- **Files:** `backend/main.py`, `backend/test_admin_support.py`
- **Change:** one conversation: `{thread, messages}` where `thread` carries
  the COALESCEd status/assignee and `messages` are that address's messages.
  **Corrected 2026-10-17** — the first draft said "oldest-last, capped at 200
  (newest kept)", which reads as newest-first and contradicts itself. Take the
  **newest** `SUPPORT_MESSAGE_MAX = 200` and return them **ascending**
  (oldest first, newest last), the way a conversation reads and the way the
  page already renders it: order desc, limit, reverse — *not* order asc with a
  limit, which would return the 200 oldest and hide everything recent. 404
  when the address has no messages **and** no thread row.
  **ROUTE ORDER:** declare any literal `/api/admin/support/<word>` route above
  this one — an address is a path segment and would swallow it. Note it in a
  comment, as the feedback routes do.
- **Verify:** found, not-found, cap, and that reading creates no thread row.

## C · Resolve and assign

### Task 6 — RED: PATCH tests
- **Files:** `backend/test_admin_support.py`
- **Change:** status must be in `SUPPORT_STATUSES`; `resolved_at` is stamped
  on reaching Resolved and **cleared on reopening**; `assignee_email` accepted
  only for an **Active Admin** (reuse `_active_admin_addresses`), null
  unassigns, a suspended admin and a non-admin are both 400; the thread row is
  **created on first write** for a conversation that had none; `updated_at`
  moves; the change is audited.
- **Verify:** red.

### Task 7 — GREEN: `PATCH /api/admin/support/{email}`
- **Files:** `backend/main.py`
- **Change:** get-or-create the `SupportThread`, apply status/assignee, keep
  the stamps, `_audit(actor, "support_thread_update", target=email,
  detail=status)`. Return the updated thread.
  **Amended 2026-10-17, after the task shipped.** Plain get-or-create means
  any address creates a row, so a typo in the URL writes a stranger's email
  into `support_threads` — a personal-data row for someone who was never in
  support, in the table the purge sweep now has to clean. PATCH therefore
  404s on **the detail GET's exact condition**: no messages *and* no row.
  Not "has messages", so a thread whose messages were purged can still be
  resolved from the list that is still showing it. Every pre-existing PATCH
  test targets an address with messages, so none of them changed.
- **Verify:** task 6 green; full suite.

### Task 7b — Purge the thread row with the traveller's data
- **Files:** `backend/main.py` (`purge_personal_data`, ~line 6914),
  `backend/test_admin_support.py`
- **Change:** add `support_threads` beside the existing `support_messages`
  entry:
  ```python
  _n("support_threads", db.query(SupportThread)
     .filter(SupportThread.user_email == email)
     .delete(synchronize_session=False))
  ```
- **Why this is not a footnote.** `support_threads` is keyed **on the
  traveller's email**. The purge sweep is what answers a deletion request, and
  it deletes `support_messages` under a comment calling that "the one personal
  table this sweep had missed". This design adds a second one. Nothing leaks
  from tasks 1–5 because no path there writes a row — it goes live the moment
  task 7's PATCH or task 8's reply creates one, which is why it must land in
  the same package.
- **Verify:** a test that creates a thread row (via PATCH), runs the purge for
  that address, and asserts the row is gone and the address appears nowhere in
  `support_threads`.
- **Done when:** a purged traveller leaves no row behind.

### Task 8 — Reply touches the thread
- **Files:** `backend/main.py` (`admin_support_reply`), tests
- **Change:** on reply, get-or-create the thread row and set `updated_at`.
  **Leave the existing read-marking bulk update exactly as it is** — it is
  correct and already audited. A reply does not change status: answering is
  not the same as closing, and deciding otherwise would silently resolve
  threads an admin meant to keep open.
- **Verify:** existing support tests still pass; a reply on a fresh
  conversation creates the row.

## D · The page

### Task 9 — API client
- **Files:** `admin_dashboard/src/api.ts`
- **Change:** `SupportThreadSummary`, `SupportThreadDetail`, `SupportQuery`
  types; `supportThreads(query)`, `supportThread(email)`,
  `updateSupportThread(email, patch)`. **`supportThreads` replaces the current
  call and its response shape changes** — the page is its only caller and they
  land together.
- **Verify:** `npx tsc -b --noEmit`

### Task 10 — Paginated list + per-thread conversation
- **Files:** `admin_dashboard/src/pages/Support.tsx`
- **Change:** the list renders summaries from the server with pagination
  (follow `Users.tsx`'s footer, including its care over 0 and 1). Selecting a
  thread fetches that conversation. Keep: the reply box and its behaviour, the
  broadcast notice composer, the `panel-scroll` caps, and the contrast fixes —
  thread-list buttons **must keep `color: var(--text)`**, since a `<button>`
  does not inherit it and this list was once black on near-black.
- **Verify:** build; the browser shows one page and loads a conversation on
  selection, with one request per selection.

### Task 11 — Status filter, assignee picker, resolve/reopen
- **Files:** `admin_dashboard/src/pages/Support.tsx`
- **Change:** an Open/Resolved/All segment (counts from `counts`), an assignee
  select from `api.feedbackAssignees()` — the same Active-Admin list, reused
  rather than duplicated — and a Resolve/Reopen control on the open
  conversation. Invoke `anthropic-skills:apple-design` before styling.
- **Verify:** each filter narrows `total` server-side; resolving moves the
  thread between segments.

### Task 12 — Responsive and regression pass
- **Files:** none expected
- **Change:** Support at 375 / 768 / 1440 — no document overflow, no
  black-on-black, conversation usable at 375. Re-walk the other nine routes.
- **Verify:** 0 overflow, 0 console errors, measured not eyeballed.

---

## Order and risk

Backend first; the tree compiles after each task. Task 4 changes the response
shape, so task 9 and 10 must land before the page is exercised — between task
4 and task 10 the Support page is knowingly broken in the worktree.

`COALESCE(status,'Open')` is the detail most likely to be dropped: without it,
filtering by Open hides every conversation nobody has touched, which is most
of them.

## Phase 7 cleanup

A temporary `wt-support-*` entry will be added to the **main checkout's**
`.claude/launch.json` (absolute interpreter path — a worktree has no `venv`).
Revert it before merging.
