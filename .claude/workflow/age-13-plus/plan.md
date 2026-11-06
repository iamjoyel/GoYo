# GoYo for ages 13+ — plan

The design is in `design.md`, approved in plan mode on 2026-11-06. The tasks are small,
so they were built directly with TDD instead of through a subagent per task. Phase 6
(code review) still runs, because this touches auth and Connect.

## Baseline (worktree at `f833a66`)
- flutter_app: `flutter analyze` clean; `flutter test` 1,293 passed. This is the same
  commit as the 1.0.1+47 release build, run the same day.
- backend: see `review.md` once the run finishes.
- website: see `review.md`.

### Task 1: sign-up and DOB-change minimum is 13
- **Files:** `backend/main.py` (`SIGNUP_MIN_AGE`, `_checked_adult_dob` docstring),
  `backend/test_dob_update.py`
- **Change:** `SIGNUP_MIN_AGE = 13`. The tests move from 17/18 to 12/13.
- **Verify:** `pytest test_dob_update.py`
- **Done when:** 12 is refused with "at least 13", and the day someone turns 13 is
  accepted.

### Task 2: Connect checks the account's age
- **Files:** `backend/main.py` (`CONNECT_MIN_AGE`, `_connect_age_refusal`,
  `get_connect_profile`, `upsert_connect_profile`, `connect_discover`),
  `backend/test_connect_age_gate.py` (new)
- **Change:**
  - Add `CONNECT_MIN_AGE = 18`.
  - The helper returns `_refusal(403, …, "adults_only")` when `User.dob` makes the
    account under 18.
  - Call it in GET and PUT.
  - Replace the literal 18s.
  - Discover clamps `min_age` up to `CONNECT_MIN_AGE`.
- **Verify:** `pytest test_connect_age_gate.py test_dob_update.py test_connect_profile_fields.py`
- **Done when:**
  - a 15-year-old account gets 403 `adults_only` on GET and PUT, even with an adult
    card DOB;
  - adults and accounts with no DOB behave as before;
  - Discover never returns a card under 18.

### Task 3: sign-up picker allows 13+
- **Files:** `flutter_app/lib/signup_flow_page.dart` (~539, ~608),
  `flutter_app/test/signup_dob_picker_test.dart` (new)
- **Change:** `latest = DateTime(now.year - 13, …)`; the copy says "at least 13".
- **Verify:** `flutter test test/signup_dob_picker_test.dart`

### Task 4: Connect shows the 18+ notice
- **Files:** `flutter_app/lib/connect_page.dart` (`_fetchMyProfile`, `build`, a new
  `_adultsOnlyNotice`), `flutter_app/test/connect_adults_only_test.dart` (new)
- **Change:** a 403 whose `reason` is `adults_only` sets `_adultsOnly`, and build shows a
  `SoftEmptyState` like `_guestInvite`. Every other failure is unchanged.
- **Verify:** `flutter test test/connect_adults_only_test.dart`

### Task 5: legal text, app and website
- **Files:** `flutter_app/lib/legal_pages.dart` (§8 Privacy, §2 Terms,
  `_kLastUpdated`), `GoYo website/frontend/src/lib/legalContent.js` (the same
  paragraphs, `LAST_UPDATED`)
- **Change:** the exact wording in `design.md`.
- **Verify:** `flutter test`; `npx vitest run`; `npm run build`
