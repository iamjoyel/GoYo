# GoYo production-access application: answers

Drafted 2026-10-08 from three sources:
- the GoYo Closed Test Log (https://claude.ai/artifact/DJZNQ8eCLBw2zFtpka3foc),
- the production feedback inbox (`app_feedback`, 7 items),
- tester telemetry, read only.

Every figure below comes from those sources.

## About your closed test

**How easy was it to recruit testers?** _(multiple choice: owner's call)_

**Describe the engagement you received from testers during your closed test.**

> 19 testers in India and the UK were opted in by the end of the test, from 14 on day 1, and the count never fell below 14. Between 8 and 13 tester devices opened the app each day (measured by the app's own anonymous start-up reports), and 17 testers signed in with an account. Every day or two we sent testers a short task: sign in and explore, build a trip with Quick Build, edit a trip, check the route map, set up a Connect profile. After each release we asked them to update and recheck what they had reported. Testers moved through three updates during the test (1.0.0+39, +40 and +41).

**Provide a summary of the feedback that you received from testers. Include how you collected the feedback.**

> We collected feedback in three ways:
> - **In-app form:** a "Send feedback" form, added in the first week, that works from any screen, signed in or not, and records the app version and device with each report.
> - **Google Play:** testers' private feedback.
> - **Direct messages:** replies to the daily tasks.
>
> Testers sent 7 in-app reports: 4 problems, 1 suggestion and 2 positive. The problems were:
> - notifications appeared only inside the app, not on the phone;
> - the app was slow to open;
> - several screens showed a retry message when offline;
> - one spot's photo did not load.
>
> The suggestion was search that tolerates spelling mistakes. The positive reports said the app had worked without problems through a week of daily use.

## About your app

**Who is the intended audience of your app?**

> Travellers and day-trippers who want to plan short trips around the places they actually want to see, and discover what is nearby. We are starting with Edinburgh and Scotland; our testers used it in the UK and India.

**Describe how your app provides value to users.**

> GoYo turns a wish list of places into a day-by-day trip. Travellers pick the spots they want, and GoYo orders them into a realistic route with travel times and opening hours, which they can then edit. Explore shows spots nearby on a map, with photos and ratings. Checking in at a spot builds a travel history and progress levels. Connect lets travellers meet others heading to the same places, with blocking and reporting built in. With weak or no signal, the app shows what it last loaded instead of failing.

**How many installs do you expect your app to have in your first year?** _(multiple choice: owner's call; 0–10K is realistic for a new app with one launch region)_

## Your production readiness

**What changes did you make to your app based on what you learned during closed testing?**

> - Notifications only showed inside the app. Version 1.0.0+40 added phone notifications for Connect matches, messages and GoYo announcements.
> - The app was slow to open. 1.0.0+41 loads the profile and photos from the device instead of the network and makes far fewer requests at launch. On one tester's phone, our start-up measurement fell from 112 ms to 43 ms.
> - Screens showed "retry" when offline. 1.0.0+41 keeps the last loaded Home and Profile available offline.
> - A spot's photo did not load. We fixed this on our server on 4 October, with no app update needed.
> - Testers asked for search that tolerates spelling mistakes. Our server now corrects typos such as "edinbrugh castel", and in-app suggestions follow in the next update.

**How did you decide that your app is ready for production?**

> We ran the test for 14 days with 14–19 testers opted in and 8–13 using the app each day. We shipped three updates in that time and fixed every problem testers reported. By the last week, testers were reporting that the app worked without problems in daily use, and new reports had shifted from problems to suggestions. We also tested each build on our own devices, monitored crash and performance reports from tester devices, and ran our automated test suite (about 1,000 tests) before every release.

## Before submitting

- In Admin → Feedback, mark two items. The National Museum photo report becomes **Fixed** (server fix, 2026-10-04). The spelling suggestion becomes **Fixed in 1.0.0+42** once +42 is live, or **Planned** until then.
- Your log lists **1.0.0+42** from 5 October, but the project notes say +42 was held until after today. If +42 is already on Play, change "follow in the next update" to "shipped in 1.0.0+42" and add it to the list of updates.
