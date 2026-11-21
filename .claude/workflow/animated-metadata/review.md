# Animated upload metadata — review

`/code-review high` over `origin/main...HEAD` (after cf31b02 + 3ef171d). No critical findings.

| # | Severity | Finding | Outcome |
|---|----------|---------|---------|
| 1 | Major | `main.py` `save_upload_image`: a multi-picture JPEG (MPO) reports `is_animated`, so it was sent to the animation path and refused with 400 (it used to be stored as sent, metadata and all). | Fixed: only webp/png take the animation path; an MPO goes down the still path and its first picture is written without metadata. Test `test_a_multi_picture_jpeg_is_stored_as_a_clean_still`. |
| 2 | Major | `test_a_gif_is_refused_before_the_frame_that_breaks_the_budget_is_decoded` patched `Image.Image.load`, but GIF frames load through `ImageFile.ImageFile.load`, so it could never fail. | Fixed: patches `ImageFile.ImageFile.load` and asserts frames `[0, 1]` were decoded and frame 2 never was. |
| 3 | Major | `animated_images`: every frame was held twice (raw `im.copy()` list plus the clean list), about 2x the memory the limits are justified with. | Fixed: each frame is made clean (RGBA) as soon as it is decoded; an opaque animation is converted to RGB in place, one frame at a time. |
| 4 | Minor | APNG durations were truncated (16.67 ms became 16). | Fixed: rounded. Test `test_an_apngs_fractional_frame_timing_is_rounded_not_cut`. |
| 5 | Minor | An APNG's hidden default image (shown only by non-APNG viewers) became a visible first frame. | Fixed: skipped when `info["default_image"]`. Test `test_an_apngs_hidden_default_image_does_not_become_a_frame`. |
| 6 | Minor | After #93 merges, `reprocess_animations.py --apply` would store a replaced personal photo with the year-long cache. | Deferred with a `TODO(#93)` at the `_put_object` call: the constant does not exist on main yet. |
