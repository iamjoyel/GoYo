"""The photo safety check itself (image_safety; owner request, 2026-11-27).

The rule that turns the model's five scores into safe / uncertain / rejected,
pinned to the same numbers as the app's copy (lib/services/photo_safety.dart);
the model file, pinned by checksum; the real model on real travel photos (the
website's own), which must come out safe; and a check that cannot run, which
must say so rather than guess.

No explicit image is fetched or kept anywhere for a test: how well the model
catches them is its published behaviour, not something proven here.
"""
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import image_safety  # noqa: E402
from PIL import Image  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
PHOTOS = os.path.join(HERE, "..", "GoYo website", "frontend", "public", "photos")


def scores(**kw):
    out = {"drawings": 0.0, "hentai": 0.0, "neutral": 0.0, "porn": 0.0,
           "sexy": 0.0}
    out.update(kw)
    return out


# ── the rule ─────────────────────────────────────────────────────────────────

def test_the_thresholds_are_the_ones_the_app_uses():
    # lib/services/photo_safety.dart carries the same four numbers; its own
    # test pins them there. Change both or neither.
    assert image_safety.REJECT_EXPLICIT == 0.80
    assert image_safety.UNCERTAIN_EXPLICIT == 0.35
    assert image_safety.UNCERTAIN_SEXY == 0.85
    assert image_safety.UNCERTAIN_SEXY_EXPLICIT == 0.20
    assert image_safety.CLASSES == ("drawings", "hentai", "neutral", "porn",
                                    "sexy")


@pytest.mark.parametrize("given,expected", [
    (scores(neutral=0.98, drawings=0.02), "safe"),
    (scores(drawings=0.9, neutral=0.1), "safe"),
    # Swimwear and beachwear read as "sexy": not blocked on that alone.
    (scores(sexy=0.97, neutral=0.03), "safe"),
    (scores(sexy=0.80, porn=0.15, neutral=0.05), "safe"),
    (scores(sexy=0.86, porn=0.10, hentai=0.10), "uncertain"),
    (scores(porn=0.35, neutral=0.65), "uncertain"),
    (scores(porn=0.20, hentai=0.20, neutral=0.6), "uncertain"),
    (scores(porn=0.79, neutral=0.21), "uncertain"),
    (scores(porn=0.80, neutral=0.20), "rejected"),
    (scores(porn=0.50, hentai=0.40, sexy=0.10), "rejected"),
    (scores(hentai=0.95, drawings=0.05), "rejected"),
])
def test_the_verdict_rule(given, expected):
    assert image_safety.verdict(given) == expected


# ── the model ────────────────────────────────────────────────────────────────

def test_the_model_file_is_the_one_pinned():
    import hashlib
    with open(image_safety.MODEL_PATH, "rb") as fh:
        assert hashlib.sha256(fh.read()).hexdigest() == image_safety.MODEL_SHA256


@pytest.mark.parametrize("name", ["hero-800.webp", "about-800.webp",
                                  "howto-800.webp", "saved-800.webp",
                                  "hero-p-800.webp", "about-p-800.webp"])
def test_real_travel_photos_are_safe(real_photo_check, name):
    verdict, found = real_photo_check.check(Image.open(os.path.join(PHOTOS, name)))
    assert verdict == "safe", found
    assert set(found) == set(image_safety.CLASSES)
    assert abs(sum(found.values()) - 1.0) < 0.01


def test_a_check_that_cannot_run_says_so(real_photo_check, monkeypatch,
                                         tmp_path):
    missing = tmp_path / "gone.pb"
    monkeypatch.setattr(real_photo_check, "MODEL_PATH", str(missing))
    monkeypatch.setattr(real_photo_check, "_net", None)
    monkeypatch.setattr(real_photo_check, "_load_failed", False)
    assert real_photo_check.check(Image.new("RGB", (50, 50))) == ("unchecked",
                                                                   None)


def test_an_altered_model_file_is_not_used(real_photo_check, monkeypatch,
                                           tmp_path):
    altered = tmp_path / "altered.pb"
    with open(image_safety.MODEL_PATH, "rb") as fh:
        altered.write_bytes(fh.read() + b"\0")
    monkeypatch.setattr(real_photo_check, "MODEL_PATH", str(altered))
    monkeypatch.setattr(real_photo_check, "_net", None)
    monkeypatch.setattr(real_photo_check, "_load_failed", False)
    assert real_photo_check.check(Image.new("RGB", (50, 50)))[0] == "unchecked"


