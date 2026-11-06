# GoYo for ages 13+ — review

## Baseline (worktree at `f833a66`, before any change)
- **flutter_app:** analyze clean; 1,293 tests passed.
- **backend** (the CI file list, with CI env and R2/Resend blanked): 1,615 passed, 9 skipped,
  2 failed. The 2 failures are already on `main`:
  `test_r2_client.py::test_config_checksums_only_when_required` and
  `::test_put_object_is_a_plain_put_with_no_crc_trailer`. This machine has boto3 1.35.99,
  and requirements pin 1.43.122. CI installs the pin, so they pass there.
- **website:** lint clean, build OK, 74 tests passed.

## Code review (`/code-review high`): 6 findings

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Major | Search needed no card, so an under-18 account could look up adult cards through the API | Fixed: search refuses the caller with 403 |
| 2 | Major | Only GET/PUT profile checked the age. A card holder whose account DOB went under 18 kept Discover, likes, matches, swipes, intros, uploads and Nearby keys | Fixed: `_my_profile_or_404` on every caller lookup, and `_nearby_eligible` says ineligible. Report, block and profile details stay ungated |
| 3 | Minor | Search could return a card under 18 | Fixed: `ConnectProfile.age >= CONNECT_MIN_AGE` |
| 4 | Minor | Builds 47 and earlier show the "couldn't load" retry on `adults_only` | Skipped: shipped builds can't change, and teens can only sign up on 48+ (older pickers stop at 18) |
| 5 | Nit | The DOB was parsed twice | Fixed: `_too_young_for_connect` parses it once |
| 6 | Minor | No tests for search, swipe, matches or Nearby | Fixed: 5 more cases in `test_connect_age_gate.py` |

No critical findings.

## Change against the plan
Privacy §8, paragraph 3 said a higher local "age of majority" governs *use* of the Service.
Kept as it was, that would have shut teenagers out almost everywhere. It is trimmed to the
data-consent age, the same trim the Terms §2 sentence already had. `legal_age_test.dart` pins
it.

## After
- **flutter_app:** analyze clean; 1,313 passed (20 new).
- **backend:** 1,629 passed, 9 skipped, and the same 2 baseline R2 failures. Nothing new is
  red.
- **website:** lint clean, build OK, 74 passed. The built `terms.html` and `privacy.html`
  carry the new text.
- **Not done:** the emulator walk-through in the plan (signing up as a 15-year-old, then
  the Connect notice). Widget and source tests cover the picker and the notice, but nothing
  has been checked on a device.
