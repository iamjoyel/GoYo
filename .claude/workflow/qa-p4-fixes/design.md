# QA P4 fixes — design

The cosmetic tail of the 1.0.0+36 QA: two Flutter wording/styling defects and
two backend exposure ones. Investigated against the code, not taken from the
report.

## Problem

- **A-02 / A-05 — "1 spots".** Explore's count pill and the itinerary header's
  saved-spots pill build their labels with a hardcoded `s`, so a traveller with
  one spot reads "1 spots" and "1 saved spots". The same screen gets it right
  four lines away: the trip summary chips call `countLabel()`, and the wizard
  says "1 saved spot".
- **A-04 — "17 left out" in error styling.** The trip summary shows a chip with
  `Icons.error_outline_rounded` counting `spots_unscheduled` — every place the
  planner considered and did not use. `_missedMustSeeLines()`'s own comment
  calls that "the planner working, not something a traveller needs to read".
  The chip is not tappable, so there is nothing to find out either.
- **B-01 — API docs public in production.** `app = FastAPI(title="GoYo App API")`
  (`backend/main.py:1266`) leaves `/docs`, `/redoc` and `/openapi.json` open, and
  `/` redirects to `/docs`. 124 routes and every schema, free to anyone.
- **B-02 — no HSTS on `api.goyonders.com`.** The `Caddyfile` sets no
  `Strict-Transport-Security`. The app is unaffected (it pins https and release
  builds ban cleartext); browsers and the admin dashboard are not.

## Approach

**A-02 / A-05.** Move `countLabel` out of `saved_page.dart` into the shared
`lib/utils/` (beside the other pure helpers) and use it at both sites. One
pluralisation rule for the app, reachable from any screen — the reason the two
wrong sites exist is that the right one was private to another file.

**A-04.** Count what the traveller asked for, not what the engine rejected:
the chip becomes the number of *must-sees* that did not fit
(`_missedMustSeeLines().length`, already computed for the Trip notes popover),
in informational styling, and tapping it opens that popover. When nothing they
named was dropped — the normal case — there is no chip at all, and "17 left
out" disappears rather than being restyled.

*Alternative (smaller):* keep the count as it is and only change the icon and
tint. Rejected unless asked for: it leaves a number on screen that means
nothing to the person reading it.

**B-01.** `docs_url` / `redoc_url` / `openapi_url` are `None` unless
`GOYO_PUBLIC_DOCS` is set — closed by default, so a forgotten variable in
production fails safe. `dev_sqlite.py` sets it, so local development keeps the
docs it uses. `/` stops redirecting to a route that may not exist and answers
with a one-line JSON identity instead.

*Alternative:* gate on the database URL looking like sqlite. Rejected: implicit,
and a production misconfiguration would open the docs rather than close them.

**B-02.** Add the header to the `Caddyfile`:
`Strict-Transport-Security "max-age=31536000; includeSubDomains"`. No `preload`
— that is a one-way commitment for the whole domain, submitted separately.
**Deployment is the owner's**: the file ships in the repo, and the runbook line
is written into the report.

## Scope

In: the two pill labels, the shared `countLabel`, the left-out chip, the FastAPI
docs gate and the root route, the Caddyfile header, tests for each.

Out: pushing anything to the VM (the owner deploys); the P3 follow-ups already
recorded (Explore's own 5-minute timer, the location-settings action at the
other call sites, Home polling under pushed routes, the sheet's 110 dp padding).

## Touched surfaces

- `flutter_app/lib/utils/` (new home for `countLabel`) · `lib/explore_page.dart`
  · `lib/saved_page.dart`
- `backend/main.py` (the `FastAPI(...)` call and `root()`) · `backend/dev_sqlite.py`
- `Caddyfile`
- Tests: `flutter_app/test/count_label_test.dart`,
  `backend/test_docs_gate.py` (added to `ci-backend.yml`'s explicit file list by
  hand, or it never runs)

## Data & API changes

None. No model, migration or response shape changes. `/openapi.json` stops
being served in production, which nothing in the repo consumes.

## Risks & unknowns

- Moving `countLabel` touches an import in `saved_page.dart`; the analyzer
  catches any miss.
- The left-out chip's meaning changes, so a trip that dropped 17 discovery
  candidates and no must-see loses a chip. That is the intent, and the QA
  report asks for it.
- Turning off `/openapi.json` would break any external client generating from
  it. Nothing in this repo does, and the flag turns it back on.
- HSTS is only as safe as the certificate renewal: if `api.goyonders.com` ever
  loses https for a year, browsers will refuse it. Caddy renews automatically
  and the app does not use a browser.
