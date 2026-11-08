# Vitest harness — code review (phase 6)

`/code-review high` over `feat/admin-vitest` at `864c26f`, diff against
`main`. Level `high` because the branch adds five dependencies and changes
CI, and because a harness that gives false confidence is worse than none.

**Two findings, same root cause, both fixed.** No production code changed on
this branch.

| # | Severity | File | Finding | Outcome |
|---|---|---|---|---|
| R1 | Major | `src/App.test.tsx` | The suite sent real requests to `localhost:8000` | Fixed |
| R2 | Minor | `src/pages/ContentManager.test.tsx` | Eight api methods left unstubbed — the same trap, latent | Fixed |

---

## R1 — the tests were talking to a real backend

Every `vi.mock('../api', …)` factory did `{ ...actual.api, ...mocks }`, which
leaves every method the file did not name as **the real one**. `Topbar`
fetches the deletion queue on mount, and no App test stubbed it.

Demonstrated rather than reasoned. With the local dev backend running:

```
INFO: "OPTIONS /api/admin/deletion-requests HTTP/1.1" 400 Bad Request
INFO: "GET /api/admin/deletion-requests HTTP/1.1"     401 Unauthorized
```

and afterwards, in that database:

```
admin_auth_denied | unknown | /api/admin/deletion-requests   ×2
```

A frontend unit test writing rows into a developer's audit log.

**Why it still passed, which is the worrying part.** jsdom's CORS preflight
is refused, so axios reports an opaque network error rather than a 401
response; the response interceptor checks `err.response?.status === 401`,
finds nothing, and leaves the session alone. The suite was green because the
request *failed the right way by accident*. Let that preflight ever succeed —
a CORS change, a different jsdom origin — and the interceptor calls
`auth.logout()` in the middle of the tests about the session guard, and they
fail for a reason that has nothing to do with the guard.

**Fixed** with `src/test/api-mock.ts`: `strictApi(actual.api, mocks)` replaces
every method the test did not stub with one that rejects, naming itself. A
rejected promise rather than a thrown error, because these are called from
effects and click handlers that already have a `.catch` — throwing
synchronously would break rendering instead of reporting the problem.
`getDeletionRequests` is now stubbed in `App.test.tsx` as well.

Verified twice, both with the backend running:

- full suite green, and **no new audit rows** (still 2, from before the fix);
- and again with the `getDeletionRequests` stub deliberately deleted — still
  no new rows, so the seal does not depend on remembering to stub.

That second run is the honest limit of this guard: Topbar swallows the
rejection, so a forgotten stub is silent there rather than loud. What the
guard guarantees absolutely is that **no test can reach the network**; it
reports loudly only where the caller does not catch.

## R2 — the same trap, one page over

`ContentManager.test.tsx` left `toggleHighlight`, `uploadImage`,
`createHighlight`, `updateHighlight`, `deleteHighlight`, `createDestination`,
`updateDestination` and `deleteDestination` unstubbed. Nothing triggers them
today, so this was a trap rather than a defect — and the obvious next test on
that page is a click on the Live/Draft toggle, which is exactly the control
B1 showed could wipe the home page. Same `strictApi` fix.

---

## After the fixes

| Check | Baseline | After |
|---|---|---|
| `npm run lint` | clean | clean |
| `npm run build` | `index-D3vCLRIn.js` 495.78 kB | **identical hash and size** |
| `npx vitest run` | — | 59 passed, 7 files |
| Audit rows written by a test run | 2 | 0 |

The bundle hash being unchanged is the point: the tests sit under `src/`, so
`tsc -b` type-checks them (verified by planting a type error, which failed
the build) and eslint lints them, while Rollup still leaves them out.

## Considered and not done

- **A coverage threshold.** It would reward testing whatever is easiest, and
  this suite is deliberately chosen around what has already broken.
- **Failing the run on an unhandled rejection.** It would turn R1-shaped
  mistakes loud everywhere, not just where the caller rethrows. Worth doing,
  but it changes how every future test behaves and belongs in its own change
  rather than smuggled into this one.
- **`aria-pressed` on the destinations toggle.** It would let the
  ContentManager test assert the live mode semantically instead of reading
  `style.backgroundColor`, and it is better for screen readers — but it is a
  production change on a branch whose job is to add tests.
