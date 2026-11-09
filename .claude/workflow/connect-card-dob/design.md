# Connect card date of birth follows the account — design

## Problem
Since PR #67 (dfeb003, deployed 2026-11-09) the server ignores the date of birth typed on the
Connect traveller card whenever the account already has one: the card's age always comes from
the account. The card form still shows a date picker, so a traveller can pick a date that is
silently discarded on save. That is confusing, and it invites the "I changed it but nothing
happened" support message.

## Approach
`_ProfileSetupForm` (flutter_app/lib/connect_page.dart) reads the account's date of birth with
`GET /api/app/user/{email}` (the request Personal information already makes) when it opens.

- Account has a date → the picker is replaced by a read-only row (date + age) with the same
  "?" button as Personal information, opening Help with `dobChangeRequestDraft(...)` written.
  `_dob` is set from the account, so the existing 18+ check and the save payload use it.
- Account has no date (pre-sign-up-flow accounts), or the request fails → the picker stays as
  today. Harmless on failure: the server still decides from the account.

Rejected: hiding the whole date-of-birth section (the traveller loses sight of the age shown on
their card); a backend change to put the account date in the Connect profile GET (a new card is a
404 there, so the form would still need the user GET).

## Scope
In: connect_page.dart's card form date row, one new test file.
Out: the backend, Personal information, the GET backfill question, every other card field.

## Touched surfaces
flutter_app only: `lib/connect_page.dart` (`_ProfileSetupFormState`: initState, the
"6. DOB & Gender" block), reusing `dobChangeRequestDraft` from `personal_info_page.dart` and
`HelpPage(draft:)`. New `test/connect_card_dob_test.dart`.

## Data & API changes
None. One extra GET of `/api/app/user/{email}` when the card form opens.

## Risks & unknowns
- That GET also runs the legacy backfill (an account with no date copies the card's date). That is
  existing behaviour Personal information already triggers; this change does not alter it.
- Ships only in the next app build (1.0.1+49 or later); build 48 keeps the picker.
