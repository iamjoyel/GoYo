"""Animated uploads, written again from their pixels so they carry nothing else.

Owner report, 2026-11-20. A still JPEG, PNG or WebP has been decoded and written
again since the 2026-10-31 audit (finding 20), which leaves its GPS, camera and
author tags behind. An animation was not: a GIF, an animated WebP and an animated
PNG were stored byte for byte as they arrived, because writing one frame again
would end the animation. So an animated WebP straight from a phone kept its EXIF
GPS block, and anyone who downloaded the original from the CDN could read it.

This module decodes every frame to plain pixels, builds fresh images from those
pixels (a fresh image has an empty `info`, so there is nothing for a writer to
copy across, whatever the Pillow version does with `info` by default) and writes
a new animation in the same format with only:

  - the frames, each the full picture a viewer sees at that moment,
  - each frame's duration,
  - the loop count (and, for a GIF, whether it loops at all),
  - transparency: alpha for WebP and PNG, a transparent index for GIF.

No EXIF, XMP, ICC profile, comment or application extension is written. The
colour profile is dropped too, unlike a still's: an animation is almost always
sRGB already, and the profile's free-text fields are one more thing to vet.

Disposal and blending are not copied as numbers: every frame written is the
whole composited picture, so each one is drawn either over the last (an opaque
animation) or onto a cleared canvas (one with transparency), which shows exactly
what the original showed. The tests compare the decoded frames pixel for pixel.

Cost is bounded before and while decoding, because a small file can still be an
expensive one: a few kilobytes of GIF can hold thousands of frames, each a full
canvas once decoded. See MAX_ANIMATION_FRAMES and MAX_ANIMATION_PIXELS. Anything
this cannot decode cleanly is refused; the original is never kept as a fallback.

Pure Pillow, no FastAPI or database: main.save_upload_image and the one-off
reprocess_animations.py script both use it, and the script must not import main.
"""
import io

from PIL import Image

# At most this many frames. Each frame is a Python-level decode and encode, so the
# count bounds the CPU even when every frame is tiny (a pixel budget alone would
# let 100,000 one-pixel frames through). 300 frames is ten seconds at 30 fps or
# thirty at 10 fps, the usual GIF rate; a travel photo that moves is far shorter.
MAX_ANIMATION_FRAMES = 300

# At most this many decoded pixels across all frames (width x height x frames).
# Every frame is held decoded while the new file is written, as RGBA (4 bytes a
# pixel), and the GIF writer keeps a palette copy of each as well. 25 million is
# the budget a still photo already gets (main.MAX_UPLOAD_PIXELS, measured at a
# ~160 MB peak), which still allows 480 x 270 for 190 frames or 800 x 600 for 52.
MAX_ANIMATION_PIXELS = 25_000_000

# Frame modes Pillow decodes these three formats to. Anything else (a 16-bit
# APNG, CMYK, a float mode) is refused rather than guessed at.
_MODES = {"1", "L", "LA", "P", "PA", "RGB", "RGBA", "La", "RGBa"}

_FORMATS = {"gif": "GIF", "webp": "WEBP", "png": "PNG"}


class AnimationRefused(ValueError):
    """The upload cannot be written again safely. `str(exc)` is the message to
    show the person who sent it."""


def _has_alpha(frame) -> bool:
    if frame.mode in ("RGBA", "LA", "PA", "La", "RGBa"):
        return True
    return "transparency" in frame.info


def _clean_frame(frame):
    """A new RGBA image holding only this frame's pixels: no `info`, no palette
    chunks, nothing to carry metadata."""
    px = frame.convert("RGBA")
    return Image.frombytes("RGBA", px.size, px.tobytes())


