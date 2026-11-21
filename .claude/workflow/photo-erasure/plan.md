# Photo erasure — plan

Approval: the design and scope were set by the starting session's task brief
(owner's report + "what done looks like"); this session runs as its delegate.
Build is done inline rather than one fresh subagent per task: every task edits the
same ~250 lines of `main.py` and needs the deletion-path map built in phase 1.
Review runs through `/code-review high` (phase 6).

## Baseline (phase 2)

`python -m py_compile main.py` + the `ci-backend.yml` file list, env:
`GOYO_DATABASE_URL=sqlite:///./_ci_base.db GOYO_SEED_SAMPLE=0 GOYO_NEARBY_DEV_CA=1`,
`GOYO_R2_*` and `GOYO_RESEND_API_KEY` blank. Result recorded in `review.md`.
Known: 2 `test_r2_client.py` failures locally (boto3 1.35.99 here; CI pins newer).

### Task 1 — failing tests (red)
- **Files:** `backend/test_media_erasure.py` (new)
- **Change:** R2 stubbed by patching `main._USE_R2`, `main._r2_client`,
  `main.R2_BUCKET`, `main.R2_PUBLIC_BASE`; CDN stubbed by patching
  `main.cdn_purge.purge_urls`/`configured`. Tests:
  purge writes job + deletes rows atomically (failure injected before commit
  leaves both rows and no job); R2 error → job `pending`, account not fully purged;
  retry after `next_attempt_at` succeeds → `cdn_pending` → `done` with CDN on;
  NoSuchKey/404 counts as done; CDN off keeps `cdn_pending`; shared upload not
  queued; profile/Connect/visit uploads get `public, max-age=86400`, place
  upload keeps a year; replace routes queue a job; voice expiry queues a job;
  advisory-lock skip; `cdn_purge` batching ≤100 and off-when-unset.
- **Verify:** `pytest test_media_erasure.py -q` → all fail/error on missing names.

### Task 2 — model + key helpers + enqueue
- **Files:** `backend/main.py` media section (~524–616), model after `DeletedAccount`.
- **Change:** `MediaDeletionJob`; `media_object_keys(url)`; `_media_in_use(db,url)`;
  `enqueue_media_deletion(db, urls, reason, deleted_account_id=None)` (flush,
  filter in-use, `db.add`, no commit).

### Task 3 — worker
- **Files:** `backend/main.py` media section; new `backend/cdn_purge.py`.
- **Change:** `_delete_object_key(key)` (raises on non-404), `process_media_deletion_job`,
  `run_media_deletion_jobs(db)`, `_run_media_job_now(job_id)`, backoff, audits,
  `account_media_state(db, rec)`; hook into `_maintenance_worker` and the admin
  purge endpoint.

### Task 4 — callers
- **Files:** `backend/main.py` purge (8242–8257, before 8500), voice expiry, voice
  retract, profile image, Connect photo, `release_upload`.

### Task 5 — cache policy
- **Files:** `_put_object`, `_store_variants`, `save_upload_image(personal=...)`,
  three personal call sites.

### Task 6 — reconciliation script
- **Files:** `backend/reconcile_media.py` (new), read-only.

### Task 7 — CI, env example, docs
- **Files:** `.github/workflows/ci-backend.yml` (add `test_media_erasure.py`),
  `backend/.env.example` (CF vars), `CODEBASE_MAP.md` media rows.
- **Verify:** full baseline command set, compare to baseline.
