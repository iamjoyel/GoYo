# Account settings rows push a frozen page — review

`/code-review` on `main...HEAD`, 2026-10-16. No critical or major findings.

| # | Severity | Finding | Outcome |
|---|----------|---------|---------|
| 1 | Minor | `route_rebuild_test.dart:87`: the bare-variable rule is anchored to `builder:`, so a positional `(_) => somePage` passed to a helper slips past | Skipped. Unanchored, it would flag every `.map((e) => e)` in lib/. The fix's own callers build inline, and the widened const rule catches `(_) => const X()` |
| 2 | Minor | `:86`: block-bodied builders (`{ return page; }`) are invisible to both rules | Skipped. The existing rule had the same scope, and no route in lib/ uses a block body to return a page |
| 3 | Minor | `:52`: the unanchored const rule could flag a non-route closure like `.map((_) => const Divider())` | Accepted by design. Nothing matches today. The blunt rule plus `allowedConstChildren` is the file's stated approach |
| 4 | Nit | `:49`: the comment still claimed `pageBuilder:`/`itemBuilder:` were excluded by name | Fixed. It now says only the parameter count excludes them |
| 5 | Minor | `:89`: a cast or ternary of prebuilt variables (`=> c ? a : b`) is not flagged | Skipped. Matching ternaries would also match every ternary between constructors |

## Verification

- RED on main: the new test failed at `account_settings_page.dart:228  => targetPage`. The widened
  const rule failed at `:119` when `(_) => const PersonalInfoPage()` was put back on purpose.
- 17 sample snippets checked against both regexes (scratch script, not kept): all as intended.
- Emulator (`Medium_Phone_API_36.1`, debug builds through a throwaway `-t` entry with Account
  settings as home): on main, Personal information under `uimode night yes` kept the light ground
  `#EFECE7` while its soft cards went dark `#1C2127`, so the page's text sat dark-on-dark. On the
  fix, the ground went to `#11171D` and back to `#EFECE7`. Notifications behaved the same way.
- Final run: `flutter analyze --no-fatal-infos` "No issues found!", `flutter test` +1096 all passed.
