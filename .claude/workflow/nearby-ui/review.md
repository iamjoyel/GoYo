# Offline Nearby: new UI and acceptance-first rules — review record

Branch `feat/nearby-ui`. The design is in `design.md` and the tasks in `plan.md`.

## Baseline and result

Before (main at 18c8ca1):
- `flutter analyze` was clean.
- 1,198 tests passed.

After:
- `flutter analyze` is clean.
- The full suite passes (count in the PR).
- `design_tokens_test` and `nav_bar_lock_test` are green.

## Reviewer subagent on the rules and service (2904822, 4d0c42c)

Fixed in ae60c8e:

1. **An accept was neither bound to its request nor acknowledged.**
   - It now names the request id.
   - It counts after the asker's 72 h expiry, up to the 30-day hold.
   - Messages wait until our accept has landed (`owesAccept`).
2. **A mode change made while the radio was starting was lost.** Two changes fix it:
   - `_radioMode` and `_catchUpMode()` re-run the change once the start finishes.
   - `_radioEpoch` stops a start that a suspend overtook.
3. **Routed delivery to Trusted phones.**
   - Decided, not fixed: Trusted does not announce, so routing reaches only Discoverable phones.
   - Privacy beats reach, and PR 2 removes relaying anyway.
4. **Existing chats became strangers' after the update.** People already talking both ways carry over once (`seedOnce`).
5. **A blocked person could still learn who you are.**
   - Blocking now drops direct links.
   - It shuns the scan id for 10 minutes.
   - No accept is sent to a blocked phone, and `forgetRequests` clears the owed accept.
6. **Names were not cleaned.** `cleanName` is applied to every name heard over the air.
7. **Scam-warning false positives,** and C1 controls, U+061C and single zero-width spaces surviving in messages.
8. **Discoverable timing.** The hour is ticked before every radio start.
9. **A bad saved row truncated the store.** Rows are now read one by one and assigned at the end.
10. **Older builds' long first messages were dropped.** They are kept, cut to an intro's length.
11. **Nits:**
    - The hourly request cap now counts accepted requests.
    - A double tap sends one request.
    - The mode listener is added once.
    - Replay protection is PR 2's job.

## On the phone (OnePlus AC2001, Android 12, dark mode)

The build ran beside the Play app as `com.goyonders.goyo.nearbydev`; nothing was uninstalled. Fixed in 674771f:
- **The switch spun forever.** The Bluetooth plugin's central `authorize()` never answered. Android now skips that redundant ask; other platforms get 3 s. The same code is on main.
- **The (i) card was titled "About this trip".** `TripNotesPopover` now takes a title.
- **The Bluetooth card shrank while busy.**

Checked and working:
- Modes, live and with Bluetooth off.
- The info card.
- The nickname sheet.
- Requests, with the scam warning.
- The ⋯ menus.
- Block with the new copy, and the Blocked list with Unblock.
- Accept, which opens the chat with the intro.
- A reply waiting to send.
- Mute, which moves the chat to the bottom.
- The phone's Bluetooth name is not changed.

## `/code-review high` on the branch

| # | Finding | Outcome |
|---|---|---|
| 1 | A report from a request row carried no evidence | Fixed. The intro is passed as `messageText`. |
| 2 | The Discoverable countdown froze with Bluetooth off | Fixed. The page tick calls `tickDiscoverable`; there is a test. |
| 3 | The chat offered "Send a request" when this phone is not Discoverable | Fixed. It is offered only when Discoverable and in direct range. |
| 4 | Request on a stranger heard through another phone always failed | Fixed. The action is disabled until they are in direct range. |
| 5 | Trusted still answers strangers' handshakes, so a stable node id is visible | Skipped. PR 2's trust probes fix it. The copy now says "see you" / "see you in their list", not "find you". |
| 6 | A mode tap before contacts loaded was overwritten | Fixed. Picking awaits the load. |
| 7 | A message that cleans to empty gave a misleading "not connected" | Fixed. It is ignored. |
| 8 | Seeding reads every thread's history | Skipped. It runs once per install, behind a flag. |
| 9 | Mute and hide handlers were duplicated across two pages | Fixed. They are shared helpers in `nearby_widgets.dart`. |

## `/security-review`

No HIGH findings. One MEDIUM, now fixed:

- **A stranger's handshake could rename a saved connection, permanently.**
  - Where: `_onHandshake`, which called `contacts.rename`.
  - How: the handshake is unauthenticated and a connection's public key is not secret, so a nearby phone could present Carol's key under any name it chose. Carol would be renamed in the stored connections and listed as in range under the attacker's text.
  - Fix: connections are always shown, and kept, under the name they were accepted under. The handshake never renames them. There is a test.
- **Left for PR 2, the excluded unauthenticated-handshake limitation:**
  - A spoofed link can still be picked as the direct link to that connection while it is up. Messages sent over it go nowhere; the attacker cannot read them.
  - Forged announces can still rename in-memory names. That predates this branch.

Checked and holding:
- The acceptance gate on every inbound path, and the accept-id binding.
- Blocks and declines on every path.
- Mode-based name hiding.
- Logs: ids, the mode and battery only.
- Packet JSON casts.
- Plain-`Text` rendering.

## Not verified

- Two phones finding and messaging each other: no second phone was in range. This is the owner's two-phone checklist.
- Light mode on the phone. The widget tests run in light.
- iOS.
