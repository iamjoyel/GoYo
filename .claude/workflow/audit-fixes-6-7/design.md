# Security audit fixes (findings 6, 7, and 8) - design

Written alongside the build. Production security fixes, so the workflow's hotfix path
applies (phases 2, 5, 6, 7). Source: the read-only audit of 2026-10-31 (memory
`goyo-security-audit-2026-10-31`). The owner approved **6, 7 and 8**. Built on the same
local branch as findings 9 to 11 (`claude/audit-fixes-9-10-11`, nothing pushed yet), because
the owner declined the PR for those and asked for these next; the commits are separate, so
any of them can be reverted alone.

## #8 was already fixed

The emailed-code attempt cap went into PR #38 (merged as `3fcba1b`) with the code-only
admin sign-in: wrong codes are counted per address over an hour in `_CODE_FAILURES` (the
20th locks the address, nothing is mailed or accepted, one critical `admin_code_locked`
row), and each code has its own five guesses. Its tests (13, in `test_admin_otp_login.py`)
pass on this branch. The audit's "alert on repeated `admin_code_failed`" half is finding 18
(no monitoring), which was not approved. Nothing to build.

## Problem

6. **Known-vulnerable dependencies.** A live OSV scan on 2026-11-01 of the 41 pinned
   backend packages found **112 advisories in seven**: Pillow 12.3.0 (59, five critical),
   PyJWT 2.13.0 (29, one critical), Starlette 1.0.0 (10), urllib3 (6), pyasn1 (4), certifi
   (2, compromised roots), python-dotenv (2). More than the audit counted: new ones landed
   after it. The admin panel's runtime had axios (23 advisories), follow-redirects,
   form-data and react-router; the website's, fflate.
7. **Both guards decide on `request.url.path`.** Starlette builds `request.url` from the
   scheme, the Host header and the path (GHSA-86qp-5c8j-p5mr), so `Host: x#` makes it read
   as an empty path while the router still serves `/api/admin/stats`. **Reproduced through
   the real app: an unauthenticated request with that Host got the admin stats.** The same
   read drove the ownership guard, the `/uploads` sandbox header and the refusal log. Caddy's
   Go server refuses such Host values and port 8000 is closed from outside, so nothing reached
   it; nothing in the app relied on that either.

## Approach

- **#7.** `_route_path(request)` returns `request.scope["path"]`, the path the router matches,
  and replaces `request.url.path` at all four sites. It does not depend on the Starlette
  upgrade: 1.3.1 fixes the library (GHSA-86qp-5c8j-p5mr is fixed from 1.0.1), but the guards
  would still be reading a value built from a header.
  *Rejected, for now:* the audit's "better" option, `Depends(require_admin)` on an
  `APIRouter(prefix="/api/admin")`. It moves every admin route and adds a second check; the
  gate already covers every path under `/api/admin`, and now reads the right one. Also
  `TrustedHostMiddleware`: it needs the exact list of hosts the API is reached by (Caddy, the
  emulator's 10.0.2.2, LAN addresses for phone testing), and a wrong list takes the API down.
- **#6, backend.** Each vulnerable pin goes to the lowest version OSV shows clean (so the
  change stays small), except certifi, which is data (a CA bundle) and takes the newest:

  | Package | From | To | Advisories cleared |
  |---|---|---|---|
  | starlette | 1.0.0 | 1.3.1 | 10, incl. the urlencoded limits (finding 5) and the Host-header bug (finding 7) |
  | PyJWT | 2.13.0 | 2.15.0 | 29 |
  | pillow | 12.3.0 | 13.0.0 | 59 (the only clean release, and the latest) |
  | python-dotenv | 1.0.1 | 1.2.2 | 2 |
  | certifi | 2026.7.22 | 2026.10.23 | 2 |
  | urllib3 | 2.7.0 | 2.8.0 | 6 |
  | pyasn1 | 0.6.4 | 0.6.5 | 4 |

  FastAPI 0.135.3 declares `starlette>=0.46.0` with no upper bound, so FastAPI stays. Every
  other pin, transitive ones included, is untouched: a fresh venv from the new pins differs
  from one from the old pins in exactly these seven packages.
- **#6, frontends.** Targeted installs, not `npm audit fix` (which rewrote a dozen unrelated
  dev tools in the admin panel). Admin: axios `^1.20.0` (the lowest release clear of every
  advisory), follow-redirects 1.16.2 and form-data 4.0.6 (axios's own), react-router-dom
  7.18.5 (exact pin kept; a minor inside v7). Website: both copies of fflate, 0.8.3 and
  0.6.11, lockfile only.
- **Pillow 13 follow-up.** It deprecates `Image.getdata` (removed in Pillow 14, due
  2027-10-15), which the duplicate-photo hash used. `_dhash_image` swallows every exception,
  so its removal would have switched the scammer check off with no sound, and no test covered
  it. Four tests pin the hash across the switch to `get_flattened_data`.

## Scope

In: the three findings above, their tests, the CI list, the codebase map.

Out (not approved): the 20 dev-only advisories in the admin panel and the 23 in the website
(vitest, vite, sharp, esbuild ...: build and test tools, none in the runtime tree; finding
32), Flutter (clean), Docker base images, GitHub Actions pinning (finding 28), the audit's
"better" router option for #7, and the alerting half of #8 (finding 18).

## Touched surfaces

- backend: `main.py` (`_route_path`, four call sites, one Pillow call, two docstrings),
  `requirements.txt` (seven pins), `test_host_header_guards.py` (new), `test_upload_limits.py`
  (four hash tests, one warning filter), `.github/workflows/ci-backend.yml` (test list).
- admin_dashboard: `package.json`, `package-lock.json`.
- website: `frontend/package-lock.json`.
- docs: `CODEBASE_MAP.md`. No schema or infra change.

## Data & API changes

None. No schema, endpoint or response shape changes.

## Risks & unknowns

- **A major Pillow bump in production.** The image pipeline (re-encode, variants, the
  duplicate hash) runs on 13.0.0 instead of 12.3.0. The suite and the local run pass, and
  the hash is pinned across the switch, but only real uploads on the VM prove it. Deploy
  when you can watch one upload.
- **The Docker image is untested here** (no Docker on this machine). Every pin has a prebuilt
  Linux wheel for cp313 on amd64 and arm64 (checked with `pip download --only-binary` for both),
  so the build needs no compiler; CI's `docker build` is the real check.
- **Starlette moved three minors** and the middleware stack (BaseHTTPMiddleware, a pure-ASGI
  guard, GZip, CORS, StaticFiles, a websocket) is the part that could change behaviour. The
  suite covers it, including the guard and the websocket tests, and the admin panel was run
  against it.
- **Test-only:** Starlette 1.3.1's `TestClient` warns that `httpx` is deprecated in favour of
  `httpx2`. Nothing breaks; a later Starlette may stop accepting `httpx`, and
  `requirements-dev.txt` pins it.
- **Local venvs need `pip install -r requirements-dev.txt`** to match.
- **Not deployed.** Backend fixes go live on push + VM pull; the image is rebuilt on push to
  main. Nothing here needs a setting, a Caddy restart or an admin-panel change.
