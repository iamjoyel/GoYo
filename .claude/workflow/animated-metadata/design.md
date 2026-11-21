# Animated upload metadata — design

## Problem
`save_upload_image` re-encodes still JPEG/PNG/WebP (audit 2026-10-31 #20), but a GIF skipped the
re-encode entirely and an animated WebP or animated PNG took the `is_animated` branch, so all three
were stored byte for byte. An animated WebP from a phone keeps its EXIF GPS block, and anyone who
downloads the original from `media.goyonders.com` can read where it was taken. GIF comments and XMP
application extensions survive the same way.

## Approach
New pure-Pillow module `backend/animated_images.py`, `sanitize_animation(data, kind, max_frame_pixels)`:
decode every frame, build fresh images from the pixels (`Image.frombytes`, so `info` is empty whatever
Pillow does with `info` by default), and write the same format with only frames, per-frame durations,
loop count and transparency. Frames are written fully composited, so disposal is re-expressed
(GIF: disposal 2 with transparency, else 1; APNG: disposal 0 + blend source; WebP: the encoder's own),
and the tests compare decoded frames pixel for pixel. Lossless WebP stays lossless.

Limits: `MAX_ANIMATION_FRAMES = 300` and `MAX_ANIMATION_PIXELS = 25_000_000` (sum over frames, the
still's budget). WebP/APNG are refused from their header frame count before any decode; GIF has no
header count, so both limits are checked before each frame is decoded. The per-frame canvas is
re-checked against `MAX_UPLOAD_PIXELS` because a GIF frame can grow the canvas. Pillow's
decompression-bomb error maps to the same 400. Truncated/corrupt data and odd modes are refused (400);
the original is never kept as a fallback.

`main.save_upload_image` calls it for every GIF (static GIFs carry comments too) and for animated
WebP/PNG. GIFs still get no `_md`/`_th` derivatives (unchanged behaviour); animated WebP/PNG
derivatives are made from the clean first frame.

Existing data: `backend/reprocess_animations.py`, standalone (does not import `main`), dry run by
default. It lists every referenced GIF/WebP/PNG original that is animated or a GIF and still carries
metadata, and with `--apply` writes the clean bytes under a NEW key (originals are cached one year
immutable, so the same key cannot be trusted to refresh), points every row that holds the old key at
the new one, deletes the old original + variants, and prints the CDN URLs to purge.

Rejected: same-key overwrite (immutable caching keeps the old bytes at the edge and in clients);
rejecting all animations (owner asked to preserve them); exiftool-style chunk stripping (a parser of
our own is a bigger attack surface than a re-encode and misses unknown chunks).

## Scope
In: GIF, animated WebP, animated PNG (same `is_animated` hole), static GIF, the backfill script, tests.
Out: resizing animations, GIF derivatives, the Cloudflare purge itself (PR #93 owns it; TODO).

## Touched surfaces
backend only: `animated_images.py` (new), `main.py` (`save_upload_image` body only, between #93's
signature and tail hunks), `reprocess_animations.py` (new), `test_image_metadata.py`,
`test_upload_limits.py`.

## Data & API changes
None to the schema or routes. Upload routes may now return 400 for an over-limit, truncated or
odd-mode animation that used to be stored as sent.

## Risks & unknowns
- GIFs whose composited frames exceed 256 colours (multiple local palettes) are re-quantised.
- Identical consecutive frames are merged by Pillow's writers (duration summed): same playback.
- The backfill has never run against production; the owner runs it.
