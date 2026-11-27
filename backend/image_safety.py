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

The model covers nudity and sexual content only. Violence and gore are left
to traveller reports and admin review: no small offline model does them well.

OpenCV runs it (cv2.dnn), already a dependency for the Connect person check,
so nothing new is installed. It loads on first use, never at import:
test_startup_cost.py holds the line on what a worker may load by starting.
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

SAFE = "safe"
UNCERTAIN = "uncertain"
REJECTED = "rejected"
UNCHECKED = "unchecked"          # the check could not run

_net = None
_np = None
_load_failed = False
_lock = threading.Lock()   # loading, and cv2's Net is not safe across threads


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
    """(verdict, scores) for a PIL image; (UNCHECKED, None) when it can't run."""
    scores = classify(img)
    if scores is None:
        return UNCHECKED, None
    return verdict(scores), scores
