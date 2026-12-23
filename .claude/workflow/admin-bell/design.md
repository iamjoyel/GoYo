# Admin bell — design

## Problem

The bell over the admin panel counts two things: pending deletion requests and
cases wanting triage. An admin cannot learn from it that travellers have
joined, that a tester has sent feedback, that a traveller is waiting for a
reply, or that photos are sitting in the review queue. Each of those needs the
admin to visit the page and look.

## Approach

One endpoint, `GET /api/admin/attention`, answering every figure the bell
shows, and replacing the two requests the bell makes today. Polled every 60
seconds through `pollWhileVisible`, which already stops while the tab is
hidden.

Rejected: one request per source. The bell fires on every navigation, so six
sources would be six requests against a VM running a single worker -- and
`/api/admin/deletion-requests` returns the WHOLE table, every address
included, so the browser can count the Pending ones. A count belongs on the
server.

### Two kinds of number, kept apart

The dot counts **work waiting**: things that clear when an admin does
something, never merely by looking.

  cases (new OR unsolved urgent, counted once) + unread support conversations
  + feedback still New + photos waiting for review + pending deletions

The watermark answers **"what is new since I last opened the bell"**. It
annotates the rows ("12 cases to triage - 3 new") and carries the travellers
row on its own.

Travellers deliberately do NOT feed the dot. A signup is not a task; counting
it would mean a dot that never clears because the app is growing, and a bell
that always shows a number says nothing.

Unread support deliberately does NOT use the watermark. Unread already means
"nobody has answered them", and it clears on the reply. Marking it seen
because an admin glanced at a bell would lose the one signal that matters.

### The watermark is an id, not a time

`users.joined` is `"Dec 23, 2026"` -- a display string, so it is neither
ordered nor precise enough to answer "since". That is the visible half of a
wider problem: the tables this bell reads disagree about what a timestamp
means, and none carries a zone marker.

| source                          | written with         |
|---------------------------------|----------------------|
| `PhotoReport.created_at`        | `datetime.utcnow()`  |
| `VisitPhoto.created_at`         | `datetime.utcnow()`  |
| `AppFeedback.created_at`        | `datetime.now()`     |
| `SupportMessage.created_at`     | `datetime.now()`     |
| `AuditLog.created_at`           | `datetime.now()`     |
| `DeletionRequest.date`          | `datetime.now()`, date only |

The deployed VM is `Etc/UTC`, so the two are the same there and nothing is
broken in production. A bell built on "newer than this timestamp" would
therefore pass every test on the server and be wrong by the developer's own
UTC offset everywhere else -- reporting "nothing new" when there is. Silent,
and in the direction that matters most.

So the mark is the highest `id` seen in each source. Integer primary keys are
immune to zone, clock skew and format, and `DeletionRequest.date` having no
time of day stops being a problem. The "since 14:20" an admin reads is
cosmetic: nothing is computed from it.

### Only what the caller can open

`admin_roles._RULES` grants whole areas, so a Moderator sent to
`/api/admin/stats` gets a 403. A row they cannot click is worse than no row,
so the response carries only the figures that role could act on, and the panel
renders what it is sent.

| count               | Super | Read-only | Moderator | Support Agent |
|---------------------|-------|-----------|-----------|---------------|
| cases               | yes   | yes       | yes       | yes           |
| unread support      | yes   | yes       | yes       | yes           |
| photos for review   | yes   | yes       | yes       | -             |
| new travellers      | yes   | yes       | -         | -             |
| feedback            | yes   | yes       | -         | -             |
| pending deletions   | yes   | yes       | -         | -             |

Read-only sees everything because `allows()` passes every GET for that role
except three deny patterns; Moderator and Support Agent are limited to the
areas listed in `_RULES`.

## Scope

In:
- `GET /api/admin/attention` and `POST /api/admin/attention/seen`.
- `admin_bell_seen`, one row per admin, keyed by `users.id`.
- Topbar: the new rows, the watermark annotations, 60s polling.
- The `sensitive` flag on the Support inbox's case payload, deferred from the
  attachments fix: a file reported as explicit should warn there as it does in
  the Moderation Centre.

Out:
- Consolidating the five casework pages, and the chat and visual work. That is
  the next piece, already agreed.
- Fixing the local/UTC timestamp mix. Real, not this change's job, and not
  currently wrong in production. Recorded here so the next person does not
  rediscover it.

## Touched surfaces

- `backend/main.py` — the model, the two routes, the counts.
- `backend/admin_roles.py` — `/api/admin/attention` into `_SELF`, so every
  role may ask; the route decides what to answer.
- `admin_dashboard/src/api.ts` — the types and the two calls.
- `admin_dashboard/src/components/Topbar.tsx` — the bell itself.

## Data & API changes

New table, created outright by `create_all` -- and therefore NOT an entry in
`_ADDITIVE_COLUMNS`, which would ALTER a table that does not exist:

    admin_bell_seen
      user_id          PK, users.id      not the address: the login-email
                                         change flow would orphan the row
      seen_at          ISO               shown, never computed from
      last_case_id     int, nullable     NULL = never opened the bell
      last_feedback_id int, nullable
      last_photo_id    int, nullable
      last_signup_id   int, nullable     an audit_logs id
      last_deletion_id int, nullable

`GET /api/admin/attention` ->

    {"dot": 7,
     "cases": {"new": 3, "urgent": 2, "total": 4, "since_seen": 1},
     "support": {"unread": 2},
     "feedback": {"new": 1, "since_seen": 1},
     "photos": {"waiting": 0, "since_seen": 0},
     "deletions": {"pending": 1, "since_seen": 0},
     "travellers": {"since_seen": 8},
     "seen_at": "2026-12-23T14:20:00"}

Keys the role may not see are absent, not zero: a zero is a measurement, and
"this admin may not ask" is not one.

`POST /api/admin/attention/seen` records the current high-water ids for the
caller and answers the fresh view, so opening the bell needs one round trip.

## Risks & unknowns

- A first-ever bell open has no previous mark. Every `since_seen` is then
  omitted rather than counted from zero, which would announce the entire
  history as new.
- Accounts an admin creates by hand write no `signup_completed` audit row, so
  they are not counted as travellers joining. Arguably correct -- that is not
  a traveller signing up -- and stated in the route docstring either way.
- `_audit` swallows its own failures, so a lost signup row means a count one
  short. Rare, and in the safe direction for a figure that is informational.
- Photos waiting needs a COUNT, not the review route's list of up to 200 rows
  with joins. Written as its own query.
