# Security audit fixes (findings 9, 10, 11) - review

`/code-review high` over `3fcba1b..e7fac37` (three fix commits), plus what I caught while
building. Phase 6 gate: **zero Critical findings**.

## Found while building (fixed before the review)

| # | What | How it was caught | Outcome |
|---|------|-------------------|---------|
| a | Adding `request: Request` to `areas/search` changed the signature but not the body, so that route was never limited | The first green run: two tests failed on that route only | Fixed: the call is the first line of all three place-search routes |
| b | The first memory measurement (a ctypes call) returned zeros, and the second still included building the test image in the same process | Zeros; then a "peak" that equalled the baseline | Re-measured with generation and decoding in separate processes before choosing the cap |
| c | Running existing test files in a non-CI order collides on a leftover `owner@example.com` row (`test_admin_otp_login.py` against `test_auth_hardening.py`) | Ran them in the wrong order; CI's own order passes 80 of 80 | Unrelated to this change. The three new files wipe their rows before and after every test so they cannot cause the same thing |
| d | Pillow opens a 90 MP header with only a warning, so a lower `MAX_IMAGE_PIXELS` would not have refused it | Crafted header-only files and opened them | The cap is an explicit check; `test_an_image_pillow_only_warns_about_is_still_refused` pins it |

## Critical

None.

## Major

None. The two availability trade-offs below were judged Minor because the audit's own fix
prescribes the cap that causes them; they are listed so the owner can overrule.

## Minor

| # | Finding | Outcome |
|---|---------|---------|
| 1 | `_audit_limited` overwrote the carried held-back count, not accumulated it, when the window turned twice before a row was written | **Fixed**, red test first (`test_a_held_back_count_survives_a_window_in_which_no_row_was_written`) |
| 2 | `_ip_bucket` builds the IPv6 network from a string; a scope id might raise and become a 500 | **No change needed**: a test with `fe80::1%eth0` passes on the CI Python (3.13); it stays as a guard |
| 3 | The Analytics "Blocked admin calls" tile counts `admin_auth_denied` rows, so a flood reads as the collapsed number | **Skipped**: inherent in collapsing repeats, which the finding prescribes. The tile still turns to its warning tone, and each row's `detail` says how many it stands for. A true count would need a counter exposed by `/api/admin/analytics` |
| 4 | Two addresses (5 messages per 10 minutes each) use up the global feedback cap of 60 an hour and block genuine testers until the hour turns | **Skipped, owner may overrule.** The alternative was an unbounded table, and the app tells a tester to try later. Options if it matters: exempt signed-in feedback from the global cap, or raise it |
| 5 | The planning budget is charged before validation, so invalid payloads (which never reach Nominatim, OSRM or Overpass) use it up; about ten addresses at 3 a minute do it | **Skipped.** Moving it after `build_requirements` needs a valid-plan test double, and a valid payload is as cheap for an attacker to send. The per-caller limit still comes first |
| 6 | The 25 MP cap also applies to the admin upload: a 36 MP panorama under 8 MB is refused | **Skipped.** The message says why, the app never sends more than 1200 x 1600, and it is one constant |
| 7 | No test for the admin gate counting an IPv6 /64 as one source, the held-back count being appended to (not replacing) the reason, or the carry across a quiet window | **Fixed**: three tests added (one was the red test for #1) |
| 8 | The `/api/auth` limiter in `AccessGuardMiddleware` still counts raw addresses, so an IPv6 client can rotate through a /64 | **Skipped, out of scope.** Not in the finding's fix; password and code guessing are still stopped by the per-address lockouts |

## Not covered

Concurrent decodes (several 25 MP uploads at once) and what the person detector costs on
adversarial input (seconds per cascade pass even at 2 MP, measured) are unchanged. A
per-account upload limit would address the second; it is not in finding 10 or 11.

## Outcome

Critical 0, Major 0. Minor: 2 fixed, 1 verified and left, 5 skipped with the reasons above.
Verification: see the end of this file.

## Verification

Backend CI list (the explicit file list in `ci-backend.yml`, with CI's environment, the
`GOYO_RESEND_API_KEY` and `GOYO_R2_*` variables blanked):

| Tree | Result |
|---|---|
| Baseline, main at `3fcba1b` (end of PR #38) | 1371 passed, 9 skipped |
| `e7fac37`, the three fix commits | 1426 passed, 9 skipped |
| `89531d8`, with the review follow-up | **1430 passed, 9 skipped** |

The 59 new tests: 10 in `test_audit_flood.py`, 25 in `test_upload_limits.py`, 24 in
`test_rate_limits.py`. The same 9 skips as the baseline (Postgres-only tests: no
`GOYO_TEST_POSTGRES_URL` locally). `python -m py_compile main.py` is clean. The behavioural
tests were each run red before their fix; the 5 that guard behaviour that must not change
(real detector still runs, every ordinary format passes, ordinary uploads, ordinary
telemetry, a stranger cannot spend someone's support allowance) passed before and after,
by design. No frontend, schema or infra change, so no npm checks apply.

Not run: the VM (nothing here needs a setting, a Caddy restart or an admin-panel change),
and the memory figures are from a Windows dev machine, not the 956 MB VM.
