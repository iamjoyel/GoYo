# GoYo for ages 13+ (Connect stays 18+)

## Context

The owner wants anyone aged 13 or over to be able to use GoYo. Today the whole app is
18+:
- `SIGNUP_MIN_AGE = 18` in `backend/main.py`.
- The sign-up date picker stops at 18.
- The Terms and Privacy Policy, on the app and the website, call GoYo "an adult service".

Apple's age-rating form says the rating must match the Terms' minimum, so once the Terms
say 13, the App Store rating becomes 13+ (it shows 4+ today).

**Owner decisions (2026-11-06):**
- **Connect and Offline Connect stay 18+.** Teens get Explore, trips, check-ins, adding
  places and Profile.
- **Under-18s use GoYo with a parent's or guardian's permission.** This is a Terms clause
  only, with no consent flow in the app.
- Ask before adding anything beyond this.

**Gap this has to close:** Connect's 18+ check reads the birth date typed on the
traveller card (`upsert_connect_profile`, main.py ~10700), not the account's. Once
teen accounts exist, a 15-year-old could type an adult date there and get in. Offline
Connect needs a card (`needs_card` in `_ELIGIBILITY_COPY`), so it inherits whatever
Connect enforces.

**Builds:** build 47 (1.0.1+47, built today) still has the 18+ picker. **Don't upload it**,
because old builds keep stopping teens at their own picker. Ship this as **1.0.1+48**.

## Delivery

One PR, `feat/age-13-plus`, through the standing `/dev-workflow`: own worktree, TDD,
code review. Diffs stay surgical, with no `dart format` on existing files.
- The website session (`claude/pensive-pasteur-9a4fed`) edits `faq.js`, `botBrain.js`
  and the badges. This PR touches only `legalContent.js` on the website, so the two
  don't collide.
- `faq.js:62` ("Connect is for adults (18+)") and `help_page.dart:72` stay as they are,
  because they remain true.

### Backend (`backend/main.py`)
1. **Sign-up age:** `SIGNUP_MIN_AGE = 13`. Fix its comment and the docstring of
   `_checked_adult_dob`, which sign-up and the DOB update both use. The error becomes
   "You must be at least 13 to use GoYo". The function name stays.
2. **Connect age:** add `CONNECT_MIN_AGE = 18`. Replace the two literal `18`s in
   `upsert_connect_profile` with it.
3. **Account DOB check for Connect:** a new helper `_connect_age_refusal(db, email)`
   reads `User.dob` and uses `_calculate_age`.
   - If the account is under 18, it returns
     `_refusal(403, "Connect is for travellers 18 and over.", "adults_only")`.
     That reuses the existing `_refusal` (main.py ~12706), which carries a `reason`
     the app can switch on.
   - It's called at the top of `upsert_connect_profile` and `get_connect_profile`,
     after `require_self`.
   - An account with no stored DOB (pre-sign-up-flow accounts) is not refused; the card
     check still applies.
4. **Tests:**
   - `test_dob_update.py`: the cases at 17/18 move to 12/13, including "the day
     someone turns 13 is accepted, the day before is not" and the sign-up refusal text.
   - A new `test_connect_age_gate.py`:
     - a 15-year-old account gets 403 `adults_only` on GET and PUT, even with an adult
       DOB on the card;
     - an 18-year-old is allowed;
     - an account with no DOB is unchanged.

### App (`flutter_app/lib`)
5. **`signup_flow_page.dart`:** the picker's `latest` becomes `now.year - 13`, its
   comment says 13+, and the step copy says "You must be at least 13."
6. **`connect_page.dart` `_fetchMyProfile`:** a 403 whose JSON `reason` is
   `adults_only` sets a new `_adultsOnly` flag. The build then shows that state instead
   of `_ProfileSetupForm`:
   - It's a `SoftEmptyState` in the same shape as `_guestInvite()`.
   - Title: "Connect is for travellers 18 and over". Message: "You can still explore
     spots, plan trips and check in."
   - The secondary button "Plan a trip" reuses `widget.onOpenTrips`.
   - Any other failure keeps today's "Couldn't load your traveller card"
     (network-failure-as-fact rule).
   - The client check at ~901 stays.
