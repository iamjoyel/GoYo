# Soft depth redesign — code review

Run 2026-09-14 at level **high** over `main...feat/soft-depth-redesign`, which is 18 commits
across 104 files. Every hunk in `lib/` that removed a tap handler, `await`, `if`, `return` or
`setState` was checked against the new code, to confirm the behaviour still exists.

## Findings

| # | Severity | Where | Issue | Outcome |
|---|----------|-------|-------|---------|
| 1 | Minor | `lib/connect_page.dart:1736`, `:2119`, `:1392`, `lib/connect_search_page.dart:361` | Busy buttons were passed `onPressed: null` as well as `loading: true`. `SoftButton` reads a null `onPressed` as disabled, so while a request ran the button turned grey and flat, with a hard-to-see spinner. It should keep its colours. | **Fixed.** `onPressed` stays set, because `loading` already refuses taps. The trip wizard already worked this way. |

No critical or major findings.

## Checked and found intact

- Behaviour removed from one call site and re-homed in another:
  - The home destination card's `onTap ??` push now lives in `open`.
  - The explore map buttons' `busy ? null : onTap` guard is now `SoftIconButton(busy:)`.
  - The help page's send guard is now `SoftIconButton(busy:)`.
  - Personal info's pickers moved from `onTap` to `onPressed`.
  - The profile photo sheet, passkey sign-in, the wizard's day-location editor and the place sheet's navigate button were all checked.
- `nav_bar_lock_test` is still green. The `main.dart` edits (system bar colour, offline banner) are outside the locked range.

## Verification after the fix

- `flutter analyze --no-fatal-infos`: no issues.
- `flutter test`: 458 passing (full suite, run before the fix). After the fix, `soft_components_test` and `design_tokens_test` were re-run and passed.
