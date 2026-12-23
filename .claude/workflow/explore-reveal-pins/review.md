# Explore: every place as its own marker from zoom 12 — review

## Tests

| When | Analyzer | App suite |
|---|---|---|
| Baseline, main 7afb595 | clean | 2,370 passed |
| 2b8fee6, engine + Explore + transition | clean | 2,375 passed |

## Findings

| Severity | Finding | Outcome |
|---|---|---|
| Major | A spot of the traveller's own that awaits review could lie unseen under a neighbour's pin | Fixed 318f631, with a test |
| Major | A lone spot a filter hides was drawn in both layers during the change, so it darkened and snapped back | Fixed f367eb6, with a test |

## How it differs from the design

- A long press, and a screen reader's tap, open the very pin they are on. Only a
  finger's tap lists the spots whose pin heads it touches.
- The bubbles fade one by one rather than as a layer, because a spot that stands
  alone shares their layer and must not blink. There are few of them on a screen.
