# Admin audit fixes A2, A6, A8, A9, A10 — code review

`/code-review high` on `fix/admin-audit-a2-a10` at `1bbff1b`, diffed against
`main` at `0616795`. Level high because the change touches authentication
(A9), uploads (A8) and personal data (A2) — the dev-workflow makes phase 6
mandatory for all three.

**No Critical findings. No Major findings. Three Minor, all fixed.**

| # | Finding | Sev | Location | Outcome |
|---|---|---|---|---|
| R1 | `AdminUserRow`'s other required fields carry the same NULL-500 fragility that `joined` was made Optional to avoid. | Minor | `main.py:2238` | **Fixed** |
| R2 | A soft-deleted account promoted to Admin can no longer sign in at all, where it previously signed in and was reactivated. | Minor | `main.py:3289` | **Fixed** |
| R3 | The new budgets are process-global and only this module resets them, so the suite is now order-sensitive for any file that exports or broadcasts. | Minor | `test_admin_audit_fixes_2.py` | **Documented** |

## R1 — one broken row must not hide every good one

`joined` was made `Optional` during the build because the full suite proved
it reachable: one row with a NULL joined date fails pydantic validation for
the **whole** response, so the Users page 500s instead of listing anybody.
The review noticed that `user_name`, `email`, `role` and `status` are
nullable columns too (`main.py:896-900`; none declares `nullable=False`) and
were still typed `str`.

Not reachable through the app — `_create_oauth_user` and `register_user` both
set all four — but a restored dump or a hand-written fix can leave one NULL,
and the failure takes the entire page down rather than showing one odd row.

**Fixed** with a `field_validator(mode="before")` that maps `None` to `""`.
The frontend keeps a non-null contract (`Users.tsx:53` calls
`user_name.toLowerCase()`), and a broken row shows a blank cell beside a real
id, which an admin can see and act on. Guarded by
`test_a2_a_row_with_no_name_does_not_break_the_list`.

## R2 — do not mint an administrator the gate will refuse

The A9 change moved both halves of the emailed-code door from
`status == "Suspended"` to `status != "Active"`. The commit justified it with
"an Admin account can never be Deleted, because both delete paths refuse the
role" — true of the two *delete* paths, but not of the *promote* path:
`update_user_role` had no status check at all. So an admin could promote a
soft-deleted (or Pending, or Suspended) account to Admin and create an
administrator who is mailed no code and accepted by nothing.

Before this branch that account would have signed in and been quietly
reactivated by `_reactivate_on_signin`, which is itself a worse outcome: a
deleted account restored into a full admin session with nothing asking.

**Fixed** at the cause rather than documented: `update_user_role` now refuses
`role=Admin` on an account that is not Active, with a 400 that names the
status (`"Activate the account first — it is Pending"`). Demotion is
untouched — the guard is about *becoming* an admin. The overstated comment in
`verify_login_code` was corrected to say what is actually true. Guarded by
`test_a9_an_inactive_account_cannot_be_promoted_to_admin` (×3),
`test_a9_an_active_account_is_still_promotable` and
`test_a9_demoting_an_inactive_admin_is_still_allowed`.

## R3 — the budgets outlive a test module

`_ADMIN_BUDGETS` lives for the life of the process, and CI runs all 65
modules in one process, against one SQLite file, as one seeded admin. The
20-per-hour export and 6-per-hour broadcast ceilings are therefore shared by
the whole run. The margin is comfortable today (`test_admin_feedback.py` and
`test_feedback_export_safety.py` make about five export calls between them),
and this module's autouse fixture clears the dict before and after each of
its own tests. But a future test file that loops either route past its
ceiling will pass alone and fail only in CI, with a 429 that looks nothing
like the bug.

**Documented** rather than engineered around: the module docstring now states
the hazard and names the one-line fix (`main._ADMIN_BUDGETS.clear()` in that
file's setup). A conftest-level autouse reset was considered and rejected —
it would silently disarm the budget for every test, including any future test
that means to exercise it.

## Verified, not assumed

Each fix was exercised against a real uvicorn on the local SQLite backend,
not only through `TestClient`:

```
A2   GET /api/admin/users (browser, Users page rendering)
     -> [{"id":2,"user_name":"a2_traveller","email":"…","role":"User",
          "status":"Active","joined":"Jan 02, 2026"}]
     the seeded traveller holds address, phone, dob and gender; none appear

A6   21 x GET /api/admin/feedback/export.csv
     -> 1-20: 200, 21: 429 {"detail":"Too many exports in the last hour …"}
     8 x POST /api/admin/notices (broadcast)
     -> 1-6: 200, 7: 429 {"detail":"Too many broadcasts in the last hour …"}

A8   POST /api/admin/upload -> {"url":"/uploads/00e0cc11-….png"}
     audit_logs: ('admin@goyo.com', 'admin_upload', '/uploads/00e0cc11-….png')

A9   admin set to Pending, POST /api/auth/request-code
     -> 200 generic, and NO code printed to the server console
     the live Bearer token -> 401 on /api/admin/stats (the gate agrees)

A10  Content Manager with three seeded rows:
     /uploads/a2check-local-sample.png -> http://localhost:8000/uploads/…,
                                          naturalWidth 320 (renders)
     https://beacon.example.invalid/pixel.png -> no src attribute, no request
     https://picsum.photos/seed/x/300/200     -> no src attribute, no request
     network log: no requests matching "example.invalid" or "picsum";
     console: clean (no errors)
```

## Checked and found sound

- **The CSP narrowing breaks nothing the panel renders.** There is no map, no
  iframe, no external avatar and no CSS `url()` outside an inline SVG
  gradient; `profile_image_url` appears once in `src/`, as a type
  declaration. All 11 `<img>` sinks go through `imageUrl`. Production's 33
  places, both highlights and the hero image are all `/uploads/…`.
- **Both origins are named in `img-src`** because `api.goyonders.com/uploads/
  <key>` 302s to `media.goyonders.com/<key>` — verified live — and CSP is
  enforced against a redirect's target.
- **The 429s surface to the admin.** The export goes through
  `blobErrorMessage`, which parses the JSON envelope out of a `Blob`
  response, so the toast reads the real reason rather than "Could not
  export".
- **`imageUrl` returning `undefined` rather than `''`** follows React 19's
  own advice; an empty string logs a warning on every render and the
  attribute ends up omitted either way. Confirmed clean in a fresh tab.
- **A protocol-relative `//evil.example/x.png`** is treated as a path and
  resolved against the API origin, as before — it cannot escape.
- **No token-version staleness in the new tests.** `_bump_token_version`
  pops `_TOKEN_VERSIONS`, and the fixtures recreate their rows, so the
  suspend-then-sign-in ordering in the A2 tests is safe.

## Final verification

| Component | Command | Result |
|---|---|---|
| backend | `python -m py_compile main.py` | OK |
| backend | pytest, 65 entries read fresh from `ci-backend.yml` | **1683 passed, 9 skipped** (baseline 1648) |
| admin_dashboard | `npm run lint` | clean |
| admin_dashboard | `npx --no-install tsc -b --noEmit` | clean |
| admin_dashboard | `npm run build` | clean |
