# GoYo performance audit

4 December 2026, at main `8495250`. Read-only: no code, data or server setting was changed.

## The answer in short

GoYo slows down because **the server repeats work for every place, on almost every request**. The number of users hardly matters. Two causes account for most of it:

1. **Home with a location takes 6.6–8.8 seconds.** To choose five top spots, the server checks every spot in the country against the country's full border.
2. **The places list takes about 2 seconds.** The server asks the database one extra question per place: 378 questions for 377 places.

Both can be fixed in the backend code, with no database migration, no new app version and no bigger server. In tests, the border check went from about 2,000 ms to 28 ms, and the places list from 2.9 s to about 0.05 s.

**Nothing measured shows that you need a bigger server.** The CPU is about 99% idle. Memory is tight, and Phase 4 covers that.

### How to read the numbers

- **Live**: timed against the real API, without signing in.
- **Test**: timed on this PC with made-up data and a simulated database delay of about 7 ms per question. The server's CPU is roughly four to five times slower than this PC.
- **Estimate**: worked out from a live or test number, not measured.

---

## A. Performance audit report

### What was measured

| Request | Result | Type |
|---|---|---|
| Home, with a UK location | 6.6–8.8 s every time | Live |
| Home, without a location | 0.14–0.4 s | Live |
| Places list, first request | 1.7–2.1 s normally; 3.4–4.2 s while Home requests ran | Live |
| Places list, repeated within 30 s, not signed in | about 0.1 s | Live |
| Places list, signed in | 378 database questions every time | Test |
| Admin Locations photos | 57.1 MB, against 1.9 MB as thumbnails | Live |
| Places list size | 305 KB (64.5 KB compressed) | Live |
| Server to database delay | about 6 ms | Live |

### How it grows with the number of places

| Places | Places list today | With fix 2 | Home with a location today | With fix 1 |
|---|---|---|---|---|
| 377 | 1.7–2.1 s (live) | 0.05–0.06 s (test) | 6.6–8.8 s (live) | 0.03 s for the border check (test) |
| 1,000 | 7.5 s (test), 4–6 s on the server (estimate) | 0.1 s (test) | 18–23 s (estimate) | not tested |
| 5,000 | 38 s (test), 22–27 s on the server (estimate) | 0.5 s (test) | times out (estimate) | not tested |
| 10,000 | 44–55 s on the server (estimate) | 1.0–1.2 s (test) | times out (estimate) | not tested |
| 50,000 | not tested | not tested | times out (estimate) | not tested |

- The app gives up on a request after 30 seconds. **Home would start failing at roughly 1,300–1,700 UK places.**
- "With fix 2" is PC time. Expect the server to be several times slower at 5,000 places and above, which is why Phase 2 also stops rebuilding the list for each person.
- I stopped the 50,000 run after about eight minutes, before it gave any result. The test plan repeats it with a lighter setup.

### What is already fine

- **Photos:** all 147 spot photos exist in three sizes, and Cloudflare caches them. The app picks the right size and keeps it on the phone.
- **Database:** the needed indexes exist for place positions and place categories. No missing index explains the slowness.
- **Server:** the disk is 41% full. I found no errors in the logs I searched, and no restarts or out-of-memory stops since the last deploy.

### What was not tested

- **The production database itself.** I did not run EXPLAIN ANALYZE there, and there is no local Postgres. [prod-queries.sql](prod-queries.sql) has the read-only checks for you to run.
- **A real phone:** screen load times, smoothness and memory.
- **Signed-in and admin requests on the live server.** They were tested on this PC only.
- **Trip planning on the live server:** the logs held no timings.

---

## B. Prioritised problem list

