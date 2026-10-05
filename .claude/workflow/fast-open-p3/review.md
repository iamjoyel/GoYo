# Fast open PR 3 — review

Built inline and test first, at the user's choice (2026-10-04). Every task ran its test red first, then green, then the full suite.

| Task | Commit | Tests |
|---|---|---|
| T1 goyo_people store | fbd99ee | people_cache_test (5) |
| T2 PeopleImage | c9222dd | people_image_test (6, later 7) |
| T3 UserAvatar through PeopleImage | e5ffec5 | user_avatar_test (5) |
| T4 Connect people photos | 08b62b1 | connect_images_test (guards) |
| T5 search and blocked list through UserAvatar | e4751c4 | connect_images_test |
| T6 deck warms the next two cards | a039f2f | deck_warm_ahead_test (3) |
| T7 lazy Chats, parallel lists | 0fc2874 | connect_chats_lazy_test (2) |
| T8 PlaceImage preview keys and fade | 786f6ae | place_image_test (1) |
| T9 sign-out empties goyo_people | 00752fe | account_caches_test (five caches) |
| T10 const pass | 3d2b0d0 | full suite |

**T10 found the code already const** nearly everywhere it can be: every literal SnackBar, SizedBox and Spacer already was. Only six literal `EdgeInsets` were left.

## Branch review (phase 6, /code-review high)

| Severity | Finding | Outcome |
|---|---|---|
| Major (efficiency) | UserAvatar's diameter also capped the disk copy, so every avatar size stored another resized copy of the same face | **Fixed:** the decode width is memory-only, and the disk keeps one copy per URL at the variant cap (12170f3) |
| Minor | The profile hero left an empty 260 px block on a failed photo (it used to collapse) | **Fixed:** `PeopleImage.failed`, with the hero passing a shrink (12170f3) |
| Minor | The unawaited `goyo_people` wipe at sign-out could race a quick sign-in into Connect | Skipped. Low probability; the worst case is one missing face, never another account's |
| Nit | The contribution strip's error icon now differs from its missing-photo icon | Skipped. Cosmetic |
| Nit | The DP preview downloads the user's own avatar into `goyo_people`, which duplicates AvatarCache's thumb | Skipped. One request per editor session |

**Final:** 1002 Flutter tests pass and analyze is clean. No backend change.
