# Owner-scoped requests follow the token's account: plan

This was started from another session with the task fully specified: route mapping, the rule, the
collision check, tests first, then ship. That brief stood in for phase 1 and phase 3 approval.
`design.md` records the result. The build was done in this session rather than with one subagent per
task. The change is one coherent edit to `main.py`, and splitting it would have put several writers
on the same file.

1. **Map the routes.** Grep every `_account_id`/`_require_account_id` caller and every
   `User.email == <request value>` under `/api/app` and `/api/connect`. The inventory is in
   `design.md`.
2. **RED: `backend/test_owner_case_collision.py`.** It builds a case pair (A mixed-case, B lower)
   with itineraries, saved places, visits, ratings and login events. Cross-spelling reads and writes
   must be refused in both directions. Each account's own reads and writes must land on itself. The
   planner must use the token's account. A legacy single mixed-case account addressed in lower case
   must still work. Run before the fix: 22 failed, 1 passed.
3. **Inventory source guards** in the same file. No route may call the resolver, and the resolver
   may be called only from the listed trusted helpers. No route may hand an address-keyed helper the
   request's address. No route may load `User` by a request parameter.
4. **GREEN in `backend/main.py`.**
   - New: `_addresses_name_account`, `_addresses_name_caller`, `_caller_account`.
   - The guard and `require_self` bind the spelling to the token's account.
   - The routes in the inventory go through `_caller_account`.
5. **`backend/case_collision_check.py`**, a read-only report, plus `prod-check.md` with the SQL.
   Tests pin its table lists to `main`, and it runs against the test pair.
6. **Register the test** in `.github/workflows/ci-backend.yml`. Run the full CI list locally.
7. **`/code-review high`** into `review.md`. Then commit and open a PR. Do not merge or deploy.
