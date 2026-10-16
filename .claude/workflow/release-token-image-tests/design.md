# Release token scope + package tests in the image — design

Two leftovers from the iamjoyel/GoYo#23 review, held out of that PR because they
change production config. Run as a one-line fix (phases 5 and 7, plus a review
record) since neither changes behaviour a test can pin.

## Problem
1. `cd.yml` gave `GITHUB_TOKEN` `packages: write` ("push to ghcr.io"), but no job
   there pushes an image any more: `publish-backend.yml` owns the backend image.
   `actions/checkout` leaves that token in `.git/config`, so on a tag push any
   install script run by `npm ci` or `flutter pub get` in those jobs could read
   a token able to push over `ghcr.io/iamjoyel/goyo-backend`.
2. `backend/.dockerignore`'s `test_*.py` is anchored to the build-context root.
   `COPY itinerary/` and `COPY knowledge/` therefore shipped all 18 package tests
   in the production image (confirmed in the published `:latest`).

## Approach
1. Delete the `packages: write` line. `contents: write` stays: it is what
   `softprops/action-gh-release` needs to create the release.
2. Add `**/test_*.py` below the existing `test_*.py`, which stays.

Rejected: listing each package's tests by path (goes stale with the next test
file); a `tests/` directory move (a refactor, not a fix).

## Scope
In: those two lines (+ a two-line comment in `.dockerignore`).
Out, on purpose:
- `cd.yml`'s header still says it pushes the backend image, and a commented-out
  deploy job remains. iamjoyel/GoYo#23 fixes both; editing them here would conflict.
- `__pycache__/` and `*.pyc` in `.dockerignore` are root-anchored too. Harmless in
  production: `publish-backend` builds from a fresh checkout, so no bytecode
  exists to ship. Only the throwaway image `ci-backend` builds after pytest
  carries some.

## Touched surfaces
`.github/workflows/cd.yml`, `backend/.dockerignore`. No app, API or schema change.

## Data & API changes
None. The next `publish-backend` run (push to `main`) builds an image without
`/app/itinerary/test_*.py` and `/app/knowledge/test_*.py`; it reaches the VM on
the next manual `docker compose pull`.

## Risks & unknowns
- `cd.yml` only runs on `v*` tags and has never run (no tags exist), so no PR
  check exercises it. The first tag is its first run either way. No step in it
  uses ghcr or the packages API, and the parsed job graph is unchanged.
- `**/test_*.py` would also drop a future *runtime* module named `test_*.py`
  (workers die on import, the 502 shape). Nothing is named that way today and
  nothing imports a `test_*` module, statically or dynamically.
