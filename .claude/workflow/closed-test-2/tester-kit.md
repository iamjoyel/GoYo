# GoYo closed test #2: tester kit (2026-09-24 → 2026-10-08)

Everything to send testers, ready to paste. Replace `<OPT-IN LINK>` with the link from Play Console → Test and release → Testing → Closed testing → your track → **Testers** tab → "Join on the web".

---

## 1. Welcome message (send today)

> Hi! Thanks for helping me test **GoYo**, a travel app that plans trips around the spots you want to see and helps you find places nearby.
>
> **Setup (2 minutes, today please):**
> 1. On your Android phone, open this link while signed in to the Google account you use for the Play Store: <OPT-IN LINK>
> 2. Tap **Become a tester**.
> 3. Tap **Download it on Google Play** and install GoYo.
>
> **The one important thing:** please **keep GoYo installed and stay in the test until about 8 October**. Google counts how many testers stay in for 14 days in a row. If people drop out, the count restarts.
>
> Every day or two I'll send a quick 2-minute thing to try. Please tell me anything that's confusing, broken or missing, even small things. That's the whole point.
>
> **How to send feedback:**
> - Reply to me here, any time.
> - Or in the Play Store, open GoYo's page and scroll to **"Send private feedback to the developer"**.
> - From the update on ~27 Sept: in the app, go to **Profile → Send feedback**.
>
> Thank you! 🙏

---

## 2. Daily prompts (send one every 1–2 days)

| Send on | Message |
|---|---|
| Sep 25 (day 1) | "Day 1: open GoYo, sign in with Google, and look around Home and Explore. Anything confusing?" |
| Sep 26 (day 2) | "Day 2: tap **Quick Build** and make a trip for somewhere you'd like to go. Did the plan make sense?" |
| Sep 27 (day 3) | "Update time. Open the Play Store → GoYo → **Update**. Then try **Profile → Send feedback** and tell me one thing, good or bad." |
| Sep 28 (day 4) | "Plan a trip with the full wizard, then edit it: remove or reorder a spot. Did anything disappear that shouldn't have?" |
| Sep 29 (day 5) | "Save a few spots and open the route map. Were the directions right?" |
| Sep 30 (day 6) | "Try **Connect**: set up a profile. Would you use this to meet other travellers?" |
| Oct 1 (day 7) | "New update with fixes from your feedback. Please update, and see if what you reported is fixed." |
| Oct 2–4 (days 8–10) | "Use GoYo for anything real this week, even just browsing nearby spots. Tell me what you wished it did." |
| Oct 5 (day 11) | "One more update (the last round of fixes). Please update." |
| Oct 6–8 (days 12–14) | "Nearly done! Please open GoYo once a day until the 8th and keep it installed. Thank you!" |

Also send the important ones (the update notices) as an **in-app notice**: Admin → Support → Send notice (blank recipient = everyone).

---

## 3. Tester tracker (keep it private)

| # | Name | Google account opted in? | Installed from Play? | Last active | Feedback sent | Notes |
|---|---|---|---|---|---|---|
| 1 | | ☐ | ☐ | | | |
| 2 | | ☐ | ☐ | | | |
| … | | | | | | |

**Check every day:**
- **Play Console → Test and release → Closed testing → Testers:** the opted-in count. Keep it at 12 or more with a buffer.
- **Admin → Analytics → Active tester devices** (from +39): if it drops, nudge the quiet testers personally.
- **Admin → Feedback:** set a status on every item. When you fix one, set **Fixed in = 1.0.0+40**. Those items become the release notes.
- **Play Console → Ratings and reviews → Testing feedback:** copy anything there into Admin → Feedback.

---

## 4. Release-notes pattern (Play Console → the release → "Release notes")

```
<en-GB>
Based on tester feedback:
• <fix 1>
• <fix 2>
Also: <other improvements>
</en-GB>
```

Generate the bullet list from Admin → Feedback → Release notes → choose the version → Copy.
