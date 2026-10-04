# Shared upload deleted by one of its owners — design

Approved 2026-10-04 (plan mode, `~/.claude/plans/1-bug-found-by-wise-hammock.md`).

## Problem

A tester reported that National Museum of Scotland (place 7) shows a grey card with the
"image not supported" glyph in Explore. Reproduced on the OnePlus, +41 from Play. The app is
right: `/uploads/18b211c6-cb8a-4438-b0e8-05aa2d1518f0.jpg` 302s to the CDN, which 404s the
original, `_md.webp` and `_th.webp`. The object is gone from R2. The other 41 stored paths
(32 places, hero, Connect photos, avatars) all return 200.

A Home highlight picked from a spot stores the spot's own `/uploads/…` path: the server copies it
in `_apply_highlight_place` and the dashboard copies it in `ContentManager.tsx:96`.
`update_highlight` and `delete_highlight` then call `delete_upload()` on that path with no check,
so removing or re-imaging a highlight deletes the spot's photo, and the reverse holds for place
edits and deletes. In production `highlights_id_seq` = 3 with only rows 2 and 3 left, so
highlight 1 was deleted. That is very likely the museum, but highlight deletes aren't audited, so
it isn't proven. Highlights 2 and 3 share files with places 1 and 3 right now.

## Approach

Delete an upload only when no row still references it. Add `_upload_in_use(db, url)`, which checks
every image column in the schema, and `release_upload(db, url)`, which calls `delete_upload` only
when that check is false. Use it at the six content-admin sites, all of which delete after their
commit.

Rejected:
- Highlights reading the place image at serve time instead of storing it: a bigger change across
  the Home payload and the dashboard, and the copy is intended.
- Reference counting in a table: a new table and a migration for a 42-row problem.

## Scope

In scope: `backend/main.py` (helper and the six call sites), regression tests in
`backend/test_image_variants.py`, and a `CODEBASE_MAP.md` gotcha line.

Out of scope:
- The account-purge path (it deletes files before their rows by design, and nothing it owns is
  shared).
- The avatar and Connect replacements (always fresh keys).
- A softer fallback glyph (it needs a Play release).
- Audit rows for highlight CRUD.

The photo itself is restored by the owner re-uploading it in the dashboard. That is data, not
code.

## Touched surfaces

backend only: `backend/main.py` near `delete_upload` (~370), and lines ~3279, 3290, 3325, 3336,
6522, 6540–6542. Tests: `backend/test_image_variants.py`, already in CI's explicit list.

## Data & API changes

None. No schema, endpoint or response changes.

## Risks & unknowns

- One extra indexed-or-tiny-table SELECT per content-admin image delete. The tables are tens of
  rows, and it is admin-only.
- An exact-string match: every writer stores `/uploads/<key>` (verified on the 42 production
  paths). A differently-spelt copy of the same key would not be seen as shared.
- A file kept because of a reference is cleaned up when the last referencing row lets go of it.
