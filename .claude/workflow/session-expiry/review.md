# Session expiry — review

`/code-review high` on `feat/session-expiry` (diff vs `main`), 2026-10-15, plus a
self-review pass beforehand. No critical findings.

## Self-review (before /code-review), all fixed

| # | Severity | Finding | Outcome |
|---|---|---|---|
| S1 | Major | Passkey sign-in settled an ended session *before* the passkey was checked. A refused passkey cleared the marker, so a different account signing in next skipped the wipe and could see the previous account's device trips. | Fixed `c70e2f8`: settle after a 200 lookup, then restore the token a wipe takes. Pinned by `login_session_notice_test`. |
| S2 | Major | Letting go unregisters push with the dead token. That 401 could start a second `_end` while the first ran (double telemetry, double release). | Fixed `c70e2f8`, then tightened by R1. |
| S3 | Minor | Server refusal log kept raw numeric ids (`/places/4242/visit`): a line and a throttle slot per place. | Fixed `e4d2796`: `{id}`. |

## /code-review high

| # | Severity | Finding | Outcome |
|---|---|---|---|
| R1 | Major | `session_guard.dart` `_end`: the re-entry guard was set after an `await`, so two ends started in one turn (Home's Sign in + a 401) both got through. | **Fixed** `a41a130`: guard taken before the first await. Test: "two ends started together end it once". |
| R2 | Major | `offline_visit_queue.dart`: claims kept after a soft sign-out were re-sent with no token every 60 s for as long as the phone stayed a guest. | **Fixed** `a41a130`: no sync while nobody is signed in. Test: "nobody signed in, nothing is sent". |
| R3 | Minor | A launch renewal and a concurrent 401 check could both call `/api/auth/refresh` (the limiter allows 15/min per IP). | **Fixed** `a41a130`: the renewal counts as the minute's server check. |
| R4 | Minor | `endNow` set the sign-in-tab request before `_end`, which may bail, so the request leaked to a later sign-in. | **Fixed** `a41a130`: set only by the end that happens. |
| R5 | Minor | Home treats 403 as "Please sign in again", and Sign in soft-signs-out a session that may be valid. | **Deferred.** `/api/app/home` never returns 403, and the guard (which decides) acts on 401 only. Revisit if a 403 appears on that route. |
| R6 | Minor | Home's failure copy re-words `LoadOutcome.message`. | **Deferred, deliberate.** `LoadOutcome`'s offline sentence ("You're offline — connect and try again.") repeats the card's title word for word; the card needs a title and a body. Both still say nothing about content. |
| R7 | Minor | Server refusal logger read the token version (maybe a query) before cheaper checks. | **Fixed** `7ffd1d5`. |
| R8 | Nit | `CertificatePinException` was named `other`. | **Fixed** `a41a130`: `pin`. |

Tests after fixes: session_guard 39 · offline_visit_queue 8 · load_state 13 ·
backend `test_session_refresh.py` 8. Full suites are re-run in phase 7.
