# Cases + GoYo Chat Support: task plan, PR 2 (admin panel)

The design is `design.md` in this folder, approved 2026-12-06. PR 1 (server) is
merged as `763726e` and **deployed** (2026-12-09). This file covers **PR 2, the
admin panel**; PR 3 (the app) gets its own list.

- **Branch:** `feat/case-support-panel`, in worktree `.worktrees/case-support-panel`.
- **Base:** main at `744fc2b`.
- **Rules:** surgical diffs; CRLF everywhere; tests first; one commit per
  red → green → refactor cycle. No `dart format`-style reformatting of a file
  I only touch two lines of.

## Baseline (phase 2), recorded 2026-12-09 at 744fc2b

From `admin_dashboard/`, after `npm ci`:

| Command | Result |
|---|---|
| `npm run lint` | clean, no output |
| `npm run test:run` | **22 files, 238 tests passed** (19.2 s) |
| `VITE_API_ORIGIN=https://api.goyonders.com npm run build` | **built in 772 ms** |

The build's "chunks larger than 500 kB" warning is pre-existing and not a
failure. `VITE_API_ORIGIN` is required: `vite.config.ts` refuses a production
build without it, and a missing one locally is a false red
(`ci-admin.yml:44`). Anything newly red after this is a regression.

## What the server already gives us (read at 744fc2b, not assumed)

Routes, exact shapes, and the permission each one demands:

| Route | Perm | Notes |
|---|---|---|
| `GET /api/admin/me` | any admin | `{email, user_name, admin_role, role_label, permissions[]}` |
| `PUT /api/admin/users/{id}/admin-role` | `roles.manage` | body `{admin_role}`; returns `AdminUserRow`, which **already carries `admin_role`** |
| `GET /api/admin/cases` | `case.view` | `status` (a `CASE_STATUSES` value or `open`), `priority`, `category`, `assignee`, `unassigned`, `mine`, `date_from`, `date_to`, `q`, `page` → `{cases[], total, page, page_size: 25, counts}` |
| `GET /api/admin/cases/attention` | `case.view` | `{new, urgent}` — declared **above** `{case_id}` on purpose |
| `GET /api/admin/cases/{id}` | `case.view` | `{case, photo, place, reporter, owner, evidence[], conversations{reporter,owner}, events[], notes[], actions[], duplicates[], related[]}` |
| `PATCH /api/admin/cases/{id}` | `case.manage` | `{status?, priority?, assignee_email?, note?, escalate?}`; `escalate` **rejects** a status or priority sent with it (400) |
| `POST …/{id}/notes` | `case.message` | `{text}` |
| `POST …/{id}/photo` | `photo.moderate` (+ `photo.remove` for remove) | `{action, note?, owner_message?}`, action ∈ keep/hide/restore/remove |
| `POST …/{id}/account-action` | `account.restrict` (+ `account.suspend`) | `{kind, days?, message, note?}`, kind ∈ warning/photos_restricted/connect_restricted/suspended |
| `POST …/{id}/duplicate` | `case.manage` | `{of}` — a case ref or `#id` |
| `POST …/{id}/messages` | `case.message` | `{party, identity?, text?, file_tokens?}` |
| `GET /api/admin/support` | — | now takes `kind` (`general` default / `case` / `all`), `case_ref`; rows gain `kind, conversation_id, party, case_id, case_ref, category_label` |
| `GET/PATCH /api/admin/support/conversations/{id}` | `case.view` / `case.manage` | PATCH `{status?, assignee_email?}` |
| `POST …/conversations/{id}/messages` · `/notes` | `case.message` | |
| `POST /api/admin/support/files` | `case.message` | multipart `file` → `{file_token, width, height, bytes}` |
| `GET /api/admin/support/files/{ref}` | `case.view` | **bytes, `private, no-store`** — needs the Bearer header, so never an `<img src>` |
| `GET/POST/PATCH /api/admin/report-categories` | `case.view` / `settings.moderation` | |
| `GET/POST/PATCH /api/admin/support-identities` | `case.view` / `settings.moderation` | |

