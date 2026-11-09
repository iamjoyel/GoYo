# Mesh report retry — plan

Baseline (main at cac565f, worktree `.worktrees/mesh-report-retry`): see the Baseline section below.

### Task 1 — failing tests
- **Files:** `flutter_app/test/mesh_report_queue_test.dart` (new)
- **Change:** stub the post function through `MeshReportQueue.forTest(post:, now:, onDropped:)`;
  cover 200, 500 backoff, 429 Retry-After (seconds and date), 400/413/422 permanent, network
  errors, coming back online, restart, old-build entries, head-of-line, 401 per report, the cap.
- **Verify:** `flutter test test/mesh_report_queue_test.dart` fails (no `forTest`).

### Task 2 — retry, backoff and cap
- **Files:** `flutter_app/lib/services/mesh_report_queue.dart`
- **Change:** classify statuses per design.md; per-report `_retry` state persisted and stripped
  from the body; queue-level hold for network and 429/5xx; rotation on refusal; 20-refusal +
  30-day cap with telemetry; `syncNow` returns the in-flight run and reruns when asked mid-pass;
  connectivity events call `onlineAgain()`.
- **Verify:** the new test file passes; `flutter analyze --no-fatal-infos`; full `flutter test`.

## Baseline
- main at cac565f: `flutter analyze --no-fatal-infos` no issues; `flutter test` 1319 passed.
- After the change: analyze no issues; `flutter test` 1339 passed (20 new in mesh_report_queue_test.dart).
- Red before the fix: 16 of 19 new tests failed against the old logic with only the test seam added;
  the clock-jump test failed with the guard disabled (Expected 1, Actual 0).
