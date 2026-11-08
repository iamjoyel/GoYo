# B1–B6 — the admin panel's functional bugs

Third pass over the 2026-11-07 audit (`.claude/workflow/admin-audit-2026-11-07/report.md`).
Batch 1 was A1/A3/A4/A5/A7 (`135913a`), batch 2 A2/A6/A8/A9/A10 (`e41d3c4`).
This batch is **frontend only** — no backend file is touched, so the 1,683-test
backend suite is not in scope.

Branch `fix/admin-audit-b1-b6`, worktree `.worktrees/admin-audit-b`.

## Baseline (phase 2), recorded before any edit

| Check | Result |
|---|---|
| `npm run lint` | clean, no output |
| `npx tsc -b --noEmit` | exit 0 |
| `npm run build` | ✓ 2120 modules · `index-dBWf9ZaK.js` **492.52 kB** (gzip 144.59 kB) · CSS 15.74 kB |

Green. Anything red after the change is a regression.

## One thing the audit under-stated, fixed here

B1 is written up as cosmetic — *"an outage reads as 'No highlights yet.'"* It
is not only cosmetic. `ContentManager` loads four things and discards three of
the failures; one of those three is `getConfig()`, and `config` falls back to

```ts
{ hero_title: '', hero_subtitle: '', categories: [], hero_image: '' }
```

`api.saveConfig` is a **full `PUT`** of that object. So after a failed config
load the form shows blank fields that look like real, empty content, and

- **Save changes** (`ContentManager.tsx:64`) writes the blanks over the live
  home page — hero title, subtitle, categories and hero image, for every
  traveller in the app; and
- the Auto/Manual **destinations toggle** (`:118-121`) PUTs `{ ...config,
  dest_mode }`, so a *single click* on an unrelated control does the same
  wipe, with no form filled in at all.

That is recurring bug shape #6 (a rebuild request built from defaults) sitting
underneath shape #2, and it is destructive. Task 1 gates both paths rather
than only relabelling the empty state.

## Tasks

### Task 1 — B1: `ContentManager` tells a failed load from empty content
- **Files:** `admin_dashboard/src/pages/ContentManager.tsx:1-37, 180-260, 285-345, 390-405`
- **Change:**
  - Import `LoadError`.
  - Add `loading` (init `true`) and `errors: Record<Section, string>` where
    `Section = 'highlights' | 'destinations' | 'config' | 'places'`.
  - Rewrite `fetchData` so each of the four requests records its own failure
    instead of `.catch(() => {})`. One toast for the batch, not four. No
    synchronous `setState` in the effect path (the `react-hooks/set-state-in-effect`
    rule Users.tsx documents) — `setLoading(false)` settles in `.then`.
  - Render per section, following `Users.tsx:152-158`: spinner → `LoadError`
    → empty state → content.
  - **Config panel:** when `errors.config` is set, render `LoadError` in place
    of the form *and* hide the Save button, so there is nothing to write
    blanks with. Disable the dest-mode toggle for the same reason, with a
    comment naming the wipe it prevents.
  - **Place picker:** distinguish "could not load the spots" from "no spots
    match your search".
- **Verify:** `npx tsc -b --noEmit`; then in the browser with the backend
  **stopped**, the page shows four load errors and no Save button; with it
  running, normal content; a single-endpoint failure (XHR patched in the
  console) marks only that section.
- **Done when:** no `.catch(() => {})` remains in the file and the config form
  cannot be submitted from defaults.

### Task 2 — B2: the Analytics audit panel says when it could not load
- **Files:** `admin_dashboard/src/pages/Analytics.tsx:1-10, 64-84, 315-345`
- **Change:** `auditError` and `actionsError` state; the audit table renders
  `LoadError` when the load failed and nothing is on screen, keeping the rows
  it already has when a 20-second refresh fails (a poll blip must not blank a
  loaded table); the action `<select>` says so when its options failed.
  The existing comment at `:337` already insists an audit log must not let
  "nothing matched" read as "did nothing" — extend it to the failure case.
- **Verify:** `npx tsc -b --noEmit`; with the backend stopped mid-poll the
  table keeps its rows; on a first load with the backend down it shows the
  error, not "No audit events yet."
- **Done when:** neither `.catch(() => {})` remains in `Analytics.tsx`.

### Task 3 — B3: the Feedback pager steps from the page the server reported
- **Files:** `admin_dashboard/src/pages/Feedback.tsx:1382-1392`
- **Change:** `update({ page: shown.page - 1 })` / `{ page: shown.page + 1 }`,
  matching `Support.tsx:500-520`; carry a short comment pointing at that fix
  so the two pagers are visibly the same device.
- **Verify:** two fast Next clicks on a two-page list land on page 2, not 3.
- **Done when:** `query.page` no longer appears in either click handler.

