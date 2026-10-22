# Sign-in: Hide My Email guidance and light/dark fixes — design

The approved design is the "PR B" section of the owner-approved plan of
2026-10-21 (`C:\Users\joyel\.claude\plans\1-on-ios-it-asking-harmonic-thacker.md`).
It stood in for phases 1 and 3. Summary:

## Problem
1. On iOS, choosing Hide My Email at "Sign in with Apple" can't be undone
   from GoYo: Apple asks only once per app, and the account is keyed by the
   relay address.
2. The sign-in page in light mode drew dark status-bar icons on its navy
   page, and the frozen nav bar floated over a navy strip (~1.1:1 ink). In
   dark mode the panel had no edge (1.06:1). The sign-up spinner was
   invisible on the disabled button in both themes. The Apple button used a
   Material icon.

## Approach
- App-only guidance (no backend change: no account exists until
  `/api/auth/signup/complete`). A relay address shows a notice on sign-up
  step 1 with "Use my real email instead"; cancelling returns to sign-in,
  which shows the iPhone Settings steps.
- Light status-bar icons via `AnnotatedRegion`; the panel runs to the
  bottom edge under the nav bar (retiring the tablet card from `6b4644d`);
  a white 12% hairline in dark; a busy fill for the sign-up button; Apple's
  logo painter; Google's dark variant; a "Switch to light/dark mode" label.

## Scope
In: `lib/login_page.dart`, `lib/signup_flow_page.dart`, three new tests.
Out: the nav bar (`main.dart`), `pubspec.yaml`, `ios/Runner/Info.plist`,
any backend change, a note under the Apple button.

## Risks
- The Apple button and the relay flow only render on iOS; they are covered
  by widget tests and need the owner's TestFlight check.
