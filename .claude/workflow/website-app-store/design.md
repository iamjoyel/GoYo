# Website: App Store links — design

## Problem

GoYo passed App Review on 2026-11-06 and is live on the App Store. Checked the same day:
`https://apps.apple.com/app/id6825384223` returns 200 and redirects to
`apps.apple.com/us/app/goyo-travel-explore/id6825384223`. Its title is **"GoYo: Travel & Explore"**
(page title "GoYo: Travel & Explore App - App Store"). The listing is free, rated 4+, in Travel,
needs iOS 15.0 and runs on iPhone and iPad ("iosUniversal", with iPad screenshots). The seller is
JOYEL FRANCIS, and the version is 1.0.0.

The website was written when only Android existed. Its messages to an iPhone visitor are now wrong:

- Five places show "On iPhone? The iOS version is on its way." (`IosNote`): the hero, the
  download section, About, How it works, and the computer QR card.
- The FAQ says "Not yet ... it isn't on the App Store yet."
- The chat bot says "on its way" three times, and "Apple sign-in comes with the iPhone version".
- The JSON-LD, two meta descriptions and the share card say Android or Google Play only.
- Every "Get the app" button sends an iPhone to Google Play.

## Approach

**One source of truth for both stores, in `StoreBadges.jsx`.**

- `APP_STORE_URL = 'https://apps.apple.com/app/id6825384223'` sits beside `PLAY_STORE_URL`. It
  has no storefront in the path, so each visitor lands in their own country's store. A
  `STORES` list (App Store first) holds each store's URL, name, device line and QR file. Both
  QR cards render from that list.
- `AppStoreBadge`: Apple's official black "Download on the App Store" badge (en-us SVG), linked to
  `APP_STORE_URL`. `StoreBadges` renders `AppStoreBadge` and then `PlayBadge`. `IosNote` and its
  CSS are deleted.
- `PlayLink` becomes `StoreLink({ store })`. `store` is `'app-store'`, `'play'`, or omitted for
  the nav and footer "Get the app".
  - **A phone or tablet, or a visitor without JavaScript:** a store badge is a plain link to its
    store. "Get the app" goes to the visitor's own store: the App Store on iPhone and iPad,
    Google Play on Android. It goes to `/#download` (both badges) before hydration and on
    devices it can't identify.
  - **A computer:** a fine pointer, and not iOS or Android. Any of these buttons raises the
    `InstallQr` card.
  - **An iPad with a trackpad** matches the "computer" media query, so the user-agent check
    keeps it on the iOS path. Without that check, it would be shown a QR code it can't use.
- `lib/platform.js` holds `devicePlatform(navigator)`, which returns `'ios'`, `'android'` or
  `'other'`. iPadOS 13+ reports "Macintosh", so it counts as iOS when `maxTouchPoints > 1`.
  The function is unit-tested.
- **`InstallQr`** shows two labelled codes side by side, App Store first: "iPhone and iPad" and
  "Android". Below them are two links, "Open the App Store here" and "Open Google Play here". The
  card widens from 300 to about 340 px. The static QR card next to the boarding pass shows the
  same two codes. `public/badges/app-store-qr.svg` is generated once, with the tool and colours
  that made `google-play-qr.svg` (`npx qrcode@1.5.4`, navy on white).

**Apple's marketing guidelines, and how the site meets them** (read 2026-11-06 at
developer.apple.com/app-store/marketing/guidelines):

| Rule | How the site meets it |
|---|---|
| Use the preferred black badge whenever another store's badge appears | Black badge, unaltered, from Apple's Marketing Tools |
| Put the App Store badge first in the lineup | Everywhere |
| List Apple products first in copy | "Free on iPhone and Android" |
| Clear space of at least ¼ of the badge height; at least 40 px tall on screen | Badges are 48 px tall on phones and 56 px from 640 px, the same height as Google's. The gap is 16 px, at least ¼ of 56 |
| Don't modify, angle or animate the badge | The badge never tilts, and it gets no press scale. Google's badge keeps its own press scale, as it does today. Page-level reveals (a straight slide) still move whole sections |
| One badge per layout, subordinate to the main message | One App Store badge per section (hero, download, each page's CTA), never larger than the headline |
| Credit lines wherever legal notices are | The footer gets "Apple, the Apple logo, iPhone and iPad are trademarks of Apple Inc., registered in the U.S. and other countries. App Store is a service mark of Apple Inc., registered in the U.S. and other countries." It sits beside the existing Google line, with no ™ symbols, because the site is international |

**The boarding pass tilts.** It tips in on scroll (rotateX 16° to 0°) and leans toward the
pointer by up to 6°. Apple forbids angling its badge, so the badges can't stay on a pass that
tilts. My recommendation: move the badges off the pass, flat, directly under it, and keep the
pass's motion. (The alternative is to keep them on the pass and stop it tilting; see the
question.)

