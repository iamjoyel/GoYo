# Security audit fixes (findings 6, 7, and 8) - review

`/code-review high` over `321e7e5..HEAD` (the #7 commit, the backend dependency commit, the
admin and website lockfile commits), plus what I caught while building. Phase 6 gate:
**zero Critical findings**. Finding 8 needed no code (see design.md).

## Found while building (fixed before the review)

| # | What | How it was caught | Outcome |
|---|------|-------------------|---------|
| a | **#7 is exploitable through the real app on Starlette 1.0.0**: an unauthenticated `GET /api/admin/stats` with `Host: x#` returned the admin stats | Wrote the test first; it went red on the admin gate, the ownership guard, the `/uploads` sandbox header and the refusal log | Fixed with `_route_path`. Not reachable in production (Caddy refuses such a Host, port 8000 is closed) |
| b | The #7 tests passed on Starlette 1.3.1 **without** the fix, because the library itself no longer builds `request.url` from the Host header | A mutation check (the old path read patched back in) ran on the new venv and changed nothing | The tests now put the old library behaviour back in a fixture. Verified on both versions: with `_route_path` 18 pass, with the old read patched in 14 fail on Starlette 1.0.0 and 14 fail on 1.3.1 (the 4 that pass are controls) |
| c | `npm audit fix` in the admin panel would have rewritten a dozen unrelated dev tools and taken axios to 1.21.0 (1.20.0 is the lowest clean) | Read the dry run | Targeted installs and lockfile updates instead |
| d | My install flag turned the admin panel's exact `react-router-dom` pin into a caret range | Read the `package.json` diff | Restored the exact pin, the repo's convention for it |
| e | OSV lists more advisories than the audit counted (112 across seven packages), because more landed after it | Re-ran the scan live before choosing versions | Each pin goes to a version the scan shows clean; the final scan of all 41 pins reports 0 |

## Critical

None.

## Major

None.

## Minor

| # | Finding | Outcome |
|---|---------|---------|
| 1 | `_dhash_image` used `Image.getdata`, which Pillow 13 deprecates (removed in Pillow 14, due 2027-10-15). The function swallows every exception, so the removal would have switched the duplicate-photo check off silently, and no test covered it | **Fixed**: four tests pin the hash (a fixed value; stable across a 2x resize, JPEG and WebP; different for a flipped picture) and were run before the switch to `get_flattened_data`; the hash did not move |
| 2 | The `/api/auth` rate limit lives in the same guard branch the crafted Host skipped, and no test covered it | **Fixed**: `test_the_auth_rate_limit_cannot_be_dodged_with_a_crafted_host`. With the old path read on Starlette 1.0.0 the 16th request was 200, with the fix 429 |
| 3 | The live `/ws/connect/{email}` route has no test, while Starlette moved three minor versions under the middleware stack it runs through | **Fixed**: five tests (owner registered and kept open, bare token frame, wrong token closed with 1008, someone else's token closed with 1008, crafted Host changes nothing). They pass identically on Starlette 1.0.0 and 1.3.1 |
| 4 | Pillow moves a major version (12.3.0 to 13.0.0) in production, and only real uploads on the VM can prove the pipeline there | **Noted, no change**: the suite, the local run and the pinned hash pass; deploy when you can watch one upload and one Connect photo |
| 5 | The guards fail open: a path that does not start with `/api/admin` (or `/api/app`) is not gated, which is the shape of both finding 1 and finding 7. The audit's "better" option (`Depends(require_admin)` on an `APIRouter`) would fail closed. Separately, `scope["path"]` would carry a root_path if one were ever configured, and the guards would then read a prefixed path | **Skipped, owner decision.** It moves every admin route; the docstring says the app is served at the root |
| 6 | 20 dev-only advisories remain in the admin panel and 23 in the website (vitest and tinypool are rated critical; vite, sharp, esbuild, postcss ...) | **Skipped, not approved.** `npm audit --omit=dev` reports 0 for both; none is in the runtime tree. It is finding 32 |
| 7 | Starlette 1.3.1's `TestClient` warns that `httpx` is deprecated in favour of `httpx2` | **Skipped.** Test-only, nothing breaks; a later Starlette may stop accepting httpx, and `requirements-dev.txt` pins it |
| 8 | `TrustedHostMiddleware` would refuse a malformed Host before any guard sees it | **Skipped.** It needs the exact list of hosts the API is reached by (Caddy, the emulator's 10.0.2.2, LAN addresses for phone testing), and a wrong list takes the API down; the guards no longer read the Host |

## Outcome

Critical 0, Major 0. Minor: 3 fixed, 1 noted, 4 skipped with the reasons above.

## Verification

| Check | Result |
|---|---|
| Backend baseline: a fresh venv from the old pins, the full CI list | 1430 passed, 9 skipped, `pip check` clean |
| Backend after: a fresh venv from the new pins, the same list plus the new files | **1457 passed, 9 skipped** (1430 plus 27 new tests: 18 host-guard, 4 hash, 5 websocket; the same 9 skips, Postgres-only) |
| `pip freeze`, new venv against old | differs in exactly the seven intended packages, nothing added |
| OSV scan of all 41 pins | 112 advisories before, **0** after |
| Linux wheels for every pin (`pip download --only-binary=:all:`) | present for cp313 on amd64 and arm64, so the image build needs no compiler |
| A session token minted on PyJWT 2.13.0, decoded on 2.15.0 | decodes, email and `amr` claim intact: existing sessions survive the deploy |
| Admin panel: `npm ci`, lint, build; `npm audit --omit=dev` | clean; 0 vulnerabilities |
| Admin panel run against the local backend on the new pins | code sign-in, dashboard data, Analytics, Users, Feedback and Safety pages, every `/api/admin` call 200 with its CORS preflight, no console errors, sign-out back to the login form |
| Website: `npm ci`, lint, vitest, build with prerender; `npm audit --omit=dev` | clean; 74 tests passed; 0 vulnerabilities |

Not run: the Docker build (no Docker here; CI's `docker build` is the check on the image),
the 9 Postgres-only tests (no `GOYO_TEST_POSTGRES_URL` locally; they run in CI), and the VM.
Local virtualenvs need `pip install -r requirements-dev.txt` to match the new pins.
