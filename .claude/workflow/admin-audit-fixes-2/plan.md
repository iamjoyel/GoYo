# Admin audit fixes — A2, A6, A8, A9, A10

Worktree `.worktrees/admin-audit-a2`, branch `fix/admin-audit-a2-a10`, from
`main` at `0616795`. Findings and evidence:
`.claude/workflow/admin-audit-2026-11-07/report.md`. Sibling of
`.claude/workflow/admin-audit-fixes/` (A1, A3, A4, A5, A7 — merged `135913a`,
deployed 2026-11-07).

## Recorded baseline — green, 2026-11-07

| Component | Command | Result |
|---|---|---|
| backend | `python -m py_compile main.py` | OK |
| backend | pytest, **64 entries read fresh from `.github/workflows/ci-backend.yml`** | **1648 passed, 9 skipped** |
| admin_dashboard | `npm ci` then `npm run lint` | clean |
| admin_dashboard | `npx --no-install tsc -b --noEmit` | clean |
| admin_dashboard | `npm run build` | clean |

## Facts established before planning, not assumed

- **Every image the panel renders is backend-relative today.** Production's
  33 places are all `/uploads/<uuid>`; `/api/app/home` returns `/uploads/…`
  for the hero and both highlights (destinations is empty). The absolute
  `picsum.photos` URLs in the seed block (`main.py:2922-2930`) are **not** in
  production. So an origin allowlist breaks nothing that exists (A10).
- **`https://api.goyonders.com/uploads/<key>` 302s to
  `https://media.goyonders.com/<key>`** — verified live. Both origins must be
  in `img-src`, because CSP is enforced against the redirect target too.
- **The panel never renders a user avatar.** `profile_image_url` appears
  exactly once in `admin_dashboard/src` — the type declaration in `api.ts:368`.
  `Users.tsx` draws an initial. The `_headers` comment claiming the pages show
  "user photos … on Google" is wrong and will be corrected (A10).
- **An Admin account can never be `Deleted`.** Both paths refuse it
  (`main.py:4188` admin delete, `main.py:6433` the app's own request), so
  requiring `Active` at the OTP door loses no recovery route (A9).
- **Nothing consumes the dropped user fields.** `AdminUser` in `api.ts:361`
  already declares only id/user_name/email/role/status/joined (+ optional
  `profile_image_url`, `token`); `Users.tsx` renders five of them, and the
  create/status/role callers discard the response body entirely (A2).

---

## Task 1 — A2: narrow the admin user payload

- **Files:** `backend/main.py` (new `AdminUserRow` after `UserSchema:2200`;
  routes at `2949`, `4066`, `4134`, `4160`), `admin_dashboard/src/api.ts:361`
  (comment only), `backend/test_admin_audit_fixes_2.py` (new)
- **Change:** an `AdminUserRow` schema of exactly the six fields the Users
  page uses, applied to all four `/api/admin/users*` responses — not only the
  list. All four return the same record to the same page; fixing one and
  leaving three is the page-by-page habit this audit's headline finding is
  about. `GET /api/app/user/{email}` keeps `UserSchema`: that is a person
  reading their own profile, which is what those fields are for.
- **Verify:** the list carries no `address`/`phone_no`/`dob`/`gender`, and
  still carries everything the table renders; create/status/role likewise.
- **Done when:** `set(row) == {id, user_name, email, role, status, joined}`
  for every admin user response.

## Task 2 — A9: align the OTP issuer with the admin gate

- **Files:** `backend/main.py:3118` (request-code), `main.py:3208`
  (verify-code), `backend/test_admin_otp_login.py`
- **Change:** both checks move from `status == "Suspended"` to
  `status != "Active"` — the gate's own rule (`main.py:1768`). A `Pending`
  admin was handed a real token and then 401'd on every call, which reads as
  a broken panel rather than an inactive account. verify-code writes an
  `admin_code_refused` audit row when the account **is** an admin but is not
  Active, because the answer it returns says nothing; it cannot flood, since
  after this change a code is only ever mailed to an Active admin.
- **Verify:** a Pending admin gets no code and cannot verify one; an Active
  admin still signs in; the refusal is still byte-identical to a wrong code.
- **Done when:** no status exists that the issuer accepts and the gate rejects.

## Task 3 — A8: the admin upload leaves a record

- **Files:** `backend/main.py:3641`, `backend/test_admin_audit_fixes_2.py`
- **Change:** add `actor: str = Depends(admin_actor)` and
  `_audit(actor, "admin_upload", target=<stored url>)`. This is the one admin
  route that puts bytes of the admin's choosing on a public CDN under a URL
  that never expires, and it recorded nothing at all.
- **Verify:** an upload writes one row naming the actor and the stored key;
  the response shape is unchanged.

## Task 4 — A6: a budget on the two admin calls that are expensive or final

- **Files:** `backend/main.py` (helper beside the login lockout at `3003`;
  call sites at the CSV export `6087` and `POST /api/admin/notices` `5284`),
  `backend/test_admin_audit_fixes_2.py`
- **Change:** `_admin_budget(name, actor, limit, window, message)` → 429.
  Applied to the feedback CSV export (**20/hour**, up to
  `FEEDBACK_EXPORT_MAX` rows of tester free-text apiece) and to notices
  (**6/hour** for a fan-out to every traveller, **60/hour** for one aimed at a
  single address — a push notification cannot be recalled). The export's
  budget is checked **before** its audit row, so a refused export does not
  record one as having happened.
- **Deliberately NOT done — a blanket ceiling on all of `/api/admin/*`:** the
  counters are in-process, so with `WEB_CONCURRENCY>1` a global admin ceiling
  is either loose enough to be decorative or tight enough to lock the owner
  out of their own back office, and the panel's own polling (Support every
  30 s, the bell on every route change) sits close to any threshold worth
  having. It would also make the 1,648-test suite order-dependent, since a
  single seeded admin makes most of those requests inside one process. The
  amplification that actually matters — bulk extraction and irreversible
  fan-out — is what is budgeted. Recorded rather than silently skipped.
- **Verify:** the 21st export in an hour is 429 and writes no audit row; the
  7th broadcast is 429 and sends no notification; a different admin is
  unaffected; the window expiring restores both.

## Task 5 — A10: images only from the origins that serve ours

- **Files:** `admin_dashboard/src/api.ts:33-38`,
  `admin_dashboard/public/_headers`
- **Change:** `imageUrl()` resolves a relative path against `API_ORIGIN` as
  before, passes an absolute URL through **only** when its origin is the API
  or the media bucket, and otherwise returns `''` — the same answer it
  already gives for a missing path. `img-src` drops the blanket `https:` for
  `'self' data: blob: https://api.goyonders.com https://media.goyonders.com`,
  matching how `connect-src` already names the API. The stale comment about
  photos "hosted … on Google" goes with it.
- **Verify:** every Content Manager and Locations image still renders against
  the local backend; a highlight seeded with `https://example.invalid/x.jpg`
  makes no request to that host.
- **Done when:** `tsc`, `lint` and `build` are clean and the pages still show
  their pictures.

## Task 6 — register the new test file

- **Files:** `.github/workflows/ci-backend.yml`
- **Change:** add `test_admin_audit_fixes_2.py` to the pytest list, beside
  `test_admin_audit_fixes.py`.
- **Done when:** the file list read back from the workflow contains it.
