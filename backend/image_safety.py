"""The server's own check that an uploaded photo is not adult content.

The app checks every photo on the phone before it uploads (owner request,
2026-11-27), but a client can be modified or bypassed, so the server checks
again before anything is stored. Both run the same model with the same rule:

- the model is the MobileNetV2 NSFW classifier from GantMan/nsfw_model
  (MIT; models/NSFW_MODEL_LICENSE.txt). Five scores that sum to 1:
  drawings, hentai, neutral, porn, sexy.
- `verdict` turns them into safe / uncertain / rejected. A high "sexy" score
  on its own is safe: that is swimwear and beachwear, which the owner said
  must not be blocked. The app's copy (lib/services/photo_safety.dart)
  carries the same numbers, and a test on each side pins them.

That model covers sexual content only. The server adds separate checks
for graphic violence and for nudity (owner, 2026-11-27): CLIP (OpenAI, MIT;
the quantised ONNX conversion Xenova/clip-vit-base-patch32) scores each
photo against plain descriptions (models/clip_prompts.json, precomputed),
and a high "violence" or "nudity" score holds the photo for manual review.
It never refuses one on its own: a zero-shot score misfires on Holi colours,
a butcher's stall or a war memorial, and a person decides those. Too large
for the app (85 MB), so this half is the server's alone.

OpenCV runs the NSFW model (cv2.dnn, already a dependency); onnxruntime runs
CLIP. Both load on first use, never at import: test_startup_cost.py holds the
line on what a worker may load by starting.
"""
from __future__ import annotations

import hashlib
import logging
import os
import threading
from typing import Optional

log = logging.getLogger("goyo.image_safety")

MODEL_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                          "models", "nsfw_mobilenet_v2_140_224.pb")
# A file swapped or truncated on disk is not checked against at all: a wrong
# model that loads would answer confidently and wrongly.
MODEL_SHA256 = "d194af6d2d3a98cd16c15934480f86c21148c8bc273d9ec79f3a2ff0e9efd54d"
CLASSES = ("drawings", "hentai", "neutral", "porn", "sexy")
INPUT_SIZE = 224

# The rule. Keep in step with lib/services/photo_safety.dart.
REJECT_EXPLICIT = 0.80           # porn + hentai at or above: refused
UNCERTAIN_EXPLICIT = 0.35        # porn + hentai at or above: held for review
UNCERTAIN_SEXY = 0.85            # very "sexy" ...
UNCERTAIN_SEXY_EXPLICIT = 0.20   # ... with some explicit score as well: held

# The CLIP half: graphic violence and nudity, each held for review at or
# above its line. Calibrated on 155 real travel photos (the website's and
# every published spot picture): highest violence 0.33, highest nudity 0.16.
CLIP_MODEL_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                               "models", "clip_vit_b32_vision_quantized.onnx")
CLIP_MODEL_SHA256 = "583fd1110a514667812fee7d684952aaf82a99b959760c8d7dca7e0ab9839299"
CLIP_PROMPTS_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                 "models", "clip_prompts.json")
VIOLENCE_REVIEW = 0.50
NUDITY_REVIEW = 0.50


def clip_enabled() -> bool:
    """The CLIP check runs only when GOYO_PHOTO_CLIP=1. It needs about 210 MB
    more memory, and the 1 GB production VM had 382 MB free when it was
    built (owner, 2026-11-27: ship it off, switch it on after the move to
    the larger VM). Read on every call, so the switch needs no code change.
    Off is not "unchecked": the photo is judged by the NSFW model alone."""
    return os.getenv("GOYO_PHOTO_CLIP", "").strip().lower() in ("1", "true",
                                                                 "yes", "on")
_CLIP_MEAN = (0.48145466, 0.4578275, 0.40821073)
_CLIP_STD = (0.26862954, 0.26130258, 0.27577711)

SAFE = "safe"
UNCERTAIN = "uncertain"
REJECTED = "rejected"
UNCHECKED = "unchecked"          # the check could not run

_net = None
_np = None
_load_failed = False
_lock = threading.Lock()   # loading, and cv2's Net is not safe across threads

_clip = None               # (onnxruntime session, prompt embeddings, categories)
_clip_failed = False
_clip_lock = threading.Lock()


def verdict(scores: dict) -> str:
    """safe, uncertain or rejected, from the model's five scores."""
    explicit = float(scores.get("porn", 0.0)) + float(scores.get("hentai", 0.0))
    sexy = float(scores.get("sexy", 0.0))
    if explicit >= REJECT_EXPLICIT:
        return REJECTED
    if explicit >= UNCERTAIN_EXPLICIT:
        return UNCERTAIN
    if sexy >= UNCERTAIN_SEXY and explicit >= UNCERTAIN_SEXY_EXPLICIT:
        return UNCERTAIN
    return SAFE


def _load():
    """The network, loaded once; None when it cannot be (missing or altered
    file, or OpenCV unable to read it). Called with _lock held."""
    global _net, _np, _load_failed
    if _net is not None or _load_failed:
        return _net
    try:
        with open(MODEL_PATH, "rb") as fh:
            blob = fh.read()
        if hashlib.sha256(blob).hexdigest() != MODEL_SHA256:
            raise ValueError("model file does not match its checksum")
        import cv2
        import numpy
        net = cv2.dnn.readNetFromTensorflow(MODEL_PATH)
        _np = numpy
        _net = net
    except Exception as exc:  # noqa: BLE001 -- the caller treats this as unchecked
        _load_failed = True
        log.error("photo safety model unavailable: %s", exc)
    return _net


