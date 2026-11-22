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
| 7 | Pre-existing | The release's `admin-dashboard-dist.zip` is built with no `VITE_API_ORIGIN` (admin audit D1). | **Fixed** in the second change below, after the owner reported it. |

## Second change: admin ZIP pointed at localhost (owner report, admin audit D1)

- `src/releaseOrigin.ts` checks the origin, and `vite.config.ts` runs that check on every
  `vite build` in production mode. The value must be exactly `https://api.goyonders.com`: no
  missing value, no http, no path or trailing slash, no other host. 12 Vitest cases cover it.
  The dev server and Vitest (`serve`) keep the localhost default.
- `cd.yml` and `ci-admin.yml` set `VITE_API_ORIGIN=https://api.goyonders.com`.
- New `cd.yml` job `admin-zip-smoke`, which `release` now needs:
  - it downloads the uploaded artifact, unzips it and serves it;
  - headless Chrome submits `release-smoke@example.invalid` on the login screen;
  - every off-host request is aborted;
  - it asserts the first API request is `https://api.goyonders.com/api/auth/request-code`.
- **Live panel (Cloudflare Workers Builds).** The live `https://admin.goyonders.com` bundle was
  fetched on 2026-11-21 and contains `https://api.goyonders.com` and no `localhost:8000`. A local
  `VITE_API_ORIGIN=https://api.goyonders.com npm run build` produces the same entry file,
  `index-CtkWHMNO.js`, so Workers Builds already supplies exactly this value and the guard
  passes there.

| # | Severity | Finding | Outcome |
|---|----------|---------|---------|
| 8 | Major | The smoke test first ran in the packaging job. It `npm install`s puppeteer-core with unpinned transitive dependencies, and the runner has sudo, so a compromised dependency could have rewritten the ZIP before upload. | **Fixed**: it is now a separate read-only job that downloads the uploaded artifact. Artifact names cannot be overwritten within a run, and the token has no `actions: write`. |
| 9 | Minor | Local `npm run build` now fails without the variable, and the dev-workflow skill's admin baseline is exactly that command. | **Accepted, flagged**: the skill file is protected. Run `VITE_API_ORIGIN=https://api.goyonders.com npm run build` locally. `vite build --mode development` still builds a localhost bundle for local testing. |
| 10 | Nit | `smoke-release-origin.mjs` is `.mjs`, and eslint only lints `ts`/`tsx`. | **Accepted**: it is CI tooling, exercised in both directions by hand (below). |

Smoke test, run locally with puppeteer-core 25.16.0 and installed Chrome:
- the ZIP of a correct build **passes** (`https://api.goyonders.com/api/auth/request-code`,
  blocked);
- the ZIP of a `--mode development` build **fails** ("login goes to http://localhost:8000");
- a missing directory **fails**.

Not testable here: the `release` job end to end. That would need a real tag and a draft release,
and neither may be created from this session. The parts were checked separately:
- the verifier, by its test script;
- the shell blocks, with `bash -n`;
- the action pins, with the lint script;
- `gh` draft lookup by tag, from gh's documented behaviour (FetchRelease falls back to drafts).
