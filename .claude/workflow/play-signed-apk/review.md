# GitHub release APK — review

`/code-review high` over the working tree (2026-11-21). No Critical findings.

| # | Severity | Finding | Outcome |
|---|----------|---------|---------|
| 1 | Major | `scripts/verify-play-apk.sh` `find_tools`: the last statement `[ -n "$JAVA_HOME" ] && JAVA=…` returned 1 when `JAVA_HOME` was unset, and `set -e` ended the script with no message. | **Fixed**: an `if`. The test suite was re-run with `JAVA_HOME` empty: all pass. |
| 2 | Minor | `cd.yml`: two drafts for one tag would make `gh release view/download/edit` pick one silently. | **Fixed**: the job counts releases with that `tag_name` and fails above one. |
| 3 | Nit | The CI guard in `build.gradle.kts` fires at `preReleaseBuild`, about 4 minutes into the build, and `tasks.matching` realises the app's tasks. | **Accepted**: it fails, with the message, before anything is signed. A configuration-time check on task names is more fragile. |
| 4 | Nit | Tag `v1.0.2+50` also drives `publish-backend.yml`'s `type=ref,event=tag`. | **Checked**: metadata-action v6.2.0 `sanitizeTag` replaces `[^a-zA-Z0-9._-]` with `-`, so the image is tagged `v1.0.2-50`. Noted in the `cd.yml` header. |
| 5 | Nit | `versionNameSuffix` was set inside the `signingConfig = if …` expression. | **Fixed**: its own `if`. |
| 6 | Nit | `CODEBASE_MAP.md` described `cd` and `ci-flutter` the old way. | **Fixed** in place, with the same line count. |
| 7 | Pre-existing | The release's `admin-dashboard-dist.zip` is built with no `VITE_API_ORIGIN` (admin audit D1). | **Out of scope**: still tracked as D1. |

Not testable here: the `release` job end to end. That would need a real tag and a draft release,
and neither may be created from this session. The parts were checked separately:
- the verifier, by its test script;
- the shell blocks, with `bash -n`;
- the action pins, with the lint script;
- `gh` draft lookup by tag, from gh's documented behaviour (FetchRelease falls back to drafts).
