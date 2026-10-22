# Sign-in: Hide My Email guidance and light/dark fixes — review

`/code-review high` on `main...fix/signin-relay-theme` (commit 7039e4f).

| Severity | Finding | Outcome |
|---|---|---|
| Major | `login_page.dart` panel: the relay-steps notice overflows a non-scrolling panel on an iPhone SE at 130% text (460 px, reproduced in a test) | Fixed in 3e9bde9: panel capped at 80% of the screen and scrolls inside; provider labels wrap |
| Minor | Apple logo sat centred, not lifted as the plugin's own button lifts it | Fixed: 2 px lift. Still unseen on a real iPhone |
| Minor | The Android nav bar kept `GoYo.ground` under the `floatSurface` panel (a strip on Android 14 and below with 3-button navigation) | Fixed: the region gives the nav bar the panel's colour |
| Nit | VoiceOver reads each "→" in the steps as "right arrow" | Skipped: understandable, and a second copy of the text would drift |
| Nit | Copy says "iPhone" though iPad reaches the flow too | Skipped: the approved copy; the iPad path is the same |
| Nit | The test copies the nav bar's 0.26 / 0.62 alphas | No change: the bar is hash-locked, so a change already forces a test update |

Zero critical findings.
