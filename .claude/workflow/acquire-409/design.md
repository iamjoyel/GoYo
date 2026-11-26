# Blocked address acquisition answers 409 everywhere — design

## Problem

The account-ID ownership design (account-id-ownership/design.md, "Address acquisition") says a
blocked acquisition answers **409** with one generic message and an `address_acquisition_held`
audit row. Signup already did. The admin login-email change (the only rename there is) answered
**400** "That address can't be used for an admin sign-in" at all four of its refusals, and admin
create-user answered **400** "Email already registered" / "...sign in to recover it". So a client
could not tell "this address is tied up" (an account-state conflict, maybe temporary) from "you
typed something wrong", and admin create-user named the reason ("a deleted account has it").

## The paths (main.py at 581a105)

| Path | Refusal | Before | After |
|---|---|---|---|
| Signup send-code | any blocker | 200, code mailed | 409 generic, audited, nothing mailed (review #2) |
| Signup complete → `_create_oauth_user` → `_claim_address` | any blocker | 409 generic, audited, code burned | 409 unchanged; the code survives the refusal (review #1) |
| Admin create-user `register_user` | exact-case account holds it | 400 "Email already registered" / "...recover it" | pre-check removed: `_claim_address` answers 409 generic, audited |
| Login-email start | another account holds it | 400 `EMAIL_CHANGE_UNAVAILABLE` | 409 generic; checks **every** blocker (`_address_blockers`), so no code goes to an address with leftovers; still audited `admin_email_change_refused` and counted toward the hour lock (the oracle rule) |
| Login-email confirm, pre-check | another account holds it | 400, pending change deleted | 409 generic, pending change deleted, audited `address_acquisition_held` |
| Login-email confirm → `_move_account_email` | any blocker | 400 | 409 generic, audited (already was) |
| Login-email confirm, unique-index race | IntegrityError | 400, unaudited | 409 generic, audited |
| User email change | — | no such route | — |
| Admin rename of a traveller | — | no such route (admins change only their own login) | — |
| Guest-to-account migration | — | app-side only (re-posts saved spots after sign-in); acquires nothing | — |

One message for all of them, `ADDRESS_UNAVAILABLE`, reworded to fit a rename as well as a new
account: "This email can't be used for an account yet. Contact support." `EMAIL_CHANGE_UNAVAILABLE`
goes. The detailed reasons (`held`, `moved_rows`, `owned_rows`, `deletion_pending`,
`recently_released`, `integrity`) go only to the audit detail.

## Not changed (bad input stays 400)

Malformed address, the current address as the new one, wrong/expired/mismatched codes (400, never
401: the panel signs out on 401), password rules, a taken username. Other 409s on confirm keep
their own messages (rename switched off, chat keys that would not move); `AddressInMotion` stays
the retryable 409 "Please try again in a moment."

## Clients

- **Admin panel:** `errorMessage` shows the server's `detail` for any status, and only a 401
  signs out, so a 409 already lands in the dialog (Settings) or the toast (Users). Tests now pin
  that for 409 on start and confirm, and on add-user.
- **App:** `AuthService._post` throws `AuthException(detail)` for every non-200; the sign-up page
  marks the code boxes only when the message mentions "code", which the generic one does not.
  No change needed. The app has no email-change screen.

## Risks

- An admin onboarding a second admin now sees the generic message for an address that is
  already registered, instead of "Email already registered". The users list shows existing
  accounts; the generic text is the contract.
- Start now refuses an address with leftovers that it used to accept (only to refuse at confirm
  after two mailed codes). Each such refusal counts toward the hour lock, as before.
