# Photo erasure — design

## Problem

When an account's 30-day restore window closes, `purge_personal_data` deletes the
user's photos from Cloudflare R2 with `delete_upload()`, which swallows every
error (`main.py:540`). It then deletes the rows that name those photos and
`run_deletion_maintenance` stamps `purged_at` (`main.py:8539`). If R2 failed,
the original and its `_md`/`_th` thumbnails stay in the bucket and stay reachable
at `media.goyonders.com/<key>`, while nothing in the database remembers the keys.
And even a successful delete leaves Cloudflare's cached copy, which was stored
`public, max-age=31536000, immutable` (`main.py:390`), serving for up to a year.
Apple's reviewers were told personal data is erased after 30 days; this breaks it.

## Approach

**Durable media deletion jobs.** A new table `media_deletion_jobs` holds the
exact object keys to remove (original + `_md.webp` + `_th.webp` for an image,
`voice/<id>-<uuid>.bin` for a voice clip). Every path that drops the last DB
reference to a personal object writes the job **in the same transaction** that
drops the reference. A worker then:

1. deletes each remaining key from R2 (local disk in dev), removing it from the
   job as it goes. A 404 / `NoSuchKey` counts as done. Any other error leaves the
   key, bumps `attempts`, and schedules `next_attempt_at` with exponential
   backoff (5 min doubling, capped at 24 h, never gives up; a critical audit row
   at the 6th failure so a stuck job is visible);
2. when no storage key is left, purges the matching `media.goyonders.com` URLs
   from Cloudflare's cache (if configured, see CDN below);
3. only then sets `status='done'` and `completed_at`.

**Where it runs.** The existing maintenance thread (`_maintenance_worker`, one per
uvicorn worker) wakes hourly; it now also calls `run_media_deletion_jobs()` on
every wake, outside the 24 h slot claim. Concurrency is handled per job with
`pg_try_advisory_xact_lock(0x476F4D64, job_id)` (two-int key space, same idiom as
the chat-key lock): a worker that cannot take a job's lock skips it, so one job is
processed by one worker at a time. SQLite has no advisory locks and one worker.
Routes that replace a photo also run the new job once inline right after their
commit, so a replaced photo still disappears at once as today.

**Account completion.** `purged_at` keeps its meaning (rows erased, restore no
longer possible — the sibling session's restore-vs-purge decision reads it). The
purge's job records the `deleted_accounts.id` it belongs to (no email in the job
table). An account is **fully purged** only when `purged_at` is set **and** no job
for it is open; `account_media_state()` derives that, the admin purge endpoint
reports open jobs, and an `account_media_erased` audit row is written when the
last job for an account closes. Chosen over a new `media_erased_at` column on
`deleted_accounts` because the sibling session is editing that model and its
`_ADDITIVE_COLUMNS` entries; a derived state cannot conflict with that or drift from
the jobs.

**Shared uploads (bug shape #16).** Before writing a job, each URL is checked with
`_upload_in_use` *in the same session after flush*, so an object another row still
shows (a spot photo promoted from a visit photo, say) is never queued.

**CDN purge.** Cloudflare API `POST /zones/{zone}/purge_cache` with
`{"files": [...]}` (≤100 URLs per call on Free/Pro/Business), Bearer token with
the **Cache Purge** permission on the goyonders.com zone. New module
`cdn_purge.py`. Off unless both `GOYO_CF_ZONE_ID` and `GOYO_CF_PURGE_TOKEN` are
set. While it is off, R2 jobs stop at `status='cdn_pending'` after storage
succeeds: not complete, because a cached copy can still be served. They complete
on the first hourly run after the owner adds the vars. Local-disk mode has no CDN,
so its jobs complete after storage.

**Cache policy.** `_put_object` takes a `cache_control`; personal uploads
(profile photo, Connect photos, visit photos) are stored
`public, max-age=86400` (1 day, no `immutable`). Voice clips already use
`private, max-age=86400`. Place/highlight/destination photos keep a year.
Trade-off: up to one extra edge revalidation per object per day and slightly more
R2 reads, in exchange for a bounded worst case (one day) if a purge ever fails.

**Historical reconciliation.** `backend/reconcile_media.py`, read-only: lists
every R2 object, groups originals with their variants, and reports objects that
no DB row references, plus a separate section for keys named by open/failed jobs.
It cannot tell whose an unreferenced object was (the rows are gone), so it reports
age and size; the owner reviews. Deletes nothing.

Rejected: retrying inside the purge transaction (an R2 outage would hold the
whole purge back and the 30-day promise with it); a key column on `deleted_accounts`
(conflicts with the sibling branch); purging CDN by prefix (Enterprise only and
the keys are random).

## Scope

In: account purge (profile photo, 3 Connect photos, visit photos, voice clips);
profile photo replace; Connect photo replace; voice expiry and voice retraction;
`release_upload` (content edits and place delete, which takes travellers' visit
photos) now queues a job too; cache policy; CDN purge; reconciliation script;
tests; CI list.

Out: `sweep_orphaned_voice_objects` (walks the bucket itself, so a failure is
retried the next night with no reference lost); images cached on other people's
phones (not ours to purge); deploying; running the reconciliation in production.

## Touched surfaces

backend only — `backend/main.py` (media section ~382–616, model near
`DeletedAccount`, purge 8242–8257 + before its commit, voice 8558–8660,
profile image 6870–6877, Connect photo 11885–11894, voice retract ~12988,
maintenance worker ~8810, admin purge endpoint ~4603), new `backend/cdn_purge.py`,
new `backend/reconcile_media.py`, new `backend/test_media_erasure.py`,
`.github/workflows/ci-backend.yml`, `backend/Dockerfile` if it lists files.

## Data & API changes

New table `media_deletion_jobs` (created by `create_all` under the schema lock):
`id`, `reason`, `deleted_account_id` (nullable int), `keys` (JSON text, remaining
storage keys), `all_keys` (JSON text, for the CDN step), `status`
(`pending`/`cdn_pending`/`done`), `attempts`, `next_attempt_at`, `last_error`,
`created_at`, `completed_at`. No new columns on existing tables.
`POST /api/admin/maintenance/purge-deleted` response gains `media_deletion`
(counts). New env vars `GOYO_CF_ZONE_ID`, `GOYO_CF_PURGE_TOKEN` (optional).

## Risks & unknowns

- Merge with the sibling restore session: `purge_personal_data` edits are at its
  top (8242–8257) and just before its final commit; `run_deletion_maintenance` is
  not edited. Named in the PR.
- Until the owner adds the Cloudflare vars, every R2 job sits in `cdn_pending`
  and no account reads as fully purged. That is the true state; the PR says so.
- R2 returns 204 for a missing key, so "gone" is "delete returned without error".
- A purge API 200 means accepted, not evicted; treated as success.
