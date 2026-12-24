# Admin inbox: plan

Design approved by the owner on 2026-12-24 ("approve make everything working").
Branch `feat/admin-inbox`, from `c569b13`.

Baseline: admin lint clean, 533 tests in 29 files, build green. Backend CI list
green on `main` at the same commit (six local failures are this PC's packages).

## A. Server
- A1 `GET /api/admin/inbox`: one ordered list over messages, photo cases,
  people reports, appeals and held photos. Role decides which kinds. Views:
  todo, mine, messages, reports, photos; `state=open|done`; `kind`; `q`; paged.
- A2 The bell uses the same to-do count, and counts held photos only (a
  reported photo is its case).
- A3 `support_saved_replies` and its routes.

## B. Panel
- B1 `api.ts` types and calls; a general reply may carry a sender and pictures.
- B2 `Composer` and `Transcript`, shared by the message pane and the case.
- B3 `Moderation.tsx`: the open case becomes `OpenCase`, with decisions and chat
  first and the rest behind Details. Its page stays as "All photo cases".
- B4 `Safety.tsx`: report and appeal bodies usable outside their dialogs. Its
  page stays as "Safety records".
- B5 `Inbox.tsx`: list, item, next item, shortcuts, notice dialog.
- B6 Routes, sidebar, bell links, redirects. Support and Photo review pages go:
  everything they did is in the Inbox.
- B7 Saved replies on the setup page.
- B8 Spacing and narrow tables across the panel.

## C. Finish
Full suites against the baseline, mutation checks, browser pass with real data
for every role, map, review.

## Decided while planning
- The searchable case and safety tables are kept, reached from the Inbox's More
  menu. They filter by date, category and status, which the to-do list does not.
- Keeping or removing a photo resolves its case only while "Resolve the case
  too" is ticked, because resolving tells the reporter and starts the clock that
  deletes evidence.
- Moderation setup is already under Settings in the sidebar. It stays there as
  "Inbox setup" and gains saved replies.
