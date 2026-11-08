# GoYo admin panel — security, bug and performance audit

**Date:** 2026-11-07 · **Tree:** `5933c04` · **Method:** read-only inspection
plus reproduction against a local SQLite backend (`backend/dev_sqlite.py`).
**No production data was read, written or deleted.** Production was touched
only by unauthenticated header checks and read-only `SELECT`s.

---

## 1 · Executive summary

The admin panel is in better shape than this report's length suggests. The
authorisation gate is sound, there is no SQL injection, no unsafe rendering,
and the moderation engine is unusually careful. **Nothing found is Critical.**

What the pass found is a consistent pattern rather than scattered defects:
**the newest and most sensitive surfaces did not inherit the rules the older
ones were fixed to follow.** Three admin surfaces assign work to an admin;
two validate the assignee and the moderation queue does not. Two routes
get-or-create a support thread; one guards against typos and the other does
not. Eight pages distinguish "failed to load" from "nothing here"; Content
Manager does not. Each is small. Together they are the cost of fixing things
page-by-page rather than rule-by-rule.

**17 findings: 1 High, 5 Medium, 9 Low, 2 architectural/informational.**

Scope note: an earlier functional pass (2026-10-16, 14 findings) and a
repo-wide security audit (2026-10-31, 33 findings, PRs #38/#39/#40) already
covered much of the ground. Both were verified as **deployed and live** today
rather than assumed. This pass deliberately targets what neither examined:
the admin React app's own logic, `Safety.tsx`, and admin RBAC.

---

## 2 · Confirmed security findings

| # | Finding | Sev | Location | Root cause | Fix | Status |
|---|---|---|---|---|---|---|
| A1 | **Signing out does not end the session.** The 12-hour admin token stays valid after "Log out". | **High** | `auth.ts:27-30`; buttons at `Sidebar.tsx:64`, `Topbar.tsx:111`, `Settings.tsx:109` | `auth.logout()` clears `localStorage` and fires a DOM event. The backend's `POST /api/auth/logout` (`main.py:3256`) revokes server-side — the panel never calls it. | Call the logout endpoint, then clear local state. | **Fixed** |
| A2 | **The user list discloses home address, phone, DOB and gender for every traveller** — none of which the page renders. | Medium | `main.py:4047` (`UserSchema`, `main.py:2200-2218`); consumer `Users.tsx:36` | `response_model=List[UserSchema]` returns the full profile; the table shows only name, email, role, status, joined. | A narrow `AdminUserRow` schema with the five rendered fields. | **Fixed** |
| A3 | **A GDPR deletion request can be driven into an arbitrary status.** | Medium | `main.py:4200-4209` | `status: str` is a bare query parameter written straight to `req.status` with no vocabulary check. | Validate against the allowed set, as `users/{id}/status` does at `main.py:4119`. | **Fixed** |
| A4 | **Rewriting the app's home screen for every traveller writes no audit row, and no field has a length cap.** | Medium | `main.py:4429-4449` | Route declares no `admin_actor` and calls no `_audit`; `hero_title`/`hero_subtitle`/`categories`/`hero_image` are written unbounded. | Add the actor dependency, an audit row, and length caps. | **Fixed** |
| A5 | **A safety report can be assigned to anyone — or to free text.** The moderation queue is the one assignee surface with no validation. | Medium | `main.py:14026-14028` | `r.assigned_to = data.assigned_to.strip()[:120]`. Feedback (`main.py:5872`) and Support (`main.py:5406`) both whitelist against `_active_admin_addresses`; Safety does not. | Reuse `_active_admin_addresses`, as the siblings do. | **Fixed** |
| A6 | **No rate limiting on `/api/admin/*` at all** — including the 50,000-row CSV export and the all-travellers notice fan-out. | Medium | `main.py:1744` (limiter scoped to `/api/auth/`), export at `main.py:6014` | The gate's limiter branch covers `/api/auth/` only; the `/api/admin` branch imposes no budget. | A modest per-account budget on the export and the notice fan-out. | **Fixed** |
| A7 | **Replying to support fabricates a thread for any address.** | Low | `main.py:5269-5294` | No existence check. The sibling `PATCH /support/{email}` (`main.py:5417-5427`) **does** guard this, with a comment explaining why: *"a typo in the address writes a stranger's email into support_threads."* | Apply the same guard to reply. | **Fixed** |
| A8 | **Admin image upload writes no audit row and has no actor.** | Low | `main.py:3622-3625` | Three-line handler with no `admin_actor`, no `_audit`. | Add both. | **Fixed** |
| A9 | **A `Pending` admin gets a valid OTP token and is then refused.** | Low | issuer `main.py:3099`/`3190` (`status != "Suspended"`) vs gate `main.py:1768` (`status == "Active"`) | The two checks disagree. | Align the issuer with the gate. | **Fixed** |
| A10 | **Server-supplied image URLs are rendered verbatim.** A stored `image_url` beginning `http` goes straight into `<img src>`; CSP allows `img-src https:`. | Low | `api.ts:35-38`; sinks in `ContentManager.tsx` ×7, `Locations.tsx` ×3 | Pass-through by design. Reachable only by an admin who can already set the field, so impact is a beacon, not script execution. | Restrict to the API origin and R2, or tighten `img-src`. | **Fixed** |

### Evidence for the four I reproduced

```
A3  PUT /api/admin/deletion-requests/1/status?status=NOT_A_REAL_STATUS
    → 200 {"status":"success"};  list now shows  {'id': 1, 'status': 'NOT_A_REAL_STATUS'}

A4  PUT /api/admin/content/config  with a 5000-char hero_title
    → 200;  stored length 5000;  audit rows before 168 → after 168   (no record)

A5  PATCH /api/admin/safety/reports/1  {"assigned_to": "whoever picks it up first"}
    → 200, assigned_to = 'whoever picks it up first'
    same move on feedback → 400 {"detail":"Assignee must be an active admin"}
    same move on support  → 400 {"detail":"Assignee must be an active admin"}

A7  POST /api/admin/support/reply  {"email":"ghost-nobody@nowhere.invalid", ...}
    → 200 {"status":"sent"};  a thread for that address now exists

A2  GET /api/admin/users → 19 rows, each carrying
    ['address','dob','first_name','gender','last_name','phone_no']
    none of which Users.tsx renders.  password absent, token null — both correct.
```

**A3, stated accurately.** A deletion request moved to a status no filter
matches is neither pending, approved nor rejected — it leaves the Pending
queue *and* the dashboard's pending-deletions count (`main.py:3673`) without
being actioned and without anyone being told.

*Corrected after the first draft of this report, which called it "a
data-protection obligation quietly dropped".* That overstated the mechanism:
the purge sweep runs off **`DeletedAccount`** (`main.py:8000-8040`), not
`DeletionRequest`, so a bogus status never blocked a real erasure. This table
is a tracking queue. The finding stands — unvalidated input that loses a
request — but it is a workflow failure, not a failed deletion.

---

## 3 · Functional bugs

| # | Finding | Sev | Location | Status |
|---|---|---|---|---|
| B1 | **An outage on Content Manager reads as "No highlights yet."** Three of four loads are discarded with `.catch(() => {})`; the page has no loading state and never imports `LoadError`. | Medium | `ContentManager.tsx:31-37` | **Fixed** |
| B2 | Same shape on the Analytics audit panel: a failed load renders "No audit events yet." | Low | `Analytics.tsx:67,79` | **Fixed** |
| B3 | **Feedback's pager disagrees with itself** — `disabled` reads `shown.page`, the click steps `query.page`. A second Next before the first answer overshoots. | Low | `Feedback.tsx:1382-1392` | **Fixed** |
| B4 | Escape in the Feedback detail sheet discards whatever is being typed. `Modal.tsx:28-30` guards this; `DetailDrawer` hand-rolls its own and does not. | Low | `Feedback.tsx:350-354` | **Fixed** |
| B5 | A safety report's Resolution field never re-syncs after save, so a server-normalised value is not shown. | Low | `Safety.tsx:420` | **Fixed** |
| B6 | **Destructive actions with no confirmation**: promoting a user to Admin, rejecting a deletion request (approve *is* confirmed), and deciding an appeal — which the UI itself calls final. | Low | `Users.tsx:196`, `DeletionRequests.tsx:115`, `Safety.tsx:652-657` | **Fixed** |

B1 and B2 are **recurring bug shape #2** (network failure stated as fact) — the
same defect finding F6 fixed across five pages on 2026-10-16. Content Manager
and the Analytics audit panel were missed in that sweep.

B3 is the defect fixed in `Support.tsx:500-520` last session, where the fix
carries a comment explaining it. Feedback was never updated to match.

**All six were fixed on 2026-11-08** (`.claude/workflow/admin-audit-fixes-3/`,
merged `fc6ac63`, live on the panel the same day). Two things came out of
doing it that this report had not recorded:

- **B1 is not cosmetic.** `config` falls back to empty strings and
  `api.saveConfig` is a full `PUT`, so after a failed config load the form
  showed blanks that looked like real content, and both **Save changes** and
  the one-click destinations toggle would have written them over the live
  home page for every traveller in the app — hero title, subtitle, categories
  and image. That is recurring shape #6 sitting underneath shape #2. Both
  write paths now refuse to run from defaults.
- **Locations had the same bug one modal further in**, found by grepping B1's
  siblings rather than by this audit: `getCategories` swallowed its failure,
  so the category manager said *"No categories yet — add one above."* and
  invited an admin to re-create categories that already exist. Fixed with the
  rest. The sweep's own lesson, again: when fixing one surface, grep for its
  siblings.

---

## 4 · Performance — pre-emptive, not remedial

**Nothing is slow today.** Production is 24 users, 33 places, 240 audit rows,
21 MB total; the largest table is `telemetry_events` at 1,371 rows. These are
recorded because the app reached Google Play on 2026-10-15 and the App Store
on 2026-11-06, so the volume that makes them bite is plausibly weeks away.

| # | Finding | Location |
|---|---|---|
| C1 | **Six admin list endpoints are bare `db.query(X).all()` with no limit** — users, coins, places, deletion-requests, highlights, destinations. The exact shape the Feedback and Support rebuilds removed. | `main.py:4047, 3629, 8754, 4195, 4214, 4352` |
| C2 | Five pages hold the whole table and filter in the browser; Coins has no pagination at all. | `Users.tsx:36`, `Coins.tsx:48`, `Locations.tsx:87`, `DeletionRequests.tsx:20`, `ContentManager.tsx:31-37` |
| C3 | The notification bell refetches the deletion-request list on **every route change**, duplicating what the page itself fetches. | `Topbar.tsx:24-28` |
| C4 | Once a Feedback search term exists, every unrelated filter, sort and page change is also delayed 300 ms. | `Feedback.tsx:711-714` |
| C5 | Content Manager fetches every place on mount solely to populate a picker that shows 8 rows. | `ContentManager.tsx:34` |

`/api/admin/coins` is two full table scans joined in Python — correct, and
worth revisiting only alongside C1.

---

## 5 · Build and release

| # | Finding | Sev | Location |
|---|---|---|---|
| D1 | **The release bundle points at `localhost`.** `cd.yml`'s `web-bundles` job builds with no `VITE_API_ORIGIN`, and `api.ts:6-7` falls back silently to `http://localhost:8000`, so `admin-dashboard-dist.zip` is non-functional. | Low | `.github/workflows/cd.yml:50-55` |

Latent, not live: the deployed panel is built by Cloudflare Workers Build,
which supplies the variable from project settings, and `cd.yml` has never run
(no `v*` tags exist). It is a trap waiting for the first release.

---

## 6 · Architectural, recorded rather than fixed

| # | Observation |
|---|---|
| E1 | **There is exactly one admin tier.** Roles are `User`/`Host`/`Admin` (`main.py:4145`); the only authorisation check is `role == "Admin" and status == "Active"` (`main.py:1768`). Every Active admin can call all 57 admin routes — approve deletions (which run `purge_personal_data`), issue moderation actions, read decrypted evidence, mint coins. Guards exist against *self*-destruction (cannot suspend, delete or demote the last Admin; promotion writes a `critical` audit row) but there is no least privilege. At a one-admin team this is reasonable; it should be an accepted risk on the record, not an accident. |
| E2 | **22 admin GETs write no audit row**, including the full support transcript and the whole user list. The CSV export is audited (`main.py:6043`) precisely because it is a bulk extraction. By that logic `GET /api/admin/users` deserves the same. |

---

## 7 · Checked and found sound

Recorded so it is not re-audited:

- **The admin gate.** `main.py:1737-1787` matches on `request.scope["path"]`
  (the audit #7 fix), requires Admin + Active + `amr == "otp"`, and writes a
  rate-limited audit row on refusal. All 57 admin routes sit behind it,
  including the two that declare no actor — the middleware is innermost, so
  the 401 lands before FastAPI parses a body. No path shape escapes it.
- **No SQL injection.** Every `text()` in an admin path is parameterised; the
  two f-string statements iterate hard-coded tuples. Request-driven filters
  go through the ORM, with `_like_escape` neutralising wildcards.
- **No unsafe rendering.** No `dangerouslySetInnerHTML`, `eval`, `innerHTML`,
  `srcdoc` or `javascript:` anywhere in `src/`. `Safety.tsx:359-362` renders
  evidence as plain text with a comment saying why.
- **The moderation engine is careful.** Appeals cannot be decided twice
  (409, `main.py:14279`); overturning only revokes a live action; a suspension
  records whether *it* owns the user's status, so lifting it cannot undo a
  deletion; reports attached to an action are cross-checked to be about that
  person; admins cannot be moderation-suspended.
- **Reading safety evidence is gated and audited** — a ≥10-character written
  reason, plus a `warning` row carrying the reason and the caller's IP.
- **Passwords never leave the backend**; `UserSchema` has no password field
  and `token` serialises as null outside login.
- **Mass assignment is contained**: every `**spread`/`setattr` loop is fed by
  a pydantic model, and the place updater uses `exclude_unset` deliberately.
- Live: all six security headers on `admin.goyonders.com`; `/api/admin/*`
  401s unauthenticated; a CORS preflight from a hostile origin is refused.
- The VM runs the same commit as main, as **non-root `uid=10001`**, 0 restarts.

---

## 8 · Still open from the 2026-10-31 audit — re-verified today

These need you, not code:

1. **The GHCR image is still anonymously pullable** (`200` today). Audit #15.
2. **`GOYO_ALERT_EMAIL` is unset** — the alerting built in audit round 5 (#18)
   has never fired. Built, shipped, switched off.
3. **No container memory/CPU/pids limits** (`memory=0 nanocpus=0`). Audit #24.

---

## 9 · Could not test

- **Cross-admin behaviour.** There is one admin account, so "can admin B undo
  admin A's action" is read from the code, not exercised.
- **Real moderation data.** Production has no safety reports; A5 was proven
  against a seeded local row.
- **Cloudflare Workers Build settings.** Whether `VITE_API_ORIGIN` is set
  there is not visible from the repository; D1 is inferred for the release
  artifact only, and the live panel demonstrably reaches the real API.
- **Load behaviour at volume.** Section 4 is reasoning from code shape and row
  counts, not measurement — there is not enough production data to measure.

---

## 10 · Suggested order

1. **A1** — one call, closes a real session-lifetime hole.
2. **A3, A5** — input validation on the two surfaces where being wrong has
   consequences (deletion requests, moderation).
3. **A4, A8, E2** — close the audit-trail gaps.
4. **B1, B2** — finish the F6 sweep the October pass started.
5. **A2** — narrow the user payload.
6. **B3–B6**, then **C1** when traffic justifies it.

**A1, A3, A4, A5 and A7** were fixed first, merged `135913a` and deployed
2026-11-07 (`.claude/workflow/admin-audit-fixes/`). **A2, A6, A8, A9 and
A10** followed in a second pass (`.claude/workflow/admin-audit-fixes-2/`),
which also closed two things the pass itself turned up:

- **`joined` is a nullable column** and the response model declared it `str`,
  so one row without a joined date failed validation for the whole list and
  the Users page 500'd rather than showing a blank cell. `UserSchema` had the
  same shape. Found by the full suite, not by reading.
- **`update_user_role` had no status check**, so an account that was Pending,
  Suspended or soft-deleted could be promoted to Admin — and once the A9 fix
  aligned the emailed-code door with the gate, that would have created an
  administrator who is mailed no code and accepted by nothing. Refused now,
  with a 400 naming the status.

A6 is narrower than "rate limit `/api/admin/*`": a blanket ceiling was
considered and rejected, because these counters live in one worker, so a
global limit is either loose enough to be decorative or tight enough to lock
the owner out of their own back office. The two shapes where the *number* of
requests is itself the harm — bulk extraction and irreversible fan-out — are
what is capped. The reasoning sits in the helper's own comment.

Still open: **E1**, **E2** and **D1**. The Vitest harness was built on
2026-11-08 (merged `04b0c4b`): 59 tests over 7 files, each regression test
first run against the code it describes and required to fail — see
`.claude/workflow/admin-vitest/`.
