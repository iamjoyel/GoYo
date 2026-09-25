# Phone notifications (FCM push) — review record

## Per-task reviews (phase 4)
Every task went through review A (a fresh reviewer who saw only the diff and the spec) and then review B (the coordinator). Findings fixed inside their task:
- **L1:** wrong in-app path, corrected to Profile › Account settings › Notifications.
- **B1:**
  - Digits-only `match_id`: a text id leaked into data and the tag.
  - A bare 404 NOT_FOUND no longer prunes tokens.
- **B2:**
  - Moved the section out of the feedback block and fixed the unregister docstring.
  - Added a cap of 10 phones per account.
- **F1:** gaps in the `openTab` tests.
- **F3:**
  - A sign-in in the same process now re-registers.
  - Back-to-back deletes are chained.
  - Added an `onError` on the tap listener.
  - iOS target raised to 15.0.
- **F4:**
  - Corrected comments.
  - A push tap now pops the routes stacked on top.
- **F5:** two inaccurate comments (the FCM channel fallback, and who draws the notification).
- **F6:** switched to `SoftNotice.warning`, the Login & security precedent, and added a test for switching Device off.
- **B4:** the retention test now uses the `_now_str` timestamp format.
- **Found during F4:** the app never calls `/api/auth/logout`. Sign-out now unregisters the phone itself, and account deletion also calls `PushService.signOut`. The wider session gap went to a separate task.

## Branch review (phase 6, /code-review high)
| Severity | Finding | Outcome |
|---|---|---|
| Major | Sign-out missed a row from an earlier launch when this launch's register failed | Fixed: it falls back to the current session and token |
| Minor | The push pool had no shutdown hook, so a restart could stall | Fixed: the shutdown handler cancels queued sends |
| Minor | `func.lower(email)` join scans the users table on every push | Deferred: fine at tester scale; index before growth |
| Minor | The 30 s token-version cache lets a revoked session re-register | Deferred: unreachable today (OAuth only, no logout call) |
| Minor | No widget test for the shell's `_onOpenTab` | Deferred: covered by the device verification |
| Nit | test_push teardown breaks later modules without `GOYO_DATABASE_URL` | Deferred: CI sets it |

Critical findings: none.
