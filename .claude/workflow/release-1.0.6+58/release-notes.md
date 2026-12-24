# GoYo 1.0.6 (58): release notes

## Google Play: "What's new" (en-GB, under 500 characters)

```
What's new in GoYo 1.0.6

• Group chat: create a group, invite people you've connected with, and plan together.
• Share a trip in a chat, or send a link to it through WhatsApp and other apps. You choose who can open it.
• Save a trip that someone shares with you.
• Mute any chat for 8 hours, a week, or until you turn it back on.
• On Explore, every place now shows its own photo as you zoom in.
```

## App Store: "What's New in This Version"

```
What's new in GoYo 1.0.6

• Group chat: create a group, invite people you've connected with, and plan together.
• Share a trip in a chat, or send a link to it through your other apps. You choose who can open it.
• Save a trip that someone shares with you.
• Mute any chat for 8 hours, a week, or until you turn it back on.
• On Explore, every place now shows its own photo as you zoom in.
```

## App Store: add to the App Review notes

Keep the existing notes and the demo account, and add:

```
New in 1.0.6 (all under the Connect tab, for people aged 18 and over):
- Group chat: Connect > Chats > New group. Only people you are already connected with can be invited, and they can decline. Press and hold a message to report it. Tap the group's name to report the group or leave it. The people who run a group can remove members and delete messages.
- Shared trips: tap + beside the message field to share a saved trip. Press and hold a trip to stop sharing or report it.
- Trip links: "Share outside GoYo" makes a link that works for 30 days and can be stopped. It opens the trip only for people connected with the sender. Anyone else sees the sender's first name and photo and can ask to connect.
Reports go to our moderation team.
```

## What each line is based on (main at e47a439)

| Line | Source |
|---|---|
| Group chat | iamjoyel/GoYo#160, #162, #163. Up to 50 people; invited people can say no |
| Share a trip | #161, #164 in chats; #168, #169 for links and the + button. A link opens only for people connected with whoever made it |
| Save a trip | #164 |
| Mute | #168, #169. One-to-one chats had no switch before |
| Photo pins | #156, from zoom 11 |

## Deliberately not claimed

- **Encryption.** House rule.
- **Links that open the app from WhatsApp.** Not seen working yet; it can only be tried with this build.

## Bundle checks (compared with 1.0.5 (57))

- **Built:** 24 December 2026 from main at e47a439, with `scripts/build-release.sh`. Analyzer clean, all 2,640 app tests passed.
- **Signing:** the same upload key as 57.
- **Permissions, hardware features, `<queries>` and native libraries:** identical to 57. The only change in the manifest is `/t/`, for trip links. 57 was also compared with 55: identical.
- **16 KB alignment:** all 12 of the 64-bit native libraries are aligned.
- **Size:** 80.0 MB, the same as 57.
- **SHA-256:** `e72be118bbb94f25c0a6c614da52cd247283fd86fe45f2bc2363ac839e4728bb`
- **Server:** everything this version calls is live (4bc0649, deployed 2026-12-24).

## Before you upload (the owner's steps)

1. **Crash symbols:** copy `release-symbols/1.0.6+58/` somewhere off this computer. Crash reports for this build can't be read without it.
2. **Play Console, Internal testing:** upload `release-symbols/1.0.6+58/app-release-1.0.6+58.aab` and paste the notes above.
3. **Data safety:** check that the form covers in-app messages, photos and other content people create. Groups now have messages and photos, and a shared trip is stored on the server.
4. **Try the list below** on the test release, then promote it to production.

## To try on the test release

These could not be tried before. A second person on 58 is needed for most of them.

- [ ] A message arrives as a phone notification while GoYo is closed, and tapping it opens that chat.
- [ ] With that chat muted, no notification arrives.
- [ ] A group invitation and a shared trip each arrive as a notification and open the right screen.
- [ ] "Share outside GoYo" to WhatsApp shows the picture and the link together.
- [ ] Tapping the link in WhatsApp opens GoYo at the trip.
- [ ] Somebody who is not connected sees only a first name and photo, and "Ask to connect".

## iPhone and iPad

- **App Store today:** 1.0.5, released 15 December 2026, so 1.0.6 is accepted as the next version. Build 58 has never been uploaded there.
- **Since 57 (which built and was released):** no new plugins, no new Apple capability and no change to signing. goyonders.com already lists `/t/` for Apple, and Apple's own copy of that file has it.
- **Changed for this build:** the camera and photo permission texts. They said the camera was only for a profile photo, but groups, photo reports and support chat use it too.
- **Different from Android:** "Share outside GoYo" sends the link without the picture. iPhones get no phone notifications from GoYo, as before; messages show in the app.
- **Not tried on an iPhone:** everything new in this version.

### The owner's steps

1. **Codemagic:** start `ios-release` on `main`, once the permission texts are there. It sends the build to TestFlight by itself.
2. **TestFlight**, on an iPhone:
   - [ ] Make a group with a photo from the camera, send a message, leave the group and read it afterwards.
   - [ ] Share a trip with the + button, and open one that somebody else shared.
   - [ ] "Share outside GoYo" opens the share menu with the link. Try it on an iPad too.
   - [ ] Tap that link in another app: GoYo opens at the trip.
   - [ ] Mute a chat, and zoom in on Explore until places show their photos.
3. **App Store Connect:** create version 1.0.6, choose build 58, and paste "What's New" and the review notes above.
4. **App Privacy:** check that it lists messages, photos and other user content. Groups and shared trips now store these.
5. Send it for review.

Apple may warn about the SDK version by email, as it did for 57. That only matters for uploads from April 2027.
