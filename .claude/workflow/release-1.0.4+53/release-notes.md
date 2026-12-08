# GoYo 1.0.4 (53) — release notes

## Google Play — "What's new" (en-GB, under 500 characters)

```
What's new in GoYo 1.0.4

• See travellers' photos full screen. Tap a photo on a spot, then swipe and zoom.
• Add several photos at once, up to 3 per spot.
• New photos are checked for adult content before other travellers see them on a spot.
• Seen a photo that's wrong or inappropriate? Report it and tell us why.
• Places show sooner on a slow connection.
• Fixes and improvements.
```

## App Store — "What's New in This Version"

```
What's new in GoYo 1.0.4

• See travellers' photos full screen. Tap a photo on a spot, then swipe and zoom.
• Add several photos at once, up to 3 per spot.
• New photos are checked for adult content before other travellers see them on a spot.
• Seen a photo that's wrong or inappropriate? Report it and tell us why.
• Places show sooner on a slow connection.
• Fixes and improvements.
```

## What each line is based on (checked against main at 151d26f)

| Line | Source |
|---|---|
| Full-screen photos, swipe and zoom | #124 |
| Several photos at once, up to 3 per spot | #125 (the picker offers only the places left; the server enforces the limit) |
| Checked for adult content | #125 (the server checks every spot photo; one it can't judge waits for an admin) |
| Report a photo and say why | #132 (six reasons, signed-in travellers; you reply from the admin panel) |
| Places show sooner on a slow connection | #134 (Explore, the trip wizard and the trip map show the list already on the phone while a new one loads; not timed on a phone) |
| Fixes and improvements | #112, #114, #119, #121 |

## Deliberately not claimed
- **"Checked on your phone."** True on Android. The iPhone build setting it needs is now in the project (8495250), but the check hasn't been seen running on an iPhone yet.
- **Violence or hate.** The automatic check covers nudity and sexual content only. Other problems rely on reports.
- **Encryption.** Nothing about end-to-end encryption or certificate pinning (house rule).

## What upgrading travellers may notice
- **Old Nearby (offline chat) history disappears.** History is now kept per account, and the old files can't be matched safely, so they aren't carried over.
- **A larger download.** The bundle grew from 50 MB to 75 MB because of the photo check. Each phone downloads only its own part of that.

## The permissions fix in this build
The first 1.0.4 bundle asked for three Android permissions that GoYo doesn't use, including phone state ("make and manage phone calls"). A photo-check library added them. They're removed, and a test keeps them out. This bundle asks for exactly the same permissions as 1.0.3 (52).

## Before you upload (the owner's steps)
1. **Play Console:** upload `release-symbols/1.0.4+53/app-release-1.0.4+53.aab` and paste the Play notes above. Its SHA-256 starts `bcf8efee`. This is the bundle rebuilt on 4 December from 151d26f. The one from 3 December (`d2701d8c`) was never uploaded; don't use it.
2. **Crash symbols:** archive `release-symbols/1.0.4+53/` off this machine. It's gitignored, and crash reports for this build can't be read without it.
3. **Try it on a phone first.** An internal-testing release is enough: add a spot photo, open one full screen and report one. The report flow hasn't been tried on a real phone.
4. **iOS:** run Codemagic on `main` (151d26f or later) for 1.0.4 (53), then create App Store version 1.0.4. Nothing needs changing in Xcode. In TestFlight, add a spot photo before you submit: this is the first iPhone build with the photo check.
