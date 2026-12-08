# Photo credits

Every photograph on the site is used under the
[Unsplash License](https://unsplash.com/license): free for commercial use, no
attribution required. It is credited here anyway, and so the originals can be
fetched again. Selected by Joyel on 2026-09-26.

The public credits are on the site's own page, goyonders.com/credits, which
renders `CREDITS.md`. Swap a photo here and change its row there too.

| File (`public/photos/`) | Where it appears | Photographer | Source |
|---|---|---|---|
| `hero-*` | Home hero | yelr | https://unsplash.com/photos/JtcT0Mjsfv4 |
| `saved-*` | Home, "Your trips, remembered" card | Peyman Shojaei | https://unsplash.com/photos/9teiSjD2gR8 |
| `about-*` | About page header | Stuart Hay | https://unsplash.com/photos/y8oMx-xNP9o |
| `howto-*` | How it works page header | Liliana Lin | https://unsplash.com/photos/2_ks5zq_tv0 |

## Rebuilding

1. Download each original at 3200px wide into `assets-src/photos/<name>.jpg`, for
   example `https://images.unsplash.com/photo-1674509155915-8b10acbe729d?w=3200&q=90&fm=jpg`
   for `hero`. The other originals are `photo-1789043550893-ac2142339a23` (saved),
   `photo-1597503808371-090058f708ed` (about) and `photo-1549123003-d5c752519c7e`
   (howto).
2. Run `node scripts/optimize-images.mjs`. The portrait crop focus for each photo
   is set in `FOCUS` in that script.

App screens in `public/screens/`, all with their status bars cropped off:

- `explore`, `itinerary`, `checkin`: the Play listing screenshots in the repo
  root (`goyo_screenshot_*.png`), cropped to the device screen.
- `connect`: captured from the test phone (1.0.0+40) with the app in light mode,
  showing a demo profile Joyel controls.
- `explore-dark`: Joyel's own screenshot of Explore in dark mode.

Category art in `public/categories/` comes from `flutter_app/assets/categories/3.0x/`.
