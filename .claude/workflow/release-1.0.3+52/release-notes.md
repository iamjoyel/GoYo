# GoYo 1.0.3 (52) — release notes

## Google Play — "What's new" (en-GB, under 500 characters)

```
What's new in GoYo 1.0.3

• Share the spots you've visited. Once you've completed a spot, tap Share to send it on WhatsApp, Messages and more. Friends get a link with the spot's photo and name.
• Edit your visit photos. Replace or delete the photos you've added to a spot, up to 3 per spot.
• Your sign-in is now kept in your phone's secure storage.
• Fixes and improvements.
```

## App Store — "What's New in This Version"

```
What's new in GoYo 1.0.3

• Share the spots you've visited. Once you've completed a spot, tap Share to send it on WhatsApp, Messages and more. Friends get a link with the spot's photo and name.
• Edit your visit photos. Replace or delete the photos you've added to a spot, up to 3 per spot.
• Your sign-in is now kept in your iPhone's secure storage.
• Fixes and improvements.
```

## What each line is based on (checked against main at fe6fb1f)

| Line | Source |
|---|---|
| Share after completing a spot, link with photo and name | #104 (`/p/<token>` share page with Open Graph tags; the Share button shows only for completed spots) |
| Replace or delete, up to 3 per spot | #103 (owner-only replace and delete; a 3-photo limit enforced on the server) |
| Sign-in in secure storage | #98 (the session token moved from preferences to the Android Keystore / iOS Keychain) |
| Fixes and improvements | backend fixes already live for every version (#91–#96, #99, #102, retention); #97 is CI-only |

## Deliberately not claimed
- **"Opens straight in GoYo."**
  - **Android:** this build carries the verified App Link, and `assetlinks.json` is live with both signing keys, so tapping a link should open the spot in the app. But that hasn't been seen on a phone with a Play-installed build yet.
  - **iPhone:** links open the web page, not the app, until you enable Associated Domains for the App ID, re-download the Codemagic provisioning profile, and set `GOYO_IOS_TEAM_ID` on the server. Add "Links open the spot in GoYo" to the App Store notes only after that's done.
- **Encryption.** Nothing about end-to-end encryption or certificate pinning (house rule).

## Why 52, not 51
Play Console refused 51: the photo-crop screen's portrait lock made a portrait screen a *required* hardware feature, hiding GoYo from tablets, desktops and Android XR. 52 declares it optional (fe6fb1f). Nothing a traveller sees changes, so the notes are the same. In Play Console, discard the draft release holding 51 and create the release with 52.

## Before you upload (the owner's steps)
1. **Play Console:** upload `release-symbols/1.0.3+52/app-release-1.0.3+52.aab` to the track you use, and paste the Play notes above.
2. **Crash symbols:** archive `release-symbols/1.0.3+52/` off this machine. It's gitignored, and crash reports for this build can't be read without it.
3. **iOS:** first complete the Associated Domains steps above if you want in-app links on iPhone. Then run Codemagic for 1.0.3 (52) and create App Store version 1.0.3.
4. **Recommended:** #98 moves the stored sign-in on first launch. Its upgrade path is tested in CI but hasn't been tried on a real phone. An internal-testing or closed-track rollout first, opening the app once while signed in, confirms nobody is signed out by the upgrade.
