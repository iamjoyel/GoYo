# Passkey survives retryable failures — review

`/code-review high` over the working-tree diff (auth path). No Critical
findings.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Minor | `passkey_sign_in.dart:50` — any 401 counts as proof. The backend's 30 s per-worker `token_version` cache is popped only on the bumping worker (and before the commit), so a token re-issued at sign-out could be refused briefly. | **Skipped (backend follow-up).** Production runs `WEB_CONCURRENCY=1`, which leaves only a millisecond window between flush and commit. The right fix is server-side: in `decode_session_token`, re-read the row when the token's `tv` is above the cached version. Pre-existing: any non-200 used to clear. |
| 2 | Major | `session_guard.dart` `settleEndedSession` — read() then `prefs.clear()` then save() lost the passkey's metadata whenever the keystore read failed: the same bug shape as the one being fixed. | **Fixed.** `PasskeyStore.keepAcross(wipe)` snapshots the passkey's prefs keys around the wipe and never reads the keystore. Test: `passkey_store_read_failure_test.dart` "a wipe for another account keeps the passkey it could not read" (red first, then green). `main.dart _logOut` has the same pattern but is #71's logout code, so it is left for after #71 lands; it can use `keepAcross` too. |
| 3 | Minor | `login_security_page.dart:270` — after enrolment, a thrown read now leaves the enabled metadata, while the page reports that the passkey wasn't stored. | **Skipped.** The state is inconsistent, but no credential is lost, and the next successful read settles it. |
| 4 | Minor | No rendered widget test of the retry snackbar and the kept shortcut. Only a source-shape guard covers the page. | **Skipped.** Driving `BiometricAuthSheet` to success has no seam. The verdict and clearing logic are covered by service tests, and the page wiring by `passkey_sign_in_test` "the sign-in page leaves the verdict to PasskeySignIn". |
| 5 | Minor | `login_page.dart` — the email-mismatch branch can repeat when biometrics are gone, because `_checkDevicePasskey` returns early. | **Skipped.** This needs a re-enrolment while the page is open AND lost biometrics, and the sheet would refuse anyway. |
| 6 | Nit | The 200 body is JSON-decoded twice. | **Skipped.** It's one small parse per passkey sign-in. |
