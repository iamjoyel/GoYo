# QA P4 fixes — review record

Branch `fix/qa-p4-fixes` over `599aab0`. One section per bug, written when the
bug is done.

**Baseline:** Flutter analyzer clean, 586 tests. Backend `py_compile main.py` ok,
`test_app_security.py` 14 passed. No pre-existing failures.

## A-02 / A-05 — "1 spots"

Commit `0ccb930`. Suites: Flutter **588 passed**, analyzer clean.

`countLabel` lived in `saved_page.dart`, where the trip summary called it
correctly and no other screen could reach it — so Explore's pill built
`'${displayPlaces.length} spots'` by hand, and the itinerary header
`'${_savedPlaces.length} saved spots'` four lines from a correct call. It moves
to `lib/services/plurals.dart`, beside the other small pure helpers
(`field_limits.dart`, `json_body.dart`), and both pills go through it. Its
existing tests in `duration_format_test.dart` are untouched; they now import the
new file.

`test/plural_call_sites_test.dart` reads both sources and fails on a count
interpolated straight into a plural noun — the shape this was re-typed in twice.
It is red against the old code.

## A-04 — "17 left out"

Commits: `d8a4c15` the chip · `e1e1bde` the branch-review fix.
Suites: Flutter **593 passed**, analyzer clean.

The chip counted `spots_unscheduled` — every place the planner considered and
passed over, a couple of dozen on a normal trip — in
`Icons.error_outline_rounded`, and could not be opened.
`_missedMustSeeLines()`'s own comment says why that number is not for reading.

`MissedMustSeesChip` counts the must-sees the traveller named themselves, in the
icon and tint of the note it opens (`event_busy_rounded`, brass — the same as
the "Couldn't fit your must-sees" section), and tapping it opens that note,
anchored to the chip. **User's decision** (asked before building): count only
their must-sees, rather than restyling the old number or dropping the chip.

Five widget tests: nothing at zero, "1 must-see didn't fit", "2 must-sees
didn't fit", never the error icon, and the tap reaches its callback.

## B-01 — the API docs were public

Commit `1c7767f`. Suites: backend **30 passed** (16 new).

`public_docs_enabled()` reads `GOYO_PUBLIC_DOCS` and nothing else; `docs_url`,
`redoc_url` and `openapi_url` are `None` unless it says otherwise, so a server
whose environment nobody configured — production's shape — publishes less
rather than more. `dev_sqlite.py` sets it, so local development keeps the docs.
`/` answers `{"service": "GoYo App API"}` instead of redirecting to a route that
may not exist. **User's decision:** the JSON identity over a 404 or a redirect
to the website.

`test_docs_gate.py` is in `ci-backend.yml`'s explicit list — the CI runs named
files, so a new one never runs otherwise.

**Runtime**, over HTTP on a local server (port 8010/8011, production database
never touched):

| Server | `/docs` | `/redoc` | `/openapi.json` | `/` |
|---|---|---|---|---|
| Flag unset (production's shape) | 404 | 404 | 404 | 200 `{"service":"GoYo App API"}` |
| `GOYO_PUBLIC_DOCS=1` (dev_sqlite) | 200 | 200 | 200 | 307 → `/docs` |

**Known limit:** the flag is read once at import, so if another test module in
the same pytest session imports `main` first on a machine whose `backend/.env`
switches the docs on, this file's assertions fail. CI has no `.env`.

## B-02 — no HSTS

Commit `f9fbac1`.

`header Strict-Transport-Security "max-age=31536000; includeSubDomains"` in the
`api.goyonders.com` block. No `preload`: that submits the domain to a list baked
into browsers, is slow to undo, and covers subdomains Caddy does not serve.

**NOT VERIFIED — the owner deploys.** There is no Caddy and no Docker on this
machine to validate the file against, and the VM is not mine to touch.
`DEPLOY.md` now carries what the owner needs: leave `GOYO_PUBLIC_DOCS` out of
`backend/.env`, the two curls that prove the docs are closed and the header is
set, and the note that a `Caddyfile` change needs `docker compose restart caddy`
(`up -d` does not re-read it).

## Branch review (phase 6)

Read angle by angle over `git diff main...HEAD`. Three findings, all fixed
before the branch was finished.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | **Major** | `git add -A` swept a generated `coin_secret.key` and 18 test upload images into the B-01 commit: `.gitignore` covers `backend/coin_secret.key` and `backend/uploads/`, but pytest run from the repo root writes both beside the top-level files. A key file would have reached `main`. | **Fixed**: the two commits were rewritten without them (never pushed), the files deleted, and `/coin_secret.key` and `/uploads/` added to `.gitignore` — `480618b`. |
| 2 | Minor | Removing `countLabel` orphaned the doc comment above it, which describes `compactDuration` — the block would have read as the opening of `dayWallClockMinutes`'. | **Fixed** `480618b`: moved to `compactDuration`, which had no doc of its own. |
| 3 | Minor | `MissedMustSeesChip` renders nothing at zero, but an empty child still takes the `Wrap`'s 8 dp of spacing, and a run's height if that tipped the row over at large text — in the common case, where no must-see was missed. | **Fixed** `e1e1bde`: the call site asks for the chip only when there is something to say, and counts once rather than per rebuild. |

Considered and not raised: `public_docs_enabled(env=os.environ)`'s default is
evaluated once, which is correct here because `os.environ` is a live mapping;
nothing else in the repo consumes `/docs`, `/redoc` or `/openapi.json` (checked
across the backend, the admin dashboard and the website); `countLabel` had no
importer outside `saved_page.dart` and its test.
