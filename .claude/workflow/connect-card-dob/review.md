# Connect card date of birth — code review (2026-11-09, /code-review high)

No Critical or Major findings.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Minor | `connect_page.dart` picker row: the picker was tappable before the account request returned, so a fast pick could be dropped | **Fixed**: `_accountDobChecked`; the picker's onTap returns until the request has finished (test added) |
| 2 | Minor | `_fetchAccountDob`: a failed request leaves the picker in place | **Accepted**: the server decides the card's age from the account either way; the only cost is an ignored pick on a failed load |
| 3 | Minor | `_fetchAccountDob`: email not `Uri.encodeComponent`-ed | **Fixed** |
| 4 | Minor | Tests check source shape only | **Accepted**: the form is private and network-bound; same style as `dob_via_support_test.dart` |
| 5 | Nit | The old `SoftPressable` under the new `else` keeps its indentation | **Accepted**: re-indenting would touch ~35 unrelated lines (surgical-diff rule) |
