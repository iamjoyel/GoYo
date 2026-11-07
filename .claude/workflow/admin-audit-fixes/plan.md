# Admin audit fixes — A1, A3, A4, A5, A7

Worktree `.worktrees/admin-audit-fixes`, branch `fix/admin-audit-a1-a7`, from
`main` at `5933c04`. Findings and evidence:
`.claude/workflow/admin-audit-2026-11-07/report.md`.

## Recorded baseline — green, 2026-11-07

| Component | Command | Result |
|---|---|---|
| backend | `python -m py_compile main.py` | OK |
| backend | pytest, **64 entries read from `.github/workflows/ci-backend.yml`** | **1631 passed, 9 skipped** |
| admin_dashboard | `npm run lint` | clean |
| admin_dashboard | `npx tsc -b --noEmit` | clean |
| admin_dashboard | `npm run build` | clean |

**The first baseline run was red** — `test_r2_client.py` ×2,
`TypeError: Got unexpected keyword argument 'request_checksum_calculation'`.
Not a code regression: the repo pins **boto3/botocore 1.43.122** and the local
venv held **1.35.99**, and that argument arrived in botocore 1.36. CI installs
from `requirements-dev.txt` so it was always green there. Fixed by
`pip install -r requirements-dev.txt` into the shared venv; `pip check` clean.
**The worktree's `admin_dashboard` needed `npm ci`** before lint/tsc/build.

## Correction to the audit report

A3's consequence was overstated. The purge sweep runs off **`DeletedAccount`**
(`main.py:8000-8040`), not `DeletionRequest`, so a bogus status does **not**
block an actual erasure. What it does is drop the request out of the `Pending`
filter *and* out of the dashboard's pending-deletions count
(`main.py:3673`) — the request is lost from the workflow and nobody is told.
Still worth fixing; the mechanism is tracking, not erasure. The report will be
amended.

---

## Task 1 — A3: deletion-request status vocabulary

- **Files:** `backend/main.py:4200-4212`, `backend/test_admin_audit_fixes.py` (new)
- **Change:** reject any `status` outside `("Pending", "Approved", "Rejected")`
  with 422, before the row is touched. Vocabulary taken from the model default
  (`main.py:1034`), the seed rows (`2897-2899`) and the panel's own filter list
  (`DeletionRequests.tsx:9`).
- **Verify:** `?status=NOT_A_REAL_STATUS` → 422 and the row is unchanged; all
  three real values still → 200.

## Task 2 — A7: support reply must not invent a conversation

- **Files:** `backend/main.py:5269-5298`, tests
- **Change:** mirror the guard the sibling PATCH already carries
  (`main.py:5417-5427`): 404 unless the address has messages **or** a thread
  row. Validate **before** the `SupportMessage` is added, so a refused reply
  writes nothing.
- **Trade-off, deliberate:** an admin can no longer *start* a conversation
  from this route. The reply box only ever renders on an open thread
  (`Support.tsx`), and the broadcast notice composer is the tool for reaching
  someone who has not written in. Recorded so it is not read as an oversight.
- **Verify:** reply to a stranger → 404, and no `support_messages` or
  `support_threads` row appears; reply to a real conversation still → 200 and
  still clears the unread count.

## Task 3 — A5: safety-report assignee must be an active admin

- **Files:** `backend/main.py:14026-14028`, tests
- **Change:** reuse `_active_admin_addresses(db)` exactly as Feedback
  (`main.py:5872`) and Support (`main.py:5406`) do, including the 400 and its
  wording. An explicit empty value still unassigns.
- **Verify:** `assigned_to: "whoever picks it up first"` → 400; a real active
  admin → 200 and stored; `""`/null → unassigned.

## Task 4 — A4: content config gets an actor, an audit row and caps

- **Files:** `backend/main.py:4429-4449`, tests
- **Change:** add `actor: str = Depends(admin_actor)`; cap `hero_title` 200,
  `hero_subtitle` 500, `hero_image` 500, and `categories` to 50 entries of 60
  characters; `_audit(actor, "content_config_update", ...)` naming the keys
  that changed. Caps are far above any legitimate value, so no existing config
  is truncated. `dest_mode` validation stays as it is.
- **Verify:** a 5,000-character title → 422; a normal save → 200 **and** one
  new audit row; the row names what changed.

## Task 5 — A1: signing out revokes the session

- **Files:** `admin_dashboard/src/api.ts`, `src/auth.ts` (comment only),
  `src/components/Sidebar.tsx`, `src/components/Topbar.tsx`,
  `src/pages/Settings.tsx`
- **Change:** add `api.signOut()` — `POST /api/auth/logout`, then
  `auth.logout()` whatever the call returned. The three buttons call it.
- **`auth.logout()` stays local-only and keeps its current behaviour**, because
  the 401 interceptor (`api.ts:20-32`) calls it: making *that* path hit the
  network would fire a request with a token the server has already refused,
  and a 401 on the logout call would re-enter the interceptor. The revoke
  belongs on the deliberate click, not on the failure path.
- **Signing out must never be blocked by the network.** The local teardown runs
  in a `finally`, so a failed revoke still signs the admin out of this browser.
- **Verify:** clicking Log out issues `POST /api/auth/logout` with the Bearer
  header and lands on Login; with the backend stopped it still signs out
  locally; the presented token is rejected afterwards.

---

## Order and risk

Backend first (tasks 1-4), each independent and compiling on its own, then the
frontend. Task 5 is the only one that changes a user-visible flow.

The riskiest is **task 2**: it turns a silently-succeeding write into a 404.
The existing support tests cover reply on a real conversation, so a regression
there shows up immediately.

Phase 6 review is **mandatory** — task 5 touches authentication and task 3
touches moderation.
