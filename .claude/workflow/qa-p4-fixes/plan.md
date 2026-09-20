# QA P4 fixes — plan

Branch `fix/qa-p4-fixes`, worktree `.worktrees/qa-p4-fixes`, off `599aab0`.

**Baseline (phase 2):** Flutter analyzer clean, `flutter test` 586 passed.
Backend `py_compile main.py` ok, `pytest test_app_security.py` 14 passed.
No pre-existing failures.

---

## A-02 / A-05 — "1 spots"

### Task 1 — `countLabel` moves somewhere both screens can reach
- **Files:** `lib/services/plurals.dart` (new) · `lib/saved_page.dart` (drop the
  function, import the new file) · `test/duration_format_test.dart` (add the
  import; its existing `countLabel` group stays exactly as it is).
- **Change:** move the function and its doc comment verbatim. Small pure
  helpers already live in `lib/services/` (`field_limits.dart`, `json_body.dart`).
- **Verify:** `flutter test test/duration_format_test.dart` green; `flutter analyze`
  clean.
- **Done when:** `countLabel` has one definition and the existing tests pass.

### Task 2 — the two pills use it (red first)
- **Files:** `test/plural_call_sites_test.dart` (new) · `lib/explore_page.dart:1805`
  · `lib/saved_page.dart:3238`.
- **Change:** the test reads both sources and fails on a hardcoded count
  plural (`length} spots'`, `length} saved spots'`); then
  `label: countLabel(displayPlaces.length, 'spot')` and
  `label: countLabel(_savedPlaces.length, 'saved spot')`.
- **Verify:** the new test red before the edit, green after; `flutter test`.
- **Done when:** one spot reads "1 spot" and one saved spot "1 saved spot".

---

## A-04 — "17 left out"

### Task 3 — the chip, as a widget with a test (red)
- **File:** `test/missed_must_sees_chip_test.dart` (new).
- **Cases:** nothing renders at 0 · at 1 it reads "1 must-see didn't fit" with
  `Icons.info_outline_rounded` (never `Icons.error_outline_rounded`) · at 2 it
  pluralises through `countLabel` · tapping fires `onTap`.
- **Verify:** red (no such widget).

### Task 4 — count what they asked for, and open the notes
- **File:** `lib/saved_page.dart` — public `MissedMustSeesChip({count, onTap})`
  beside `TripHeaderBar`; `_buildTripSummaryCard` replaces
  `if (leftOut > 0) _summaryStatChip(Icons.error_outline_rounded, '$leftOut left out')`
  with it, passing `_missedMustSeeLines().length` and an `onTap` that opens
  `TripNotesPopover` anchored to a new `_missedChipKey`; the now-unused
  `leftOut` local and its comment clause go.
- **Verify:** task 3's tests green; `flutter test`; analyzer clean.
- **Done when:** a trip that dropped only discovery candidates shows no chip,
  and one that dropped a must-see shows a tappable informational chip.

---

## B-01 — the API docs are public

### Task 5 — the gate, with its test (red)
- **Files:** `backend/test_docs_gate.py` (new) · `backend/main.py`.
- **Change:** `def public_docs_enabled(env) -> bool` (pure, reads
  `GOYO_PUBLIC_DOCS`, true only for `1`/`true`/`yes`, case-insensitive), then
  `app = FastAPI(title=..., docs_url=..., redoc_url=..., openapi_url=...)` — all
  three `None` unless enabled — and `root()` returns `{"service": "GoYo App API"}`
  unless enabled, redirecting to `/docs` when it is.
- **Test:** the predicate across unset/`1`/`true`/`0`/`""`/`no`; and, with the
  flag unset before `import main` (the scratch-DB dance from
  `test_app_security.py`), `/docs`, `/redoc` and `/openapi.json` all 404 while
  `/` returns 200 with the service name.
- **Verify:** `pytest test_docs_gate.py -q` red, then green.
- **Done when:** an unconfigured server serves no schema.

### Task 6 — keep local development's docs, and run the test in CI
- **Files:** `backend/dev_sqlite.py` (set `GOYO_PUBLIC_DOCS=1` with the other
  overrides, one comment line) · `.github/workflows/ci-backend.yml` (add
  `test_docs_gate.py` to the explicit list — it never runs otherwise).
- **Verify:** `python dev_sqlite.py` serves `/docs`; `pytest test_docs_gate.py`
  still green.

---

## B-02 — HSTS

### Task 7 — the header, and the runbook line
- **File:** `Caddyfile` — inside the `api.goyonders.com` block, above
  `reverse_proxy`: `header Strict-Transport-Security "max-age=31536000; includeSubDomains"`,
  with a comment saying why there is no `preload`.
- **Verify:** no local Caddy to validate against and **the owner deploys**, so
  this is reported as *code change implemented; runtime verification
  unavailable*, with the two commands to run on the VM and the `curl -I` that
  proves it.
- **Done when:** the file carries the header and the report carries the runbook.

---

## Phase 6–7

`/code-review` over the branch, findings to `review.md`, then the phase-2
baseline re-run and the owner's choice of ending. Then the final report table
for every bug in the QA pass.