def _decode(data: bytes, kind: str, max_frame_pixels: int):
    """Every frame as a clean RGBA image, with its duration, the loop count (None
    when the original has no loop setting: a GIF without one plays once) and
    whether any frame has transparency. Each frame is made clean as soon as it is
    decoded, so only one copy of the animation is ever held."""
    try:
        im = Image.open(io.BytesIO(data))
    except Image.DecompressionBombError:
        raise AnimationRefused("Image too large")
    except Exception:
        raise AnimationRefused("That file is not a valid image")
    with im:
        if (im.format or "").upper() != _FORMATS[kind]:
            raise AnimationRefused("That file is not a valid image")
        # WebP and APNG state the frame count in their header, so an animation
        # over the limits is refused before a single frame is decoded. A GIF has
        # no such count (finding it means walking the file), so it is checked
        # frame by frame below, before each frame is decoded.
        if kind != "gif":
            declared = getattr(im, "n_frames", 1)
            if declared > MAX_ANIMATION_FRAMES:
                raise AnimationRefused(
                    f"Animation too long ({MAX_ANIMATION_FRAMES} frames max)")
            if declared * im.size[0] * im.size[1] > MAX_ANIMATION_PIXELS:
                raise AnimationRefused("Animation too large")
        frames, durations = [], []
        loop = im.info.get("loop")
        alpha = False
        # An APNG can carry a fallback picture that only non-APNG viewers show.
        # Pillow counts it as frame 0, but it is not part of the animation.
        hidden_first = kind == "png" and bool(im.info.get("default_image"))
        spent = 0
        index = 0
        while True:
            try:
                if index:
                    im.seek(index)
            except EOFError:
                break
            except Image.DecompressionBombError:
                raise AnimationRefused("Image too large")
            except Exception:
                raise AnimationRefused("That file is not a valid image")
            if index >= MAX_ANIMATION_FRAMES:
                raise AnimationRefused(
                    f"Animation too long ({MAX_ANIMATION_FRAMES} frames max)")
            width, height = im.size   # a GIF frame can grow the canvas
            spent += width * height
            if width * height > max_frame_pixels or spent > MAX_ANIMATION_PIXELS:
                raise AnimationRefused("Animation too large")
            if im.mode not in _MODES:
                raise AnimationRefused("That animation's colour format is not supported")
            if index == 0 and hidden_first:
                index += 1
                continue
            try:
                im.load()
            except Image.DecompressionBombError:
                raise AnimationRefused("Image too large")
            except Exception:
                # Truncated or corrupt pixel data. Pillow's default is to refuse a
                # truncated file rather than pad it, and that default is relied on.
                raise AnimationRefused("That file is not a valid image")
            alpha = alpha or _has_alpha(im)
            frames.append(_clean_frame(im))
            # An APNG's delay is a fraction (1/60 s is 16.67 ms): round, never cut.
            durations.append(round(float(im.info.get("duration") or 0)))
            index += 1
    if not frames:
        raise AnimationRefused("That file is not a valid image")
    return frames, durations, loop, alpha


def sanitize_animation(data: bytes, kind: str, max_frame_pixels: int):
    """`data` (a GIF, WebP or PNG, animated or not) written again with only its
    frames, timing, loop count and transparency. Returns (bytes, first frame);
    the first frame is a clean RGB/RGBA image the derivatives can be made from.
    Raises AnimationRefused for anything it cannot do safely."""
    if kind not in _FORMATS:
        raise AnimationRefused("That file is not a valid image")
    frames, durations, loop, alpha = _decode(data, kind, max_frame_pixels)
    if not alpha:
        for i, frame in enumerate(frames):   # in place: one extra frame at a time
            frames[i] = frame.convert("RGB")

    options = {"save_all": True, "append_images": frames[1:],
               "duration": durations if len(frames) > 1 else durations[0]}
    if kind == "gif":
        # Each frame is the whole picture, so with transparency every frame is
        # drawn on a cleared canvas (disposal 2): drawn over the last one, a pixel
        # that turns transparent would keep showing the previous frame.
        options["disposal"] = 2 if alpha else 1
        if loop is not None:
            options["loop"] = loop
    elif kind == "webp":
        # A lossless original (a sticker, a drawing) stays lossless, so it keeps
        # its exact pixels; a lossy one is written at the quality a still gets.
        lossless = b"VP8L" in data and b"VP8 " not in data
        options.update(loop=int(loop or 0), method=4, lossless=lossless,
                       quality=100 if lossless else 85)
    else:
        # Blend "source": a frame replaces the pixels it covers, alpha included,
        # so a pixel that turns transparent does so.
        options.update(loop=int(loop or 0), optimize=True, disposal=0, blend=0)
    out = io.BytesIO()
    try:
        frames[0].save(out, _FORMATS[kind], **options)
    except Exception:
        raise AnimationRefused("That file is not a valid image")
    return out.getvalue(), frames[0]


