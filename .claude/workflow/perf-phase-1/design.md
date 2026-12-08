# Performance Phase 1: design

Approved by the owner on 2026-12-04 from the performance audit. Backend only: no migration, no response change, no new dependency.

## Problem

GoYo slows down as places are added. Two requests do work for every place each time:

- **Home with a location** tests every spot in the country against the country's whole border (6.6–8.8 s live).
- **Every places list** asks the database for categories one place at a time (378 queries for 377 places).

## Approach

1. **Border check.** Group each border's edges by latitude once, and test a point only against the edges at its own latitude. The answers are identical. All four features that use `point_in_area` gain.
   - *Rejected: numpy*, which the audit benchmarked. The backend loads it only when a photo is checked, because the server is short of memory. This version needs no import and is faster per point.
   - Home also tests the best-rated spots first and stops at five.
2. **Categories.** Load them in one extra query (`selectinload`) wherever a list of places reads them.
   - `Place.categories` gets an explicit order by id. The order was left to the database before. All 71 live places with several categories already came out in id order, and the Saved page shows the first one, so this keeps what people see today.

## Out of scope

Sharing the cached list with signed-in users, Connect, Progress and the rest of Phase 2.

## Tests

- `test_place_list_queries.py`: the number of queries does not grow with the number of places, for each list.
- `test_area_border.py`: the new border check agrees with the plain one on random shapes, holes, islands and exact edge latitudes, and looks at few edges.
