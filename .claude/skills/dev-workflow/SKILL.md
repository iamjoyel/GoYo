---
name: dev-workflow
description: The 7-phase GoYo development workflow — brainstorm, worktree, plan, subagent-driven build, TDD, code review, finish. Use for any non-trivial feature, refactor, or bug fix in the GoYo repo (backend, flutter_app, admin_dashboard, GoYo website). Skip only for one-line edits, pure questions, and read-only investigation.
---

# GoYo Development Workflow

Seven phases, run in order. Each phase has an artifact and an exit gate. Do not start a phase
before the previous gate is passed. State the phase you are entering in one line before working
in it, so the user always knows where they are.

Artifacts live in `.claude/workflow/<slug>/` (`<slug>` = short kebab-case feature name):
`design.md`, `plan.md`, `review.md`. Create the directory in phase 1.

## Phase gates at a glance

| # | Phase | Artifact | Gate |
|---|-------|----------|------|
| 1 | Brainstorming | `design.md` | User approves the design doc |
| 2 | Worktree | isolated branch | Test baseline green and recorded |
| 3 | Planning | `plan.md` | User approves the task list |
| 4 | Subagent build | code per task | Both review stages pass, per task |
| 5 | TDD | tests + commits | Red→green→refactor done, scaffolding deleted |
| 6 | Code review | `review.md` | Zero critical findings |
| 7 | Finish | merge/PR | Worktree removed, branch resolved |

---

## 1 · Brainstorming — refine the rough idea, save a design document

Do not write code in this phase. Interrogate the idea first:

- Restate the request in your own words and name the problem it solves for a GoYo user.
- Ask only the questions whose answers change the design. Batch them into one `AskUserQuestion`
  call rather than drip-feeding.
- Explore the existing code before proposing anything: `CODEBASE_MAP.md` first, then the
  codebase-memory graph tools, then targeted reads.
- Offer 2–3 approaches with real trade-offs; give a recommendation, not a survey.

Write `.claude/workflow/<slug>/design.md`:

```markdown
# <Feature> — design
## Problem            # user-facing, one paragraph
## Approach           # chosen option and why; alternatives rejected in one line each
## Scope              # in scope / explicitly out of scope
## Touched surfaces   # backend / flutter_app / admin_dashboard / website + key files
## Data & API changes # models, migrations, endpoints, request/response shapes
## Risks & unknowns   # what could break, what is still assumed
```

**Gate:** show the design doc and get explicit approval before phase 2.

## 2 · Using git worktrees — isolated branch, verified clean test baseline

Never build a feature on `main`. Create an isolated worktree so `main` stays runnable:

```bash
git -C "O:/GoYo App" worktree add ".worktrees/<slug>" -b feat/<slug>
```

**It must live inside the repo.** `preview_start` refuses any `cwd` outside the project root, so a
worktree parked elsewhere cannot run a dev server and nothing in it can be verified in the browser.
`.worktrees/` is excluded locally via `.git/info/exclude` (not `.gitignore`, which would be a commit
in its own right). To preview from it, add a temporary config to `.claude/launch.json` pointing at
`.worktrees/<slug>/<component>` and revert that file during phase 7 cleanup.

(The `EnterWorktree` / `ExitWorktree` tools do the same thing — load via `ToolSearch` if preferred.)

Then establish a **clean baseline** by running the checks for every component the design touches,
*before* changing anything, and carry the result into `plan.md`:

| Component | Baseline commands |
|---|---|
| backend | `python -m py_compile main.py` · `pytest` over the file list in `.github/workflows/ci-backend.yml`, with the env of that workflow's "Run tests" step (`GOYO_DATABASE_URL` at a throwaway SQLite file, `GOYO_SEED_SAMPLE=0`) plus the `GOYO_R2_*` and `GOYO_RESEND_API_KEY` vars blanked, since `backend/.env` holds live ones |
| flutter_app | `flutter analyze --no-fatal-infos` · `flutter test` |
| admin_dashboard | `npm run lint` · `npm run build` |
| GoYo website | `npm run lint` · `npm run build` |

Kill orphaned `python.exe`/uvicorn holding port 8000 before backend runs (known GoYo gotcha).

**Gate:** the baseline is green, or its pre-existing failures are written down verbatim so they are
never mistaken for regressions later. A red baseline you cannot explain stops the workflow.

## 3 · Writing plans — 2–5 minute tasks with exact paths, code, verification

Write `.claude/workflow/<slug>/plan.md` as an ordered list of tasks a fresh agent with no context
could execute. Each task is **2–5 minutes of work** and specifies:

```markdown
### Task N — <imperative title>
- **Files:** exact repo-relative paths (+ line anchors when editing)
- **Change:** the concrete edit, with the code or signature to write
- **Verify:** the exact command to run and the expected output
- **Done when:** one observable condition
```

