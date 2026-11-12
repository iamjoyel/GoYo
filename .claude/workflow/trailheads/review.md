# Trailheads & hiking routes: review

`/code-review high` on `feat/trailheads`, 2026-11-11. Nine findings: no Critical, eight fixed, one skipped.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Major | `/api/app/places/search` rows had no `trailheads_enabled`, so a spot opened from search never showed the card | Fixed, 2dd5dbe |
| 2 | Major | The route map never followed the position if the first fix timed out (tree cover at the trailhead) | Fixed, 1710e0b (`followPositionAfter`) |
| 3 | Major | Moving a trailhead (or the spot) left its routes starting or ending elsewhere with stale stats | Fixed, 3f74171. The admin panel warns past 75 m and asks for a new path. Re-summarising can't fix a wrong path |
| 4 | Major | OSM snapping used the nearest node of any component, which gave false "too far" or "no connection" answers | Fixed, f8794b6. Segments are densified every 25 m, and the search is multi-source/multi-target with off-path metres weighted 3x |
| 5 | Minor | The OSM preview could block ~90 s (proxy timeout) | Fixed, 766fe63. Mirrors stop after 40 s in total |
| 6 | Minor | An OSM route was saved from the simplified line, so its stored distance came out shorter than the preview | Fixed, 003566a (backend `points`) and 3f74171 (admin saves them) |
| 7 | Minor | Routes could cross `access=no` / `foot=private` ways | Fixed, e315b1f. OSM foot/access semantics |
| 8 | Minor | A 422 echoed the whole points list (~0.5 MB) | Fixed, df69b1d (`_trim_echo`) |
| 9 | Minor | The sheet-to-map push is untested (real tiles would reach the network) | Skipped. The page itself is tested, with injected tiles |

Also fixed in the build: replacing a route's path now records its new `source` (2ef25fd).

## Checked in a browser (local SQLite backend + admin dev server, 2026-11-11)

- Leaflet editor: OSM tiles load, the trailhead and spot markers are right, and Paste → Preview draws the line. Stats came from
  terrain data: 798 m, +104 m climb, 22 min. Save lists the route as the main route, and
  `/api/app/places/1/trailheads` serves it. The spot's coordinates were unchanged.
- OSM import against the live Overpass mirrors returned the named "could not be reached" reason. Overpass
  itself was at capacity ("All query workers are busy"; even a one-node query timed out), so the real
  import path is **not yet seen working end to end** against live OSM. It is covered by fixture tests only.
- The production CSP (`_headers`) only applies on Cloudflare, so the tile allowance shows up first on the PR's
  preview deploy.
