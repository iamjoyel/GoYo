# The wide check-in ring follows the category, not its name — review

Branch `fix/large-area-by-category`, commit `8f238d0` + the fixes below.
`/code-review high`, three findings, none critical.

## What was wrong

`completion_radius_m` matched a set of category NAMES in the code:

```python
LARGE_AREA_CATEGORIES = {"Mountain", "Beach", "Waterfall", "Campsite", "Cave"}
```

Admins rename categories from the panel, so the rule stopped matching the
moment one changed — and had. Run against the code as it stood on `main`:

| category | ring | places in production |
|---|---|---|
| Mountain peak | **150 m** | 19 |
| Lake | **150 m** | 62 |
| Beach | 200 m | 122 |
| Cave | 200 m | 1 |
| Waterfall | 200 m | 5 |
| Mountain | 200 m | **0 — no such category** |
| Campsite | 200 m | **0 — no such category** |

Two of the five entries matched nothing at all.

## The fix

`categories.large_area`, a flag on the row, which a rename cannot touch. The
owner asked to "match it with category id so if name changes also doesn't
matter"; hardcoding production ids would be wrong in every other database,
and a flag on the row is that idea in a portable form.

Lake joins Mountain peak as wide (the owner's call). Park and River were
considered and left narrow.

Three deliberate choices:

- **The seed is purely additive.** `_seed_large_area_flags` fills NULL rows
  once from the old names plus the two new ones and leaves anything already
  set alone, so nothing wide today narrows and an admin's decision survives
  every boot. `seed_data` sets the flag too, because it runs *after* the
  migration step and its rows would otherwise stay NULL on a fresh database.
- **NULL is "never decided", not "no".** Both the server and the app fall
  back to the seed names for an undecided row, so the two sides agree and a
  seed that failed cannot silently drop every beach to 150 m.
- **The payload carries the flag** so the app sizes its offline ring the same
  way. Its own name list stays, corrected, as the fallback for a place list
  cached before the field existed.

## Findings

| # | Severity | Where | Outcome |
|---|---|---|---|
| 1 | Important | `backend/main.py` `_seed_large_area_flags` | **Fixed** |
| 2 | Nit | `Locations.tsx` row checkbox | **Fixed** |
| 3 | Nit | `CategorySchema.large_area` | **Kept, documented** |

**1 — the except left an aborted transaction.** The seed swallowed its
exception but never committed on success or rolled back on failure. On
Postgres a failed statement aborts the transaction, so every later statement
in the startup block, and that block's closing `_conn.commit()`, would fail
— the API would not boot. Exactly the incident `_run_additive_migrations`
documents from 2026-09-12, whose guard (commit per step, rollback in the
except) the new function had not copied. It does now.

**2 — ten identically-named checkboxes.** Every row's visible label reads
"Wide area (200 m check-in)", so a screen reader announced ten of them with
nothing tying one to its category. Each input now carries
`aria-label="Wide area (200 m check-in) for <category>"`, which opens with
the visible text so voice control still matches it (WCAG 2.5.3). One test,
red without the attribute.

**3 — a NULL row reads narrow in the panel while the server may treat it as
wide.** Only reachable if the boot seed has failed, and the alternative —
serving the effective value — would hide the raw column from the one screen
that edits it. Left as is.

## Verification

| | baseline | after |
|---|---|---|
| backend pytest (CI list) | 2681 passed, 53 skipped | **2697 passed, 53 skipped** |
| admin vitest | 222 | **230** |
| flutter test | 2057 | **2059** |

`flutter analyze` clean, `eslint` clean, `tsc -b --noEmit` clean,
`npm run build` clean with `VITE_API_ORIGIN` set.

Every new test was run against the pre-fix code: the 8 admin tests all
failed, the 2 flutter tests failed, and the backend's rename test describes a
flag that did not exist. The bug itself was reproduced by importing `main.py`
from `main` and printing the ring per category (the table above).

In a browser against the local backend: the ten seeded categories showed
Beach / Mountain / Waterfall / Campsite ticked and the rest clear; renaming
"Mountain" to "Mountain peak" saved with the box still ticked and the row in
the database reads `('Mountain peak', 1)` — the exact move that used to
narrow the ring. Zero overflow at 375 px, no console errors.

## Shipping

- Backend: needs a deploy (push-then-pull). The column is added by
  `_ADDITIVE_COLUMNS`; no data is rewritten and nothing in `places` changes.
- Admin panel: rebuilds itself from `main` via Cloudflare.
- App: the mirror ships in build 1.0.6. Until then the app's corrected name
  list keeps offline check-ins agreeing with the server.
