# Security audit fixes (findings 12, 13, 14, 15, 17, 20 and 28) - design

Written alongside the build. Production security fixes, so the workflow's hotfix path
applies (phases 2, 5, 6, 7). Source: the read-only audit of 2026-10-31 (memory
`goyo-security-audit-2026-10-31`). The owner approved **these seven by number**. Built on the
same local branch as the earlier rounds (`claude/audit-fixes-9-10-11`, nothing pushed), one
commit per finding, so any of them can be reverted alone. Four are plain code fixes; the other
three are partly or wholly things only the owner can do, and are listed as such.

| Finding | Done here | Left for the owner |
|---|---|---|
| 12 place submissions set admin-only fields | yes | decide whether `is_paid` should stay user-settable |
| 13 raw email accepted for the person acted on | yes, plus a seventh route | - |
| 14 CSV formula injection | yes | - |
| 15 backend image is anonymously pullable | the runbook only | make the package private, create the VM's read-only token |
| 17 database privileges | the revokes, applied to production | a dedicated runtime role; Data API and Auth sign-ups off |
| 20 EXIF not stripped | going forward | nothing: counted afterwards, no stored photo carries GPS |
| 28 18+ only at sign-up | yes | - |

## Problem and approach

- **#14.** Tester text went into the feedback CSV raw, and `POST /api/app/feedback` is open.
  A cell opening with `=`, `+`, `-`, `@` (or a tab or carriage return before one) runs as a
  formula in Excel or Sheets. `_csv_cell` gives it a leading apostrophe, on every text column
  (the device model and install id arrive through the same open endpoint), not the numbers.
- **#28.** `PUT /api/app/user/{email}` took any valid date of birth. `_checked_adult_dob` is
  the sign-up's three checks (not future, at least 18, at most 120, same messages) moved into
  one function that sign-up and the update both call. No test reached sign-up before; three now
  pin it.
- **#12.** `POST /api/app/places` built the row from the whole body. Now: the seed baseline
  (`seed_rating`, `seed_count`) is zero, so a submission cannot plant a rating real ratings
  cannot move; `image_url` is kept only if it is one of our own `/uploads/<file>` paths (no
  outside address, query, fragment or `..`), which would otherwise be a tracking beacon for
  everyone who opens the spot; and the spacing error names an *approved* neighbour (public)
  but not a *pending* one, nor how far away it is, since probing coordinates would map
  submissions nobody has approved. **`is_paid` stays user-settable**: the audit lists it with
  the admin-only fields, but the app's own submit sheet has a Paid toggle and an admin reviews
  the place first; zeroing it would silently drop a feature. Extra fields are ignored, not
  refused, so no client breaks. *Found, not changed:* the app uploads the photo for a new place
  to `/api/admin/upload`, which is admin-only, so that upload silently fails for travellers.
- **#20.** An image of 1600 px or less was stored byte for byte, so whatever the phone left in
  it was published with it. uCrop, the Android cropper, copies the GPS tags from the source
  into its output JPEG (from its source; not verified on a device), so a selfie's coordinates
  plausibly were. Every JPEG, PNG and WebP is now decoded and written again. Three details:
  the camera's rotation is applied to the pixels first (a browser applies it from the tag
  being dropped, so a portrait would otherwise turn onto its side); the colour profile is kept
  (it holds no location, and a wide-gamut phone photo looks dull without it); and a picture
  whose pixels cannot be read is refused, where it used to be stored as sent (keeping the
  original keeps its metadata). GIFs and animated WebPs stay as sent (one frame cannot redraw
  an animation). *Accepted:* a second JPEG generation at quality 85, and a lossless WebP
  becomes lossy, both of which the pipeline already did above 1600 px. *Counted
  afterwards (2026-11-01, read-only):* no photo already in storage carries GPS (see Risks).
- **#13.** Swipe, undo, intro, block, unblock and report took a raw email for the person acted
  on: a 404 against success told anyone whether an address had a Connect profile, and a like or
  a message could be aimed at a guessed address. *Checked before retiring it:* every call site in
  the app has sent a handle since build +5 (14 August), unblock since +30 (9 September, and it
  400'd before), and the builds seen in the last 45 days of telemetry are +24 to +46 (eleven
  builds and a bare `1.0.0`). So the email path goes: a body that carries only an address is a
  400 ("No traveller given"), the same whether or not the address has a profile, and writes
  nothing. *And* a like, a star and an intro now answer a target who is not discoverable, or is
  under a live `connect_restricted` or `suspended` action, with the 404 a handle nobody has gets.
  A pass, a block, an unblock and a report still work on anyone (none reaches the person; a
  traveller who then hides is exactly who someone needs to be able to block or report).
  A shadowbanned traveller is deliberately not refused, since a refusal would tell the sender
  what moderation decided. Review found the same oracle on a seventh route, the profile details
  (404 for no profile before 403 for no match); it now takes a handle only too, in its own
  commit.
