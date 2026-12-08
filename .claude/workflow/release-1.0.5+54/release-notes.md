# GoYo 1.0.5 (54): release notes

## Google Play: "What's new" (en-GB, under 500 characters)

```
What's new in GoYo 1.0.5

• Explore scrolls and moves smoothly again, even with hundreds of spots on the map.
• Press and hold a tab at the bottom of the screen to refresh that page.
• Cleaner map pins where spots sit close together.
```

## App Store: "What's New in This Version"

```
What's new in GoYo 1.0.5

• Explore scrolls and moves smoothly again, even with hundreds of spots on the map.
• Press and hold a tab at the bottom of the screen to refresh that page.
• Cleaner map pins where spots sit close together.
```

## What each line is based on (checked against main at e10f4a1)

| Line | Source |
|---|---|
| Explore scrolls and moves smoothly | #135. On a OnePlus Nord the list went from 15 to 55–57 fps, dragging the list open from 16 to 55, and moving the map from 21 to 57 |
| Hold a tab to refresh | #136. Home, Explore, Profile and Connect's Chats reload as a pull does; Discover deals a fresh deck |
| Cleaner map pins | #135. A pin almost hidden under another that looks the same is left out, so stacked pin shadows no longer form dark smudges. Zooming in brings it back |

## Deliberately not claimed

- **Smoothness numbers or "faster on every phone".** The frame rates were measured on one Android phone, the owner's OnePlus Nord. They were not measured on an iPhone or a tablet.
- **Hold to refresh on an iPhone.** The code is the same on both platforms, but it has only been tried on the OnePlus.
- **Encryption.** Nothing about end-to-end encryption or certificate pinning (house rule).

## What upgrading travellers may notice

- **The nav bar looks the same.** A quick tap still switches tabs, and press-and-slide still drags the bubble. Holding a tab still for half a second gives a firm tick, and letting go reloads that page.
- **Fewer pins where spots crowd together** until you zoom in. Saved, pending and filtered-out pins are never hidden.
- **Nothing on the phone is changed or cleared.** There is no server change in this release.

## Bundle checks (compared with 1.0.4 (53))

- **Built:** 5 December from main at e10f4a1, which is pushed. The analyzer was clean and all 1,718 app tests passed inside `scripts/build-release.sh`.
- **Signing:** the same upload key as 53 (SHA-1 `9A:0C…60:8A`).
- **Permissions, hardware features and `<queries>`:** identical to 53. Nothing was added or removed, and no feature is marked required.
- **Size:** 75.4 MB, about the same as 53. There are no new native libraries.
- **16 KB alignment:** all 12 of the 64-bit native libraries are aligned.
- **SHA-256:** `80da0094b257a31f99f0bbb7610f7271f9491971500b14f23871eeca9e38910f`

## Before you upload (the owner's steps)

1. **Play Console:** upload `release-symbols/1.0.5+54/app-release-1.0.5+54.aab` and paste the Play notes above. Its SHA-256 starts `80da0094`.
2. **Crash symbols:** archive `release-symbols/1.0.5+54/` off this machine. It is gitignored, and crash reports for this build can't be read without it.
3. **iOS, if you want it there too:** run Codemagic on `main` (e10f4a1 or later) for 1.0.5 (54), then create App Store version 1.0.5. Nothing needs changing in Xcode. In TestFlight, try holding a tab, because hold-to-refresh hasn't been seen on an iPhone.
