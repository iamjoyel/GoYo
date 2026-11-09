# Dialog focus handling — the change and its review

**The finding.** `Modal.tsx` declared `aria-modal="true"` and did nothing to
back it up: no focus moved in, nothing contained it, nothing restored it, and
the page behind stayed fully interactive. Tab walked straight out of an open
confirmation into the page — where, on this panel, the neighbours are
Suspend, Delete user and Approve.

Fixed once in `Modal`, which `ConfirmDialog` and five pages all render
through, rather than surface by surface.

- Focus moves to the first control on open, falling back to the dialog itself.
- Tab and Shift+Tab wrap inside. Capture phase, topmost-only, matching the
  existing Escape handling.
- Closing restores focus — unless the element is gone, the normal case when
  the dialog's own action removed the row it sat in.
- `#root` is marked `inert` while any dialog is up, ref-counted for stacking.

`inert` is the reason the dialog is now portalled to `<body>`: it lives inside
`#root`, so the background could not be made inert while the dialog was part
of it. Overlays therefore sit in `<body>` in the order they opened, which is
what the topmost checks already read.

## Proof it does something

Ten of the 14 new tests fail against the previous component — every focus and
inert claim. The four that pass are the ones that should either way.

Confirmed in a real browser on the Users delete confirmation: the overlay is a
child of `BODY`, `#root` carries `inert`, focus lands on Close, **six Tabs and
three Shift+Tabs never leave the dialog and never enter `#root`**, and on
Cancel the inert comes off and focus returns to the Delete user button.

The Feedback sheet still renders at its full 720px, dead centre of the
overlay's content box (`offset: 0`); the 8px it appears to be off against
`window.innerWidth` is that overlay's own scrollbar and predates this change.

## Review: one finding, mine

| # | Severity | File | Finding | Outcome |
|---|---|---|---|---|
| R1 | Medium | `Toast.tsx:35` | Toasts fell inside the inert subtree | Fixed |

Marking `#root` inert took the toast stack with it, because the stack rendered
inside the app root while dialogs had just been portalled out of it. A toast
raised while a dialog *stays* open — saving a resolution note on Safety leaves
the sheet up and fires `toast.success('Saved')` — was still visible on screen
but gone from the accessibility tree.

Fixed by portalling the stack to `<body>` alongside the dialogs. While there,
`role="status"` and `aria-live="polite"`: the older gap, and the worse one —
these messages are the only confirmation a save worked and **nothing was
announcing them at all**, dialog or no dialog.

## Checked and left alone

- **StrictMode double-invokes the focus effect in dev** (mount → cleanup →
  mount), so focus bounces to the trigger and back once on open. The counter
  stays balanced and production is unaffected; adding a guard would complicate
  the effect for a dev-only flicker.
- **`focusableIn` does not filter on visibility.** The usual `offsetParent`
  test reports everything as hidden under jsdom, which would silently empty
  the list in the tests, and everything a dialog renders is on screen while it
  is open.
- **Radio groups and `aria-disabled`** are not special-cased in the focusable
  selector. The panel has neither inside a dialog today.

## Result

| Check | Baseline | After |
|---|---|---|
| `npm run lint` | clean | clean |
| `npx tsc -b` | clean | clean |
| `npx vitest run` | 59 passed | **75 passed** (9 files) |
| `npm run build` | 495.78 kB | 496.99 kB |