def _load_clip():
    """The CLIP vision model and the prompts, loaded once; None when they
    cannot be. Called with _clip_lock held."""
    global _clip, _clip_failed
    if _clip is not None or _clip_failed:
        return _clip
    try:
        with open(CLIP_MODEL_PATH, "rb") as fh:
            blob = fh.read()
        if hashlib.sha256(blob).hexdigest() != CLIP_MODEL_SHA256:
            raise ValueError("CLIP model file does not match its checksum")
        import json
        import numpy
        import onnxruntime
        options = onnxruntime.SessionOptions()
        # One worker on a 1 GB box: one thread each way, and no arena that
        # keeps the peak allocation for the life of the process.
        options.intra_op_num_threads = 1
        options.inter_op_num_threads = 1
        options.enable_cpu_mem_arena = False
        session = onnxruntime.InferenceSession(
            blob, sess_options=options, providers=["CPUExecutionProvider"])
        del blob
        with open(CLIP_PROMPTS_PATH, encoding="utf-8") as fh:
            prompts = json.load(fh)["prompts"]
        embeddings = numpy.asarray([p["embedding"] for p in prompts],
                                   dtype=numpy.float32)
        _clip = (session, embeddings, [p["category"] for p in prompts], numpy)
    except Exception as exc:  # noqa: BLE001 -- the caller treats this as unchecked
        _clip_failed = True
        log.error("photo safety CLIP model unavailable: %s", exc)
    return _clip


def clip_categories(img) -> Optional[dict]:
    """{"violence": p, "nudity": p, "safe": p} for a PIL image (CLIP's
    zero-shot probabilities, summed per category), or None when it cannot
    run."""
    try:
        from PIL import Image
        rgb = img.convert("RGB")
        w, h = rgb.size
        scale = 224 / min(w, h)
        rgb = rgb.resize((max(224, round(w * scale)), max(224, round(h * scale))),
                         Image.BICUBIC)
        w, h = rgb.size
        left, top = (w - 224) // 2, (h - 224) // 2
        rgb = rgb.crop((left, top, left + 224, top + 224))
        with _clip_lock:
            loaded = _load_clip()
            if loaded is None:
                return None
            session, embeddings, categories, np = loaded
            x = np.asarray(rgb, dtype=np.float32) / 255.0
            x = (x - np.asarray(_CLIP_MEAN, dtype=np.float32)) / np.asarray(
                _CLIP_STD, dtype=np.float32)
            emb = session.run(None, {"pixel_values": x.transpose(2, 0, 1)[None]})[0][0]
        emb = emb / np.linalg.norm(emb)
        logits = 100.0 * (embeddings @ emb)
        probs = np.exp(logits - logits.max())
        probs = probs / probs.sum()
        out: dict = {}
        for category, p in zip(categories, probs):
            out[category] = out.get(category, 0.0) + float(p)
        if any(v != v for v in out.values()):
            return None
        return {k: round(v, 4) for k, v in out.items()}
    except Exception as exc:  # noqa: BLE001
        log.warning("photo safety CLIP check failed: %s", exc)
        return None


def review_flags(scores: Optional[dict]) -> list:
    """Which categories put a photo up for review: "sexual" (the NSFW
    model unsure), "violence" and "nudity" (CLIP at or above its line)."""
    if not scores:
        return []
    flags = []
    if all(k in scores for k in CLASSES) and verdict(scores) != SAFE:
        flags.append("sexual")
    if float(scores.get("violence", 0.0)) >= VIOLENCE_REVIEW:
        flags.append("violence")
    if float(scores.get("nudity", 0.0)) >= NUDITY_REVIEW:
        flags.append("nudity")
    return flags


def classify(img) -> Optional[dict]:
    """The five scores for a PIL image, or None when the check cannot run."""
    try:
        from PIL import Image
        small = img.convert("RGB").resize((INPUT_SIZE, INPUT_SIZE),
                                          Image.BILINEAR)
        with _lock:
            net = _load()
            if net is None:
                return None
            x = _np.asarray(small, dtype=_np.float32) / 255.0
            net.setInput(x.transpose(2, 0, 1)[None].copy())   # NCHW
            out = net.forward()
        scores = {name: round(float(v), 4) for name, v in zip(CLASSES, out[0])}
        if any(v != v for v in scores.values()):   # NaN: not an answer
            return None
        return scores
    except Exception as exc:  # noqa: BLE001
        log.warning("photo safety check failed: %s", exc)
        return None


def check(img) -> tuple[str, Optional[dict]]:
    """(verdict, scores) for a PIL image, from both checks.

    - rejected: explicit sexual content (the NSFW model, sure of it);
    - uncertain: the NSFW model unsure, or CLIP's violence or nudity score
      at or above its line -- a person decides;
    - unchecked: either check could not run (and nothing above was found);
    - safe: both ran and found nothing.

    scores holds the five NSFW classes plus CLIP's violence / nudity / safe."""
    nsfw = classify(img)
    if nsfw is not None and verdict(nsfw) == REJECTED:
        return REJECTED, nsfw
    use_clip = clip_enabled()
    clip = clip_categories(img) if use_clip else None
    scores = {**(nsfw or {}), **({f"clip_{k}" if k == "safe" else k: v
                                  for k, v in clip.items()} if clip else {})}
    if review_flags(scores):
        return UNCERTAIN, scores
    if nsfw is None or (use_clip and clip is None):
        return UNCHECKED, scores or None
    return SAFE, scores