# ── the CLIP half: graphic violence and nudity, held for review ─────────────

def test_the_clip_files_are_the_ones_pinned():
    import hashlib
    import json
    with open(image_safety.CLIP_MODEL_PATH, "rb") as fh:
        assert hashlib.sha256(fh.read()).hexdigest() == image_safety.CLIP_MODEL_SHA256
    with open(image_safety.CLIP_PROMPTS_PATH, encoding="utf-8") as fh:
        prompts = json.load(fh)["prompts"]
    assert {p["category"] for p in prompts} == {"violence", "nudity", "safe"}
    for p in prompts:
        assert len(p["embedding"]) == 512
        assert abs(sum(x * x for x in p["embedding"]) - 1.0) < 1e-3


def test_the_review_lines():
    assert image_safety.VIOLENCE_REVIEW == 0.50
    assert image_safety.NUDITY_REVIEW == 0.50


@pytest.mark.parametrize("given,expected", [
    (scores(neutral=1.0), []),
    (scores(neutral=1.0) | {"violence": 0.49, "nudity": 0.49}, []),
    (scores(neutral=1.0) | {"violence": 0.50}, ["violence"]),
    (scores(neutral=1.0) | {"nudity": 0.7}, ["nudity"]),
    (scores(porn=0.4, neutral=0.6) | {"violence": 0.9}, ["sexual", "violence"]),
    ({"violence": 0.6}, ["violence"]),      # CLIP alone, no NSFW scores
])
def test_review_flags(given, expected):
    assert image_safety.review_flags(given) == expected


def test_clip_is_off_unless_switched_on(real_photo_check, monkeypatch):
    called = []
    monkeypatch.delenv("GOYO_PHOTO_CLIP", raising=False)
    monkeypatch.setattr(real_photo_check, "clip_categories",
                        lambda img: called.append(1) or {"violence": 0.99})
    img = Image.open(os.path.join(PHOTOS, "hero-800.webp"))
    verdict, found = real_photo_check.check(img)
    assert verdict == "safe", "off is not unchecked: the NSFW model decides"
    assert called == []
    assert "violence" not in found


def test_violence_or_nudity_hold_a_photo_for_review(real_photo_check, monkeypatch):
    monkeypatch.setenv("GOYO_PHOTO_CLIP", "1")
    img = Image.open(os.path.join(PHOTOS, "hero-800.webp"))
    monkeypatch.setattr(real_photo_check, "clip_categories",
                        lambda img: {"violence": 0.8, "nudity": 0.05, "safe": 0.15})
    verdict, found = real_photo_check.check(img)
    assert verdict == "uncertain", "held for a person, never refused by CLIP"
    assert image_safety.review_flags(found) == ["violence"]
    monkeypatch.setattr(real_photo_check, "clip_categories",
                        lambda img: {"violence": 0.02, "nudity": 0.6, "safe": 0.38})
    assert real_photo_check.check(img)[0] == "uncertain"


def test_a_clip_check_that_cannot_run_is_unchecked(real_photo_check, monkeypatch):
    monkeypatch.setenv("GOYO_PHOTO_CLIP", "1")
    monkeypatch.setattr(real_photo_check, "clip_categories", lambda img: None)
    img = Image.open(os.path.join(PHOTOS, "hero-800.webp"))
    assert real_photo_check.check(img)[0] == "unchecked"


@pytest.mark.parametrize("name", ["hero-800.webp", "about-800.webp",
                                  "howto-800.webp", "saved-p-800.webp"])
def test_real_travel_photos_pass_the_clip_check(real_photo_check, monkeypatch,
                                                name):
    monkeypatch.setenv("GOYO_PHOTO_CLIP", "1")
    verdict, found = real_photo_check.check(Image.open(os.path.join(PHOTOS, name)))
    assert verdict == "safe", found
    assert found["violence"] < image_safety.VIOLENCE_REVIEW
    assert found["nudity"] < image_safety.NUDITY_REVIEW