Constants to mirror exactly: `CASE_STATUSES` (New, Under Review, Awaiting More
Information, Action Required, Resolved, Rejected, Closed), `CASE_SOLVED`
(Resolved, Rejected, Closed), `CASE_PRIORITIES` (Low, Normal, High, Urgent),
`CASE_PAGE_SIZE` 25, `CASE_PARTIES` (reporter, owner).

## Decisions made while planning

- **`/me` is delivered the way Toast already is.** `components/toast-context.ts`
  holds the context and hook; `Toast.tsx` holds the provider. I copy that split
  exactly — `perms-context.ts` plus `PermissionsProvider.tsx` — because the
  eslint config has `react-refresh/only-export-components`, so a `.tsx` that
  exports a component must not also export a hook.
- **The context defaults to no permissions.** Until `/me` answers, every gated
  button is hidden rather than shown-then-withdrawn. The server is the real
  check either way (403).
- **Nav gating needs three buckets, not ten permissions.** `admin_roles._RULES`
  grants whole *areas*: a Moderator may enter cases/support/photo-review/safety
  and nothing else, so showing them Users or Analytics would be showing them a
  403. `lib/permissions.ts` gets one small table — `panel` | `casework` |
  `moderation` — documented as a mirror of `_RULES`, with a test that pins it to
  the design's matrix. I am **not** re-implementing the server's regexes.
- **Evidence is fetched, not linked.** `AuthedImage` asks axios for the blob (the
  interceptor adds the token), makes an object URL, and revokes it on unmount.
  `imageUrl()` is wrong for evidence and must not be used there.
- **Moderation Settings is its own route** (`/settings/moderation`, nav entry
  "Moderation setup" in the System group, gated on `settings.moderation`), with a
  link from the Settings page. Settings today is a flat grid of `.panel` cards
  with no tab bar, so adding two list editors to it would make one long page.
- **`titleFor` learns prefixes, carefully.** It must keep answering "Not found"
  for an unknown path — that fallback is what made an earlier title drift
  visible. Only entries that opt in (`prefix: true`) match by prefix.
- **`.card` is a phantom class.** `.card` / `.card-header` are in no stylesheet;
  only `PhotoReview.tsx` and `PhotoReportsPanel.tsx` use them, so those boxes
  render unstyled today. Both files are in PR 2's path anyway (the Reports tab
  goes), so the fix is two renames to the real `.panel` / `.panel-head`.
- **`PhotoReportsPanel` is deleted, not left dead.** The design replaces the
  Reports tab with a link to the Moderation Centre; its server routes stay for
  older clients. Leaving a 229-line unreferenced component would fail the next
  dead-code audit.

## Tasks

Each task: files → change → verify → done when. Commands run from
`admin_dashboard/`. `TEST` means `npm run test:run`, `BUILD` means
`VITE_API_ORIGIN=https://api.goyonders.com npm run build`.

### A. Roles foundation (nothing can hide a button before the panel knows who it is)

**A1. The permission vocabulary, pure.**
- **Files:** new `src/lib/permissions.ts`, new `src/lib/permissions.test.ts`
- **Change:** `AdminPermission` union of the 10 server keys; `AdminRole` union of
  the 4; `ROLE_LABELS`; `can(permissions, perm)`; `NAV_AREAS` table
  (`panel` | `casework` | `moderation` → which roles may enter), mirroring
  `admin_roles._RULES` with that said in the comment.
- **Verify:** tests first — a Moderator has casework and moderation but not
  panel; a Support Agent casework only; Read-only panel (view) and casework; an
  unknown role string gets the least, matching `effective()`.
- **Done when:** `TEST` shows the new file red, then green.

**A2. `/me` on the wire.**
- **Files:** `src/api.ts` (types near `SupportThreadSummary`; method near
  `supportThreads`), `src/api.test.ts`
- **Change:** `export interface AdminMe { email; user_name; admin_role: AdminRole | null; role_label: string; permissions: AdminPermission[] }` and
  `adminMe: () => axios.get<AdminMe>(`${ADMIN}/me`)…`.
