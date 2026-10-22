# Sign-in: Hide My Email guidance and light/dark fixes — plan

The task list is the approved plan's "PR B" section (see `design.md`).

## Baseline (2026-10-21, branch point c2852fe)
- `flutter analyze --no-fatal-infos`: No issues found.
- `flutter test`: 1102 passed, 0 failed.

## Built
Built inline in one session rather than one subagent per task: the two files
are small and tightly coupled, and every behaviour went red then green.

1. Tests first: `login_theme_test.dart`, `signup_relay_email_test.dart`,
   `signup_busy_button_test.dart` (red: compile errors plus 15 failing
   assertions in the theme test).
2. `login_page.dart`: overlay style, edge-to-edge panel, dark hairline,
   theme-switch label, Apple painter and system font, Google dark variant,
   relay-steps notice, the `signInWithApple` test seam.
3. `signup_flow_page.dart`: `isApplePrivateRelay`, the step-one notice and
   popover, `onUseRealEmail`, the `sendCode` test seam, the busy fill.
4. Each fix was shown to matter by removing it again: without the busy fill,
   the fill is the line colour (#E6E2DA / #232C36); with a GlobalKey on the
   relay button, Back inside the step cross-fade throws "Duplicate GlobalKey".

## Visual check (2026-10-21)
A debug x64 APK from a throwaway `-t` entry (deleted) that swapped in empty
in-memory SharedPreferences before the real `main()`, so the real shell
started signed out without touching the emulator's stored session. On
`Medium_Phone_API_36.1`, Profile tab, in-app theme on system,
`cmd uimode night no|yes`, then `wm size 1600x2560` / `wm density 240` for a
10" tablet: `login_light.png`, `login_dark.png`, `login_tablet.png`.

## Deviation from the plan
- The popover is anchored with `anchorPoint` taken from the button's own
  context rather than `anchorKey`: a GlobalKey crashes when the step
  switcher briefly holds two copies of step one (tested).