| # | Problem | Priority | Status | Migration or server change |
|---|---|---|---|---|
| P0-1 | Home checks every spot against the country's border | **Critical** | Confirmed live | No |
| P0-2 | One database question per place | **Critical** | Confirmed live and in tests | No |
| P1-1 | Admin Locations downloads full-size photos | High | Confirmed | No |
| P1-2 | The app waits for the server when it has a saved copy | High | Confirmed in code | No (app update) |
| P1-3 | The server is short of memory and using swap | High | Confirmed | Server setting |
| P2-1 | Progress reloads every visit | Medium | Confirmed in tests | No |
| P2-2 | Connect asks the database about each person separately | Medium | Confirmed in tests | No |
| P2-3 | The whole places list is sent, with full descriptions | Medium | Confirmed | No (app update) |
| P2-4 | Adding a place loads every place | Medium | Confirmed in code | No |
| P2-5 | The dashboard re-reads whole tables every 20 seconds | Medium | Confirmed in tests | No |
| P3-1 | Home reads its settings one at a time | Low | Confirmed in tests | No |
| P3-2 | Admin users and coins have no pages | Low | Confirmed in code | No |
| T-1 | Some requests can hold up all others on a worker | Medium | **Needs testing** | No |
| T-2 | The app may ask for more database connections than allowed | Medium | **Needs testing** | Server setting |
| T-3 | The Explore map may stutter with thousands of places | Medium | **Needs testing** | No (app update) |
| T-4 | Two small indexes might help later | Low | **Needs testing** | Yes |

---

## Confirmed problems in detail

### P0-1. Home checks every spot against the country's border

- **Where:** `top_spots_in_country` and `point_in_area` in `backend/main.py` (9091, 9153), used by `GET /api/app/home?lat=&lon=`. The same check runs in places search (9226), the trip planner (13261) and Connect area search (15381).
- **Evidence:** 6.6–8.8 s live with a UK location, and 0.14–0.4 s without one. The UK border has 38,408 points. Checking 377 places took 1.5–2.0 s on this PC. A location in Paris took 3.5–5.7 s live although no spot is in France: its overseas territories stretch the search area over 64 UK spots.
- **Root cause:** every spot in the country is tested against every border point in plain Python, then all but five are thrown away.
- **Impact now:** fresh Home content takes 7–9 seconds. It also slows other requests while it runs.
- **Fix:** do the border check with numpy, which the server already has, and test the best-rated spots first, stopping at five.
- **Expected improvement:** the numpy check took **28 ms instead of 2,004 ms** and gave the same answer for every spot and for 150 random points, for both the UK and France. Home should take under 0.5 s (estimate).
- **Complexity:** low. One function, shared by all four features.
- **Migration or server change:** none.

### P0-2. One database question per place

- **Where:** reading `Place.categories` (`backend/main.py:1820`) in the guest list (8410), signed-in list (8544), fuzzy search (8593), map area (8627), admin places (12324), trip planner (13092) and the daily popularity update (11125).
- **Evidence:** 378 questions and 2.9 s for 377 places, 1,001 and 7.5 s for 1,000, and over 5,000 and 38 s for 5,000 (test). The live list takes 1.7–2.1 s.
- **Root cause:** categories are fetched separately for each place. At about 6 ms each, the waiting adds up.
- **Impact now:** Explore, search, trip planning and the admin Locations page all pay it. Signed-in users pay it every time, because their list is never cached.
- **Fix:** load all categories together, using `selectinload`.
- **Expected improvement:** 2 questions instead of 378, and **0.05 s instead of 2.9 s** (test).
- **Complexity:** low. One line in each place.
- **Migration or server change:** none.

### P1-1. Admin Locations downloads full-size photos

- **Where:** `admin_dashboard/src/pages/Locations.tsx` (455, 526) and `ContentManager.tsx` (96, 354, 449, 521).
- **Evidence:** 57.1 MB of originals for 147 photos, against 1.9 MB of existing thumbnails.
- **Root cause:** the table uses the original photo, loads them all at once, and goes through an API redirect for each.
- **Impact now:** the page is slow and heavy for admins, and adds requests to the server.
- **Fix:** use the thumbnails, load photos only as they scroll into view, and show the table in pages. After approving or rejecting, update that one row instead of reloading the list.
- **Expected improvement:** about 97% less photo data.
- **Complexity:** low for thumbnails, medium for pages.
- **Migration or server change:** none.

