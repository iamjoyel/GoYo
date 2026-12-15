# Case support, PR 1 (server): code review

`/code-review high` over `main...feat/case-support` on 2026-12-06, after
step 8 (commit 91976c0). The whole diff was read: about 3,900 lines of
main.py plus admin_roles.py, key_service.py, push_service.py, retention.py,
the Caddyfile and the tests. Earlier in the session a separate verification
pass found that a Moderator could lift a suspension; that was fixed in 1eb6842
before this review.

## Critical

None.

## Major: all fixed in this commit, tests first

| # | Where | Failure | Fix |
|---|---|---|---|
| 1 | `admin_support_threads` | Once this server is deployed, the panel that is live now lists every case conversation as another row under the traveller's address. It keys rows by address and opens them through `/api/admin/support/{email}`, which now reads the general thread only. So a reporter with only a case conversation gets "No such conversation", and a traveller with both kinds shows two rows that open the same thread. | `kind` now defaults to `general`, which is the old list exactly. `kind=all` or `kind=case` asks for case conversations (the PR 2 panel will send it), and `case_ref` implies `all`. `waiting` and `counts` follow `kind`. Test: `test_by_default_the_inbox_lists_general_threads_as_before`. |
| 2 | `_close_photo_reports` | A report from before cases has no `owner_id`, and finds its owner only through `photo_id`. Removing or replacing the photo set `photo_id` to NULL, so the case forgot whose photo it was. A Moderation Centre "remove" with a message to the owner then posted into the owner's **general** thread, and every later owner message or account action on that case returned 409. | The unlink records `owner_id = COALESCE(owner_id, the photo's user_id)` in the same UPDATE. The owner's own purge passes `keep_owner=False`, because it has just forgotten them on purpose. Test: `test_a_case_from_before_cases_keeps_its_owner_when_the_photo_goes`. |
| 3 | `_post_support_message` | A traveller's message never reopened their general thread. If an admin had resolved the thread at any time before, images sent with a new question were deleted 7 days later, even if nobody had answered. | When a traveller writes into the general thread, a Resolved thread goes back to Open and `resolved_at` is cleared. Test: `test_writing_again_reopens_a_resolved_general_thread`. |

## Minor: fixed

| # | Where | Failure | Fix |
|---|---|---|---|
| 4 | `admin_case_photo` | "restore" approved any photo, including one the safety check was holding (skipping Photo review). It also left the open reports counted, so one new report held the photo again. | Restore now works only on a `hidden` photo (otherwise 409). "keep" is still the way to approve a held photo, and it closes the reports. Test: `test_restore_only_undoes_a_hide`. |
| 5 | `_super_admin_count` | The last-Super-Admin check counted first and wrote afterwards, with no lock. Two Super Admins demoting each other at the same moment could leave nobody able to manage roles. | The rows are counted under `FOR UPDATE`, in Python, because Postgres refuses `FOR UPDATE` next to an aggregate. Not testable on SQLite; the existing last-Super-Admin tests still pass. |
| 6 | `_PHOTOS_RESTRICTED_COPY` | The message told the person to open "Account → Safety", and no app build has that screen. | It now points to GoYo Chat Support under Get help. Test: `test_the_photos_restricted_copy_names_no_missing_screen`. |
| 7 | `_delete_case_children` | When a reporter's account was purged, the photo owner's bell row for the case stayed, and its ref pointed at a conversation that no longer existed. | The bell rows for the deleted conversations are deleted along with them. Asserted in `test_purging_the_reporter_takes_their_cases_with_everything_in_them`. |

## Left as they are (with reasons)

- **Pre-existing:** the legacy Help routes (`GET /api/app/support/messages/{email}`, `POST /api/app/support/messages`) still return raw message ids. Builds 1.0.5 and earlier read them; drop them once those builds are gone.
- **By design:** when a reporter's account is purged, the case goes with it (as before cases), including the owner's conversation about it. Any action taken in the case stays in force without the link, and the owner can still appeal it from the existing appeal route.
- **By design:** a reporter can write into a solved case. Its status does not change, and a file sent then still gets its own week before deletion.
- **For PR 2:** the panel's `ACTION_KINDS` and Safety.tsx labels do not include `photos_restricted` yet.
- **For PR 3:** the older `_RESTRICTED_COPY` (Connect restriction) also names "Account → Safety"; it is pre-existing, and its fix belongs with the app screens.

## Results

- New tests failed first (6 failed), then passed.
- The case, support, role and photo-review files: 276 passed.
- Full CI suite: see the commit message for the final count.

# Deploy notes (PR 1, server)

The server can be deployed before the new panel and before any new app
build: the default Support list is unchanged, and older apps keep working
(one-tap report, the Help thread with `[Report GY-…]` lines, generic notices).

1. **Merge, let CI publish `:latest`, then on the VM pull and restart** as in
   the runbook in `DEPLOY.md`. Note the current image digest first, so you
   can roll back to it.
2. **Caddy** (the Caddyfile now allows 12 MB bodies on the two upload routes
   only):
   ```
   docker compose exec caddy caddy validate --config /etc/caddy/Caddyfile
   docker compose restart caddy
   ```
3. **Schema:** there is no Alembic. The six new tables are created by
   `create_all` at startup; the new columns (`users`, `photo_reports`,
   `support_messages`, then `moderation_actions` after the second
   `create_all`) and the indexes, including the partial unique
   `ux_photo_reports_case_ref`, are added under the schema lock. Nothing is
   backfilled or rewritten.
4. **Seeds:** the six report categories and the two sender names are inserted
   at startup when missing, and never overwritten.
5. **Roles:** every existing admin has `admin_role` NULL, which means Super
   Admin, so nobody loses access. Admins promoted from now on start as
   Read-only.
6. **Check after the deploy:**
   - `SELECT key, enabled, hides_photo FROM report_categories;` should return six rows, four with `hides_photo` true.
   - `SELECT count(*) FROM support_identities;` should return 2.
   - `GET /api/admin/me` in the panel should answer with `super_admin`.
   - Report a photo from a test account: the response carries a `case_ref`, and the admin Photo review › Reports tab still shows it.
7. **Rollback:** go back to the previous image. The new tables and columns are
   additive, and the old code ignores them. Case refs and conversations made
   in the meantime stay in the database, unread.

---

# Case support, PR 2 (admin panel) — code review

`/code-review high` over `git diff main...HEAD` on `feat/case-support-panel`,
run at `78fa032` (27 commits). Level `high` because the change is
multi-component and security-touching: panel roles, moderation actions,
evidence uploads.

Seven findings, **no Critical**. All seven are fixed on the branch; each fix
carries a test that was confirmed to fail without it.

| # | Severity | Where | What |
|---|---|---|---|
| 1 | **Important** | `Topbar.tsx:69` | The bell counted a New+Urgent case twice |
| 2 | **Important** | `api.ts`, `lib/photoReview.ts` | Deleting the reports panel orphaned ~60 lines |
| 3 | Nit | `Moderation.tsx:605` | `openCount` indexed `counts` unguarded; its neighbour guards |
| 4 | Nit | `Moderation.tsx:741` | The pager used a mirrored page size, the clamp the server's |
| 5 | Nit | `Support.tsx:194` | Broadcast composer flashed for every role before `/me` landed |
| 6 | Nit | `ModerationSettings.tsx:83` | One shared `busy` key unlocked a row still in flight |
| 7 | Nit | `AuthedImage.tsx:184` | A failed evidence tile was terminal, with no retry |

---

## 1 — Important · the bell counted one case twice

`attention = pending.length + cases.new + cases.urgent` added two figures that
**overlap**. `admin_cases_attention` counts `new` as `status == "New"` and
`urgent` as `priority == "Urgent" AND status NOT IN CASE_SOLVED`; "New" is not a
solved status, so a case that is both is in both.

Not a corner case, and reachable from this very PR: a report reason's
`default_priority` is set on the Moderation setup screen added here, and at
Urgent **every** report filed under it opens New and Urgent together. One such
case with an empty deletion queue showed a bell of "2", a header reading
"2 items wanting attention", and the same case itemised under both rows.
`Topbar.test.tsx` fixed `{new: 3, urgent: 1}` and asserted 4, so neither the
tests nor the types noticed.

**Fixed** — and this is the one fix that reaches the backend, which PR 2 was
otherwise scoped to leave alone. The panel cannot de-duplicate two counts it is
handed, so the route now also returns `total`: the two counted once, by an
`or_` over the same two clauses. `new` and `urgent` are unchanged, because each
is the honest size of the queue its link opens and the same case legitimately
appears under both reasons; only the **dot** takes `total`. `total` is typed
optional and the panel falls back to the sum, so a panel deployed ahead of the
backend is no worse than it was — and the sum overstates rather than
understates, which is the right way round for a bell.

- `backend/main.py` — `admin_cases_attention`, +`total`
- `backend/test_cases.py` — `test_the_bell_counts_a_new_urgent_case_once`, and
  the escalate test now asserts `total` does not budge when a case moves from
  one figure to the other
- `admin_dashboard/src/components/Topbar.tsx`, `api.ts`, `Topbar.test.tsx`
  (`counts a case that is both new and urgent once`,
  `falls back to the sum when the server sends no total`)

**A test-isolation bug found while writing that test.** The new backend test
sets the seeded `spam` category to Urgent, and `report_categories` is seeded
once and shared by every test in the file — `seed_case_defaults` never updates
a row already there. Left that way it made every later test that opens a spam
case get an Urgent one. It passed on a fresh database and failed on a reused
one, which is how it surfaced. The test now restores the value in a `finally`,
and `test_cases.py` was re-run twice against the same database to confirm it.

## 2 — Important · dead code the deletion left behind

`PhotoReportsPanel.tsx` was the only caller of `api.getPhotoReports`,
`api.settlePhotoReport` and `api.replyToPhotoReport`, of the `PhotoReport` and
`PhotoReportList` interfaces, and — through those — of `REPLY_MAX`,
`reporterFor` and `outcomeFor` in `lib/photoReview.ts`. Deleting the component
left all of it with no caller anywhere in `src/`.

No runtime failure, but the repo has a standing no-orphans rule and two
whole-repo audits on record that both reported zero orphan files; this would
have been the next one's finding. **Fixed:** all of it removed, with a comment
where the three API calls were saying why there is nothing to add back — a
report *is* a case now, and the server's `/api/admin/photo-reports` routes stay
only for app builds from before cases.

## 3 — Nit · `openCount` could render "Open (NaN)"

`openCount` did `n + counts[s]` over the panel's own `CASE_STATUSES` while the
button rendered from the same object read `counts?.[s] ?? 0`. Two levels of
care for one piece of data. The server does send every key, but the two status
tuples are mirrors and a mirror drifts; a missing key makes `n + undefined`
NaN, printed beside six good figures. This is bug shape #9 in the project's own
recurring list. **Fixed** with `?? 0`, and pinned by a test that deletes a key
from the response through a cast — the cast being the point, since the type
says the key is always there and the wire does not have to agree.

## 4 — Nit · two sources for one page size

`Pagination` took the mirrored `CASE_PAGE_SIZE` constant while `load`'s
`clampPage` took `res.page_size`. If the server's figure changed without the
mirror following, the clamp would be right and the "Showing 1–25 of …" label
and the Next button wrong, on the same panel. **Fixed:** the pager reads
`list.page_size`, and `CASE_PAGE_SIZE` is gone — the response already carries
the authoritative value, so there is no mirror left to drift.

## 5 — Nit · the broadcast composer appeared and was withdrawn

The gate was `effectiveRole(role) === 'super_admin'`, and `role` is null until
`/me` answers — `effectiveRole(null)` is `'super_admin'` by design, because
every admin from before roles is a grandfathered one. So the gate was **open**
on the first paint for every role: a Moderator watched a composer that
broadcasts to every traveller appear and then vanish. That is the
shown-then-withdrawn pattern `perms-context.ts` explicitly rejects for action
controls; it chose shown-first for *navigation* alone, where hiding the whole
sidebar for a moment would be worse. **Fixed** with `role !== null &&`, and the
stale comment in the test harness corrected with it.

## 6 — Nit · one row's answer unlocked another row's write

`busy` held a single key, and each row's controls were disabled only on
`busy === row.key` — so a second row stayed clickable while the first was in
flight, and the first answer's `finally` then cleared the lock belonging to the
second. A further click there sent a value read off the row as it was *before*
its answer, and whichever landed last won, so a checkbox could settle on the
opposite of what was clicked last. **Fixed:** `busy` is a set of keys in both
panels, so each row locks on its own write and its neighbours stay usable.

## 7 — Nit · a failed evidence tile was a dead square

`pending.current` cached the rejected promise, the effect's deps had not
changed, and the failed branch rendered no control — so one dropped request
left "Could not load this picture." until the whole case view remounted, which
also discards both message drafts and every note box on the page. **Fixed:** a
failure clears its own cached promise and the tile becomes the offer again,
reading "… Tap to try again." A 403 and a 410 stay final, because another admin
might open that file but this one never will and swept bytes are gone for good
— a retry there would be a control that lies.

---

## Verification

| Check | Baseline (phase 2, `744fc2b`) | Now |
|---|---|---|
| `npm run lint` | clean | **clean** |
| `npm run test:run` | 22 files / 238 tests | **29 files / 474 tests** |
| `tsc --noEmit` | — | **clean** |
| `VITE_API_ORIGIN=… npm run build` | built in 772 ms | **built in 692 ms** |

The "chunks larger than 500 kB" warning is pre-existing and recorded in the
baseline; it is not a failure.

**Backend**, because finding 1 reaches it. `python -m py_compile main.py` is
clean, and the exact CI file list (`ci-backend.yml`) ran
**2,921 passed, 53 skipped, 6 failed in 4:43**. All six failures are
pre-existing local-environment ones with named causes, in files this branch
does not touch:

- `test_r2_client.py` ×2 — the installed botocore predates
  `request_checksum_calculation` (`TypeError: Got unexpected keyword
  argument`). The known local trap.
- `test_image_safety.py::test_real_travel_photos_pass_the_clip_check` ×4 — the
  test sets `GOYO_PHOTO_CLIP=1` and expects a real verdict; CLIP is not
  installed locally, so `check` returns "unchecked" rather than "safe".

The case-and-admin suites alone — `test_cases`, `test_support_conversations`,
`test_case_files`, `test_admin_roles`, `test_admin_role_routes`,
`test_admin_support`, `test_photo_review`, `test_moderation_actions` —
**326 passed**.

### Mutation testing

Every fix was checked by breaking it and confirming the test fails:

| Mutation | Test that caught it |
|---|---|
| `total` returns `… + 1` | `test_the_bell_counts_a_new_urgent_case_once`, escalate test |
| bell back to `new + urgent` | `counts a case that is both new and urgent once` |
| gate back to a bare `effectiveRole` | `is not there before /me has answered` |
| `busy` back to one shared key | `keeps a row locked while its own write is still out` |
| failure keeps its rejected promise | `offers a failed tile again, and really re-asks` |
| 403/410 treated as retryable | `does not offer a retry on a 403 or a 410` |
| pager back to a mirrored 25 | `pages by the size the server reported` |
| `?? 0` dropped from `openCount` | `reads a status the server left out as nought` |

---

## Worth doing separately

**A className-vs-stylesheet check in CI.** This PR found three class names
that no stylesheet defines: `.card` and `.card-header` (two components rendered
unstyled) and `.btn-secondary` on Photo review's **Approve**, which had
therefore been rendering as a bare `.btn` — less visual weight than the ghost
Reject beside it, on the affirmative one of the two. All three were
pre-existing. The check that found them is three lines of shell: collect every
`className` literal in `src/`, collect every class selector in `index.css`, and
diff. It belongs in `ci-admin.yml`, not bolted onto this branch.

**Route-level role gating.** The sidebar hides what a role cannot open, but
`App.tsx` still registers every route, so a Moderator who types `/users` gets
the page and a 403 from its first fetch. The server is the enforcement point
and refuses correctly, so this is honesty in the UI rather than a hole — but it
is the one place where the nav's promise and the router's behaviour differ.


---

# Case support, PR 3 (Flutter app) — code review

`/code-review high` over `feat/case-support-app` at `df9d329`, 28 commits,
diff against `main`. High because uploads, privacy and moderation are all
touched. **Zero critical.** Three findings, all fixed in `49c425c`, each with
a test confirmed by reverting the fix.

| # | Severity | Where | What |
|---|---|---|---|
| 1 | Important | `support_chat_page.dart:226` | A poll already in flight when an appeal is filed reinstated **Appeal** over an appeal already filed |
| 2 | Nit | `support_service.dart:460` | A reason with a key but no label became an icon with no words, choosable |
| 3 | Nit | `case_file_cache.dart:129` | After `clear()`, a completing fetch retired an in-flight entry it no longer owned |

## 1 — Important · a poll could undo an appeal

`_poll`'s guard stops a poll **starting** beside an appeal and can do nothing
about one already in the air; `_merged` keeps a message this page holds but
takes the conversation **whole**, because the case's status and the appeal's
standing are the server's to state. So an answer that left before the appeal
was filed reinstated `can_appeal: true`.

What makes it worth fixing rather than shrugging at: the method's own doc
names this exact failure as the reason the guard exists. The reasoning was
right and the mitigation stopped one step short. It self-healed — tapping
Appeal 409s and re-reads — but a moderation screen had shown somebody a
control for something they had already done.

Fixed with a reading counter: `_load` moves it on, `_poll` captures it before
its await and drops an answer older than what is on screen. Two mutants, both
killed: removing the check, and removing the bump.

## 2 — Nit · a reason with no words

`reportCategories` dropped a row with no key — "a choice that can only fail" —
but not one with no label. The rule is the same read the other way round, and
the label case is the worse of the two: a key-less reason cannot be sent at
all, while a label-less one **can**, so the report goes in under a reason the
traveller never read. Trimmed, so spaces count as none.

## 3 — Nit · an entry retired by a call that no longer owned it

`clear()` empties `_inFlight` wholesale, so a fetch of the same ref started
afterwards owns that entry; the older call's `finally` removed it by key and
cut a live request loose. The next mount then asked again for a file already
on its way. Guarded by the same `session == _session` test the store above it
already makes.

## Checked and clean

The four things the review was pointed at came back clean on direct reading,
and they are worth naming because they are the ones that would matter:

- **No message text or evidence is logged** anywhere in the new code — no
  `debugPrint`, no `print`.
- **Evidence does not outlive an account.** `CaseFileCache` is memory-only
  (the server sends `private, no-store`), registered in
  `AccountCaches.clearBeforeWipe`, and carries a session counter so a fetch
  crossing a sign-out cannot store into the next account's cache.
- **The bell never carries message text.** The row renders the server's own
  generic title and body; the payload has no text to reach for, by design.
- **An intent cannot route one account to another's conversation.** Signing
  out consumes the support intent beside the chat ones — which was a live bug
  found during the build, not a guard that already existed.

## Results

| Check | Phase-2 baseline | After the fixes |
|---|---|---|
| `flutter analyze --no-fatal-infos` | No issues found | **No issues found** |
| `flutter test` | 2,078 tests, 179 files | **2,370 tests, 190 files** |
| Debug APK (OnePlus AC2001) | — | **Built**; all three `goyo_mark.png` densities bundled at their on-disk sizes |

The device was not driven: the OnePlus carries the Play-signed production
build, and installing a debug APK over it needs an uninstall that would take
that phone's Nearby database, keystore token and local caches with it. The
owner declined, correctly — the build and the APK's asset listing were what
that step was for.
