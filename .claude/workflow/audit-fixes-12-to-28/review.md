# Security audit fixes (findings 12, 13, 14, 15, 17, 20 and 28) - review

`/code-review high` over `a81e9dc..HEAD` (seven finding commits, one follow-up for the profile
details route, one for the review's own gaps), plus what I caught while building. Phase 6 gate:
**zero Critical findings**.

## Found while building (fixed before the review)

| # | What | How it was caught | Outcome |
|---|------|-------------------|---------|
| a | My DOB test linked a Connect profile to the account by address, but `User.connect_profile` joins on `user_id` | The first red run: the "ordinary update still works" control failed on the old code too | Test fixed: the profile row carries `user_id` |
| b | My animated-GIF fixture was already one frame: Pillow folds identical consecutive frames | The red run of the metadata tests | Fixture uses frames of different colours, and asserts three frames before the upload |
| c | The earlier exact-pixel-cap test stored a header-only PNG through `save_upload_image`, which now refuses pixels it cannot read | The suite, right after the metadata change | The boundary is asserted at `_check_image_bytes`, where it belongs |
| d | The commit message for #13 claimed "130 installs", which the telemetry does not support | Re-reading it against the query output | Corrected to "eleven builds, +24 to +46, and a bare `1.0.0`" before anything was pushed |
| e | `test_admin_stats_trend` fails in an ad-hoc file order of mine (it counts mesh reports too, and the nearby files had left some) | A big combined run | Not caused by this change: it passes alone, after `test_connect_limits`, after the new file, and in CI's order; the final full run in CI's order passes |

## Critical

None.

## Major

| # | Finding | Outcome |
|---|---------|---------|
| 1 | **Photos stored before #20 keep their metadata.** The fix is forward only; if the cropper copied GPS tags (uCrop does, from its source), selfies already published still carry coordinates | **Measured on 2026-11-01: nothing to sweep.** The dry run was read-only and counts only. The database points at 44 stored files in seven columns; 43 still exist (an itinerary snapshot links one that storage no longer has), and none carries GPS or a camera make and model, in EXIF or XMP. The detector was first shown to fire on made-up JPEG, PNG and WebP files with GPS. The nine personal photos (four avatars, five Connect photos) hold technical tags only: orientation, size, a software name, and an edit time stamp and a time-zone offset in two files each. A sweep stays possible, but it needs the R2 credentials and would not recall copies from the one-year immutable cache |
| 2 | **Finding 15 is still open** (the image is anonymously pullable): it is a GitHub button and a token only the owner can create | **Deferred, needs the owner.** The runbook in `DEPLOY.md` is corrected so the steps cannot break a deploy; an anonymous manifest request returned 200 on 2026-11-01 and should return 401, 403 or 404 afterwards |
| 3 | **Finding 17 is half done**: the API roles' grants are revoked in production, but the backend still runs as the table-owning `postgres` role, and the Data API and Auth sign-ups are still on | **Deferred, needs the owner and a rehearsal.** The plan is in design.md; neither is exposed in the meantime (no grants, RLS on, nothing in the apps uses either) |

## Minor

| # | Finding | Outcome |
|---|---------|---------|
| 4 | The profile details route had the same address oracle as #13 (404 for no profile before 403 for no match, and a raw address accepted) | **Fixed** in its own commit, red test first (`test_the_details_route_says_nothing_about_an_address`). No test touched the route before; five now do |
| 5 | The camera-rotation fix was only tested on a JPEG | **Fixed**: PNG and WebP now |
| 6 | The ownership guard's docstring named `target_email` and `reported_email`, which no longer exist | **Fixed** |
| 7 | `is_paid` stays user-settable although the audit lists it with the admin-only fields | **Skipped, owner may overrule.** The app's submit sheet has a Paid toggle and an admin reviews the place first |
| 8 | An animated PNG or WebP is kept as sent, so an uploader can keep their own metadata | **Skipped.** It only exposes the uploader's own data, and the pickers do not produce animated files |
| 9 | `_refuse_if_unreachable` makes two moderation queries per like and intro | **Skipped.** Human-rate, and `_refuse_if_restricted` does the same |
| 10 | The Add-a-place photo upload posts to `/api/admin/upload`, which is admin-only, so it silently fails for travellers | **Not changed, found on the way.** Pre-existing; the audit did not list it |

## Outcome

Critical 0. Major: 3 raised; #1 was closed by measurement (no stored photo carries GPS), #2 and #3 need the owner (listed above). Minor: 3 fixed, 4 skipped with reasons.

## Verification

| Check | Result |
|---|---|
| Backend CI list, fresh venv on the pinned deps, before this round | 1457 passed, 9 skipped |
| The same on the seven-finding tree (`b9348f9`) | 1541 passed, 9 skipped (1457 plus 84 new) |
| The same on the final tree | **1547 passed, 9 skipped** (1541 plus 6: five for the details route, one for rotation; the same 9 Postgres-only skips) |
| Production database after the migration | `anon` and `authenticated` in no table grant (before: 174 each); default ACL `postgres` and `service_role` only; `rls_auto_enable()` executable by `postgres` only; advisor WARNs 2 to 0, the 58 intended INFO notes remain |
| Live API after the migration | 200 on `/`, `/api/app/categories`, `/api/app/places`, `/api/app/home` |
| Active app builds, last 45 days of telemetry | +24 to +46 and a bare `1.0.0`; every call site has sent a handle since +5 (unblock since +30) |
| Anonymous request for the image manifest | 200 (still public, finding 15) |
| Stored photos, read-only count in production (2026-11-01) | 44 files referenced from 7 columns, 43 still exist; GPS in 0, camera make and model in 0; detector first proven on made-up JPEG, PNG and WebP files with GPS |

Not run: the Docker build (no Docker here), the 9 Postgres-only tests (no
`GOYO_TEST_POSTGRES_URL` locally; they run in CI), the VM, and any real device. The R2 bucket
itself was not listed (no credentials here), so a stored file that no row points at is not in the
photo count.