### P1-2. The app waits for the server when it has a saved copy

- **Where:** `ApiCache.get` in the Flutter app, used by Explore (`explore_page.dart:655`), the trip wizard and the itinerary map.
- **Evidence:** after 2 minutes the saved list is used only if the network fails. Home and Saved already show the saved copy first.
- **Root cause:** Explore was never given the same "show saved, then refresh" step.
- **Impact now:** travellers wait for the whole places request each time they return to Explore.
- **Fix:** show the saved list straight away and refresh it in the background.
- **Expected improvement:** spots appear almost at once on every visit after the first. Not measured on a phone.
- **Complexity:** medium. New or removed spots must still update cleanly.
- **Migration or server change:** none, but it needs an app update.

### P1-3. The server is short of memory

- **Where:** the Oracle VM.
- **Evidence:** 956 MB of memory with 433 MB of swap in use. About 60 MB of each of the two backend workers is in swap. The firmware updater, `fwupd`, holds about 157 MB.
- **Root cause:** two workers and a service the VM does not need, on a small machine.
- **Impact now:** parts of the backend have to be read back from disk after a quiet spell. The delay this causes was not measured.
- **Fix:** turn off `fwupd`. Then go to one worker, but **only after P0-1 is fixed**, or one slow Home request would hold up more people.
- **Expected improvement:** up to about 157 MB back from `fwupd`, plus one worker's memory.
- **Complexity:** low.
- **Migration or server change:** a server setting. No upgrade.

### P2-1. Progress reloads every visit

- **Where:** `user_progress`, `backend/main.py:11254`.
- **Evidence:** about 200 questions and 1.4–1.6 s for someone with 188 visits while coins are being settled, and 5 questions otherwise (test).
- **Root cause:** saving the coins makes the server forget the visits it has just loaded, so it fetches each again.
- **Impact now:** slow only for active travellers, and only at those moments.
- **Fix:** note the visit details before saving the coins.
- **Expected improvement:** about 200 questions down to fewer than 10.
- **Complexity:** low.
- **Migration or server change:** none.

### P2-2. Connect asks about each person separately

- **Where:** `GET /api/connect/discover` (15422) and `/search` (15541). Matches and Likes have the same pattern in the code.
- **Evidence:** Discover made 379 questions in 3.2 s for about 95 people. Search made 98 (test).
- **Root cause:** each profile is built separately, and Discover builds all of them before keeping only some.
- **Impact now:** small with few people. It grows with the number of Connect users, not places.
- **Fix:** load the profile details together, and apply the limit first where the ordering allows.
- **Expected improvement:** about 10 questions instead of hundreds (estimate).
- **Complexity:** medium. The privacy, block and age rules must stay exactly as they are.
- **Migration or server change:** none.

### P2-3. The whole places list is sent, with full descriptions

- **Where:** `GET /api/app/places` (8544).
- **Evidence:** 305 KB now, 4.2 MB at 5,000 places and 8.5 MB at 10,000 before compression. Descriptions are 44% of it. A signed-in user's list is rebuilt even when nothing has changed.
- **Root cause:** one request serves the map, the cards and the detail view.
- **Impact now:** small. It becomes the next limit once P0-1 and P0-2 are fixed.
- **Fix:** first, share the cached list with signed-in users and add only their own pending spots. Later, offer a lighter list for the map and fetch a description when a spot is opened. Older apps keep today's full list.
- **Expected improvement:** signed-in requests become about as fast as today's cached ones (0.1 s). The lighter list is about 44% smaller.
- **Complexity:** low for sharing the cache, medium for the lighter list.
- **Migration or server change:** none. The lighter list needs an app update.

### P2-4. Adding a place loads every place