7. **`legal_pages.dart`:** the new text is below. `_kLastUpdated` becomes the merge
   date, and `_kEffectiveDate` stays.
8. **Tests:**
   - Signup picker: the last selectable date is 13 years ago.
   - Connect: an `adults_only` 403 shows the notice and no form; a 500 still shows the
     retry state.
   - The existing auth and Connect tests still pass.

### Website (`GoYo website/frontend/src/lib/legalContent.js`)
9. The same new text as the app: lines ~111–113 and ~162, with `LAST_UPDATED` bumped.
   Line ~189 (Connect 18+) stays.

### New legal text (app and website identical)
- **Privacy §8, para 1:** "You must be at least 13 years old to create a GoYo account.
  Connect and Offline Connect, where travellers find and message one another, are only
  for people aged 18 and over. We ask for your date of birth during sign-up. We will
  not create an account for anyone under 13, and we use your date of birth to keep
  Connect for adults."
- **Privacy §8, para 2:** "We do not knowingly collect personal information from anyone
  under 13. In line with the U.S. Children's Online Privacy Protection Act (COPPA) and
  similar laws elsewhere, if we learn that we have collected personal information from
  a child under 13, we will close the account and delete that information as quickly as
  possible."
- **Privacy §8:** paras 3 and 4 (the local-law clause and parent contact) are unchanged.
- **Terms §2:** "You must be at least 13 years old to create an account and use GoYo. If
  you are under 18, or under the age of majority where you live, you may use GoYo only
  with the permission of a parent or guardian, who agrees to these Terms on your
  behalf. Where local law sets a higher minimum age for consent to data processing,
  that higher age applies. You must be 18 or older to use Connect and Offline Connect.
  By using the Service you represent and warrant that you meet these requirements. We
  may suspend or terminate any account we believe belongs to someone under 13, or a
  Connect profile we believe belongs to someone under 18."
- **Terms §6** (Connect is 18+) is unchanged.

## Order of release
1. Merge the PR, then deploy the backend through the usual push-then-pull runbook. Old
   builds are unaffected, since their own picker still stops at 18.
2. Bump to `1.0.1+48`, run `scripts/build-release.sh`, upload to Play, and run Codemagic
   for iOS. Build 47 is never uploaded.
3. **The owner's store steps:**
   - Create App Store version 1.0.1. That unlocks App Information → Age Rating: set
     **13+** (override if it's calculated lower) and give the Age Suitability URL
     `https://goyonders.com/terms`.
   - Play Console → App content → Target audience: **13–15, 16–17, 18+**.
   - The local review notes (`.claude/workflow/app-store-review/reply-2026-10-31.md`)
     change "aged 18 and over" to 13+, with Connect 18+.

## Risks to tell the owner (not built, ask first)
- **UK Children's Code (ICO) and Online Safety Act:** a UK service likely used by
  under-18s takes on duties. These include high-privacy defaults for teens (for example,
  location off until needed) and a children's risk assessment. GoYo is UK-based, and
  checking this with a privacy adviser is worth it.
- **US state app-store age laws:** some require developers to honour the store's age
  signals for minors.
- Age is self-declared. Connect's 18+ rests on the account's sign-up date of birth.

## Verification
- Backend: `pytest` in `backend/`, the full suite plus the two age test files.
- App: `flutter analyze --no-fatal-infos` and `flutter test`.
- Emulator, debug build against the local `dev_sqlite.py`:
  - Sign up with a 15-year-old DOB: the account is created.
  - The Connect tab shows the 18+ notice, and "Plan a trip" opens the planner.
  - Explore, saving and the check-in slider work.
  - Sign up with a 20-year-old: Connect works as today.
- Website: `npm test` (vitest), and a check that the Terms and Privacy pages render the
  new text.
