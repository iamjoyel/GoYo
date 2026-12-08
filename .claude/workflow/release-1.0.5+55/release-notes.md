# GoYo 1.0.5 (55): release notes

## Google Play: "What's new" (en-GB, under 500 characters)

```
What's new in GoYo 1.0.5

• Explore scrolls and moves smoothly again, even with hundreds of spots on the map.
• Press and hold a tab at the bottom of the screen to refresh that page (on Explore, it also takes you back to the top of the list).
• Cleaner map pins where spots sit close together.
```

## App Store: "What's New in This Version"

```
What's new in GoYo 1.0.5

• Explore scrolls and moves smoothly again, even with hundreds of spots on the map.
• Press and hold a tab at the bottom of the screen to refresh that page (on Explore, it also takes you back to the top of the list).
• Cleaner map pins where spots sit close together.
```

## What each line is based on (checked against main at c2a17a5)

| Line | Source |
|---|---|
| Explore scrolls and moves smoothly | #135. On a OnePlus Nord the list went from 15 to 55–57 fps, dragging the list open from 16 to 55, and moving the map from 21 to 57 |
| Hold a tab to refresh | #136. Home, Explore, Profile and Connect's Chats reload as a pull does; Discover deals a fresh deck. #137: on Explore the list first scrolls back to its first place and the sheet comes down so the map shows, then it refreshes |
| Cleaner map pins | #135. A pin almost hidden under another that looks the same is left out, so stacked pin shadows no longer form dark smudges. Zooming in brings it back |

## Deliberately not claimed

- **Smoothness numbers or "faster on every phone".** The frame rates were measured on one Android phone, the owner's OnePlus Nord. They were not measured on an iPhone or a tablet.
- **Hold to refresh on an iPhone.** The code is the same on both platforms, but it has only been tried on the OnePlus.
- **Encryption.** Nothing about end-to-end encryption or certificate pinning (house rule).

## What upgrading travellers may notice

- **The nav bar looks the same.** A quick tap still switches tabs, and press-and-slide still drags the bubble. Holding a tab still for half a second gives a firm tick, and letting go reloads that page. On Explore, the list first goes back to the top and the map comes back into view.
- **Fewer pins where spots crowd together** until you zoom in. Saved, pending and filtered-out pins are never hidden.
- **Nothing on the phone is changed or cleared.** There is no server change in this release.

## Bundle checks (compared with 1.0.4 (53))

- **Built:** 5 December from main at c2a17a5 (iamjoyel/GoYo#137 merged), which is pushed. The analyzer was clean and all 1,722 app tests passed inside `scripts/build-release.sh`.
- **Signing:** the same upload key as 53 (SHA-1 `9A:0C…60:8A`).
- **Permissions, hardware features and `<queries>`:** identical to 53. Nothing was added or removed, and no feature is marked required.
- **Size:** 75.4 MB, about the same as 53. There are no new native libraries.
- **16 KB alignment:** all 12 of the 64-bit native libraries are aligned.
- **SHA-256:** `46c3092f9215d7db294735e239e09368a9b7c8fd848aed8d121c5206d4496366`

## Before you upload (the owner's steps)

1. **Play Console:** upload `release-symbols/1.0.5+55/app-release-1.0.5+55.aab` and paste the Play notes above. Its SHA-256 starts `46c3092f`. Do not upload the earlier 54 bundle (SHA `80da0094`): it lacks the Explore change. If 54 is already in Play, 55 simply replaces it.
2. **Crash symbols:** archive `release-symbols/1.0.5+55/` off this machine. It is gitignored, and crash reports for this build can't be read without it.
3. **iOS, if you want it there too:** run Codemagic on `main` (c2a17a5 or later) for 1.0.5 (55), then create App Store version 1.0.5. Nothing needs changing in Xcode. In TestFlight, try holding a tab, because hold-to-refresh hasn't been seen on an iPhone.
