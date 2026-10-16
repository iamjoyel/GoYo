# Release token scope + package tests in the image — review

Self-review of the four-line diff, 2026-10-16. No critical or major findings.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| S1 | Minor | `cd.yml` cannot be exercised by a PR check (it triggers on `v*` tags only and has never run). | **Accepted.** Static evidence instead: no step references ghcr, docker or the packages API, no job sets its own `permissions`, and the PyYAML-parsed job graph is identical before and after. `softprops/action-gh-release` needs `contents: write` only; artifact and cache actions use the runtime token, not `GITHUB_TOKEN` scopes. |
| S2 | Minor | `**/test_*.py` also hides a future runtime module of that name. | **Accepted** (naming convention). Today: no `test_*` import anywhere in `backend/`, no `pkgutil`/`importlib` discovery, and all 23 runtime modules of `itinerary/` + `knowledge/` import on Python 3.13 from a copy with the tests stripped. |
| S3 | Nit | `__pycache__/` and `*.pyc` are root-anchored the same way. | **Left out** (see design scope): no bytecode exists in `publish-backend`'s fresh checkout. |
| S4 | Nit | `cd.yml` header line 5 still says it pushes the backend image. | **Left to iamjoyel/GoYo#23**, which rewrites that line. A trial merge of both branches is clean. |

The image cannot be built locally (no Docker on this machine). `ci-backend.yml`
runs `docker build` on the PR, and a port of moby/patternmatcher's matcher run
over `git ls-files backend` shows the change drops exactly the 18 package tests
from what the Dockerfile copies, and nothing else.
