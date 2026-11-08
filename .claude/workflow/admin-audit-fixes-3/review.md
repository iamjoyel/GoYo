# B1–B6 — code review (phase 6)

`/code-review high` over `fix/admin-audit-b1-b6` at `862a02f`, diff against
`main`. Level `high` because the branch touches moderation decisions,
deletion requests and role changes.

**Four findings, none critical. All four fixed rather than deferred** — each
was a few lines, and three of them weakened the very fixes they sat in.

| # | Severity | File | Finding | Outcome |
|---|---|---|---|---|
| R1 | Major | `ContentManager.tsx:61` | Overlapping batches: a stale failure could re-hide freshly loaded config | Fixed |
| R2 | Minor | `Analytics.tsx:355` | Stale banner mislabelled rows belonging to a different filter | Fixed |
| R3 | Major | `Analytics.tsx:74` | The action filter never recovered from a failed load | Fixed |
| R4 | Minor | `Users.tsx:77` | Promotion confirmed for accounts the backend refuses | Fixed |

---

## R1 — a stale batch could undo a newer one

`fetchData` had no sequence guard, so two overlapping batches could write in
either order. The damaging ordering: a batch whose `getConfig` **failed**
lands *after* a batch whose `getConfig` **succeeded**, re-setting
`errors.config`. The config panel flips back to `LoadError`, taking the Save
button and the destinations toggle with it, over data that is loaded and
correct.

**My first write-up of this named an unreachable trigger** — two `Try again`
clicks in different panels. That cannot happen: `retry()` sets `loading`,
which replaces every panel with a spinner and removes the buttons until the
whole batch settles. The reachable path is a **mutation-driven refetch**:
`toggleHighlight`, `saveHighlight`, `saveDestination` and `confirmDelete` all
call `fetchData()` *without* touching `loading`, so the panels keep their
content and the config panel's `Try again` stays live underneath.

Fixed with a `requestSeq` ref, the device `Safety.tsx` already uses; only the
newest batch may write, in either outcome.

**Verified in the browser, not argued.** With the config panel erroring,
flipping a highlight's Live/Draft started batch A (config set to fail three
seconds later), and `Try again` was still clickable — confirming the overlap
is reachable. Batch B then succeeded. The network log shows the ordering that
matters:

```
13284.426  GET localhost:8000/api/admin/content/config → 200 OK     (batch B)
13284.428  GET localhost:9/api/admin/content/config    → FAILED     (batch A, stale)
```

The failure landed *after* the success, and the form, the hero input and the
Save button all stayed. Before the guard that last line would have put the
error back.

## R2 — the stale banner said the wrong thing after a filter change

A failed load leaves the previous rows on screen. When the failed request was
a *filter change*, those rows answer the previous filter while the controls
above show the new one, and the banner only claimed they were not current —
so 60 unfiltered rows read as the matches for `admin_auth_denied`.

Fixed by recording `shownFor`, the filter the rows actually answer, and
wording the banner for each case. Clearing the table on every keystroke was
rejected: the search box is debounced, so it would flicker empty while typing.

Both branches verified: with the filter moved on, *"Could not load this filter
— the rows below answer the previous one, not this."*; after a successful
filtered load (8 rows) followed by a failed poll, *"Could not refresh — these
are the last rows that loaded."*

## R3 — the action filter could not recover

The `getAuditActions` effect has `[]` deps and the new retry only bumps
`auditNonce`, which that effect did not read. A failure left the dropdown at
"All actions (list unavailable)" for the rest of the session: the label was
honest but there was no way back except a page reload.

`auditNonce` added to its deps. Verified: with both audit requests failing on
mount, one `Try again` restored the table (67 rows) **and** the filter
(17 options, label back to "All actions").

## R4 — a confirmation that leads to a 400

`changeRole` offered the promotion dialog without checking `user.status`,
although the backend refuses promoting a non-Active account (audit A9/R2,
deployed 2026-11-08) and the dialog's own text says the account must be
Active. The admin confirmed, then got an error toast.

The `Admin` item is now disabled for a non-Active row, with the reason in its
title. Verified on a Suspended account: `Admin` disabled, title *"Activate the
account first — it is Suspended"*, `User` and `Host` still selectable.

---

## After the fixes

| Check | Baseline | After |
|---|---|---|
| `npm run lint` | clean | clean |
| `npx tsc -b --noEmit` | exit 0 | exit 0 |
| `npm run build` | 492.52 kB | 495.78 kB (gzip 145.64) |
| Document overflow at 375 / 768 / 1440 | — | 0 px on all seven pages |
| Console in a fresh tab | — | no errors, no warnings |

## Not changed, and why

- **`loading` is page-wide, so a retry spinners every panel**, including ones
  that loaded. Cosmetic, and making it per-section would complicate the state
  for no correctness gain.
- **A mutation-driven refetch still does not show a loading state.** That is
  the pre-existing behaviour and it is what keeps the list from flickering on
  every toggle; R1's guard makes it safe.
- **`ConfirmDialog` does not pass `closeOnEscape`**, so Escape never dismisses
  a confirmation. Deliberate for a question that should be answered, and it is
  what makes Escape over the appeal sheet a no-op rather than a hidden
  decision.
