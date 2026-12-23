# Explore: every place as its own marker from zoom 12 — review

## Findings

| Severity | Finding | Outcome |
|---|---|---|
| Major | A spot of the traveller's own that awaits review could lie unseen under a neighbour's pin | Fixed 318f631, with a test |
| Major | A lone spot a filter hides was drawn in both layers during the change, so it darkened and snapped back | Fixed f367eb6, with a test |
| Major | On the phone the change doubled the GPU's time and held its first frame for about 35-50 ms | Fixed 6470e0f and 5b0e152 (pins as pictures, built over three frames) |

## On the phone (OnePlus Nord, profile builds, signed-out test app)

The phone ran at 60 Hz, so a frame has 16.7 ms.

**Counts,** against the 3,647 live places in the same view: exact at every zoom from 12
in, and no bubble there. London 64 / 19 / 5 at zoom 12 / 14 / 16, Birmingham 76 / 26 / 1,
Oxford 40 / 32 / 19. At the opening view the bubbles add up to 3,647. At 11 they differ from
the places in view by up to 6: a bubble on the edge counts spots just past it.
With 10,000 made-up places: 10,000 in the bubbles, 31 of 31 at zoom 12.

**Frames,** median build / median GPU in ms, and pauses over 34 ms:

| | Build 57 | This branch |
|---|---|---|
| Pan, zoom 9 bubbles | 5.5 / 4.4, none | 7.8 / 7.5, none |
| Pan, zoom 12 Birmingham | 6.8 / 7.3, none | 4.7 / 6.2, none |
| Pan, zoom 12 London | 7.9 / 7.1, one | 7.7 / 7.9, none |
| Zoom back and forth, 11.4 to 12.6 | 6.8 / 6.6, one | 8.1 / 9.0, none |
| Slowest frame of the change itself | 15-20 | 13-26 |

Runs of the same build differ by 2-3 ms. The zoom 9 pan, three times back to back on each
build, read 7.2-9.3 / 8.1-8.2 on build 57 and 8.3-8.7 / 7.7 on this branch: no difference.
Zooming across 12 does cost more than before, about 2 ms of GPU time. Graphics memory after the same runs: 152 MB on
build 57, 172 MB on this branch.

**Not checked:** a real two-finger pinch, a filter's frame times, iOS.

## At zoom 11 (the same day, after the owner tried 12)

The sections above were measured at 12. Moved to 11, against 3,769 live places: London 100,
Birmingham 85, Oxford 53 and Edinburgh 53 pins, each exactly the places in view, and 3,769 in
the opening view's bubbles. Both builds back to back, no finger on the phone:

| | Build 57 | Pins from 11 |
|---|---|---|
| Pan, zoom 11 London | 59.5 fps, no pause over 34 ms | 56.2 fps, none |
| Pan, zoom 11 Birmingham | 59.7 fps, none | 56.3 fps, one |
| Zoom back and forth, 10.4 to 11.6 | 57.5 fps, two | 53.2 fps, two |
| The change itself, 8 times | longest pause 31-35 ms | 33-34 ms in five, 50 ms in three |
| Graphics memory | 157 MB | 196 MB |

Building the pins over five frames instead of three showed no gain (that run had touches in
it, so it is no proof either way), and was put back.

Tests with the pins from 11: analyzer clean, 2,384 passed, none failed.

## How it differs from the design

- A long press, and a screen reader's tap, open the very pin they are on. Only a
  finger's tap lists the spots whose pin heads it touches.
- See "Changed while building" in design.md for the pins and the transition.

## Tests on the final code (5b0e152)

Analyzer clean. The suite ran in two halves: 2,383 passed, 1 failed (baseline 2,370, none
failed). The failure, "two fingers lifting together still let go" in `globe_view_test.dart`,
is an older mistake in that test: it fixes a pointer id at 2, which clashes with the
automatic ids when no test in the file ran before it, as happens in a split run. Alone it
fails on main too; its whole file passes, six times of six. Left as it is.
