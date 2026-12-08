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