- **#17.** Read from the catalog: `anon` and `authenticated` held TRUNCATE, REFERENCES, TRIGGER
  and MAINTAIN on all 58 tables (174 grants each), and every role could execute the SECURITY
  DEFINER function `public.rls_auto_enable()` through the Data API (the advisor's two WARNs).
  Row Level Security, on with no policies, already refused them every read and write, so nothing
  was exposed. **Applied to production on 2026-11-01** as the migration
  `revoke_unused_api_role_privileges` (SQL and rollback in `scripts/sql/`): REVOKE ALL on the
  tables from both roles; the same for the default privileges of `postgres` in `public` (there is
  no global default behind them), so tables the backend creates later do not pick the grants up
  again; EXECUTE on the function revoked from PUBLIC as well, since `anon` is a member of it.
  Verified afterwards, read-only: no table grant for `anon` or `authenticated`; the default ACL
  is `postgres` and `service_role` only; the function is executable by `postgres` only; both
  WARNs gone, only the 58 intended "RLS enabled, no policy" notes left; and the live API
  answers 200 on four endpoints. `service_role` is untouched (the secret-key role Supabase's
  tooling uses).

  **Not done, and why.** (1) *A dedicated runtime role in place of `postgres`.* It would have to
  own the tables, because the backend runs its own DDL at startup (`create_all` and the additive
  `ALTER`s), and the switch is the VM's `GOYO_DATABASE_URL` (the pooler user becomes
  `goyo_app.<project-ref>`), so it needs the owner. It should be rehearsed first on a throwaway
  Supabase branch (that costs money, so it is the owner's call): create the role without
  superuser, createrole or createdb; give it `USAGE, CREATE` on `public`; move the 58 tables and
  their sequences to it, keeping `postgres` a member for emergencies; change the URL; watch the
  logs; the old URL is the rollback. (2) *The Data API and Auth sign-ups.* Dashboard settings
  with no tool here: Project Settings, Data API, off; Authentication, Sign In / Providers,
  "Allow new users to sign up", off. Names move between dashboard versions. With the grants gone
  and RLS on, neither is exposed either way; this is belt and braces.
- **#15.** Confirmed still open: an anonymous request for the image's manifest returned 200 on
  2026-11-01 while the repository is private, and the image holds the whole backend source. A
  package's visibility is a GitHub button with no API, and the VM's read-only token is a
  credential only its owner can create, so this cannot be done from here. `DEPLOY.md` already had
  the four steps, in the order flip, token, login, which fails the next `docker compose pull` in
  between. It is now token, VM login (which works against a public package too), flip, check, with
  the command that shows the anonymous request refused, what to do when a deploy later says
  "unauthorized" (the token expired), and why CI keeps working (the workflow pushes with its own
  `GITHUB_TOKEN`).

## Scope

In: the seven findings, their tests, the CI list, the codebase map, one production migration.

Out (not approved): the rest of the audit (16, 18, 19, 21 to 27, 29 to 33), rewriting photos
already stored, the dedicated database role, Discover and Nearby limits.

## Touched surfaces

- backend: `main.py` (`_csv_cell`, `_checked_adult_dob`, `_own_upload_url`,
  `_refuse_if_unreachable`, `_resolve_subject`; `save_upload_image`, `save_app_place`, the swipe,
  intro, block, report and details routes; five schemas lose a field), `test_*` (six new files,
  eleven calls in `test_connect_limits.py` and `test_push.py` moved from emails to handles),
  `.github/workflows/ci-backend.yml`.
- database: one migration, `scripts/sql/2026-11-01_revoke_unused_api_role_privileges.sql`.
- docs: `DEPLOY.md`, `CODEBASE_MAP.md`. No app, admin panel or website change.

## Data and API changes

No schema change. Behaviour: a body naming a traveller by address is a 400; a like, star or
intro to a hidden or restricted traveller is a 404; a submitted place ignores seed, status and
outside images; a stored photo has no metadata and a picture with unreadable pixels is a 400;
the profile details route takes a handle only; a date of birth is checked on every change; the
feedback CSV has apostrophes where a cell would have been a formula.

## Risks and unknowns

- **Photos stored before this keep whatever metadata they had.** The fix is forward only. Counted
  on 2026-11-01 (read-only, counts only): the database points at 44 stored files, 43 still exist,
  and none carries GPS or a camera make and model, so there is nothing to sweep for location. The
  nine personal photos hold technical tags only (orientation, size, a software name; an edit time
  stamp and a time-zone offset in two files each). A sweep would still need the R2 credentials and
  would not recall copies from the one-year immutable cache. A stored file that no row points at is
  not in the count (the bucket was not listed).
- **An old build in the wild** that still sent an address would get 400s on swipe, intro, block,
  report and details. None was seen in 45 days of telemetry (oldest +24).
- **Hidden people cannot be liked back.** Somebody who liked you and then hid is no longer in "liked
  you" either, so no screen offered it; the server now agrees.
- **The production migration is live** and reversible (the rollback is in the SQL file). The
  backend runs as `postgres` and the live API answered 200 afterwards.
- **Not deployed.** The code fixes go live on push + VM pull; the database change already is.
