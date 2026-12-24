# Admin bell — plan

Baseline at `fd77a57`, recorded in the worktree:

| component | check | result |
|---|---|---|
| admin_dashboard | `npm run lint` | clean |
| admin_dashboard | `npx vitest run` | 478 passed, 29 files |
| admin_dashboard | `npm run build` (VITE_API_ORIGIN set) | 865 ms |
| backend | CI file list, CI env | see below |

A local `npm run build` without `VITE_API_ORIGIN` is a FALSE RED -- the config
refuses a production build that would call localhost. CI sets it.

---

## Group A — backend

### Task A1 — the watermark table
- **Files:** `backend/main.py` (with the other admin models, before
  `Base.metadata.create_all` at ~3047)
- **Change:** `class AdminBellSeen(Base)`, `__tablename__ = "admin_bell_seen"`,
  `user_id` Integer primary key (FK `users.id`, ondelete CASCADE), `seen_at`
  String, and five nullable Integer marks: `last_case_id`,
  `last_feedback_id`, `last_photo_id`, `last_signup_id`, `last_deletion_id`.
  Docstring must say: keyed by id and not the address, because the
  login-email change flow would orphan a row keyed by address; NULL marks
  mean the bell has never been opened; and that this is a NEW TABLE so it
  must NOT be added to `_ADDITIVE_COLUMNS`, which would ALTER a table that
  does not exist.
- **Verify:** `python -c "import main"` then
  `pytest test_schema_migrations.py test_schema_lock.py -q`
- **Done when:** both pass and the table is in `Base.metadata.tables`.

### Task A2 — let every admin ask
- **Files:** `backend/admin_roles.py` (`_SELF`), `backend/test_admin_roles.py`
- **Change:** add `(_GET, r"/api/admin/attention")` and
  `(("POST",), r"/api/admin/attention/seen")` to `_SELF`, beside
  `/api/admin/me`, with a comment saying the route answers only the figures
  the caller's role could act on, so entry is deliberately open to all four.
- **Verify:** `pytest test_admin_roles.py -q`
- **Done when:** a test asserts all four roles are `allows`ed both, and that a
  Support Agent is still refused `/api/admin/stats`.

### Task A3 — the counts, one function
- **Files:** `backend/main.py`
- **Change:** `_attention_counts(db, role, mark)` returning the dict in
  design.md. Rules, each of which is a test below:
  - cases: `new`, `urgent`, `total` exactly as `/api/admin/cases/attention`
    computes them today (reuse, do not restate: the overlap bug it documents
    must not come back), plus `since_seen` = count with `id >` mark.
  - support: `unread` = distinct (email, conversation_id) over unread user
    messages, scope ALL -- the bell is not the list and has no `kind` filter.
  - feedback: `new` = status New; `since_seen` by id.
  - photos: `waiting` = `moderation_status == "pending"` OR id in open
    reports' photo_ids -- a COUNT, never the review route's 200-row list.
  - deletions: `pending` = status Pending; `since_seen` by id.
  - travellers: `since_seen` = `audit_logs` rows with
    `action == "signup_completed"` and `id >` mark.
  - every `since_seen` ABSENT when its mark is NULL, never 0.
  - keys the role may not see absent, never 0.
- **Verify:** `pytest test_admin_bell.py -q` (new file, written in A4)
- **Done when:** the function exists and is pure of HTTP.

### Task A4 — GET /api/admin/attention
- **Files:** `backend/main.py`, new `backend/test_admin_bell.py`
- **Change:** the route, `Depends(admin_actor)`, reading the caller's row and
  role. Docstring: what the dot counts and why travellers are not in it.
- **Verify:** `pytest test_admin_bell.py -q`
- **Done when:** tests cover each role's key set, the overlap case (one case
  New AND Urgent counted once in `total`), and absent-vs-zero.

### Task A5 — POST /api/admin/attention/seen
- **Files:** `backend/main.py`, `backend/test_admin_bell.py`
- **Change:** upsert the caller's row with the current MAX id of each source
  and `seen_at`, then answer the same shape as the GET.
- **Verify:** `pytest test_admin_bell.py -q`
- **Done when:** a test shows `since_seen` drops to 0 after a seen, rises
  again when a new row arrives, and that a second admin's marks are untouched.

### Task A6 — the deferred sensitive flag
- **Files:** `backend/main.py` (`_admin_conversation_view`),
  `admin_dashboard/src/api.ts` (`SupportConversationCase`),
  `admin_dashboard/src/pages/Support.tsx`, `backend/test_support_conversations.py`
- **Change:** add `"sensitive": report.reason in _CASE_HIGH_PRIORITY_REASONS`
  to `case_view`; add `'sensitive'` to the Pick; pass
  `openCase.case?.sensitive ?? false` to `MessageFiles` in the case
  transcript, replacing the `false` and its comment.
- **Verify:** `pytest test_support_conversations.py -q` and
  `npx vitest run src/pages/Support.test.tsx`
- **Done when:** a test shows an explicit-reason case warns on its tiles and a
  non-explicit one does not.

## Group B — the panel

### Task B1 — types and calls
- **Files:** `admin_dashboard/src/api.ts`
- **Change:** `AdminAttention` with every group optional (absent = not for
  this role), `api.attention()` and `api.attentionSeen()`. Remove nothing yet.
- **Verify:** `VITE_API_ORIGIN=... npm run build`
- **Done when:** it typechecks.

### Task B2 — the bell
- **Files:** `admin_dashboard/src/components/Topbar.tsx`
- **Change:** one `attention()` through `pollWhileVisible(..., 60_000)`,
  replacing both `getDeletionRequests` and `caseAttention`. Rows render only
  for groups present. Opening the bell calls `attentionSeen()` and takes its
  answer. A failed poll leaves the last good figures and never writes zeros.
- **Verify:** `npx vitest run src/components/Topbar.test.tsx`
- **Done when:** the old two calls are gone from the file.

### Task B3 — the bell's tests
- **Files:** `admin_dashboard/src/components/Topbar.test.tsx`
- **Change:** rewrite for the single call. Must pin: the dot excludes
  travellers; a group the role lacks renders no row; a failed poll keeps the
  previous numbers rather than showing zero; opening marks seen once, not on
  every render; each row navigates to the filter it promises.
- **Verify:** `npx vitest run`
- **Done when:** every new test is mutation-checked.

## Group C — finish

### Task C1 — baseline, map, review
- Re-run both baselines and compare; update `CODEBASE_MAP.md` for the new
  table, the two routes and the bell; `/code-review high`; write
  `.claude/workflow/admin-bell/review.md`.