- **Where:** `save_app_place`, `backend/main.py:8675`.
- **Evidence:** seen in the code. It reads every place to enforce the 100 m spacing rule.
- **Root cause:** the distance is compared in Python rather than narrowed down by the database.
- **Impact now:** small. It grows with every place.
- **Fix:** load only places within a small box around the new one, using the existing position index. The rule stays the same.
- **Expected improvement:** a few rows read instead of all of them.
- **Complexity:** low.
- **Migration or server change:** none.

### P2-5. The dashboard re-reads whole tables

- **Where:** `/api/admin/analytics` (5593) every 20 s from `Analytics.tsx`, and `/api/admin/stats` (5512) every 15 s from `Dashboard.tsx`.
- **Evidence:** 34 and 13 questions per refresh (test). Analytics reads every sign-in and every visit ever recorded.
- **Root cause:** totals are counted in Python instead of by the database, and the page keeps refreshing.
- **Impact now:** small, and only while a dashboard is open.
- **Fix:** let the database count, keep the result for a minute, and stop refreshing when the tab is hidden.
- **Expected improvement:** the cost no longer grows with history.
- **Complexity:** medium.
- **Migration or server change:** none.

### P3-1. Home reads its settings one at a time

- **Where:** `get_app_home`, `backend/main.py:6391`.
- **Evidence:** 5 questions for 5 settings (test).
- **Root cause:** one lookup per setting.
- **Impact now:** about 25 ms.
- **Fix:** read them together.
- **Expected improvement:** about 25 ms less.
- **Complexity:** low.
- **Migration or server change:** none.

### P3-2. Admin users and coins have no pages

- **Where:** `/api/admin/users` (5893) and `/api/admin/coins` (5471).
- **Evidence:** both return every account (code).
- **Root cause:** written for a small number of accounts.
- **Impact now:** none noticeable.
- **Fix:** add pages, as the Support inbox already has.
- **Expected improvement:** steady speed as accounts grow.
- **Complexity:** medium.
- **Migration or server change:** none.

---

## Potential problems that still need testing

### T-1. Some requests can hold up all others on a worker

- **Where:** the `AccessGuard` and `OwnershipGuard` checks, and async routes such as `review_admin_place` (12511) and `connect_swipe` (15885).
- **Evidence:** code only. They wait for the database in a way that can pause the whole worker.
- **Root cause:** ordinary database calls inside async code.
- **Impact now:** unknown. Probably small with little traffic.
- **Fix:** run those calls in a separate thread.
- **Expected improvement:** to be measured, by timing a simple request while others run.
- **Complexity:** medium, because it touches sign-in checks.
- **Migration or server change:** none.

### T-2. Too many database connections

- **Where:** `create_engine`, `backend/main.py:157`.
- **Evidence:** default settings allow up to 30 connections across two workers. A note in `dev_sqlite.py` says the database pooler allows 15.
- **Root cause:** no limit is set in the code.
- **Impact now:** none seen in the logs. It could cause errors in a busy moment.
- **Fix:** set a limit that fits, once query 3 in the SQL file shows real use.
- **Expected improvement:** prevents errors rather than adding speed.
- **Complexity:** low.
- **Migration or server change:** a setting.

### T-3. Explore with thousands of places

- **Where:** `explore_page.dart`.
- **Evidence:** reading the list took 4 ms at 377 places, 43 ms at 5,000, 108 ms at 10,000 and 647 ms at 50,000 **on this PC**. Phones are slower. Markers are not grouped, and panning rebuilds the page.
- **Root cause:** the work happens on the thread that draws the screen.
- **Impact now:** probably none at 377 places. Not tested on a phone.
- **Fix:** group nearby markers, and read the list in the background.
- **Expected improvement:** to be measured on a phone.
- **Complexity:** medium.
- **Migration or server change:** none, but it needs an app update.

### T-4. Two small indexes