# -- what a stored file carries beyond its pictures --------------------------------
#
# The blocks each format needs to show an animation. Anything else in a file is
# reported by foreign_blocks: reprocess_animations.py uses it to find the stored
# animations that still carry metadata, and the tests use it to prove a written
# file holds nothing but these.
_GIF_APPS = {b"NETSCAPE2.0", b"ANIMEXTS1.0"}          # the loop count
_WEBP_CHUNKS = {b"VP8X", b"ANIM", b"ANMF", b"VP8 ", b"VP8L", b"ALPH"}
_PNG_CHUNKS = {b"IHDR", b"PLTE", b"IDAT", b"IEND", b"tRNS", b"acTL", b"fcTL", b"fdAT"}


def _gif_foreign(d: bytes) -> list:
    found = []
    flags = d[10]
    pos = 13 + (3 << ((flags & 7) + 1) if flags & 0x80 else 0)
    while True:
        block = d[pos]
        if block == 0x3B:                                  # trailer
            if d[pos + 1:].strip(b"\x00"):
                found.append("data after the end")
            return found
        if block == 0x2C:                                  # a frame
            flags = d[pos + 9]
            pos += 10 + (3 << ((flags & 7) + 1) if flags & 0x80 else 0) + 1
            ident = None
        elif block == 0x21:                                # an extension
            label = d[pos + 1]
            pos += 2
            ident = d[pos + 1:pos + 1 + d[pos]] if label == 0xFF else None
            if label == 0xFE:
                found.append("comment")
            elif label == 0x01:
                found.append("plain text")
            elif label == 0xFF and ident not in _GIF_APPS:
                found.append("application " + ident.decode("latin-1", "replace"))
            elif label not in (0xF9, 0xFF):
                found.append(f"extension 0x{label:02x}")
        else:
            found.append("unknown block")
            return found
        while d[pos]:                                      # data sub-blocks
            pos += 1 + d[pos]
        pos += 1


def _riff_foreign(d: bytes, allowed: set, start: int, end: int) -> list:
    found = []
    pos = start
    while pos + 8 <= end:
        fourcc, size = d[pos:pos + 4], int.from_bytes(d[pos + 4:pos + 8], "little")
        if pos + 8 + size > end:
            found.append("truncated")
            return found
        if fourcc == b"ANMF":
            # A frame's own chunks can hold unknown ones too.
            found += _riff_foreign(d, allowed, pos + 8 + 16, pos + 8 + size)
        elif fourcc not in allowed:
            found.append(fourcc.decode("latin-1", "replace").strip())
        pos += 8 + size + (size & 1)
    return found


def _png_foreign(d: bytes) -> list:
    found = []
    pos = 8
    while pos + 8 <= len(d):
        size, kind = int.from_bytes(d[pos:pos + 4], "big"), d[pos + 4:pos + 8]
        if kind not in _PNG_CHUNKS:
            found.append(kind.decode("latin-1", "replace"))
        pos += 12 + size
        if kind == b"IEND":
            if d[pos:]:
                found.append("data after the end")
            return found
    found.append("truncated")
    return found


def foreign_blocks(data: bytes, kind: str) -> list:
    """Names of the blocks in `data` that are not needed to show it: EXIF, XMP,
    ICC, comments, text, application extensions, data after the end. [] means
    the file holds pictures, timing, loop and transparency only."""
    try:
        if kind == "gif":
            return _gif_foreign(data)
        if kind == "webp":
            return _riff_foreign(data, _WEBP_CHUNKS, 12, len(data))
        if kind == "png":
            return _png_foreign(data)
    except IndexError:
        return ["truncated"]
    raise ValueError(kind)
