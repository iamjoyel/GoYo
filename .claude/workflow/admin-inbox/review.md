# Admin inbox: review

Two passes of `/code-review high` over `feat/admin-inbox`, 2026-12-24. No
critical findings. Five important ones, all fixed, each with a test that fails
without its fix.

| Finding | Fix |
|---|---|
| Pressing the tab already open emptied the list for up to 30 seconds | reloads instead of clearing |
| A slow answer to Resolve moved the admin off an item opened since, or back to the Inbox from another page | whoever finishes an item uses the page as it is now |
| A late answer for one case cancelled the loading of the next | one screen per case |
| Leaving during a slow send and coming back allowed the same reply twice | "sending" is kept with the draft |
| A bell link opened the Inbox still filtered by an old search | the link clears it |

Found by using it in a browser before the review: a conversation resolved
without a reply never left To do. Resolving now marks read what was on screen.

Checked in a browser with sample data: messages, cases, reports, appeals, held
photos, a pasted picture in a general chat, 1366 px and phone widths, and a
Support Agent's view.

Changed on purpose: the Support and Photo review pages are gone and their
addresses lead to the Inbox. Moderation Centre and Safety are now "All photo
cases" and "Safety records", under the Inbox's More menu.