### Task 4 — B4: the Feedback sheet stops throwing typing away
- **Files:** `admin_dashboard/src/pages/Feedback.tsx:337-360, 607`
- **Change:** two parts, because Escape is only half of it.
  - Replace `DetailDrawer`'s hand-rolled overlay and key handler with
    `<Modal isOpen title={…} width={720} closeOnEscape>`. The component it
    was copied from already guards `e.isComposing`, a focused
    `INPUT`/`TEXTAREA`, and the topmost `.modal-overlay` (so Escape in the
    bulk-confirm dialog that renders over this sheet closes that dialog
    alone). Deleting the copy is what stops the two drifting again.
  - The sheet holds three `BlurInput`s — *Fixed in*, *Resolution*, *Internal
    note* — which are uncontrolled and commit **on blur**. Dismissing the
    sheet unmounts them, so an uncommitted edit is lost silently. The X and
    the backdrop lose it exactly as Escape did. Wrap `onClose` to blur the
    active element first, committing the field through the same `onSave` the
    list already uses, then close.
- **Verify:** type in *Internal note* and press Escape → nothing closes, text
  intact; type and click the backdrop → the sheet closes **and the note is
  saved**; Escape with focus on a select or outside a field → closes;
  Escape with the bulk-confirm open → only the confirm closes.
- **Done when:** `DetailDrawer` adds no `keydown` listener of its own.

### Task 5 — B5: a safety report's Resolution shows what was stored
- **Files:** `admin_dashboard/src/pages/Safety.tsx:416-435`
- **Change:** drop the `useState` seeded once from `report.resolution` and
  make the input uncontrolled with `defaultValue` plus
  `key={`resolution-${report.id}-${report.resolution ?? ''}`}` — the device
  `Feedback`'s `BlurInput` documents: a successful save remounts the field
  with the server's value, a failed one leaves the typed text in place. The
  parent already refetches (`ReportDetail.save` awaits `load()`), so the new
  value does arrive.
- **Verify:** save a note with trailing spaces → the field redraws trimmed as
  stored; a save that fails leaves the text to retry.
- **Done when:** no local copy of `resolution` survives the save.

### Task 6 — B6a: confirm a role change that touches Admin
- **Files:** `admin_dashboard/src/pages/Users.tsx:72-81, 185-200, 292-299`
- **Change:** a `roleTarget` state and a second `ConfirmDialog`. Confirm only
  when Admin is on one side of the change — granting the back office, or
  taking it away; `User ↔ Host` stays one click, because a confirmation
  people meet on every harmless change is one they learn to click through.
  The message says what the role can reach, and for a promotion that the
  account must be Active (the backend refuses otherwise — audit A9/R2).
- **Verify:** `User → Host` saves directly; `→ Admin` and `Admin →` ask first;
  Cancel changes nothing.
- **Done when:** `changeRole` is unreachable without a confirmation for Admin.

### Task 7 — B6b: confirm rejecting a deletion request
- **Files:** `admin_dashboard/src/pages/DeletionRequests.tsx:112-138`
- **Change:** a `rejectTarget` state and a `ConfirmDialog`, mirroring the
  approve path that is already confirmed. Wording says plainly that this is a
  refusal of an erasure request and that the person must ask again — the
  page's own `fetchRequests` comment notes these carry a legal clock.
- **Verify:** Reject asks first; Cancel leaves the request Pending.
- **Done when:** neither button on a Pending card acts on one click.

### Task 8 — B6c: confirm an appeal decision
- **Files:** `admin_dashboard/src/pages/Safety.tsx:645-665`
- **Change:** a `confirmDecision` state and a `ConfirmDialog` over the appeal
  modal (`Modal`'s topmost-overlay guard already keeps Escape from closing
  both). The message quotes the decision note, since that is what the person
  will read, and repeats what the page already says: a decision is final and
  each action can be appealed once. `danger` for Upheld, not for Overturned —
  lifting an action is the recoverable direction.
- **Verify:** both buttons ask first; the note text appears in the dialog;
  Cancel leaves the appeal Open.
- **Done when:** no decision is one click away.

## Verification for the batch

- `npm run lint`, `npx tsc -b --noEmit`, `npm run build` against the baseline
  above. There is no Vitest harness yet (still open from the audit), so
  behaviour is verified in the browser, not by unit test — stated plainly
  rather than implied.
- Local backend `backend/dev_sqlite.py` + the dashboard dev server, never
  production.
- Every touched page re-walked at **375 / 768 / 1440**, measuring document
  overflow rather than eyeballing it.
- Load-failure paths exercised by actually stopping the backend, and a
  single-section failure by patching XHR for one URL.

## Out of scope, deliberately

- The page-level analytics error (`Analytics.tsx:84`) already says it is an
  error rather than claiming no data; it has no retry button, but the 20s
  poll is the retry. Not part of B2.
- The Vitest harness, D1, E1, E2 — separate open items.
