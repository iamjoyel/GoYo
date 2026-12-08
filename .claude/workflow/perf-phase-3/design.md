# Performance Phase 3: app and images

Fixes P1-1, P1-2 and P3-2 from the 2026-12-04 audit. P2-3 (second part) and T-3 were looked at and left out, for the reasons below.

## What changed

- **App, saved places first (P1-2).** Explore, the trip wizard and the trip map show the places list already on the phone while a new one is fetched. Before, a list more than 2 minutes old was used only if the server could not be reached. `ApiCache.get` has a new `onExpired` callback for this; a forced refresh never uses it.
- **Dashboard photos (P1-1).** Locations and Content Manager lists use the stored thumbnails and load them on scroll, with the original as a fallback. Locations shows 25 places a page. Approving or rejecting a place updates that place only.
- **Users and coins pages (P3-2).** The server sends one page at a time (8 users, 50 wallets). Search and the coin totals still cover everyone.

## Compatibility

- The two admin routes answer as before unless a page is asked for.
- The new dashboard also works with the server from before this change: both lists load in full, but search and pages do nothing until the backend is deployed. So deploy the backend soon after merging.

## Left out

- **Lighter places list (P2-3, second part).** Without descriptions the list is 17 KB compressed instead of 66 KB. But the app reads descriptions from that saved list, so travellers with no signal would lose them. An unchanged list already costs no download once Phase 2 is deployed.
- **Grouping map markers (T-3).** The plan was to add it only if a phone test showed a need. No phone was connected, so nothing was measured.

## Measured

Local dashboard with 1,000 made-up places: opening Locations fetched 14 thumbnails. The 30 test photos are 39 MB as originals and 0.5 MB as thumbnails. Not measured on a phone or against production.