Rules:
- No task says "update the UI" or "handle errors" — name the widget, the file, the branch.
- Order tasks so the tree still compiles after each one; migrations and models before callers.
- Cross-component features get tasks grouped per component, backend first.
- Surgical diffs only: never reformat a file, never run `dart format` on an existing file.
- Any GoYo UI work names the `anthropic-skills:apple-design` skill in the task, and uses popovers
  rather than bottom sheets.

**Gate:** user approves the plan. Mid-flight plan changes come back through this gate.

## 4 · Subagent-driven development — fresh subagent per task, two-stage review

Adopting this workflow is the user's authorization for subagent use in phase 4; confirm once at the
start of the phase, then run without asking per task.

For each task in `plan.md`, in order:

1. **Implement** — spawn a *fresh* `general-purpose` subagent with the single task verbatim, the
   relevant excerpt of `design.md`, and the repo conventions it needs. One task per subagent; no
   subagent carries context from the previous task.
2. **Review stage A — the work** — spawn a separate reviewer subagent that sees the diff and the
   task spec only, and answers: does this diff do exactly what the task said, nothing more, nothing
   less? Any unrequested change, reformat, or scope creep is a finding.
3. **Review stage B — the fit** — you review, personally: does it match surrounding code (naming,
   idiom, comment density); does it break other callers; does it respect repo rules such as
   `ApiConfig.mediaUrl` for image paths; does the verify command actually pass?

A task is done only when both stages pass. Fix findings inside the same task before moving on. If a
task grows past its 5-minute budget, split it and take the new tasks back through phase 3.

**Parallelise only on disjoint files, and never two browser-driving subagents at once.** They share
one browser pane, so they fight over viewport size, scroll position and tabs, and their measurements
come back silently wrong. Run those one at a time.

## 5 · Test-driven development — red → green → refactor, commit, delete pre-test code

For every behavioral change (not pure styling):

1. **Red** — write the failing test first and *run it*; paste the failure. A test that passes before
   the implementation exists is not a test of this change.
   - backend → `backend/test_<area>.py` (pytest)
   - flutter → `flutter_app/test/<area>_test.dart`
   - admin/website → lint + typecheck via `npm run build` where no test harness fits
2. **Green** — the smallest change that makes it pass. Run the full component suite, not just the
   new test.
3. **Refactor** — clean up with the tests staying green.
4. **Commit** — one commit per red-green-refactor cycle, `<type>(<scope>): <what changed>`
   (e.g. `feat(flutter): offline queue retry backoff`).
5. **Delete pre-test code** — remove every scratch script, debug print, temporary route, and
   throwaway file written to explore the problem before the test existed. Scratch work belongs in
   the scratchpad directory, never in a commit.

## 6 · Requesting code review — issues by severity, critical blocks progress

When the branch is feature-complete, run `/code-review` (level `high` for multi-component or
security-touching work, `medium` otherwise) and write the outcome to
`.claude/workflow/<slug>/review.md`, grouped by severity:

- **Critical** — data loss, auth/crypto/PII exposure, crash on a common path, breaks an existing
  user flow. **Blocks progress.** No merge, no PR, no phase 7 until resolved.
- **Major** — wrong behavior in a real scenario, missing verification, unhandled failure mode. Fix
  now, or get explicit user sign-off to defer with a written reason.
- **Minor** — duplication, awkward naming, a missing test for a secondary path. Fix if cheap.
- **Nit** — style and taste. Note it; do not gold-plate.

Each finding names `file:line`, the failure scenario, and the fix. Re-run the affected tests after
fixing, and restate the severity table with outcomes.

## 7 · Finishing a development branch — verify, resolve, clean up

1. **Verify** — re-run the full phase-2 baseline command set for every touched component. Compare
   against the recorded baseline; anything newly red is a regression and blocks finishing.
2. **Report** — state plainly what shipped, what was left out and why, and paste the test results.
   No hedging, and no claiming completion on unrun tests.
3. **Resolve** — ask which ending the user wants, and do only that one:
   - **Merge** — `git checkout main && git merge --no-ff feat/<slug>`
   - **PR** — push and `gh pr create` (the repo has no remote by default — check first)
   - **Keep** — leave branch and worktree in place, and say where they are
   - **Discard** — delete branch and worktree, after confirming nothing is worth salvaging
4. **Cleanup** — `git worktree remove "O:/GoYo worktrees/<slug>"`, then `git worktree prune`. Delete
   scratch files. Leave `.claude/workflow/<slug>/` in the repo as the record of the change.
5. **Memory** — if the work produced a durable fact (a new subsystem, a convention, a gotcha), write
   it to the memory directory and add its line to `MEMORY.md`.

---

## When to skip phases

- One-line fix, typo, version bump → phases 5 (if behavioral) and 7 only.
- Pure question or investigation → no workflow; answer directly.
- Hotfix against production → phases 2, 5, 6, 7; write `design.md` retroactively if the fix stays.

Never skip phase 6 for anything touching auth, coins, Connect/mesh, uploads, or payments.