- **Verify:** `TEST` — a mocked `/me` resolves to the typed object.
- **Done when:** `npx tsc -b --noEmit` is clean.

**A3. The context and hook.**
- **Files:** new `src/components/perms-context.ts`
- **Change:** `PermsContext` with default `{me: null, permissions: [], can: () => false}`, and `usePerms()`. No JSX in this file.
- **Verify:** `npm run lint` (proves the react-refresh rule is satisfied).
- **Done when:** lint clean.

**A4. The provider.**
- **Files:** new `src/components/PermissionsProvider.tsx`, new `src/components/PermissionsProvider.test.tsx`
- **Change:** fetch `/me` once on mount, memoise `{me, permissions, can}`, render
  children immediately (a failed `/me` leaves permissions empty — gated buttons
  stay hidden, ungated pages still work).
- **Verify:** tests — children render before `/me` resolves; `can` flips to true
  after it; a rejected `/me` leaves `can` false and throws nothing.
- **Done when:** red then green.

**A5. Mount it.**
- **Files:** `src/App.tsx`, `src/App.test.tsx`
- **Change:** wrap the `BrowserRouter` branch in `<PermissionsProvider>`. The
  `Login` branch is untouched — there is no session to ask about.
- **Verify:** `TEST`, `BUILD`.
- **Done when:** the existing App tests still pass.

**A6. Nav gating.**
- **Files:** `src/nav.tsx`, `src/components/Sidebar.tsx`, new `src/nav.test.tsx`
- **Change:** `NavItem` gains `area?: NavArea` (default `panel`); Sidebar filters
  with the role from `usePerms()`, and a group with nothing left in it prints no
  heading. Existing entries: Support → `casework`; Safety and Photo review →
  `moderation`; the rest stay `panel`.
- **Verify:** tests — a Moderator sees Support/Safety/Photo review and no
  Overview group; a Super Admin sees everything; before `/me` lands nothing
  disappears that a Super Admin would see (the common case must not flicker).
- **Done when:** red then green, lint clean.

**A7. The admin-role picker.**
- **Files:** `src/api.ts`, `src/pages/Users.tsx`, `src/pages/Users.test.tsx`
- **Change:** `AdminUser` gains `admin_role: string | null`; `setAdminRole(id, role)`;
  a `<select>` on Admin rows, rendered only when `can('roles.manage')`, with the
  server's four roles and "Super Admin" shown for a null. Its 400/409 details
  ("You can't change your own role", "Cannot remove the last Super Admin") go
  straight to the toast — the server owns those rules.
- **Verify:** tests — the picker is absent without the permission; choosing
  Moderator PUTs `{admin_role:'moderator'}`; a 409 toasts the server's words and
  leaves the row as it was.
- **Done when:** red then green.

### B. The two shared pieces the case view needs

**B1. `AuthedImage`.**
- **Files:** new `src/components/AuthedImage.tsx`, new `src/components/AuthedImage.test.tsx`
- **Change:** props `{ref, alt, blurred?, onClick?}`; `api.supportFileBlob(ref)`
  → `URL.createObjectURL` → revoke in the effect's cleanup; a spinner while it
  loads, alt text on failure. `blurred` applies a CSS filter and an overlay
  "Click to view" rather than skipping the fetch.
- **Verify:** tests — it fetches once per ref, revokes on unmount, and shows the
  fallback on a rejected fetch.
- **Done when:** red then green.

**B2. `Lightbox`.**
- **Files:** new `src/components/Lightbox.tsx`, new `src/components/Lightbox.test.tsx`
- **Change:** a portal overlay like `Modal.tsx` (reuse its focus trap and Escape
  handling rather than writing new ones), holding either a plain `<img>` (the
  reported photo, which is public) or an `AuthedImage` (evidence).
- **Verify:** tests — Escape and backdrop close it, focus returns to the opener.
- **Done when:** red then green.

### C. The case API surface

