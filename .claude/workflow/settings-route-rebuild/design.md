# Account settings rows push a frozen page — design + plan

Branch `claude/musing-bartik-fe66b1` · worktree `.claude/worktrees/musing-bartik-fe66b1` · 2026-10-16

Small follow-up found by the independent review of the codebase cleanup (iamjoyel/GoYo#23), which
left it alone as out of scope. Design and plan are one document. The brief from the session that
found it fixed the approach, so it stands in for the phase-1 approval.

## Problem

Settings → Account settings → Personal information / Login and security / Blocked travellers /
Notifications. Open one of them and flip dark mode: the soft components restyle (they all call
`Theme.of(context)`), but whatever the page paints from `GoYo.*` itself — the `Scaffold` ground
first of all — stays on the old palette until something unrelated rebuilds it. That is the same
"dark mode does nothing until I change page" bug `CODEBASE_MAP.md` §7 records.

The cause: `_item` takes a ready-made `Widget` and its route builder returns it,
`builder: (context) => targetPage ?? …`. The four callers pass `const PersonalInfoPage()` and so
on. On a theme flip `Navigator.didUpdateWidget` asks every route to rebuild its page, the builder
hands back the same canonicalised instance, `Element.updateChild` sees an identical widget, and
the page's `build` never runs.

`test/route_rebuild_test.dart` exists to forbid exactly this, but it matches only a literal
`=> const X` in the builder. Passing the const instance through a parameter slips past it.

## Approach

1. **`_item` takes a `WidgetBuilder`**, handed straight to `MaterialPageRoute(builder: …)`, and
   the callers pass `(_) => PersonalInfoPage()`. Every push, and every rebuild of the route, then
   constructs a fresh page. The `?? PlaceholderPage` fallback goes with it: every caller already
   passes a page, and #23 deletes `placeholder_page.dart` itself.
2. **New guard: a route builder must construct its page, not return one built elsewhere.** A
   single-parameter `builder:` arrow whose body is a bare variable (`=> page`, `=> page ?? X()`,
   `=> widget.page!`) re-uses whatever instance it was given, and it is const as often as not.
   Nothing in `lib/` other than the `_item` site matches today.
3. **Widen the existing const rule to positional closures.** Once pages move into closures passed
   positionally (`_item(…, (_) => PersonalInfoPage())`), the `builder:`-anchored regex can no
   longer see them. Writing `const` before a page is habit in this codebase, and habit is how the
   four rows got it in the first place. Dropping the `builder:` anchor makes any single-parameter
   arrow returning `const X` an offender. Nothing in `lib/` matches today, and `SizedBox` stays
   allowed.

Rejected: a widget test that pushes each page and flips the theme. The pages load from the API
and secure storage on `initState`, so it would mostly test fakes, and it guards four call sites
where the source rule guards every future one.

## Scope

In: `flutter_app/lib/account_settings_page.dart` (`_item` and its four callers, the
`placeholder_page.dart` import), `flutter_app/test/route_rebuild_test.dart`.
Out: `placeholder_page.dart` itself (#23 deletes it), the stale `account_settings_page.dart` row
in `CODEBASE_MAP.md` (#23 is the map refresh), and anything visual. The rows look and behave
exactly as before, so this is not design work and the apple-design skill does not apply.

## Risks

- **Conflict with #23**, which rewrites the same two lines of `_item` to `Widget targetPage` /
  `=> targetPage`. Whichever lands second takes this side: `WidgetBuilder targetPage` and
  `builder: targetPage`. The import removal is identical on both sides.
- **The new regex is blunt.** `Builder(builder: (_) => child)` would trip it although it is not a
  route. Nothing does that in `lib/` today. If something does later, it gets an allowlist entry
  with a reason, as `SizedBox` does for the const rule.

## Baseline

Recorded 2026-10-16 on `5aba5ec` (main), lib/ untouched: `flutter analyze --no-fatal-infos`
"No issues found!". `flutter test` +1095 −1. The suite compiled after Task 1's test was written,
so the one failure is that new test, and it doubles as the RED proof:

```
no route builder returns a page built elsewhere [E]
  Expected: empty
    Actual: ['lib\\account_settings_page.dart:228  => targetPage']
```

Everything else, 1,095 tests, is green, which matches the expected baseline.

## Tasks

### Task 1 — RED: the bare-variable guard
- **File:** `flutter_app/test/route_rebuild_test.dart`, new `test('no route builder returns a page
  built elsewhere', …)` after the const test.
- **Verify:** `flutter test test/route_rebuild_test.dart` → the new test fails, naming
  `lib\account_settings_page.dart:228`.

### Task 2 — widen the const rule
- **File:** same, the `constChild` regex and the comment above it: drop the `builder:\s*` anchor.
- **Verify:** still green on main. Then temporarily write `(_) => const PersonalInfoPage()` at one
  caller after Task 3, run the test, see it fail, and revert.

### Task 3 — GREEN: `_item` takes a `WidgetBuilder`
- **File:** `flutter_app/lib/account_settings_page.dart` — `_item(…, WidgetBuilder targetPage)`,
  `MaterialPageRoute(builder: targetPage)`, callers `(_) => PersonalInfoPage()` etc., import of
  `placeholder_page.dart` removed. No `dart format`.
- **Verify:** `flutter test test/route_rebuild_test.dart` green. `flutter analyze --no-fatal-infos`
  shows no new issue, then the full `flutter test` run.

### Task 4 — emulator
- Debug build on the AVD. Account settings → Personal information, flip the theme, and the
  ground restyles.
