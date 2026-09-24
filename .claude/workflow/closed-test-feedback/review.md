# Closed-test feedback: review

`/code-review high` over `main..feat/closed-test-feedback` (the 12 build commits), 2026-09-24. The fixes landed in `8f5cfe1`.

## Findings

| # | Severity | Where | Finding | Outcome |
|---|---|---|---|---|
| 1 | **Major** | `admin_dashboard/src/pages/Feedback.tsx` BlurInput | Emptying fixed-in or a note sent `null`. PATCH reads `null` as "leave it", so a wrong build number could never be removed and stayed in that build's release notes. | **Fixed.** The page sends `""`, which the server stores as NULL. Backend test `test_an_empty_string_clears_fixed_in_and_the_note`. |
| 2 | **Major** | `backend/main.py` `purge_personal_data` | Anonymising feedback cleared `user_email` but kept any address or phone number the tester typed into the text ("email me when it's fixed"). | **Fixed.** New `redact_contact_details`: emails via `redact_telemetry_text`, and 9+ digit runs become `{phone}`, so dates and build numbers survive. Test `test_purge_strips_contact_details_typed_into_feedback` was red first. |
| 3 | Minor | `feedback_service.dart` | A 429 was reported as "Check your connection", which invites retries into the same refusal. | **Fixed.** `FeedbackOutcome { sent, tooMany, failed }`; a 429 now says to try again in a few minutes. Widget test added. |
| 4 | Minor | `main.py` limiters | The per-IP limiter was copy-pasted from telemetry. | **Fixed.** Both now call `_ip_rate_limited(store, ip, limit, window_s)`, and the telemetry 429 test still passes. |
| 5 | Nit | `main.py` admin list | `versions` was computed but unused by the page. | **Fixed.** Removed from the endpoint and from `api.ts`. |
| 6 | — | `telemetry_service.dart:44` | "The version relies on a dart-define that defaults to 1.0.0." | **No change needed.** `scripts/build-release.sh:60` already passes `GOYO_APP_VERSION` from the pubspec. Release builds go through that script. |
| 7 | — | `feedback_popover.dart` | "Android Back discards a draft." | **No change needed.** While the keyboard is up, the IME takes the first Back, so hiding the keyboard never reaches the route. A second, deliberate Back closes the popover, which is standard. A scrim tap with a draft only hides the keyboard (tested). |

**Critical: none.**

## Found during the build (not by the review)

- **Guests could not reach any entry point** (found in Task 9). Signed out, the Profile tab *is* `LoginPage` and Help sits behind Profile. `LoginPage` gained a tertiary "Send feedback", and a test pumps it signed out.
- **The scrim discarded a typed draft** (Task 8 report). While a draft exists, a scrim tap now only hides the keyboard. Test added.
- **Active installs pulled every telemetry row** (Task 5 stage B). The distinct (day, install) pairs now come from SQL.
- **Account deletion never removed the support chat** (pre-existing, found in design). `purge_personal_data` now deletes `support_messages`.

## Owner actions outside the code

- **Play Console → App content → Data safety:** declare "App activity → Other user-generated content": collected, optional, not shared, and deletable, which the purge now covers.
- **Deploy:** the backend must be live before +39 reaches testers. Otherwise the feedback form gets a 404 and says "Couldn't send that".
