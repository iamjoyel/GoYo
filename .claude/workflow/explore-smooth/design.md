# Explore: smooth scrolling

The owner reported lag on Explore after updating to 1.0.4 (53). Measured on their OnePlus Nord (60 Hz), with a profile build beside the Play app.

| Gesture | Before | After |
|---|---|---|
| Scrolling the list | 15 fps | 55-57 fps |
| Dragging the list open | 16 fps | 55 fps |
| Moving the map | 21 fps | 57 fps |

Home, a simpler page, reaches 56 fps on the same phone.

## Causes and fixes

- **The whole map was drawn under the open list, every frame.** `UnderSheet` clips it to what the list leaves in view.
- **Every spot had its own pin, though hundreds sit on one point when zoomed out.** `topmostPins` leaves out a pin within 10 px of a later one that looks the same. Saved, pending and filtered-out pins never hide each other.
- **Every frame of a pan rebuilt the page.** Only the pins listen to the camera now (`_pinView`).
- **Each photo card was clipped to its corners twice.** Once is enough.

## Tried and left out

- Shadows drawn only outside their card or sheet: no measurable gain.
- The navigation bar's glass blur costs about 2-3 fps. The bar is not ours to change.

## Side effect

After a city search the map lands a little closer in. The old page was probably still closing the keyboard when it framed the city; not proven.
