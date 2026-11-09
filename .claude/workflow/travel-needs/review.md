# Travel needs — review

`/code-review high` on `main...HEAD` plus the uncommitted app change.
Eight findings. None critical.

| # | Severity | Where | Finding | Outcome |
|---|---|---|---|---|
| 1 | Major | `scheduling.py` `_insert_meal` | The walk to a meal venue has no travel leg. Preferring a confirming venue up to the 1 km search radius away meant that walk escaped the "no long walks" caps. | **Fixed.** On a walking trip with the need, a venue past what's left of the walking limit (straight line) isn't named. The meal becomes a plain break saying why, and the walk counts towards the day. The meal still starts the moment the previous stop ends: that's pre-existing, see the PR. |
| 2 | Major | `needs.py` `_walking_verdict` | Driving + "no long walks" was `applied` and promised "only walking to and from parking". Nothing in the plan changed, and meal walks aren't measured. | **Fixed.** Off foot it's `not_verified`, with an honest note. |
| 3 | Major | `saved_page.dart` travel badge | A hop the day cap moved to transit (≤ 1.2 km) still showed the "walkable" chip. | **Fixed.** The chip is hidden when the plan's `summary.needs` includes "no long walks". |
| 4 | Minor | `scheduling.py` reroute warning | Once the day total is reached, a short hop also goes to transit, but the warning said "too far for a short walk". | **Fixed.** The wording names both caps. The behaviour stays strict on purpose (3 km means 3 km). |
| 5 | Minor | `needs.py` `meal_needs` | "No seafood" (no OSM tag) was flagged on every meal while the summary said it wasn't taken into account. | **Fixed.** Meals only carry needs OSM can tag. The summary names the rest once. |
| 6 | Minor | `scheduling.py` `_timed_hop` | A long hop called `travel_fn` twice (walking, then transit). | **Fixed.** A straight line already over the cap skips the walking request. |
| 7 | Minor | tests | No test for the all-refused meal note, or for the app's needs note. | **Partly.** A backend note test was added. There's still no Flutter test for `_tripNotes` (it lives in a State, and no harness exists for it). |
| 8 | Nit | `needs.py` `_checked_verdict` | The wheelchair and diet verdict ladders are near-duplicates. | **Skipped.** The wording differs materially, and merging would hide it behind a table. |
