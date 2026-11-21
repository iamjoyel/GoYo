# Animated upload metadata — plan (as executed)

Baseline (origin/main a9140c1, full `ci-backend.yml` list, local SQLite, R2/Resend blanked):
2074 passed, 10 skipped, 2 failed: `test_r2_client.py::test_config_checksums_only_when_required`
and `::test_put_object_is_a_plain_put_with_no_crc_trailer` (expected: local boto3 1.35.99).

### Task 1 — sanitiser module
- **Files:** `backend/animated_images.py` (new)
- **Change:** `sanitize_animation(data, kind, max_frame_pixels)`, `AnimationRefused`, limits
  `MAX_ANIMATION_FRAMES = 300`, `MAX_ANIMATION_PIXELS = 25_000_000`, `foreign_blocks(data, kind)`.
- **Verify:** prototype round-trip on Pillow 12.3 and 13.0.0 (scratch `--target` install).

### Task 2 — tests first
- **Files:** `backend/test_image_metadata.py` (already in CI), `backend/test_upload_limits.py` (comment)
- **Verify:** 18 red against unchanged `main.save_upload_image` (stored == original, comment kept,
  nothing refused).

### Task 3 — wire the upload path
- **Files:** `backend/main.py`: `import animated_images`, new `_sanitized_animation` beside
  `_store_variants`, `save_upload_image` body (animated branch + `elif kind == "gif"`).
- **Verify:** `pytest test_image_metadata.py test_upload_limits.py test_image_variants.py` green
  on Pillow 12.3 and 13.0.0.

### Task 4 — stored animations
- **Files:** `backend/reprocess_animations.py` (new), tests in `test_image_metadata.py`,
  `CODEBASE_MAP.md` entry.
- **Verify:** dry run changes no file or row; `--apply` moves shared rows and absolute spellings to
  a clean new key and releases the old original + variants; refused files are left alone.

### Task 5 — review and full suite
- `/code-review high` → `review.md`; full CI list again.