- **Where:** `login_events.created_at` and `places.status`.
- **Evidence:** neither has an index (code).
- **Root cause:** not needed at today's size.
- **Impact now:** almost none.
- **Fix:** add them only if queries 5 and 10 in the SQL file show a need.
- **Expected improvement:** tiny today.
- **Complexity:** low.
- **Migration or server change:** yes, two indexes.

---

## C. Root cause: why it slows as the database grows

Think of a shop assistant who, for each customer, walks to the stockroom once **for every item in the shop**. One customer is enough to keep them busy, and each new item makes every visit longer.

- **Places list:** each place adds one trip to the database, about 6 ms each way.
- **Home:** each place adds about 18 ms or more of border checking on the server.
- **Signed-in users** get no shared cache, so each of them triggers the whole job again.

The database answers each question quickly. The server is simply asking far too many of them.

---

## D. Recommended fixes, in your order

1. **Query optimisation:** load categories together (P0-2), and fix Progress (P2-1), Connect (P2-2) and adding a place (P2-4).
2. **Indexing:** nothing now. Decide on T-4 from the SQL results.
3. **API pagination and selective retrieval:** share the cached list with signed-in users, then a lighter list (P2-3).
4. **Flutter caching and lazy loading:** show the saved list first (P1-2). Group markers if a phone test shows a need (T-3).
5. **Images and thumbnails:** use the existing thumbnails in the dashboard (P1-1). The app already does.
6. **Backend processing:** the faster border check (P0-1). Then test T-1.
7. **Admin dashboard:** pages, and lighter statistics (P1-1, P2-5, P3-2).
8. **Server resources:** free memory on the current server (P1-3). No upgrade.

No paid services are needed.

---

## E. Implementation roadmap

| Phase | What | Fixes | Risk | Needs |
|---|---|---|---|---|
| **1. Critical** | Faster border check; load categories together | P0-1, P0-2 | Low | Backend deploy |
| **2. Database and API** | Shared cached list, Progress, Connect, adding a place, dashboard statistics, Home settings | P2-1, P2-2, P2-3 (first part), P2-4, P2-5, P3-1 | Low to medium | Backend and dashboard deploy |
| **3. Flutter and images** | Saved list first, lighter list, dashboard thumbnails and pages, marker grouping if needed | P1-1, P1-2, P2-3 (second part), P3-2, T-3 | Medium | Dashboard deploy and app update |
| **4. Infrastructure** | Turn off `fwupd`, one worker, connection limit, test T-1, indexes if needed | P1-3, T-1, T-2, T-4 | Low | Server settings |

**I recommend approving Phase 1 on its own first.** It fixes the two biggest problems for people using today's app, and can be undone by redeploying the previous version.

---

## F. Performance testing plan

**Before and after each phase**, run the same tests and compare them with the tables above:

1. **Growth test on this PC** at 1,000, 5,000, 10,000 and, where practical, 50,000 places, using [scripts/perf_scale.py](scripts/perf_scale.py). It uses a temporary database and never touches production.
2. **Every read request** with [scripts/perf_sweep.py](scripts/perf_sweep.py), to catch any other request whose question count grows.
3. **Live timings:** Home with and without a location, and the places list, at least five times each.
4. **Same answers:** the places list, the top five and area search must return exactly the same content as before.
5. **Production database:** run [prod-queries.sql](prod-queries.sql) before Phase 1 and a week after.
6. **On a phone,** in Phase 3: time to first spot on Explore, smoothness while panning, and memory.

**Targets**

| Measure | Today | After Phase 1 | After Phase 2 |
|---|---|---|---|
| Home with a location | 6.6–8.8 s | under 0.5 s | under 0.5 s |
| Places list, first request | 1.7–2.1 s | under 0.5 s | under 0.5 s |
| Database questions for the places list | 378 | 5 or fewer | 5 or fewer |
| Places list at 5,000 places, signed in | 22–27 s (estimate) | under 3 s | under 1 s once cached |

An automatic test will also check that the number of database questions no longer grows with each place (one extra per 500 places is expected), so this cannot quietly return.
