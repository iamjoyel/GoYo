# A test harness for the admin panel

The last open build item from the 2026-11-07 audit. The panel has **zero
tests** against the backend's 1,683, and the last three batches of fixes
(A1–A10, B1–B6) were all verified by hand in a browser. That works once; it
does not survive the next person touching these files.

Branch `feat/admin-vitest`, worktree `.worktrees/admin-vitest`.

## Baseline (phase 2)

| Check | Result |
|---|---|
| `npm run lint` | clean |
| `npm run build` | ✓ 2120 modules · `index-D3vCLRIn.js` **495.78 kB** (gzip 145.64) |

Green, and byte-identical to the build that is live — so any change in that
number comes from this branch.

## What it is for

Not coverage. The harness exists to hold the specific behaviours that have
already broken once, so they cannot break again quietly:

| Guards | Because |
|---|---|
| The session guard and the 401 path | A1: sign-out left the token live for 12 h |
| `imageUrl` origin filtering | A10: any absolute URL in a record made the admin's browser fetch from a third party |
| Confirmation before destructive acts | B6: promote-to-Admin, reject-erasure and appeal decisions were one click |
| The config-wipe guard | B1: a silent config load failure left a form whose Save would blank the live home page |
| Pager arithmetic | B3, and two label bugs before it ("Showing 0–0 of 0", "Showing 26–7 of 7") |
| `queryString` serialisation | Every list page and every CSV export shares it |

**A test only counts if it fails against the bug it describes.** For the
regressions above I have the pre-fix code in git, so each new test is run
against the old behaviour and must go red before it is kept. A test that
passes either way is scaffolding, not a test.

## Stack

Exact-pinned, as the rest of `devDependencies` is:

- `vitest@5.1.0` — peer-compatible with the repo's `vite@8.3.5` and
  `@types/node@24.12.3`
- `jsdom@31.0.0`
- `@testing-library/react@16.3.3` + `@testing-library/dom@10.4.2` (a peer
  since RTL 16) + `@testing-library/user-event@14.6.8`
- `@testing-library/jest-dom@7.0.1`

**No `globals: true`.** `describe`/`it`/`expect` are imported in each file,
so `tsconfig.app.json` needs no new ambient types and nothing leaks into the
app's own type space.

## Tasks

### Task 1 — the harness itself
- **Files:** `package.json`, `vite.config.ts`, `src/test/setup.ts`
- **Change:** add the five dev deps; a `test` block on the Vite config
  (`environment: 'jsdom'`, `setupFiles`, `restoreMocks: true`,
  `include: ['src/**/*.test.{ts,tsx}']`) via `defineConfig` from
  `vitest/config`; `test` and `test:run` scripts. Setup imports
  `@testing-library/jest-dom/vitest` (which also augments vitest's `expect`
  types) and clears `localStorage` between tests.
- **Verify:** `npx vitest run` reports "no test files found" rather than a
  config error; `npm run build` still succeeds and the bundle is unchanged
  at 495.78 kB — test files live under `src/` for type-checking and linting,
  and Rollup must still leave them out.
- **Done when:** `npm test` runs.

### Task 2 — `auth.ts` and the session guard
- **Files:** `src/auth.test.ts`, `src/App.test.tsx`
- **Covers:** round-trip save/get; `get()` returns null for absent and for
  corrupt JSON rather than throwing; `logout()` clears storage *and* fires
  `admin_logout`. Then App: no session renders Login, a session renders the
  shell, and an `admin_logout` event while signed in drops straight back to
  Login.
- **Verify:** red when `App`'s event listener is removed.

### Task 3 — `api.ts`
- **Files:** `src/api.test.ts`
- **Covers:** `queryString` (drops `null`/`undefined`/blank, trims, no bare
  `?`, encodes); `imageUrl` (relative → API origin, API and media origins
  pass, `https://evil.example/x.png` → `undefined`, junk → `undefined`); the
  request interceptor attaches the Bearer token only to our own origin; the
  response interceptor calls `auth.logout()` on a 401 from `/api/admin` and
  **not** on a 401 from elsewhere or on a 500; `signOut` posts the revoke and
  still clears the session when that post rejects.
- **Verify:** red against the pre-A10 `imageUrl` and the pre-A1 `signOut`.

### Task 4 — destructive actions ask first
- **Files:** `src/pages/Users.test.tsx`, `src/pages/DeletionRequests.test.tsx`
- **Covers:** `User → Host` saves with no dialog; `→ Admin` and `Admin →`
  both ask, and `api.updateUserRole` is not called until Confirm; Cancel
  calls nothing; the `Admin` item is disabled for a non-Active account.
  Deletion requests: Reject asks, Cancel leaves it alone, Confirm sends
  `Rejected`.
- **Verify:** red against the pre-B6 handlers.

### Task 5 — the config-wipe guard
- **Files:** `src/pages/ContentManager.test.tsx`
- **Covers:** the highest-value one. With `getConfig` rejecting and the other
  three loads succeeding: no **Save changes** button, the dest-mode toggles
  disabled, the highlights still listed — and, driven through the component,
  `api.saveConfig` is never called. Then the healthy case, so the test cannot
  pass by rendering nothing.
- **Verify:** red against the pre-B1 page, which rendered Save and would PUT
  the empty defaults.

### Task 6 — pager arithmetic
- **Files:** `src/pages/Feedback.test.tsx`
- **Covers:** the range label at 0, 1 and many items; Previous disabled on
  page 1 and Next on the last; and the B3 race — with the list request held
  open, two Next clicks must both ask for page 2, not 2 then 3.
- **Verify:** red against the pre-B3 handler, which asked for page 3.

### Task 7 — CI
- **Files:** `.github/workflows/ci-admin.yml`
- **Change:** a `Test` step after Lint, before the build, `run: npm run
  test:run`. Keeps `permissions: contents: read`.
- **Done when:** the workflow runs the suite on every push and PR.

## Out of scope

- Coverage thresholds. A number here would reward testing the easy files.
- Charts, Locations, Support, Settings, Safety — worth tests later; this
  branch buys the harness and the regressions that have actually bitten.
- Extracting the duplicated pager arithmetic into a shared helper. It is the
  right refactor and the tests would be simpler for it, but it changes
  production code on a branch whose job is to add tests. Noted, not done.