**Copy.** Every claim is checked against the App Store listing, the Play listing and the code
(`flutter_app/lib/login_page.dart`: Android offers Google sign-in; iOS offers Google and Sign in
with Apple). There are no em-dashes in visible copy, and Connect chat is never called
end-to-end.

- FAQ "Is GoYo on iPhone?": "Yes. GoYo is free on the App Store for iPhone and iPad, and on
  Google Play for Android. On iPhone and iPad you can sign in with Apple or Google; on Android,
  with Google." The FAQ JSON-LD in `faq.html` is updated with it.
- Bot (`botBrain.js`):
  - price: "...Get it on the App Store for iPhone and iPad, or on Google Play for Android."
  - download: both stores, and "scan the QR code for your phone".
  - account: "Sign in with Google, or with Apple on iPhone and iPad, with no password to
    remember."
  - about: "Free on iPhone and Android."
  - The download keys gain `ipad` and `apple store`.
- Download sub, About and How it works: "Free on iPhone and Android."
- `index.html` and `about.html` meta descriptions: "Free on iPhone and Android."
- JSON-LD `MobileApplication`: `operatingSystem: "iOS, Android"`, and `installUrl` and
  `downloadUrl` become `[APP_STORE_URL, PLAY_STORE_URL]`. It still claims no rating.
- **Share card** (`scripts/social-card.html`): "Free on Google Play" becomes "Free on iPhone and
  Android". The card is re-rendered with `scripts/social-card.mjs`, and `og:image:alt` is
  updated on the four pages that use it.

Alternatives rejected:
- **A smart `/get` redirect page behind one QR code.** It is a new route and page, and it
  sniffs on the server.
- **Showing only the visitor's own store's badge.** It hides the other store, and the badge row
  jumps at hydration.
- **The 336 MB artwork zip.** One badge SVG is all the site needs.

## Scope

In scope:
- Everything listed above.
- `StoreBadges.test.js`, `seo.test.js` and `faq.test.js` updates, plus new `botBrain.test.js`,
  `platform.test.js` and an SSR render test of `StoreBadges`.

Out of scope:
- The Play and App Store listing text.
- App Store campaign parameters (`itscg`/`itsct`). The task gave the plain id link, and adding
  attribution is the owner's call.
- Apple product images or bezels.
- `Features.jsx`. It offers no store link today; there is nothing to change.
- Any deploy (Cloudflare builds on merge).

## Touched surfaces

Website only (`GoYo website/frontend`):
- `src/components`: `StoreBadges.jsx`, `StoreBadges.test.js`, `InstallQr.jsx`, `Download.jsx`,
  `Hero.jsx`, `Nav.jsx`, `Footer.jsx`.
- `src/pages`: `AboutPage.jsx`, `HowItWorksPage.jsx`.
- `src/lib`: `faq.js`, `faq.test.js`, `botBrain.js`, `seo.test.js`, new `platform.js` and
  `platform.test.js`, new `botBrain.test.js`.
- `src/styles/index.css`: the badge pair, the QR cards, and removing `.ios-note`.
- Pages and assets: `index.html`, `about.html`, `faq.html`, and the `og:image:alt` of
  `how-it-works.html`; `scripts/social-card.html`; `public/og/goyo-card.jpg`; new
  `public/badges/app-store.svg` and `public/badges/app-store-qr.svg`.

## Data & API changes

None. No backend, app or admin changes.

## Risks & unknowns

- **The badge is fetched from Apple's toolbox URL**
  (`toolbox.marketingtools.apple.com/api/v2/badges/download-on-the-app-store/black/en-us`). That
  is a download, so it needs the owner's yes first. It is self-hosted, never hot-linked.
- **A user-agent check can misread odd browsers.** The fallback is `/#download`, which shows
  both badges, so a miss costs one tap.
- **Two QR codes in one card.** A visitor could scan the wrong one. The labels say "iPhone and
  iPad" and "Android", and each store's own page names the store.
- **Apple's "one badge per layout" on a long page.** The home page shows the badge twice, in
  the hero and in the download section, as it already does with Google's. I read each section
  as its own layout.