**C1. Types.**
- **Files:** `src/api.ts`
- **Change:** `CASE_STATUSES`, `CASE_SOLVED`, `CASE_PRIORITIES` consts and
  `CaseStatus` / `CasePriority` / `CaseParty` types; `CaseRow`, `CaseListResponse`,
  `CaseDetail` and its parts (`CasePhoto`, `CaseParty` panels, `CaseFileMeta`,
  `CaseConversation`, `CaseMessage`, `CaseNote`, `CaseEventRow`, `CaseBrief`),
  `CaseQuery`. Field for field against `_admin_case_view`, including
  `case.sensitive` (which drives B1's blur) and `photo.state`
  (visible/held/hidden).
- **Verify:** `npx tsc -b --noEmit`.
- **Done when:** clean.

**C2. Methods.**
- **Files:** `src/api.ts`, `src/api.test.ts`
- **Change:** `cases`, `caseDetail`, `caseAttention`, `updateCase`, `addCaseNote`,
  `caseFileAction` → name it `casePhotoAction`, `caseAccountAction`,
  `markCaseDuplicate`, `sendCaseMessage`, `uploadSupportFile` (FormData),
  `supportFileBlob` (`responseType: 'blob'`).
- **Verify:** tests for the two unusual ones — `uploadSupportFile` posts
  multipart, `supportFileBlob` asks for a blob.
- **Done when:** red then green.

**C3. Categories and senders.**
- **Files:** `src/api.ts`
- **Change:** `ReportCategory` / `SupportIdentity` types and the six
  list/add/patch methods.
- **Verify:** `npx tsc -b --noEmit`.
- **Done when:** clean.

**C4. The missing action kind** (PR 1's review left this for PR 2).
- **Files:** `src/api.ts:252-253`, `src/pages/Safety.tsx:55-70`, `src/pages/Safety.test.tsx`
- **Change:** add `photos_restricted` to `ActionKind` and `ACTION_KINDS`, and to
  `KIND_LABEL` ("Photo uploads restricted") and `KIND_EFFECT`. The server has had
  five kinds since PR 1; the panel has four, so an action issued from a case
  renders an undefined label today.
- **Verify:** test — a `photos_restricted` action renders its label, and the
  Safety action form offers it.
- **Done when:** red then green.

### D. Moderation Centre

**D1. The route and an empty page.**
- **Files:** new `src/pages/Moderation.tsx`, `src/App.tsx`, `src/nav.tsx`
- **Change:** `/moderation` and `/moderation/:id`; nav entry "Moderation Centre"
  (`ShieldAlert`-adjacent icon, Content group, `area: 'casework'`, `prefix: true`).
- **Verify:** `BUILD`.
- **Done when:** the page renders its header behind the nav.

**D2. `titleFor` by prefix.**
- **Files:** `src/nav.tsx`, `src/nav.test.tsx`
- **Change:** exact match first, then the longest `prefix: true` entry whose path
  is a `/`-bounded prefix. Unknown still answers "Not found".
- **Verify:** tests — `/moderation/42` titles as the Centre, `/moderationx` does
  not, `/nope` is "Not found".
- **Done when:** red then green.

**D3. The case list.**
- **Files:** `src/pages/Moderation.tsx`, new `src/pages/Moderation.test.tsx`
- **Change:** status segment with whole-table counts, quick filters (High
  priority, Unassigned, Mine), category/assignee/date, search, `Pagination` with
  `lib/pager`'s `clampPage`, and Safety's sequence guard (`loadSeq`) so a late
  answer never overwrites a newer one.
- **Verify:** tests — filters go into the query; a stale response is dropped;
  emptying the match clamps to page 1.
- **Done when:** red then green.

**D4. Detail: overview.**
- **Files:** `src/pages/Moderation.tsx`, `src/pages/Moderation.test.tsx`
- **Change:** the reported photo (plain `<img>` + Lightbox), place, reporter panel
  (id, name, status, made/upheld), owner panel (id, name, status, photos, past
  cases, live actions), description, evidence grid of `AuthedImage` blurred when
  `case.sensitive`, duplicates and related.
- **Verify:** tests — a sensitive case blurs evidence until clicked; no address
  appears anywhere in the rendered output (the server sends none; this pins it).
- **Done when:** red then green.

**D5. Detail: conversations.**
- **Files:** `src/pages/Moderation.tsx`, `src/pages/Moderation.test.tsx`
- **Change:** Reporter / Owner tabs; a transcript with sender name and
  attachments; a composer with the sender-name picker (default from
  `support-identities`), image attach through `uploadSupportFile`, and send
  disabled while posting. The owner tab says their conversation starts with the
  first message.
- **Verify:** tests — sending posts `{party, identity, text, file_tokens}`; an
  empty composer cannot send.
- **Done when:** red then green.

**D6. Detail: notes and timeline.**
- **Files:** `src/pages/Moderation.tsx`, `src/pages/Moderation.test.tsx`
- **Change:** notes list + add (gated on `case.message`); the timeline from
  `events[]`, each row rendered from `event`/`from`/`to`/`note`/`detail`.
- **Verify:** tests — a note posts and appears; the timeline renders each event
  kind the server can emit.
- **Done when:** red then green.

**D7. Case fields.**
- **Files:** `src/pages/Moderation.tsx`, `src/pages/Moderation.test.tsx`
- **Change:** status, priority and assignee controls with an optional note, an
  Escalate button, and "mark duplicate of" taking a ref. Hidden without
  `case.manage`.
- **Verify:** tests — Escalate sends `{escalate:true}` **alone** (the server 400s
  if a status rides along); clearing the assignee sends an explicit null.
- **Done when:** red then green.

**D8. Photo actions.**
- **Files:** `src/pages/Moderation.tsx`, `src/pages/Moderation.test.tsx`
- **Change:** Keep / Hide / Restore / Remove, each with an optional internal note
  and an optional message to the owner. Remove goes through `ConfirmDialog` and
  needs `photo.remove`; Restore only shows on a `hidden` photo (the server 409s
  otherwise).
- **Verify:** tests — Remove confirms first; Restore is absent on a visible
  photo; a Support Agent sees none of these.
- **Done when:** red then green.

**D9. Account actions.**
- **Files:** `src/pages/Moderation.tsx`, `src/pages/Moderation.test.tsx`
- **Change:** the four kinds with days and a **required** message (it is the
  reason the person is shown), gated on `account.restrict`, suspension also on
  `account.suspend`, all behind `ConfirmDialog`.
- **Verify:** tests — the message is required; Suspend is hidden for a Moderator.
- **Done when:** red then green.

**D10. Polling.**
- **Files:** `src/pages/Moderation.tsx`, `src/pages/Moderation.test.tsx`
- **Change:** `pollWhileVisible` — the open case every 10 s, the list every 30 s —
  and it must not stamp over what the admin is typing in the composer.
- **Verify:** tests with fake timers — a tick refreshes; a hidden tab does not;
  composer text survives a tick.
- **Done when:** red then green.

### E. Support inbox

**E1. Query and row types.**
- **Files:** `src/api.ts`, `src/api.test.ts`
- **Change:** `SupportQuery` gains `kind`, `case_ref`, `q`;
  `SupportThreadSummary` gains `kind`, `conversation_id`, `party`, `case_id`,
  `case_ref`, `category_label`; new `conversationDetail`, `updateConversation`,
  `sendConversationMessage`, `addConversationNote`, `addGeneralNote`.
- **Verify:** `npx tsc -b --noEmit`, `TEST`.
- **Done when:** clean.

**E2. List case conversations.**
- **Files:** `src/pages/Support.tsx`, `src/pages/Support.test.tsx`
- **Change:** ask for `kind=all`; a kind filter; case ref and category chips on a
  case row; and `openThread` keyed by `conversation_id ?? email` so a traveller
  with a general thread and two cases is three distinct rows that open the right
  thing.
- **Verify:** tests — a case row opens `/support/conversations/{id}`, a general
  row still opens by address; the guard does not confuse two rows for one person.
- **Done when:** red then green.

**E3. Composer and notes.**
- **Files:** `src/pages/Support.tsx`, `src/pages/Support.test.tsx`
- **Change:** sender-name picker and image attach on both thread kinds; a private
  Notes tab (`addConversationNote` on a case, `addGeneralNote` on a general
  thread, which is keyed by account id on the server).
- **Verify:** tests — the right note route per kind; attachments post tokens.
- **Done when:** red then green.

**E4. The case side panel.**
- **Files:** `src/pages/Support.tsx`, `src/pages/Support.test.tsx`
- **Change:** on a case conversation, show status / priority / assignee and a
  link to `/moderation/{case_id}`; conversation status (Resolve / Reopen / assign)
  through `updateConversation`, which is separate from the case's own status.
- **Verify:** tests — the link points at the case; resolving PATCHes the
  conversation, not the case.
- **Done when:** red then green.

### F. The rest of the panel catches up

**F1. Photo review points at the Centre.**
- **Files:** `src/pages/PhotoReview.tsx`, `src/pages/PhotoReview.test.tsx`,
  delete `src/components/PhotoReportsPanel.tsx` + its test
- **Change:** drop the Reports tab and the segment control; a line under the
  header links to the Moderation Centre. Confirm nothing else imports the panel
  before deleting it.
- **Verify:** `grep -r PhotoReportsPanel src/` returns nothing; `TEST`, `BUILD`.
- **Done when:** red then green, and the file is gone.

**F2. The phantom card classes.**
- **Files:** `src/pages/PhotoReview.tsx`
- **Change:** `card` → `panel`, `card-header` → `panel-head`, and wrap the body in
  `panel-body` to match every other page. Two renames, no restyling.
- **Verify:** `BUILD`; look at the page in the browser pane (phase 4 stage B).
- **Done when:** the queue renders inside a real panel.

**F3. The bell counts cases.**
- **Files:** `src/components/Topbar.tsx`, new `src/components/Topbar.test.tsx`
- **Change:** fetch `caseAttention()` beside the deletion requests when the admin
  has `case.view`; the dot adds `new + urgent`; its dropdown entries navigate to
  `/moderation?status=New` and `?priority=Urgent`. A failed fetch counts zero and
  says nothing (never a number the server did not give).
- **Verify:** tests — the dot sums both sources; without `case.view` no case
  fetch is made; a rejected fetch leaves the deletion count intact.
- **Done when:** red then green.

**F4. Moderation setup.**
- **Files:** new `src/pages/ModerationSettings.tsx`, new
  `src/pages/ModerationSettings.test.tsx`, `src/App.tsx`, `src/nav.tsx`,
  `src/pages/Settings.tsx`
- **Change:** two list editors — report categories (label, hides photo, default
  priority, enabled, order) and sender names (display name, enabled, default,
  order) — plus a link to the page from Settings. Gated on `settings.moderation`;
  the six seeded category keys are never renamed, only their labels.
- **Verify:** tests — adding a category POSTs the label; toggling `enabled`
  PATCHes only that field; without the permission the page shows a refusal
  rather than empty controls.
- **Done when:** red then green.

### G. Finish

**G1. Verify, review, record.**
- **Change:** re-run the whole phase-2 baseline; update `CODEBASE_MAP.md`'s admin
  section with the new files and the route table; run `/code-review high`
  (roles, uploads and moderation are all touched) and write the outcome to
  `review.md` beside this file as the PR 2 section.
- **Done when:** lint clean, every test green against the recorded baseline,
  `BUILD` succeeds, and the review has zero critical findings.

## Then

1. PR 2 opened on your word (the panel rebuilds itself from `main` via
   Cloudflare, so merging it is the deploy).
2. PR 3's task list (the app), with the apple-design skill first.

## Deliberately not in PR 2

- **No websocket.** The CSP blocks one; the page polls, so admin-side live is
  10–30 s. Unchanged from the design.
- **No live Nearby/Connect work**, no changes to the app, and no server changes.
  If a server gap turns up mid-build it comes back through phase 3 rather than
  being patched here.
- **Admin audit E1/E2** (a single admin tier, the 22 unaudited admin GETs) stay
  open. E1 is partly answered by roles landing, but closing it is its own change.
