from fastapi import FastAPI, Depends, HTTPException, File, UploadFile, Form, WebSocket, WebSocketDisconnect, Query, Request, Response
from fastapi.responses import RedirectResponse, JSONResponse, StreamingResponse, HTMLResponse
from fastapi.middleware.cors import CORSMiddleware
from fastapi.middleware.gzip import GZipMiddleware
from fastapi.staticfiles import StaticFiles
from fastapi.encoders import jsonable_encoder
from fastapi.exceptions import RequestValidationError
import anyio
from starlette.middleware.base import BaseHTTPMiddleware
import re
from pydantic import BaseModel, Field, StringConstraints, field_validator, model_validator
import animated_images
import key_service
import logging
import knowledge_pipeline
from fuzzy_search import rank as fuzzy_rank
import place_signals
import account_ownership
import admin_roles
import preferences
import push_service
import cdn_purge
import image_safety
import share_page
from retention import run_retention
import dataclasses
import functools
from itinerary.plan import plan_trip
from itinerary.requirements import RequirementsError, build_requirements
from itinerary import osm_venues as itinerary_osm_venues
from itinerary import needs as itinerary_needs
from itinerary import weather as itinerary_weather
from itinerary import travel_time as itinerary_travel_time
from itinerary.hours import resolve_week as itinerary_resolve_week
from trails.osm_path import osm_route as trails_osm_route
from trails.summary import summarise as trails_summarise
from trails.timing import hike_minutes as trails_hike_minutes
from trails.timing import normalise_terrain as trails_normalise_terrain
from sqlalchemy import create_engine, Column, Integer, String, Boolean, Float, UniqueConstraint, ForeignKey, Table, Text, case, text, func, and_, or_, exists, select, literal, cast
from sqlalchemy.exc import IntegrityError, SQLAlchemyError
from sqlalchemy.ext.declarative import declarative_base
from sqlalchemy.orm import sessionmaker, Session, relationship, selectinload
from typing import Annotated, List, Literal, Optional, Tuple, Union
import asyncio
import base64
import bcrypt
import csv
import hashlib
import hmac
import io
import ipaddress
import os
import uuid
import math
import random
import secrets
import threading
import time
from array import array
from collections import Counter, deque
from concurrent.futures import ThreadPoolExecutor
from itertools import islice
import urllib.request
import urllib.parse
import json as pyjson
from datetime import datetime, timedelta, timezone as dt_timezone
import jwt
import requests
from google.oauth2 import id_token
from google.oauth2 import service_account
from google.auth.transport import requests as google_requests
from google.auth.transport.requests import AuthorizedSession

# Load a local .env (gitignored) if present, so `python main.py` picks up
# secrets/config in dev. In production the process manager/container injects
# the same variables directly — load_dotenv is a no-op when there's no file.
try:
    from dotenv import load_dotenv
    load_dotenv()
except ImportError:
    pass

# Database configuration.
#   Local/dev  -> defaults to the bundled SQLite file.
#   Production -> set GOYO_DATABASE_URL to a managed Postgres instance, e.g.
#     postgresql+psycopg2://user:pass@host:5432/goyo
# NEVER point production at the same database used for tests/dev.
log = logging.getLogger("goyo")

SQLALCHEMY_DATABASE_URL = os.getenv("GOYO_DATABASE_URL", "sqlite:///./goyo.db")

# ── Refuse to run against a real database on settings that fail open ─────────
# Defined here, not beside the JWT code below, because the check has to run before
# the engine is built or anything touches the database.
_JWT_DEV_DEFAULT = "goyo_secret_key_for_jwt_session_tokens"
_MIN_SECRET_CHARS = 32

def production_config_problems(env, database_url) -> list:
    """What makes this process unsafe to run against a real database; empty when
    there is nothing.

    A server whose database is not SQLite is a production server. Four settings were
    safe only if somebody remembered them, and each failed OPEN when missing (audit
    2026-10-31, finding 3):

      * GOYO_JWT_SECRET fell back to a string in the source. The source ships inside
        the backend image, so a server that lost the variable would sign every
        session, an admin's included, with a key anyone can read.
      * GOYO_KEY_WRAP_SECRET fell back the same way, which makes every Connect chat
        key unwrappable.
      * An empty GOOGLE_CLIENT_IDS skipped the audience check, so a Google ID token
        issued to ANY app signed in.
      * GOYO_SEED_SAMPLE defaulted to ON, which creates sample users, an Admin with a
        known password among them.

    "Weak" is missing, the built-in default, or under _MIN_SECRET_CHARS (the recipe in
    .env.example, secrets.token_urlsafe(48), gives 64). SQLite is local development and
    the test suite, which keep their defaults. A message names a setting and never its
    value. Takes `env` so it can be tested without touching the real one.
    """
    if database_url.startswith("sqlite"):
        return []

    def weak(name, default):
        value = (env.get(name) or "").strip()
        return not value or value == default or len(value) < _MIN_SECRET_CHARS

    problems = []
    if weak("GOYO_JWT_SECRET", _JWT_DEV_DEFAULT):
        problems.append(
            f"GOYO_JWT_SECRET is missing, the built-in default or under "
            f"{_MIN_SECRET_CHARS} characters: anyone could forge a session, an "
            f"admin's included")
    if weak("GOYO_KEY_WRAP_SECRET", key_service._WRAP_DEV_DEFAULT):
        problems.append(
            f"GOYO_KEY_WRAP_SECRET is missing, the built-in default or under "
            f"{_MIN_SECRET_CHARS} characters: every Connect chat key could be "
            f"unwrapped")
    if not any(c.strip() for c in (env.get("GOOGLE_CLIENT_IDS") or "").split(",")):
        problems.append(
            "GOOGLE_CLIENT_IDS is empty: Google sign-in would accept an ID token "
            "issued to any app")
    if env.get("GOYO_SEED_SAMPLE", "0") not in ("0", "false", "False"):
        problems.append(
            "GOYO_SEED_SAMPLE is on: it creates sample users, an Admin with a "
            "known password among them")
    return problems

_config_problems = production_config_problems(os.environ, SQLALCHEMY_DATABASE_URL)
if _config_problems:
    raise SystemExit(
        "refusing to start against a managed database:\n  - "
        + "\n  - ".join(_config_problems)
        + "\nSet them in backend/.env (see .env.example). Nothing was changed.")

# check_same_thread is a SQLite-only argument; omit it for other backends.
# The database pooler takes 15 clients in all, shared by every worker; one is left
# for a person with a SQL prompt. Past the limit a request waits its turn rather
# than being refused by the pooler.
_DB_CONNECTIONS = max(5, 14 // max(1, int(os.getenv("WEB_CONCURRENCY") or 1)))
_engine_kwargs = (
    {"connect_args": {"check_same_thread": False}}
    if SQLALCHEMY_DATABASE_URL.startswith("sqlite")
    else {"pool_pre_ping": True, "pool_size": 5, "max_overflow": _DB_CONNECTIONS - 5}
)
engine = create_engine(SQLALCHEMY_DATABASE_URL, **_engine_kwargs)
SessionLocal = sessionmaker(autocommit=False, autoflush=False, bind=engine)
Base = declarative_base()

def get_password_hash(password):
    return bcrypt.hashpw(password.encode('utf-8'), bcrypt.gensalt()).decode('utf-8')

# bcrypt 5 raises ValueError past 72 bytes (older releases silently truncated), so
# a route that hashes a password it was handed checks this first, or a long
# passphrase is a 500. Bytes of UTF-8, not characters: 25 x "€" is 75 bytes.
PASSWORD_MAX_BYTES = 72
PASSWORD_TOO_LONG = ("Password must be at most 72 bytes — fewer characters "
                     "if it uses accents or emoji")

def require_password_fits(password):
    if len(password.encode('utf-8')) > PASSWORD_MAX_BYTES:
        raise HTTPException(status_code=400, detail=PASSWORD_TOO_LONG)

def verify_password(plain_password, hashed_password):
    # bcrypt.checkpw raises ValueError on a stored hash that isn't valid bcrypt
    # (empty/malformed). Treat that as a failed check, not a 500 -- otherwise a
    # bad hash turns login into a crash and a 500-vs-401 account-existence oracle.
    try:
        return bcrypt.checkpw(plain_password.encode('utf-8'),
                              (hashed_password or '').encode('utf-8'))
    except (ValueError, TypeError):
        return False

# ── Data sanitization & validation ───────────────────────────────────────────
#
# Every entry point funnels through here: JSON bodies, query strings, headers
# and cookies pass the sanitizing middleware below; usernames/emails/phones
# are format-validated at their endpoints; uploads are renamed + content-
# sniffed; third-party (Nominatim/OAuth) strings are scrubbed before use.

# <script> in any spelling (<script, < script, <ScRiPt, missing closer) plus
# the matching closing tags — stripped from every inbound string.
_SCRIPT_TAG_RE = re.compile(
    r"<\s*/?\s*script\b[^>]*>?", re.IGNORECASE | re.DOTALL)
# Other direct HTML/JS execution vectors commonly smuggled through text
# fields. Event handlers (onerror=…) only matter inside markup, which the
# tag strip already neutralises.
_JS_VECTOR_RE = re.compile(
    r"javascript\s*:|vbscript\s*:|data\s*:\s*text/html", re.IGNORECASE)
# Null bytes and C0 control chars (keep \n and \t for multi-line fields).
_CONTROL_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")

def sanitize_text(value: str) -> str:
    """Neutralise script tags / JS URLs / control chars in one string."""
    if not isinstance(value, str):
        return value
    cleaned = _CONTROL_RE.sub("", value)
    # Loop: stripping can reveal nested payloads (<scr<script>ipt>).
    while True:
        stripped = _SCRIPT_TAG_RE.sub("", cleaned)
        stripped = _JS_VECTOR_RE.sub("", stripped)
        if stripped == cleaned:
            return cleaned
        cleaned = stripped

def deep_sanitize(data):
    """Recursively sanitize every string inside a JSON-shaped structure."""
    if isinstance(data, str):
        return sanitize_text(data)
    if isinstance(data, list):
        return [deep_sanitize(v) for v in data]
    if isinstance(data, dict):
        return {k: deep_sanitize(v) for k, v in data.items()}
    return data

def looks_malicious(value: str) -> bool:
    """Hard-reject check for channels where scripts can never be legitimate
    (query strings, headers, cookies, filenames)."""
    lowered = value.lower()
    return "<script" in lowered or "\x00" in value or "javascript:" in lowered

# Format validators ("validate all data is in correct format").
USERNAME_RE = re.compile(r"^[A-Za-z0-9_]{3,30}$")
EMAIL_RE = re.compile(r"^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$")
PHONE_RE = re.compile(r"^\+?[0-9][0-9 \-()]{5,19}$")
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")

def validate_username(name: str) -> str:
    name = (name or "").strip()
    if not USERNAME_RE.fullmatch(name):
        raise HTTPException(
            status_code=400,
            detail="Username may only contain letters, numbers and _ (3-30 characters)")
    return name

def validate_email_format(email: str) -> str:
    email = (email or "").strip().lower()
    if len(email) > 254 or not EMAIL_RE.fullmatch(email):
        raise HTTPException(status_code=400, detail="Invalid email address format")
    return email

# ITU E.164: a full international number is at most 15 digits, country code
# included. Seven is the shortest in real use.
PHONE_DIGITS_MAX = 15
PHONE_DIGITS_MIN = 7

def validate_phone(phone: str) -> str:
    """Shape AND digit count.

    PHONE_RE alone was not enough. It allows an optional +, one digit, then
    5-19 more characters of digits, spaces, hyphens and brackets -- so it
    counts CHARACTERS, and the formatting it deliberately permits inflates the
    count. "12345678901234567890", twenty digits and longer than any real
    number, matched it and was stored. Found by hand on a traveller card.
    """
    phone = (phone or "").strip()
    if not phone:
        return phone
    if not PHONE_RE.fullmatch(phone):
        raise HTTPException(status_code=400, detail="Invalid phone number format")
    digits = sum(c.isdigit() for c in phone)
    if digits > PHONE_DIGITS_MAX:
        raise HTTPException(
            status_code=400,
            detail=f"Phone number has too many digits ({PHONE_DIGITS_MAX} max)")
    if digits < PHONE_DIGITS_MIN:
        raise HTTPException(
            status_code=400,
            detail=f"Phone number is too short ({PHONE_DIGITS_MIN} digits min)")
    return phone

def validate_date_str(value: str, label: str = "Date") -> str:
    value = (value or "").strip()
    if not DATE_RE.fullmatch(value):
        raise HTTPException(status_code=400, detail=f"{label} must be YYYY-MM-DD")
    try:
        datetime.strptime(value, "%Y-%m-%d")
    except ValueError:
        raise HTTPException(status_code=400, detail=f"{label} is not a real date")
    return value

# Upload hardening: random name, extension whitelist, magic-byte sniffing,
# size cap. The client's filename is never trusted for anything.
_IMAGE_MAGIC = {
    "jpg": (b"\xff\xd8\xff",),
    "png": (b"\x89PNG\r\n\x1a\n",),
    "gif": (b"GIF87a", b"GIF89a"),
    "webp": (b"RIFF",),  # + WEBP at offset 8, checked below
}
MAX_UPLOAD_BYTES = 8 * 1024 * 1024  # 8 MB
# Cap on a picture's size in pixels, read from its header before anything decodes it
# (audit 2026-10-31, finding 10). Pillow's own guard cannot do this job: between 89
# and 179 million pixels it only WARNS, so a 144 MP picture was decoded in full, and
# above that it raises an error save_upload_image swallowed, storing the bomb as
# sent. Measured here, decoding 90 MP peaks near 440 MB in Pillow and 550 MB in
# OpenCV, 25 MP near 160 and 180: on a one-gigabyte single-worker box that is the
# difference between a slow upload and a dead API. 25 MP is 6000 x 4000, more than
# any photo that fits the 8 MB limit and 13 times what the app sends (its cropper
# writes at most 1200 x 1600).
MAX_UPLOAD_PIXELS = 25_000_000
# Cap on a JSON request body. The sanitizing middleware reads the whole body
# into memory before any handler runs, so an uncapped body is a cheap memory
# vector. 2 MB is orders of magnitude above any legitimate JSON payload; large
# uploads are multipart (a different content-type) and keep their own 8 MB cap.
MAX_JSON_BODY_BYTES = 2 * 1024 * 1024  # 2 MB
# Cap on ANY request body, JSON or multipart, enforced by RequestBodyGuard before a
# route (or SanitizationMiddleware) reads a byte: an 8 MB image plus the multipart
# framing around it. The Caddyfile's request_body is a little larger, so it only
# catches what gets past this one.
MAX_REQUEST_BODY_BYTES = MAX_UPLOAD_BYTES + 1024 * 1024  # 9 MB
# Evidence and support attachments (case_files) may be 10 MB each, the owner's
# choice (2026-12-06), so their two upload routes, and only those, get a body
# cap to match. The Caddyfile makes the same exception.
CASE_FILE_MAX_BYTES = 10 * 1024 * 1024
CASE_FILE_REQUEST_BODY_BYTES = CASE_FILE_MAX_BYTES + 1024 * 1024  # 11 MB
CASE_FILE_UPLOAD_PATHS = ("/api/app/support/files", "/api/admin/support/files")

# ── Media storage backend ────────────────────────────────────────────────
# Cloudflare R2 (S3-compatible) when all five vars are set, else local disk.
# Every upload flows through save_upload_image / a MediaDeletionJob, and the DB
# ALWAYS stores a relative "/uploads/<key>" path. In R2 mode that path is a
# redirect to GOYO_R2_PUBLIC_BASE/<key> (see the route near the app mount),
# so the Flutter app and admin panel need no changes to switch backends.
R2_ENDPOINT = os.getenv("GOYO_R2_ENDPOINT", "").strip()
R2_ACCESS_KEY_ID = os.getenv("GOYO_R2_ACCESS_KEY_ID", "").strip()
R2_SECRET_ACCESS_KEY = os.getenv("GOYO_R2_SECRET_ACCESS_KEY", "").strip()
R2_BUCKET = os.getenv("GOYO_R2_BUCKET", "").strip()
R2_PUBLIC_BASE = os.getenv("GOYO_R2_PUBLIC_BASE", "").strip().rstrip("/")
_USE_R2 = all([R2_ENDPOINT, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY,
               R2_BUCKET, R2_PUBLIC_BASE])

_MIME_BY_KIND = {"jpg": "image/jpeg", "png": "image/png",
                 "gif": "image/gif", "webp": "image/webp"}

_r2 = None
def _r2_config():
    """botocore Config for R2. From botocore 1.36 every upload is sent as an
    `aws-chunked` body with a CRC32 trailer (and Content-MD5 is dropped) unless
    told otherwise; R2 documents only Content-MD5 for PutObject. `when_required`
    keeps the plain signed PUT that R2 is known to accept."""
    from botocore.config import Config as _BotoConfig
    return _BotoConfig(
        signature_version="s3v4",
        request_checksum_calculation="when_required",
        response_checksum_validation="when_required",
    )


def _r2_client():
    """Lazily build the boto3 S3 client for R2. Kept out of module import so
    dev/local runs never need boto3 installed."""
    global _r2
    if _r2 is None:
        import boto3
        _r2 = boto3.client(
            "s3",
            endpoint_url=R2_ENDPOINT,
            aws_access_key_id=R2_ACCESS_KEY_ID,
            aws_secret_access_key=R2_SECRET_ACCESS_KEY,
            region_name="auto",
            config=_r2_config(),
        )
    return _r2

# ── Responsive image variants ────────────────────────────────────────────────
#
# One 1600 px original used to serve every context — a 38 px map pin pulled the
# same ~290 KB file as the full-screen hero. Opening Explore fetched tens of
# them at once and saturated a phone's connection, which is why photos took
# minutes and why unrelated API calls queued behind them.
#
# So each upload also stores two smaller derivatives, in WebP (markedly smaller
# than JPEG at the same quality, decoded natively by Flutter on both platforms):
#
#     <uuid>.<kind>      original, long edge <= 1600 px   (unchanged)
#     <uuid>_md.webp     long edge <= 800 px              list/grid cards
#     <uuid>_th.webp     long edge <= 320 px              pins, thumbs, preview
#
# The keys are derived by CONVENTION, not stored in a column: adding a column
# needs a guarded ALTER (create_all never adds one) and that has taken this
# service down before. The backfill script gives every pre-existing image its
# derivatives too, so the convention always resolves and the client never pays
# a 404 round trip to discover that.
IMAGE_VARIANTS = {"md": (800, 82), "th": (320, 75)}


def variant_key(file_name: str, suffix: str) -> str:
    """`abc.jpg` + `th` -> `abc_th.webp`. The one place the naming lives."""
    stem = file_name.rsplit(".", 1)[0]
    return f"{stem}_{suffix}.webp"


# How long a CDN or a client may keep an upload. Every key is a fresh UUID and
# never rewritten, so a public place photo can be kept for a year. A PERSONAL
# photo (profile, Connect, visit) cannot be promised a year: it is erased when
# its owner replaces it or their account is purged, and Cloudflare goes on
# serving a cached copy after the bucket has deleted it, until the copy is
# purged or expires. A day bounds that if a purge ever fails, and the edge still
# serves the photo all day between revalidations. Voice clips set their own,
# private one (connect_voice_upload).
PUBLIC_MEDIA_CACHE_CONTROL = "public, max-age=31536000, immutable"
PERSONAL_MEDIA_CACHE_CONTROL = "public, max-age=86400"


def _put_object(file_name: str, data: bytes, content_type: str,
                cache_control: str = PUBLIC_MEDIA_CACHE_CONTROL):
    """Store one object, R2 in production or ./uploads locally."""
    if _USE_R2:
        _r2_client().put_object(
            Bucket=R2_BUCKET,
            Key=file_name,
            Body=data,
            ContentType=content_type,
            CacheControl=cache_control,
        )
    else:
        os.makedirs("uploads", exist_ok=True)
        with open(os.path.join("uploads", file_name), "wb") as buffer:
            buffer.write(data)


# Where private objects live when there is no R2: evidence/ (sealed case
# files). Never mounted, unlike ./uploads, which anyone can read locally.
PRIVATE_UPLOAD_DIR = "private_uploads"
# Never cached anywhere: a case file is read through an authenticated route,
# and the bucket only ever holds its ciphertext.
CASE_FILE_CACHE_CONTROL = "private, no-store"


def _local_object_path(key: str) -> str:
    """Where an object key lives on local disk."""
    root = PRIVATE_UPLOAD_DIR if key.startswith("evidence/") else "uploads"
    return os.path.join(root, *key.split("/"))


def _put_private_object(key: str, blob: bytes) -> None:
    """Store a sealed case file: R2 in production, PRIVATE_UPLOAD_DIR locally."""
    if _USE_R2:
        _r2_client().put_object(Bucket=R2_BUCKET, Key=key, Body=blob,
                                ContentType="application/octet-stream",
                                CacheControl=CASE_FILE_CACHE_CONTROL)
        return
    path = _local_object_path(key)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(blob)


def _get_private_object(key: str) -> Optional[bytes]:
    """A stored case file's sealed bytes, or None when it is not there. Any
    other storage failure raises: a file that could not be fetched is not a
    file that does not exist."""
    if _USE_R2:
        try:
            return _r2_client().get_object(Bucket=R2_BUCKET, Key=key)["Body"].read()
        except Exception as exc:
            if _storage_not_found(exc):
                return None
            raise
    try:
        with open(_local_object_path(key), "rb") as f:
            return f.read()
    except FileNotFoundError:
        return None


def _store_variants(file_name: str, img,
                    cache_control: str = PUBLIC_MEDIA_CACHE_CONTROL) -> None:
    """Write the _md/_th WebP derivatives beside the original.

    Best-effort by design: a derivative that fails to encode must never fail
    the upload, because the original is already stored and the client falls
    back to it. Failure costs bandwidth, not correctness.
    """
    from io import BytesIO
    for suffix, (max_px, quality) in IMAGE_VARIANTS.items():
        try:
            copy = img.copy()
            copy.thumbnail((max_px, max_px))
            if copy.mode not in ("RGB", "RGBA"):
                copy = copy.convert("RGB")
            out = BytesIO()
            copy.save(out, "WEBP", quality=quality, method=4)
            _put_object(variant_key(file_name, suffix), out.getvalue(),
                        "image/webp", cache_control)
        except Exception:
            pass


def _sanitized_animation(data: bytes, kind: str):
    """animated_images.sanitize_animation, with its refusal as the 400 to send.
    Never falls back to the original: that would publish its metadata."""
    try:
        return animated_images.sanitize_animation(data, kind, MAX_UPLOAD_PIXELS)
    except animated_images.AnimationRefused as refused:
        raise HTTPException(status_code=400, detail=str(refused))


def _check_image_bytes(data: bytes, max_bytes: int = MAX_UPLOAD_BYTES) -> str:
    """Everything that can be said about an upload from its bytes alone, before a
    decoder runs on it: the size, the type from the magic bytes, and the picture's
    dimensions from its header. Returns the type, or raises the 400 to send.

    Order is the point (audit 2026-10-31, finding 10). A bomb costs memory only when
    it is decoded, and OpenCV decodes more formats than we allow, at any size, so
    nothing may be decoded until all of this has passed."""
    if len(data) > max_bytes:
        raise HTTPException(
            status_code=400,
            detail=f"Image too large ({max_bytes // (1024 * 1024)} MB max)")
    if len(data) < 12:
        raise HTTPException(status_code=400, detail="That file is not a valid image")

    # Identify the real type from content, not the client filename.
    kind = None
    for ext, magics in _IMAGE_MAGIC.items():
        if any(data.startswith(m) for m in magics):
            if ext == "webp" and data[8:12] != b"WEBP":
                continue
            kind = "jpg" if ext == "jpg" else ext
            break
    if kind is None:
        raise HTTPException(
            status_code=400,
            detail="Unsupported image type — use JPEG, PNG, GIF or WebP")

    # The size its header claims: opening reads the header and no pixels. A header
    # Pillow cannot read is a size we cannot check, so it is refused too, or
    # OpenCV, which has decoders of its own, could be handed a picture nobody sized.
    from PIL import Image as _Img
    too_large = f"Image too large ({MAX_UPLOAD_PIXELS // 1_000_000} megapixels max)"
    try:
        with _Img.open(io.BytesIO(data)) as probe:
            width, height = probe.size
    except _Img.DecompressionBombError:
        raise HTTPException(status_code=400, detail=too_large)
    except Exception:
        raise HTTPException(status_code=400, detail="That file is not a valid image")
    if width * height > MAX_UPLOAD_PIXELS:
        raise HTTPException(status_code=400, detail=too_large)
    return kind


def save_upload_image(file: UploadFile, personal: bool = False) -> str:
    """Validate an uploaded image and store it under a random name.
    Returns the public /uploads/… URL. `personal` is for a photo of or by a
    traveller (profile, Connect, visit): it gets the short cache lifetime.
    Unchecked for content: the routes travellers upload through use
    _store_upload with a safety gate instead."""
    return _store_upload(file, personal)[0]


def _store_upload(file: UploadFile, personal: bool = False, gate=None):
    """save_upload_image's work, and the photo safety check when `gate` is
    given. The check runs on the clean decoded image (a GIF's first frame)
    BEFORE anything is stored; `gate(verdict, scores)` raises to refuse the
    photo, and whatever it returns comes back beside the URL."""
    data = file.file.read(MAX_UPLOAD_BYTES + 1)
    kind = _check_image_bytes(data)

    # Cost control: photos display at phone sizes — cap the long edge at
    # 1600 px and re-encode, cutting storage and bandwidth several-fold.
    # (Animations are not resized: animated_images bounds their cost instead.)
    #
    # Every JPEG, PNG and WebP is written again, not only the large ones: an image of
    # 1600 px or less used to be stored byte for byte, so whatever the phone (or the
    # cropper, which copies the GPS tags into its output) left in it was published
    # with it: the latitude and longitude of a selfie, the camera, the time. Writing
    # it again keeps the pixels and the colour profile and drops the rest (audit
    # 2026-10-31, finding 20).
    decoded = None
    if kind in ("jpg", "png", "webp"):
        from io import BytesIO
        from PIL import Image as _Img, ImageOps as _ImgOps
        try:
            img = _Img.open(BytesIO(data))
            img.load()
        except Exception:
            # The header was readable (_check_image_bytes) but the pixels are not.
            # Nothing can be written again, and keeping the original would keep its
            # metadata, so it is refused.
            raise HTTPException(status_code=400,
                                detail="That file is not a valid image")
        if kind != "jpg" and getattr(img, "is_animated", False):
            # An animated WebP or PNG is rebuilt from its frames, keeping only their
            # timing, the loop and transparency: one frame written again would end
            # the animation, and stored as sent it kept its GPS (owner report,
            # 2026-11-20). The derivatives are made from its clean first frame.
            # (A multi-picture JPEG, MPO, also says it is animated: it is a photo,
            # and the still path below writes its first picture.)
            data, decoded = _sanitized_animation(data, kind)
        else:
            # The camera's rotation lives in the metadata about to be dropped, and a
            # browser applies it from there: put it into the pixels first, or the
            # picture is shown on its side.
            img = _ImgOps.exif_transpose(img)
            if max(img.size) > 1600:
                img.thumbnail((1600, 1600))
            fmt = {"jpg": "JPEG", "png": "PNG", "webp": "WEBP"}[kind]
            options = {"optimize": True} if fmt == "PNG" else {"quality": 85}
            icc = img.info.get("icc_profile")
            if fmt == "JPEG" and img.mode not in ("RGB", "L"):
                img = img.convert("RGB")
                icc = None             # a CMYK or palette profile does not fit RGB
            if fmt == "JPEG" and icc:
                options["icc_profile"] = icc   # PNG and WebP carry theirs unasked
            out = BytesIO()
            img.save(out, fmt, **options)
            data = out.getvalue()
            decoded = img      # reused for the derivatives, decoded only once
    elif kind == "gif":
        # Every GIF, a still one too: a comment or an XMP extension rides along in
        # either. GIFs still get no derivatives (decoded stays None).
        data, _ = _sanitized_animation(data, kind)

    passed = None
    if gate is not None:
        frame = decoded
        if frame is None:
            # A GIF: judged by its first frame, as its thumbnail would be.
            try:
                from io import BytesIO
                from PIL import Image as _Img
                first = _Img.open(BytesIO(data))
                first.seek(0)
                frame = first.convert("RGB")
            except Exception:  # noqa: BLE001 -- unreadable: unchecked
                frame = None
        if frame is None:
            passed = gate(image_safety.UNCHECKED, None)
        else:
            passed = gate(*image_safety.check(frame))

    file_name = f"{uuid.uuid4()}.{kind}"
    cache_control = (PERSONAL_MEDIA_CACHE_CONTROL if personal
                     else PUBLIC_MEDIA_CACHE_CONTROL)
    _put_object(file_name, data,
                _MIME_BY_KIND.get(kind, "application/octet-stream"),
                cache_control)
    # GIFs are deliberately excluded: a resized frame would lose the animation.
    if decoded is not None:
        _store_variants(file_name, decoded, cache_control)
    return f"/uploads/{file_name}", passed


# Long edge of a stored case file: enough to read a screenshot's small print.
CASE_FILE_MAX_EDGE = 2400


def _store_case_file(db: Session, data: bytes, *, uploader: str,
                     uploader_id: Optional[int], user_id: Optional[int]):
    """Clean, seal and store an evidence image; returns its CaseFile row, added
    to `db` and unclaimed. Never commits.

    JPEG, PNG and WebP only, up to CASE_FILE_MAX_BYTES, checked from the bytes
    before anything decodes them (_check_image_bytes). Then written again: the
    camera's rotation goes into the pixels, the long edge is capped at
    CASE_FILE_MAX_EDGE, and everything else the file carried (location,
    camera, time) is dropped; an animation keeps its first frame. The clean
    bytes are sealed under the object's own key (key_service.seal_file), so
    the bucket, public through the CDN, holds only ciphertext.

    Not put through the photo safety check: proof of something explicit has
    to reach the admins."""
    kind = _check_image_bytes(data, CASE_FILE_MAX_BYTES)
    if kind not in ("jpg", "png", "webp"):
        raise HTTPException(status_code=400,
                            detail="Use a JPEG, PNG or WebP image")
    from PIL import Image as _Img, ImageOps as _ImgOps
    try:
        img = _Img.open(io.BytesIO(data))
        img.load()
    except Exception:
        raise HTTPException(status_code=400,
                            detail="That file is not a valid image")
    img = _ImgOps.exif_transpose(img)
    if max(img.size) > CASE_FILE_MAX_EDGE:
        img.thumbnail((CASE_FILE_MAX_EDGE, CASE_FILE_MAX_EDGE))
    fmt = {"jpg": "JPEG", "png": "PNG", "webp": "WEBP"}[kind]
    if fmt == "JPEG" and img.mode not in ("RGB", "L"):
        img = img.convert("RGB")
    elif fmt != "JPEG" and img.mode not in ("RGB", "RGBA", "L", "LA"):
        img = img.convert("RGBA")
    out = io.BytesIO()
    img.save(out, fmt, **({"optimize": True} if fmt == "PNG"
                          else {"quality": 88}))
    clean = out.getvalue()
    key = f"evidence/{uuid.uuid4()}.bin"
    _put_private_object(key, key_service.seal_file(key, clean))
    row = CaseFile(ref=_opaque_ref(), storage_key=key, user_id=user_id,
                   uploader=uploader, uploader_id=uploader_id,
                   content_type=_MIME_BY_KIND[kind], bytes=len(clean),
                   width=img.size[0], height=img.size[1],
                   sha256=hashlib.sha256(clean).hexdigest(),
                   created_at=datetime.now().isoformat())
    db.add(row)
    return row


def _case_file_response(row) -> Response:
    """A case file's clean bytes, never cached. 404 when the object is gone or
    will not open; 503 when storage could not be reached."""
    try:
        blob = _get_private_object(row.storage_key)
    except Exception:
        raise HTTPException(status_code=503,
                            detail="Couldn't load this file. Try again.")
    raw = key_service.open_file(row.storage_key, blob) if blob else None
    if raw is None:
        raise HTTPException(status_code=404, detail="File not found")
    return Response(content=raw,
                    media_type=row.content_type or "application/octet-stream",
                    headers={"Cache-Control": CASE_FILE_CACHE_CONTROL,
                             "X-Content-Type-Options": "nosniff",
                             "Content-Disposition": "inline"})


# What a traveller is told when the photo safety check refuses a photo.
PHOTO_REFUSED = ("This photo goes against GoYo's content guidelines, so it "
                 "can't be uploaded.")
PHOTO_UNCONFIRMED = ("We couldn't confirm this photo meets GoYo's content "
                     "guidelines. Choose a different photo.")
# What the app may say it found (the client_verdict form field). Only ever
# taken as a reason to be stricter: a modified app saying "safe" changes
# nothing.
_CLIENT_VERDICTS = (image_safety.UNCERTAIN, image_safety.REJECTED)


def _photo_audit_source(uid, fallback: str) -> str:
    """Whose allowance a photo-check audit row counts against: the account,
    or (no account id, as a legacy Connect profile can be) its own key, never
    one bucket shared by everyone without an id."""
    return f"acct:{uid}" if uid is not None else fallback


def _refuse_photo(where: str, uid, verdict: str, scores, detail: str,
                  source=None):
    """Refuse an upload the safety check stopped. The scores go to the audit
    trail, under the account id; the photo itself was never stored."""
    _audit_limited(source or _photo_audit_source(uid, f"anon:{where}"),
                   "photo-check", "photo_refused", target=where,
                   detail=pyjson.dumps({"account": uid, "verdict": verdict,
                                        "scores": scores}),
                   severity="warning")
    raise HTTPException(status_code=400, detail=detail)


def _visit_photo_gate(uid: int, client_verdict):
    """The safety gate for a visit photo: refused when the check says so,
    held for review ("pending") when it is unsure, could not run, or the app
    itself was unsure -- the spot's public wall never shows an unchecked
    photo. Returns (moderation_status, moderation_info)."""
    client = client_verdict if client_verdict in _CLIENT_VERDICTS else None

    def gate(verdict: str, scores):
        if verdict == image_safety.REJECTED:
            _refuse_photo("visit_photo", uid, verdict, scores, PHOTO_REFUSED)
        info = {"verdict": verdict, "scores": scores,
                "flags": image_safety.review_flags(scores)}
        if client:
            info["client"] = client
        held = verdict != image_safety.SAFE or client is not None
        return ("pending" if held else None), pyjson.dumps(info)
    return gate


def _own_photo_gate(where: str, uid, source=None):
    """The safety gate for a profile or Connect picture. These have no hidden
    state to be held in, so an unsure verdict is refused too and the traveller
    picks another. A check that could not run lets the photo through, with an
    audit row: a broken model must not lock people out of their own profile."""
    def gate(verdict: str, scores):
        who = source or _photo_audit_source(uid, f"anon:{where}")
        if verdict == image_safety.REJECTED:
            _refuse_photo(where, uid, verdict, scores, PHOTO_REFUSED, who)
        if verdict == image_safety.UNCERTAIN:
            _refuse_photo(where, uid, verdict, scores, PHOTO_UNCONFIRMED, who)
        if verdict == image_safety.UNCHECKED:
            _audit_limited(who, "photo-check", "photo_unchecked",
                           target=where, detail=f"account {uid}",
                           severity="warning")
        return None
    return gate


def media_object_keys(url: Optional[str]) -> list:
    """The exact storage keys an /uploads/ URL stands for, or [] for anything
    that is not ours to delete (an OAuth avatar, an empty value, a path that
    tries to climb out of the bucket).

    An image is its original plus the _md/_th derivatives: deleting only the
    original would leave them behind forever, since nothing else knows their
    keys. A voice clip is its one object, kept under its voice/ prefix --
    taking the basename would turn "voice/<id>.bin" into "<id>.bin" and delete
    nothing while reporting success. A case file (evidence/) is the same: one
    sealed object, no derivatives."""
    if not url or not isinstance(url, str) or not url.startswith("/uploads/"):
        return []
    rest = url[len("/uploads/"):]
    for prefix in ("voice/", "evidence/"):
        if rest.startswith(prefix):
            name = rest[len(prefix):]
            if not name or "/" in name or "\\" in name or ".." in name:
                return []
            return [rest]
    if not rest or "/" in rest or "\\" in rest or ".." in rest:
        return []
    return [rest] + [variant_key(rest, s) for s in IMAGE_VARIANTS]


def _upload_columns():
    """Every column that stores an upload (app_config's hero_image aside).

    A new one must be added here, or a file it shares can be deleted out from
    under it; test_image_variants.py fails when an *image_url column is
    missing. A function, not a constant: ConnectProfile is defined far below.
    """
    return (Place.image_url, Highlight.image_url, Destination.image_url,
            User.profile_image_url, ConnectProfile.main_image_url,
            ConnectProfile.profile_image_url,
            ConnectProfile.traveler_image_url, VisitPhoto.image_url)


def _upload_in_use(db: Session, url: str) -> bool:
    """True while any row still points at this upload's key.

    One file can belong to more than one row. A Home highlight picked from a
    spot stores the spot's own path (_apply_highlight_place copies it, and so
    does the dashboard's highlight form), so the two share one object in the
    bucket. Every content edit used to delete the path it let go of without
    asking who else held it: removing a highlight took its spot's photo with
    it. On 2026-10-04 National Museum of Scotland was a grey card in Explore
    for exactly that reason -- the original and both variants were 404.

    Matches the key, not the whole string: the same object can also be spelt
    "<api>/uploads/<key>" or "<cdn>/<key>" (the forms ApiConfig.mediaPath
    undoes on the client), and a row holding either still shows the file.
    Over-matching can only keep a file. One query, not one per column.
    """
    tail = "/" + os.path.basename(url)
    refs = [exists().where(col.endswith(tail, autoescape=True))
            for col in _upload_columns()]
    refs.append(exists().where(AppConfig.key == "hero_image",
                               AppConfig.value.endswith(tail, autoescape=True)))
    return bool(db.scalar(select(or_(*refs))))


def release_upload(url: Optional[str]):
    """Delete an upload a row has let go of, unless another row still uses it.

    Call it AFTER the commit that drops the reference, so the check sees the
    final state; the last row to let go is the one that deletes the file. It
    queues a MediaDeletionJob and runs it once at once, so a storage failure
    is retried by the worker instead of forgotten. (A personal photo's own
    paths -- account purge, a replaced avatar or Connect photo -- queue theirs
    in the very transaction that drops the reference instead.)

    Runs on its own session, like _audit: a failure there must not roll back
    or expire the caller's rows, which the route still serialises for an edit
    that is already committed. A failed lookup keeps the file -- an orphan in
    the bucket costs next to nothing, a deleted photo is a broken card."""
    if not media_object_keys(url):
        return
    try:
        db = SessionLocal()
        try:
            job = enqueue_media_deletion(db, [url], reason="released")
            if job is None:
                db.rollback()
                return
            job_id = job.id
            db.commit()
        finally:
            db.close()
    except Exception:
        return
    _run_media_job_now(job_id)


# ── Durable media deletion ───────────────────────────────────────────────────
# Owner report 2026-11-20: account purge deleted photos with a helper that
# swallowed every R2 error, then deleted the rows naming them and stamped the
# account purged. One failed delete and the photo stayed public at its media
# URL with no record left of its key. So the keys are written down first, in
# the transaction that drops the reference, and a worker deletes them with
# retries; then purges the CDN's copy; then, and only then, closes the job.
MEDIA_JOB_BATCH = 200
MEDIA_STUCK_ATTEMPTS = 6       # a critical audit row once, at this failure
# pg_try_advisory_xact_lock(key, job id): one worker per job across the uvicorn
# workers. Two-int key space, like the chat-key lock; "GoMd".
_MEDIA_JOB_LOCK = 0x476F4D64


def _media_in_use(db: Session, url: str) -> bool:
    """True while a row still points at this object, so it is not ours to
    delete yet. A voice clip belongs to the one message holding its URL; a
    case file to its row, until that row is marked deleted."""
    if url.startswith("/uploads/voice/"):
        return bool(db.scalar(select(exists().where(ConnectMessage.audio_url == url))))
    if url.startswith("/uploads/evidence/"):
        return bool(db.scalar(select(exists().where(
            CaseFile.storage_key == url[len("/uploads/"):],
            CaseFile.deleted_at.is_(None)))))
    return _upload_in_use(db, url)


def enqueue_media_deletion(db: Session, urls, reason: str,
                           deleted_account_id: Optional[int] = None,
                           always: bool = False):
    """Queue the objects behind `urls` for deletion IN THE CALLER'S
    TRANSACTION. Call it after the rows letting go of them have been changed
    and before the commit: the job and the dropped references then land
    together or not at all. Flushes first so the in-use check sees those
    changes; an object another row still shows is left alone (a spot photo
    promoted from a visit photo is one file with two owners). Returns the job,
    or None when nothing needs deleting -- unless `always`, which writes an
    empty one anyway (an account purge, so its state is recorded either way).
    Never commits."""
    db.flush()
    keys = []
    for url in dict.fromkeys(u for u in urls if u):
        found = media_object_keys(url)
        if not found or _media_in_use(db, url):
            continue
        keys.extend(k for k in found if k not in keys)
    if not keys and not always:
        return None
    now = _now_str()
    job = MediaDeletionJob(reason=reason, deleted_account_id=deleted_account_id,
                           keys=pyjson.dumps(keys), all_keys=pyjson.dumps(keys),
                           status="pending", attempts=0, next_attempt_at=now,
                           created_at=now)
    db.add(job)
    db.flush()
    return job


def _storage_not_found(exc: Exception) -> bool:
    """A delete that failed only because the object is already gone."""
    resp = getattr(exc, "response", None)
    if not isinstance(resp, dict):
        return False
    code = str((resp.get("Error") or {}).get("Code", ""))
    status = (resp.get("ResponseMetadata") or {}).get("HTTPStatusCode")
    return code in ("NoSuchKey", "NotFound", "404") or status == 404


def _media_error_text(exc: Exception) -> str:
    """What to keep about a failure: its type and service code, never a
    message that could carry a URL with a signature or a token."""
    resp = getattr(exc, "response", None) or {}
    code = (resp.get("Error") or {}).get("Code") if isinstance(resp, dict) else None
    if isinstance(exc, cdn_purge.CdnPurgeError):
        return f"CdnPurgeError {exc}"[:200]
    return f"{type(exc).__name__} {code}".strip()[:200] if code else type(exc).__name__


def _delete_object_key(key: str) -> None:
    """Delete one stored object. Returns once it is gone -- deleted now, or
    already absent (404 / NoSuchKey, a missing local file). Raises otherwise."""
    if _USE_R2:
        try:
            _r2_client().delete_object(Bucket=R2_BUCKET, Key=key)
        except Exception as exc:
            if _storage_not_found(exc):
                return
            raise
        return
    try:
        os.remove(_local_object_path(key))
    except FileNotFoundError:
        return


def _media_retry_delay(attempts: int) -> timedelta:
    """5 minutes after the first failure, doubling, at most a day. Never gives
    up: the promise is erasure, so a stuck job keeps trying and is audited."""
    return min(timedelta(minutes=5) * (2 ** min(max(attempts, 1) - 1, 12)),
               timedelta(hours=24))


def _lock_media_job(db: Session, job_id: int) -> bool:
    """Take this job for this transaction, or False if another worker has it.
    SQLite has no advisory locks and runs one worker."""
    if _IS_SQLITE:
        return True
    return bool(db.execute(text("SELECT pg_try_advisory_xact_lock(:k, :j)"),
                           {"k": _MEDIA_JOB_LOCK, "j": job_id}).scalar())


def process_media_deletion_job(db: Session, job_id: int,
                               purge_cdn: bool = True) -> str:
    """Advance one job as far as it can go, in a transaction of its own.

    Returns "done", "failed" (retry scheduled), "waiting_for_cdn" (storage is
    clear, the CDN purge is still to do), "pending" or "busy" (another worker
    holds it, or another worker failed it and its backoff has not ended).
    `purge_cdn=False` leaves the Cloudflare call to the worker, so a request
    path never waits on it."""
    if not _lock_media_job(db, job_id):
        db.rollback()
        return "busy"
    job = (db.query(MediaDeletionJob).populate_existing()
           .filter(MediaDeletionJob.id == job_id).first())
    if job is None or job.status == "done":
        db.rollback()
        return "done"
    # Read under the lock: the id list was read before it, and another worker
    # may have failed this job (and set its backoff) in between.
    if (job.next_attempt_at or "") > _now_str():
        db.rollback()
        return "busy"

    error = None
    if job.status == "pending":
        left = []
        for key in pyjson.loads(job.keys or "[]"):
            try:
                _delete_object_key(key)
            except Exception as exc:  # noqa: BLE001 -- kept, retried with backoff
                error = error or _media_error_text(exc)
                left.append(key)
        job.keys = pyjson.dumps(left)
        if not left:
            # Local disk has no CDN in front of it, and an empty job has
            # nothing cached; anything else served from R2 may be.
            cached = _USE_R2 and pyjson.loads(job.all_keys or "[]")
            job.status = "cdn_pending" if cached else "done"

    if (job.status == "cdn_pending" and error is None and purge_cdn
            and cdn_purge.configured()):
        try:
            cdn_purge.purge_urls([f"{R2_PUBLIC_BASE}/{k}"
                                  for k in pyjson.loads(job.all_keys or "[]")])
            job.status = "done"
        except Exception as exc:  # noqa: BLE001 -- retried with backoff
            error = _media_error_text(exc)

    now = datetime.now()
    if error is not None:
        job.attempts = (job.attempts or 0) + 1
        job.last_error = error
        job.next_attempt_at = ((now + _media_retry_delay(job.attempts))
                               .strftime("%Y-%m-%d %H:%M:%S"))
        outcome = "failed"
    elif job.status == "done":
        job.completed_at = now.strftime("%Y-%m-%d %H:%M:%S")
        job.last_error = None
        outcome = "done"
    else:
        outcome = "waiting_for_cdn" if job.status == "cdn_pending" else "pending"
    attempts, account_id = job.attempts, job.deleted_account_id
    db.commit()

    if error is not None:
        log.warning("[media] deletion job %s failed (attempt %s): %s",
                    job_id, attempts, error)
        if attempts == MEDIA_STUCK_ATTEMPTS:
            _audit("system", "media_deletion_stuck", target=f"job {job_id}",
                   detail=error, severity="critical")
    if outcome == "done" and account_id is not None:
        _note_account_media_erased(db, account_id)
    return outcome


def _note_account_media_erased(db: Session, account_id: int) -> None:
    """Audit the moment an account's last open media job closes. Not gated on
    purged_at: the purge commits its job before purged_at is stamped, and a
    worker can finish the job in between."""
    rec = db.query(DeletedAccount).filter(DeletedAccount.id == account_id).first()
    still_open = (db.query(MediaDeletionJob.id)
                  .filter(MediaDeletionJob.deleted_account_id == account_id,
                          MediaDeletionJob.status != "done").first())
    if rec is not None and still_open is None:
        _audit("system", "account_media_erased", target=rec.email,
               detail="every stored photo and voice clip deleted, CDN purged",
               severity="info")
    db.rollback()


def account_media_state(db: Session, rec: "DeletedAccount") -> str:
    """'not_purged' while the restore window keeps the account's rows,
    'pending' while a media deletion job for it is still open, 'erased' once
    the rows are gone and so is every object they named (CDN copies included).
    Only 'erased' is a fully purged account. Every purge writes a job, even an
    empty one, so a purged account with NO job was purged before these jobs
    existed, by the helper that ignored storage errors: 'unverified', which
    reconcile_media.py is the check for."""
    if not rec.purged_at:
        return "not_purged"
    statuses = {s for (s,) in db.query(MediaDeletionJob.status)
                .filter(MediaDeletionJob.deleted_account_id == rec.id)}
    if not statuses:
        return "unverified"
    return "erased" if statuses == {"done"} else "pending"


def accounts_with_media_pending(db: Session) -> list:
    """The addresses of deleted accounts whose media erasure is still open --
    the accounts that are NOT fully purged although purged_at may be set."""
    return sorted({e for (e,) in db.query(DeletedAccount.email)
                   .join(MediaDeletionJob,
                         MediaDeletionJob.deleted_account_id == DeletedAccount.id)
                   .filter(MediaDeletionJob.status != "done")})


def run_media_deletion_jobs(db: Session, limit: int = MEDIA_JOB_BATCH) -> dict:
    """The worker: every job that is due, each in its own transaction under its
    own advisory lock. Called hourly from the maintenance thread of every
    uvicorn worker; the lock makes sure one of them handles a given job.
    Jobs waiting on a CDN purge are only picked up once it is configured."""
    statuses = ["pending"]
    if _USE_R2 and cdn_purge.configured():
        statuses.append("cdn_pending")
    ids = [i for (i,) in db.query(MediaDeletionJob.id)
           .filter(MediaDeletionJob.status.in_(statuses),
                   MediaDeletionJob.next_attempt_at <= _now_str())
           .order_by(MediaDeletionJob.next_attempt_at, MediaDeletionJob.id)
           .limit(limit)]
    db.rollback()
    out = {"done": 0, "failed": 0, "waiting_for_cdn": 0, "busy": 0}
    for job_id in ids:
        try:
            outcome = process_media_deletion_job(db, job_id)
        except Exception as exc:  # noqa: BLE001 -- one bad job must not stop the rest
            db.rollback()
            log.error("[media] deletion job %s raised: %s", job_id,
                      type(exc).__name__)
            outcome = "failed"
        if outcome in out:
            out[outcome] += 1
    out["open"] = (db.query(MediaDeletionJob)
                   .filter(MediaDeletionJob.status != "done").count())
    db.rollback()
    return out


def _run_media_job_now(job_id: Optional[int]) -> None:
    """One attempt right after a route's commit, so a replaced photo still
    leaves storage at once; whatever fails is the worker's to retry, and the
    CDN purge is the worker's too, so the request never waits on Cloudflare."""
    if job_id is None:
        return
    try:
        db = SessionLocal()
        try:
            process_media_deletion_job(db, job_id, purge_cdn=False)
        finally:
            db.close()
    except Exception:  # noqa: BLE001 -- the job is durable; the worker retries
        pass

def _route_path(request: Request) -> str:
    """The path the router will match, straight from the ASGI scope (audit 2026-10-31,
    finding 7).

    Not `request.url.path`. Starlette builds `request.url` from the scheme, the HOST
    HEADER and the path (GHSA-86qp-5c8j-p5mr), so a Host such as `x#` makes it read as
    an empty path while the router still serves /api/admin/stats, and every guard that
    decided on it let the request through. Behind Caddy a Host like that never arrives;
    this does not rely on that. The app is served at the root, so there is no
    root_path to strip."""
    return request.scope["path"]

# Threads of their own for the sign-in checks, so they cannot use up the routes'.
_guard_threads = anyio.CapacityLimiter(10)

class OwnershipGuardMiddleware(BaseHTTPMiddleware):
    """A request that names WHO IS ACTING must prove it with a session token.

    Every /api/app and /api/connect route used to take the caller's email as
    ordinary input, so knowing an address was enough to read someone's saved
    places, trips, device history, referral code, matches and notifications —
    or to act as them: swipe, send intros, claim visits, rename their account.

    Two kinds of identity appear in these requests and only one is a claim:

      ACTOR   — `email`, `user_email`, `viewer`, `swiper_email`,
                `sender_email`, `reporter_email` in the query string, and the
                `{email}` segment of an owner-scoped path.
      SUBJECT — the person being acted upon: a profile handle in the body of a
                swipe, intro, block or report, and the segment of
                `/connect/profile/{handle}/details`, which names who you are
                looking at, not who you are.

    Only ACTOR values are checked, and only when present — a request that
    claims nobody (a signed-out guest browsing places) still works.

    Bodies are deliberately not inspected here: SanitizationMiddleware already
    consumes and replays the JSON stream, and a second reader is an easy way
    to deadlock. The handful of routes whose actor lives in the body call
    require_self() directly instead.
    """

    _ACTOR_QUERY_KEYS = ("email", "user_email", "viewer", "swiper_email",
                         "sender_email", "reporter_email", "actor")

    # Path prefixes where the {email} segment is the CALLER.
    _OWNER_PATH_PREFIXES = (
        "/api/app/user/", "/api/app/users/",
        "/api/connect/intros/", "/api/connect/matches/",
        "/api/connect/notifications/", "/api/connect/profile/",
        # Both also call require_self themselves; listed here so the guard
        # refuses them before they reach a handler at all. "Who likes me" and
        # "who have I blocked" are the two lists that say most about a person.
        "/api/connect/likes/", "/api/connect/blocks/",
    )

    async def dispatch(self, request: Request, call_next):
        path = _route_path(request)
        if request.method == "OPTIONS" or not (
                path.startswith("/api/app") or path.startswith("/api/connect")):
            return await call_next(request)

        # As sent: two legacy accounts may hold one address in two cases, so
        # the spelling is kept for _addresses_name_caller below.
        spelled = set()
        for key in self._ACTOR_QUERY_KEYS:
            value = request.query_params.get(key)
            if value and "@" in value:
                spelled.add(value.strip())

        # The {email} path segment, unless it names a subject rather than the
        # caller (…/profile/{email}/details is "show me THEIR profile").
        if any(path.startswith(p) for p in self._OWNER_PATH_PREFIXES) \
                and not path.endswith("/details"):
            for seg in path.split("/"):
                seg = urllib.parse.unquote(seg)
                if "@" in seg:
                    spelled.add(seg.strip())

        if not spelled:
            return await call_next(request)
        # In a thread: these checks may read the database, and while they wait for
        # it on the event loop no request can finish and hand its connection back.
        refused = await anyio.to_thread.run_sync(
            self._refusal, request, path, spelled, limiter=_guard_threads)
        return refused or await call_next(request)

    @staticmethod
    def _refusal(request: Request, path: str, spelled: set) -> Optional[JSONResponse]:
        claimed = {s.lower() for s in spelled}
        try:
            found = bearer_account(request)
            caller = ((found[0] if found else "") or "").strip().lower()
            # Lower-cased equal is not enough: "Joe@x" and "joe@x" can be two
            # accounts, and the spelling must name the token's own.
            named = bool(caller) and claimed == {caller} \
                and _addresses_name_caller(found, spelled)
            # Connect keys every row by the lower-cased address (see
            # _shared_address_refusal); the id-owned /api/app routes do not.
            shared = named and path.startswith("/api/connect") \
                and not _key_is_callers(found, caller)
        except SessionCheckUnavailable:
            return session_unavailable_response()
        if not named:
            _log_session_refusal(request)
            return JSONResponse(
                status_code=401,
                content={"detail": "Please sign in again to continue"})
        if shared:
            return JSONResponse(status_code=403,
                                content={"detail": _shared_address_refusal().detail})
        return None

class SanitizationMiddleware(BaseHTTPMiddleware):
    """Scrubs every request channel and hardens every response.

    Inbound: query params, headers and cookies are hard-rejected if they
    carry script payloads or null bytes; JSON bodies are deep-sanitized
    (script tags stripped from every string) before the endpoint sees them.
    Outbound: security headers so browsers never sniff or frame API output
    (output encoding is JSON with explicit charset; the admin SPA's React
    layer HTML-escapes on render).
    """

    async def dispatch(self, request: Request, call_next):
        # Query string + URL params (e.g. ?user_id=123<script>…).
        for key, value in request.query_params.multi_items():
            if looks_malicious(key) or looks_malicious(value):
                return JSONResponse(
                    status_code=400,
                    content={"detail": f"Rejected unsafe query parameter '{key}'"})

        # Headers (cookies travel in the Cookie header).
        for name, value in request.headers.items():
            if looks_malicious(value):
                return JSONResponse(
                    status_code=400,
                    content={"detail": f"Rejected unsafe header '{name}'"})

        # JSON bodies: strip script payloads from every string field.
        if request.method in ("POST", "PUT", "PATCH"):
            content_type = request.headers.get("content-type", "")
            if "application/json" in content_type:
                clen = request.headers.get("content-length", "")
                if clen.isdigit() and int(clen) > MAX_JSON_BODY_BYTES:
                    return JSONResponse(
                        status_code=413,
                        content={"detail": "Request body too large"})
                body = await request.body()
                if len(body) > MAX_JSON_BODY_BYTES:
                    return JSONResponse(
                        status_code=413,
                        content={"detail": "Request body too large"})
                if body:
                    if b"\x00" in body:
                        return JSONResponse(
                            status_code=400,
                            content={"detail": "Null bytes are not allowed"})
                    try:
                        cleaned = deep_sanitize(pyjson.loads(body))
                        new_body = pyjson.dumps(cleaned).encode("utf-8")

                        async def receive():
                            return {"type": "http.request", "body": new_body,
                                    "more_body": False}

                        request._receive = receive
                    except ValueError:
                        pass  # not valid JSON — FastAPI will 422 it properly

        response = await call_next(request)

        # Output hardening headers.
        response.headers.setdefault("X-Content-Type-Options", "nosniff")
        response.headers.setdefault("X-Frame-Options", "DENY")
        response.headers.setdefault("Referrer-Policy", "no-referrer")
        # Uploads are user content: never let a browser execute them.
        if _route_path(request).startswith("/uploads"):
            response.headers["Content-Security-Policy"] = (
                "default-src 'none'; sandbox")
            response.headers["Content-Disposition"] = "inline"
        return response

class RequestBodyGuard:
    """Turns away a request body the API would never accept, before anything
    parses it (audit 2026-10-31, finding 5).

    Two gaps the framework leaves open:

      * Starlette 1.0.0 ignores `max_fields` and `max_part_size` for
        application/x-www-form-urlencoded (GHSA-82w8-qh3p-5jfq), so one anonymous
        body of a million tiny fields blocks the event loop for seconds. FastAPI
        parses a Form/File body BEFORE the route's require_self runs, which is how
        profile-image, photos and voice were reachable by anyone. No route here
        takes a urlencoded body -- uploads are multipart, everything else is JSON --
        so one that carries a body is refused outright (415). Starlette 1.3.1 fixes
        the limits (audit finding 6); the refusal stays, since nothing here takes
        such a body and it costs nothing.
      * Nothing capped a body's size. A declared Content-Length over the cap is
        refused without reading a byte; a body with no length (chunked), or one that
        lies about it, is counted as it arrives and cut off at the cap.
        SanitizationMiddleware's 2 MB JSON check only ran after `await
        request.body()` had read a chunked body in full.

    Pure ASGI rather than BaseHTTPMiddleware, so it can wrap `receive` and see the
    body before any other layer does. Only methods that carry a body are looked at.
    A refusal leaves from outside the CORS layer, so a browser shows a network error
    rather than the 413; only abusive requests get here, and an image between 8 and
    9 MB still gets its route's own readable 400.
    """

    _BODY_METHODS = ("POST", "PUT", "PATCH", "DELETE")

    def __init__(self, app, max_bytes: int = MAX_REQUEST_BODY_BYTES):
        self.app = app
        self.max_bytes = max_bytes

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http" or scope["method"] not in self._BODY_METHODS:
            await self.app(scope, receive, send)
            return
        # Every copy of a header is read, not one picked: Starlette trusts the FIRST
        # Content-Type, so a harmless-looking second one must not hide a urlencoded
        # one (and a dict() of the headers would keep only the last).
        kinds, lengths, chunked = [], [], False
        for name, value in scope["headers"]:
            if name == b"content-type":
                kinds.append(value.split(b";")[0].strip().lower())
            elif name == b"content-length":
                lengths.append(value.strip())
            elif name == b"transfer-encoding":
                chunked = True
        # An EMPTY urlencoded POST is harmless and common -- axios gives every
        # body-less POST this content type with Content-Length: 0, and the admin
        # panel has several -- so only one that carries a body is refused.
        has_body = chunked or any(n != b"0" for n in lengths)
        if has_body and b"application/x-www-form-urlencoded" in kinds:
            await self._refuse(send, 415, "Unsupported content type")
            return
        # JSON keeps its own, much smaller cap. SanitizationMiddleware enforces it only
        # after buffering the body, so without this a chunked JSON stream could fill
        # memory up to the 9 MB upload cap first.
        base = self.max_bytes
        if scope.get("path") in CASE_FILE_UPLOAD_PATHS:
            base = max(base, CASE_FILE_REQUEST_BODY_BYTES)
        limit = (min(base, MAX_JSON_BODY_BYTES)
                 if b"application/json" in kinds else base)
        if any(n.isdigit() and int(n) > limit for n in lengths):
            await self._refuse(send, 413, "Request body too large")
            return

        received = 0
        over = False        # the body outgrew the cap
        started = False     # the app's own response has begun
        answered = False    # our 413 has gone out

        async def counted_receive():
            nonlocal received, over
            if over:
                return {"type": "http.disconnect"}
            message = await receive()
            if message["type"] == "http.request":
                received += len(message.get("body", b""))
                if received > limit:
                    # Not an exception: FastAPI turns anything raised while it
                    # parses a body into its own 400 ("error parsing the body"),
                    # which is what raising here did. The app is told the client
                    # went away -- the one event every layer already handles --
                    # and whatever it answers is replaced below.
                    over = True
                    return {"type": "http.disconnect"}
            return message

        async def guarded_send(message):
            nonlocal started, answered
            if not over:
                if message["type"] == "http.response.start":
                    started = True
                await send(message)
            elif not started and not answered:
                answered = True
                await self._refuse(send, 413, "Request body too large")

        try:
            await self.app(scope, counted_receive, guarded_send)
        except Exception:
            # What the app made of the cut-off (a ClientDisconnect, a 400) is not
            # worth a traceback: the caller is about to get the 413.
            if not over:
                raise
        if over and not started and not answered:
            await self._refuse(send, 413, "Request body too large")

    @staticmethod
    async def _refuse(send, status: int, detail: str):
        body = pyjson.dumps({"detail": detail}).encode()
        await send({"type": "http.response.start", "status": status,
                    "headers": [(b"content-type", b"application/json"),
                                (b"content-length", str(len(body)).encode()),
                                (b"x-content-type-options", b"nosniff")]})
        await send({"type": "http.response.body", "body": body})

# Models
place_categories = Table('place_categories', Base.metadata,
    Column('place_id', Integer, ForeignKey('places.id', ondelete="CASCADE"), primary_key=True),
    Column('category_id', Integer, ForeignKey('categories.id', ondelete="CASCADE"), primary_key=True)
)

class Category(Base):
    __tablename__ = "categories"
    id = Column(Integer, primary_key=True, autoincrement=True)
    name = Column(String, unique=True, nullable=False)
    icon_name = Column(String, nullable=False)
    default_spending_minutes = Column(Integer, default=60)
    points = Column(Integer, default=10)  # XP awarded for completing a place in this category
class User(Base):
    __tablename__ = "users"
    # Account ids are owners now (ACCOUNT_EMAIL_COLUMNS), so one must never be
    # handed out twice. Postgres sequences never reuse one; a plain SQLite
    # INTEGER PRIMARY KEY reuses the highest freed id, which would let a new
    # account inherit a deleted one's rows. Applies to newly created SQLite
    # files (tests, a fresh dev database); Postgres ignores it.
    __table_args__ = {"sqlite_autoincrement": True}
    id = Column(Integer, primary_key=True, index=True)
    user_name = Column(String, unique=True, index=True)
    email = Column(String, unique=True, index=True)
    password = Column(String)
    role = Column(String, default="User")
    status = Column(String, default="Active")
    joined = Column(String)
    profile_image_url = Column(String, nullable=True)
    first_name = Column(String, nullable=True)
    last_name = Column(String, nullable=True)
    address = Column(String, nullable=True)
    phone_no = Column(String, nullable=True)
    dob = Column(String, nullable=True)
    gender = Column(String, nullable=True)
    # Username can be changed once every 30 days — when it last changed.
    user_name_changed_at = Column(String, nullable=True)
    # Notification preferences (all on by default).
    notif_in_app = Column(Boolean, default=True)
    notif_device = Column(Boolean, default=True)
    notif_email = Column(Boolean, default=True)
    notif_offers = Column(Boolean, default=True)
    # Standing travel preferences -- the interests and food choices a
    # traveller states once instead of re-answering on every trip. JSON
    # arrays of the same chip labels the wizard uses. A starting point for
    # each build, never a cage: the wizard's chips stay editable per trip.
    pref_interests = Column(String, nullable=True)
    pref_dietary = Column(String, nullable=True)
    # Bumped to invalidate every session token this account has ever issued.
    # NULL on rows that predate the column and is read as 0, so adding this did
    # not sign anyone out. See _bump_token_version.
    token_version = Column(Integer, default=0)
    # When this account took its current address (epoch seconds): set at
    # creation and at rename, NULL on rows from before. Session tokens carry it
    # as `es`, so a token earned by an earlier holder of the address is refused.
    email_since = Column(Integer, nullable=True)
    # Refer-a-friend code (generated on first visit to the referral page).
    referral_code = Column(String, unique=True, nullable=True)
    # What an Admin may do in the panel (admin_roles.ADMIN_ROLES). NULL on
    # every admin from before roles existed, and NULL means Super Admin, so
    # adding roles locked nobody out. Meaningless unless role == "Admin".
    admin_role = Column(String, nullable=True)
    connect_profile = relationship("ConnectProfile", back_populates="user", uselist=False)

class LoginEvent(Base):
    """A record of the app being signed in / opened on a device — powers the
    read-only device history. No edit path; rows are append-only."""
    __tablename__ = "login_events"
    id = Column(Integer, primary_key=True, index=True)
    # The owner is the account, not the address (ACCOUNT_EMAIL_COLUMNS):
    # user_email is a copy. owner_state: NULL = written before account-ID
    # ownership and awaiting the backfill; owned | unowned | quarantined.
    user_id = Column(Integer, ForeignKey("users.id"), nullable=True, index=True)
    owner_state = Column(String, nullable=True)
    user_email = Column(String, index=True)
    device_name = Column(String)
    location = Column(String, nullable=True)   # resolved "City, Country"
    ip_address = Column(String, nullable=True)
    created_at = Column(String)                # ISO timestamp (server clock)

class AuditLog(Base):
    """Security/admin audit trail: who did what, when. Append-only; surfaced
    on the admin analytics page. Severity: info | warning | critical."""
    __tablename__ = "audit_logs"
    id = Column(Integer, primary_key=True, index=True)
    created_at = Column(String, index=True)    # ISO timestamp
    actor = Column(String, index=True)         # acting email (or 'system')
    action = Column(String, index=True)        # e.g. admin_login, user_role_change
    target = Column(String, nullable=True)     # affected entity
    detail = Column(String, nullable=True)
    ip_address = Column(String, nullable=True)
    severity = Column(String, default="info")

class UserCoin(Base):
    """A traveller's WALLET in the GoYo-coin economy.

    Wallets hold only coins EARNED from levels — 5 per level, paid out of
    the global vault (never minted directly). `paid_levels` records how many
    levels have been paid so far; when the vault runs dry the payout goes
    pending (`awaiting_coins`) until new signups mint more supply. Never
    exposed through any app-facing endpoint; the app only ever receives an
    opaque one-way digest. Each row is sealed with an HMAC-SHA256 signature
    over (email, coins, paid_levels, salt) using a server-side secret, so
    editing the balance directly in the database breaks the seal and shows
    up as tampered in the admin panel."""
    __tablename__ = "user_coins"
    id = Column(Integer, primary_key=True, index=True)
    # The owner is the account, not the address (ACCOUNT_EMAIL_COLUMNS):
    # user_email is a copy. owner_state: NULL = written before account-ID
    # ownership and awaiting the backfill; owned | unowned | quarantined.
    user_id = Column(Integer, ForeignKey("users.id"), nullable=True, index=True)
    owner_state = Column(String, nullable=True)
    # NULL/1: sealed over the address (legacy); 2: over the account id.
    seal_version = Column(Integer, nullable=True)
    user_email = Column(String, unique=True, index=True)
    coins = Column(Integer, default=0)              # wallet balance
    paid_levels = Column(Integer, default=0)        # levels already paid out
    awaiting_coins = Column(Boolean, default=False) # vault was empty: pending
    salt = Column(String)        # per-user random salt baked into the seal
    signature = Column(String)   # HMAC-SHA256(secret, email|coins|paid_levels|salt)
    updated_at = Column(String)

class GlobalVault(Base):
    """THE main vault — the single source of every GoYo coin.

    Exactly one row. 100 coins are minted into it per genuinely-new account
    (10 signups → 1000 coins); level payouts are drawn FROM it; deleted
    accounts' wallets flow back INTO it. There is no other way coins come
    into existence. Sealed like the wallets, so direct DB edits are
    detectable. Only the admin panel can see the balance."""
    __tablename__ = "global_vault"
    id = Column(Integer, primary_key=True)
    coins = Column(Integer, default=0)
    total_minted = Column(Integer, default=0)  # lifetime supply, audit trail
    salt = Column(String)
    signature = Column(String)   # HMAC-SHA256(secret, vault|coins|total_minted|salt)
    updated_at = Column(String)

class Referral(Base):
    """One row per successful referral: `referred_email` joined using
    `referrer_email`'s code. A new user can be referred at most once
    (unique), and the referrer earns 20 coins FROM THE VAULT — recorded
    here with `rewarded` so an empty vault can settle the debt later."""
    __tablename__ = "referrals"
    id = Column(Integer, primary_key=True, index=True)
    code = Column(String, index=True)
    referrer_email = Column(String, index=True)
    referred_email = Column(String, unique=True, index=True)
    created_at = Column(String)
    rewarded = Column(Boolean, default=False)

class DeletedAccount(Base):
    """Ledger of deleted accounts, kept for 5 years.

    Purpose: (a) lets a user restore their account within 30 days, and
    (b) prevents duplicate coin minting — someone who deletes and
    re-registers later is recognised here and NO fresh 100 coins are minted
    for the vault, and their already-paid levels stay paid. Rows are purged
    5 years after deletion, at which point the email counts as new again."""
    __tablename__ = "deleted_accounts"
    id = Column(Integer, primary_key=True, index=True)
    # The account the deletion belongs to. Purge work runs only for it, so an
    # address that later has a new holder can never authorise erasing them.
    user_id = Column(Integer, nullable=True, index=True)
    email = Column(String, index=True)
    user_name = Column(String)
    deleted_at = Column(String)              # ISO timestamp
    coins_at_deletion = Column(Integer, default=0)     # wallet moved to vault
    granted_at_deletion = Column(Integer, default=0)   # legacy column (v2)
    paid_levels_at_deletion = Column(Integer, default=0)
    restored = Column(Boolean, default=False)
    # When the personal data behind this account was actually erased (30 days
    # after deletion). Null means the restore window is still open — or, on
    # rows predating this column, that the erase never ran and is now due.
    # It records the ROWS: the account's photos and voice clips are erased by
    # its media_deletion_jobs, and account_media_state() is what says whether
    # they are gone too.
    purged_at = Column(String, nullable=True)
    # The last moment this account can be restored: ISO 8601 in UTC with an
    # explicit "+00:00", written at deletion. It used to be re-derived on every
    # read as "30 days since deleted_at", a naive server-local time, and
    # nothing at sign-in enforced it -- a late sign-in took the old account
    # back. Rows from before it are backfilled at startup
    # (backfill_deletion_deadlines); a NULL left behind reads as "past".
    restore_until = Column(String, nullable=True)
    # When this record's ledger duty ends: up to 5 years after deletion
    # (Privacy Policy section 9: "for up to 5 years ... after which the email
    # is treated as new again"), UTC like restore_until. Every record has its
    # own, restored or not -- the sweep used to skip restored records before
    # it looked at their age, so those were kept forever.
    ledger_expires_at = Column(String, nullable=True)
    # Set when the ledger expired while this account's erasure was still
    # unfinished. The coin figures are gone and the address is new again for
    # sign-up (_deletion_record skips it), but the row stays as the record of
    # erasure still owed, and goes once that erasure succeeds: expiring the
    # ledger must never be what drops unfinished cleanup.
    ledger_retired_at = Column(String, nullable=True)
    # Why the ownership backfill would not bind this legacy record to an
    # account, or why a binding it already had looks wrong (account_ownership
    # .bind_deletions). Set once, never cleared by machine: a held record is
    # restored or erased only after a person has bound it (or cleared this).
    held_reason = Column(String, nullable=True)
    # Why this account's coins were NOT settled: its wallet's or the vault's
    # seal failed under the lock at deletion, restore or erasure
    # (_settlement_hold). Unlike held_reason it holds only the money -- the
    # account is still deleted, restorable and erased on schedule -- and
    # nothing clears it but a person. Held at deletion, coins_at_deletion and
    # paid_levels_at_deletion are 0, so nothing unverified is ever restorable;
    # held later, they stay as the verified figures the vault took. held_coins
    # and held_paid_levels are the wallet's figures as last read, unverified,
    # for whoever reconciles.
    settlement_held_reason = Column(String, nullable=True)
    held_coins = Column(Integer, nullable=True)
    held_paid_levels = Column(Integer, nullable=True)

class MediaDeletionJob(Base):
    """Objects in storage that no row points at any more and that must go.

    Written in the same transaction that drops the last reference, holding the
    exact keys (an image's original and both thumbnails, a voice clip's one
    object), because once that commit lands nothing else remembers them. The
    worker (run_media_deletion_jobs) deletes them with retries, then purges
    their CDN copies, and only then closes the job.

    status: pending (keys left in storage) -> cdn_pending (storage done, the
    Cloudflare cache not yet purged) -> done. `keys` shrinks as objects go;
    `all_keys` keeps the full list for the CDN step. `deleted_account_id` ties
    an account purge's job to its deleted_accounts row; no address is kept
    here."""
    __tablename__ = "media_deletion_jobs"
    id = Column(Integer, primary_key=True, index=True)
    reason = Column(String)
    deleted_account_id = Column(Integer, nullable=True, index=True)
    keys = Column(Text, nullable=False, default="[]")
    all_keys = Column(Text, nullable=False, default="[]")
    status = Column(String, nullable=False, default="pending", index=True)
    attempts = Column(Integer, nullable=False, default=0)
    next_attempt_at = Column(String, index=True)
    last_error = Column(String, nullable=True)
    created_at = Column(String)
    completed_at = Column(String, nullable=True)

class DeletionRequest(Base):
    __tablename__ = "deletion_requests"
    id = Column(Integer, primary_key=True, index=True)
    user_name = Column(String)
    email = Column(String)
    reason = Column(String)
    date = Column(String)
    status = Column(String, default="Pending")

class Highlight(Base):
    __tablename__ = "highlights"
    id = Column(Integer, primary_key=True, index=True)
    title = Column(String)
    active = Column(Boolean, default=True)
    image_url = Column(String, nullable=True)
    # Highlights are picked from the added spots — tapping one in the app
    # jumps to that spot on the Explore map.
    place_id = Column(Integer, ForeignKey('places.id', ondelete="SET NULL"), nullable=True)

class Destination(Base):
    __tablename__ = "destinations"
    id = Column(Integer, primary_key=True, index=True)
    title = Column(String)
    price = Column(String)
    image_url = Column(String, nullable=True)

class AppConfig(Base):
    __tablename__ = "app_config"
    id = Column(Integer, primary_key=True, index=True)
    key = Column(String, unique=True, index=True)
    value = Column(String)

class LoginCode(Base):
    """A short-lived email code. DB-backed (not in-memory) so it works across
    the multiple uvicorn workers. The code is stored hashed; only the mailbox
    owner who received it holds the plaintext.

    `purpose` keeps the two flows apart:
      • "admin"  — the dashboard's email sign-in code (existing admin account)
      • "signup" — confirming a new traveller's email during app sign-up
    """
    __tablename__ = "login_codes"
    id = Column(Integer, primary_key=True, index=True)
    email = Column(String, index=True)
    code_hash = Column(String)
    expires_at = Column(String)     # ISO timestamp
    attempts = Column(Integer, default=0)
    created_at = Column(String)     # ISO timestamp (for the resend cooldown)
    purpose = Column(String, default="admin", index=True)

class AdminEmailChange(Base):
    """An admin's pending change of login address, proven one mailbox at a time.

    `stage` says which mailbox the live code went to: "current" (the address the
    admin signs in with now) and then "new". `code_hash` covers the code AND this
    row's admin, both addresses and the stage (see _email_change_secret), so a
    code proves exactly one step of exactly one change. One row per admin: starting
    another change replaces it. Nothing about the account changes until the last
    step, so the current address keeps signing in while this row exists.
    """
    __tablename__ = "admin_email_changes"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, unique=True, index=True)   # one pending change each
    old_email = Column(String)
    new_email = Column(String)
    stage = Column(String)          # "current" | "new"
    code_hash = Column(String)
    expires_at = Column(String)     # ISO timestamp
    attempts = Column(Integer, default=0)
    created_at = Column(String)     # ISO timestamp (for the restart cooldown)

class TelemetryEvent(Base):
    """One crash or performance sample from a device.

    Deliberately holds NO account reference. `install_id` is a random value
    generated on the device and reset if the user turns reporting off — it
    exists only so several reports from one crash loop can be recognised as
    one problem, not so anyone can be identified. Paths arriving here are
    already templated by the client ("/api/app/user/{email}").
    """
    __tablename__ = "telemetry_events"
    id = Column(Integer, primary_key=True, index=True)
    install_id = Column(String, index=True)
    app_version = Column(String, index=True)
    platform = Column(String, index=True)     # android | ios | other
    os_version = Column(String)
    device_model = Column(String)
    debug = Column(Boolean, default=False)    # from a debug build — exclude
    kind = Column(String, index=True)         # error | metric | api
    name = Column(String, index=True)         # error type, metric or path
    message = Column(String, nullable=True)
    stack = Column(String, nullable=True)
    context = Column(String, nullable=True)
    duration_ms = Column(Integer, nullable=True)
    status_code = Column(Integer, nullable=True)
    occurred_at = Column(String, index=True)  # device clock
    created_at = Column(String, index=True)   # server clock

class SupportMessage(Base):
    """One message in a traveller's support conversation.

    A single open-ended thread per person rather than numbered tickets: the
    volume this app will see is a handful of questions, and making someone
    pick a category before they can ask is friction for no benefit. `sender`
    says which side wrote it, which is all the threading a two-party
    conversation needs.
    """
    __tablename__ = "support_messages"
    id = Column(Integer, primary_key=True, index=True)
    user_email = Column(String, index=True)
    sender = Column(String)                  # "user" | "support"
    text = Column(String)
    created_at = Column(String, index=True)
    # Read by the OTHER side: a user message is unread until support opens it,
    # and vice versa. Drives the unread badge at both ends.
    read = Column(Boolean, default=False)
    # Case conversations (case-support, 2026-12-06). NULL on every message of
    # the traveller's general thread, which is everything from before cases.
    conversation_id = Column(Integer, nullable=True, index=True)
    # Which sender name a support message went out under (SupportIdentity
    # key); NULL reads as the default, "GoYo Chat Support".
    identity = Column(String, nullable=True)
    # The admin who wrote it. Internal: never sent to the app.
    author_email = Column(String, nullable=True)
    # "text" (NULL reads as text) or "status": a line saying a case moved on.
    kind = Column(String, nullable=True)

class SupportThread(Base):
    """The admin side of one traveller's conversation: is it finished, and who
    is handling it. Everything else about a thread stays derived from its
    messages.

    Keyed on the address because there is one open-ended thread per person --
    the same assumption SupportMessage already makes.

    LAZY, AND NEVER BACKFILLED: a conversation with no row here is Open and
    unassigned, and the row appears only when someone first resolves or assigns
    it. So every read of `status` or `assignee_email` goes through a LEFT JOIN
    with `func.coalesce(SupportThread.status, "Open")` -- filter on the column
    itself and "Open" silently excludes every conversation nobody has touched,
    which is most of them. Backfilling a row per existing conversation was the
    alternative and was rejected: the additive migration block is nullable-and-
    additive only and must never rewrite data.

    A brand-new TABLE, which create_all does create, so it must NOT appear in
    _ADDITIVE_COLUMNS -- an entry there would ALTER a table that does not exist.
    """
    __tablename__ = "support_threads"
    user_email = Column(String, primary_key=True, index=True)
    status = Column(String, default="Open")        # SUPPORT_STATUSES
    assignee_email = Column(String, nullable=True, index=True)  # an admin's
    # Null unless Resolved: cleared again on reopening, or a reopened thread
    # still reads as closed to anything counting resolutions.
    resolved_at = Column(String, nullable=True)
    updated_at = Column(String, nullable=True)

class AppFeedback(Base):
    """One piece of feedback sent from the app during testing.

    Anonymous by default: `user_email` is set only from a verified session
    token, never from the request body -- a field anyone can type into is not
    an identity. It is a triage record rather than a conversation: `status`
    and `fixed_in` link what a tester reported to the build that fixed it, so
    "was my bug fixed?" has an answer.
    """
    __tablename__ = "app_feedback"
    id = Column(Integer, primary_key=True, index=True)
    # The owner is the account, not the address (ACCOUNT_EMAIL_COLUMNS):
    # user_email is a copy. owner_state: NULL = written before account-ID
    # ownership and awaiting the backfill; owned | unowned | quarantined.
    user_id = Column(Integer, ForeignKey("users.id"), nullable=True, index=True)
    owner_state = Column(String, nullable=True)
    install_id = Column(String, index=True)
    user_email = Column(String, nullable=True, index=True)
    kind = Column(String, index=True)            # bug | idea | praise | other
    text = Column(String)
    # platform/device_model/screen carry index=True only so a freshly created
    # table matches a migrated one -- they are filtered and faceted on by the
    # triage board, and _ADDITIVE_INDEXES gives them to every database that
    # already existed.
    screen = Column(String, nullable=True, index=True)   # where the tester was
    app_version = Column(String, index=True)
    platform = Column(String, index=True)
    os_version = Column(String)
    device_model = Column(String, index=True)
    created_at = Column(String, index=True)
    status = Column(String, index=True, default="New")  # New | Planned | Fixed | Won't fix
    fixed_in = Column(String, nullable=True)     # the build that fixed it
    admin_note = Column(String, nullable=True)
    # Triage fields, all added long after the table shipped -- which is why
    # they also appear in _ADDITIVE_COLUMNS and _ADDITIVE_INDEXES below.
    priority = Column(String, nullable=True, index=True)        # FEEDBACK_PRIORITIES
    severity = Column(String, nullable=True, index=True)        # FEEDBACK_SEVERITIES
    assignee_email = Column(String, nullable=True, index=True)  # an admin's address, never a tester's
    resolution = Column(String, nullable=True)   # what was actually done about it
    # Response/resolution stamps. Null on every row that predates triage and on
    # anything nobody has touched yet: unmeasured, which is not zero.
    first_response_at = Column(String, nullable=True)
    resolved_at = Column(String, nullable=True)
    updated_at = Column(String, nullable=True)

class FeedbackEvent(Base):
    """The per-item history behind a feedback record's status and assignment
    changes: one row per field an admin actually changed.

    The audit log answers "what did this admin do today"; this answers "how did
    this one report get here", which is the question a tester's follow-up asks.
    """
    __tablename__ = "feedback_events"
    id = Column(Integer, primary_key=True, index=True)
    feedback_id = Column(Integer, index=True)
    at = Column(String)
    actor = Column(String)
    field = Column(String)
    from_value = Column(String, nullable=True)
    to_value = Column(String, nullable=True)

class Place(Base):
    __tablename__ = "places"
    id = Column(Integer, primary_key=True, index=True)
    latitude = Column(Float)
    longitude = Column(Float)
    place_name = Column(String)
    image_url = Column(String, nullable=True)
    description = Column(String, nullable=True)
    # rating / num_ratings are DERIVED (never set directly): a blend of the
    # optional admin seed below and every real user rating.
    rating = Column(Float, default=0.0)
    num_ratings = Column(Integer, default=0)
    # Optional starting/"seed" rating an admin can set (e.g. 4.5 from 122
    # people). It's a fixed baseline — only genuine user ratings move the
    # displayed average afterwards.
    seed_rating = Column(Float, default=0.0)
    seed_count = Column(Integer, default=0)
    created_by = Column(String, nullable=True, index=True)  # contributor email
    rejection_reason = Column(String, nullable=True)
    # Review workflow: user submissions start 'pending' (visible only to the
    # submitter) until an admin approves ('approved' → public) or rejects
    # ('rejected' → hidden, completion points no longer count).
    status = Column(String, default="approved")
    created_at = Column(String, nullable=True)
    # Entry cost shown on the spot sheet: False = Free, True = Paid.
    is_paid = Column(Boolean, default=False)
    # Opening hours shown on the spot sheet — all optional. Times are stored
    # as "HH:MM" 24-hour strings; is_24_hours overrides them with an
    # "Open 24 hours" line. When nothing is set, no hours row is shown.
    opening_time = Column(String, nullable=True)
    closing_time = Column(String, nullable=True)
    is_24_hours = Column(Boolean, default=False)
    # Last-entry cutoff, in minutes before the closing time above — shifts the
    # effective closing time earlier for planning purposes (last admission,
    # not last exit). Only meaningful alongside opening_time/closing_time.
    last_admission_minutes = Column(Integer, nullable=True)
    # ── Travel attributes ──────────────────────────────────────────────────
    # DERIVED, recomputed by the maintenance sweep from saves, completed
    # visits and ratings (place_signals.py). Deliberately NOT admin-editable:
    # they are measurements of what people actually did, and a hand-set
    # "popularity" would be an opinion wearing the costume of a fact.
    popularity_score = Column(Float, default=0.0)
    hidden_gem_score = Column(Float, default=0.0)
    tourist_level = Column(String, nullable=True)
    avg_visit_minutes = Column(Integer, nullable=True)
    # ADMIN-ENTERED, because nothing in the database implies them. Empty is
    # honest; a guess would not be.
    subcategory = Column(String, nullable=True)
    price_level = Column(Integer, nullable=True)   # 0 free .. 3 expensive
    # Admin switch for the spot card's Trailhead section (the trailheads and
    # hiking_routes tables). The app asks for trailheads only when it is on,
    # so a spot without them makes no extra request. A row from before the
    # column existed holds NULL, which reads as off everywhere.
    trailheads_enabled = Column(Boolean, default=False)
    # Loaded on first use, one query per place: a list that reads it must ask for
    # it up front with selectinload(Place.categories). Ordered, because the app
    # shows a place's first category.
    categories = relationship("Category", secondary=place_categories, backref="places",
                              order_by="Category.id")
    __table_args__ = (UniqueConstraint('latitude', 'longitude', name='_lat_lon_uc'),)

class PlaceHours(Base):
    """Per-weekday opening hours for a place (0=Monday ... 6=Sunday). Lets a
    place express things the single opening_time/closing_time/is_24_hours
    trio on Place cannot, like being closed on Mondays. A place with no rows
    here falls back to that legacy trio; this table only overrides days it
    has a row for."""
    __tablename__ = "place_hours"
    id = Column(Integer, primary_key=True, index=True)
    place_id = Column(Integer, ForeignKey('places.id', ondelete="CASCADE"), index=True)
    weekday = Column(Integer)              # 0=Monday ... 6=Sunday
    opens = Column(String, nullable=True)  # "HH:MM"
    closes = Column(String, nullable=True) # "HH:MM"
    closed = Column(Boolean, default=False)
    __table_args__ = (UniqueConstraint('place_id', 'weekday', name='_place_hours_weekday_uc'),)

class Trailhead(Base):
    """Where the walk to a spot starts. A spot's own latitude/longitude stay
    its summit and its check-in point: nothing that writes these rows ever
    writes the place's coordinates."""
    __tablename__ = "trailheads"
    id = Column(Integer, primary_key=True, index=True)
    place_id = Column(Integer, ForeignKey('places.id', ondelete="CASCADE"), index=True)
    name = Column(String)
    description = Column(String, nullable=True)
    latitude = Column(Float)
    longitude = Column(Float)
    # At most one per spot; the app shows it first with a "Recommended" pill.
    is_recommended = Column(Boolean, default=False)
    sort_order = Column(Integer, default=0)
    created_at = Column(String, nullable=True)
    updated_at = Column(String, nullable=True)

class HikingRoute(Base):
    """An admin-verified walk from a trailhead to its spot. Every stat is
    worked out by trails.summary.summarise when the path is saved, so the
    card's distance, climb and time mean the same thing whichever way the
    path was made."""
    __tablename__ = "hiking_routes"
    id = Column(Integer, primary_key=True, index=True)
    trailhead_id = Column(Integer, ForeignKey('trailheads.id', ondelete="CASCADE"), index=True)
    name = Column(String)
    source = Column(String)                # osm | gpx | pasted | drawn
    terrain = Column(String, default="normal")   # normal | rough | very_rough
    # At most one per trailhead: the route the card and the map show first.
    is_primary = Column(Boolean, default=False)
    sort_order = Column(Integer, default=0)
    # JSON `[[lat, lon, ele|null], ...]`, already simplified to <= 2,000
    # points (about 40 KB), so the app's read never has to.
    path = Column(Text)
    distance_m = Column(Integer)
    # NULL when no heights could be had, and the time with it: an unmeasured
    # climb is not a flat walk (recurring bug shape 1).
    elevation_gain_m = Column(Integer, nullable=True)
    duration_min = Column(Integer, nullable=True)
    created_at = Column(String, nullable=True)
    updated_at = Column(String, nullable=True)

class SavedPlace(Base):
    __tablename__ = "saved_places"
    id = Column(Integer, primary_key=True, index=True)
    # The owner is the account, not the address (ACCOUNT_EMAIL_COLUMNS):
    # user_email is a copy. owner_state: NULL = written before account-ID
    # ownership and awaiting the backfill; owned | unowned | quarantined.
    user_id = Column(Integer, ForeignKey("users.id"), nullable=True, index=True)
    owner_state = Column(String, nullable=True)
    user_email = Column(String, index=True)
    # A bookmark of a deleted spot is nothing: it goes with the spot, as the
    # spot's ratings and photos do. A database from before the key gets it
    # from _ensure_saved_places_place_fk.
    place_id = Column(Integer, ForeignKey("places.id", ondelete="CASCADE",
                                          name="saved_places_place_id_fkey"),
                      index=True)
    __table_args__ = (UniqueConstraint('user_email', 'place_id', name='_user_place_uc'),)

class PlaceVisit(Base):
    """A verified real-world completion of a place by a user (the 'task done' record)."""
    __tablename__ = "place_visits"
    id = Column(Integer, primary_key=True, index=True)
    # The owner is the account, not the address (ACCOUNT_EMAIL_COLUMNS):
    # user_email is a copy. owner_state: NULL = written before account-ID
    # ownership and awaiting the backfill; owned | unowned | quarantined.
    user_id = Column(Integer, ForeignKey("users.id"), nullable=True, index=True)
    owner_state = Column(String, nullable=True)
    user_email = Column(String, index=True)
    place_id = Column(Integer, ForeignKey('places.id', ondelete="CASCADE"), index=True)
    visited_at = Column(String)          # ISO timestamp (server clock)
    lat = Column(Float)                  # coordinates the client reported
    lon = Column(Float)
    points_awarded = Column(Integer, default=0)
    __table_args__ = (UniqueConstraint('user_email', 'place_id', name='_user_place_visit_uc'),)

class VisitPhoto(Base):
    """User-contributed photos for a completed place (max 3 per user per place)."""
    __tablename__ = "visit_photos"
    id = Column(Integer, primary_key=True, index=True)
    # The owner is the account, not the address (ACCOUNT_EMAIL_COLUMNS):
    # user_email is a copy. owner_state: NULL = written before account-ID
    # ownership and awaiting the backfill; owned | unowned | quarantined.
    user_id = Column(Integer, ForeignKey("users.id"), nullable=True, index=True)
    owner_state = Column(String, nullable=True)
    user_email = Column(String, index=True)
    place_id = Column(Integer, ForeignKey('places.id', ondelete="CASCADE"), index=True)
    image_url = Column(String, nullable=False)
    created_at = Column(String)
    # The photo safety check (image_safety; owner request, 2026-11-27).
    # NULL or "approved" = shown to everyone; "pending" = held for an admin,
    # shown to its owner only. NULL for every photo stored before the check,
    # so those stay as they were. moderation_info is JSON: what decided it
    # (the server's verdict and scores, the app's, reports).
    moderation_status = Column(String, nullable=True, index=True)
    moderation_info = Column(Text, nullable=True)


class PhotoReport(Base):
    """A traveller's report about someone else's visit photo, with the reason
    they picked (PHOTO_REPORT_REASONS) and the admin's reply to them.

    A record, not a flag: it outlives the photo (photo_id goes NULL), because
    the person who reported it is still owed an answer after it was removed,
    and a copyright complaint has to be readable later. It copies the spot's
    name for the same reason. Open until an admin decides about the photo or
    the photo goes; one per photo per account. It goes with the reporter's
    account. Since cases (2026-12-06) owner_id says whose photo it was: an
    admin-only column, blanked when that owner's account is purged.

    Replaces visit_photo_reports (2026-12-03), which deleted a report the
    moment its photo was decided on. That table is left behind, unread."""
    __tablename__ = "photo_reports"
    __table_args__ = (UniqueConstraint("photo_id", "reporter_id",
                                       name="uq_photo_report"),)
    id = Column(Integer, primary_key=True, index=True)
    photo_id = Column(Integer, ForeignKey("visit_photos.id", ondelete="SET NULL"),
                      index=True, nullable=True)
    place_id = Column(Integer, ForeignKey("places.id", ondelete="SET NULL"),
                      index=True, nullable=True)
    place_name = Column(String)
    reporter_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"),
                         index=True, nullable=False)
    reason = Column(String, nullable=False)
    created_at = Column(String, index=True)
    closed_at = Column(String, nullable=True)
    outcome = Column(String, nullable=True)      # kept | removed | replaced
    reply = Column(Text, nullable=True)
    replied_at = Column(String, nullable=True)
    # Off the admins' "needs a reply" list: answered, or marked as needing none.
    settled_at = Column(String, nullable=True, index=True)
    # ── The case (case-support, 2026-12-06). All NULL on reports from before;
    # status and priority are read through _case_status_expr and
    # _case_priority_expr, never directly.
    # What travellers see instead of any id: GY-XXXXXX (_new_case_ref).
    # Unique where set (ux_photo_reports_case_ref).
    case_ref = Column(String, nullable=True)
    description = Column(Text, nullable=True)       # the reporter's own words
    client_ref = Column(String, nullable=True)      # the app's retry key
    owner_id = Column(Integer, nullable=True, index=True)   # see the docstring
    status = Column(String, nullable=True, index=True)      # CASE_STATUSES
    priority = Column(String, nullable=True, index=True)    # CASE_PRIORITIES
    assignee_email = Column(String, nullable=True, index=True)  # an admin's
    duplicate_of = Column(Integer, nullable=True)
    updated_at = Column(String, nullable=True)
    # When it last became Resolved, Rejected or Closed; NULL while open. Its
    # evidence is deleted CASE_FILE_KEEP_DAYS after this.
    solved_at = Column(String, nullable=True)


class ReportCategory(Base):
    """A reason a photo can be reported, as admins have set it.

    The six reasons that shipped (PHOTO_REPORT_REASONS) are seeded once by
    seed_case_defaults and never renamed: the key is what old app builds send
    and what reports store. Admins relabel, disable or add. `hides_photo`
    takes over from PHOTO_REPORT_HIDING_REASONS: enough reports of such a kind
    hold the photo for review (a hold, never a penalty on its owner)."""
    __tablename__ = "report_categories"
    key = Column(String, primary_key=True)
    label = Column(String, nullable=False)
    enabled = Column(Boolean, default=True)
    hides_photo = Column(Boolean, default=False)
    default_priority = Column(String, default="Normal")
    sort_order = Column(Integer, default=0)
    created_at = Column(String)
    updated_at = Column(String, nullable=True)


class SupportConversation(Base):
    """One traveller's conversation with GoYo about one case.

    One per case and party: the reporter's, and the photo owner's once an
    admin first writes to them. Separate on purpose: the two must never be
    able to reach each other, and neither may see the other's words or files.
    Both point at the same case, so admins see the whole story. `ref` is the
    only name the app ever knows it by.

    The traveller's general thread is NOT a row here: it is their messages
    with no conversation_id, plus its lazy support_threads row, as before."""
    __tablename__ = "support_conversations"
    __table_args__ = (UniqueConstraint("case_id", "party",
                                       name="uq_support_conversation_party"),)
    id = Column(Integer, primary_key=True, index=True)
    ref = Column(String, unique=True, index=True, nullable=False)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"),
                     index=True, nullable=False)
    case_id = Column(Integer, ForeignKey("photo_reports.id", ondelete="CASCADE"),
                     index=True, nullable=True)
    party = Column(String, nullable=False)          # reporter | owner
    status = Column(String, default="Open")         # Open | Resolved
    assignee_email = Column(String, nullable=True, index=True)  # an admin's
    created_at = Column(String)
    updated_at = Column(String, nullable=True)
    resolved_at = Column(String, nullable=True)


class CaseFile(Base):
    """An image a traveller sent as evidence or in a support conversation, or
    one an admin attached to a message.

    Private. The bytes are re-encoded (metadata gone), sealed with
    key_service.seal_file under the storage name and kept at
    evidence/<name>.bin: the bucket is public through the CDN, and all it
    would serve is ciphertext. Read only through the authenticated file
    routes. `ref` is the only name the app knows.

    Unclaimed (no report or message yet) until one takes it; unclaimed files
    are swept after a day. The bytes are deleted CASE_FILE_KEEP_DAYS after
    their case or conversation is solved; the row stays, with deleted_at, so
    the timeline can say so."""
    __tablename__ = "case_files"
    id = Column(Integer, primary_key=True, index=True)
    ref = Column(String, unique=True, index=True, nullable=False)
    storage_key = Column(String, unique=True, nullable=False)
    # The traveller whose conversation it belongs to: the uploader for a
    # traveller's file, the recipient for an admin's.
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"),
                     index=True, nullable=True)
    uploader = Column(String, nullable=False)        # traveller | admin
    uploader_id = Column(Integer, nullable=True)     # users.id of the uploader
    case_id = Column(Integer, ForeignKey("photo_reports.id", ondelete="SET NULL"),
                     index=True, nullable=True)
    conversation_id = Column(Integer, ForeignKey("support_conversations.id",
                                                 ondelete="SET NULL"),
                             index=True, nullable=True)
    message_id = Column(Integer, nullable=True, index=True)
    content_type = Column(String)
    bytes = Column(Integer)
    width = Column(Integer, nullable=True)
    height = Column(Integer, nullable=True)
    sha256 = Column(String, nullable=True)
    created_at = Column(String, index=True)
    claimed_at = Column(String, nullable=True)
    deleted_at = Column(String, nullable=True)


class CaseEvent(Base):
    """One line of a case's timeline: what changed, who did it, when.

    The audit log answers "what did this admin do today"; this answers "how
    did this case get here". `note` is the admin's internal note on the
    change and is never shown to a traveller."""
    __tablename__ = "case_events"
    id = Column(Integer, primary_key=True, index=True)
    case_id = Column(Integer, ForeignKey("photo_reports.id", ondelete="CASCADE"),
                     index=True, nullable=False)
    at = Column(String, index=True)
    actor = Column(String)          # an admin's address | reporter | owner | system
    event = Column(String)          # created, status, priority, assign, ...
    from_value = Column(String, nullable=True)
    to_value = Column(String, nullable=True)
    note = Column(Text, nullable=True)
    detail = Column(Text, nullable=True)


class InternalNote(Base):
    """A private note between admins on a case, a case conversation, or a
    traveller's general thread (by account id). Never in any app response."""
    __tablename__ = "internal_notes"
    id = Column(Integer, primary_key=True, index=True)
    case_id = Column(Integer, ForeignKey("photo_reports.id", ondelete="CASCADE"),
                     index=True, nullable=True)
    conversation_id = Column(Integer, ForeignKey("support_conversations.id",
                                                 ondelete="CASCADE"),
                             index=True, nullable=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"),
                     index=True, nullable=True)
    author_email = Column(String)
    text = Column(Text)
    created_at = Column(String, index=True)


class SupportIdentity(Base):
    """A name support messages can go out under: "GoYo Chat Support" (the
    default) and "GoYo Team", seeded by seed_case_defaults. Super Admins add,
    rename or disable one, never delete it: messages keep the key."""
    __tablename__ = "support_identities"
    key = Column(String, primary_key=True)
    display_name = Column(String, nullable=False)
    enabled = Column(Boolean, default=True)
    is_default = Column(Boolean, default=False)
    sort_order = Column(Integer, default=0)
    created_at = Column(String)
    updated_at = Column(String, nullable=True)

class PlaceRating(Base):
    """One rating per user per place; Place.rating/num_ratings are derived."""
    __tablename__ = "place_ratings"
    id = Column(Integer, primary_key=True, index=True)
    # The owner is the account, not the address (ACCOUNT_EMAIL_COLUMNS):
    # user_email is a copy. owner_state: NULL = written before account-ID
    # ownership and awaiting the backfill; owned | unowned | quarantined.
    user_id = Column(Integer, ForeignKey("users.id"), nullable=True, index=True)
    owner_state = Column(String, nullable=True)
    user_email = Column(String, index=True)
    place_id = Column(Integer, ForeignKey('places.id', ondelete="CASCADE"), index=True)
    rating = Column(Float, nullable=False)
    __table_args__ = (UniqueConstraint('user_email', 'place_id', name='_user_place_rating_uc'),)

class GeneratedItinerary(Base):
    """A plan the engine produced, recorded as a SKELETON rather than a blob.

    The learning loop needs to know which places were proposed to whom and
    what happened next. It has no use for the rendered plan -- that is
    kilobytes of JSON whose only purpose is re-drawing a trip nobody saved,
    and it is exactly what would fill the database. So there is deliberately
    no plan_json column here; a trip the traveller SAVED already keeps its
    full body in saved_itineraries.

    `saved_itinerary_id` is what separates a kept trip from a discarded one.
    Unsaved skeletons expire (retention.py); saved ones stay as long as the
    trip does.
    """
    __tablename__ = "generated_itineraries"
    id = Column(Integer, primary_key=True, index=True)
    # The owner is the account, not the address (ACCOUNT_EMAIL_COLUMNS):
    # user_email is a copy. owner_state: NULL = written before account-ID
    # ownership and awaiting the backfill; owned | unowned | quarantined.
    user_id = Column(Integer, ForeignKey("users.id"), nullable=True, index=True)
    owner_state = Column(String, nullable=True)
    user_email = Column(String, index=True, nullable=True)
    area_name = Column(String, nullable=True)
    num_days = Column(Integer, default=0)
    total_distance_km = Column(Float, default=0.0)
    saved_itinerary_id = Column(Integer, nullable=True, index=True)
    created_at = Column(String, index=True)


class ItineraryItem(Base):
    """One sightseeing stop inside a generated plan.

    Only spots: travel legs, meals and the base bookends are not places
    anybody chose, so they say nothing about taste. Rows are a handful of
    integers, which is what makes keeping them affordable when the plan they
    came from is not.
    """
    __tablename__ = "itinerary_items"
    id = Column(Integer, primary_key=True, index=True)
    generated_itinerary_id = Column(Integer, index=True)
    day_index = Column(Integer, default=0)
    position = Column(Integer, default=0)
    place_id = Column(Integer, index=True)
    planned_minutes = Column(Integer, default=0)


class PlaceExternalSource(Base):
    """Which open-data record a GoYo place corresponds to.

    Its own table rather than columns on `places` because one place can be
    known to several sources at once, and because adding a column to a table
    that already exists in production is the operation that has broken this
    app before -- a new table is created outright by create_all.

    The link is what makes matching cheap AND stable: once Edinburgh Castle is
    known to be Q23413, no amount of renaming on either side can lose it.
    """
    __tablename__ = "place_external_sources"
    id = Column(Integer, primary_key=True, index=True)
    place_id = Column(Integer, ForeignKey("places.id", ondelete="CASCADE"), index=True)
    source = Column(String, index=True)          # "wikidata" | "osm"
    external_id = Column(String, index=True)     # "Q23413"
    source_url = Column(String, nullable=True)
    created_at = Column(String)
    updated_at = Column(String)
    __table_args__ = (
        UniqueConstraint("source", "external_id", name="_source_external_uc"),
    )


class PlaceImportCandidate(Base):
    """A place the open data knows about and GoYo does not, held at the door.

    Deliberately NOT written straight into `places`: that table is what the
    itinerary engine treats as fact, and an unreviewed record from an external
    source has no business in it. Candidates wait here until somebody approves
    them.
    """
    __tablename__ = "place_import_candidates"
    id = Column(Integer, primary_key=True, index=True)
    place_name = Column(String, index=True)
    latitude = Column(Float)
    longitude = Column(Float)
    description = Column(Text, nullable=True)
    category = Column(String, nullable=True)
    source = Column(String, index=True)
    external_id = Column(String, index=True)
    source_url = Column(String, nullable=True)
    # How sure the collector is that this is a real, distinct, visitable place.
    confidence = Column(Float, default=0.0)
    # pending | approved | rejected | merged
    status = Column(String, default="pending", index=True)
    created_at = Column(String)
    __table_args__ = (
        UniqueConstraint("source", "external_id", name="_candidate_source_uc"),
    )


class DestinationKnowledge(Base):
    """What the open data said about a destination, and when.

    The whole point of the layer being affordable: the second traveller to ask
    for Edinburgh is answered from here. Stored as JSON rather than rows
    because it is a cache of someone else's data, never a source of truth --
    it can be deleted at any time and the only cost is one slow request.
    """
    __tablename__ = "destination_knowledge"
    id = Column(Integer, primary_key=True, index=True)
    destination = Column(String, unique=True, index=True)
    places_json = Column(Text)
    source_updated_at = Column(String)


class BehaviourEvent(Base):
    """One thing a traveller did that says something about what they like.

    ONE append-only stream for every signal, rather than a table per signal.
    That is what lets a new signal -- removing a place, skipping one, editing
    a plan, booking, navigating, an explicit like or dislike -- arrive as a
    new `event_type` value rather than as a schema change and a new code path.

    `weight` is how much this event is allowed to teach (see preferences.py).
    A saved itinerary is the strong positive. A plan that was merely generated
    is recorded at weight 0: worth having, so save rate stays measurable, but
    it teaches nothing, because not saving is not the same as rejecting -- the
    traveller may simply have meant to come back to it.

    Rows are small and expire (see retention.py); the profile they feed is
    permanent, so nothing the learning system needs is lost when they go.
    """
    __tablename__ = "behaviour_events"
    id = Column(Integer, primary_key=True, index=True)
    # The owner is the account, not the address (ACCOUNT_EMAIL_COLUMNS):
    # user_email is a copy. owner_state: NULL = written before account-ID
    # ownership and awaiting the backfill; owned | unowned | quarantined.
    user_id = Column(Integer, ForeignKey("users.id"), nullable=True, index=True)
    owner_state = Column(String, nullable=True)
    user_email = Column(String, index=True)
    event_type = Column(String, index=True)
    place_id = Column(Integer, nullable=True, index=True)
    itinerary_id = Column(Integer, nullable=True, index=True)
    weight = Column(Float, default=0.0)
    # What this event says, as {dimension: 0..1} — see
    # preferences.dimensions_from_itinerary.
    dimensions_json = Column(String, nullable=True)
    created_at = Column(String, index=True)


class UserPreferenceProfile(Base):
    """The distilled version of everything above: one row per traveller.

    A cache of the event stream, never a second source of truth -- it can
    always be rebuilt with preferences.profile_from_events. That is what makes
    the raw events safe to expire: this is what the ranker actually reads, and
    it is tiny and permanent.
    """
    __tablename__ = "user_preference_profiles"
    id = Column(Integer, primary_key=True, index=True)
    # The owner is the account, not the address (ACCOUNT_EMAIL_COLUMNS):
    # user_email is a copy. owner_state: NULL = written before account-ID
    # ownership and awaiting the backfill; owned | unowned | quarantined.
    user_id = Column(Integer, ForeignKey("users.id"), nullable=True, index=True)
    owner_state = Column(String, nullable=True)
    user_email = Column(String, unique=True, index=True)
    scores_json = Column(String, nullable=True)
    events_seen = Column(Integer, default=0)
    updated_at = Column(String, nullable=True)


class SavedItinerary(Base):
    __tablename__ = "saved_itineraries"
    id = Column(Integer, primary_key=True, index=True)
    # The owner is the account, not the address (ACCOUNT_EMAIL_COLUMNS):
    # user_email is a copy. owner_state: NULL = written before account-ID
    # ownership and awaiting the backfill; owned | unowned | quarantined.
    user_id = Column(Integer, ForeignKey("users.id"), nullable=True, index=True)
    owner_state = Column(String, nullable=True)
    user_email = Column(String, index=True)
    name = Column(String)
    created_at = Column(String)
    payload_json = Column(String)    # request that produced the plan (for rebuilds)
    plan_json = Column(String)       # the built plan as returned by the engine
    completed_days = Column(String, default="")  # CSV of finished day indexes

class OwnershipReview(Base):
    """A legacy row the ownership backfill would not assign: no positive
    evidence of whose it is. The row itself stays `quarantined` with no owner,
    so nobody sees it, and the backfill never looks at it again. Only the
    owner's reviewed UPDATE (prod-check.md) assigns it, and records that here."""
    __tablename__ = "ownership_reviews"
    id = Column(Integer, primary_key=True, index=True)
    table_name = Column(String, index=True)
    row_id = Column(Integer)
    address = Column(String, index=True)     # the copy the row carried
    reason = Column(String, index=True)      # no_account | predates_account | ...
    found_at = Column(String)
    resolved_at = Column(String, nullable=True)
    resolved_by = Column(String, nullable=True)
    resolution = Column(String, nullable=True)

class RetentionReviewRow(Base):
    """A row a retention policy chose by its date-shaped stamp but could not
    read (retention.py, _expire): "2023-02-30 ..." passes the SQL filter and
    fails the parse. Never deleted on a guess, and recorded here so the sweep
    stops re-reading it -- a full batch of them used to stand in front of the
    expired rows behind, every day. Only for the stamp it had when found: one
    someone corrects is read again, and its entry goes. Holds the table, the
    row's id and the unreadable stamp, nothing else."""
    __tablename__ = "retention_review_rows"
    __table_args__ = (UniqueConstraint("table_name", "row_id",
                                       name="_retention_review_row_uc"),)
    id = Column(Integer, primary_key=True, index=True)
    table_name = Column(String, index=True)
    row_id = Column(Integer)
    raw_value = Column(String)
    found_at = Column(String)

class AddressEvent(Base):
    """An address changed hands: `released` by a rename, `acquired` by a new
    account or a rename. A write naming an address that moved after the
    writer's session began, or one that nobody holds since it was released,
    is refused (see _guard_address_writes), so no live reference is left
    under an address its account has left.

    Raw addresses, so kept only as long as a check reads them: every reader
    looks back minutes (the reuse fence, a sign-up ticket, a write's own
    session), and retention.py deletes a row ADDRESS_EVENT_RETENTION_DAYS
    after `at`. Past that, a write naming a long-released address that nobody
    took again is no longer refused here -- its session is refused anyway
    (the address left the account's token), and a row it leaves keyed to the
    address blocks the next taking (_address_blockers) rather than reaching
    whoever takes it."""
    __tablename__ = "address_events"
    id = Column(Integer, primary_key=True, index=True)
    address = Column(String, index=True)
    kind = Column(String)                    # released | acquired
    user_id = Column(Integer, nullable=True)
    at = Column(Float, index=True)           # epoch seconds, app clock

# Schema setup -- and, at the bottom of this file, startup seeding and the coin
# backfill -- runs one process at a time on Postgres.
#
# Every uvicorn worker imports this module, so every worker runs create_all()
# and the ALTER blocks below, all at the same moment. On 2026-09-24 the deploy
# that added `app_feedback` had both workers issue its CREATE TABLE together;
# the loser died on a UniqueViolation over pg_class_relname_nsp_index
# (app_feedback_id_seq) and uvicorn respawned it. It recovered because the
# winner had already finished -- the per-column commits further down exist
# because the same race once took a deadlock instead.
#
# A TRANSACTION-level advisory lock, not pg_advisory_lock: the schema work runs
# on other pooled connections, and a session lock whose unlock went missing
# would survive this connection's return to SQLAlchemy's pool, stalling every
# later boot. Ending the transaction -- commit, or the rollback the pool does
# on return, or the server dropping a dead worker's socket -- always releases
# it. Being transaction-scoped, it also holds behind a transaction-mode pooler.
#
# Bounded by lock_timeout, and a lock that cannot be had is shouted about and
# then skipped: booting unserialised is the old behaviour, refusing to boot is
# an outage. But the log line after a deploy means the coin backfill may have
# run twice at once too -- check the vault's total_minted against signups.
# SQLite needs none of this -- one file behind WAL already takes
# one writer at a time.
_SCHEMA_LOCK_KEY = 0x476F596F   # "GoYo" in ASCII; any constant, shared by all


def _begin_schema_lock(bind):
    """Take the schema lock. Returns the connection holding it, or None."""
    if bind.dialect.name != "postgresql":
        return None
    conn = None
    try:
        conn = bind.connect()
        conn.execute(text("SET LOCAL lock_timeout = '60s'"))
        conn.execute(text("SELECT pg_advisory_xact_lock(:k)"),
                     {"k": _SCHEMA_LOCK_KEY})
        return conn
    except Exception as exc:  # noqa: BLE001
        print(f"[schema] could not take the schema lock, "
              f"starting up unserialised: {exc}")
        if conn is not None:
            conn.close()
        return None


def _end_schema_lock(conn):
    """Release the lock taken by _begin_schema_lock (None is a no-op)."""
    if conn is None:
        return
    try:
        conn.commit()
    except Exception:  # noqa: BLE001
        pass   # close() below rolls back, which releases it just the same
    finally:
        conn.close()


# Columns added to tables that ALREADY EXIST, on BOTH backends.
#
# create_all() creates missing tables; it never adds a column to a table
# that is already there. That gap took production down: pref_interests and
# pref_dietary were added to `users`, the in-place migrations below ran
# only on SQLite, and every Postgres worker died on the first query with
# "column users.pref_interests does not exist" -- a 502 for the whole API
# from an entirely additive change.
#
# So additive columns are declared once, here, and applied to whichever
# backend is running. Nullable and additive only: this must never move or
# rewrite data, which is what a real migration tool would be for.
_ADDITIVE_COLUMNS = [
    # (table, column, sqlite type, postgres type)
    ("users", "pref_interests", "VARCHAR", "VARCHAR"),
    ("users", "token_version", "INTEGER", "INTEGER"),
    ("users", "pref_dietary", "VARCHAR", "VARCHAR"),
    ("places", "popularity_score", "FLOAT", "DOUBLE PRECISION"),
    ("places", "hidden_gem_score", "FLOAT", "DOUBLE PRECISION"),
    ("places", "tourist_level", "VARCHAR", "VARCHAR"),
    ("places", "avg_visit_minutes", "INTEGER", "INTEGER"),
    ("places", "subcategory", "VARCHAR", "VARCHAR"),
    ("places", "price_level", "INTEGER", "INTEGER"),
    # No DEFAULT, like every entry here: existing rows get NULL, and every
    # reader treats NULL as off (PlaceSchema, the app trailheads route).
    ("places", "trailheads_enabled", "BOOLEAN", "BOOLEAN"),
    ("app_feedback", "priority", "VARCHAR", "VARCHAR"),
    ("app_feedback", "severity", "VARCHAR", "VARCHAR"),
    ("app_feedback", "assignee_email", "VARCHAR", "VARCHAR"),
    ("app_feedback", "resolution", "VARCHAR", "VARCHAR"),
    ("app_feedback", "first_response_at", "VARCHAR", "VARCHAR"),
    ("app_feedback", "resolved_at", "VARCHAR", "VARCHAR"),
    ("app_feedback", "updated_at", "VARCHAR", "VARCHAR"),
    # Account-ID ownership (ACCOUNT_EMAIL_COLUMNS). The foreign key is a plain
    # NO ACTION reference: an erase that forgot an owned table fails loudly
    # instead of leaving a row a later backfill could hand to someone else.
    ("saved_itineraries", "user_id", "INTEGER REFERENCES users(id)", "INTEGER REFERENCES users(id)"),
    ("saved_itineraries", "owner_state", "VARCHAR", "VARCHAR"),
    ("saved_places", "user_id", "INTEGER REFERENCES users(id)", "INTEGER REFERENCES users(id)"),
    ("saved_places", "owner_state", "VARCHAR", "VARCHAR"),
    ("place_visits", "user_id", "INTEGER REFERENCES users(id)", "INTEGER REFERENCES users(id)"),
    ("place_visits", "owner_state", "VARCHAR", "VARCHAR"),
    ("visit_photos", "user_id", "INTEGER REFERENCES users(id)", "INTEGER REFERENCES users(id)"),
    ("visit_photos", "owner_state", "VARCHAR", "VARCHAR"),
    ("place_ratings", "user_id", "INTEGER REFERENCES users(id)", "INTEGER REFERENCES users(id)"),
    ("place_ratings", "owner_state", "VARCHAR", "VARCHAR"),
    ("user_coins", "user_id", "INTEGER REFERENCES users(id)", "INTEGER REFERENCES users(id)"),
    ("user_coins", "owner_state", "VARCHAR", "VARCHAR"),
    ("generated_itineraries", "user_id", "INTEGER REFERENCES users(id)", "INTEGER REFERENCES users(id)"),
    ("generated_itineraries", "owner_state", "VARCHAR", "VARCHAR"),
    ("behaviour_events", "user_id", "INTEGER REFERENCES users(id)", "INTEGER REFERENCES users(id)"),
    ("behaviour_events", "owner_state", "VARCHAR", "VARCHAR"),
    ("user_preference_profiles", "user_id", "INTEGER REFERENCES users(id)", "INTEGER REFERENCES users(id)"),
    ("user_preference_profiles", "owner_state", "VARCHAR", "VARCHAR"),
    ("login_events", "user_id", "INTEGER REFERENCES users(id)", "INTEGER REFERENCES users(id)"),
    ("login_events", "owner_state", "VARCHAR", "VARCHAR"),
    ("app_feedback", "user_id", "INTEGER REFERENCES users(id)", "INTEGER REFERENCES users(id)"),
    ("app_feedback", "owner_state", "VARCHAR", "VARCHAR"),
    ("user_coins", "seal_version", "INTEGER", "INTEGER"),
    ("deleted_accounts", "user_id", "INTEGER", "INTEGER"),
    ("users", "email_since", "INTEGER", "INTEGER"),
    # All three backfilled from deleted_at by backfill_deletion_deadlines(),
    # which runs under the schema lock once the deletion constants exist.
    ("deleted_accounts", "restore_until", "VARCHAR", "VARCHAR"),
    ("deleted_accounts", "ledger_expires_at", "VARCHAR", "VARCHAR"),
    ("deleted_accounts", "ledger_retired_at", "VARCHAR", "VARCHAR"),
    ("deleted_accounts", "held_reason", "VARCHAR", "VARCHAR"),
    ("deleted_accounts", "settlement_held_reason", "VARCHAR", "VARCHAR"),
    ("deleted_accounts", "held_coins", "INTEGER", "INTEGER"),
    ("deleted_accounts", "held_paid_levels", "INTEGER", "INTEGER"),
    ("visit_photos", "moderation_status", "VARCHAR", "VARCHAR"),
    ("visit_photos", "moderation_info", "TEXT", "TEXT"),
    ("users", "admin_role", "VARCHAR", "VARCHAR"),
    # Photo reports became cases (case-support, 2026-12-06).
    ("photo_reports", "case_ref", "VARCHAR", "VARCHAR"),
    ("photo_reports", "description", "TEXT", "TEXT"),
    ("photo_reports", "client_ref", "VARCHAR", "VARCHAR"),
    ("photo_reports", "owner_id", "INTEGER", "INTEGER"),
    ("photo_reports", "status", "VARCHAR", "VARCHAR"),
    ("photo_reports", "priority", "VARCHAR", "VARCHAR"),
    ("photo_reports", "assignee_email", "VARCHAR", "VARCHAR"),
    ("photo_reports", "duplicate_of", "INTEGER", "INTEGER"),
    ("photo_reports", "updated_at", "VARCHAR", "VARCHAR"),
    ("photo_reports", "solved_at", "VARCHAR", "VARCHAR"),
    ("support_messages", "conversation_id", "INTEGER", "INTEGER"),
    ("support_messages", "identity", "VARCHAR", "VARCHAR"),
    ("support_messages", "author_email", "VARCHAR", "VARCHAR"),
    ("support_messages", "kind", "VARCHAR", "VARCHAR"),
]

# The same, for tables whose models are declared after the first create_all
# (moderation_actions is defined far below). Applied after the second one, so
# no ALTER ever meets a table that does not exist yet.
_LATE_ADDITIVE_COLUMNS = [
    ("moderation_actions", "case_id", "INTEGER", "INTEGER"),
]

# Indexes on tables that ALREADY EXIST, on BOTH backends.
#
# The same gap one level down: `index=True` on a model column is only acted
# on when create_all() CREATES the table, so it buys nothing on a table
# that already shipped -- and app_feedback predates every triage column
# above. Without this the admin filters scan the whole table instead. One
# CREATE INDEX IF NOT EXISTS covers both backends.
_ADDITIVE_INDEXES = [
    # (index name, table, column) -- named the way SQLAlchemy would, so a
    # freshly created table and a migrated one end up with the same index.
    ("ix_app_feedback_platform", "app_feedback", "platform"),
    ("ix_app_feedback_device_model", "app_feedback", "device_model"),
    ("ix_app_feedback_screen", "app_feedback", "screen"),
    ("ix_app_feedback_priority", "app_feedback", "priority"),
    ("ix_app_feedback_severity", "app_feedback", "severity"),
    ("ix_app_feedback_assignee_email", "app_feedback", "assignee_email"),
    ("ix_saved_itineraries_user_id", "saved_itineraries", "user_id"),
    ("ix_saved_places_user_id", "saved_places", "user_id"),
    ("ix_place_visits_user_id", "place_visits", "user_id"),
    ("ix_visit_photos_user_id", "visit_photos", "user_id"),
    ("ix_place_ratings_user_id", "place_ratings", "user_id"),
    ("ix_user_coins_user_id", "user_coins", "user_id"),
    ("ix_generated_itineraries_user_id", "generated_itineraries", "user_id"),
    ("ix_behaviour_events_user_id", "behaviour_events", "user_id"),
    ("ix_user_preference_profiles_user_id", "user_preference_profiles", "user_id"),
    ("ix_login_events_user_id", "login_events", "user_id"),
    ("ix_app_feedback_user_id", "app_feedback", "user_id"),
    ("ix_deleted_accounts_user_id", "deleted_accounts", "user_id"),
    # The retention sweep's range scan (retention.address_events). The model
    # has had index=True on `at` since the table was created, so this only
    # makes sure of it on a database where that create predates the index.
    ("ix_address_events_at", "address_events", "at"),
    # The admin photo review queue, and the public wall's filter.
    ("ix_visit_photos_moderation_status", "visit_photos", "moderation_status"),
    # The Moderation Centre's filters and the support inbox's grouping. The
    # names are the ones create_all gives the models' index=True columns.
    ("ix_photo_reports_owner_id", "photo_reports", "owner_id"),
    ("ix_photo_reports_status", "photo_reports", "status"),
    ("ix_photo_reports_priority", "photo_reports", "priority"),
    ("ix_photo_reports_assignee_email", "photo_reports", "assignee_email"),
    ("ix_support_messages_conversation_id", "support_messages",
     "conversation_id"),
]

# Unique only where set: no report from before cases has a reference, and
# those NULLs must not collide (both backends treat NULLs as distinct anyway;
# the WHERE keeps the index small).
_ADDITIVE_PARTIAL_UNIQUE_INDEXES = [
    # (index name, table, column)
    ("ux_photo_reports_case_ref", "photo_reports", "case_ref"),
]

# One owner, one of each: a wallet, a preference profile, and a save, a visit
# and a rating per place. Partial, so quarantined rows (no owner) are exempt
# while they wait for review. Created before the ownership backfill runs, which
# on the first deploy means over all-NULL columns, so it cannot fail there; the
# backfill then quarantines any row that would break one (`duplicate_owner`).
# account_cutover_status() keeps renames off if one could not be created.
_ADDITIVE_UNIQUE_INDEXES = [
    # (index name, table, columns)
    ("ux_user_coins_owner", "user_coins", "user_id"),
    ("ux_user_preference_profiles_owner", "user_preference_profiles", "user_id"),
    ("ux_saved_places_owner", "saved_places", "user_id, place_id"),
    ("ux_place_visits_owner", "place_visits", "user_id, place_id"),
    ("ux_place_ratings_owner", "place_ratings", "user_id, place_id"),
]

# One account per address, whatever its case or surrounding spaces. Two legacy
# users rows could hold "Case@x" and "case@x" (report 2026-11-25, #109); the
# code keeps such a pair apart, and case_collision_check.py found none in
# production that day. This makes the database refuse a new pair, so the
# acquisition check (_claim_address) is no longer the only thing in the way.
# The expression is the check's own, lower(trim(email)), so the two agree.
USERS_EMAIL_INDEX = "ux_users_email_lower"


def _create_users_email_index(conn) -> bool:
    """Create USERS_EMAIL_INDEX if it is missing; whether it is in place.

    A database that already holds a pair cannot have it. That must not stop
    the app starting, so it is skipped -- loudly, naming the check that lists
    the pair (prod-check.md in .claude/workflow/owner-id-reads/ has the
    remediation) -- and tried again on every start until it lands."""
    try:
        conn.execute(text(
            f"CREATE UNIQUE INDEX IF NOT EXISTS {USERS_EMAIL_INDEX} "
            f"ON users (lower(trim(email)))"))
        conn.commit()
        return True
    except Exception as _exc:  # noqa: BLE001
        print(f"[schema] could not create {USERS_EMAIL_INDEX} (usually two "
              f"accounts holding one address in different case or spacing; "
              f"case_collision_check.py lists them): {_exc}")
        try:
            conn.rollback()
        except Exception:  # noqa: BLE001
            pass
        return False


SAVED_PLACES_PLACE_FK = "saved_places_place_id_fkey"
_SAVED_PLACES_PLACE_FK_EXISTS = text(
    "SELECT 1 FROM pg_constraint WHERE contype = 'f' "
    "AND conrelid = 'saved_places'::regclass "
    "AND confrelid = 'places'::regclass")


def _ensure_saved_places_place_fk(conn) -> bool:
    """Give a Postgres saved_places from before the key its key to places
    (ON DELETE CASCADE, as SavedPlace declares); whether it is in place.
    SQLite enforces no keys, so there it is False and nothing is done.

    The rows the key would refuse -- a place_id that is NULL or names no spot,
    left by the save route that never looked and by spot deletes that never
    cleaned up -- are deleted first, not quarantined: a bookmark of a spot
    that is gone has nothing to restore it to, and Postgres never reuses an
    id. One transaction, with saved_places locked, so no row slips in between
    the delete and the key. Logs the count only. A failure (usually the lock
    timing out behind traffic) is logged and rolled back, and the next start
    tries again; prod-check.md in .claude/workflow/saved-place-check/ counts
    what is waiting."""
    if conn.dialect.name != "postgresql":
        return False
    try:
        if conn.execute(_SAVED_PLACES_PLACE_FK_EXISTS).first():
            conn.commit()
            return True
        conn.execute(text("SET LOCAL lock_timeout = '10s'"))
        conn.execute(text("LOCK TABLE saved_places IN SHARE ROW EXCLUSIVE MODE"))
        if conn.execute(_SAVED_PLACES_PLACE_FK_EXISTS).first():
            conn.commit()     # another worker added it while this one waited
            return True
        removed = conn.execute(text(
            "DELETE FROM saved_places s WHERE s.place_id IS NULL OR NOT EXISTS "
            "(SELECT 1 FROM places p WHERE p.id = s.place_id)")).rowcount
        conn.execute(text(
            f"ALTER TABLE saved_places ADD CONSTRAINT {SAVED_PLACES_PLACE_FK} "
            f"FOREIGN KEY (place_id) REFERENCES places(id) ON DELETE CASCADE"))
        conn.commit()
        print(f"[schema] {SAVED_PLACES_PLACE_FK} added; removed {removed} "
              f"orphaned saved_places row(s)")
        return True
    except Exception as _exc:  # noqa: BLE001
        print(f"[schema] could not add {SAVED_PLACES_PLACE_FK}: {_exc}")
        try:
            conn.rollback()
        except Exception:  # noqa: BLE001
            pass
        return False


def _apply_additive_columns(conn, is_sqlite, columns):
    """Add each (table, column, SQLite type, Postgres type) in `columns` that
    is missing, one transaction per column (the reason is spelled out below).
    _ADDITIVE_COLUMNS at startup, _LATE_ADDITIVE_COLUMNS after the second
    create_all."""
    for _table, _col, _sqlite_type, _pg_type in columns:
        try:
            if is_sqlite:
                _existing = [r[1] for r in conn.execute(
                    text(f"PRAGMA table_info({_table})"))]
                if _col not in _existing:
                    conn.execute(text(
                        f"ALTER TABLE {_table} ADD COLUMN {_col} {_sqlite_type}"))
            else:
                # Postgres has IF NOT EXISTS, so this is idempotent on its own.
                conn.execute(text(
                    f"ALTER TABLE {_table} ADD COLUMN IF NOT EXISTS {_col} {_pg_type}"))
            # Commit each column on its own. A deploy that recreates the
            # container while the old one is still up runs this block twice at
            # once, and the two race for the same ALTER: on 2026-09-12 one side
            # took a Postgres deadlock on the FIRST column, which aborted its
            # transaction, and every column after it failed with "current
            # transaction is aborted, commands ignored". The other process
            # happened to win and add them all, so it was invisible -- but had
            # the loser been the only writer, the API would have come up
            # missing columns and 502d on the first query, which is exactly the
            # failure this whole block exists to prevent. One column per
            # transaction means a loss costs that column, not the rest of the
            # list.
            conn.commit()
        except Exception as _exc:  # noqa: BLE001
            # A column that cannot be added is worth shouting about, but not
            # worth refusing to boot over -- the API failing to start is a
            # worse outcome than one feature being unavailable.
            print(f"[schema] could not add {_table}.{_col}: {_exc}")
            try:
                conn.rollback()   # clear the aborted transaction for the next
            except Exception:      # noqa: BLE001
                pass


def _run_additive_migrations(conn, is_sqlite):
    """Apply the lists above to `conn` -- the whole in-place migration.

    A function rather than inline startup code so a test can run the real
    thing against a database built to look old, instead of re-implementing
    it and proving only that the lists are spelt right.

    Columns before indexes, and not the other way round: an index on a column
    this run is about to add would raise, be printed, be swallowed, and the API
    would boot with three triage filters unindexed until the next restart.
    """
    _apply_additive_columns(conn, is_sqlite, _ADDITIVE_COLUMNS)

    for _name, _table, _col in _ADDITIVE_INDEXES:
        try:
            conn.execute(text(
                f"CREATE INDEX IF NOT EXISTS {_name} ON {_table}({_col})"))
            conn.commit()   # one per transaction, for the reason spelled out above
        except Exception as _exc:  # noqa: BLE001
            print(f"[schema] could not create {_name}: {_exc}")
            try:
                conn.rollback()
            except Exception:  # noqa: BLE001
                pass

    for _name, _table, _cols in _ADDITIVE_UNIQUE_INDEXES:
        try:
            conn.execute(text(
                f"CREATE UNIQUE INDEX IF NOT EXISTS {_name} ON {_table}({_cols}) "
                f"WHERE user_id IS NOT NULL"))
            conn.commit()
        except Exception as _exc:  # noqa: BLE001
            print(f"[schema] could not create {_name}: {_exc}")
            try:
                conn.rollback()
            except Exception:  # noqa: BLE001
                pass

    for _name, _table, _col in _ADDITIVE_PARTIAL_UNIQUE_INDEXES:
        try:
            conn.execute(text(
                f"CREATE UNIQUE INDEX IF NOT EXISTS {_name} ON {_table}({_col}) "
                f"WHERE {_col} IS NOT NULL"))
            conn.commit()
        except Exception as _exc:  # noqa: BLE001
            print(f"[schema] could not create {_name}: {_exc}")
            try:
                conn.rollback()
            except Exception:  # noqa: BLE001
                pass

    _create_users_email_index(conn)
    _ensure_saved_places_place_fk(conn)


# Create tables
_schema_lock = _begin_schema_lock(engine)
Base.metadata.create_all(bind=engine)

# SQLite-only startup tuning + in-place schema migrations. A production
# Postgres backend gets its full schema from create_all() above and should
# use a real migration tool (Alembic) — so this whole block is skipped there.
_IS_SQLITE = SQLALCHEMY_DATABASE_URL.startswith("sqlite")
# Spatial index for radius searches. On SQLite a composite B-tree over
# (latitude, longitude) lets the bounding-box prefilter run on the index;
# swap for PostGIS geometry / H3 cells when moving to a spatial database.
with engine.connect() as _conn:
    if _IS_SQLITE:
      # WAL lets concurrent readers proceed while a write is in flight —
      # the prerequisite for running multiple uvicorn workers on one file.
      _conn.execute(text("PRAGMA journal_mode=WAL"))
    _conn.execute(text(
        "CREATE INDEX IF NOT EXISTS ix_places_lat_lon ON places (latitude, longitude)"
    ))
    # Per-user lookups are the hottest queries — index the user column.
    _conn.execute(text(
        "CREATE INDEX IF NOT EXISTS ix_saved_places_user ON saved_places (user_email)"))
    _conn.execute(text(
        "CREATE INDEX IF NOT EXISTS ix_place_visits_user ON place_visits (user_email)"))
    _conn.execute(text(
        "CREATE INDEX IF NOT EXISTS ix_saved_itineraries_user ON saved_itineraries (user_email)"))
    _run_additive_migrations(_conn, _IS_SQLITE)

    # In-place column migrations for pre-existing SQLite databases only
    # (Postgres schemas come fully-formed from create_all / Alembic).
    if _IS_SQLITE:
        _cols = [r[1] for r in _conn.execute(text("PRAGMA table_info(categories)"))]
        if "points" not in _cols:
            _conn.execute(text("ALTER TABLE categories ADD COLUMN points INTEGER DEFAULT 10"))
        # Review workflow columns (existing rows default to approved).
        _pcols = [r[1] for r in _conn.execute(text("PRAGMA table_info(places)"))]
        if "status" not in _pcols:
            _conn.execute(text("ALTER TABLE places ADD COLUMN status VARCHAR DEFAULT 'approved'"))
        if "created_at" not in _pcols:
            _conn.execute(text("ALTER TABLE places ADD COLUMN created_at VARCHAR"))
        if "is_paid" not in _pcols:
            _conn.execute(text("ALTER TABLE places ADD COLUMN is_paid BOOLEAN DEFAULT 0"))
        if "seed_rating" not in _pcols:
            _conn.execute(text("ALTER TABLE places ADD COLUMN seed_rating FLOAT DEFAULT 0"))
        if "seed_count" not in _pcols:
            _conn.execute(text("ALTER TABLE places ADD COLUMN seed_count INTEGER DEFAULT 0"))
        # Opening-hours columns (all optional, added post-launch).
        if "opening_time" not in _pcols:
            _conn.execute(text("ALTER TABLE places ADD COLUMN opening_time VARCHAR"))
        if "closing_time" not in _pcols:
            _conn.execute(text("ALTER TABLE places ADD COLUMN closing_time VARCHAR"))
        if "is_24_hours" not in _pcols:
            _conn.execute(text("ALTER TABLE places ADD COLUMN is_24_hours BOOLEAN DEFAULT 0"))
        # Highlights link to a spot on the map.
        _hcols = [r[1] for r in _conn.execute(text("PRAGMA table_info(highlights)"))]
        if "place_id" not in _hcols:
            _conn.execute(text("ALTER TABLE highlights ADD COLUMN place_id INTEGER"))
        # Username-change tracking + notification preferences on users.
        _ucols = [r[1] for r in _conn.execute(text("PRAGMA table_info(users)"))]
        if "user_name_changed_at" not in _ucols:
            _conn.execute(text("ALTER TABLE users ADD COLUMN user_name_changed_at VARCHAR"))
        for _pref in ("notif_in_app", "notif_device", "notif_email", "notif_offers"):
            if _pref not in _ucols:
                _conn.execute(text(f"ALTER TABLE users ADD COLUMN {_pref} BOOLEAN DEFAULT 1"))
        # Coin economy: wallet + global-vault columns.
        _ccols = [r[1] for r in _conn.execute(text("PRAGMA table_info(user_coins)"))]
        if _ccols and "granted" not in _ccols:
            _conn.execute(text("ALTER TABLE user_coins ADD COLUMN granted INTEGER DEFAULT 0"))
        if _ccols and "awaiting_coins" not in _ccols:
            _conn.execute(text("ALTER TABLE user_coins ADD COLUMN awaiting_coins BOOLEAN DEFAULT 0"))
        if _ccols and "paid_levels" not in _ccols:
            _conn.execute(text("ALTER TABLE user_coins ADD COLUMN paid_levels INTEGER DEFAULT 0"))
        _dcols = [r[1] for r in _conn.execute(text("PRAGMA table_info(deleted_accounts)"))]
        if _dcols and "paid_levels_at_deletion" not in _dcols:
            _conn.execute(text("ALTER TABLE deleted_accounts ADD COLUMN paid_levels_at_deletion INTEGER DEFAULT 0"))
        if "referral_code" not in _ucols:
            _conn.execute(text("ALTER TABLE users ADD COLUMN referral_code VARCHAR"))
    _conn.commit()
_end_schema_lock(_schema_lock)

class AccessGuardMiddleware(BaseHTTPMiddleware):
    """Server-side access control:

    - /api/admin/*  requires `Authorization: Bearer <session token>` from an
      Active Admin account, signed in with the emailed code (`amr: "otp"`; the
      dashboard gets its token at that sign-in) — the client-side login gate
      alone is not a security boundary.
    - /api/auth/*   is rate-limited per IP (brute-force + abuse-cost guard).
    """
    _AUTH_LIMIT = 15          # requests per window per IP
    _AUTH_WINDOW_S = 60.0
    _auth_hits: dict = {}     # ip -> [timestamps]

    async def dispatch(self, request, call_next):
        path = _route_path(request)
        if request.method != "OPTIONS":
            # Logout is exempt: it has nothing to guess (it acts only on a
            # valid token), and a 429 there silently left the token live --
            # the app cannot tell it from success, and a busy carrier NAT
            # shares one IP across many travellers.
            if (path.startswith("/api/auth/")
                    and path != "/api/auth/logout"):
                ip = request.client.host if request.client else "?"
                now = time.time()
                hits = [t for t in self._auth_hits.get(ip, [])
                        if now - t < self._AUTH_WINDOW_S]
                if len(hits) >= self._AUTH_LIMIT:
                    return JSONResponse(
                        status_code=429,
                        content={"detail": "Too many attempts — try again in a minute"})
                hits.append(now)
                if len(self._auth_hits) > 10000:   # cap memory under abuse
                    self._auth_hits.clear()
                self._auth_hits[ip] = hits
            elif path.startswith("/api/admin"):
                # In a thread, as OwnershipGuardMiddleware's check is.
                refused = await anyio.to_thread.run_sync(
                    self._admin_refusal, request, path, limiter=_guard_threads)
                if refused:
                    return refused
        return await call_next(request)

    @staticmethod
    def _admin_refusal(request: Request, path: str) -> Optional[JSONResponse]:
        authz = request.headers.get("authorization", "")
        token = authz[7:] if authz.lower().startswith("bearer ") else ""
        try:
            email = decode_session_token(token) if token else None
        except SessionCheckUnavailable:
            return session_unavailable_response()
        ok = False
        why = None
        role = None
        if email:
            db = SessionLocal()
            try:
                u = db.query(User).filter(User.email == email).first()
                ok = bool(u and u.role == "Admin" and u.status == "Active")
                role = admin_roles.effective(u.admin_role) if ok else None
            except Exception:
                # Same rule as the version check: unknown is a 503, not
                # a 500, and never a pass.
                return session_unavailable_response()
            finally:
                db.close()
            # Only a session the emailed code produced opens the admin API
            # (audit 2026-10-31, finding 4). A valid Admin token from
            # Google/Apple sign-in in the app, or one from before this rule,
            # gets the same 401 as any other refusal; the audit row says why.
            if ok and _token_amr(token) != "otp":
                ok = False
                why = "session was not signed in with an emailed code"
        if not ok:
            ip = request.client.host if request.client else None
            _audit_limited(f"ip:{_ip_bucket(ip)}", email or "unknown",
                           "admin_auth_denied", target=path, detail=why,
                           ip=ip, severity="warning")
            return JSONResponse(
                status_code=401,
                content={"detail": "Admin authorization required"})
        # A proven admin whose role does not reach this part of the panel.
        # 403, never 401: the panel signs out on a 401, and this admin's
        # session is perfectly good -- they just can't do this one thing.
        if not admin_roles.allows(role, request.method, path):
            _audit_limited(f"role:{email}", email, "admin_permission_denied",
                           target=path, detail=f"{role} {request.method}",
                           severity="warning")
            return JSONResponse(
                status_code=403,
                content={"detail": ADMIN_ROLE_REFUSAL})
        # Hand the verified admin identity to downstream handlers.
        request.state.admin_email = email
        request.state.admin_role = role
        return None

# ── Live performance metrics (in-process, per-worker) ────────────────────────
# Real request throughput / latency / error-rate since startup, powering the
# admin analytics "performance" card. Per-process: with WEB_CONCURRENCY>1 each
# worker keeps its own — aggregate externally (Prometheus) for a global view.
_METRICS = {
    "start": time.time(),
    "requests": 0,
    "errors": 0,
    "latency_sum_ms": 0.0,
    "recent": deque(maxlen=1000),   # request unix-times, for req/min
    "hourly": {},                   # "YYYY-MM-DDTHH:00" -> count (last ~48h)
}

class MetricsMiddleware(BaseHTTPMiddleware):
    async def dispatch(self, request, call_next):
        t0 = time.time()
        try:
            response = await call_next(request)
        except Exception:
            _note_server_error()    # an unhandled error is a 500 the counts below never see
            raise
        try:
            ms = (time.time() - t0) * 1000.0
            _METRICS["requests"] += 1
            _METRICS["latency_sum_ms"] += ms
            if response.status_code >= 400:
                _METRICS["errors"] += 1
            if response.status_code >= 500:
                _note_server_error()
            _METRICS["recent"].append(time.time())
            hr = datetime.now().strftime("%Y-%m-%dT%H:00")
            _METRICS["hourly"][hr] = _METRICS["hourly"].get(hr, 0) + 1
            if len(_METRICS["hourly"]) > 48:
                for k in sorted(_METRICS["hourly"])[:-48]:
                    _METRICS["hourly"].pop(k, None)
        except Exception:
            pass
        return response

def public_docs_enabled(env=os.environ) -> bool:
    """Whether this server publishes its interactive API docs (QA B-01).

    /docs, /redoc and /openapi.json answered 200 to anyone in production: 124
    routes and every schema, and nothing in the repo consumes them. Closed
    unless asked for, so a forgotten variable fails safe -- a production server
    that is misconfigured serves LESS, not more. dev_sqlite.py sets it, so
    local development keeps the docs it works with.
    """
    return env.get("GOYO_PUBLIC_DOCS", "").strip().lower() in ("1", "true", "yes", "on")


_PUBLIC_DOCS = public_docs_enabled()

app = FastAPI(
    title="GoYo App API",
    docs_url="/docs" if _PUBLIC_DOCS else None,
    redoc_url="/redoc" if _PUBLIC_DOCS else None,
    openapi_url="/openapi.json" if _PUBLIC_DOCS else None,
)

# Innermost middleware (added first): CORS must wrap it so browsers can
# read its 401/429 responses.
app.add_middleware(AccessGuardMiddleware)
# Runs just outside the admin/rate-limit guard: rejects any request that
# claims to act as an email it cannot prove with a session token.
app.add_middleware(OwnershipGuardMiddleware)

def _json_safe(value):
    """`value` with every NaN / Infinity replaced by its string, recursively."""
    if isinstance(value, float) and not math.isfinite(value):
        return str(value)
    if isinstance(value, dict):
        return {k: _json_safe(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [_json_safe(v) for v in value]
    return value

_ECHO_MAX_ITEMS = 20

def _trim_echo(value):
    """`value` with every list longer than _ECHO_MAX_ITEMS replaced by a
    count, recursively. A refused 20,001-point route echoed every point back
    (about 1 MB), and a missing field's input is the whole body, points and
    all; the field and the reason are what the caller needs."""
    if isinstance(value, (list, tuple)):
        if len(value) > _ECHO_MAX_ITEMS:
            return f"<list of {len(value)} items>"
        return [_trim_echo(v) for v in value]
    if isinstance(value, dict):
        return {k: _trim_echo(v) for k, v in value.items()}
    return value

@app.exception_handler(RequestValidationError)
async def _request_validation_error(request: Request, exc: RequestValidationError):
    # FastAPI's own handler, except that it echoes each refused `input` back
    # verbatim. When the input is NaN or Infinity the JSON encoder raises
    # (JSON has no literal for them), so refusing a non-finite coordinate
    # became a 500 instead of the 422 it should be.
    errors = [{**e, "input": _trim_echo(e["input"])} if "input" in e else e
              for e in exc.errors()]
    return JSONResponse(status_code=422,
                        content={"detail": _json_safe(jsonable_encoder(errors))})

@app.get("/")
def root():
    # Only somewhere that exists: with the docs off this used to redirect to a
    # 404. A name and a 200 is enough for an uptime check, and gives a browser
    # that lands here no route list.
    if _PUBLIC_DOCS:
        return RedirectResponse(url="/docs")
    return {"service": "GoYo App API"}

if _USE_R2:
    # Media lives in Cloudflare R2. The DB stores a stable /uploads/<key>
    # path; redirect it to the public bucket URL, which serves the bytes over
    # Cloudflare's CDN (egress is free on R2). Switching PUBLIC_BASE from the
    # r2.dev URL to a custom domain later needs no data change.
    @app.get("/uploads/{key:path}")
    def serve_upload(key: str):
        if key.startswith("evidence/"):
            # Sealed case files are read only through the file routes.
            raise HTTPException(status_code=404, detail="Not found")
        # Cache the REDIRECT too, not just the object it points at. Without
        # this every image cost a round trip to this server before the CDN was
        # ever reached, on every load, forever — the keys are UUIDs and the
        # object is immutable, so the hop can be remembered as long as the file.
        return RedirectResponse(
            url=f"{R2_PUBLIC_BASE}/{key}", status_code=302,
            headers={"Cache-Control": "public, max-age=31536000, immutable"})
else:
    if not os.path.exists("uploads"):
        os.makedirs("uploads")

    class CachedStaticFiles(StaticFiles):
        """Uploads use immutable UUID filenames — clients may cache forever."""
        def file_response(self, *args, **kwargs):
            resp = super().file_response(*args, **kwargs)
            resp.headers["Cache-Control"] = "public, max-age=31536000, immutable"
            return resp

    app.mount("/uploads", CachedStaticFiles(directory="uploads"), name="uploads")

# CORS. Native mobile apps don't send Origin, so only browsers matter, and the
# browser clients are the admin dashboard and the local dev servers (admin 5173,
# website 5174, flutter web preview 5175). The local origins are for development:
# a server on a managed database is production, and a page on somebody's own
# localhost has no business reading it (audit 2026-10-31, finding 25). Extend via
# GOYO_CORS_ORIGINS (comma-separated) when deploying -- the dashboard's origin
# belongs there -- and add http://localhost:5173 to it to run the dashboard
# against a production API on purpose.
def _cors_origins_for(database_url: str, extra: str) -> list:
    local = [] if not database_url.startswith("sqlite") else [
        o for base in ("http://localhost", "http://127.0.0.1")
        for o in (f"{base}:5173", f"{base}:5174", f"{base}:5175")]
    return local + [o.strip() for o in extra.split(",") if o.strip()]

_cors_origins = _cors_origins_for(SQLALCHEMY_DATABASE_URL,
                                  os.getenv("GOYO_CORS_ORIGINS", ""))
# The methods and headers the dashboard sends. Accept, Accept-Language,
# Content-Language and Content-Type are always allowed on top of these.
app.add_middleware(
    CORSMiddleware,
    allow_origins=_cors_origins,
    allow_credentials=True,
    allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE"],
    allow_headers=["Authorization", "Content-Type"],
)

# Data sanitization on every request (query, headers, cookies, JSON body)
# and output-hardening headers on every response.
app.add_middleware(SanitizationMiddleware)

# Compress list-heavy JSON responses (places, connect feeds) on the wire.
app.add_middleware(GZipMiddleware, minimum_size=1024)

# Turns away a body the API would never accept (urlencoded, or over the size cap)
# before anything below reads it. Just inside Metrics so a refusal still counts in
# the error rate, and outside Sanitization, which reads JSON bodies in full.
app.add_middleware(RequestBodyGuard)

# Outermost: measure true end-to-end latency of every request.
app.add_middleware(MetricsMiddleware)

# Dependency
# Fewer than the 40 threads routes run in.
_db_slots = asyncio.Semaphore(30)

async def _db_slot():
    """A finished route needs a thread to write its answer before it hands its
    connection back, so requests waiting for a connection must not use them all:
    past the limit they wait here, which takes no thread."""
    async with _db_slots:
        yield

def get_db(_slot=Depends(_db_slot)):
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()

# ── Alerts ───────────────────────────────────────────────────────────────────
# Audit 2026-10-31, finding 18: the audit trail was there, but only a person who opened
# the dashboard saw it, and nothing watched the service itself. With GOYO_ALERT_EMAIL
# set, a short email goes out for the few events worth being woken for: a critical audit
# row (a locked admin sign-in, a promotion to Admin, a failed purge, a chat key that will
# not open), a successful admin sign-in, a flood of refused admin calls, and a burst of
# server errors. Unset, nothing is sent. Each kind is capped, so the alert cannot become a
# way to mail-bomb the owner, and delivery runs on its own thread, so a slow or broken
# mail provider never holds up or breaks the request that raised it. The mail names the
# event and where it came from, never the traveller it concerned: that stays in the log.
ALERT_EMAIL = os.getenv("GOYO_ALERT_EMAIL", "").strip()
_ALERT_CAPS = {"critical": (6, 3600), "admin_login": (10, 3600),
               "flood": (1, 1800), "errors": (1, 1800)}    # kind -> (mails, per seconds)
_ALERT_SENT: dict = {}                                       # kind -> send times in its window
_ALERT_LOCK = threading.Lock()
ERROR_ALERT_COUNT = 20          # server errors inside the window that make a burst
ERROR_ALERT_WINDOW_S = 300
_ERRORS_SEEN: deque = deque(maxlen=200)

def _run_in_background(fn, *args) -> None:
    threading.Thread(target=fn, args=args, daemon=True).start()

def _deliver_alert(subject: str, lines: list) -> None:
    try:
        from html import escape
        send_email(ALERT_EMAIL, subject,
                   "".join(f"<p>{escape(line)}</p>" for line in lines))
    except Exception:
        pass            # an alert that cannot be sent is not worth a second failure

def _alert(kind: str, subject: str, lines: list) -> None:
    """Email ALERT_EMAIL, when there is one, within this kind's cap. Never raises and
    never waits for the mail provider."""
    if not ALERT_EMAIL:
        return
    try:
        cap, window = _ALERT_CAPS[kind]
        now = time.time()
        with _ALERT_LOCK:
            sent = [t for t in _ALERT_SENT.get(kind, ()) if now - t < window]
            if len(sent) >= cap:
                _ALERT_SENT[kind] = sent
                return
            sent.append(now)
            _ALERT_SENT[kind] = sent
        _run_in_background(_deliver_alert, subject, lines)
    except Exception:
        pass

def _alert_flood(action: str, why: str) -> None:
    _alert("flood", f"GoYo alert: {action} flood",
           [f"Event: {action}", f"{why}.",
            "Only some are written to the audit log, one row per source a minute; "
            "the rows say how many were held back."])

def _note_server_error() -> None:
    """Count one 5xx. A burst of them is the service itself failing."""
    now = time.time()
    _ERRORS_SEEN.append(now)
    recent = sum(1 for t in _ERRORS_SEEN if now - t < ERROR_ALERT_WINDOW_S)
    if recent >= ERROR_ALERT_COUNT:
        _alert("errors", "GoYo alert: the API is returning errors",
               [f"{recent} server errors (HTTP 5xx) in the last "
                f"{ERROR_ALERT_WINDOW_S // 60} minutes.",
                "Look at the backend logs: docker compose logs --tail 200 backend"])

def _audit(actor: str, action: str, target: Optional[str] = None,
           detail: Optional[str] = None, ip: Optional[str] = None,
           severity: str = "info"):
    """Fire-and-forget audit record on its own session so it never affects
    the caller's transaction and never raises into the request path."""
    try:
        db = SessionLocal()
        try:
            db.add(AuditLog(created_at=datetime.now().isoformat(),
                            actor=(actor or "system"), action=action,
                            target=target, detail=detail, ip_address=ip,
                            severity=severity))
            db.commit()
        finally:
            # close() in a finally, not after commit(). This function
            # deliberately swallows every failure so an audit write can never
            # break a request -- which meant every failed write also skipped
            # the close and leaked its pooled connection for good. Fifteen of
            # them exhausted the pool ("QueuePool limit of size 5 overflow 10
            # reached") and the API stopped serving; it surfaced first as an
            # unrelated CI test timing out on a connection.
            db.close()
    except Exception:
        pass
    # After the write and outside its try: a database that cannot take the row is
    # exactly when the owner most needs to hear about it.
    if severity == "critical" or action == "admin_login":
        critical = severity == "critical"
        _alert("critical" if critical else "admin_login",
               f"GoYo alert: {action}" if critical else "GoYo: admin sign-in",
               [f"Event: {action} ({severity})", f"Who: {actor or 'system'}",
                f"From: {ip or 'unknown'}",
                f"When: {datetime.now().isoformat(timespec='seconds')} (server time)"]
               + ([f"Detail: {detail}"] if detail else [])
               + ["The audit log in the admin dashboard has the rest."])

# Audit rows anybody on the internet can cause (audit 2026-10-31, finding 9). An
# `admin_auth_denied` row was written for EVERY refused /api/admin request and that
# path had no limit, so a request loop grew the table without bound, buried the real
# security events, and cost a synchronous database round trip on the event loop per
# request. `admin_code_throttled` did the same for a locked address. One row per
# source per minute is plenty to see an attack; what was held back is counted and
# said on the next row, so a flood still reads as a flood. In memory and per worker,
# like the other limiters; production runs one worker.
_AUDIT_WINDOW_S = 60.0
_AUDIT_GLOBAL_MAX = 20      # rows of ONE action per window across every source
_FLOOD_ALERT_HELD = 50      # one source held back this often in a window: a flood, alert
_AUDIT_SEEN: dict = {}      # (action, source) -> [window start, held back]
_AUDIT_TOTAL: dict = {}     # action -> [window start, written, held back, carried]

def _audit_limited(source: str, actor: str, action: str,
                   target: Optional[str] = None, detail: Optional[str] = None,
                   ip: Optional[str] = None, severity: str = "info") -> bool:
    """`_audit`, for events an outsider can cause: one row per `source` a minute,
    and at most _AUDIT_GLOBAL_MAX of one action a minute across all sources, so a
    caller who changes address does not get round it. `source` is what the event
    is about -- an address, or the account it was aimed at. True when a row was
    written."""
    now = time.time()
    total = _AUDIT_TOTAL.get(action)
    if total is None or now - total[0] >= _AUDIT_WINDOW_S:
        # A new window; whatever is still unreported is said on its first row, even
        # when that row is more than one window away.
        total = _AUDIT_TOTAL[action] = [now, 0, 0, total[2] + total[3] if total else 0]
    seen = _AUDIT_SEEN.get((action, source))
    if seen is not None and now - seen[0] < _AUDIT_WINDOW_S:
        seen[1] += 1
        if seen[1] == _FLOOD_ALERT_HELD:
            _alert_flood(action, f"One source made {_FLOOD_ALERT_HELD}+ of them inside a minute")
        return False
    if total[1] >= _AUDIT_GLOBAL_MAX:
        total[2] += 1
        if total[2] == 1:
            _alert_flood(action, f"More than {_AUDIT_GLOBAL_MAX} sources inside a minute")
        return False
    notes = []
    if seen is not None and seen[1]:
        notes.append(f"+{seen[1]} more from this source since its last row")
    if total[3]:
        notes.append(f"+{total[3]} more held back by the per-minute cap")
    total[3] = 0
    if notes:
        detail = f"{detail} ({'; '.join(notes)})" if detail else f"({'; '.join(notes)})"
    # Counted before the write, or callers arriving during it would each write one.
    total[1] += 1
    if len(_AUDIT_SEEN) > 10000:    # cap memory: keep what is still inside its minute
        for key in [k for k, v in _AUDIT_SEEN.items() if now - v[0] >= _AUDIT_WINDOW_S]:
            del _AUDIT_SEEN[key]
        if len(_AUDIT_SEEN) > 10000:
            _AUDIT_SEEN.clear()
    _AUDIT_SEEN[(action, source)] = [now, 0]
    _audit(actor, action, target=target, detail=detail, ip=ip, severity=severity)
    return True

def _ip_bucket(ip: Optional[str]) -> str:
    """The address a limiter counts a caller as: an IPv4 address as it is, an IPv6
    one as its /64. One connection is handed a whole /64, so counting single IPv6
    addresses would let a caller start every limit afresh by changing the last half
    of theirs."""
    try:
        addr = ipaddress.ip_address(ip or "")
    except ValueError:
        return ip or "?"
    if addr.version == 6:
        if addr.ipv4_mapped:
            return str(addr.ipv4_mapped)
        return str(ipaddress.ip_network(f"{addr}/64", strict=False))
    return str(addr)

def admin_actor(request: Request) -> str:
    """The verified admin email stamped on request.state by AccessGuard."""
    return getattr(request.state, "admin_email", "admin")

ADMIN_ROLE_REFUSAL = "Your admin role can't do this"

def admin_role_of(request: Request) -> str:
    """The acting admin's effective role (admin_roles), stamped by AccessGuard."""
    return getattr(request.state, "admin_role", None) or admin_roles.READ_ONLY

def require_perm(perm: str):
    """A dependency that refuses (403) an admin whose role lacks `perm`, and
    otherwise hands back their address like admin_actor.

    AccessGuard decides which AREAS of the panel a role may enter; this is
    the finer rule inside one, e.g. a Support Agent may open a case but not
    remove its photo. test_admin_role_routes walks every admin route and
    fails on a write a non-super role can reach without one of these, which
    is what `_goyo_perm` is for."""
    if perm not in admin_roles.PERMISSIONS:
        raise ValueError(f"unknown permission {perm}")

    def _check(request: Request) -> str:
        if not admin_roles.has(admin_role_of(request), perm):
            raise HTTPException(status_code=403, detail=ADMIN_ROLE_REFUSAL)
        return admin_actor(request)
    _check._goyo_perm = perm
    return _check

def bearer_email(request: Request) -> Optional[str]:
    """The email proven by an `Authorization: Bearer <session token>` header,
    or None when absent/invalid. Endpoints that return someone's private data
    must check this rather than trusting an email in the path."""
    authz = request.headers.get("authorization", "")
    if not authz.lower().startswith("bearer "):
        return None
    return decode_session_token(authz[7:].strip())

def bearer_account(request: Request) -> Optional[Tuple[str, Optional[int]]]:
    """(email, account id) proven by the bearer token, or None. See
    decode_session_account: the id is the token's account, so owner-scoped
    reads follow the account that signed in, not whoever holds the address."""
    authz = request.headers.get("authorization", "")
    if not authz.lower().startswith("bearer "):
        return None
    return decode_session_account(authz[7:].strip())

# (path, reason) -> when it was last logged, epoch seconds.
_REJECTION_LOGGED: dict = {}

def _log_session_refusal(request: Request) -> None:
    """Say in the server log why a request naming an account was refused.

    The 401 itself says "Please sign in again to continue" whatever went wrong,
    on purpose -- it must not confirm whose token it was. But that left the
    30-day expiry invisible server-side for days in October 2026: three testers
    locked out of every account screen, and the only trace was client
    telemetry. This names the reason -- expired (and how long ago), revoked,
    another account's token, a signup ticket, garbage, or none -- once per
    path and reason a minute. The path is templated and neither the address
    nor the token is ever written. WARNING because the `goyo` logger has no
    handler: Python's last-resort one prints WARNING and up, so an info line
    would never reach `docker compose logs`.
    """
    authz = request.headers.get("authorization", "")
    reason = "no token"
    if authz.lower().startswith("bearer "):
        try:
            claims = jwt.decode(authz[7:].strip(), JWT_SECRET_KEY,
                                algorithms=[JWT_ALGORITHM],
                                options={"verify_exp": False})
            exp = claims.get("exp")
            if claims.get("typ") == "signup":
                reason = "signup ticket"
            elif exp is not None and exp < time.time():
                reason = f"expired {int((time.time() - exp) // 86400)}d ago"
            elif _session_too_old(claims):
                reason = "session too old"
            else:
                # Only now the version, which may cost a query: a stuck client
                # repeats an expired token every poll.
                current = _current_token_version(claims.get("sub") or "")
                if current.state == TokenVersionLookup.MISSING:
                    reason = "no account"
                elif current.state == TokenVersionLookup.UNAVAILABLE:
                    reason = "unverifiable"
                elif (current.state == TokenVersionLookup.OK
                        and int(claims.get("tv", 0) or 0) != current.version):
                    reason = "revoked"
                else:
                    reason = "other account"
        except jwt.PyJWTError:
            reason = "invalid"
    path = "/".join(
        "{email}" if ("@" in seg or "%40" in seg.lower())
        else "{id}" if seg.isdigit() else seg
        for seg in _route_path(request).split("/"))
    now = time.time()
    if now - _REJECTION_LOGGED.get((path, reason), 0) < 60:
        return
    if len(_REJECTION_LOGGED) > 1000:     # cap memory under abuse
        _REJECTION_LOGGED.clear()
    _REJECTION_LOGGED[(path, reason)] = now
    log.warning("[auth] 401 %s: %s", path, reason)

def require_self(request: Request, email: str) -> str:
    """Verify the caller holds a session token for `email`, or 401.

    Path emails are not proof of anything — anyone can type someone else's
    address — so any endpoint exposing private fields (coordinates, phone
    number, values the user chose to hide) has to demand the token."""
    claimed = (email or "").strip().lower()
    found = bearer_account(request)
    caller = ((found[0] if found else "") or "").strip().lower()
    # The same address in another case may be another account: see
    # _addresses_name_account.
    if not caller or caller != claimed or not _addresses_name_caller(found, [email]):
        # Deliberately the same message whether the token is missing, invalid
        # or belongs to someone else — it should not confirm whose it is.
        _log_session_refusal(request)
        raise HTTPException(
            status_code=401,
            detail="Please sign in again to continue")
    # Callers key address-keyed rows by this lower-cased value.
    if not _key_is_callers(found, claimed):
        raise _shared_address_refusal()
    return claimed

# ── Owner-scoped access (ACCOUNT_EMAIL_COLUMNS, OWNED) ──────────────────────
# Rows in the OWNED tables belong to users.id. These are the only ways in, and
# none of them lets a missing id through: in SQLAlchemy `user_id == None`
# compiles to IS NULL, which would match every unowned and quarantined row.

def _account_id(db: Session, email: Optional[str]) -> Optional[int]:
    """users.id of the account holding `email` now, or None. Safe to use for
    the signed-in caller: decode_session_account has already tied the token to
    this account, and ADDRESS_REUSE_FENCE_S keeps a released address from being
    re-taken within the token cache's lifetime."""
    given = (email or "").strip()
    addr = given.lower()
    if not addr:
        return None
    # The address exactly as given first: with "Joe@x" and "joe@x" both
    # registered, each must resolve to itself, never to the other.
    row = db.query(User.id).filter(User.email == given).first()
    if row is None and addr != given:
        row = db.query(User.id).filter(User.email == addr).first()
    if row is None:
        # An older users row may not be lower-case. Never guess between two.
        rows = (db.query(User.id).filter(func.lower(User.email) == addr)
                .limit(2).all())
        row = rows[0] if len(rows) == 1 else None
    return row[0] if row else None

def _no_account() -> HTTPException:
    return HTTPException(status_code=401,
                         detail="Please sign in again to continue")

def _require_account_id(db: Session, email: Optional[str]) -> int:
    """The account behind an authenticated request, or 401. A write the server
    cannot attribute to an account is refused, never stored unowned."""
    uid = _account_id(db, email)
    if uid is None:
        raise _no_account()
    return uid

def _owned(uid: Optional[int]) -> dict:
    """The owner columns for a new row in an OWNED table."""
    if uid is None:
        raise _no_account()
    return {"user_id": uid, "owner_state": account_ownership.OWNED}

def _not_quarantined(model):
    """For readers that count addresses: a quarantined row carries a marker
    (account_ownership.quarantined_copy), not a person."""
    return or_(model.owner_state == None,                     # noqa: E711
               model.owner_state != account_ownership.QUARANTINED)

def _from_account(row) -> bool:
    return bool(row.user_email) and row.owner_state != account_ownership.QUARANTINED

def require_owner(request: Request, row_user_id: Optional[int]) -> int:
    """401 unless the caller's own account owns the row. The caller's account
    is the one its token is bound to (bearer_account). Either side missing is a
    refusal: a row with no owner belongs to nobody who can ask for it."""
    found = bearer_account(request)
    uid = found[1] if found else None
    if uid is None or row_user_id is None or uid != row_user_id:
        _log_session_refusal(request)
        raise _no_account()
    return uid

# ── The request's spelling never picks the account (report 2026-11-25) ─────
# Two legacy accounts can hold addresses that differ only by case ("Joe@x" and
# "joe@x"; case_collision_check.py lists them). The guards compared
# lower-cased addresses, so A's token passed with B's spelling in the URL, and
# the handler then resolved the account from that spelling -- exact first, by
# design -- and served B's itineraries to A. Handlers that lower-cased the
# caller's own spelling picked B even when the URL was right. So an owner-
# scoped route now takes its account from the token (_caller_account), and an
# address the request still carries must name that same account.

def _addresses_name_account(db: Session, addresses, sub: str,
                            uid: Optional[int]) -> bool:
    """Whether every address a request sent names the account its token is
    bound to (`sub`, `uid` from bearer_account). The token's own spelling
    needs no query; any other spelling must resolve, through _account_id, to
    `uid` -- so a legacy mixed-case account the app addresses in lower case
    still works, and its lower-case twin's spelling never does."""
    for given in addresses:
        given = (given or "").strip()
        if given == sub:
            continue
        if uid is None or _account_id(db, given) != uid:
            return False
    return True

def _addresses_name_caller(found, addresses) -> bool:
    """_addresses_name_account for code with no session of its own (the
    middleware, require_self). Raises SessionCheckUnavailable when the
    database cannot answer: refusing would sign the phone out over a blip."""
    sub, uid = found
    if all((a or "").strip() == sub for a in addresses):
        return True
    db = SessionLocal()
    try:
        return _addresses_name_account(db, addresses, sub, uid)
    except SQLAlchemyError as exc:
        raise SessionCheckUnavailable() from exc
    finally:
        db.close()

# The address-keyed (MOVED) tables -- Connect, support, push, Nearby -- store
# the LOWER-CASED address, and so does the live socket's channel. For a pair
# "Case@x" / "case@x" that key is, letter for letter, the lower-case account's
# own address: rows the other account wrote under it cannot be told apart, and
# reading or writing there would be reading or writing the twin's. So such a
# key is usable only by the account it resolves to (the twin holding it, or a
# lone mixed-case account), and the other account is refused until the pair
# is remediated (.claude/workflow/owner-id-reads/design.md). A 403, not a 401:
# the app ends a session on a 401, and this account's id-owned data is fine.

def _shared_address_refusal() -> HTTPException:
    return HTTPException(
        status_code=403,
        detail="This sign-in shares its email address with another GoYo "
               "account. Please contact GoYo support from Help.")

def _key_is_callers(found, address: str) -> bool:
    """Whether the lower-cased `address`, as a MOVED-table key, is the
    caller's own (see above)."""
    return _addresses_name_caller(found, [(address or "").strip().lower()])

def _bearer_key(request: Request, strict: bool = True) -> str:
    """The caller's lower-cased address as a MOVED-table key, or "" when the
    request carries no session. When that key is a case twin's: 403, or ""
    (treated as signed out) with strict=False."""
    found = bearer_account(request)
    if not found:
        return ""
    if not _key_is_callers(found, found[0]):
        if strict:
            raise _shared_address_refusal()
        return ""
    return (found[0] or "").strip().lower()

def _caller_account(request: Request, db: Session,
                    email: Optional[str] = None) -> "User":
    """The users row the bearer token is bound to, or 401. Every owner-scoped
    read and write goes by this row's id, never by an address it was sent;
    `email`, when the route still carries one, must name this same account
    (the 401 is the guard's own: it does not say whose the address is)."""
    found = bearer_account(request)
    uid = found[1] if found else None
    user = db.get(User, uid) if uid is not None else None
    if user is None or (email is not None and not _addresses_name_account(
            db, [email], found[0], uid)):
        _log_session_refusal(request)
        raise _no_account()
    return user

# Pydantic Schemas
class UserSchema(BaseModel):
    id: int
    user_name: str
    email: str
    role: str
    status: str
    joined: str
    profile_image_url: Optional[str] = None
    first_name: Optional[str] = None
    last_name: Optional[str] = None
    address: Optional[str] = None
    phone_no: Optional[str] = None
    dob: Optional[str] = None
    gender: Optional[str] = None
    # Session token — only populated by /api/auth/login (the admin
    # dashboard sends it back as its Bearer credential).
    token: Optional[str] = None
    class Config:
        from_attributes = True

class AdminUserRow(BaseModel):
    """What the admin Users page shows -- and nothing else.

    `UserSchema` carries the whole profile: home address, phone number, date
    of birth, gender. The admin list answered with `List[UserSchema]`, so
    every page load sent all of it, for every traveller on the platform, to a
    table that renders name, email, role, status and joined date -- and the
    three sibling routes returning the same record (create, status, role) did
    the same, to callers that discard the body entirely. Nothing read those
    fields. They were simply in the browser, in devtools, and in any HAR an
    admin ever saved (audit 2026-11-07, A2).

    `id` is here because the row's own buttons act on it. The app's
    GET /api/app/user/{email} keeps `UserSchema`: that is a person reading
    their own record, which is the screen those fields exist for.
    """
    id: int
    user_name: str
    email: str
    role: str
    status: str
    # Nullable in the table (`joined = Column(String)`), and pydantic rejects
    # a None against `str` -- so a single row without a joined date fails
    # validation for the WHOLE response and the Users page 500s instead of
    # listing anybody. Optional here; the cell simply renders empty.
    joined: Optional[str] = None
    # An Admin's panel role (admin_roles); None for everyone else, and None
    # on an Admin means Super Admin (one from before roles existed).
    admin_role: Optional[str] = None

    @field_validator("user_name", "email", "role", "status", mode="before")
    @classmethod
    def _blank_rather_than_none(cls, v):
        """Every one of these is a nullable column too.

        A row missing one is broken, but it must not take the whole page down
        with it: pydantic rejects None against `str`, and ONE bad row fails
        validation for the entire response, so the list 500s instead of
        showing the other accounts. A blank cell beside a real id is the
        recoverable answer -- the admin can see the row and fix it.
        """
        return "" if v is None else v

    class Config:
        from_attributes = True

class LoginSchema(BaseModel):
    email: str
    password: str

class GoogleAuthRequest(BaseModel):
    id_token: str
    referral_code: Optional[str] = None

class AppleAuthRequest(BaseModel):
    identity_token: str
    given_name: Optional[str] = None
    family_name: Optional[str] = None
    referral_code: Optional[str] = None

class AuthResponse(BaseModel):
    """Result of a Google / Apple sign-in.

    Two shapes, told apart by `status`:
      • "ok"               — the account exists: `session_token` + `user` are set.
      • "signup_required"  — first time we've seen this verified email: the app
                             runs the sign-up flow with `signup_ticket`, and no
                             account exists until it finishes.
    """
    status: str
    session_token: str = ""
    user: Optional[UserSchema] = None
    # signup_required only:
    signup_ticket: Optional[str] = None
    email: Optional[str] = None
    suggested_first_name: Optional[str] = None
    suggested_last_name: Optional[str] = None

# JWT Token Configuration and Helpers.
# The signing secret protects every session token (including admin auth) —
# it MUST be a strong random value from the environment in production. The
# baked-in default is for local dev only; a public deploy that keeps it
# lets anyone forge admin sessions.
# (_JWT_DEV_DEFAULT is defined near the top of the file: production_config_problems
# needs it before the database is touched.)
JWT_SECRET_KEY = os.getenv("GOYO_JWT_SECRET", _JWT_DEV_DEFAULT)
if JWT_SECRET_KEY == _JWT_DEV_DEFAULT:
    print("WARNING: using the default JWT secret — set GOYO_JWT_SECRET "
          "before exposing this server publicly.")
JWT_ALGORITHM = "HS256"

# ── Token revocation ────────────────────────────────────────────────────────
# A session token used to carry only `sub` and `exp`, and decoding never
# touched the database -- so nothing could ever take one back. Logging out only
# cleared the phone's copy (there was no logout route at all), deleting the
# account left the token working for the rest of its 30 days, a password change
# did not lock out whoever had stolen it, and a Suspended user kept full
# /api/app and /api/connect access because only login_user checked `status`.
#
# Each token now carries the account's token_version, and decoding compares it.
# Bumping the column invalidates every token that account has ever issued.
#
# The comparison is cached for _TV_TTL_S so this costs at most one small query
# per account per window rather than one per request. That is the whole safety
# trade: a revocation can take up to that long to be seen by a worker that has
# a warm entry. Seconds, against the thirty days it used to be.
_TV_TTL_S = 30.0
# email -> (version, cached_at, user_id, email_since). The account rides along
# so a token is checked against the account holding the address now, not just
# against a version number a brand-new account also starts at. An entry can be
# up to _TV_TTL_S stale; ADDRESS_REUSE_FENCE_S keeps a released address from
# being taken again for longer than that, so no entry spans a change of holder.
_TOKEN_VERSIONS: dict = {}

def _read_token_version(email: str):
    """(token_version, user_id, email_since) of the account holding `email`
    from the database, or None when no row holds it. Raises whatever the
    database raises."""
    db = SessionLocal()
    try:
        row = db.query(User.token_version, User.id, User.email_since).filter(
            User.email == email).first()
        return (int(row[0] or 0), row[1], row[2]) if row else None
    finally:
        db.close()

class TokenVersionLookup:
    """What _current_token_version found, as one of three explicit answers.

    OK: `version` is the account's token_version, from the database or a cache
    entry younger than _TV_TTL_S; `user_id` and `email_since` are the account
    holding the address (see _token_fits_account). MISSING: no users row holds
    the email. UNAVAILABLE: the read failed and nothing fresh vouches for the
    account.
    """
    OK, MISSING, UNAVAILABLE = "ok", "missing", "unavailable"
    __slots__ = ("state", "version", "user_id", "email_since")

    def __init__(self, state: str, version: int = 0, user_id=None,
                 email_since=None):
        self.state = state
        self.version = version
        self.user_id = user_id
        self.email_since = email_since

class SessionCheckUnavailable(HTTPException):
    """A session could not be checked: 503 with Retry-After, never 401.

    Raised by decode_session_token when the lookup is UNAVAILABLE. It used to
    answer -1 there and the decode skipped the version comparison, so during a
    database blip a revoked token (a signed-out phone, a suspended account, a
    password changed against a thief) was let in everywhere. Refusing with a
    401 instead would sign every phone out over a blip -- the app ends a
    session on a 401 alone -- so it is a 503 the app retries. Routes get it
    from FastAPI's handler; the BaseHTTPMiddleware guards, which that handler
    does not cover, answer it with session_unavailable_response(); the Connect
    socket closes with 1013.
    """
    def __init__(self):
        super().__init__(
            status_code=503,
            detail="GoYo couldn't check your session just now. Please try again in a moment.",
            headers={"Retry-After": "5"})

def session_unavailable_response() -> JSONResponse:
    exc = SessionCheckUnavailable()
    return JSONResponse(status_code=exc.status_code,
                        content={"detail": exc.detail}, headers=exc.headers)

def _current_token_version(email: str, fresh: bool = False) -> TokenVersionLookup:
    """`fresh` skips the cache: decode_session_account asks once more when the
    cached account disagrees with the one a token names."""
    now = time.time()
    hit = _TOKEN_VERSIONS.get(email)
    if hit and not fresh and now - hit[1] < _TV_TTL_S:
        return TokenVersionLookup(TokenVersionLookup.OK, hit[0],
                                  hit[2] if len(hit) > 2 else None,
                                  hit[3] if len(hit) > 3 else None)
    try:
        found = _read_token_version(email)
    except Exception:
        # Unknown, which is neither "valid" nor "revoked". A stale entry does
        # not vouch: it is the revocation it may have missed that matters.
        return TokenVersionLookup(TokenVersionLookup.UNAVAILABLE)
    if found is None:
        # Not cached: it needs a validly signed token, so it is rare, and a
        # remembered miss would refuse a re-created account for _TV_TTL_S.
        return TokenVersionLookup(TokenVersionLookup.MISSING)
    version, user_id, email_since = found
    if len(_TOKEN_VERSIONS) > 10000:      # cap memory under abuse
        _TOKEN_VERSIONS.clear()
    _TOKEN_VERSIONS[email] = (version, now, user_id, email_since)
    return TokenVersionLookup(TokenVersionLookup.OK, version, user_id, email_since)

def _bump_token_version(db: Session, user: "User") -> None:
    """Invalidate every session token this account holds. Caller commits."""
    # Incremented in SQL, not read-add-write in Python: two bumps landing
    # together used to write the same number, and once logout could re-issue a
    # token at the new version, a password change racing it wrote back exactly
    # that version -- the re-issued token survived the change. Flushed at once
    # so the users row is locked before push_devices below, the order logout's
    # FOR UPDATE takes them in; the other order deadlocks the two.
    user.token_version = func.coalesce(User.token_version, 0) + 1
    db.flush()
    _TOKEN_VERSIONS.pop(user.email, None)
    # And every phone it registered for push: a dead session must not keep a
    # lock screen. This is the one place that sees each server-side revocation
    # -- a password change, a suspension, a deletion, a logout call. The app
    # calls logout when someone signs out, after unregistering its own token,
    # so this is what covers everything it cannot: the account's other phones,
    # and an unregister that never landed. The phone that changed a password
    # stays signed in and registers again on its next launch. Lower-cased
    # because push_devices is, and an older users row may not be.
    db.query(PushDevice).filter(
        PushDevice.user_email == (user.email or "").strip().lower()
    ).delete(synchronize_session=False)

# ── Absolute session limits ─────────────────────────────────────────────────
# A session used to last as long as it was used: refresh swapped any live token
# for 30 fresh days, so a token lifted once stayed good indefinitely, and the
# dashboard's code-signed session was the same 30 days sitting in localStorage.
# Every token now carries `auth_time`, when the sign-in that began the session
# happened. A re-issue carries it forward and never resets it; only a fresh
# sign-in stamps it. A session ends SESSION_MAX_DAYS after that however often
# it was renewed, and an admin's code-signed one ends ADMIN_SESSION_HOURS after
# it and cannot be renewed at all. A token minted before the claim existed has
# none: it keeps working, and its first renewal starts the clock, so shipping
# this signed nobody out.
def _env_positive_int(name: str, default: int) -> int:
    try:
        value = int(os.getenv(name, "") or default)
    except ValueError:
        return default
    return value if value > 0 else default

SESSION_MAX_DAYS = _env_positive_int("GOYO_SESSION_MAX_DAYS", 180)
ADMIN_SESSION_HOURS = _env_positive_int("GOYO_ADMIN_SESSION_HOURS", 12)

def _session_limit_s(amr: Optional[str]) -> int:
    return (ADMIN_SESSION_HOURS * 3600 if amr == "otp"
            else SESSION_MAX_DAYS * 86400)

def _session_too_old(claims: dict) -> bool:
    """Whether the sign-in that began this session is past its absolute limit."""
    began = claims.get("auth_time")
    if began is None:
        return False                    # minted before the claim existed
    try:
        return time.time() - int(began) > _session_limit_s(claims.get("amr"))
    except (TypeError, ValueError):
        return True                     # not a time: a claim we never wrote

def create_session_token(email: str, token_version: int = 0,
                         expires=None, amr: Optional[str] = None,
                         auth_time=None, uid: Optional[int] = None,
                         es: Optional[int] = None) -> str:
    # `expires` is a JWT `exp` (epoch seconds) carried over from a token being
    # re-issued, so a re-issue never lengthens the credential it replaces.
    #
    # `amr` records HOW the session was signed in, as RFC 8176 names it: "otp" is
    # the emailed code. Only that kind opens /api/admin (AccessGuardMiddleware), so
    # a Google/Apple session on an Admin-role account is an app session and nothing
    # more. Every re-issue of a session passes its `amr` on and none ever grants one:
    # a minting path that forgets it costs an admin a fresh sign-in, never access.
    #
    # `auth_time` is carried the same way (see "Absolute session limits"): a re-issue
    # passes the presented token's on, so it can never push the session past its
    # limit, and a path that forgets costs nothing worse than restarting the clock
    # for that one session. Whatever `expires` says, the token never outlives it.
    #
    # `uid` and `es` bind the token to the ACCOUNT that earned it: users.id and
    # users.email_since (absent while NULL). The address alone is not enough,
    # because an address can change hands and a new account starts at
    # token_version 0 like everyone else. Optional here only so tests can mint
    # legacy tokens; test_account_ownership fails on any call in this file that
    # leaves either out.
    now = int(time.time())
    began = int(auth_time) if auth_time else now
    exp = int(expires) if expires is not None else now + 30 * 86400
    payload = {
        "sub": email,
        "tv": int(token_version or 0),
        "exp": min(exp, began + _session_limit_s(amr)),
        "auth_time": began,
    }
    if amr:
        payload["amr"] = amr
    if uid is not None:
        payload["uid"] = int(uid)
    if es is not None:
        payload["es"] = int(es)
    return jwt.encode(payload, JWT_SECRET_KEY, algorithm=JWT_ALGORITHM)

def _token_fits_account(claims: dict, user_id, email_since) -> bool:
    """Was this token earned by the account that holds its address now?

    A token naming its account (`uid`) must name this one, at this generation
    (`es`: when it took the address). A legacy token names only the address, so
    it is honoured only while that account's address has never changed hands
    under this build (email_since NULL): every account created or renamed since
    has email_since set and only ever receives tokens with `uid`, so a legacy
    token presented against one can only have been a previous holder's."""
    if "uid" in claims:
        return (user_id is not None and claims.get("uid") == user_id
                and claims.get("es") == email_since)
    return email_since is None

def decode_session_token(token: str) -> Optional[str]:
    """Return the email a session token belongs to, or None if it's invalid.

    Raises SessionCheckUnavailable (503) when its revocation cannot be checked:
    a token is never let through unchecked, and never refused for a blip."""
    found = decode_session_account(token)
    return found[0] if found else None

def decode_session_account(token: str) -> Optional[Tuple[str, Optional[int]]]:
    """(email, account id) of a valid session token, or None. The id is the
    account the token is bound to -- the one owner-scoped reads go by -- never a
    fresh lookup of the address. Raises SessionCheckUnavailable (503) when the
    session cannot be checked, as decode_session_token does."""
    try:
        payload = jwt.decode(token, JWT_SECRET_KEY, algorithms=[JWT_ALGORITHM])
        if payload.get("typ") == "signup":
            return None          # a half-finished signup is not a session
        email = payload.get("sub")
        if not email:
            return None
        if _session_too_old(payload):
            return None
        # Tokens minted before this claim existed carry no "tv" and read as 0,
        # which matches the NULL the migration leaves on existing rows -- so
        # shipping revocation did not invalidate anybody's live session.
        current = _current_token_version(email)
        if current.state == TokenVersionLookup.UNAVAILABLE:
            raise SessionCheckUnavailable()
        if (current.state == TokenVersionLookup.OK and "uid" in payload
                and not _token_fits_account(payload, current.user_id,
                                            current.email_since)):
            # The cache may predate the account the token names: a new account
            # at an address this worker last saw unheld. Ask once before saying
            # no, or a fresh sign-up would be signed straight out again.
            current = _current_token_version(email, fresh=True)
            if current.state == TokenVersionLookup.UNAVAILABLE:
                raise SessionCheckUnavailable()
        if (current.state == TokenVersionLookup.MISSING
                or int(payload.get("tv", 0) or 0) != current.version):
            return None
        if not _token_fits_account(payload, current.user_id, current.email_since):
            return None
        return email, current.user_id
    except jwt.PyJWTError:
        return None

def _token_claims(token: str) -> dict:
    """The claims of a session token a route is about to re-issue, or {}. Reads
    only: callers have already had decode_session_token check the signature,
    expiry, revocation and age."""
    try:
        return jwt.decode(token, JWT_SECRET_KEY, algorithms=[JWT_ALGORITHM])
    except jwt.PyJWTError:
        return {}

def _token_amr(token: str) -> Optional[str]:
    """How a session token says it was signed in ("otp" = the emailed code), or
    None. Reads the claim only: callers have already had decode_session_token
    check the signature, expiry and revocation."""
    return _token_claims(token).get("amr")

# ── Sign-up tickets ─────────────────────────────────────────────────────────
# When Google/Apple verifies an email we've never seen, we do NOT create the
# account yet — the traveller still has to fill in their details and confirm
# the address. Instead the server hands back a short-lived signed "signup
# ticket" carrying the provider-verified email. The app echoes it back on every
# step of the sign-up flow, so the client can never claim an email it didn't
# actually authenticate with.
SIGNUP_TICKET_TTL_MIN = 30

def create_signup_ticket(email: str, provider: str,
                         name: Optional[str] = None,
                         picture: Optional[str] = None) -> str:
    payload = {
        "sub": email,
        "typ": "signup",
        # When the provider proved control of the address. Completion will not
        # sign this ticket into an account that took the address afterwards.
        "iat": int(time.time()),
        "provider": provider,
        "name": name or "",
        "picture": picture or "",
        "exp": datetime.utcnow() + timedelta(minutes=SIGNUP_TICKET_TTL_MIN),
    }
    return jwt.encode(payload, JWT_SECRET_KEY, algorithm=JWT_ALGORITHM)

def decode_signup_ticket(token: str) -> dict:
    """Return the claims of a valid signup ticket, or raise 401."""
    expired = HTTPException(
        status_code=401,
        detail="Your sign-up session expired — please start again")
    try:
        claims = jwt.decode(token or "", JWT_SECRET_KEY,
                            algorithms=[JWT_ALGORITHM])
    except jwt.PyJWTError:
        raise expired
    if claims.get("typ") != "signup" or not claims.get("sub"):
        raise expired
    return claims

# ── Transactional email (Resend) + email-code admin login ───────────────────
# Codes are emailed via Resend when GOYO_RESEND_API_KEY is set. Without a key,
# the code is logged to the server console (dev fallback) so the flow stays
# testable before the provider is wired up. The code is NEVER returned in an
# HTTP response.
RESEND_API_KEY = os.getenv("GOYO_RESEND_API_KEY", "").strip()
RESEND_FROM = os.getenv("GOYO_RESEND_FROM", "GoYo <login@goyonders.com>").strip()
# Traveller-facing mail (sign-up confirmation codes) comes from the team
# address rather than the admin login sender.
SIGNUP_FROM = os.getenv("GOYO_SIGNUP_FROM", "GoYo Team <team@goyonders.com>").strip()
LOGIN_CODE_TTL_MIN = 10           # a code is valid for this long
LOGIN_CODE_COOLDOWN_S = 60        # min seconds between code requests per email
LOGIN_CODE_MAX_ATTEMPTS = 5       # wrong tries before a code is burned

def send_email(to: str, subject: str, html: str,
               sender: Optional[str] = None) -> bool:
    """Send one transactional email through Resend. Returns True on success,
    False if no key is set or the API call fails (caller handles the fallback)."""
    if not RESEND_API_KEY:
        return False
    try:
        r = requests.post(
            "https://api.resend.com/emails",
            headers={"Authorization": f"Bearer {RESEND_API_KEY}",
                     "Content-Type": "application/json"},
            json={"from": (sender or RESEND_FROM), "to": [to],
                  "subject": subject, "html": html},
            timeout=15,
        )
        if r.status_code in (200, 201):
            return True
        print(f"[email] Resend rejected send to {to}: {r.status_code} {r.text[:200]}")
        return False
    except Exception as e:
        print(f"[email] Resend send failed: {e}")
        return False

# ── Social sign-in (Google / Apple) configuration ───────────────────────────
# The server NEVER trusts the client's claimed identity: the mobile app only
# forwards the provider's signed ID token, and the code below verifies that
# token cryptographically against Google's / Apple's published public keys
# before issuing a GoYo session.
#
# Set the allowed audiences (your OAuth client IDs) via environment variables.
# Comma-separated so web + iOS + Android client IDs can all be accepted:
#   GOOGLE_CLIENT_IDS="<web>.apps.googleusercontent.com,<ios>.apps.googleusercontent.com"
#   APPLE_CLIENT_IDS="com.goyonders.goyo"
# If GOOGLE_CLIENT_IDS is left empty the token signature is still verified, but
# the audience check is skipped (handy for local development).
GOOGLE_CLIENT_IDS = [c.strip() for c in os.environ.get("GOOGLE_CLIENT_IDS", "").split(",") if c.strip()]
APPLE_CLIENT_IDS = [c.strip() for c in os.environ.get("APPLE_CLIENT_IDS", "com.goyonders.goyo").split(",") if c.strip()]
_APPLE_JWK_CLIENT = jwt.PyJWKClient("https://appleid.apple.com/auth/keys")

def _verify_google_token(token: str) -> dict:
    """Validate a Google ID token's signature/issuer/expiry and return claims."""
    try:
        info = id_token.verify_oauth2_token(token, google_requests.Request())
    except Exception:
        raise HTTPException(status_code=401, detail="Invalid Google token")
    if info.get("iss") not in ("accounts.google.com", "https://accounts.google.com"):
        raise HTTPException(status_code=401, detail="Invalid Google token issuer")
    if GOOGLE_CLIENT_IDS and info.get("aud") not in GOOGLE_CLIENT_IDS:
        raise HTTPException(status_code=401, detail="Google token audience mismatch")
    return info

def _verify_apple_token(token: str) -> dict:
    """Validate an Apple identity token against Apple's public keys."""
    try:
        signing_key = _APPLE_JWK_CLIENT.get_signing_key_from_jwt(token)
        claims = jwt.decode(
            token,
            signing_key.key,
            algorithms=["RS256"],
            audience=APPLE_CLIENT_IDS if APPLE_CLIENT_IDS else None,
            issuer="https://appleid.apple.com",
            options={"verify_aud": bool(APPLE_CLIENT_IDS)},
        )
    except HTTPException:
        raise
    except Exception:
        raise HTTPException(status_code=401, detail="Invalid Apple token")
    return claims

def _safe_provider_picture(picture: Optional[str]) -> Optional[str]:
    """Provider-supplied avatar URLs must be plain https URLs."""
    if picture and (looks_malicious(picture) or not picture.startswith("https://")):
        return None
    return picture or None

def _find_oauth_user(db: Session, email: str,
                     picture: Optional[str] = None) -> Optional[User]:
    """Return the existing account for a provider-verified email, or None when
    this is a brand-new traveller (who then goes through the sign-up flow)."""
    email = (email or "").strip().lower()
    if not email:
        raise HTTPException(status_code=401, detail="Provider token has no email")

    user = db.query(User).filter(User.email == email).first()
    if not user:
        return None
    _lift_suspension_if_due(db, user)    # a timed suspension that has ended
    if user.status == "Suspended":
        raise HTTPException(status_code=403, detail="Account is suspended")
    # Signing back in restores a soft-deleted account inside its 30 days.
    # Past them the old account has just been erased, and this address is a
    # new traveller: the sign-up flow, not a session.
    if _reactivate_on_signin(db, user) == "erased":
        return None
    # Backfill a profile photo if the provider gave one and we have none.
    picture = _safe_provider_picture(picture)
    if picture and not user.profile_image_url:
        user.profile_image_url = picture
        db.commit()
        db.refresh(user)
    return user

def _unique_user_name(db: Session, seed: str, email: str) -> str:
    """Mint a free username from a display name / email. Provider and user data
    is third-party input — sanitize, then force the username charset."""
    base_name = (sanitize_text(seed or "").strip() or email.split("@")[0]) or "Traveler"
    base_name = re.sub(r"[^A-Za-z0-9_]", "_", base_name)[:24].strip("_") or "Traveler"
    if len(base_name) < 3:
        base_name = f"{base_name}_traveler"[:24]
    user_name = base_name
    while db.query(User).filter(User.user_name == user_name).first():
        user_name = f"{base_name}{secrets.randbelow(9000) + 1000}"
    return user_name

def _create_oauth_user(db: Session, email: str, first_name: str, last_name: str,
                       dob: Optional[str], gender: Optional[str],
                       picture: Optional[str] = None,
                       referral_code: Optional[str] = None) -> User:
    """Create the account at the end of the sign-up flow, once the provider has
    verified the email AND the traveller has confirmed it with a mailed code."""
    email = (email or "").strip().lower()
    display = " ".join(p for p in [first_name, last_name] if p)
    _claim_address(db, email)
    new_user = User(
        user_name=_unique_user_name(db, display, email),
        email=email,
        # OAuth accounts never sign in with a password; store an unusable hash.
        password=get_password_hash(uuid.uuid4().hex + uuid.uuid4().hex),
        role="User",
        status="Active",
        joined=datetime.now().strftime("%b %d, %Y"),
        email_since=int(time.time()),   # see _token_fits_account
        profile_image_url=_safe_provider_picture(picture),
        first_name=first_name or None,
        last_name=last_name or None,
        dob=dob or None,
        gender=gender or None,
    )
    db.add(new_user)
    db.flush()
    _record_address_event(db, email, "acquired", new_user.id)
    db.commit()
    db.refresh(new_user)
    # First-ever sign-up for this email → mint 100 coins INTO THE VAULT,
    # unless the 5-year ledger knows this email (no duplicate minting).
    if _deletion_record(db, email) is None:
        _mint_signup_coins(db)
        if referral_code:
            _apply_referral(db, email, referral_code)
    return new_user

class RegisterSchema(BaseModel):
    user_name: str
    email: str
    referral_code: Optional[str] = None
    password: str

class PasswordResetSchema(BaseModel):
    email: str
    new_password: str
    # Proof you know the password you are replacing. Defaulted rather than
    # required so a request that omits it fails the password check (401) like
    # any wrong password, instead of a 422 that tells an attacker the shape of
    # the route. See reset_password for why this needs proving at all.
    current_password: str = ""

class UserDataUpdateSchema(BaseModel):
    first_name: Optional[str] = None
    last_name: Optional[str] = None
    address: Optional[str] = None
    phone_no: Optional[str] = None
    dob: Optional[str] = None
    gender: Optional[str] = None

class UsernameUpdateSchema(BaseModel):
    user_name: str

class NotificationPrefsSchema(BaseModel):
    in_app: Optional[bool] = None
    device: Optional[bool] = None
    email: Optional[bool] = None
    offers: Optional[bool] = None

class TravelPrefsSchema(BaseModel):
    # Optional, like NotificationPrefsSchema: an omitted list means "leave
    # it alone", an empty one means "clear it". Those are different requests
    # and the endpoint must be able to tell them apart.
    interests: Optional[List[str]] = None
    dietary: Optional[List[str]] = None

class LoginEventCreateSchema(BaseModel):
    email: str
    device_name: Optional[str] = None
    lat: Optional[float] = None
    lon: Optional[float] = None
    location: Optional[str] = None

class DeletionCreateSchema(BaseModel):
    user_name: str
    email: str
    reason: str


class HighlightSchema(BaseModel):
    id: int
    title: str
    active: bool
    image_url: Optional[str] = None
    place_id: Optional[int] = None
    class Config:
        from_attributes = True

class HighlightCreateSchema(BaseModel):
    title: str
    active: bool = True
    image_url: Optional[str] = None
    place_id: Optional[int] = None

class DestinationSchema(BaseModel):
    id: int
    title: str
    price: str
    image_url: Optional[str] = None
    class Config:
        from_attributes = True

class DestinationCreateSchema(BaseModel):
    title: str
    price: str
    image_url: Optional[str] = None

# Caps on the app's home screen. Sized far above any real value -- the live
# hero is a few words and a sentence -- so nothing legitimate is truncated;
# they exist because the route had none at all and accepted a 5,000-character
# title (audit 2026-11-07, A4). `List[str]` rather than a bare `list` for the
# same reason the caps are here: the route joins these with a comma, so a
# non-string used to be a 500 where it should be a 422.
CONFIG_HERO_TITLE_MAX = 200
CONFIG_HERO_SUBTITLE_MAX = 500
CONFIG_HERO_IMAGE_MAX = 500
CONFIG_CATEGORIES_MAX = 50
CONFIG_CATEGORY_LEN_MAX = 60

class ConfigUpdateSchema(BaseModel):
    hero_title: str = Field(..., max_length=CONFIG_HERO_TITLE_MAX)
    hero_subtitle: str = Field(..., max_length=CONFIG_HERO_SUBTITLE_MAX)
    categories: List[str] = Field(..., max_length=CONFIG_CATEGORIES_MAX)
    hero_image: Optional[str] = Field(None, max_length=CONFIG_HERO_IMAGE_MAX)
    # Top Destinations source: 'manual' (admin-curated list) or 'auto'
    # (top 5 rated spots in the traveller's own country).
    dest_mode: Optional[str] = None

    @model_validator(mode="after")
    def _check_category_lengths(self):
        if any(len(c) > CONFIG_CATEGORY_LEN_MAX for c in self.categories):
            raise ValueError(
                f"each category must be {CONFIG_CATEGORY_LEN_MAX} characters or fewer")
        return self

class CategorySchema(BaseModel):
    id: int
    name: str
    icon_name: str
    default_spending_minutes: Optional[int] = 60
    points: Optional[int] = 10
    class Config:
        from_attributes = True

class PlaceSchema(BaseModel):
    id: int
    latitude: float
    longitude: float
    place_name: str
    image_url: Optional[str] = None
    description: Optional[str] = None
    rating: Optional[float] = 0.0
    num_ratings: Optional[int] = 0
    status: Optional[str] = "approved"
    # created_by and rejection_reason are deliberately NOT here. This schema is
    # the response model for /api/app/places and /places/in-bounds, both of
    # which serve guests with no token -- so the contributor's raw email was a
    # complete, anonymous harvest of active users' addresses, one GET away.
    # The rest of the codebase already redacts this (get_visit_photos blanks
    # other people's emails, _discovery_profile pops email, places/search omits
    # it); these two routes were the hole. Admin reads them via
    # AdminPlaceSchema below, behind AccessGuardMiddleware.
    is_paid: Optional[bool] = False
    opening_time: Optional[str] = None
    closing_time: Optional[str] = None
    is_24_hours: Optional[bool] = False
    # Admin seed baseline (surfaced so the edit form can repopulate it).
    seed_rating: Optional[float] = 0.0
    seed_count: Optional[int] = 0
    trailheads_enabled: Optional[bool] = False
    categories: List[CategorySchema] = []
    class Config:
        from_attributes = True

    @field_validator("trailheads_enabled", mode="before")
    @classmethod
    def _null_switch_is_off(cls, v):
        # A row from before the column existed holds NULL. The app reads the
        # key as a yes/no, so it always gets one.
        return bool(v)

class AdminPlaceSchema(PlaceSchema):
    """PlaceSchema plus the two fields only an admin may see.

    Used by /api/admin/places*, which AccessGuardMiddleware puts behind an
    Active Admin bearer token."""
    created_by: Optional[str] = None
    rejection_reason: Optional[str] = None

# Client-sent coordinates and GPS accuracy, refused (422) unless they are a real
# point on Earth. A bare float accepts NaN, "NaN" and Infinity, and a NaN
# coordinate makes every distance NaN -- and `NaN > limit` is False, so the
# check-in presence, accuracy and travel-speed checks all passed (security
# report 2026-11-09). Request schemas only: a response schema with these would
# turn one bad stored row into a 500 on the whole list.
Latitude = Annotated[float, Field(ge=-90, le=90, allow_inf_nan=False)]
Longitude = Annotated[float, Field(ge=-180, le=180, allow_inf_nan=False)]
AccuracyM = Annotated[float, Field(ge=0, allow_inf_nan=False)]

class PlaceCreateSchema(BaseModel):
    latitude: Latitude
    longitude: Longitude
    place_name: str
    image_url: Optional[str] = None
    description: Optional[str] = None
    rating: Optional[float] = 0.0
    num_ratings: Optional[int] = 0
    is_paid: bool = False
    # Optional admin seed rating (0–5) and how many "people" it represents.
    seed_rating: Optional[float] = None
    seed_count: Optional[int] = None
    # Opening hours (all optional, "HH:MM" 24-hour strings). When
    # is_24_hours is set the two time fields are cleared server-side.
    opening_time: Optional[str] = None
    closing_time: Optional[str] = None
    is_24_hours: bool = False
    category_ids: List[int] = []
    created_by: Optional[str] = None  # contributor email (app users)
    # None, not False, so "not sent" is visible: the admin update writes only
    # what was sent, and an older dashboard that never sends this key must
    # leave the switch as it was. An explicit null is never written either
    # (create stores False, update skips it).
    trailheads_enabled: Optional[bool] = None

    @model_validator(mode="after")
    def _normalize_hours(self):
        def _clean(t: Optional[str]) -> Optional[str]:
            t = (t or "").strip()
            return t or None
        if self.is_24_hours:
            # "Open 24 hours" is self-contained — drop any stray times.
            self.opening_time = None
            self.closing_time = None
        else:
            self.opening_time = _clean(self.opening_time)
            self.closing_time = _clean(self.closing_time)
        # Seed rating only counts when both a value and a count are given;
        # clamp to sane ranges so it can't skew the blend.
        if self.seed_rating is None or self.seed_count is None or self.seed_count <= 0:
            self.seed_rating = 0.0
            self.seed_count = 0
        else:
            self.seed_rating = max(0.0, min(5.0, float(self.seed_rating)))
            self.seed_count = max(0, int(self.seed_count))
        return self

class PlaceHourEntrySchema(BaseModel):
    """One weekday's opening window. `opens`/`closes` are "HH:MM" 24-hour
    strings, or null when that day has no window set. `closes` may be <=
    `opens` -- that's a legitimate overnight window (e.g. a bar open
    22:00-02:00, closing after midnight), not a data-entry mistake, so it
    is never rejected or auto-swapped."""
    weekday: int              # 0=Monday ... 6=Sunday
    opens: Optional[str] = None
    closes: Optional[str] = None
    closed: bool = False
    class Config:
        from_attributes = True

class PlaceHoursSchema(BaseModel):
    """Full-week shape returned by both the GET and PUT hours endpoints:
    always exactly seven entries (one per weekday), synthesized from
    whatever PlaceHours rows exist so the admin editor never has to
    handle a partial week."""
    last_admission_minutes: Optional[int] = None
    hours: List[PlaceHourEntrySchema]

class PlaceHoursUpdateSchema(BaseModel):
    """PUT payload: replaces the place's PlaceHours rows outright. A
    weekday absent from `hours` simply has no row afterwards (and comes
    back from a follow-up GET as a derived empty entry)."""
    last_admission_minutes: Optional[int] = None
    hours: List[PlaceHourEntrySchema] = []

# ── Trailheads and hiking routes ─────────────────────────────────────────────
# Request schemas only, as with Latitude/Longitude above: a NaN or off-Earth
# coordinate is a 422 at the door and never a stored row. Responses are plain
# dicts built by _trailhead_out from rows that came through these.
TrailName = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1,
                                             max_length=120)]
TrailDescription = Annotated[str, StringConstraints(strip_whitespace=True, max_length=600)]
# Metres. Finite, so one "NaN" <ele> in a GPX cannot turn the climb into NaN.
TrailElevation = Annotated[float, Field(allow_inf_nan=False)]
# [lat, lon, ele|null], the admin's TrailPoint. Always three: the dashboard
# sends null for a point with no height rather than leaving it off.
RoutePoint = Tuple[Latitude, Longitude, Optional[TrailElevation]]
# 20,000 points is a long GPX track logged every metre or two. As the
# dashboard sends them (full-precision doubles, about 56 bytes a point) that
# is ~1.1 MB, inside the 2 MB JSON body cap with room for the rest.
ROUTE_POINTS_MAX = 20_000
RoutePoints = Annotated[List[RoutePoint], Field(min_length=2, max_length=ROUTE_POINTS_MAX)]
RouteSource = Literal["osm", "gpx", "pasted", "drawn"]

def _blank_to_none(v):
    return v or None

def _known_terrain(v):
    # Doctrine rule 2: an unknown terrain degrades to "normal", it never fails.
    return None if v is None else trails_normalise_terrain(v)

class TrailheadIn(BaseModel):
    name: TrailName
    description: Optional[TrailDescription] = None
    latitude: Latitude
    longitude: Longitude
    is_recommended: bool = False
    _description = field_validator("description")(_blank_to_none)

class TrailheadUpdate(BaseModel):
    """Partial: only what is sent is written (exclude_unset), and a null for
    a required field is skipped rather than blanking it."""
    name: Optional[TrailName] = None
    description: Optional[TrailDescription] = None
    latitude: Optional[Latitude] = None
    longitude: Optional[Longitude] = None
    is_recommended: Optional[bool] = None
    _description = field_validator("description")(_blank_to_none)

class RouteIn(BaseModel):
    name: TrailName
    source: RouteSource
    terrain: str = "normal"
    points: RoutePoints
    is_primary: bool = False
    _terrain = field_validator("terrain", mode="before")(_known_terrain)

class RouteUpdate(BaseModel):
    name: Optional[TrailName] = None
    # Sent when the path is replaced from another source (a drawn line swapped
    # for a GPX), so the row says where its current path came from.
    source: Optional[RouteSource] = None
    terrain: Optional[str] = None
    points: Optional[RoutePoints] = None
    is_primary: Optional[bool] = None
    _terrain = field_validator("terrain", mode="before")(_known_terrain)

class RoutePreviewIn(BaseModel):
    points: RoutePoints
    terrain: str = "normal"
    _terrain = field_validator("terrain", mode="before")(_known_terrain)

def _stored_path(route) -> list:
    """The route's stored `[[lat, lon, ele|null]]`, or [] when the column is
    unreadable: one bad row costs its own line on the map, not the list."""
    try:
        path = pyjson.loads(route.path or "[]")
    except (TypeError, ValueError):
        return []
    return path if isinstance(path, list) else []

def _admin_route_out(r) -> dict:
    return {
        "id": r.id, "trailhead_id": r.trailhead_id, "name": r.name,
        "source": r.source, "terrain": r.terrain or "normal",
        "is_primary": bool(r.is_primary), "sort_order": r.sort_order or 0,
        "path": _stored_path(r), "distance_m": r.distance_m,
        "elevation_gain_m": r.elevation_gain_m, "duration_min": r.duration_min,
    }

def _trailhead_out(th, routes, with_path_ele=False) -> dict:
    """One trailhead and its routes, in the order given.

    with_path_ele=True is the admin's shape: every column, and the path with
    its heights for the editor's preview. False is the app's: only what the
    card and the map draw, each point `[lat, lon]` at 6 dp (about 10 cm),
    and climb and time left null when they are null, never 0.
    """
    if with_path_ele:
        return {
            "id": th.id, "place_id": th.place_id, "name": th.name,
            "description": th.description,
            "latitude": th.latitude, "longitude": th.longitude,
            "is_recommended": bool(th.is_recommended),
            "sort_order": th.sort_order or 0,
            "routes": [_admin_route_out(r) for r in routes],
        }
    out_routes = []
    for r in routes:
        path = [[round(p[0], 6), round(p[1], 6)] for p in _stored_path(r)
                if isinstance(p, list) and len(p) >= 2]
        out_routes.append({
            "id": r.id, "name": r.name, "is_primary": bool(r.is_primary),
            "distance_m": r.distance_m, "elevation_gain_m": r.elevation_gain_m,
            "duration_min": r.duration_min, "path": path,
        })
    return {
        "id": th.id, "name": th.name, "description": th.description,
        "latitude": th.latitude, "longitude": th.longitude,
        "is_recommended": bool(th.is_recommended), "routes": out_routes,
    }

# Whether to seed demo/sample content. Default OFF (audit 2026-10-31, finding 3):
# the sample set includes an Admin with a known password, and a server that lost
# this variable must not create it. Set GOYO_SEED_SAMPLE=1 for a local database
# that wants placeholder users, destinations/highlights and fake deletion requests.
SEED_SAMPLE_DATA = os.getenv("GOYO_SEED_SAMPLE", "0") not in ("0", "false", "False")

# Categories are functional reference data the app can't run without
# (places, itinerary engine, explore filters all key off them), so they are
# seeded in EVERY environment when the table is empty.
_DEFAULT_CATEGORIES = [
    ("Beach", 120), ("Mountain", 180), ("Waterfall", 60), ("Palace", 90),
    ("Restaurant", 90), ("Cafe", 45), ("Bar", 90), ("Hotel", 0),
    ("Hostel", 0), ("Campsite", 0),
]

# Seed Initial Data
def seed_data():
    db = SessionLocal()
    try:
        # Essential everywhere: the category catalogue.
        if db.query(Category).count() == 0:
            db.add_all([
                Category(name=n, icon_name=n.lower(), points=10,
                         default_spending_minutes=m)
                for n, m in _DEFAULT_CATEGORIES
            ])
            db.commit()

        # Essential everywhere: minimal home-screen config (no placeholder
        # images — the admin fills real content in).
        _essential_config = {
            'hero_title': 'Discover Your Next Adventure',
            'hero_subtitle': 'Find and plan trips to the best local spots.',
            'categories': 'Beach,Mountain,City',
            'dest_mode': 'auto',
        }
        for _k, _v in _essential_config.items():
            if not db.query(AppConfig).filter(AppConfig.key == _k).first():
                db.add(AppConfig(key=_k, value=_v))
        # App-update notice shown once per device in the notification centre.
        if not db.query(AppConfig).filter(AppConfig.key == 'app_update_id').first():
            db.add_all([
                AppConfig(key='app_update_id', value='2026-07-connect'),
                AppConfig(key='app_update_title', value='GoYo just got better!'),
                AppConfig(key='app_update_body',
                          value='Meet travellers in the new Connect tab, plan trips with the guided wizard, and take your itineraries offline.'),
            ])
        db.commit()

        if not SEED_SAMPLE_DATA:
            return  # production: no demo users / placeholder content

        if db.query(User).count() == 0:
            admin_pw = get_password_hash("admin")
            default_pw = get_password_hash("password123")
            db.add_all([
                User(user_name='goyo_admin', email='admin@goyo.com', password=admin_pw, role='Admin', status='Active', joined='Oct 20, 2024'),
                User(user_name='alice_s', email='alice@example.com', password=default_pw, role='User', status='Active', joined='Oct 24, 2024'),
                User(user_name='bob_j', email='bob@example.com', password=default_pw, role='Host', status='Active', joined='Oct 23, 2024'),
                User(user_name='charlie_d', email='charlie@example.com', password=default_pw, role='User', status='Suspended', joined='Oct 22, 2024'),
                User(user_name='evan_w', email='evan@example.com', password=default_pw, role='Host', status='Pending', joined='Oct 19, 2024'),
            ])
            db.commit()
        if db.query(DeletionRequest).count() == 0:
            db.add_all([
                DeletionRequest(user_name='John Doe', email='john@example.com', reason='Privacy concerns', date='Oct 24, 2024', status='Pending'),
                DeletionRequest(user_name='Jane Smith', email='jane@example.com', reason='No longer using the app', date='Oct 23, 2024', status='Pending'),
                DeletionRequest(user_name='Mike Johnson', email='mike@example.com', reason='Found a better alternative', date='Oct 22, 2024', status='Approved'),
            ])
        if db.query(Destination).count() == 0:
            db.add_all([
                Destination(title='SANTORINI, GREECE', price='From $1,200', image_url='https://picsum.photos/seed/santorini/300/200'),
                Destination(title='TOKYO, JAPAN', price='From $1,650', image_url='https://picsum.photos/seed/tokyo/300/200'),
                Destination(title='MARRAKECH, MOROCCO', price='From $900', image_url='https://picsum.photos/seed/marrakech/300/200'),
            ])
        if db.query(Highlight).count() == 0:
            db.add_all([
                Highlight(title='Summer in Santorini', active=True, image_url='https://picsum.photos/seed/phiphi/1200/800'),
                Highlight(title='Kyoto Temples', active=True, image_url='https://picsum.photos/seed/kyoto/1200/800'),
                Highlight(title='Swiss Alps Adventure', active=False, image_url='https://picsum.photos/seed/swiss/1200/800'),
            ])
        db.commit()
    finally:
        db.close()


# Auth Endpoints

# An admin adds a password account here; nobody else can. This was
# POST /api/auth/register, open to the whole internet: no token, no emailed code,
# no age check. Anyone could register somebody else's address with a password of
# their own, and when that person later signed in with Google or Apple,
# _find_oauth_user matched on the address and put them in the squatter's account --
# which the squatter could still open with the password (audit 2026-10-31,
# finding 2). Under /api/admin it is gated by AccessGuardMiddleware, so a route
# cannot forget the check. The app never called it; the admin panel's "Add user"
# form did, and that form is how a second admin is onboarded (add the user, then
# promote the role), so it moved rather than going.
@app.post("/api/admin/users", response_model=AdminUserRow)
def register_user(user: RegisterSchema, actor: str = Depends(admin_actor),
                  db: Session = Depends(get_db)):
    # Format validation: username is letters/numbers/_ only; email must be
    # a real address shape; passwords need a minimum length.
    user_name = validate_username(user.user_name)
    email = validate_email_format(user.email)
    if len(user.password) < 6:
        raise HTTPException(status_code=400, detail="Password must be at least 6 characters")
    require_password_fits(user.password)

    # An address an account already holds, deleted or not, is refused by
    # _claim_address below with the generic 409, like any other tied-up one.
    db_user_name = db.query(User).filter(User.user_name == user_name).first()
    if db_user_name:
        raise HTTPException(status_code=400, detail="Username already taken")

    hashed_password = get_password_hash(user.password)
    joined_date = datetime.now().strftime("%b %d, %Y")

    _claim_address(db, email, actor=actor)
    new_user = User(
        user_name=user_name,
        email=email,
        password=hashed_password,
        role="User",
        status="Active",
        joined=joined_date,
        email_since=int(time.time()),   # see _token_fits_account
    )
    db.add(new_user)
    db.flush()
    _record_address_event(db, email, "acquired", new_user.id)
    db.commit()
    db.refresh(new_user)

    # Brand-new account: mint 100 coins into the GLOBAL VAULT (10 signups →
    # 1000 coins) — skipped if the 5-year ledger recognises the email.
    if _deletion_record(db, email) is None:
        _mint_signup_coins(db)
        # Joined with a friend's code → the referrer earns 20 from the vault.
        if user.referral_code:
            _apply_referral(db, email, user.referral_code)
    _audit(actor, "user_create", target=email)
    return new_user

# Per-admin budgets for the few admin calls that are expensive or final.
# AccessGuardMiddleware rate-limits /api/auth/ per IP; its /api/admin branch
# imposed no budget of any kind, so one stolen admin token could pull the whole
# feedback table as fast as the network allowed, or push a notification to
# every traveller on the platform in a loop (audit 2026-11-07, A6).
#
# Deliberately narrow. A blanket ceiling on all of /api/admin/* was considered
# and rejected: these counters live in one worker, so a global limit is either
# loose enough to be decorative or tight enough to lock the owner out of their
# own back office, and the panel's own polling sits close to any threshold
# worth having. Bulk extraction and irreversible fan-out are the two shapes
# where the NUMBER of requests is itself the harm, so those are what is capped.
_ADMIN_BUDGETS: dict = {}           # (name, actor) -> [timestamps]

# Up to FEEDBACK_EXPORT_MAX rows of tester free-text, admin notes, device
# models and install ids per request. Twenty an hour is well past a day's
# honest use of the Feedback board, and a hard stop on a scripted pull.
ADMIN_EXPORT_BUDGET = 20
ADMIN_EXPORT_WINDOW_S = 3600.0
# A notice is pinned in the notification centre and pushed to every registered
# phone, and nothing takes it back. The fan-out reaches everyone at once, so it
# gets the tighter of the two; answering people one at a time is support work.
ADMIN_BROADCAST_BUDGET = 6
ADMIN_NOTICE_BUDGET = 60
ADMIN_NOTICE_WINDOW_S = 3600.0


def _admin_budget(name: str, actor: str, limit: int, window_s: float,
                  message: str) -> None:
    """Spend one of `actor`'s `limit` calls of `name` in the window, or 429.

    Counted per admin rather than per IP: the point is to cap what one
    *account* can take out or send, and behind the gate an admin's address is
    the only stable identity there is. The call that gets through is counted,
    so `limit` is the number that succeed inside a window.
    """
    key = (name, (actor or "?").strip().lower())
    now = time.time()
    hits = [t for t in _ADMIN_BUDGETS.get(key, []) if now - t < window_s]
    if len(hits) >= limit:
        raise HTTPException(status_code=429, detail=message)
    hits.append(now)
    if len(_ADMIN_BUDGETS) > 10000:        # cap memory under abuse
        _ADMIN_BUDGETS.clear()
    _ADMIN_BUDGETS[key] = hits


# Per-account sign-in lockout. The per-IP limiter in AccessGuardMiddleware stops
# one host spraying many accounts; this stops many hosts (or one behind a NAT)
# spraying ONE account. Counts only failures, keyed by email, in memory.
_LOGIN_FAILURES: dict = {}          # email -> [timestamps of failed logins]
_LOGIN_MAX_FAILURES = 8
_LOGIN_FAIL_WINDOW_S = 300.0        # 5 minutes

def _login_locked(email: str) -> bool:
    now = time.time()
    fails = [t for t in _LOGIN_FAILURES.get(email, []) if now - t < _LOGIN_FAIL_WINDOW_S]
    _LOGIN_FAILURES[email] = fails
    return len(fails) >= _LOGIN_MAX_FAILURES

def _note_login_failure(email: str):
    now = time.time()
    fails = [t for t in _LOGIN_FAILURES.get(email, []) if now - t < _LOGIN_FAIL_WINDOW_S]
    fails.append(now)
    if len(_LOGIN_FAILURES) > 10000:    # cap memory under abuse
        _LOGIN_FAILURES.clear()
    _LOGIN_FAILURES[email] = fails

@app.post("/api/auth/login", response_model=UserSchema)
def login_user(credentials: LoginSchema, request: Request,
               db: Session = Depends(get_db)):
    ip = request.client.host if request.client else None
    email_key = (credentials.email or "").strip().lower()
    if _login_locked(email_key):
        raise HTTPException(
            status_code=429,
            detail="Too many attempts — try again in a few minutes")
    user = db.query(User).filter(User.email == credentials.email).first()
    if not user:
        _note_login_failure(email_key)
        raise HTTPException(status_code=401, detail="Invalid email or password")

    if user.role == "Admin":
        # An admin signs in with the emailed code (request-code / verify-code) and
        # nothing else (audit 2026-10-31, finding 4). A password that opens the whole
        # back office is only as strong as the weakest one ever set on it, and the
        # seeded one was "admin". The answer is a wrong password's, word for word,
        # and the password is still compared so the time matches an ordinary
        # account's wrong guess: this route must not tell a stranger which addresses
        # are admins. (An address with no account at all still returns before any
        # comparison, as it always did.) The attempt counts toward the lockout.
        verify_password(credentials.password, user.password)
        _note_login_failure(email_key)
        _audit(user.email, "admin_password_login_refused", ip=ip,
               severity="warning")
        raise HTTPException(status_code=401, detail="Invalid email or password")

    if not verify_password(credentials.password, user.password):
        _note_login_failure(email_key)
        raise HTTPException(status_code=401, detail="Invalid email or password")

    _LOGIN_FAILURES.pop(email_key, None)   # a real sign-in clears the counter

    _lift_suspension_if_due(db, user)    # a timed suspension that has ended
    if user.status == "Suspended":
        raise HTTPException(status_code=403, detail="Account is suspended")

    # Signing back into a soft-deleted account restores it inside its 30
    # days. Past them it has just been erased: the same answer as an address
    # that never had an account, because now it hasn't.
    if _reactivate_on_signin(db, user) == "erased":
        raise HTTPException(status_code=401, detail="Invalid email or password")
    out = UserSchema.from_orm(user).dict()
    out["token"] = create_session_token(user.email, user.token_version,
                                        uid=user.id, es=user.email_since)
    return out

class RequestCodeSchema(BaseModel):
    email: str

class VerifyCodeSchema(BaseModel):
    email: str
    code: str

# Wrong emailed codes, counted per address over a window and APART from the code
# row (audit 2026-10-31, finding 8). The count used to live on the row, and the row
# was deleted when its five guesses ran out, so the "20 wrong guesses across
# resends" cap and the 60 s resend cooldown both restarted every cycle: five
# guesses per code, unlimited codes, against the only way into the back office.
# Now the 20th wrong code within an hour locks the address: no code is mailed and
# none is accepted, the right one included. The lock lifts when the hour passes, or
# on a backend restart -- which is also how the owner gets back in if somebody is
# holding the address locked on purpose, the price of any lockout. In memory and per
# worker, like _LOGIN_FAILURES; production runs one worker.
_CODE_FAILURES: dict = {}           # email -> [timestamps of wrong codes]
_CODE_MAX_FAILURES = 20             # four full codes' worth
_CODE_FAIL_WINDOW_S = 3600.0

def _code_locked(email: str) -> bool:
    now = time.time()
    fails = [t for t in _CODE_FAILURES.get(email, [])
             if now - t < _CODE_FAIL_WINDOW_S]
    if fails:
        _CODE_FAILURES[email] = fails
    else:
        _CODE_FAILURES.pop(email, None)
    return len(fails) >= _CODE_MAX_FAILURES

def _note_code_failure(email: str) -> bool:
    """Record one wrong code. True when it is the one that locks the address."""
    now = time.time()
    fails = [t for t in _CODE_FAILURES.get(email, [])
             if now - t < _CODE_FAIL_WINDOW_S]
    fails.append(now)
    if len(_CODE_FAILURES) > 10000:         # cap memory under abuse
        _CODE_FAILURES.clear()
    _CODE_FAILURES[email] = fails
    return len(fails) == _CODE_MAX_FAILURES

@app.post("/api/auth/request-code")
def request_login_code(data: RequestCodeSchema, request: Request,
                       db: Session = Depends(get_db)):
    """Email a 6-digit sign-in code to an admin address. Always returns a
    generic 200 (never reveals whether the address can sign in), and is
    rate-limited per email so it can't be used to spam a mailbox."""
    email = (data.email or "").strip().lower()
    generic = {"status": "ok",
               "message": "If that address can sign in, a code is on its way."}
    user = db.query(User).filter(User.email == email).first()
    # Only admins use the code login — silently no-op for everyone else. And
    # only an ACTIVE one, because that is what AccessGuardMiddleware asks for
    # when the token comes back (audit 2026-11-07, A9): mailing a code to a
    # Pending admin only ever produced a session that 401'd on every call.
    if not user or user.role != "Admin" or user.status != "Active":
        return generic

    if _code_locked(email):
        # Too many wrong codes lately: stop issuing, and say nothing different. One
        # row a minute: anybody who knows the address can make this call all day.
        _audit_limited(f"email:{email}", email, "admin_code_throttled",
                       ip=request.client.host if request.client else None,
                       severity="warning")
        return generic

    now = datetime.utcnow()
    recent = (db.query(LoginCode)
              .filter(LoginCode.email == email, LoginCode.purpose == "admin")
              .order_by(LoginCode.id.desc()).first())
    if recent and recent.created_at:
        try:
            if (now - datetime.fromisoformat(recent.created_at)).total_seconds() \
                    < LOGIN_CODE_COOLDOWN_S:
                return generic   # within cooldown: pretend we sent
        except ValueError:
            pass

    code = f"{secrets.randbelow(1_000_000):06d}"
    # A new code gets its own five guesses. The count ACROSS codes lives in
    # _CODE_FAILURES, not on this row: copying the old row's count into the new one
    # (as this did) left a code issued after three typos with two guesses, and the
    # cap it was meant to enforce restarted whenever the row was deleted.
    (db.query(LoginCode)
       .filter(LoginCode.email == email, LoginCode.purpose == "admin").delete())
    db.add(LoginCode(
        email=email, code_hash=get_password_hash(code),
        expires_at=(now + timedelta(minutes=LOGIN_CODE_TTL_MIN)).isoformat(),
        attempts=0, created_at=now.isoformat(), purpose="admin"))
    db.commit()

    html = (
        "<div style='font-family:system-ui,Arial,sans-serif;max-width:420px'>"
        "<p>Your GoYo admin sign-in code:</p>"
        f"<p style='font-size:30px;font-weight:800;letter-spacing:6px;"
        f"color:#0f766e'>{code}</p>"
        f"<p style='color:#555'>It expires in {LOGIN_CODE_TTL_MIN} minutes. "
        "If you didn't request this, you can ignore this email.</p></div>"
    )
    if not send_email(email, "Your GoYo admin sign-in code", html):
        # send_email returns False on three paths: no key, a Resend non-2xx, and
        # any exception. Printing on all three meant a transient mail failure in
        # production wrote a live ADMIN sign-in code to container stdout, where
        # `docker logs` or any log shipper hands it to whoever can read them.
        # The dev fallback is only a fallback when there is no provider at all.
        if not RESEND_API_KEY:
            print(f"[login-code] {email} -> {code}  (no mail provider; dev fallback)")
        else:
            print(f"[login-code] send failed for {email}; code withheld from logs")
    ip = request.client.host if request.client else None
    _audit(email, "admin_code_requested", ip=ip, severity="info")
    return generic

@app.post("/api/auth/verify-code", response_model=UserSchema)
def verify_login_code(data: VerifyCodeSchema, request: Request,
                      db: Session = Depends(get_db)):
    """Exchange a valid emailed code for an admin session token."""
    email = (data.email or "").strip().lower()
    code = (data.code or "").strip()
    ip = request.client.host if request.client else None
    invalid = HTTPException(status_code=401, detail="Invalid or expired code")

    rec = (db.query(LoginCode)
           .filter(LoginCode.email == email, LoginCode.purpose == "admin")
           .order_by(LoginCode.id.desc()).first())
    if not rec:
        raise invalid
    if _code_locked(email):
        raise invalid       # too many wrong codes lately: none works, the right one included
    try:
        expired = datetime.utcnow() > datetime.fromisoformat(rec.expires_at)
    except ValueError:
        expired = True
    if expired or (rec.attempts or 0) >= LOGIN_CODE_MAX_ATTEMPTS:
        db.delete(rec); db.commit()
        raise invalid
    if not verify_password(code, rec.code_hash):
        rec.attempts = (rec.attempts or 0) + 1
        db.commit()
        _audit(email, "admin_code_failed", ip=ip, severity="warning")
        if _note_code_failure(email):
            # Once, as the lock begins: the one event worth being woken for.
            _audit(email, "admin_code_locked", ip=ip, severity="critical")
        raise invalid

    user = db.query(User).filter(User.email == email).first()
    # AccessGuardMiddleware's own rule: Admin AND Active. This check stopped at
    # `!= "Suspended"`, so a Pending admin was handed a real token and then
    # refused by the gate on every single request -- which reads as a broken
    # panel rather than an account that is not active yet (audit 2026-11-07,
    # A9). Nothing loses a way back in: neither delete path will touch an
    # Admin, and promoting an account that is not Active to Admin is refused
    # where that happens (update_user_role), so this cannot strand anybody.
    if not user or user.role != "Admin" or user.status != "Active":
        if user is not None and user.role == "Admin":
            # A correct code for an account that cannot use it. Worth a row,
            # because the answer below deliberately says nothing -- and it
            # cannot flood, since a code is only mailed to an Active admin.
            _audit(email, "admin_code_refused", ip=ip,
                   detail=f"account status is {user.status}, not Active",
                   severity="warning")
        db.delete(rec); db.commit()
        raise invalid
    # Success — burn every admin code for this email and issue a session.
    (db.query(LoginCode)
       .filter(LoginCode.email == email, LoginCode.purpose == "admin").delete())
    db.commit()
    _CODE_FAILURES.pop(email, None)         # a real sign-in clears the count
    _reactivate_on_signin(db, user)
    _audit(email, "admin_login", ip=ip, severity="info")
    out = UserSchema.from_orm(user).dict()
    out["token"] = create_session_token(user.email, user.token_version,
                                        amr="otp", uid=user.id,
                                        es=user.email_since)
    return out

@app.post("/api/auth/reset-password")
def reset_password(request: Request, data: PasswordResetSchema,
                   db: Session = Depends(get_db)):
    """Change your own password. Needs the session token for that address AND
    the current password.

    This route used to take an email and a new password and write the hash --
    no token, no emailed code, no old password. AccessGuardMiddleware only
    rate-limits /api/auth/*, and its admin branch is an `elif` on /api/admin,
    so nothing stood in front of this at all: two requests (reset, then login)
    took over any account, the admin's included, and OAuth-only accounts were
    no safer because the unusable random hash _create_oauth_user stores is
    overwritable too. It was live in production.

    Both proofs are now mandatory. The response also no longer distinguishes a
    missing account from a wrong password -- the old 404-vs-200 split was an
    account-existence oracle available to anyone who could reach the API.
    """
    email = require_self(request, (data.email or "").strip().lower())
    ip = request.client.host if request.client else None
    new_password = data.new_password or ""
    # Same floor register() enforces; a reset must not be the way around it.
    if len(new_password) < 6:
        raise HTTPException(status_code=400,
                            detail="Password must be at least 6 characters")
    require_password_fits(new_password)
    user = db.query(User).filter(User.email == email).first()
    if not user or not verify_password(data.current_password or "",
                                       user.password):
        _audit(email, "password_change_denied", ip=ip, severity="warning")
        raise HTTPException(status_code=401,
                            detail="Current password is incorrect")
    user.password = get_password_hash(new_password)
    # Changing the password is how you lock out whoever had the old one, so it
    # has to take their token with it. Ours is re-issued at the new version so
    # the tab that made the change stays signed in.
    _bump_token_version(db, user)
    db.commit()
    _audit(email, "password_changed", ip=ip, severity="info")
    # The session that made the change stays signed in AND keeps how it signed in
    # (an admin's code session must still open the admin API afterwards) and when
    # it began (a password change must not restart the clock it is measured by).
    carried = _token_claims(request.headers.get("authorization", "")[7:].strip())
    return {"status": "success", "message": "Password updated",
            "token": create_session_token(
                user.email, user.token_version,
                amr=carried.get("amr"), auth_time=carried.get("auth_time"),
                uid=user.id, es=user.email_since)}

class LogoutSchema(BaseModel):
    # Hand this session's token back at the new version (the passkey's copy).
    reissue: bool = False

@app.post("/api/auth/logout")
def logout(request: Request, data: Optional[LogoutSchema] = None,
           db: Session = Depends(get_db)):
    """Revoke the caller's session server-side.

    There was no logout route at all: signing out cleared SharedPreferences on
    the phone and left the token itself valid for the rest of its 30 days, so
    anyone who had lifted it off a shared or lost device kept full access.

    Because a token carries no device identity, this signs the account out
    everywhere rather than on this handset alone. That is the honest reading of
    "log me out" when the credential cannot be told apart per device, and it is
    the behaviour someone signing out of a borrowed phone actually wants.

    {"reissue": true} also hands back a token for this session at the new
    version. The device passkey is a keystore copy of this same token, so
    without it signing out would kill the passkey -- whose shortcut only shows
    once signed out. The new token keeps the presented one's `exp`, so logout
    can never become a refresh. A thief gains nothing new: a live token already
    works until that `exp`. Re-issue only adds "sign the others out, keep
    mine", which signs the owner out (noticeable), and the owner's next
    sign-out bumps again and kills the thief's copy. It is only ever minted
    for a token whose version matches the row, never the cached check alone.

    Always 200, even with no or an already-dead token -- a client that cannot
    log out is a client that shows a signed-in screen it cannot leave. (A
    malformed body is a client bug, and FastAPI answers it 422 unrevoked.)
    Exempt from the /api/auth/* rate limit; see AccessGuardMiddleware.
    """
    found = bearer_account(request)
    if not found or found[1] is None:
        return {"status": "ok"}
    # Locked so two logouts presenting one token serialise: the second then
    # sees the first one's bump and gets no re-issue. SQLite ignores it. By
    # the token's account id: the lower-cased address was a case twin's row,
    # so A's logout revoked B and could re-issue A a token for B.
    user = (db.query(User).filter(User.id == found[1])
            .with_for_update().first())
    email = (user.email or "").strip().lower() if user else ""
    if user:
        # The row's version, not the one bearer_email checked: that reads a
        # cache up to _TV_TTL_S behind, so a token revoked on another worker
        # still passes it, and a re-issue built on it would un-revoke it.
        row_tv = int(user.token_version or 0)
        _bump_token_version(db, user)
        db.commit()
        _audit(email, "logout",
               ip=request.client.host if request.client else None,
               severity="info")
        if data is not None and data.reissue:
            raw = request.headers.get("authorization", "")[7:].strip()
            try:
                claims = jwt.decode(raw, JWT_SECRET_KEY,
                                    algorithms=[JWT_ALGORITHM])
            except jwt.PyJWTError:
                claims = {}   # expired since bearer_email read it
            # Minted at row_tv + 1, the version this locked transaction wrote.
            # Re-reading user.token_version after the commit would pick up a
            # revocation that landed since, and hand it a live token.
            if ("exp" in claims
                    and int(claims.get("tv", 0) or 0) == row_tv):
                return {"status": "ok",
                        "token": create_session_token(
                            user.email, row_tv + 1,
                            expires=claims["exp"],
                            amr=claims.get("amr"),
                            auth_time=claims.get("auth_time"),
                            uid=user.id, es=user.email_since)}
    return {"status": "ok"}

@app.post("/api/auth/refresh")
def refresh_session(request: Request, db: Session = Depends(get_db)):
    """Trade a live session token for one with a fresh 30 days.

    Every token used to die exactly 30 days after sign-in, and nothing could
    renew one. The app counts itself signed in while it holds an email, so a
    dead token left every account screen failing for good: between 7 and 9
    October 2026 the three testers who joined on 7 September found Home saying
    "We couldn't reach GoYo" over a working connection, and only reinstalling
    got them back in. The app now swaps its token here once it is a week old,
    so a session ends after 30 days unused, at sign-out, on revocation, or
    SESSION_MAX_DAYS after the sign-in that began it -- not 30 days after
    sign-in. The renewal keeps that sign-in's `auth_time` and never outlives
    it (see "Absolute session limits").

    Only a live token is renewed. Expired, revoked, Suspended, unknown, too
    old, a signup ticket or no token at all is 401, and so is an admin's
    code-signed session: that one is renewed by signing in again. The version
    is the row's, read FOR UPDATE, never bearer_email's 30 s cache -- the same
    rule as logout's re-issue -- or a token revoked on another worker would
    come back to life here.

    Unlike logout this stays behind the /api/auth/* limiter: a 429 costs
    nothing, because the app keeps the token it has and tries again later.
    """
    invalid = HTTPException(status_code=401,
                            detail="Please sign in again to continue")
    if not bearer_email(request):
        raise invalid
    raw = request.headers.get("authorization", "")[7:].strip()
    try:
        claims = jwt.decode(raw, JWT_SECRET_KEY, algorithms=[JWT_ALGORITHM])
    except jwt.PyJWTError:
        raise invalid       # expired since bearer_email read it
    if claims.get("amr") == "otp":
        raise invalid       # an admin's session ends on schedule; the code renews it
    # The token's own `sub`, exactly as it was minted from users.email.
    try:
        user = (db.query(User).filter(User.email == claims.get("sub"))
                .with_for_update().first())
    except Exception:
        raise SessionCheckUnavailable()     # unknown: retry, keep the token
    row_tv = int(user.token_version or 0) if user else None
    # Deleted as well as Suspended: deleting bumps the version, so every token
    # and passkey copy is already refused by the version check -- this is that
    # rule not leaning on it. A refresh never reopens a deleted account, inside
    # its window or out of it; only a sign-in decides that.
    if (user is None or user.status in ("Suspended", "Deleted")
            or int(claims.get("tv", 0) or 0) != row_tv
            or not _token_fits_account(claims, user.id, user.email_since)):
        raise invalid
    # Passes on how the session signed in and when; never grants either (see
    # create_session_token). A token from before `auth_time` existed starts its clock here.
    token = create_session_token(user.email, row_tv, amr=claims.get("amr"),
                                 auth_time=claims.get("auth_time"),
                                 uid=user.id, es=user.email_since)
    db.commit()     # releases the row lock; nothing was written
    return {"token": token}

# ── Admin login-email change: both mailboxes, never a session alone ──────────
# PUT /api/admin/login-email used to switch the address the moment any
# code-signed dashboard session asked, and hand back a token for the new one.
# Nobody had to hold either mailbox, so a few minutes with somebody's session --
# an unlocked laptop, a token lifted from localStorage -- moved the login to a
# mailbox of the taker's choosing and kept them in after the stolen 12-hour
# session ended, while the owner's login quietly stopped receiving codes
# (owner's security report, 2026-11-20). Now it takes three steps:
#   start           a code to the CURRENT address (which names the requested one)
#   verify-current  that code -> a second code to the NEW address
#   confirm         that code -> the switch, every session ended, no token back
# Nothing changes until the last step, so the current address keeps signing in.
#
# Wrong codes are 400, never 401: the panel signs itself out on any 401 from
# /api/admin/*, and a typo must not end the session. Codes reuse the login
# code's hashing, lifetime, per-code attempts and the hour-long lock -- the lock
# on its own key, so guesses here neither lock the sign-in nor are reset by it.
from html import escape as _html_escape

# An address that cannot be taken is ADDRESS_UNAVAILABLE (409), as on every
# path that takes one.

# The final step is switched off for now (owner decision 2026-11-21). A rename
# moves users.email and the login codes, but trips, the wallet, Connect data and
# the rest stay keyed to the old address, and an account that later registers
# that address would inherit them. Until those rows are keyed to the account id
# and follow a rename, confirm answers 409 before it writes anything. The work
# that re-keys them lifts this by setting it to True.
ADMIN_EMAIL_RENAME_ENABLED = True     # still gated: account_cutover_status
_EMAIL_RENAME_OFF = "Changing the login email is temporarily unavailable"
_EMAIL_CHANGE_BAD_CODE = "That code is wrong or has expired. Start again if it keeps failing."
_EMAIL_CHANGE_LOCKED = "Too many wrong codes. Try again in an hour."

class AdminEmailStartSchema(BaseModel):
    new_email: str

class AdminEmailCodeSchema(BaseModel):
    new_email: str
    code: str

def _email_change_secret(row: "AdminEmailChange", code: str) -> str:
    """What gets hashed: the code bound to its admin, both addresses and the step.
    A code therefore proves only the step of the change it was mailed for -- not
    another change, not the other mailbox's step, not another admin's.

    Digested first: bcrypt reads at most 72 bytes and the installed one raises
    past that, so two long addresses made start a 500. A SHA-256 hex digest is
    always 64 bytes and keeps every part of the binding; bcrypt still does the
    slow, salted hashing of what is, underneath, a six-digit code."""
    bound = f"{row.user_id}|{row.old_email}|{row.new_email}|{row.stage}|{code}"
    return hashlib.sha256(bound.encode("utf-8")).hexdigest()

def _email_change_lock_key(user_id: int) -> str:
    return f"email-change:{user_id}"

def _email_change_admin(db: Session, actor: str) -> "User":
    user = db.query(User).filter(User.email == actor).first()
    if not user or user.role != "Admin":
        raise HTTPException(status_code=403, detail="Admins only")
    return user

def _address_taken(db: Session, email: str, user_id: int) -> bool:
    # Any account but this one, whatever its role or status: one answer for all,
    # so the refusal names nobody.
    return db.query(User).filter(func.lower(User.email) == email,
                                 User.id != user_id).first() is not None

def _issue_email_change_code(row: "AdminEmailChange", now: datetime) -> str:
    """A fresh code for the row's current stage. The previous code dies with the
    hash it replaces, and the new one gets its own five tries."""
    code = f"{secrets.randbelow(1_000_000):06d}"
    row.code_hash = get_password_hash(_email_change_secret(row, code))
    row.expires_at = (now + timedelta(minutes=LOGIN_CODE_TTL_MIN)).isoformat()
    row.attempts = 0
    return code

def _mail_email_change_code(to: str, subject: str, intro: str, code: str) -> None:
    html = (
        "<div style='font-family:system-ui,Arial,sans-serif;max-width:440px'>"
        f"<p>{intro}</p>"
        f"<p style='font-size:30px;font-weight:800;letter-spacing:6px;"
        f"color:#0f766e'>{code}</p>"
        f"<p style='color:#555'>It expires in {LOGIN_CODE_TTL_MIN} minutes. "
        "If you didn't ask for this, don't share the code with anyone: someone "
        "may have access to your GoYo admin session. Use Log out everywhere in "
        "Settings, then sign in again.</p></div>"
    )
    if not send_email(to, subject, html):
        # The login code's rule: a code reaches the log only with no provider at
        # all, never because a real send failed.
        if not RESEND_API_KEY:
            print(f"[email-change] {to} -> {code}  (no mail provider; dev fallback)")
        else:
            print("[email-change] send failed; code withheld from logs")

def _pending_email_change(db: Session, user: "User", new_email: str,
                          stage: str) -> "AdminEmailChange":
    """The caller's pending change at `stage` for `new_email`, row-locked. A
    missing, mismatched, expired or used-up change is the same 400 as a wrong
    code, and an expired or used-up one is deleted."""
    if _code_locked(_email_change_lock_key(user.id)):
        raise HTTPException(status_code=429, detail=_EMAIL_CHANGE_LOCKED)
    bad = HTTPException(status_code=400, detail=_EMAIL_CHANGE_BAD_CODE)
    row = (db.query(AdminEmailChange)
           .filter(AdminEmailChange.user_id == user.id)
           .with_for_update().first())
    if (row is None or row.stage != stage or row.old_email != user.email
            or row.new_email != (new_email or "").strip().lower()):
        raise bad
    try:
        expired = datetime.utcnow() > datetime.fromisoformat(row.expires_at)
    except (TypeError, ValueError):
        expired = True
    if expired or (row.attempts or 0) >= LOGIN_CODE_MAX_ATTEMPTS:
        db.delete(row)
        db.commit()
        raise bad
    return row

def _check_email_change_code(db: Session, user: "User", row: "AdminEmailChange",
                             code: str, ip: Optional[str]) -> None:
    if verify_password(_email_change_secret(row, (code or "").strip()),
                       row.code_hash or ""):
        return
    row.attempts = (row.attempts or 0) + 1
    stage = row.stage
    db.commit()
    _audit(user.email, "admin_email_change_failed", target=row.new_email,
           detail=f"wrong code for the {stage} address", ip=ip,
           severity="warning")
    if _note_code_failure(_email_change_lock_key(user.id)):
        # Once, as the lock begins: a session is guessing at the owner's mailbox.
        _audit(user.email, "admin_email_change_locked", target=row.new_email,
               ip=ip, severity="critical")
    raise HTTPException(status_code=400, detail=_EMAIL_CHANGE_BAD_CODE)

@app.post("/api/admin/login-email/start")
def start_admin_email_change(data: AdminEmailStartSchema, request: Request,
                             actor: str = Depends(admin_actor),
                             db: Session = Depends(get_db)):
    """Step 1: mail a code to the CURRENT address, naming the requested one.
    Replaces any pending change of this admin's and changes nothing else.

    An address that cannot be taken (another account holds it, rows are still
    filed under it, ...) is refused here, and again at the last step against a
    race, with the generic 409 whatever the reason; nothing is mailed to it."""
    ip = request.client.host if request.client else None
    user = _email_change_admin(db, actor)
    lock_key = _email_change_lock_key(user.id)
    if _code_locked(lock_key):
        # First, or restarting would hand out fresh guesses -- and the in-use
        # check below would answer questions for free.
        raise HTTPException(status_code=429, detail=_EMAIL_CHANGE_LOCKED)
    # The shared validator (shape and the 254-character cap): this becomes the
    # account's sign-in address and a mail recipient, so "a@b.c, x@y.z" or a
    # 10 kB string must not get through.
    try:
        new_email = validate_email_format(data.new_email)
    except HTTPException:
        raise HTTPException(status_code=400, detail="Enter a valid email address")
    if new_email == (user.email or "").strip().lower():
        raise HTTPException(status_code=400,
                            detail="That is already your sign-in address")
    # Everything the last step checks, not just another account: an address
    # with rows still filed under it used to get both codes mailed and fail
    # only at confirm. No lock here; confirm checks again under it.
    blockers = _address_blockers(db, new_email, acquirer_id=user.id)
    if blockers:
        # Counted like a wrong code and audited, so a session cannot use this
        # as a silent, unlimited "is this address tied up?" oracle.
        _audit(user.email, "admin_email_change_refused", target=new_email,
               detail="address unavailable: " + ",".join(blockers), ip=ip,
               severity="warning")
        if _note_code_failure(lock_key):
            _audit(user.email, "admin_email_change_locked", target=new_email,
                   ip=ip, severity="critical")
        raise HTTPException(status_code=409, detail=ADDRESS_UNAVAILABLE)
    now = datetime.utcnow()
    pending = (db.query(AdminEmailChange)
               .filter(AdminEmailChange.user_id == user.id)
               .with_for_update().first())
    if pending and pending.created_at:
        try:
            too_soon = (now - datetime.fromisoformat(pending.created_at)
                        ).total_seconds() < LOGIN_CODE_COOLDOWN_S
        except ValueError:
            too_soon = False
        if too_soon:
            raise HTTPException(status_code=429,
                                detail="Wait a minute before asking for another code")
    (db.query(AdminEmailChange)
       .filter(AdminEmailChange.user_id == user.id)
       .delete(synchronize_session=False))
    row = AdminEmailChange(user_id=user.id, old_email=user.email,
                           new_email=new_email, stage="current",
                           created_at=now.isoformat())
    code = _issue_email_change_code(row, now)
    db.add(row)
    try:
        db.commit()
    except IntegrityError:
        # Another start for this admin committed first (user_id is unique).
        db.rollback()
        raise HTTPException(status_code=429,
                            detail="Wait a minute before asking for another code")
    _mail_email_change_code(
        user.email, "Confirm your GoYo admin sign-in change",
        "Someone signed in to your GoYo admin account asked to move its "
        f"sign-in to <b>{_html_escape(new_email)}</b>. Nothing changes unless "
        "this code is entered in the dashboard:", code)
    _audit(user.email, "admin_email_change_requested", target=new_email,
           ip=ip, severity="warning")
    return {"status": "code_sent", "stage": "current", "new_email": new_email,
            "expires_in_minutes": LOGIN_CODE_TTL_MIN}

@app.post("/api/admin/login-email/verify-current")
def verify_admin_email_change_current(data: AdminEmailCodeSchema,
                                      request: Request,
                                      actor: str = Depends(admin_actor),
                                      db: Session = Depends(get_db)):
    """Step 2: the current mailbox's code. On success that code is spent and a
    separate one goes to the NEW address."""
    ip = request.client.host if request.client else None
    user = _email_change_admin(db, actor)
    row = _pending_email_change(db, user, data.new_email, "current")
    _check_email_change_code(db, user, row, data.code, ip)
    row.stage = "new"
    code = _issue_email_change_code(row, datetime.utcnow())
    new_email = row.new_email
    db.commit()
    _mail_email_change_code(
        new_email, "Confirm your new GoYo admin sign-in address",
        "Enter this code in the GoYo dashboard to make this address your "
        "admin sign-in:", code)
    _audit(user.email, "admin_email_change_current_verified",
           target=new_email, ip=ip, severity="info")
    return {"status": "code_sent", "stage": "new", "new_email": new_email,
            "expires_in_minutes": LOGIN_CODE_TTL_MIN}

@app.post("/api/admin/login-email/confirm")
def confirm_admin_email_change(data: AdminEmailCodeSchema, request: Request,
                               actor: str = Depends(admin_actor),
                               db: Session = Depends(get_db)):
    """Step 3: the new mailbox's code. In one commit: switch the address, end
    every session the account holds (this one too), burn every outstanding
    sign-in code for both addresses and the pending change. Then tell the old
    address. Returns NO token: the admin signs in again at the new address."""
    ip = request.client.host if request.client else None
    user = _email_change_admin(db, actor)
    if not ADMIN_EMAIL_RENAME_ENABLED or not account_cutover_status(db)["ok"]:
        # Before the pending row is read: that read can delete an expired one,
        # and checking the code would spend an attempt. The cutover gate keeps
        # this off until every row is owned by an account, not an address.
        raise HTTPException(status_code=409, detail=_EMAIL_RENAME_OFF)
    row = _pending_email_change(db, user, data.new_email, "new")
    _check_email_change_code(db, user, row, data.code, ip)
    old_email, new_email = user.email, row.new_email
    if _address_taken(db, new_email, user.id):
        db.delete(row)                   # it can never go through now
        db.commit()
        raise _acquisition_held(db, new_email, ["held"], "rename: ")
    # All of it inside the try: the unique index on users.email can fire at any
    # autoflush after the address is set, not only at the commit.
    try:
        # Addresses first (exclusive), then the account row: the order every
        # writer takes them in.
        _move_account_email(db, user, old_email, new_email)
        user = (db.query(User).filter(User.id == user.id)
                .with_for_update().first())
        (db.query(LoginCode)
           .filter(func.lower(LoginCode.email).in_(
               ((old_email or "").strip().lower(), new_email)))
           .delete(synchronize_session=False))
        (db.query(AdminEmailChange)
           .filter(AdminEmailChange.user_id == user.id)
           .delete(synchronize_session=False))
        _bump_token_version(db, user)    # every token of the account dies
        user.email = new_email
        db.commit()
    except IntegrityError:
        # Taken between the check and the write. _acquisition_held rolls back.
        raise _acquisition_held(db, new_email, ["integrity"], "rename: ")
    # _bump_token_version dropped the old address's cached version; a stale one
    # for the new address could only be another account's, but drop it anyway.
    _TOKEN_VERSIONS.pop(new_email, None)
    _CODE_FAILURES.pop(_email_change_lock_key(user.id), None)
    _audit(new_email, "admin_login_email_changed", target=new_email,
           detail=f"{old_email} -> {new_email}; every session signed out",
           ip=ip, severity="warning")
    notice = (
        "<div style='font-family:system-ui,Arial,sans-serif;max-width:440px'>"
        "<p>The sign-in address of your GoYo admin account was changed to "
        f"<b>{_html_escape(new_email)}</b>. Sign-in codes now go there, and "
        "every session of the account was signed out.</p>"
        "<p style='color:#555'>If you didn't make this change, contact the GoYo "
        "team straight away.</p></div>")
    if not send_email(old_email, "Your GoYo admin sign-in address was changed",
                      notice):
        print("[email-change] could not notify the previous address")
    return {"status": "ok", "email": new_email, "signed_out": True}

def _require_verified_email(claims: dict, provider: str) -> None:
    """401 unless the provider says it verified the address in the token.

    Both providers send the claim as a boolean or as the string "true"/"false"
    (Apple's is a string). A token without it says nothing about the address, so
    it is refused rather than waved through: Google's check was `is False`,
    which let a missing claim pass, and Apple's was never read (audit
    2026-10-31, finding 22). A sign-in wrongly refused costs one retry; one
    wrongly accepted binds a stranger's address to an account."""
    if claims.get("email_verified") not in (True, "true"):
        raise HTTPException(status_code=401,
                            detail=f"{provider} email is not verified")

def _oauth_result(db: Session, provider: str, email: Optional[str],
                  name: Optional[str], picture: Optional[str]) -> AuthResponse:
    """Shared tail of both social sign-ins: log an existing traveller straight
    in, or hand a brand-new one a signup ticket for the sign-up flow."""
    email = (email or "").strip().lower()
    user = _find_oauth_user(db, email, picture)
    if user:
        return AuthResponse(status="ok",
                            session_token=create_session_token(
                                user.email, user.token_version,
                                uid=user.id, es=user.email_since),
                            user=UserSchema.from_orm(user))
    parts = sanitize_text(name or "").split()
    return AuthResponse(
        status="signup_required",
        signup_ticket=create_signup_ticket(email, provider, name, picture),
        email=email,
        suggested_first_name=(parts[0] if parts else None),
        suggested_last_name=(" ".join(parts[1:]) if len(parts) > 1 else None),
    )

@app.post("/api/auth/google", response_model=AuthResponse)
def auth_google(req: GoogleAuthRequest, db: Session = Depends(get_db)):
    """Verify a Google ID token. Existing account → session token; new email →
    signup ticket (the account is created at the end of the sign-up flow)."""
    info = _verify_google_token(req.id_token)
    _require_verified_email(info, "Google")
    return _oauth_result(db, "google", info.get("email"), info.get("name"),
                         info.get("picture"))

@app.post("/api/auth/apple", response_model=AuthResponse)
def auth_apple(req: AppleAuthRequest, db: Session = Depends(get_db)):
    """Verify an Apple identity token. Existing account → session token; new
    email → signup ticket."""
    claims = _verify_apple_token(req.identity_token)
    _require_verified_email(claims, "Apple")
    # Apple only sends the name on the very first authorization, via the client.
    name = " ".join(p for p in [req.given_name, req.family_name] if p) or None
    return _oauth_result(db, "apple", claims.get("email"), name, None)

# ── Sign-up: confirm the email, collect the basics, create the account ───────
SIGNUP_MIN_AGE = 13          # the Terms' minimum; Connect is 18+ (CONNECT_MIN_AGE)
SIGNUP_GENDERS = ("male", "female", "other")

def _checked_adult_dob(raw: str) -> str:
    """A date of birth (YYYY-MM-DD) that is not in the future, makes the person at
    least SIGNUP_MIN_AGE and no more than 120; the 400 to send otherwise. One rule
    for sign-up and for a later change of the date: the gate used to be enforced
    only at sign-up, so an account could be made and then say it was born last year
    (audit 2026-10-31, finding 28). The minimum was 18 until 2026-11-06."""
    dob = validate_date_str(raw, "Date of birth")
    birth = datetime.strptime(dob, "%Y-%m-%d")
    today = datetime.now()
    age = today.year - birth.year - ((today.month, today.day) < (birth.month, birth.day))
    if birth > today:
        raise HTTPException(status_code=400, detail="Date of birth can't be in the future")
    if age < SIGNUP_MIN_AGE:
        raise HTTPException(
            status_code=400,
            detail=f"You must be at least {SIGNUP_MIN_AGE} to use GoYo")
    if age > 120:
        raise HTTPException(status_code=400, detail="Enter a valid date of birth")
    return dob

class SignupCodeRequest(BaseModel):
    signup_ticket: str

class SignupCompleteRequest(BaseModel):
    signup_ticket: str
    code: str
    first_name: str
    last_name: str
    dob: str                       # YYYY-MM-DD
    gender: str                    # male | female | other
    referral_code: Optional[str] = None

def _signup_code_email_html(code: str) -> str:
    return (
        "<div style=\"font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',"
        "Roboto,Arial,sans-serif;background:#f5f7f9;padding:32px 16px\">"
        "<div style='max-width:440px;margin:0 auto;background:#ffffff;"
        "border-radius:18px;padding:32px 28px;border:1px solid #e6ebef'>"
        "<p style='margin:0 0 6px;font-size:20px;font-weight:800;color:#0B1E33;"
        "letter-spacing:-0.4px'>GoYo</p>"
        "<p style='margin:0 0 22px;font-size:13px;color:#6b7a88'>"
        "Confirm your email to finish creating your account.</p>"
        f"<p style='margin:0;font-size:34px;font-weight:800;letter-spacing:10px;"
        f"color:#0f766e'>{code}</p>"
        f"<p style='margin:18px 0 0;font-size:13px;color:#6b7a88;line-height:1.5'>"
        f"This code expires in {LOGIN_CODE_TTL_MIN} minutes. If you didn't try to "
        "sign up for GoYo, you can safely ignore this email — no account will be "
        "created.</p>"
        "<p style='margin:22px 0 0;font-size:12px;color:#93a1ad'>— The GoYo Team</p>"
        "</div></div>"
    )

def _issue_signup_code(db: Session, email: str) -> None:
    """Mail a fresh 6-digit confirmation code, honouring the resend cooldown."""
    now = datetime.utcnow()
    recent = (db.query(LoginCode)
              .filter(LoginCode.email == email, LoginCode.purpose == "signup")
              .order_by(LoginCode.id.desc()).first())
    if recent and recent.created_at:
        try:
            if (now - datetime.fromisoformat(recent.created_at)).total_seconds() \
                    < LOGIN_CODE_COOLDOWN_S:
                return           # within cooldown: pretend we sent another
        except ValueError:
            pass

    code = f"{secrets.randbelow(1_000_000):06d}"
    (db.query(LoginCode)
       .filter(LoginCode.email == email, LoginCode.purpose == "signup").delete())
    db.add(LoginCode(
        email=email, code_hash=get_password_hash(code),
        expires_at=(now + timedelta(minutes=LOGIN_CODE_TTL_MIN)).isoformat(),
        attempts=0, created_at=now.isoformat(), purpose="signup"))
    db.commit()

    if not send_email(email, "Your GoYo confirmation code",
                      _signup_code_email_html(code), sender=SIGNUP_FROM):
        # See the admin path above: only a missing provider is a dev fallback.
        if not RESEND_API_KEY:
            print(f"[signup-code] {email} -> {code}  (no mail provider; dev fallback)")
        else:
            print(f"[signup-code] send failed for {email}; code withheld from logs")

@app.post("/api/auth/signup/send-code")
def signup_send_code(req: SignupCodeRequest, db: Session = Depends(get_db)):
    """Email the confirmation code for an in-progress sign-up. The address is
    read from the signed ticket, so this can't be used to mail anyone else."""
    claims = decode_signup_ticket(req.signup_ticket)
    email = claims["sub"]
    # Someone finished signing up on another device in the meantime.
    if db.query(User).filter(User.email == email).first():
        return {"status": "already_registered",
                "message": "That account already exists — sign in instead."}
    # Nothing is mailed for a sign-up the last step would refuse. No oracle:
    # the ticket proves the caller's provider verified this mailbox.
    blockers = _address_blockers(db, email)
    if blockers:
        raise _acquisition_held(db, email, blockers, "signup code: ")
    _issue_signup_code(db, email)
    return {"status": "sent", "email": email,
            "expires_in_minutes": LOGIN_CODE_TTL_MIN,
            "resend_after_seconds": LOGIN_CODE_COOLDOWN_S}

@app.post("/api/auth/signup/complete", response_model=AuthResponse)
def signup_complete(req: SignupCompleteRequest, request: Request,
                    db: Session = Depends(get_db)):
    """Check the mailed code, then create the account with the details the
    traveller entered and return a session token."""
    claims = decode_signup_ticket(req.signup_ticket)
    email = claims["sub"]
    ip = request.client.host if request.client else None

    # Raced with another device? Just sign them in.
    existing = db.query(User).filter(User.email == email).first()
    if existing:
        # Not if the address changed hands after the ticket was minted: then it
        # was an earlier holder's. (A second device finishing the same signup
        # has an older ticket than the account too, and is let in.)
        released = (db.query(AddressEvent.at)
                    .filter(AddressEvent.address == (email or "").strip().lower(),
                            AddressEvent.kind == "released")
                    .order_by(AddressEvent.at.desc()).first())
        if released is not None and int(claims.get("iat") or 0) < (released[0] or 0):
            raise HTTPException(
                status_code=401,
                detail="Your sign-up session expired — please start again")
        if existing.status == "Suspended":
            raise HTTPException(status_code=403, detail="Account is suspended")
        # A deleted account past its restore deadline is erased here, and the
        # sign-up below goes ahead as for anyone new. (Its mailed code went
        # with the erase, so that request gets the ordinary "Invalid or
        # expired code" and a resend works; reaching this at all needs the
        # deadline to pass during one 30-minute sign-up ticket.)
        if _reactivate_on_signin(db, existing) != "erased":
            return AuthResponse(status="ok",
                                session_token=create_session_token(
                                    existing.email, existing.token_version,
                                    uid=existing.id, es=existing.email_since),
                                user=UserSchema.from_orm(existing))

    # Details first, so a valid code is never burned on a bad form.
    first_name = sanitize_text(req.first_name or "").strip()[:40]
    last_name = sanitize_text(req.last_name or "").strip()[:40]
    if len(first_name) < 2 or len(last_name) < 1:
        raise HTTPException(status_code=400,
                            detail="Enter your first and last name")
    dob = _checked_adult_dob(req.dob)
    gender = sanitize_text(req.gender or "").strip().lower()
    if gender not in SIGNUP_GENDERS:
        raise HTTPException(status_code=400, detail="Select your gender")

    invalid = HTTPException(status_code=401, detail="Invalid or expired code")
    rec = (db.query(LoginCode)
           .filter(LoginCode.email == email, LoginCode.purpose == "signup")
           .order_by(LoginCode.id.desc()).first())
    if not rec:
        raise invalid
    try:
        expired = datetime.utcnow() > datetime.fromisoformat(rec.expires_at)
    except ValueError:
        expired = True
    if expired or (rec.attempts or 0) >= LOGIN_CODE_MAX_ATTEMPTS:
        db.delete(rec); db.commit()
        raise invalid
    if not verify_password((req.code or "").strip(), rec.code_hash):
        rec.attempts = (rec.attempts or 0) + 1
        db.commit()
        raise invalid

    # Verified — burn every code for this address and create the account, in
    # one commit: a refused address (_claim_address rolls back) keeps its code.
    (db.query(LoginCode)
       .filter(LoginCode.email == email, LoginCode.purpose == "signup").delete())
    user = _create_oauth_user(
        db, email, first_name, last_name, dob, gender,
        picture=claims.get("picture") or None,
        referral_code=req.referral_code)
    _audit(email, "signup_completed", detail=claims.get("provider"),
           ip=ip, severity="info")
    return AuthResponse(status="ok",
                        session_token=create_session_token(
                            user.email, user.token_version,
                            uid=user.id, es=user.email_since),
                        user=UserSchema.from_orm(user))

# Admin Upload Endpoint
@app.post("/api/admin/upload")
def upload_file(file: UploadFile = File(...),
                actor: str = Depends(admin_actor)):
    """Store an image under a random name and return its /uploads/<key> URL.

    Audited like every other admin write (audit 2026-11-07, A8). This is the
    one admin route that puts bytes of the admin's choosing on a public CDN,
    under a URL that never expires, and it recorded nothing at all: not who,
    not when, not what. The row carries the stored key, so a picture that
    should not be there leads back to the session that put it there.
    """
    # Random name + content sniffing — the client filename is never used.
    url = save_upload_image(file)
    _audit(actor, "admin_upload", target=url)
    return {"url": url}

# Admin-only view of the coin economy (the app has no coins API):
# the global vault balance + every traveller's wallet, ranked by coins.
@app.get("/api/admin/coins")
def admin_list_coins(page: int = 0, page_size: int = 50, q: str = "",
                     db: Session = Depends(get_db)):
    """The vault, and one page of wallets. Page 0 is every wallet, for a dashboard
    loaded before pages existed. The totals are always over every wallet."""
    users = db.query(User.id, User.user_name, User.email, User.role, User.status).all()
    rows = {r.user_id: r for r in db.query(UserCoin).filter(
        UserCoin.owner_state == account_ownership.OWNED).all()}
    out = []
    awaiting = 0
    for u in users:
        if u.role == "Admin" or u.email == ADMIN_EMAIL:
            continue  # admin accounts hold no wallet
        row = rows.get(u.id)
        coins = (row.coins or 0) if row else 0
        is_awaiting = bool(row.awaiting_coins) if row else False
        if is_awaiting:
            awaiting += 1
        out.append({
            "user_name": u.user_name,
            "email": u.email,
            "coins": coins,                                  # wallet balance
            "level": (row.paid_levels or 0) if row else 0,   # levels paid out
            "status": u.status,
            "awaiting_coins": is_awaiting,                   # pending payout
            # Broken seal = someone edited the balance outside the app.
            "verified": _coin_row_verified(row) if row else True,
            "updated_at": row.updated_at if row else None,
        })
    out.sort(key=lambda x: (-x["coins"], x["user_name"] or ""))
    for rank, item in enumerate(out, start=1):
        item["rank"] = rank
    in_wallets = sum(x["coins"] for x in out)
    tampered = sum(not x["verified"] for x in out)
    term = q.strip().lower()
    if term:
        out = [x for x in out if term in (x["user_name"] or "").lower()
               or term in (x["email"] or "").lower()]
    total = len(out)
    if page > 0:
        page_size = max(1, min(page_size, 100))
        out = out[(page - 1) * page_size:page * page_size]

    v = _get_vault(db)
    return {
        "coins": out,
        "total": total,                         # wallets matching the search
        "in_wallets": in_wallets,
        "tampered": tampered,
        "vault": v.coins or 0,                  # available in the main vault
        "total_minted": v.total_minted or 0,    # lifetime supply
        "vault_verified": _vault_verified(v),
        "awaiting_count": awaiting,             # travellers with pending payouts
        "signup_grant": SIGNUP_COIN_GRANT,
    }

# Admin API Endpoints
@app.get("/api/admin/stats")
def get_stats(db: Session = Depends(get_db)):
    total_users = db.query(User).count()
    active_users = db.query(User).filter(User.status == 'Active').count()
    pending_deletions = db.query(DeletionRequest).filter(DeletionRequest.status == 'Pending').count()
    total_places = db.query(Place).count()
    total_destinations = db.query(Destination).count()
    active_highlights = db.query(Highlight).filter(Highlight.active == True).count()
    total_highlights = db.query(Highlight).count()
    total_categories = db.query(Category).count()
    recent_users = db.query(User).order_by(User.id.desc()).limit(5).all()

    # Live presence: emails holding an open WebSocket right now, and users
    # seen (login event) in the last 24h. online_now excludes stale rows.
    online_emails = set(_connect_ws.online_emails)
    online_now = (db.query(User).filter(User.email.in_(online_emails)).count()
                  if online_emails else 0)
    cutoff_24h = (datetime.now() - timedelta(hours=24)).isoformat()
    active_24h = (db.query(LoginEvent.user_email)
                  .filter(LoginEvent.created_at >= cutoff_24h,
                          _not_quarantined(LoginEvent))
                  .distinct().count())

    # 14-day daily-active trend behind the dashboard's sparkline. Distinct
    # users per day, counted exactly the way the analytics endpoint builds
    # dau_by_day, so the two screens can never report different numbers for
    # the same day. Unlike that one this filters to the window in SQL: the
    # dashboard polls every 15s and must not scan the whole login table.
    now = datetime.now()
    days = [(now - timedelta(days=i)).strftime("%Y-%m-%d") for i in range(13, -1, -1)]
    cutoff_14d = (now - timedelta(days=14)).isoformat()
    seen_by_day = {}
    for email, ts in (db.query(LoginEvent.user_email, LoginEvent.created_at)
                      .filter(LoginEvent.created_at >= cutoff_14d,
                              _not_quarantined(LoginEvent)).all()):
        if ts and len(ts) >= 10:
            seen_by_day.setdefault(ts[:10], set()).add(email)
    active_by_day = [{"date": d, "count": len(seen_by_day.get(d, set()))} for d in days]

    return {
        "stats": [
            {"label": "Online Now", "value": str(online_now)},
            {"label": "Total Users", "value": str(total_users)},
            {"label": "Map Locations", "value": str(total_places)},
            {"label": "Pending Deletions", "value": str(pending_deletions)},
        ],
        "overview": {
            "active_users": active_users,
            "total_users": total_users,
            "online_now": online_now,
            "active_24h": active_24h,
            "active_highlights": active_highlights,
            "total_highlights": total_highlights,
            "total_categories": total_categories,
            "total_destinations": total_destinations,
        },
        "active_by_day": active_by_day,
        # Exactly the columns the dashboard's "recent users" table renders.
        # This used to return the raw ORM rows, which FastAPI serialised whole
        # — bcrypt password hashes, phone numbers, addresses, dates of birth
        # and referral codes all went to the browser. Anyone who got a
        # dashboard session (or found an XSS in it) walked away with hashes to
        # crack offline. Add a field here only when the UI actually shows it.
        "recentUsers": [
            {
                "id": u.id,
                "user_name": u.user_name,
                "email": u.email,
                "role": u.role,
                "status": u.status,
                "joined": u.joined,
            }
            for u in recent_users
        ],
    }

def _count_by_day(db: Session, column, days) -> dict:
    """How many of `column`'s timestamps fall on each day since `days[0]`.
    "YYYY-MM-DD" sorts before any timestamp on that day, so it is kept whole."""
    day = func.substr(column, 1, 10)
    return dict(db.query(day, func.count()).filter(column >= days[0]).group_by(day).all())

@app.get("/api/admin/analytics")
def get_analytics(db: Session = Depends(get_db)):
    """Aggregated real usage/engagement/health for the daily report — every
    number is derived from stored data (no estimates)."""
    now = datetime.now()
    days = [(now - timedelta(days=i)).strftime("%Y-%m-%d") for i in range(13, -1, -1)]
    today = now.strftime("%Y-%m-%d")

    # ── Usage & engagement (from ISO-timestamped events) ──
    # Counted by the database, and only for the fortnight shown: the page asks
    # every 20 s, and these tables only grow.
    sessions = _count_by_day(db, LoginEvent.created_at, days)
    visits = _count_by_day(db, PlaceVisit.visited_at, days)
    sessions_by_day = [{"date": d, "count": sessions.get(d, 0)} for d in days]
    visits_by_day = [{"date": d, "count": visits.get(d, 0)} for d in days]
    dau = {}
    for email, day in (db.query(LoginEvent.user_email,
                                func.substr(LoginEvent.created_at, 1, 10))
                       .filter(_not_quarantined(LoginEvent),
                               LoginEvent.created_at >= days[0])
                       .distinct().all()):
        dau.setdefault(day, set()).add(email)
    dau_by_day = [{"date": d, "count": len(dau.get(d, set()))} for d in days]
    # Active installs, counted by install rather than account: DAU above only
    # sees people who signed in, so a tester who browses as a guest is
    # invisible there but still cold-starts the app and sends app_start here.
    # Installs with telemetry switched off send nothing, so this is a floor,
    # not a census. The cutoff is a bare date: "YYYY-MM-DD" sorts before any
    # ISO timestamp on that day, so the oldest day is kept whole.
    # Distinct (day, install) pairs come back from SQL rather than every row:
    # each API call is a telemetry row, so the raw fortnight is large.
    installs: dict = {}
    for day, iid in (db.query(func.substr(TelemetryEvent.created_at, 1, 10),
                              TelemetryEvent.install_id)
                     .filter(TelemetryEvent.created_at >= days[0],
                             TelemetryEvent.debug == False,
                             TelemetryEvent.install_id.isnot(None),
                             TelemetryEvent.install_id != "")
                     .distinct().all()):
        installs.setdefault(day, set()).add(iid)
    active_installs_by_day = [{"date": d, "count": len(installs.get(d, set()))}
                              for d in days]

    # ── Categorical breakdowns (pies) ──
    def pie(column, query=None):
        rows = (query or db.query(column)).with_entities(column, func.count()).group_by(column)
        # Largest first; ties by name, so slices never swap between refreshes.
        return [{"label": k or "—", "value": v}
                for k, v in sorted(rows.all(), key=lambda kv: (-kv[1], kv[0] or ""))]
    users_by_role = pie(User.role)
    users_by_status = pie(User.status)
    places_by_status = pie(Place.status)
    places_by_category = pie(Category.name, db.query(Category).join(Category.places))
    devices = pie(LoginEvent.device_name)[:6]

    # ── Issues reported (real user-submitted signals) ──
    reports = (db.query(ConnectReport)
               .order_by(ConnectReport.id.desc()).limit(20).all())
    issues = [{"reporter": r.reporter_email, "reported": r.reported_email,
               "reason": r.reason, "date": r.created_at, "status": r.status,
               "source": "Connect"}
              for r in reports]
    # Offline-mesh reports land in the same table for the admin: the subject is
    # a node id + nickname rather than an account, and the reported message is
    # attached because the server never saw it travel.
    mesh_reports = (db.query(MeshReport)
                    .order_by(MeshReport.id.desc()).limit(20).all())
    issues += [{"reporter": r.reporter_email,
                "reported": f"{r.peer_name} ({r.node_id[:8]}…)",
                "reason": (f"{r.reason} — “{r.message_text}”"
                           if r.message_text else r.reason),
                "date": r.captured_at, "status": r.status,
                "source": "Offline Nearby"}
               for r in mesh_reports]
    issues.sort(key=lambda i: i["date"] or "", reverse=True)

    # ── Connect activity ──
    connect = {
        "profiles": db.query(ConnectProfile).count(),
        "matches": db.query(ConnectMatch).count(),
        "messages": db.query(ConnectMessage).count(),
        "reports": db.query(ConnectReport).count(),
        "mesh_reports": db.query(MeshReport).filter(
            MeshReport.status == "Pending").count(),
    }

    # ── Swiping behaviour (last 7 days) ──
    # Two people can send the same number of likes and mean completely
    # different things by them. These are the signals that tell them apart:
    # how much of the deck someone likes, and whether the profile was on
    # screen long enough to have been read. Reported, not acted on — a fast
    # swiper is not necessarily abusive, and auto-penalising on this would
    # quietly punish decisive people.
    # Swipe timestamps are written by _now_str() as "YYYY-MM-DD HH:MM:SS", not
    # ISO — comparing against an ISO string would sort wrong at the boundary
    # (a space sorts before "T") and quietly drop the most recent day.
    swipe_cutoff = (now - timedelta(days=7)).strftime("%Y-%m-%d %H:%M:%S")
    recent_swipes = (db.query(SwipeAction)
                     .filter(SwipeAction.created_at >= swipe_cutoff).all())
    by_user: dict = {}
    for sw in recent_swipes:
        u = by_user.setdefault(sw.swiper_email,
                               {"likes": 0, "passes": 0, "dwells": []})
        if sw.action in ("like", "star"):
            u["likes"] += 1
        else:
            u["passes"] += 1
        if sw.dwell_ms:
            u["dwells"].append(sw.dwell_ms)
    behaviour = []
    for email, u in by_user.items():
        total = u["likes"] + u["passes"]
        if total < 5:
            continue          # too little to say anything about
        dwells = sorted(u["dwells"])
        median = dwells[len(dwells) // 2] if dwells else None
        like_rate = round(100.0 * u["likes"] / total)
        behaviour.append({
            "user": email,
            "swipes": total,
            "like_rate": like_rate,
            "median_dwell_ms": median,
            # Likes almost everything, almost instantly: the shape of someone
            # working through the deck rather than looking at it.
            "indiscriminate": like_rate >= 90 and median is not None
                              and median < CONSIDERED_DWELL_MS,
        })
    behaviour.sort(key=lambda b: (not b["indiscriminate"], -b["swipes"]))

    # ── Client-side health (real devices, last 7 days, release builds only) ──
    week_ago = (now - timedelta(days=7)).isoformat()
    tq = (db.query(TelemetryEvent)
          .filter(TelemetryEvent.created_at >= week_ago,
                  TelemetryEvent.debug == False))
    crashes = tq.filter(TelemetryEvent.kind == "error").all()
    starts = [e.duration_ms for e in
              tq.filter(TelemetryEvent.kind == "metric",
                        TelemetryEvent.name == "app_start").all()
              if e.duration_ms]
    # One row per route: every API call a phone makes is a telemetry row.
    timed = case((TelemetryEvent.duration_ms != 0, 1), else_=0)
    failed = case((or_(TelemetryEvent.status_code.is_(None),
                       TelemetryEvent.status_code >= 400), 1), else_=0)
    api_rows = (tq.filter(TelemetryEvent.kind == "api")
                .with_entities(TelemetryEvent.name, func.count(), func.sum(failed),
                               func.sum(timed),
                               func.coalesce(func.sum(TelemetryEvent.duration_ms), 0))
                .group_by(TelemetryEvent.name).all())
    api_calls = sum(r[1] for r in api_rows)
    api_fail = sum(r[2] for r in api_rows)
    api_timed = sum(r[3] for r in api_rows)
    # (average ms, route), slowest first.
    slowest = sorted(((r[4] / r[3], r[0]) for r in api_rows if r[3]),
                     key=lambda t: (-t[0], t[1] or ""))
    top_crashes = Counter(
        f"{e.name}: {(e.message or '')[:80]}" for e in crashes).most_common(5)
    # Sign-in failures, counted on their own. `name` is "<provider>/<code>"
    # and the message carries whatever the platform said about why.
    signin_fails = tq.filter(TelemetryEvent.kind == "signin").all()
    top_signin = Counter(
        f"{e.name} — {(e.message or 'no detail')[:80]}"
        for e in signin_fails).most_common(5)
    client = {
        "devices": tq.with_entities(TelemetryEvent.install_id).distinct().count(),
        # Unlike `devices`, blank ids are left out: a batch that arrived
        # without one is not evidence of another tester.
        "active_installs_7d": tq.filter(
            TelemetryEvent.install_id.isnot(None),
            TelemetryEvent.install_id != "",
        ).with_entities(TelemetryEvent.install_id).distinct().count(),
        "crashes": len(crashes),
        "crash_free_devices": (
            tq.with_entities(TelemetryEvent.install_id).distinct().count()
            - len({e.install_id for e in crashes})),
        "avg_start_ms": round(sum(starts) / len(starts)) if starts else 0,
        "avg_api_ms": round(sum(r[4] for r in api_rows) / api_timed) if api_timed else 0,
        "api_error_rate": round(100.0 * api_fail / api_calls, 1) if api_calls else 0.0,
        "top_crashes": [{"name": n, "count": c} for n, c in top_crashes],
        "signin_failures": len(signin_fails),
        "signin_failed_devices": len({e.install_id for e in signin_fails}),
        "top_signin_failures": [{"name": n, "count": c} for n, c in top_signin],
        "slowest_calls": [{"name": n, "avg_ms": round(ms)} for ms, n in slowest[:5]],
        "versions": pie(TelemetryEvent.app_version,
                        tq.filter(TelemetryEvent.app_version != ""))[:5],
    }

    # ── Performance (live, this worker, since startup) ──
    uptime = max(1.0, time.time() - _METRICS["start"])
    reqs = _METRICS["requests"]
    now_t = time.time()
    rpm = sum(1 for t in _METRICS["recent"] if now_t - t <= 60)
    perf = {
        "uptime_seconds": int(uptime),
        "requests": reqs,
        "errors": _METRICS["errors"],
        "error_rate": round(_METRICS["errors"] / reqs * 100, 2) if reqs else 0.0,
        "avg_latency_ms": round(_METRICS["latency_sum_ms"] / reqs, 1) if reqs else 0.0,
        "requests_per_min": rpm,
        "requests_by_hour": [{"hour": h, "count": _METRICS["hourly"][h]}
                             for h in sorted(_METRICS["hourly"])],
    }

    # ── Security summary (from the audit trail) ──
    cutoff_24h = (now - timedelta(hours=24)).isoformat()
    sec = {
        "auth_denied_24h": db.query(AuditLog).filter(
            AuditLog.action == "admin_auth_denied",
            AuditLog.created_at >= cutoff_24h).count(),
        # Every way an admin sign-in can fail. The field keeps its name (the panel
        # reads it), but 'admin_login_failed' alone went blind when the code became
        # the only way in: a wrong code is 'admin_code_failed', and a password
        # attempt is 'admin_password_login_refused' (audit 2026-10-31, finding 4).
        # The old name stays in the list so history from before still counts.
        "admin_login_failed_24h": db.query(AuditLog).filter(
            AuditLog.action.in_(("admin_login_failed", "admin_code_failed",
                                 "admin_password_login_refused")),
            AuditLog.created_at >= cutoff_24h).count(),
        "critical_events_24h": db.query(AuditLog).filter(
            AuditLog.severity == "critical",
            AuditLog.created_at >= cutoff_24h).count(),
        # The panel used to show connect["reports"] here under the label "Open
        # user reports". That count is the lifetime total and ConnectReport has
        # no "open" state (it defaults to "auto-processed"), so the number
        # never fell as reports were dealt with, and a lifetime figure sat in a
        # panel headed "last 24h". Both report sources, same window as its
        # neighbours.
        "user_reports_24h": (
            db.query(ConnectReport).filter(
                ConnectReport.created_at >= cutoff_24h).count()
            + db.query(MeshReport).filter(
                MeshReport.captured_at >= cutoff_24h).count()
        ),
    }

    return {
        "kpis": {
            "sessions_today": sessions.get(today, 0),
            "dau_today": len(dau.get(today, set())),
            "visits_today": visits.get(today, 0),
            "total_users": db.query(User).count(),
            "total_places": db.query(Place).count(),
            "issues_total": connect["reports"] + db.query(MeshReport).count(),
        },
        "sessions_by_day": sessions_by_day,
        "dau_by_day": dau_by_day,
        "active_installs_by_day": active_installs_by_day,
        "visits_by_day": visits_by_day,
        "users_by_role": users_by_role,
        "users_by_status": users_by_status,
        "places_by_status": places_by_status,
        "places_by_category": places_by_category,
        "devices": devices,
        "connect": connect,
        "behaviour": behaviour,
        "issues": issues,
        "performance": perf,
        "client": client,
        "security": sec,
    }

@app.get("/api/admin/audit")
def get_audit_log(limit: int = 100, q: str = "", action: str = "",
                  db: Session = Depends(get_db)):
    """The audit trail, newest first, optionally filtered.

    Filtering happens here rather than in the browser on purpose. The panel
    only ever holds the most recent page, so a client-side search would report
    "no matches" for an actor who simply hasn't acted recently -- which reads
    as "this person did nothing" when looking through an audit log. That is
    exactly the wrong answer to give about a security record.

    `q` is a case-insensitive substring over actor/action/target/detail;
    `action` is an exact match for the dropdown. Both columns are indexed.
    """
    query = db.query(AuditLog)
    action = (action or "").strip()
    if action:
        query = query.filter(AuditLog.action == action)
    term = (q or "").strip()
    if term:
        like = f"%{term}%"
        query = query.filter(or_(
            AuditLog.actor.ilike(like),
            AuditLog.action.ilike(like),
            AuditLog.target.ilike(like),
            AuditLog.detail.ilike(like),
        ))
    rows = (query.order_by(AuditLog.id.desc())
            .limit(min(max(limit, 1), 500)).all())
    return [{"id": r.id, "time": r.created_at, "actor": r.actor,
             "action": r.action, "target": r.target, "detail": r.detail,
             "ip": r.ip_address, "severity": r.severity} for r in rows]

@app.get("/api/admin/audit/actions")
def get_audit_actions(db: Session = Depends(get_db)):
    """Every distinct action present in the log, for the filter dropdown.

    Derived from the data rather than hard-coded, so an action added by a new
    `_audit()` call site shows up in the filter without anyone remembering to
    add it here.
    """
    rows = db.query(AuditLog.action).distinct().all()
    return sorted({r[0] for r in rows if r[0]})

class AdminUserPage(BaseModel):
    users: List[AdminUserRow]
    total: int

@app.get("/api/admin/users", response_model=Union[AdminUserPage, List[AdminUserRow]])
def get_users(page: int = 0, page_size: int = 25, q: str = "", status: str = "",
              db: Session = Depends(get_db)):
    """One page of the accounts that match. Page 0 is a plain list of every
    account, for a dashboard loaded before pages existed."""
    if page < 1:
        return db.query(User).all()
    query = db.query(User)
    if status:
        query = query.filter(User.status == status)
    if q.strip():
        like = f"%{_like_escape(q.strip())}%"
        query = query.filter(or_(User.user_name.ilike(like, escape="\\"),
                                 User.email.ilike(like, escape="\\")))
    page_size = max(1, min(page_size, 100))
    return {"total": query.count(),
            "users": query.order_by(User.id).limit(page_size)
                          .offset((page - 1) * page_size).all()}

class UserStatusSchema(BaseModel):
    status: str

class UserRoleSchema(BaseModel):
    role: str

def _set_user_status(db: Session, user: "User", status: str) -> str:
    """Set an account's status; returns the old one. The caller commits.

    Shared by the Users page and moderation actions, so a suspension is the
    same act whichever screen made it.
    """
    old = user.status
    user.status = status
    if status != "Active":
        # decode_session_token does not load the user row, so it never sees
        # `status` -- without this a suspended account kept full /api/app and
        # /api/connect access until its token expired.
        _bump_token_version(db, user)
    return old

def _lift_suspension_if_due(db: Session, user: "User") -> bool:
    """Set the account Active again once its moderation suspension has ended.

    Only when a moderation action is what suspended it (`applied_status`) and
    no suspension is still in force: an expiry date has no say over a
    suspension made by hand on the Users page. Run on revoke, on every
    sign-in attempt (so a timed suspension ends on time, not at the next
    daily sweep) and by that sweep. Commits when it changes anything.
    """
    if user is None or user.status != "Suspended":
        return False
    email = (user.email or "").lower()
    if _live_action(db, email, "suspended"):
        return False
    owners = (db.query(ModerationAction)
                .filter(func.lower(ModerationAction.subject_email) == email,
                        ModerationAction.kind == "suspended",
                        ModerationAction.applied_status == True)  # noqa: E712
                .all())
    if not owners:
        return False
    _set_user_status(db, user, "Active")
    for a in owners:
        a.applied_status = False
    db.commit()
    _audit("system", "suspension_lifted", target=email,
           detail="the moderation suspension ended")
    return True


def lift_ended_suspensions(db: Session) -> int:
    """The daily sweep's half of _lift_suspension_if_due."""
    lifted = 0
    emails = {e.lower() for (e,) in db.query(ModerationAction.subject_email)
              .filter(ModerationAction.kind == "suspended",
                      ModerationAction.applied_status == True)  # noqa: E712
              if e}
    for email in emails:
        user = db.query(User).filter(func.lower(User.email) == email).first()
        if _lift_suspension_if_due(db, user):
            lifted += 1
    return lifted

@app.put("/api/admin/users/{user_id}/status", response_model=AdminUserRow)
def update_user_status(user_id: int, data: UserStatusSchema,
                       actor: str = Depends(admin_actor),
                       db: Session = Depends(get_db)):
    if data.status not in ["Active", "Suspended", "Pending"]:
        raise HTTPException(status_code=400, detail="Invalid status")
    user = db.query(User).filter(User.id == user_id).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    if user.role == "Admin" and data.status != "Active":
        raise HTTPException(status_code=400, detail="Admin accounts cannot be suspended")
    old = _set_user_status(db, user, data.status)
    # A status set by hand is this admin's decision from now on: no moderation
    # suspension's expiry may undo it (_lift_suspension_if_due).
    (db.query(ModerationAction)
       .filter(func.lower(ModerationAction.subject_email) == user.email.lower(),
               ModerationAction.applied_status == True)  # noqa: E712
       .update({ModerationAction.applied_status: False},
               synchronize_session=False))
    db.commit()
    db.refresh(user)
    _audit(actor, "user_status_change", target=user.email,
           detail=f"{old} -> {data.status}",
           severity="warning" if data.status == "Suspended" else "info")
    return user

@app.put("/api/admin/users/{user_id}/role", response_model=AdminUserRow)
def update_user_role(user_id: int, data: UserRoleSchema,
                     actor: str = Depends(admin_actor),
                     db: Session = Depends(get_db)):
    if data.role not in ["User", "Host", "Admin"]:
        raise HTTPException(status_code=400, detail="Invalid role")
    user = db.query(User).filter(User.id == user_id).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    if user.role == "Admin" and data.role != "Admin":
        admin_count = db.query(User).filter(User.role == "Admin").count()
        if admin_count <= 1:
            raise HTTPException(status_code=400, detail="Cannot demote the last admin")
        # The last Super Admin too: other admins may remain, but nobody left
        # could give roles, change categories or suspend an account.
        if (admin_roles.effective(user.admin_role) == admin_roles.SUPER_ADMIN
                and _super_admin_count(db) <= 1):
            raise HTTPException(status_code=409,
                                detail="Cannot remove the last Super Admin")
    if data.role == "Admin" and user.status != "Active":
        # The admin gate wants Admin AND Active, and so now does the emailed-code
        # door (audit 2026-11-07, A9). Promoting a Suspended, Pending or
        # soft-Deleted account would therefore mint an administrator who can
        # never sign in: no code is mailed and none is accepted. Refuse here and
        # say so, rather than creating the account and leaving the next person
        # to work out why the panel will not let them in.
        raise HTTPException(
            status_code=400,
            detail=f"Activate the account first — it is {user.status}")
    old = user.role
    user.role = data.role
    if data.role == "Admin" and old != "Admin":
        # A new admin starts able to look and nothing more; a Super Admin
        # gives them more on purpose (PUT .../admin-role). NULL would have
        # made them a Super Admin by accident.
        user.admin_role = admin_roles.READ_ONLY
    elif data.role != "Admin":
        user.admin_role = None
    db.commit()
    db.refresh(user)
    _audit(actor, "user_role_change", target=user.email,
           detail=f"{old} -> {data.role}",
           severity="critical" if data.role == "Admin" else "warning")
    return user

def _super_admin_count(db: Session) -> int:
    """Active admins acting as Super Admin (admin_role NULL counts, see
    admin_roles.effective)."""
    return (db.query(User)
              .filter(User.role == "Admin", User.status == "Active",
                      or_(User.admin_role.is_(None), User.admin_role == "",
                          User.admin_role == admin_roles.SUPER_ADMIN))
              .count())

class AdminRoleSchema(BaseModel):
    admin_role: str

@app.put("/api/admin/users/{user_id}/admin-role", response_model=AdminUserRow)
def update_admin_role(user_id: int, data: AdminRoleSchema,
                      actor: str = Depends(require_perm("roles.manage")),
                      db: Session = Depends(get_db)):
    """Give an admin their panel role. Only a Super Admin may, never on
    themself, and never so that no Super Admin is left."""
    if data.admin_role not in admin_roles.ADMIN_ROLES:
        raise HTTPException(status_code=422, detail="Unknown admin role")
    user = db.query(User).filter(User.id == user_id).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    if user.role != "Admin":
        raise HTTPException(status_code=400,
                            detail="Make this account an Admin first")
    if (user.email or "").lower() == (actor or "").lower():
        raise HTTPException(status_code=400,
                            detail="You can't change your own role")
    old = admin_roles.effective(user.admin_role)
    if (old == admin_roles.SUPER_ADMIN
            and data.admin_role != admin_roles.SUPER_ADMIN
            and _super_admin_count(db) <= 1):
        raise HTTPException(status_code=409,
                            detail="Cannot remove the last Super Admin")
    user.admin_role = data.admin_role
    db.commit()
    db.refresh(user)
    _audit(actor, "admin_role_change", target=user.email,
           detail=f"{old} -> {data.admin_role}", severity="critical")
    return user

@app.get("/api/admin/me")
def admin_me(request: Request, db: Session = Depends(get_db)):
    """Who the signed-in admin is and what their role lets them do, so the
    panel can show only what will work. The server checks every request
    anyway; this is for the buttons."""
    email = admin_actor(request)
    u = db.query(User).filter(User.email == email).first()
    role = admin_role_of(request)
    return {"email": email, "user_name": u.user_name if u else email,
            "admin_role": role,
            "role_label": admin_roles.ROLE_LABELS[role],
            "permissions": admin_roles.permissions_of(role)}

class UserDobSchema(BaseModel):
    dob: str                       # YYYY-MM-DD

@app.put("/api/admin/users/{user_id}/dob", response_model=AdminUserRow)
def correct_user_dob(user_id: int, data: UserDobSchema,
                     actor: str = Depends(admin_actor),
                     db: Session = Depends(get_db)):
    """Support's correction of a date of birth, the one way it changes.

    The traveller cannot change a stored date (PUT /api/app/user refuses it,
    since clearing one let an under-18 account into Connect); a genuine mistake
    arrives in Help and is put right here. The new date meets the sign-up rules,
    the Connect card follows it, and neither date is echoed back or written to
    the audit row: the panel's user rows carry no birth dates (audit A2)."""
    user = db.query(User).filter(User.id == user_id).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    if not (data.dob or "").strip():
        raise HTTPException(status_code=400, detail="Enter the corrected date of birth")
    dob = _checked_adult_dob(data.dob.strip())
    had_one = bool((user.dob or "").strip())
    user.dob = dob
    if user.connect_profile:
        user.connect_profile.dob = dob
        user.connect_profile.age = _calculate_age(dob)
    db.commit()
    db.refresh(user)
    _audit(actor, "user_dob_corrected", target=user.email,
           detail="date of birth corrected by support" if had_one
           else "date of birth set by support", severity="warning")
    return user

@app.delete("/api/admin/users/{user_id}")
def delete_user(user_id: int, actor: str = Depends(admin_actor),
                db: Session = Depends(get_db)):
    user = db.query(User).filter(User.id == user_id).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    if user.role == "Admin":
        raise HTTPException(status_code=400, detail="Admin accounts cannot be deleted")
    # Soft delete: coins flow to the admin reserve and data is retained for
    # 5 years (restorable within 30 days). Matches the app's own flow.
    if user.status != "Deleted":
        _soft_delete_account(db, user)
    _audit(actor, "user_delete", target=user.email, severity="warning")
    return {"status": "success"}

@app.post("/api/admin/maintenance/purge-deleted")
def admin_purge_deleted(actor: str = Depends(admin_actor),
                        db: Session = Depends(get_db)):
    """Run the deletion lifecycle now, ignoring the daily schedule.

    A background thread already runs this every 24 hours
    (`start_maintenance_scheduler`), so this endpoint is for when you don't
    want to wait — after changing the retention rules, or to confirm on demand
    that a specific account has been erased. Safe to call repeatedly:
    `purged_at` makes the sweep idempotent.
    """
    result = run_deletion_maintenance(db)
    # The media those purges let go of, attempted now rather than next hour.
    # "open" counts jobs not yet finished: an account is fully purged only
    # once its jobs are closed (account_media_state).
    result["media_deletion"] = run_media_deletion_jobs(db, limit=20)
    result["media_deletion"]["accounts_pending"] = accounts_with_media_pending(db)
    _audit(actor, "deletion_maintenance",
           detail=f"erased {result['purged']}, "
                  f"expired {result['ledger_expired']}, "
                  f"media jobs open {result['media_deletion']['open']}",
           severity="info")
    return result

@app.get("/api/admin/deletion-requests")
def get_deletion_requests(db: Session = Depends(get_db)):
    reqs = db.query(DeletionRequest).all()
    return [{"id": r.id, "user": r.user_name, "email": r.email, "reason": r.reason, "date": r.date, "status": r.status} for r in reqs]

# The whole vocabulary of DeletionRequest.status: the model's default
# (Pending), the two outcomes, and nothing else. The dashboard's
# pending-deletions tile counts the exact string "Pending", and the panel
# filters on these three, so anything else makes a request invisible to both.
DELETION_REQUEST_STATUSES = ("Pending", "Approved", "Rejected")

@app.put("/api/admin/deletion-requests/{req_id}/status")
def update_deletion_request(req_id: int, status: str,
                            actor: str = Depends(admin_actor),
                            db: Session = Depends(get_db)):
    if status not in DELETION_REQUEST_STATUSES:
        # Checked before the row is fetched, so a refused call changes
        # nothing. This took a bare query string and wrote it straight
        # through (audit 2026-11-07, A3): a request set to anything else
        # left the Pending filter AND the dashboard's pending count, so it
        # sat in the table unactioned with nobody told it was there.
        raise HTTPException(
            status_code=422,
            detail=f"status must be one of {', '.join(DELETION_REQUEST_STATUSES)}")
    req = db.query(DeletionRequest).filter(DeletionRequest.id == req_id).first()
    if not req:
        raise HTTPException(status_code=404, detail="Request not found")
    req.status = status
    db.commit()
    _audit(actor, "deletion_request_update", target=req.email,
           detail=f"-> {status}")
    return {"status": "success"}

# Highlights CRUD
@app.get("/api/admin/content/highlights", response_model=List[HighlightSchema])
def get_highlights(db: Session = Depends(get_db)):
    return db.query(Highlight).all()

def _apply_highlight_place(data: dict, db: Session) -> dict:
    """Highlights are picked from the added spots: validate the linked place
    and fill title/image from it when the admin didn't override them."""
    place_id = data.get("place_id")
    if place_id is not None:
        place = db.query(Place).filter(Place.id == place_id).first()
        if not place:
            raise HTTPException(status_code=404, detail="Linked place not found")
        if not (data.get("title") or "").strip():
            data["title"] = place.place_name
        if not (data.get("image_url") or "").strip():
            data["image_url"] = place.image_url
    return data

# Highlight changes are audited because they once went unrecorded at the worst
# moment: when National Museum of Scotland's photo vanished (iamjoyel/GoYo#16),
# production could show only that highlight 1 had been deleted -- not who,
# when, or which spot and file it held -- so the cause could never be proven.
# Each row therefore carries the id, the spot and the image path.

def _shown(active) -> str:
    return "shown" if active else "hidden"

def _or_none(value) -> str:
    return "none" if value is None else str(value)

def _yes_no(value) -> str:
    return "yes" if value else "no"

def _audit_changes(row_id, before: dict, after: dict, fields) -> str:
    """`#id · <label> old -> new · …` for an admin edit, naming only what
    changed, or `#id · no changes`.

    `fields` is (key, label, render). `render` turns a value into text; None
    marks long text, logged as "<label> edited" rather than copied whole into
    the trail. An empty label prints the values alone ("shown -> hidden").
    "" and None are the same value here: the dashboard sends '' for an empty
    description or image where the row holds None, and a save that changed
    nothing must say so.
    """
    parts = []
    for key, label, render in fields:
        old, new = before.get(key), after.get(key)
        old, new = (None if old == "" else old), (None if new == "" else new)
        # A legacy NULL flag against the form's False is the same "no".
        if isinstance(old, bool) or isinstance(new, bool):
            old, new = bool(old), bool(new)
        if old == new:
            continue
        if render is None:
            parts.append(f"{label} edited")
        else:
            parts.append(" ".join(filter(None, (label, f"{render(old)} -> {render(new)}"))))
    return " · ".join([f"#{row_id}"] + (parts or ["no changes"]))

_HIGHLIGHT_FIELDS = (("title", "title", _or_none), ("place_id", "spot", _or_none),
                     ("image_url", "image", _or_none), ("active", "", _shown))

def _highlight_detail(hl: Highlight) -> str:
    """`#id · spot N · <image>` for a highlight created or deleted."""
    spot = f"spot {hl.place_id}" if hl.place_id is not None else "no spot"
    return f"#{hl.id} · {spot} · {hl.image_url or 'no image'}"

def _highlight_changes(before: dict, hl: Highlight) -> str:
    """`#id · <field> old -> new · …` for an edit, naming only what changed."""
    return _audit_changes(hl.id, before,
                          {k: getattr(hl, k) for k, _l, _r in _HIGHLIGHT_FIELDS},
                          _HIGHLIGHT_FIELDS)

@app.post("/api/admin/content/highlights", response_model=HighlightSchema)
def create_highlight(hl: HighlightCreateSchema,
                     actor: str = Depends(admin_actor),
                     db: Session = Depends(get_db)):
    db_hl = Highlight(**_apply_highlight_place(hl.model_dump(), db))
    db.add(db_hl)
    db.commit()
    db.refresh(db_hl)
    _audit(actor, "highlight_create", target=db_hl.title,
           detail=_highlight_detail(db_hl))
    return db_hl

@app.put("/api/admin/content/highlights/{hl_id}", response_model=HighlightSchema)
def update_highlight(hl_id: int, hl: HighlightCreateSchema,
                     actor: str = Depends(admin_actor),
                     db: Session = Depends(get_db)):
    db_hl = db.query(Highlight).filter(Highlight.id == hl_id).first()
    if not db_hl:
        raise HTTPException(status_code=404, detail="Not found")
    before = {k: getattr(db_hl, k)
              for k in ("title", "place_id", "image_url", "active")}
    old_img = before["image_url"]
    for k, v in _apply_highlight_place(hl.model_dump(), db).items():
        setattr(db_hl, k, v)
    db.commit()
    db.refresh(db_hl)
    if old_img and old_img != db_hl.image_url:
        release_upload(old_img)   # unless its spot still shows it
    _audit(actor, "highlight_update", target=db_hl.title,
           detail=_highlight_changes(before, db_hl))
    return db_hl

@app.delete("/api/admin/content/highlights/{hl_id}")
def delete_highlight(hl_id: int, actor: str = Depends(admin_actor),
                     db: Session = Depends(get_db)):
    db_hl = db.query(Highlight).filter(Highlight.id == hl_id).first()
    if not db_hl:
        raise HTTPException(status_code=404, detail="Not found")
    old_img = db_hl.image_url
    title, detail = db_hl.title, _highlight_detail(db_hl)
    db.delete(db_hl)
    db.commit()
    release_upload(old_img)
    _audit(actor, "highlight_delete", target=title, detail=detail,
           severity="warning")
    return {"status": "success"}

@app.post("/api/admin/content/highlights/{hl_id}/toggle")
def toggle_highlight(hl_id: int, actor: str = Depends(admin_actor),
                     db: Session = Depends(get_db)):
    hl = db.query(Highlight).filter(Highlight.id == hl_id).first()
    if not hl:
        # Was a silent "success": a stale dashboard reported a change to a
        # highlight that no longer exists. Refuse it like update and delete.
        raise HTTPException(status_code=404, detail="Not found")
    # Read before the commit: afterwards the row is expired and re-read, and a
    # second admin's toggle in between would flip the direction recorded here.
    was, title = hl.active, hl.title
    hl.active = not was
    db.commit()
    _audit(actor, "highlight_toggle", target=title,
           detail=f"#{hl_id} · {_shown(was)} -> {_shown(not was)}")
    return {"status": "success"}

# Destinations CRUD
@app.get("/api/admin/content/destinations", response_model=List[DestinationSchema])
def get_destinations(db: Session = Depends(get_db)):
    return db.query(Destination).all()

_DESTINATION_FIELDS = (("title", "title", _or_none), ("price", "price", _or_none),
                       ("image_url", "image", _or_none))

def _destination_detail(d: Destination) -> str:
    """`#id · <price> · <image>` for a destination created or deleted."""
    return f"#{d.id} · {d.price or 'no price'} · {d.image_url or 'no image'}"

@app.post("/api/admin/content/destinations", response_model=DestinationSchema)
def create_destination(dest: DestinationCreateSchema,
                       actor: str = Depends(admin_actor),
                       db: Session = Depends(get_db)):
    db_dest = Destination(**dest.model_dump())
    db.add(db_dest)
    db.commit()
    db.refresh(db_dest)
    _audit(actor, "destination_create", target=db_dest.title,
           detail=_destination_detail(db_dest))
    return db_dest

@app.put("/api/admin/content/destinations/{dest_id}", response_model=DestinationSchema)
def update_destination(dest_id: int, dest: DestinationCreateSchema,
                       actor: str = Depends(admin_actor),
                       db: Session = Depends(get_db)):
    db_dest = db.query(Destination).filter(Destination.id == dest_id).first()
    if not db_dest:
        raise HTTPException(status_code=404, detail="Not found")
    before = {k: getattr(db_dest, k) for k, _l, _r in _DESTINATION_FIELDS}
    old_img = before["image_url"]
    for k, v in dest.model_dump().items():
        setattr(db_dest, k, v)
    db.commit()
    db.refresh(db_dest)
    if old_img and old_img != db_dest.image_url:
        release_upload(old_img)
    _audit(actor, "destination_update", target=db_dest.title,
           detail=_audit_changes(
               db_dest.id, before,
               {k: getattr(db_dest, k) for k, _l, _r in _DESTINATION_FIELDS},
               _DESTINATION_FIELDS))
    return db_dest

@app.delete("/api/admin/content/destinations/{dest_id}")
def delete_destination(dest_id: int, actor: str = Depends(admin_actor),
                       db: Session = Depends(get_db)):
    db_dest = db.query(Destination).filter(Destination.id == dest_id).first()
    if not db_dest:
        raise HTTPException(status_code=404, detail="Not found")
    old_img = db_dest.image_url
    title, detail = db_dest.title, _destination_detail(db_dest)
    db.delete(db_dest)
    db.commit()
    release_upload(old_img)
    _audit(actor, "destination_delete", target=title, detail=detail,
           severity="warning")
    return {"status": "success"}

# App Config
@app.get("/api/admin/content/config")
def get_config(db: Session = Depends(get_db)):
    title = db.query(AppConfig).filter(AppConfig.key == 'hero_title').first()
    subtitle = db.query(AppConfig).filter(AppConfig.key == 'hero_subtitle').first()
    categories = db.query(AppConfig).filter(AppConfig.key == 'categories').first()
    hero_image = db.query(AppConfig).filter(AppConfig.key == 'hero_image').first()
    dest_mode = db.query(AppConfig).filter(AppConfig.key == 'dest_mode').first()

    return {
        "hero_title": title.value if title else "",
        "hero_subtitle": subtitle.value if subtitle else "",
        "hero_image": hero_image.value if hero_image else "",
        "categories": categories.value.split(',') if categories and categories.value else [],
        "dest_mode": dest_mode.value if dest_mode else "manual",
    }

@app.put("/api/admin/content/config")
def update_config(config: ConfigUpdateSchema,
                  actor: str = Depends(admin_actor),
                  db: Session = Depends(get_db)):
    """The app's home screen: hero, category chips and the destinations mode.

    Audited because this is the widest-reach write on the admin surface --
    every traveller sees the result on open -- and it was the one content
    route that recorded neither who changed it nor what changed (audit
    2026-11-07, A4). The row names the keys, not the prose: the trail says a
    change happened and who made it, and the values live in app_config.
    """
    changed = []

    def update_key(key, value):
        db_conf = db.query(AppConfig).filter(AppConfig.key == key).first()
        if not db_conf:
            db_conf = AppConfig(key=key, value=value)
            db.add(db_conf)
            changed.append(key)
        else:
            if db_conf.value != value:
                changed.append(key)
            db_conf.value = value

    # Validated before anything is written, so a bad dest_mode cannot leave
    # the hero half-updated behind it.
    if config.dest_mode and config.dest_mode not in ("manual", "auto"):
        raise HTTPException(status_code=400, detail="dest_mode must be 'manual' or 'auto'")

    update_key('hero_title', config.hero_title)
    update_key('hero_subtitle', config.hero_subtitle)
    update_key('categories', ','.join(config.categories))
    if config.hero_image:
        update_key('hero_image', config.hero_image)
    if config.dest_mode:
        update_key('dest_mode', config.dest_mode)
    db.commit()
    _audit(actor, "content_config_update",
           target=", ".join(changed) if changed else "no change",
           detail=f"dest_mode={config.dest_mode}" if config.dest_mode else None)
    return {"status": "success"}

# User App Home Endpoint
# Caps on what the home feed hands back. Both lists are rendered by widgets
# that build every item up front, so each extra row is another image fetched
# during cold start — the point where bandwidth is scarcest.
HOME_HIGHLIGHTS_LIMIT = 10
HOME_DESTINATIONS_LIMIT = 20


@app.get("/api/app/home")
def get_app_home(
    request: Request,
    lat: Optional[float] = None,
    lon: Optional[float] = None,
    email: Optional[str] = None,
    db: Session = Depends(get_db),
):
    """Everything the app home page shows. `lat`/`lon` (live location) or
    `email` (profile address fallback) let the automatic Top Destinations
    mode pick the top-rated spots in the traveller's own country."""
    # Bounded: the carousel pre-builds every item it is given, so an unbounded
    # list turns straight into that many simultaneous image fetches at launch.
    highlight_rows = (db.query(Highlight).filter(Highlight.active == True)
                      .limit(HOME_HIGHLIGHTS_LIMIT).all())
    # The Home carousel shows a rating and a short line under each title. A
    # highlight stores neither, so both come from the spot it points at, in
    # one query: the rating only once someone has rated it (no stars for an
    # unrated spot), the subtitle from the admin subcategory or else the
    # spot's first category. A highlight with no spot gets neither.
    linked_ids = {h.place_id for h in highlight_rows if h.place_id}
    linked = {
        p.id: p
        for p in (db.query(Place).options(selectinload(Place.categories))
                  .filter(Place.id.in_(linked_ids)).all()
                  if linked_ids else [])
    }

    def _home_highlight(h):
        place = linked.get(h.place_id)
        subtitle = None
        if place is not None:
            subtitle = (place.subcategory or "").strip() or (
                place.categories[0].name if place.categories else None)
        return {
            "id": h.id,
            "title": h.title,
            "active": h.active,
            "image_url": h.image_url,
            "place_id": h.place_id,
            "rating": (round(place.rating, 1)
                       if place is not None and (place.num_ratings or 0) > 0
                       else None),
            "subtitle": subtitle,
        }

    highlights = [_home_highlight(h) for h in highlight_rows]

    config = {c.key: c.value for c in db.query(AppConfig).filter(AppConfig.key.in_(
        ("hero_title", "hero_subtitle", "hero_image", "categories", "dest_mode")))}
    dest_mode = config.get("dest_mode", "manual")

    # Top Destinations: automatic = the 5 best-rated spots in the user's
    # country (live location first, profile address as fallback); manual =
    # the admin-curated list. Auto quietly falls back to manual when the
    # country can't be resolved or has no spots yet.
    destinations = []
    dest_source = "manual"
    dest_country = None
    if dest_mode == "auto":
        db.commit()     # no connection held while the map service answers
        country = None
        if lat is not None and lon is not None:
            country = country_from_latlon(lat, lon)
        if not country and email and "@" in email:
            user = _caller_account(request, db, email)
            if user.address:
                country = country_from_text(user.address)
        if country:
            spots = top_spots_in_country(db, country)
            if spots:
                dest_source = "auto"
                dest_country = country
                destinations = [
                    {
                        "id": p.id,
                        "title": p.place_name,
                        "price": (
                            f"★ {p.rating:.1f} · {p.num_ratings} rating{'s' if p.num_ratings != 1 else ''}"
                            if (p.num_ratings or 0) > 0 else "New spot"
                        ),
                        "image_url": p.image_url,
                        "place_id": p.id,
                        "rating": p.rating or 0.0,
                    }
                    for p in spots
                ]
    if dest_source == "manual":
        destinations = [
            {"id": d.id, "title": d.title, "price": d.price, "image_url": d.image_url}
            for d in db.query(Destination).limit(HOME_DESTINATIONS_LIMIT).all()
        ]

    return {
        "highlights": highlights,
        "destinations": destinations,
        "dest_meta": {"mode": dest_mode, "source": dest_source, "country": dest_country},
        "config": {
            "hero_title": config.get("hero_title", ""),
            "hero_subtitle": config.get("hero_subtitle", ""),
            "hero_image": config.get("hero_image", ""),
            "categories": config["categories"].split(',') if config.get("categories") else []
        }
    }

# User App Endpoints
@app.get("/api/app/user/{email}", response_model=UserSchema)
def get_user_profile(email: str, request: Request,
                     db: Session = Depends(get_db)):
    user = _caller_account(request, db, email)
    # The app loads the profile right after sign-in (phone/OAuth), so this is
    # where a soft-deleted account signing back in gets restored -- inside
    # its 30 days. Past them the old profile is erased, never returned.
    if user.status == "Deleted":
        if _reactivate_on_signin(db, user) == "erased":
            raise HTTPException(status_code=404, detail="User not found")
        db.refresh(user)
    # Ensure dob and gender are synced from connect profile if missing on the user record
    if user.connect_profile:
        dirty = False
        if not user.dob and user.connect_profile.dob:
            user.dob = user.connect_profile.dob
            dirty = True
        if not user.gender and user.connect_profile.gender:
            user.gender = user.connect_profile.gender
            dirty = True
        if dirty:
            db.commit()
            db.refresh(user)
    return user

@app.put("/api/app/user/{email}")
def update_user_profile(email: str, data: UserDataUpdateSchema, request: Request,
                        db: Session = Depends(get_db)):
    user = _caller_account(request, db, email)
    if data.first_name is not None:
        user.first_name = sanitize_text(data.first_name).strip()[:50]
        if user.connect_profile:
            user.connect_profile.display_name = user.first_name
    if data.last_name is not None:
        user.last_name = sanitize_text(data.last_name).strip()[:50]
    if data.address is not None:
        user.address = sanitize_text(data.address).strip()[:200]
    if data.phone_no is not None:
        user.phone_no = validate_phone(data.phone_no)
    if data.dob is not None:
        # The date sign-up checked is the account's for good: clearing it let an
        # under-18 account pass as one with no date and type an adult age on its
        # Connect card (report, 2026-11-09). Corrections go through support. An
        # account that never had a date may set one, once, under sign-up's rules.
        wanted = data.dob.strip()
        stored = (user.dob or "").strip()
        if stored and wanted != stored:
            raise HTTPException(
                status_code=403,
                detail="Your date of birth can only be changed by GoYo support. "
                       "Open Help and send us a message.")
        if not stored and wanted:
            dob = _checked_adult_dob(wanted)
            user.dob = dob
            if user.connect_profile:
                user.connect_profile.dob = dob
                user.connect_profile.age = _calculate_age(dob)
    if data.gender is not None:
        gender = sanitize_text(data.gender).strip()[:30]
        user.gender = gender
        if user.connect_profile:
            user.connect_profile.gender = gender
    db.commit()
    return {"status": "success"}

# ── Username change (once every 30 days) ─────────────────────────────────────
USERNAME_CHANGE_DAYS = 30

def _username_status(user: User):
    """When (if ever) the user may next change their username."""
    changed = user.user_name_changed_at
    if not changed:
        return {"user_name": user.user_name, "can_change": True,
                "next_change_allowed_at": None, "days_remaining": 0}
    try:
        last = datetime.fromisoformat(changed)
    except ValueError:
        return {"user_name": user.user_name, "can_change": True,
                "next_change_allowed_at": None, "days_remaining": 0}
    nxt = last + timedelta(days=USERNAME_CHANGE_DAYS)
    now = datetime.now()
    remaining = max(0, (nxt - now).days + (1 if (nxt - now).seconds > 0 else 0))
    return {
        "user_name": user.user_name,
        "can_change": now >= nxt,
        "next_change_allowed_at": nxt.strftime("%b %d, %Y"),
        "days_remaining": remaining,
    }

@app.get("/api/app/user/{email}/username-status")
def get_username_status(email: str, request: Request,
                        db: Session = Depends(get_db)):
    user = _caller_account(request, db, email)
    return _username_status(user)

@app.put("/api/app/user/{email}/username")
def change_username(email: str, data: UsernameUpdateSchema, request: Request,
                    db: Session = Depends(get_db)):
    user = _caller_account(request, db, email)

    new_name = validate_username(data.user_name)  # charset + length
    if new_name == user.user_name:
        raise HTTPException(status_code=400, detail="That's already your username")

    status = _username_status(user)
    if not status["can_change"]:
        raise HTTPException(
            status_code=429,
            detail=f"You can change your username again on {status['next_change_allowed_at']}")

    if db.query(User).filter(User.user_name == new_name, User.id != user.id).first():
        raise HTTPException(status_code=400, detail="Username already taken")

    user.user_name = new_name
    user.user_name_changed_at = datetime.now().isoformat()
    db.commit()
    db.refresh(user)
    return _username_status(user)

# ── Notification preferences ─────────────────────────────────────────────────
def _prefs_payload(user: User):
    # Columns are nullable on legacy rows; treat missing as opted-in.
    def on(v):
        return True if v is None else bool(v)
    return {
        "in_app": on(user.notif_in_app),
        "device": on(user.notif_device),
        "email": on(user.notif_email),
        "offers": on(user.notif_offers),
    }

@app.get("/api/app/user/{email}/notification-prefs")
def get_notification_prefs(email: str, request: Request,
                           db: Session = Depends(get_db)):
    user = _caller_account(request, db, email)
    return _prefs_payload(user)

@app.put("/api/app/user/{email}/notification-prefs")
def update_notification_prefs(email: str, data: NotificationPrefsSchema,
                              request: Request, db: Session = Depends(get_db)):
    user = _caller_account(request, db, email)
    if data.in_app is not None:
        user.notif_in_app = data.in_app
    if data.device is not None:
        user.notif_device = data.device
    if data.email is not None:
        user.notif_email = data.email
    if data.offers is not None:
        user.notif_offers = data.offers
    db.commit()
    db.refresh(user)
    return _prefs_payload(user)

def record_generated_itinerary(db: Session, email: str | None, *,
                              area_name: str | None, plan) -> "GeneratedItinerary | None":
    """Record that this plan was produced, and which places were in it.

    Returns the row, or None when there was nothing worth recording -- a
    malformed plan, or an area with no spots in it, which produced no
    itinerary to learn from.

    Best effort, like every other part of the learning layer: a plan is
    returned to the traveller whether or not we managed to write this down.
    """
    try:
        if not isinstance(plan, dict):
            return None
        days = plan.get("days")
        if not isinstance(days, list) or not days:
            return None

        stops: list[tuple[int, int, int, int]] = []
        for ordinal, day in enumerate(days):
            if not isinstance(day, dict):
                continue
            day_index = day.get("day_index")
            if not isinstance(day_index, int):
                # enumerate, not days.index: index() matches by EQUALITY, so
                # two structurally identical days (two empty ones, say) would
                # both record under the first one's position.
                day_index = ordinal
            position = 0
            for leg in (day.get("legs") or []):
                if not isinstance(leg, dict):
                    continue
                if (leg.get("kind") or leg.get("type")) != "spot":
                    continue
                place_id = leg.get("place_id")
                if not isinstance(place_id, int):
                    continue
                stops.append((day_index, position, place_id,
                              int(leg.get("duration_minutes") or 0)))
                position += 1

        if not stops:
            return None

        summary = plan.get("summary") if isinstance(plan.get("summary"), dict) else {}
        owner = _account_id(db, email) if email else None
        if email and owner is None:
            return None     # signed in as an account that is not there: no guessing
        record = GeneratedItinerary(
            user_email=email,
            user_id=owner,
            owner_state=(account_ownership.OWNED if owner is not None
                         else account_ownership.UNOWNED),
            area_name=area_name,
            num_days=len(days),
            total_distance_km=float(summary.get("total_distance_km") or 0),
            created_at=datetime.now().isoformat(),
        )
        db.add(record)
        db.commit()
        db.refresh(record)

        for day_index, position, place_id, minutes in stops:
            db.add(ItineraryItem(
                generated_itinerary_id=record.id, day_index=day_index,
                position=position, place_id=place_id, planned_minutes=minutes))
        db.commit()
        return record
    except Exception as exc:  # noqa: BLE001 -- never fail a plan for this
        db.rollback()
        print(f"[behaviour] generated itinerary not recorded: {exc}")
        return None


def _itinerary_dimensions(db: Session, payload, plan) -> dict:
    """What a saved trip says about the traveller, read off the plan itself.

    Categories and rating counts come from the places table rather than the
    plan JSON, because the plan carries neither -- and because the places
    table is the factual source of truth about a place, which is exactly the
    separation this design rests on.
    """
    try:
        plan = plan if isinstance(plan, dict) else {}
        days = plan.get("days") if isinstance(plan.get("days"), list) else []
        place_ids = [
            leg.get("place_id")
            for day in days if isinstance(day, dict)
            for leg in (day.get("legs") or []) if isinstance(leg, dict)
            if (leg.get("kind") or leg.get("type")) == "spot" and leg.get("place_id")
        ]
        rows = (db.query(Place).options(selectinload(Place.categories))
                .filter(Place.id.in_(place_ids)).all()
                if place_ids else [])
        summary = plan.get("summary") if isinstance(plan.get("summary"), dict) else {}
        payload = payload if isinstance(payload, dict) else {}
        return preferences.dimensions_from_itinerary(
            category_names=[c.name for row in rows for c in row.categories],
            rating_counts=[int(row.num_ratings or 0) for row in rows],
            total_distance_km=float(summary.get("total_distance_km") or 0),
            num_days=len(days),
            includes_meals=bool(payload.get("include_meals", False)),
        )
    except Exception as exc:  # noqa: BLE001 -- a save must never fail for this
        print(f"[behaviour] could not read dimensions from plan: {exc}")
        return {}


# ── Behaviour signals and the learned profile ────────────────────────────────
def record_behaviour(db: Session, email: str | None, event_type: str,
                     *, weight: float = 0.0, place_id: int | None = None,
                     itinerary_id: int | None = None,
                     dimensions: dict | None = None) -> None:
    """Append one behaviour event, and fold it into the traveller's profile.

    Best effort by design. Learning is a side effect of using the app, and a
    failure to record must never be the reason a save, a rating or a visit
    fails -- the traveller's actual action always wins.

    A signed-out guest is skipped rather than recorded against a null user:
    there is nobody to build a profile for, and a shared "anonymous" profile
    would be worse than none.
    """
    if not email:
        return
    try:
        uid = _account_id(db, email)
        if uid is None:
            return          # no account to learn for
        db.add(BehaviourEvent(
            user_email=email, **_owned(uid),
            event_type=event_type, weight=float(weight),
            place_id=place_id, itinerary_id=itinerary_id,
            dimensions_json=pyjson.dumps(dimensions or {}),
            created_at=datetime.now().isoformat(),
        ))
        db.commit()
        if weight > 0 and dimensions:
            _fold_into_profile(db, email, uid, dimensions, float(weight))
    except Exception as exc:  # noqa: BLE001 -- never break the real action
        db.rollback()
        print(f"[behaviour] {event_type} for {email} not recorded: {exc}")


def _fold_into_profile(db: Session, email: str, uid: int, dimensions: dict,
                       weight: float) -> None:
    """Update the stored profile in place, rather than replaying history.

    Replaying every event on every save would be correct but quadratic; the
    profile is an EMA, so folding one observation in gives the same answer as
    replaying up to it. `profile_from_events` remains the way to rebuild from
    scratch when the raw stream is still there.
    """
    row = (db.query(UserPreferenceProfile)
             .filter(UserPreferenceProfile.user_id == uid).first())
    current = preferences.PreferenceProfile(
        scores=_loads_dict(row.scores_json) if row else {},
        events_seen=(row.events_seen or 0) if row else 0,
    )
    updated = preferences.observe(current, dimensions, weight=weight)
    if row is None:
        row = UserPreferenceProfile(user_email=email, **_owned(uid))
        db.add(row)
    row.scores_json = pyjson.dumps(updated.scores)
    row.events_seen = updated.events_seen
    row.updated_at = datetime.now().isoformat()
    db.commit()


def _loads_dict(raw) -> dict:
    if not raw:
        return {}
    try:
        value = pyjson.loads(raw)
    except (ValueError, TypeError):
        return {}
    return value if isinstance(value, dict) else {}


def learned_profile(db: Session, email: str | None) -> preferences.PreferenceProfile:
    """The traveller's learned profile, or an empty one for a guest."""
    if not email:
        return preferences.PreferenceProfile()
    uid = _account_id(db, email)
    if uid is None:
        return preferences.PreferenceProfile()
    row = (db.query(UserPreferenceProfile)
             .filter(UserPreferenceProfile.user_id == uid).first())
    if row is None:
        return preferences.PreferenceProfile()
    return preferences.PreferenceProfile(
        scores=_loads_dict(row.scores_json), events_seen=row.events_seen or 0)


@app.get("/api/app/user/{email}/preference-profile")
def get_preference_profile(email: str, request: Request,
                           db: Session = Depends(get_db)):
    """What the system has learned, in the traveller's own words.

    Exposed because a personalisation layer that cannot be inspected is one
    nobody can correct or trust -- and because the blend of learned and stated
    is exactly what the ranker uses, so this is the honest answer to "why did
    it suggest that".
    """
    user = _caller_account(request, db, email)
    profile = learned_profile(db, user.email)
    stated = set(_travel_prefs_payload(user)["interests"])
    return {
        "scores": profile.scores,
        "events_seen": profile.events_seen,
        "confidence": preferences.confidence(profile),
        "effective": preferences.blend(profile, stated=stated),
    }


# ── Travel preferences ───────────────────────────────────────────────────────
def _travel_prefs_payload(user: User):
    def parse(raw):
        if not raw:
            return []
        try:
            value = pyjson.loads(raw)
        except (ValueError, TypeError):
            # A row hand-edited into nonsense must not break the profile
            # screen -- an unreadable preference is no preference.
            return []
        return [str(v) for v in value] if isinstance(value, list) else []

    return {
        "interests": parse(user.pref_interests),
        "dietary": parse(user.pref_dietary),
    }

@app.get("/api/app/user/{email}/travel-prefs")
def get_travel_prefs(email: str, request: Request,
                     db: Session = Depends(get_db)):
    user = _caller_account(request, db, email)
    return _travel_prefs_payload(user)

@app.put("/api/app/user/{email}/travel-prefs")
def update_travel_prefs(email: str, data: TravelPrefsSchema,
                        request: Request, db: Session = Depends(get_db)):
    user = _caller_account(request, db, email)
    if data.interests is not None:
        user.pref_interests = pyjson.dumps(
            [sanitize_text(str(i))[:60] for i in data.interests][:40])
    if data.dietary is not None:
        user.pref_dietary = pyjson.dumps(
            [sanitize_text(str(d))[:60] for d in data.dietary][:20])
    db.commit()
    db.refresh(user)
    return _travel_prefs_payload(user)

# ── Refer a friend ───────────────────────────────────────────────────────────
SITE_URL = "https://goyonders.com"

@app.get("/api/app/users/{email}/referral")
def get_referral_info(email: str, request: Request,
                      db: Session = Depends(get_db)):
    """The user's shareable referral code + invite copy. Exposes reward
    MESSAGING only — never any balance (coins stay hidden from users)."""
    user = _caller_account(request, db, email)
    if user.status != "Active":
        raise HTTPException(status_code=404, detail="User not found")
    # Referral rows are keyed by the lower-cased address (a MOVED table): a
    # case twin's key is not this account's, so it gets none of them.
    email = (user.email or "").strip().lower()
    own_key = _addresses_name_account(db, [email], user.email, user.id)
    code = _referral_code_for(db, user)
    rows = (db.query(Referral)
            .filter(Referral.referrer_email == email)
            .order_by(Referral.id.desc()).all()) if own_key else []
    # Who actually joined on this code. Only the username and the date — the
    # referrer invited them, which does not entitle them to that person's
    # email address. A friend who has since deleted their account shows as
    # "(left GoYo)" rather than vanishing, so the count still adds up.
    friends = []
    for r in rows:
        u = db.query(User).filter(User.email == r.referred_email).first()
        friends.append({
            "user_name": (u.user_name if u and u.status != "Deleted"
                          else "(left GoYo)"),
            "joined": (r.created_at or "")[:10],
            "active": bool(u and u.status == "Active"),
        })
    # Our own site, whose home page carries the Play badge. These links named
    # goyo.app, a domain nothing here owns or serves, so every invite sent its
    # recipient to whoever held it (audit 2026-10-31, finding 23). The code is in
    # the text as well: that is how a friend enters it at sign-up.
    link = f"{SITE_URL}/?ref={code}"
    return {
        "code": code,
        "reward_coins": REFERRAL_REWARD,
        "friends_joined": len(rows),
        "friends": friends,
        "share_link": link,
        "share_text": (
            f"Join me on GoYo — discover and complete amazing travel spots! "
            f"Use my code {code} when you sign up: {link}"
        ),
    }

# ── Support conversation ─────────────────────────────────────────────────────
SUPPORT_MAX_LEN = 2000
# The whole vocabulary of SupportThread.status. Two states on purpose: a
# conversation is either still someone's problem or it is not, and anything
# finer would be a workflow nobody asked for. "Open" is also what an absent
# thread row means, so it must stay the first entry and the default.
SUPPORT_STATUSES = ("Open", "Resolved")

class SupportSendSchema(BaseModel):
    email: str
    text: str

# Every message is a row in an inbox somebody reads, and there was no limit on how many
# one account could add (audit 2026-10-31, finding 11). Somebody asking for help sends
# a handful; the busiest account production has seen sent one.
_SUPPORT_BURST_LIMIT = 15           # messages per window per account
_SUPPORT_BURST_WINDOW_S = 600.0
_SUPPORT_DAY_LIMIT = 60             # ...and per day
_SUPPORT_DAY_WINDOW_S = 86400.0

@app.post("/api/app/support/messages")
def send_support_message(data: SupportSendSchema, request: Request,
                         db: Session = Depends(get_db)):
    """Ask a question. Requires a session token — support threads are tied to
    an account so the reply has somewhere to go."""
    who = require_self(request, data.email)
    # Counted only once the token is proven, or a stranger could spend somebody
    # else's allowance by posting in their name.
    _spend("support", who, _SUPPORT_BURST_LIMIT, _SUPPORT_BURST_WINDOW_S)
    _spend("support_day", who, _SUPPORT_DAY_LIMIT, _SUPPORT_DAY_WINDOW_S)
    text = sanitize_text(data.text).strip()[:SUPPORT_MAX_LEN]
    if not text:
        raise HTTPException(status_code=400, detail="Message is empty")
    msg = SupportMessage(user_email=data.email.strip().lower(), sender="user",
                         text=text, created_at=datetime.now().isoformat(),
                         read=False)
    db.add(msg)
    db.commit()
    return {"status": "sent", "id": msg.id}

@app.get("/api/app/support/messages/{email}")
def get_support_messages(email: str, request: Request,
                         db: Session = Depends(get_db)):
    """The traveller's own thread. Opening it marks support's replies read."""
    require_self(request, email)
    email = email.strip().lower()
    rows = (db.query(SupportMessage)
            .filter(SupportMessage.user_email == email)
            .order_by(SupportMessage.id.asc()).all())
    for r in rows:
        if r.sender == "support" and not r.read:
            r.read = True
    db.commit()
    # This is the only thread an app from before cases (1.0.5 and earlier)
    # can show, so its case messages come in here too, each marked with its
    # case; replies from it land in the general thread.
    cases = dict(db.query(SupportConversation.id, PhotoReport.case_ref)
                 .join(PhotoReport, PhotoReport.id == SupportConversation.case_id)
                 .filter(SupportConversation.id.in_(
                     {r.conversation_id for r in rows if r.conversation_id}
                     or [-1])))

    def shown(r):
        words = r.text or "[Image]"
        ref = cases.get(r.conversation_id) if r.conversation_id else None
        return f"[Report {ref}] {words}" if ref else words
    return {"messages": [
        {"id": r.id, "sender": r.sender, "text": shown(r),
         "created_at": r.created_at} for r in rows]}

@app.get("/api/app/support/unread/{email}")
def get_support_unread(email: str, request: Request,
                       db: Session = Depends(get_db)):
    """Badge count for unread replies, so the profile page can show a dot."""
    require_self(request, email)
    n = (db.query(SupportMessage)
         .filter(SupportMessage.user_email == email.strip().lower(),
                 SupportMessage.sender == "support",
                 SupportMessage.read == False).count())
    return {"unread": n}

# ── Case files: evidence and support attachments ─────────────────────────────
CASE_FILE_UPLOADS_PER_HOUR = 30


def _upload_bytes(file: UploadFile) -> bytes:
    return file.file.read(CASE_FILE_MAX_BYTES + 1)


@app.post("/api/app/support/files")
def upload_support_file(request: Request, file: UploadFile = File(...),
                        db: Session = Depends(get_db)):
    """One image for a report or a support message. Returns a token, which a
    report or message then claims; a token nothing claims is swept after a
    day. The image itself is private (_store_case_file)."""
    user = _caller_account(request, db)
    _spend("case_file", f"acct:{user.id}", CASE_FILE_UPLOADS_PER_HOUR, 3600.0)
    row = _store_case_file(db, _upload_bytes(file), uploader="traveller",
                           uploader_id=user.id, user_id=user.id)
    db.commit()
    return {"file_token": row.ref, "width": row.width, "height": row.height,
            "bytes": row.bytes}


@app.get("/api/app/support/files/{ref}")
def read_support_file(ref: str, request: Request,
                      db: Session = Depends(get_db)):
    """A traveller's own upload, or a file an admin sent into one of their
    conversations. Anything else is a 404: it does not say whether the file
    exists."""
    user = _caller_account(request, db)
    row = db.query(CaseFile).filter(CaseFile.ref == ref).first()
    mine = row is not None and row.deleted_at is None and (
        row.uploader_id == user.id if row.uploader == "traveller"
        else row.user_id == user.id and row.claimed_at is not None)
    if not mine:
        raise HTTPException(status_code=404, detail="File not found")
    return _case_file_response(row)


@app.post("/api/admin/support/files")
def admin_upload_support_file(request: Request, file: UploadFile = File(...),
                              admin: str = Depends(require_perm("case.message")),
                              db: Session = Depends(get_db)):
    """An image an admin will attach to a message. Unclaimed, and readable by
    no traveller, until a message sends it."""
    me = _caller_account(request, db)
    row = _store_case_file(db, _upload_bytes(file), uploader="admin",
                           uploader_id=me.id, user_id=None)
    db.commit()
    return {"file_token": row.ref, "width": row.width, "height": row.height,
            "bytes": row.bytes}


@app.get("/api/admin/support/files/{ref}")
def admin_read_support_file(ref: str, request: Request,
                            admin: str = Depends(require_perm("case.view")),
                            db: Session = Depends(get_db)):
    """A case file. What a traveller sent needs evidence.view, and each
    admin's first look in an hour goes on the case's timeline; an admin's own
    attachments need only case.view. 410 once deleted."""
    row = db.query(CaseFile).filter(CaseFile.ref == ref).first()
    if row is None:
        raise HTTPException(status_code=404, detail="File not found")
    if row.uploader == "traveller":
        if not admin_roles.has(admin_role_of(request), "evidence.view"):
            raise HTTPException(status_code=403, detail=ADMIN_ROLE_REFUSAL)
    if row.deleted_at:
        raise HTTPException(status_code=410,
                            detail="Deleted after its case was solved")
    response = _case_file_response(row)
    if row.uploader == "traveller" and row.case_id is not None:
        now = datetime.now()
        seen = db.query(CaseEvent.id).filter(
            CaseEvent.case_id == row.case_id,
            CaseEvent.event == "evidence_viewed",
            CaseEvent.actor == admin, CaseEvent.to_value == row.ref,
            CaseEvent.at >= (now - timedelta(hours=1)).isoformat()).first()
        if not seen:
            db.add(CaseEvent(case_id=row.case_id, at=now.isoformat(),
                             actor=admin, event="evidence_viewed",
                             to_value=row.ref))
            db.commit()
    return response


# ── Support conversations (case-support, 2026-12-06) ────────────────────────
# The app knows a conversation by its ref: "general" (the traveller's own
# thread: their messages with no conversation_id, everything from before
# cases) or a case conversation's random ref. It never sees a message, case,
# photo, place or account id, an admin's address, an internal note, or
# anything of the other party's.
GENERAL_REF = "general"
SUPPORT_FILES_PER_MESSAGE = 3
SUPPORT_HISTORY = 200           # newest messages a conversation returns
SUPPORT_PREVIEW = 120
SUPPORT_NOTICE_BODY = "Sent you a message."


def _message_key(msg_id: int) -> str:
    """What the app keys a message by: stable, and not its id."""
    return hmac.new(JWT_SECRET_KEY.encode(), f"support-message:{msg_id}".encode(),
                    hashlib.sha256).hexdigest()[:20]


def _identity_names(db: Session) -> dict:
    return dict(db.query(SupportIdentity.key, SupportIdentity.display_name))


def _sender_name(names: dict, key) -> str:
    return names.get(key or DEFAULT_SUPPORT_IDENTITY) or "GoYo Chat Support"


def _app_message(m, names: dict, files) -> dict:
    support = m.sender == "support"
    return {"key": _message_key(m.id), "from": "support" if support else "me",
            "sender_name": _sender_name(names, m.identity) if support else None,
            "official": support, "kind": m.kind or "text", "text": m.text or "",
            "files": [{"ref": f.ref, "width": f.width, "height": f.height,
                       "deleted": bool(f.deleted_at)} for f in files],
            "created_at": m.created_at}


def _support_bell(db: Session, address: str, ref: str, title: str) -> None:
    """One bell row per conversation: an unseen one is refreshed, not
    repeated. Type "admin", which every app build shows as a notice; `kind`
    and `ref` let newer ones open the conversation. Never the text."""
    payload = pyjson.dumps({"title": title, "body": SUPPORT_NOTICE_BODY,
                            "kind": "support_message", "ref": ref})
    row = (db.query(ConnectNotification)
           .filter(ConnectNotification.user_email == address,
                   ConnectNotification.type == "admin",
                   ConnectNotification.seen == False,          # noqa: E712
                   ConnectNotification.payload.contains(
                       '"kind": "support_message"', autoescape=True),
                   ConnectNotification.payload.contains(
                       f'"ref": "{ref}"', autoescape=True))
           .first())
    if row is not None:
        row.payload, row.created_at = payload, _now_str()
    else:
        db.add(ConnectNotification(user_email=address, type="admin",
                                   created_at=_now_str(), seen=False,
                                   pinned=False, payload=payload))


def _post_support_message(db: Session, *, user: "User", conversation,
                          sender: str, text: str = "", files=(),
                          identity: Optional[str] = None,
                          author: Optional[str] = None, kind: str = "text",
                          notify: bool = True) -> "SupportMessage":
    """Write one message into `conversation` (None: the traveller's general
    thread), give it `files` (rows _claim_case_files already checked), and
    commit. Every support message goes through here.

    From support, unless `notify` is off, the traveller is told: a bell row
    (_support_bell) if they keep in-app notices on, and after the commit a
    push and their live socket, all naming the conversation by its ref and
    none saying what the message is. `author` is the admin who wrote it and
    stays on the server."""
    now = datetime.now().isoformat()
    address = (user.email or "").strip().lower()
    support = sender == "support"
    msg = SupportMessage(
        user_email=address, sender=sender, text=text, created_at=now,
        read=False, conversation_id=conversation.id if conversation else None,
        identity=(identity or DEFAULT_SUPPORT_IDENTITY) if support else None,
        author_email=author if support else None, kind=kind)
    db.add(msg)
    db.flush()
    for f in files:
        f.message_id, f.user_id, f.claimed_at = msg.id, user.id, now
        f.conversation_id = conversation.id if conversation else None
        f.case_id = conversation.case_id if conversation else None
    if conversation is not None:
        conversation.updated_at = now
    ref = conversation.ref if conversation is not None else GENERAL_REF
    tell = support and notify and user.status == "Active"
    title = _sender_name(_identity_names(db), msg.identity) if tell else None
    if tell and user.notif_in_app is not False:
        _support_bell(db, user.email, ref, title)
    db.commit()
    if tell:
        _push_to_devices(db, [user.email], "support", {"title": title, "ref": ref})
        _connect_ws.push(address, {"type": "support", "ref": ref})
    return msg


def _app_conversation(db: Session, user: "User", ref: str):
    """(conversation or None for the general thread, the traveller's
    address). A ref that is not theirs is a 404, the same as one that does
    not exist."""
    address = (user.email or "").strip().lower()
    if ref == GENERAL_REF:
        return None, address
    conv = db.query(SupportConversation).filter(
        SupportConversation.ref == ref,
        SupportConversation.user_id == user.id).first()
    if conv is None:
        raise HTTPException(status_code=404, detail="Conversation not found")
    return conv, address


def _category_labels(db: Session) -> dict:
    labels = dict(PHOTO_REPORT_REASONS)
    labels.update(dict(db.query(ReportCategory.key, ReportCategory.label)))
    return labels


def _case_image(photo, place, party: str):
    """(image, image_state) for a case header. The reporter sees the photo
    only while the public wall would; its owner sees their own photo until
    it is deleted. image_state: None, "hidden" or "removed"."""
    if photo is None:
        return None, "removed"
    held = photo.moderation_status not in (None, "approved")
    if party == "owner":
        return photo.image_url, ("hidden" if held else None)
    if held or place is None or place.status != "approved":
        return None, "hidden"
    return photo.image_url, None


def _owner_action(db: Session, report, address: str):
    """The action taken in this case on its owner, while in force: what they
    are told (its reason is written for them) and whether they may appeal."""
    action = next((a for a in _live_actions_of(db, address)
                   if a.case_id == report.id), None)
    if action is None:
        return None
    appeal = db.query(ModerationAppeal).filter(
        ModerationAppeal.action_id == action.id).first()
    return {"kind": action.kind, "reason": action.reason,
            "expires_at": action.expires_at, "can_appeal": appeal is None,
            "appeal_status": appeal.status if appeal else None}


def _case_header(db: Session, conv, labels: dict, address: str):
    report = db.get(PhotoReport, conv.case_id) if conv.case_id else None
    if report is None:
        return None
    photo = db.get(VisitPhoto, report.photo_id) if report.photo_id else None
    place = db.get(Place, report.place_id) if report.place_id else None
    image, state = _case_image(photo, place, conv.party)
    status = _case_status_of(report)
    header = {"case_ref": report.case_ref, "place_name": report.place_name,
              "category_label": labels.get(report.reason, report.reason),
              "status_label": CASE_STATUS_LABELS.get(status, status),
              "solved": status in CASE_SOLVED, "image": image,
              "image_state": state, "role": conv.party}
    if conv.party == "owner":
        header["action"] = _owner_action(db, report, address)
    return header


def _conversation_items(db: Session, user: "User", convs: list,
                        with_general: bool) -> list:
    """The conversations as the app lists them: the general thread first
    (always there: it is where a question is asked), then cases, latest
    activity first."""
    address = (user.email or "").strip().lower()
    mine = SupportMessage.user_email == address
    unread = dict(db.query(SupportMessage.conversation_id,
                           func.count(SupportMessage.id))
                  .filter(mine, SupportMessage.sender == "support",
                          SupportMessage.read == False)        # noqa: E712
                  .group_by(SupportMessage.conversation_id))
    last_ids = [i for (i,) in db.query(func.max(SupportMessage.id))
                .filter(mine).group_by(SupportMessage.conversation_id)]
    last = {m.conversation_id: m for m in db.query(SupportMessage)
            .filter(SupportMessage.id.in_(last_ids or [-1]))}
    labels = _category_labels(db)

    def item(key, ref, conv):
        m = last.get(key)
        return {"ref": ref, "kind": "case" if conv is not None else "general",
                "title": "GoYo Chat Support",
                "status": conv.status if conv is not None else None,
                "unread": unread.get(key, 0),
                "last_at": m.created_at if m else None,
                "last_text": ((m.text or "Image")[:SUPPORT_PREVIEW]
                              if m else None),
                "last_from": (("support" if m.sender == "support" else "me")
                              if m else None),
                "case": (_case_header(db, conv, labels, address)
                         if conv is not None else None)}

    cases = sorted((item(c.id, c.ref, c) for c in convs),
                   key=lambda i: i["last_at"] or "", reverse=True)
    return ([item(None, GENERAL_REF, None)] if with_general else []) + cases


@app.get("/api/app/support/conversations")
def app_support_conversations(request: Request, db: Session = Depends(get_db)):
    """The traveller's conversations with GoYo Chat Support. Works without
    a Connect profile: it needs only the account."""
    user = _caller_account(request, db)
    convs = db.query(SupportConversation).filter(
        SupportConversation.user_id == user.id).all()
    return {"conversations": _conversation_items(db, user, convs, True)}


@app.get("/api/app/support/conversations/{ref}/messages")
def app_support_conversation_messages(ref: str, request: Request,
                                      db: Session = Depends(get_db)):
    """One conversation, newest SUPPORT_HISTORY messages, oldest first.
    Opening it marks support's messages in it read."""
    user = _caller_account(request, db)
    conv, address = _app_conversation(db, user, ref)
    where = and_(SupportMessage.user_email == address,
                 SupportMessage.conversation_id == conv.id if conv is not None
                 else SupportMessage.conversation_id.is_(None))
    db.query(SupportMessage).filter(
        where, SupportMessage.sender == "support",
        SupportMessage.read == False).update(                  # noqa: E712
        {SupportMessage.read: True}, synchronize_session=False)
    db.commit()
    rows = (db.query(SupportMessage).filter(where)
            .order_by(SupportMessage.id.desc()).limit(SUPPORT_HISTORY).all())[::-1]
    files: dict = {}
    for f in db.query(CaseFile).filter(
            CaseFile.message_id.in_([m.id for m in rows] or [-1])):
        files.setdefault(f.message_id, []).append(f)
    names = _identity_names(db)
    [header] = _conversation_items(db, user, [conv] if conv else [],
                                   conv is None)
    return {"conversation": header,
            "messages": [_app_message(m, names, files.get(m.id, []))
                         for m in rows]}


class SupportPostSchema(BaseModel):
    text: Optional[str] = ""
    file_tokens: Optional[List[str]] = None


@app.post("/api/app/support/conversations/{ref}/messages")
def app_support_post(ref: str, data: SupportPostSchema, request: Request,
                     db: Session = Depends(get_db)):
    """Write to GoYo Chat Support: words, up to SUPPORT_FILES_PER_MESSAGE of
    the traveller's own uploads, or both. Shares the general thread's
    allowance (15 in 10 minutes, 60 a day)."""
    user = _caller_account(request, db)
    conv, address = _app_conversation(db, user, ref)
    _spend("support", address, _SUPPORT_BURST_LIMIT, _SUPPORT_BURST_WINDOW_S)
    _spend("support_day", address, _SUPPORT_DAY_LIMIT, _SUPPORT_DAY_WINDOW_S)
    text_ = sanitize_text(data.text or "").strip()
    if len(text_) > SUPPORT_MAX_LEN:
        raise HTTPException(
            status_code=400,
            detail=f"Keep a message under {SUPPORT_MAX_LEN:,} characters")
    files = _claim_case_files(db, data.file_tokens, user.id,
                              SUPPORT_FILES_PER_MESSAGE)
    if not text_ and not files:
        raise HTTPException(status_code=400, detail="Message is empty")
    msg = _post_support_message(db, user=user, conversation=conv,
                                sender="user", text=text_, files=files)
    return {"message": _app_message(msg, _identity_names(db), files)}


class CaseAppealSchema(BaseModel):
    text: str


@app.post("/api/app/support/conversations/{ref}/appeal")
def app_support_appeal(ref: str, data: CaseAppealSchema, request: Request,
                       db: Session = Depends(get_db)):
    """The photo's owner appeals the action taken in their case, once, while
    it is in force: the same rules as /api/moderation/appeals, with the
    action found on the server, so no id is ever sent."""
    user = _caller_account(request, db)
    conv, address = _app_conversation(db, user, ref)
    report = (db.get(PhotoReport, conv.case_id)
              if conv is not None and conv.party == "owner" and conv.case_id
              else None)
    action = next((a for a in _live_actions_of(db, address)
                   if report is not None and a.case_id == report.id), None)
    if action is None:
        raise HTTPException(status_code=404, detail="Nothing to appeal")
    text_ = sanitize_text(data.text or "").strip()
    if not text_ or len(text_) > APPEAL_MAX_CHARS:
        raise HTTPException(status_code=422,
                            detail=f"Write up to {APPEAL_MAX_CHARS} characters.")
    if db.query(ModerationAppeal.id).filter(
            ModerationAppeal.action_id == action.id).first():
        raise HTTPException(status_code=409, detail="You've already appealed this.")
    db.add(ModerationAppeal(action_id=action.id, user_email=address,
                            text=text_, status="Open", created_at=_iso_now()))
    db.add(CaseEvent(case_id=report.id, at=datetime.now().isoformat(),
                     actor="owner", event="appeal_filed",
                     to_value=action.kind))
    try:
        db.commit()
    except IntegrityError:
        db.rollback()
        raise HTTPException(status_code=409, detail="You've already appealed this.")
    _audit(address, "moderation_appeal_filed", target=f"action:{action.id}")
    return {"status": "Open"}


SUPPORT_PAGE_SIZE_DEFAULT = 25
# There is no "all". The endpoint this replaced had no limit of any kind --
# every message ever sent, assembled into every conversation's full history --
# and a page_size the caller can open up would put that straight back.
SUPPORT_PAGE_SIZE_MAX = 100

def _support_status_expr():
    """`COALESCE(status, 'Open')`, which is the ONLY safe way to read a
    thread's status.

    support_threads rows are lazy: most conversations have no row at all, so
    `SupportThread.status == "Open"` excludes every conversation nobody has
    touched -- and an operator reads the resulting empty list as "no work".
    """
    return func.coalesce(SupportThread.status, "Open")

def _support_unread_case():
    """1 for a question still waiting on a reply, 0 for anything else.

    COALESCE on `read` because the Python loop this replaces counted a NULL as
    unread (`not None` is True) and `read = false` would not -- the number in
    the page header has to keep meaning exactly what it meant before.
    """
    return case(
        (and_(SupportMessage.sender == "user",
              func.coalesce(SupportMessage.read, False) == False), 1),  # noqa: E712
        else_=0)

def _support_previews(db: Session, addresses: list) -> dict:
    """{address: the newest message's text} for one page, in ONE query.

    The window does the picking inside the database, so this returns one row
    per address instead of one per message. A correlated subquery per row, or
    a lookup inside the loop that renders the page, would reinstate the
    per-thread query this rebuild exists to remove -- and would still produce
    the right previews, which is why the test counts statements.
    """
    if not addresses:
        return {}
    ranked = (db.query(
                  SupportMessage.user_email.label("email"),
                  SupportMessage.text.label("text"),
                  func.row_number().over(
                      partition_by=SupportMessage.user_email,
                      # Same ordering as the MAX(created_at) the list sorts
                      # on, or the preview could belong to a different message
                      # than last_at reports.
                      order_by=[SupportMessage.created_at.desc(),
                                SupportMessage.id.desc()]).label("row_no"))
              .filter(SupportMessage.user_email.in_(addresses)).subquery())
    return {r.email: r.text for r in
            db.query(ranked.c.email, ranked.c.text)
              .filter(ranked.c.row_no == 1).all()}

@app.get("/api/admin/support")
def admin_support_threads(page: int = 1,
                          page_size: int = SUPPORT_PAGE_SIZE_DEFAULT,
                          status: str = "", assignee: str = "",
                          db: Session = Depends(get_db)):
    """One page of conversation SUMMARIES, most recently active first.

    No messages: the history of a conversation arrives from
    GET /api/admin/support/{email} when one is opened. What this endpoint used
    to do -- load every message ever sent, build every conversation complete
    with its transcript, then run one `users` lookup per thread, all of it
    polled every 30 seconds -- made the response scale with total message
    volume. It now scales with the page.

    Five statements, whatever the page holds: the page, its previews, the
    total, `waiting` and the counts. `waiting` and `counts` are over the whole
    table on purpose -- the header has always said how many conversations are
    waiting, and a number that quietly became "waiting on this page" would
    shrink as the admin paged forward with nothing to say so.
    """
    status_expr = _support_status_expr()
    # A thread is still whatever you get by grouping the messages; the row in
    # support_threads only decorates it, which is why the grouping comes first
    # and the two LEFT JOINs hang off it.
    grouped = (db.query(SupportMessage.user_email.label("email"),
                        func.max(SupportMessage.created_at).label("last_at"),
                        func.sum(_support_unread_case()).label("unread"))
               .group_by(SupportMessage.user_email)
               .subquery())
    query = (db.query(grouped.c.email, grouped.c.last_at, grouped.c.unread,
                      status_expr.label("status"),
                      SupportThread.assignee_email, User.user_name)
             .select_from(grouped)
             .outerjoin(SupportThread,
                        SupportThread.user_email == grouped.c.email)
             # The join that kills the N+1: the traveller's name arrives with
             # the page instead of one query per thread.
             .outerjoin(User, User.email == grouped.c.email))

    wanted = (status or "").strip()
    if wanted:   # "" is the segment's "All", not a search for a blank status
        if wanted not in SUPPORT_STATUSES:
            # 400, not an empty page. An impossible status matches nothing,
            # and a 200 with total 0 -- sitting beside `counts` that say 39
            # are Open -- cannot be told apart from a filter that genuinely
            # matched nothing. The feedback endpoint answers an impossible
            # filter the same way, after the same thing was found there.
            raise HTTPException(status_code=400, detail="Unknown status")
        query = query.filter(status_expr == wanted)
    who = (assignee or "").strip()
    if who:
        query = query.filter(SupportThread.assignee_email == who)

    total = query.count()
    page_size = max(1, min(page_size, SUPPORT_PAGE_SIZE_MAX))
    page = max(1, page)
    # email breaks ties, so two conversations whose newest messages share a
    # timestamp keep a stable order and neither slips between two pages.
    rows = (query.order_by(grouped.c.last_at.desc(), grouped.c.email.asc())
            .limit(page_size).offset((page - 1) * page_size).all())

    previews = _support_previews(db, [r.email for r in rows])
    threads = [{"email": r.email,
                # Falls back to the address: a null here renders as a blank
                # line, and support conversations outlive accounts.
                "user_name": r.user_name or r.email,
                "last_at": r.last_at,
                "preview": previews.get(r.email, ""),
                "unread": int(r.unread or 0),
                "status": r.status,
                "assignee_email": r.assignee_email} for r in rows]

    waiting = (db.query(func.count(func.distinct(SupportMessage.user_email)))
               .filter(SupportMessage.sender == "user",
                       func.coalesce(SupportMessage.read, False) == False)  # noqa: E712
               .scalar() or 0)

    # Every status present even at zero, so a missing key never has to be read
    # as "none". Counted over conversations rather than messages, and through
    # the same COALESCE as the filter -- group by the raw column instead and
    # every untouched conversation lands under a null key, so the chips and
    # the list disagree and neither is wrong.
    counts = {s: 0 for s in SUPPORT_STATUSES}
    for value, n in (db.query(status_expr,
                              func.count(func.distinct(
                                  SupportMessage.user_email)))
                     .select_from(SupportMessage)
                     .outerjoin(SupportThread,
                                SupportThread.user_email ==
                                SupportMessage.user_email)
                     .group_by(status_expr).all()):
        if value in counts:
            counts[value] = n

    return {"threads": threads, "total": total, "page": page,
            "page_size": page_size, "waiting": waiting, "counts": counts}

class SupportReplySchema(BaseModel):
    email: str
    text: str

class AdminNoticeSchema(BaseModel):
    title: str
    body: str = ""
    # Blank sends to everyone; an address sends to one person.
    email: str = ""

@app.post("/api/admin/notices")
def admin_send_notice(data: AdminNoticeSchema,
                      actor: str = Depends(admin_actor),
                      db: Session = Depends(get_db)):
    """Send a notice from the GoYo team into the in-app notification centre.

    These are pinned: unlike a match or a message, they survive being viewed
    and the one-hour grace period, and leave only when the traveller clears
    their notifications. That is the whole point — it is the channel for
    things people must not miss, so it must not expire on its own.
    """
    title = sanitize_text(data.title).strip()[:120]
    if not title:
        raise HTTPException(status_code=400, detail="Title is required")
    body = sanitize_text(data.body).strip()[:600]
    payload = pyjson.dumps({"title": title, "body": body})

    one = (data.email or "").strip().lower()
    if one:
        # Answering people one at a time is support work, so the budget here is
        # wide; it exists so that a loop over the user list cannot become a
        # broadcast by another route (audit 2026-11-07, A6).
        _admin_budget("admin_notice", actor, ADMIN_NOTICE_BUDGET,
                      ADMIN_NOTICE_WINDOW_S,
                      "Too many notices in the last hour — try again later")
        recipients = [one] if db.query(User).filter(
            User.email == one).first() else []
        if not recipients:
            raise HTTPException(status_code=404, detail="No such user")
    else:
        # A pinned row for every traveller plus a push to every phone they
        # own, and nothing takes it back: the tighter of the two budgets.
        _admin_budget("admin_broadcast", actor, ADMIN_BROADCAST_BUDGET,
                      ADMIN_NOTICE_WINDOW_S,
                      "Too many broadcasts in the last hour — try again later")
        # Everyone with a live account. Deleted/suspended addresses would only
        # accumulate rows nobody will ever read.
        recipients = [r[0] for r in db.query(User.email)
                      .filter(User.status == "Active").all()]

    now = _now_str()
    for who in recipients:
        db.add(ConnectNotification(user_email=who, type="admin",
                                   payload=payload, created_at=now,
                                   seen=False, pinned=True))
    db.commit()
    _push_to_devices(db, recipients, "admin", {"title": title, "body": body})
    _audit(actor, "admin_notice",
           target=one or f"{len(recipients)} travellers", detail=title)
    return {"status": "sent", "recipients": len(recipients)}

@app.post("/api/admin/support/reply")
def admin_support_reply(data: SupportReplySchema,
                        actor: str = Depends(require_perm("case.message")),
                        db: Session = Depends(get_db)):
    text = sanitize_text(data.text).strip()[:SUPPORT_MAX_LEN]
    if not text:
        raise HTTPException(status_code=400, detail="Reply is empty")
    email = data.email.strip().lower()
    # The same rule the sibling PATCH applies (and the detail GET before it):
    # no messages and no thread row is not a conversation. Without this a typo
    # in the address fabricated one -- an admin's words stored against a
    # stranger, plus a support_threads row keyed on their email (audit
    # 2026-11-07, A7). Checked BEFORE anything is added, so a refused reply
    # writes nothing. It is "messages OR a row", not "messages", so a
    # conversation whose messages were purged can still be answered.
    #
    # This is therefore not the way to START a conversation with someone who
    # has never written in: the reply box only ever opens on an existing
    # thread, and the broadcast notice composer is the tool for reaching
    # everyone else.
    known = (db.query(SupportMessage.id)
               .filter(SupportMessage.user_email == email).first() is not None
             or db.query(SupportThread.user_email)
                  .filter(SupportThread.user_email == email).first() is not None)
    if not known:
        raise HTTPException(status_code=404, detail="No such conversation")
    db.add(SupportMessage(user_email=email, sender="support", text=text,
                          created_at=datetime.now().isoformat(), read=False))
    # The traveller's questions are answered — stop them counting as waiting.
    (db.query(SupportMessage)
       .filter(SupportMessage.user_email == email,
               SupportMessage.sender == "user")
       .update({SupportMessage.read: True}, synchronize_session=False))
    # Touch the thread record, get-or-create: rows are lazy, so for most
    # conversations a reply is the first thing that ever happens to one.
    # The status is deliberately NOT changed -- answering someone is not
    # closing them out, and resolving here would silently shut threads an
    # admin meant to keep open, with nothing in the audit log that they
    # chose to.
    thread = (db.query(SupportThread)
              .filter(SupportThread.user_email == email).first())
    if thread is None:
        thread = SupportThread(user_email=email, status="Open")
        db.add(thread)
    thread.updated_at = datetime.now().isoformat()
    db.commit()
    _audit(actor, "support_reply", target=email)
    return {"status": "sent"}

# ROUTE ORDER: FastAPI matches in declaration order, and an address is just a
# path segment -- /api/admin/support/{email} matches "reply", "export.csv" or
# anything else somebody adds later. Every literal /api/admin/support/<word>
# route must therefore be declared ABOVE the one below, as the feedback routes
# are. (The reply route above survives today only because it is a POST; a
# literal GET added below this line would be swallowed silently.)
SUPPORT_MESSAGE_MAX = 200

def _support_thread_payload(db: Session, address: str, row) -> dict:
    """One thread record: the shape BOTH the detail GET and the PATCH return,
    so the page keeps a single type for the two and a resolve can drop its
    response straight into the state the fetch filled.

    One function rather than two dict literals, because the second literal is
    where a field gets added to one response and quietly missed from the
    other. `row` may be None -- that is the lazy rule, not an error.
    """
    u = db.query(User).filter(User.email == address).first()
    return {
        "email": address,
        "user_name": u.user_name if u else address,
        # The same COALESCE the list uses, in Python: an absent row -- and
        # a row whose status was never set -- both mean Open.
        "status": (row.status if row and row.status else "Open"),
        "assignee_email": row.assignee_email if row else None,
        "resolved_at": row.resolved_at if row else None,
        "updated_at": row.updated_at if row else None,
    }

@app.get("/api/admin/support/{email}")
def admin_support_thread(email: str, db: Session = Depends(get_db)):
    """One conversation: its thread record and its messages.

    The newest SUPPORT_MESSAGE_MAX messages, handed back oldest first -- a
    transcript reads top to bottom, and the question being answered is at the
    bottom. So the cap takes the newest and then reverses them; ordering
    ascending and limiting would return the right number of messages and hide
    everything recent, which is the opposite of what the cap is for.

    Reading changes nothing: no thread row is created, and no message is
    marked read. Sending a reply remains the only thing that clears the
    unread count.
    """
    address = (email or "").strip().lower()
    rows = (db.query(SupportMessage)
            .filter(SupportMessage.user_email == address)
            .order_by(SupportMessage.created_at.desc(),
                      SupportMessage.id.desc())
            .limit(SUPPORT_MESSAGE_MAX).all())
    rows.reverse()
    row = (db.query(SupportThread)
           .filter(SupportThread.user_email == address).first())
    if not rows and row is None:
        # Both, not either: a conversation whose messages were purged still
        # has a thread record the list may be showing, and 404ing on it would
        # leave the admin unable to open something they can see.
        raise HTTPException(status_code=404, detail="No such conversation")

    return {
        "thread": _support_thread_payload(db, address, row),
        "messages": [{"id": r.id, "sender": r.sender, "text": r.text,
                      "created_at": r.created_at, "read": bool(r.read)}
                     for r in rows],
    }

class SupportThreadUpdateSchema(BaseModel):
    status: Optional[str] = None
    assignee_email: Optional[str] = None

# ROUTE ORDER: this is a second /api/admin/support/{email} route and is bound
# by exactly the same rule as the GET above -- a literal
# /api/admin/support/<word> added later must go ABOVE both, or the address
# parameter swallows it.
@app.patch("/api/admin/support/{email}")
def admin_update_support_thread(email: str, data: SupportThreadUpdateSchema,
                                actor: str = Depends(require_perm("case.manage")),
                                db: Session = Depends(get_db)):
    """Resolve, reopen or assign one conversation.

    Get-or-create: support_threads rows are lazy and never backfilled, so
    most conversations have no row and this is what brings one into being --
    but only for an address that is actually in support, on the same test the
    detail GET uses. 404 otherwise.

    A field left out means leave it alone -- the page sends what it edited,
    and assigning someone must not also reopen a thread. `assignee_email` is
    the one field where an explicit null clears, because the picker's
    "nobody" has no sensible string, which is why its presence is read from
    the request body rather than from "is not None" like the status. Both
    follow the Feedback patch, down to reusing its Active-Admin lookup.

    Everything is validated BEFORE the row is fetched, so a rejected patch
    cannot leave a freshly created thread record behind as its only trace.
    """
    address = (email or "").strip().lower()
    status = None
    if data.status is not None:
        if data.status not in SUPPORT_STATUSES:
            raise HTTPException(status_code=400, detail="Unknown status")
        status = data.status

    sets_assignee = "assignee_email" in data.model_fields_set
    assignee = None
    if sets_assignee:
        asked = sanitize_text(data.assignee_email or "").strip()
        if asked:
            assignee = _active_admin_addresses(db).get(asked.lower())
            if assignee is None:
                # 400 rather than 404, as Feedback does: the picker holds
                # Active Admins only, so anything else is a stale page or a
                # hand-made request -- and a conversation handed to someone
                # who cannot sign in looks owned while nobody owns it.
                raise HTTPException(status_code=400,
                                    detail="Assignee must be an active admin")

    row = (db.query(SupportThread)
           .filter(SupportThread.user_email == address).first())
    if row is None:
        has_messages = (db.query(SupportMessage.id)
                        .filter(SupportMessage.user_email == address)
                        .first() is not None)
        if not has_messages:
            # The detail GET's rule exactly: no messages and no row is not a
            # conversation. Without this, a typo in the address writes a
            # stranger's email into support_threads -- a personal-data row
            # for someone who never contacted support.
            raise HTTPException(status_code=404,
                                detail="No such conversation")
        row = SupportThread(user_email=address, status="Open")
        db.add(row)

    now = datetime.now().isoformat()
    if status is not None:
        row.status = status
        # Cleared on reopening rather than merely ignored: a reopened thread
        # that kept its stamp still reads as closed to anything counting
        # resolutions.
        row.resolved_at = now if status == "Resolved" else None
    if sets_assignee:
        row.assignee_email = assignee
    row.updated_at = now
    db.commit()
    db.refresh(row)
    _audit(actor, "support_thread_update", target=address, detail=row.status)
    return {"thread": _support_thread_payload(db, address, row)}

# ── Tester feedback ──────────────────────────────────────────────────────────
FEEDBACK_KINDS = ("bug", "idea", "praise", "other")
FEEDBACK_STATUSES = ("New", "Planned", "Fixed", "Won't fix")
# Triage vocabularies. Priority is "when will we do it", severity is "how bad
# is it when it happens" -- kept separate because a cosmetic bug on the sign-up
# screen can still be urgent, and a critical one in a hidden corner may not be.
FEEDBACK_PRIORITIES = ("Low", "Normal", "High", "Urgent")
FEEDBACK_SEVERITIES = ("Cosmetic", "Minor", "Major", "Critical")
FEEDBACK_MAX_LEN = 2000

class FeedbackSendSchema(BaseModel):
    # No email field on purpose: the account comes from the Bearer token only.
    # An "email" key in the body is dropped by pydantic's default extra=ignore.
    kind: str = "other"
    text: str = ""
    screen: str = ""
    install_id: str = ""
    app_version: str = ""
    platform: str = ""
    os_version: str = ""
    device_model: str = ""

def _ip_rate_limited(store: dict, ip: str, limit: int, window_s: float) -> bool:
    """Sliding-window limit per IP for the unauthenticated endpoints; True when
    this call is over it. Shared so the memory cap cannot drift between them."""
    now = time.time()
    hits = [t for t in store.get(ip, []) if now - t < window_s]
    if len(hits) >= limit:
        return True
    hits.append(now)
    if len(store) > 10000:   # cap memory under abuse
        store.clear()
    store[ip] = hits
    return False

# One scheme for the endpoints that cost something (audit 2026-10-31, finding 11):
# trip planning fans out to Nominatim, OSRM and Overpass, the place searches to
# Nominatim and Photon, and support messages, feedback and telemetry are rows in a
# database that holds 21 MB today. Each limiter is a named store of sliding windows
# in _RATE_STORES. In memory and per worker, like every limiter here; production runs
# one worker. The production volumes quoted beside the limits were read on 2026-10-31.
_RATE_STORES: dict = {}     # limiter name -> {key: [timestamps]}

def _spend(name: str, key: str, limit: int, window_s: float,
           detail: str = "Too many requests — try again in a few minutes") -> None:
    """Count one call against `key` in the limiter `name`, or raise 429 when `key`
    has already made `limit` of them in the last `window_s` seconds. Everybody at
    once is one key ("*"): a budget for the whole service."""
    if _ip_rate_limited(_RATE_STORES.setdefault(name, {}), key, limit, window_s):
        raise HTTPException(status_code=429, detail=detail,
                            headers={"Retry-After": str(int(window_s))})

def _ration(name: str, request: Request, per_account: int, per_ip: int,
            window_s: float) -> None:
    """`_spend` for whoever is asking. A signed-in caller is counted by account, so
    travellers behind one carrier address do not share an allowance; everyone else
    by address (`_ip_bucket`), with the larger allowance an address needs for that."""
    who = (bearer_email(request) or "").strip().lower()
    if who:
        _spend(name, f"acct:{who}", per_account, window_s)
    else:
        ip = request.client.host if request.client else None
        _spend(name, f"ip:{_ip_bucket(ip)}", per_ip, window_s)

def _spend_budget(name: str, cost: int, budget: int, window_s: float) -> bool:
    """Take `cost` from the service-wide budget `name` for the current window, or
    take nothing and return False when it would not fit. A fixed window: the count
    starts again when the window turns."""
    now = time.time()
    store = _RATE_STORES.setdefault(name, {})
    entry = store.get("*")
    if entry is None or now - entry[0] >= window_s:
        entry = store["*"] = [now, 0]
    if entry[1] + cost > budget:
        return False
    entry[1] += cost
    return True

_FEEDBACK_HITS: dict = {}           # ip -> [timestamps]
_FEEDBACK_LIMIT = 5                 # messages per window per IP
_FEEDBACK_WINDOW_S = 600.0
# ...and across every address, since an address is cheap to change. The busiest hour
# production has seen is 2 messages; every row is one somebody has to read.
_FEEDBACK_GLOBAL_LIMIT = 60         # messages per window, everybody
_FEEDBACK_GLOBAL_WINDOW_S = 3600.0

@app.post("/api/app/feedback")
def send_feedback(data: FeedbackSendSchema, request: Request,
                  db: Session = Depends(get_db)):
    """Feedback typed by a tester in the app.

    Unauthenticated on purpose: testers who never sign in are exactly the ones
    whose first impressions matter, and the support chat already needs an
    account. The account, when there is one, comes from the Bearer token only
    -- never from the body. Rate-limited per IP like telemetry, but far more
    tightly, since every accepted message is a row someone has to read.
    """
    ip = _ip_bucket(request.client.host if request.client else None)
    if _ip_rate_limited(_FEEDBACK_HITS, ip, _FEEDBACK_LIMIT, _FEEDBACK_WINDOW_S):
        raise HTTPException(status_code=429, detail="Slow down")
    text = sanitize_text(data.text).strip()[:FEEDBACK_MAX_LEN]
    if not text:
        raise HTTPException(status_code=400, detail="Feedback is empty")
    # Only a message that would become a row spends the shared allowance.
    _spend("feedback_all", "*", _FEEDBACK_GLOBAL_LIMIT, _FEEDBACK_GLOBAL_WINDOW_S,
           detail="Slow down")
    kind = data.kind if data.kind in FEEDBACK_KINDS else "other"
    account = bearer_account(request)
    owner = account[1] if account else None
    # Feedback stays open to the signed-out on purpose, so a token whose account
    # cannot be found makes it anonymous -- never an address with no owner.
    user_email = (account[0] or "").strip().lower() if owner is not None else None
    row = AppFeedback(
        install_id=sanitize_text(data.install_id).strip()[:64],
        user_email=user_email,
        user_id=owner,
        owner_state=(account_ownership.OWNED if owner is not None
                     else account_ownership.UNOWNED),
        kind=kind,
        text=text,
        screen=sanitize_text(data.screen).strip()[:60] or None,
        app_version=sanitize_text(data.app_version).strip()[:20],
        platform=sanitize_text(data.platform).strip()[:20],
        os_version=sanitize_text(data.os_version).strip()[:40],
        device_model=sanitize_text(data.device_model).strip()[:60],
        created_at=datetime.now().isoformat(),
        status="New",
    )
    db.add(row)
    db.commit()
    db.refresh(row)
    return {"status": "received", "id": row.id}

def _feedback_row(r: AppFeedback) -> dict:
    # `from_account` rather than the address: triage needs to know a reply is
    # possible, not who it is -- the dashboard has no reason to hold emails.
    # `install_id` carries per-device history in its place, pseudonymously, and
    # is passed through as-is: it is nullable and "" is not a device.
    # `assignee_email` is an admin's own address, never a tester's.
    return {
        "id": r.id, "kind": r.kind, "text": r.text, "screen": r.screen,
        "app_version": r.app_version, "platform": r.platform,
        "os_version": r.os_version, "device_model": r.device_model,
        "from_account": _from_account(r), "created_at": r.created_at,
        "status": r.status, "fixed_in": r.fixed_in, "admin_note": r.admin_note,
        "install_id": r.install_id, "priority": r.priority,
        "severity": r.severity, "assignee_email": r.assignee_email,
        "resolution": r.resolution,
        # Null on every row nobody has actioned, and it stays null all the way
        # to the UI: a response time of 0 would claim a measurement that was
        # never taken.
        "first_response_at": r.first_response_at, "resolved_at": r.resolved_at,
        "updated_at": r.updated_at,
    }

FEEDBACK_PAGE_SIZE_DEFAULT = 50
# There is no "all": the 500-row cap this replaced was removed by adding
# pagination, not by letting a caller ask for the whole table in one request.
FEEDBACK_PAGE_SIZE_MAX = 100
# Distinct values offered per filter select. device_model alone can reach the
# hundreds, and an uncapped DISTINCT would make the filter bar the largest part
# of the payload; `q` still reaches anything past the cap.
FEEDBACK_FACET_MAX = 200
FEEDBACK_INSTALL_HISTORY_MAX = 20

def _feedback_rank(column, values):
    """An ORDER BY expression ranking `values` in the order given.

    Priority and severity are words whose alphabet disagrees with their
    meaning -- "High" sorts above "Urgent", "Cosmetic" above "Critical". A
    board asked for "most urgent first" means the meaning, so the sort runs on
    a rank rather than on the string. Anything unset ranks below every real
    value: not triaged yet is not the same as low.
    """
    return case({v: i for i, v in enumerate(values, start=1)},
                value=column, else_=0)

# The only sort keys the list endpoint honours, mapped to what to ORDER BY. An
# allow-list, not a column lookup: `sort` arrives from the browser, and
# anything built into SQL out of it is an injection. An unknown key falls back
# to the default rather than 400-ing, so a stale dashboard still renders.
#
# The default is id, not created_at: insertion order is the one "newest first"
# that a null or an out-of-order timestamp cannot contradict, it is what this
# endpoint has always returned, and it is the primary key. created_at is one
# click away for anyone who wants the stamp itself.
FEEDBACK_SORT_DEFAULT = "id"
_FEEDBACK_SORTS = {
    "id": AppFeedback.id,
    "created_at": AppFeedback.created_at,
    "status": AppFeedback.status,
    "kind": AppFeedback.kind,
    "priority": _feedback_rank(AppFeedback.priority, FEEDBACK_PRIORITIES),
    "severity": _feedback_rank(AppFeedback.severity, FEEDBACK_SEVERITIES),
    "platform": AppFeedback.platform,
    "app_version": AppFeedback.app_version,
    "device_model": AppFeedback.device_model,
    "screen": AppFeedback.screen,
    "assignee": AppFeedback.assignee_email,
    "updated_at": AppFeedback.updated_at,
}

# Equality filters: query parameter -> column. Every one of these columns is
# indexed (see _ADDITIVE_INDEXES).
_FEEDBACK_FILTERS = {
    "status": AppFeedback.status,
    "kind": AppFeedback.kind,
    "priority": AppFeedback.priority,
    "severity": AppFeedback.severity,
    "platform": AppFeedback.platform,
    "app_version": AppFeedback.app_version,
    "device_model": AppFeedback.device_model,
    "screen": AppFeedback.screen,
    "assignee": AppFeedback.assignee_email,
}

_FEEDBACK_FACETS = {
    "platform": AppFeedback.platform,
    "app_version": AppFeedback.app_version,
    "device_model": AppFeedback.device_model,
    "screen": AppFeedback.screen,
}

def _feedback_filter_params(
        q: str = "", status: str = "", kind: str = "", priority: str = "",
        severity: str = "", platform: str = "", app_version: str = "",
        device_model: str = "", screen: str = "", assignee: str = "",
        date_from: str = Query("", alias="from"),
        date_to: str = Query("", alias="to"),
        sort: str = FEEDBACK_SORT_DEFAULT, order: str = "desc") -> dict:
    """The filter query parameters, declared once for the list and the export.

    One declaration rather than two: a filter added to the list and forgotten
    on the export would hand someone a file that quietly does not match the
    page they exported it from, and nothing would say so.
    """
    return {"q": q, "status": status, "kind": kind, "priority": priority,
            "severity": severity, "platform": platform,
            "app_version": app_version, "device_model": device_model,
            "screen": screen, "assignee": assignee,
            "from": date_from, "to": date_to, "sort": sort, "order": order}

def _like_escape(term: str) -> str:
    """Neutralise the LIKE wildcards in a user's search term.

    The backslash goes first, or escaping the other two would then escape the
    backslashes this function just added. Callers must pass escape="\\\\" to
    ilike() for these to be read as literals.
    """
    return term.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")

def _feedback_bound(value: Optional[str], name: str) -> str:
    """A validated `from`/`to` bound, or "" when none was asked for.

    created_at is an ISO string and these are compared as strings, so an
    unreadable date does not error -- it quietly filters. Anything sorting
    above "9" (a `2026/10/01` typo, or a UK-format `01-10-2026`) excluded
    every row, and the operator saw an empty triage queue and concluded there
    was no work. A 400 says which field was wrong instead.
    """
    text_value = (value or "").strip()
    if not text_value:
        return ""
    try:
        datetime.fromisoformat(text_value)
    except ValueError:
        raise HTTPException(
            status_code=400,
            detail=f"'{name}' must be a date (YYYY-MM-DD) or an ISO timestamp")
    return text_value

def _feedback_filtered(db: Session, asked: dict):
    """The query behind both the list and the CSV export: every filter
    applied, nothing ordered, paged or counted yet.

    Raises 400 on a date it cannot read, rather than filtering with it.
    """
    query = db.query(AppFeedback)
    for name, column in _FEEDBACK_FILTERS.items():
        value = (asked.get(name) or "").strip()
        if value:   # "" is the select's "any", not a search for ""
            query = query.filter(column == value)

    term = (asked.get("q") or "").strip()
    if term:
        # % and _ are LIKE wildcards, so an unescaped term silently searches
        # for something else: "100%" matched every row, and a snake_case
        # screen name matched any character where the underscore was. The
        # value was always parameterised -- this is a wrong-results bug, not
        # an injection -- but a filter that lies is worse than one that fails.
        like = f"%{_like_escape(term)}%"
        # Screen as well as body: "everything reported on the planner" is a
        # question people ask of this table, and a tester rarely names the
        # screen in the sentence.
        query = query.filter(or_(AppFeedback.text.ilike(like, escape="\\"),
                                 AppFeedback.screen.ilike(like, escape="\\")))

    start = _feedback_bound(asked.get("from"), "from")
    end = _feedback_bound(asked.get("to"), "to")
    if start:
        query = query.filter(AppFeedback.created_at >= start)
    if end:
        # created_at is a full ISO timestamp, so a bare date as the upper bound
        # has to cover the whole day -- otherwise "to 1 May" drops 1 May.
        upper = end if len(end) > 10 else f"{end}T23:59:59.999999"
        query = query.filter(AppFeedback.created_at <= upper)
    return query

def _feedback_order_by(sort: str, order: str) -> list:
    """The ORDER BY for a `sort`/`order` pair, from the allow-list above."""
    descending = (order or "").strip().lower() != "asc"
    key = sort if sort in _FEEDBACK_SORTS else FEEDBACK_SORT_DEFAULT
    sort_by = _FEEDBACK_SORTS[key]
    order_by = [sort_by.desc() if descending else sort_by.asc()]
    if key != "id":
        # id breaks ties in the same direction as the sort, so rows sharing a
        # priority or a timestamp keep a stable order and none of them can
        # slip between two pages or land on both.
        order_by.append(AppFeedback.id.desc() if descending
                        else AppFeedback.id.asc())
    return order_by

@app.get("/api/admin/feedback")
def admin_list_feedback(
        page: int = 1, page_size: int = FEEDBACK_PAGE_SIZE_DEFAULT,
        filters: dict = Depends(_feedback_filter_params),
        db: Session = Depends(get_db)):
    """One page of feedback matching a filter set, with the counts and the
    filter vocabulary the panel needs to draw itself.

    The database filters, sorts, counts and pages. The browser used to hold up
    to 500 rows and filter them itself, which meant the list quietly stopped at
    row 500 while the status counts -- taken over the whole table -- kept
    counting past it, so the chips and the list disagreed and neither was
    wrong. Paging here is what makes those two numbers describe the same thing:
    `total` is the size of the match, `counts` is the table.
    """
    query = _feedback_filtered(db, filters)
    total = query.count()
    query = query.order_by(*_feedback_order_by(filters["sort"],
                                               filters["order"]))

    page_size = max(1, min(page_size, FEEDBACK_PAGE_SIZE_MAX))
    page = max(1, page)
    rows = query.limit(page_size).offset((page - 1) * page_size).all()

    # Counted over the whole table, not the page, and every status present
    # even at zero, so a missing key never has to be read as "none".
    counts = {s: 0 for s in FEEDBACK_STATUSES}
    for status_value, n in (db.query(AppFeedback.status,
                                     func.count(AppFeedback.id))
                            .group_by(AppFeedback.status).all()):
        if status_value in counts:
            counts[status_value] = n

    # Whole-table as well, and for a reason the counts share: these populate
    # the filter selects, and a select that drops its own other options as soon
    # as one is chosen leaves no way back to "any".
    facets = {name: [v for (v,) in db.query(column).filter(
                         column.isnot(None), column != "")
                     .distinct().order_by(column.asc())
                     .limit(FEEDBACK_FACET_MAX).all()]
              for name, column in _FEEDBACK_FACETS.items()}

    return {"items": [_feedback_row(r) for r in rows], "total": total,
            "page": page, "page_size": page_size, "counts": counts,
            "facets": facets}

# ── Triage workflow ─────────────────────────────────────────────────────────
# Reaching one of these is what "resolved" means here, and leaving one is what
# reopening means. resolved_at follows both ways: a row that kept its
# resolution time after being reopened reads as closed to everything that
# counts resolutions, including the SLA numbers stage 2 will compute.
FEEDBACK_RESOLVED_STATUSES = ("Fixed", "Won't fix")

class FeedbackUpdateSchema(BaseModel):
    status: Optional[str] = None
    fixed_in: Optional[str] = None
    admin_note: Optional[str] = None
    priority: Optional[str] = None
    severity: Optional[str] = None
    assignee_email: Optional[str] = None
    resolution: Optional[str] = None

def _active_admin_addresses(db: Session) -> dict:
    """lowercased address -> the address as the account stores it, for every
    Active Admin. The stored spelling is what gets written to a row, so an
    assignee always matches an entry in the picker the list below builds."""
    return {(email or "").lower(): email
            for (email,) in db.query(User.email).filter(
                User.role == "Admin", User.status == "Active",
                User.email.isnot(None)).all()}

def _feedback_patch_values(data: FeedbackUpdateSchema, db: Session) -> dict:
    """The {column: new value} a patch asks for, validated and cleaned.

    Validation happens here, before anything is written, so the bulk endpoint
    cannot half-apply a bad patch across 200 rows and then 400.

    A field left out means "leave it alone": the dashboard sends what it
    edited, and setting a status must never wipe a note. A field sent as ""
    clears it, which is the convention this PATCH has always used (see
    test_feedback.py). `assignee_email` is the one field where an explicit
    null clears as well, because the picker's "nobody" has no sensible string
    -- which is why its presence is read from the request body rather than
    from "is not None" like the rest.
    """
    values: dict = {}
    if data.status is not None:
        if data.status not in FEEDBACK_STATUSES:
            raise HTTPException(status_code=400, detail="Unknown status")
        values["status"] = data.status
    for field, vocabulary in (("priority", FEEDBACK_PRIORITIES),
                              ("severity", FEEDBACK_SEVERITIES)):
        asked = getattr(data, field)
        if asked is None:
            continue
        asked = asked.strip()
        if asked and asked not in vocabulary:
            raise HTTPException(status_code=400, detail=f"Unknown {field}")
        values[field] = asked or None
    if data.fixed_in is not None:
        values["fixed_in"] = sanitize_text(data.fixed_in).strip()[:20] or None
    if data.admin_note is not None:
        values["admin_note"] = (sanitize_text(data.admin_note).strip()[:500]
                                or None)
    if data.resolution is not None:
        values["resolution"] = (sanitize_text(data.resolution).strip()[:500]
                                or None)
    if "assignee_email" in data.model_fields_set:
        asked = sanitize_text(data.assignee_email or "").strip()
        assignee = None
        if asked:
            assignee = _active_admin_addresses(db).get(asked.lower())
            if assignee is None:
                # 400 rather than 404: the picker is built from the Active
                # Admin list, so anything else is a stale page or a hand-made
                # request -- and an assignment to someone who cannot sign in
                # is a report nobody owns.
                raise HTTPException(status_code=400,
                                    detail="Assignee must be an active admin")
        values["assignee_email"] = assignee
    return values

def _apply_feedback_patch(r: AppFeedback, values: dict, actor: str,
                          now: str) -> list:
    """Write `values` onto `r` and return one unsaved FeedbackEvent per field
    that actually moved, maintaining the SLA stamps. Does not commit.

    Shared by the single PATCH and the bulk endpoint, so the two cannot drift
    on what counts as a change or on when a stamp is written.
    """
    events = []
    for field, new in values.items():
        old = getattr(r, field)
        if old == new:
            # A form that posts all of its fields resaves most of them
            # unchanged; an event for each would bury the real changes in
            # "status: New -> New".
            continue
        setattr(r, field, new)
        events.append(FeedbackEvent(feedback_id=r.id, at=now, actor=actor,
                                    field=field, from_value=old, to_value=new))
    if not events:
        return events

    r.updated_at = now
    if r.first_response_at is None:
        # How long a tester waited for anyone to react, so it is written once
        # and never again: rewriting it on every later edit would quietly turn
        # it into "time since the last edit", a number nobody asked for that
        # always looks good.
        r.first_response_at = now
    if any(e.field == "status" for e in events):
        r.resolved_at = (now if r.status in FEEDBACK_RESOLVED_STATUSES
                         else None)
    return events

# ROUTE ORDER: the three literal /api/admin/feedback/<word> routes below are
# declared ABOVE /api/admin/feedback/{feedback_id:int}, which is where FastAPI
# would otherwise try to match them.
FEEDBACK_BULK_MAX = 200

class FeedbackBulkSchema(BaseModel):
    # The cap is max_length on the list rather than a hand-written check, so
    # 201 ids is refused by the schema (422) before a session is opened, and
    # the limit is visible in the OpenAPI the dashboard is typed from.
    ids: List[int] = Field(default_factory=list, max_length=FEEDBACK_BULK_MAX)
    patch: FeedbackUpdateSchema = Field(default_factory=FeedbackUpdateSchema)

@app.post("/api/admin/feedback/bulk")
def admin_bulk_update_feedback(data: FeedbackBulkSchema,
                               actor: str = Depends(admin_actor),
                               db: Session = Depends(get_db)):
    """One patch across many ids -- the bulk bar's status, priority or
    assignee change as a single request rather than one per row.

    An id that no longer exists is skipped rather than refused: the selection
    was made in a browser against a list that may be seconds old, and one row
    purged in between must not throw away the other 199 changes. `updated`
    counts the rows that actually moved, which is what the page reports and
    can legitimately be fewer than the ids asked for.
    """
    values = _feedback_patch_values(data.patch, db)
    ids = list(dict.fromkeys(data.ids))
    rows = (db.query(AppFeedback).filter(AppFeedback.id.in_(ids)).all()
            if ids and values else [])

    now = datetime.now().isoformat()
    updated = 0
    for r in rows:
        events = _apply_feedback_patch(r, values, actor, now)
        if not events:
            continue
        updated += 1
        for event in events:
            db.add(event)
    db.commit()
    # Once, with the count: one audit row per feedback row would bury every
    # other action of the day under a single click.
    _audit(actor, "feedback_bulk_update", target=str(updated),
           detail=f"{', '.join(sorted(values))} across {len(ids)} ids")
    return {"updated": updated}

@app.get("/api/admin/feedback/assignees")
def admin_feedback_assignees(db: Session = Depends(get_db)):
    """The accounts a report can be assigned to: Active Admins.

    The one endpoint in this surface that returns an email address, and it is
    an admin's own rather than a tester's -- assignment has to name someone
    the dashboard can show and the next admin can recognise. Suspended admins
    are left out: assigning work to an account that can no longer sign in is
    the same as assigning it to nobody, except that it looks owned.
    """
    rows = (db.query(User.email, User.user_name)
            .filter(User.role == "Admin", User.status == "Active")
            .order_by(User.user_name.asc(), User.email.asc()).all())
    return [{"email": email, "user_name": user_name}
            for email, user_name in rows]

# The export is the one unbounded read in this surface. The cap stops a single
# click asking for a table-sized response, and the chunking means neither the
# rows nor their text ever all sit in memory at once.
FEEDBACK_EXPORT_MAX = 50000
FEEDBACK_EXPORT_CHUNK = 500
# Triage-relevant columns only, and no tester address: `from_account` answers
# "can this be replied to" without the file carrying anyone's email out of the
# backend, which is the line _feedback_row draws. `assignee_email` is an
# admin's own.
_FEEDBACK_EXPORT_COLUMNS = (
    "id", "created_at", "kind", "status", "priority", "severity",
    "assignee_email", "screen", "platform", "app_version", "os_version",
    "device_model", "install_id", "from_account", "fixed_in", "resolution",
    "admin_note", "first_response_at", "resolved_at", "updated_at", "text")

def _csv_cell(value):
    """A spreadsheet runs a cell that opens with =, +, - or @ (or with a tab or a
    carriage return in front of one) as a formula: a HYPERLINK to a tracking
    address, or on older Excel a DDE command. Tester text is typed by anyone
    (POST /api/app/feedback is open), so such a cell gets a leading apostrophe,
    which the spreadsheet shows as plain text and does not run (audit 2026-10-31,
    finding 14). Numbers and empty cells pass through."""
    if isinstance(value, str) and value.startswith(("=", "+", "-", "@", "\t", "\r")):
        return "'" + value
    return value

def _feedback_export_row(r: AppFeedback) -> list:
    return [_csv_cell(v) for v in (
        r.id, r.created_at, r.kind, r.status, r.priority, r.severity,
        r.assignee_email, r.screen, r.platform, r.app_version,
        r.os_version, r.device_model, r.install_id,
        "yes" if _from_account(r) else "no", r.fixed_in, r.resolution,
        r.admin_note, r.first_response_at, r.resolved_at, r.updated_at,
        r.text)]

@app.get("/api/admin/feedback/export.csv")
def admin_export_feedback(actor: str = Depends(admin_actor),
                          filters: dict = Depends(_feedback_filter_params)):
    """The filtered list as a CSV file.

    The same filters as the list endpoint, from the same dependency, so what
    downloads is what the page was showing rather than a second, slightly
    different query.

    Audited, unlike the other reads here. This is the one request that can
    carry the whole table -- up to FEEDBACK_EXPORT_MAX rows of tester
    free-text, admin notes, device models and install ids -- out of the
    backend in one go, and the Security panel is built on the audit trail. A
    bulk extraction that leaves no record is the gap that trail exists to
    close. Written before the stream starts: what is worth recording is that
    an admin asked for the export, and a row that stopped halfway was still
    asked for.

    A session of its own rather than Depends(get_db): FastAPI closes a yield
    dependency before the response body is streamed, so a shared session would
    already be shut by the time the generator ran.

    Still an ordinary authenticated GET, which is why the dashboard fetches it
    with its Authorization header instead of opening it as a link.
    """
    # Before the audit row below, which states that an admin took the table:
    # a refused export took nothing, and must not claim otherwise.
    _admin_budget("feedback_export", actor, ADMIN_EXPORT_BUDGET,
                  ADMIN_EXPORT_WINDOW_S,
                  "Too many exports in the last hour — try again later")
    # The filters go in the detail, so the record says what was taken, not
    # merely that something was. An unfiltered export is the whole table.
    applied = ", ".join(f"{k}={v}" for k, v in sorted(filters.items())
                        if v and k not in ("sort", "order")) or "no filter"
    _audit(actor, "feedback_export", target=applied, severity="warning")

    def rows():
        db = SessionLocal()
        try:
            query = (_feedback_filtered(db, filters)
                     .order_by(*_feedback_order_by(filters["sort"],
                                                   filters["order"]))
                     .limit(FEEDBACK_EXPORT_MAX))
            buffer = io.StringIO()
            writer = csv.writer(buffer)
            writer.writerow(_FEEDBACK_EXPORT_COLUMNS)
            for n, r in enumerate(query.yield_per(FEEDBACK_EXPORT_CHUNK), 1):
                writer.writerow(_feedback_export_row(r))
                if n % FEEDBACK_EXPORT_CHUNK == 0:
                    yield buffer.getvalue()
                    buffer.seek(0)
                    buffer.truncate(0)
            if buffer.tell():          # the last partial chunk, or the header
                yield buffer.getvalue()
        finally:
            db.close()

    stamp = datetime.now().strftime("%Y%m%d")
    return StreamingResponse(
        rows(), media_type="text/csv",
        headers={"Content-Disposition":
                 f'attachment; filename="goyo-feedback-{stamp}.csv"'})

# How many reports on one screen, recently, stop being one person's bad
# afternoon and start being a pattern. Two thresholds, so a screen everyone is
# complaining about can lift a bug twice.
FEEDBACK_SCREEN_WINDOW_DAYS = 30
FEEDBACK_SCREEN_CLUSTERS = (5, 15)
# A bug's severity is the floor its suggested priority starts from.
_FEEDBACK_SEVERITY_FLOOR = {"Critical": "Urgent", "Major": "High",
                            "Minor": "Normal", "Cosmetic": "Low"}

def suggest_priority(kind: str, severity: Optional[str],
                     same_screen_count: int = 0) -> str:
    """An advisory priority from the three things already known about a report.
    Always one of FEEDBACK_PRIORITIES.

    Deterministic and offline by decision: advice that needed an API call
    would cost money per page view, could not be tested in CI, and could give
    two admins different answers about the same row.

    It is never written to the row. A stored priority is somebody's decision
    and always wins; this is only what to show next to it, so an untriaged
    queue has an order before anyone has read it.
    """
    if kind == "bug":
        base = _FEEDBACK_SEVERITY_FLOOR.get(severity or "", "Normal")
        ceiling = "Urgent"
    else:
        # An idea or a note is work to schedule rather than something broken,
        # and praise is nothing to fix at all -- neither can out-rank a real
        # bug on a queue sorted by this.
        base, ceiling = ("Low" if kind == "praise" else "Normal"), "Normal"
    steps = sum(1 for threshold in FEEDBACK_SCREEN_CLUSTERS
                if same_screen_count >= threshold)
    return FEEDBACK_PRIORITIES[min(FEEDBACK_PRIORITIES.index(base) + steps,
                                   FEEDBACK_PRIORITIES.index(ceiling))]

def _recent_screen_count(db: Session, screen: Optional[str]) -> int:
    """How many reports the same screen has collected lately, this one
    included.

    Zero when the screen is unknown: a blank is not a screen, and counting
    blanks together would make every screenless report look like a cluster.
    """
    name = (screen or "").strip()
    if not name:
        return 0
    since = (datetime.now()
             - timedelta(days=FEEDBACK_SCREEN_WINDOW_DAYS)).isoformat()
    return (db.query(func.count(AppFeedback.id))
            .filter(AppFeedback.screen == name,
                    AppFeedback.created_at >= since).scalar() or 0)

# ROUTE ORDER: FastAPI matches in declaration order, so any literal
# /api/admin/feedback/<word> route -- /bulk, /assignees, /export.csv -- must be
# declared ABOVE this one. The `:int` converter means a mistake there fails
# loudly rather than silently: the path only matches digits, so a literal
# segment falls through to its own route instead of arriving here as an
# unparseable id.
@app.get("/api/admin/feedback/{feedback_id:int}")
def admin_feedback_detail(feedback_id: int,
                          db: Session = Depends(get_db)):
    """One report with everything triage needs about it in one request: what it
    says, what has been done to it, and what else the same device has sent."""
    r = db.query(AppFeedback).filter(AppFeedback.id == feedback_id).first()
    if r is None:
        raise HTTPException(status_code=404, detail="Feedback not found")

    events = (db.query(FeedbackEvent)
              .filter(FeedbackEvent.feedback_id == feedback_id)
              .order_by(FeedbackEvent.at.asc(), FeedbackEvent.id.asc()).all())

    # Other feedback from the same install, newest first and capped.
    #
    # Only when there IS an install: the column is nullable and the app's
    # submit schema defaults it to "", so a blank value is "we don't know which
    # device", not a device. Matching on blank would hand an admin every other
    # anonymous report as "this device's history" -- strangers grouped together
    # on the one page whose whole identity model is pseudonymous-per-device.
    install_history = []
    if (r.install_id or "").strip():
        install_history = (db.query(AppFeedback)
                           .filter(AppFeedback.install_id == r.install_id,
                                   AppFeedback.id != feedback_id)
                           .order_by(AppFeedback.created_at.desc(),
                                     AppFeedback.id.desc())
                           .limit(FEEDBACK_INSTALL_HISTORY_MAX).all())

    return {
        "item": _feedback_row(r),
        "events": [{"id": e.id, "at": e.at, "actor": e.actor, "field": e.field,
                    "from_value": e.from_value, "to_value": e.to_value}
                   for e in events],
        "install_history": [_feedback_row(h) for h in install_history],
        # Advisory, and computed rather than read back: a stored priority is a
        # decision and always wins, so this is what to put beside it. Reading
        # a report never writes it -- see suggest_priority.
        "suggested_priority": suggest_priority(
            r.kind, r.severity, _recent_screen_count(db, r.screen)),
    }

@app.patch("/api/admin/feedback/{feedback_id}")
def admin_update_feedback(feedback_id: int, data: FeedbackUpdateSchema,
                          actor: str = Depends(admin_actor),
                          db: Session = Depends(get_db)):
    r = db.query(AppFeedback).filter(AppFeedback.id == feedback_id).first()
    if r is None:
        raise HTTPException(status_code=404, detail="Feedback not found")
    for event in _apply_feedback_patch(r, _feedback_patch_values(data, db),
                                       actor, datetime.now().isoformat()):
        db.add(event)
    db.commit()
    db.refresh(r)
    _audit(actor, "feedback_update", target=str(feedback_id), detail=r.status)
    return {"item": _feedback_row(r)}

# ── Push notification devices ────────────────────────────────────────────────
PUSH_TOKEN_MAX_LEN = 4096          # FCM tokens are ~160 chars; this is a cap
PUSH_PLATFORMS = ("android", "ios")
# Phones one account may have registered at once. Nobody travels with ten; the
# ceiling exists because a token FCM calls malformed is kept rather than pruned
# (see push_service.classify), so without one, a script signed in as a single
# account could register thousands of junk tokens and put that many sends in
# front of every other traveller's notification.
PUSH_DEVICES_PER_ACCOUNT = 10

class PushRegisterSchema(BaseModel):
    # No email field on purpose: the account comes from the Bearer token only.
    # An "email" key in the body is dropped by pydantic's default extra=ignore.
    token: str = ""
    platform: str = ""

@app.post("/api/app/push/register")
def register_push_device(data: PushRegisterSchema, request: Request,
                         db: Session = Depends(get_db)):
    """Record that this phone's notifications belong to the signed-in account.

    Bearer-only: whoever this row names receives the pushes, so a body email
    would let anyone point someone else's matches and messages at their own
    phone. OwnershipGuard only reads query strings and paths, so the check
    lives here. Since app 1.0.0+41 it is called at most once a day while the
    app is in use (sooner if the token, session or account changed); that
    daily call is what keeps last_seen_at fresh for the retention sweep.
    """
    email = _bearer_key(request)    # push_devices is keyed by that address
    if not email:
        raise HTTPException(status_code=401,
                            detail="Please sign in again to continue")
    token = (data.token or "").strip()
    if not token or len(token) > PUSH_TOKEN_MAX_LEN:
        raise HTTPException(status_code=400, detail="Invalid push token")
    platform = (data.platform or "").strip().lower()
    if platform not in PUSH_PLATFORMS:
        platform = "android"
    now = _now_str()

    def _upsert():
        row = db.query(PushDevice).filter(PushDevice.token == token).first()
        if row is None:
            row = PushDevice(token=token, created_at=now)
            db.add(row)
        # Re-owned, not duplicated: a phone someone else has signed in on
        # must stop receiving the previous account's notifications.
        row.user_email = email
        row.platform = platform
        row.last_seen_at = now
        db.commit()

    try:
        _upsert()
    except IntegrityError:
        # Two launches raced to insert the same token and the other one won.
        # The row exists now, so the second pass takes the update path.
        db.rollback()
        _upsert()

    # Over the ceiling, the phones heard from least recently go. The one
    # registering now is excluded outright, so it can never trim itself --
    # last_seen_at has one-second resolution and a tie must not decide that.
    stale = [r.id for r in (db.query(PushDevice.id)
                            .filter(PushDevice.user_email == email,
                                    PushDevice.token != token)
                            .order_by(PushDevice.last_seen_at.desc(),
                                      PushDevice.id.desc())
                            .offset(PUSH_DEVICES_PER_ACCOUNT - 1).all())]
    if stale:
        (db.query(PushDevice).filter(PushDevice.id.in_(stale))
           .delete(synchronize_session=False))
        db.commit()
    return {"status": "ok"}

@app.post("/api/app/push/unregister")
def unregister_push_device(data: PushRegisterSchema, request: Request,
                           db: Session = Depends(get_db)):
    """Stop this one phone receiving the account's notifications while every
    session stays signed in.

    Signing out does not need it: logout revokes the session, and revoking a
    session takes every one of the account's push rows with it. Called after
    logout this finds no caller and deletes nothing, so a client that wants it
    must call it first.

    Always 200, so a client on its way out is never stuck on an error. The
    delete is scoped to the caller's own row, because a token alone must not
    let someone silence another account's phone. Without a session nothing is
    deleted; the row ages out through last_seen_at or is re-owned at the next
    sign-in.
    """
    email = _bearer_key(request, strict=False)
    token = (data.token or "").strip()
    if email and token:
        (db.query(PushDevice)
           .filter(PushDevice.token == token, PushDevice.user_email == email)
           .delete(synchronize_session=False))
        db.commit()
    return {"status": "ok"}

# ── Device / login history (read-only) ───────────────────────────────────────
@app.post("/api/app/login-events")
def record_login_event(data: LoginEventCreateSchema, request: Request,
                       db: Session = Depends(get_db)):
    me = _caller_account(request, db, data.email)     # forging device history
    email = (me.email or "").strip().lower()
    device = sanitize_text(data.device_name or "Unknown device").strip()[:80] or "Unknown device"
    # Prefer client coordinates (reverse-geocoded to City, Country); fall back
    # to any label the client already resolved.
    location = None
    if data.lat is not None and data.lon is not None \
            and -90 <= data.lat <= 90 and -180 <= data.lon <= 180:
        location = place_label_from_latlon(data.lat, data.lon)
    if not location and data.location:
        location = sanitize_text(data.location).strip()[:120] or None
    ip = request.client.host if request.client else None

    uid = me.id
    event = LoginEvent(
        user_email=email,
        **_owned(uid),
        device_name=device,
        location=location,
        ip_address=ip,
        created_at=datetime.now().isoformat(),
    )
    db.add(event)
    # Keep only the most recent 20 per user.
    old = (db.query(LoginEvent).filter(LoginEvent.user_id == uid)
           .order_by(LoginEvent.id.desc()).offset(20).all())
    for e in old:
        db.delete(e)
    db.commit()
    return {"status": "recorded"}

@app.get("/api/app/users/{email}/login-events")
def list_login_events(email: str, request: Request,
                      db: Session = Depends(get_db)):
    uid = _caller_account(request, db, email).id
    rows = (db.query(LoginEvent).filter(LoginEvent.user_id == uid)
            .order_by(LoginEvent.id.desc()).limit(20).all())
    return {
        "events": [
            {
                "id": e.id,
                "device_name": e.device_name,
                "location": e.location or "Unknown location",
                "ip_address": e.ip_address,
                "created_at": e.created_at,
            }
            for e in rows
        ]
    }

@app.post("/api/app/deletion-requests")
def create_app_deletion_request(req: DeletionCreateSchema, request: Request,
                                db: Session = Depends(get_db)):
    require_self(request, req.email)      # requesting deletion of another account
    email = validate_email_format(req.email)
    db_req = DeletionRequest(
        user_name=sanitize_text(req.user_name).strip()[:50],
        email=email,
        reason=sanitize_text(req.reason).strip()[:500],
        date=datetime.now().strftime("%Y-%m-%d"),
        status="Pending"
    )
    db.add(db_req)
    db.commit()

    # Soft-delete immediately: the account's coins move to the admin reserve,
    # data is retained 5 years, and the user has 30 days to restore by
    # signing back in.
    user = db.query(User).filter(User.email == email).first()
    result = {"status": "success"}
    if user and user.role != "Admin" and user.status != "Deleted":
        _soft_delete_account(db, user)
        result["restore_within_days"] = RESTORE_WINDOW_DAYS
        result["data_retained_years"] = DELETED_RETENTION_YEARS
    return result

@app.post("/api/app/user/profile-image")
def upload_profile_image(request: Request, email: str = Form(...),
                         file: UploadFile = File(...), db: Session = Depends(get_db)):
    # The actor arrives in a Form field, which the ownership middleware does
    # not parse -- so this must prove the caller owns the account itself, or
    # anyone could overwrite (and delete) any user's avatar knowing only email.
    user = _caller_account(request, db, email)

    old_img = user.profile_image_url
    user.profile_image_url, _ = _store_upload(
        file, personal=True, gate=_own_photo_gate("profile_photo", user.id))
    # The previous avatar is queued in the same commit that lets go of it.
    job = enqueue_media_deletion(db, [old_img], reason="profile_photo_replaced")
    job_id = job.id if job is not None else None
    db.commit()
    db.refresh(user)
    _run_media_job_now(job_id)
    return {"url": user.profile_image_url}

# Places Endpoints
MIN_PLACE_SPACING_M = 100     # a new spot must be ≥ this from any existing one

# How precisely a pin is stored: 7 decimal places, about 1.1 cm.
#
# The columns are `Float` -- Postgres `double precision`, ~15 significant
# digits -- so this has never been a storage limit, only a rounding decision
# made on the way in. It was 4 (about 11 m), which was coarse enough to move a
# doorway to the middle of the road.
COORD_DP = 7
# Two places closer together than this are the same place being added twice.
# Rounding to 4 dp used to provide exactly this tolerance for free, by
# collapsing everything in an ~11 m cell onto one value; now that coordinates
# keep their precision it has to be said out loud, because exact equality
# between two 7 dp floats matches almost nothing.
PLACE_DUPLICATE_DEG = 0.00005
MAX_PLACES_PER_DAY = 10       # per contributor

# ── Places list cache ────────────────────────────────────────────────────
# The public (no-email) places list is the app's hottest endpoint — every
# Explore open, wizard init and itinerary rebuild hits it. Serve it from a
# 30 s in-process cache with an ETag so clients revalidate for free (304),
# and invalidate on any place mutation so no one ever sees stale spots.
# `list` is (body, etag), replaced whole so a reader never pairs one list with
# another's ETag. `gen` changes on every invalidation: a refill that began
# before a change must not put the old list back after it.
_PLACES_CACHE = {"ts": 0.0, "list": None, "gen": object()}
_PLACES_TTL_S = 30.0

def _invalidate_places_cache():
    _PLACES_CACHE["gen"] = object()
    _PLACES_CACHE["list"] = None

def _approved_places(db: Session) -> tuple[list, str]:
    """The cached approved places (as PlaceSchema dicts) and their ETag, refilled
    when stale. Shared by the guest and signed-in lists and fuzzy search, so a
    search never sees a different set of spots from the map it is filtering."""
    cached = _PLACES_CACHE["list"]
    now = time.time()
    if cached is None or now - _PLACES_CACHE["ts"] > _PLACES_TTL_S:
        gen = _PLACES_CACHE["gen"]
        rows = (db.query(Place).options(selectinload(Place.categories))
                .filter(Place.status == "approved").all())
        body = [PlaceSchema.from_orm(p).dict() for p in rows]
        blob = pyjson.dumps(body, sort_keys=True, default=str).encode()
        cached = (body, f'W/"{hashlib.md5(blob).hexdigest()}"')
        if _PLACES_CACHE["gen"] is gen:
            _PLACES_CACHE["ts"] = now
            _PLACES_CACHE["list"] = cached
    return cached

def _approved_places_body(db: Session) -> list:
    return _approved_places(db)[0]

# ── Share links (share_page.py) ──────────────────────────────────────────
# A completed spot can be shared as https://goyonders.com/p/<token>. The
# token is an HMAC of the place id, so the link is stable, unguessable and
# says nothing about the id; the website's Worker passes /p/* and the two
# .well-known files through to these routes. Rotating GOYO_SHARE_LINK_SECRET
# (or, while it is unset, GOYO_JWT_SECRET) breaks every link already sent.
SHARE_BASE_URL = os.getenv("GOYO_SHARE_BASE_URL", "https://goyonders.com").strip().rstrip("/")
_SHARE_KEY = share_page.share_key(os.getenv("GOYO_SHARE_LINK_SECRET", ""), JWT_SECRET_KEY)
# `package=SHA256[|SHA256...];...` and a 10-character Apple Team ID. Unset,
# assetlinks.json is [] and the AASA file is a 404: links open the web page.
ANDROID_APP_LINKS = os.getenv("GOYO_ANDROID_APP_LINKS", "")
IOS_TEAM_ID = os.getenv("GOYO_IOS_TEAM_ID", "").strip()
APP_BUNDLE_ID = "com.goyonders.goyo"
# The website's own store links (GoYo website/frontend/src/components/StoreBadges.jsx).
PLAY_STORE_URL = "https://play.google.com/store/apps/details?id=com.goyonders.goyo&pcampaignid=web_share"
APP_STORE_URL = "https://apps.apple.com/app/id6825384223"
APP_STORE_ID = "6825384223"
SHARE_DEFAULT_IMAGE = "https://goyonders.com/og/goyo-card.jpg"

# token -> place dict, rebuilt whenever the approved-places cache is refilled,
# so it follows that cache's TTL and invalidation and costs no query per hit.
_SHARE_INDEX = {"body": None, "map": {}}

def _share_image(image_url: Optional[str]) -> Optional[str]:
    """The preview photo: an upload's 800 px `_md` variant, not the original.
    Originals run to 300-400 KB, around where WhatsApp stops drawing a
    preview image; the variant is ~100 KB and still above the 600x315 a large
    card needs. Every upload has one (see IMAGE_VARIANTS)."""
    url = (image_url or "").strip()
    name = url[len("/uploads/"):] if url.startswith("/uploads/") else ""
    if name and "/" not in name and "." in name:
        url = "/uploads/" + variant_key(name, "md")
    return share_page.absolute_media_url(url, R2_PUBLIC_BASE)

def share_url_for(place_id: int) -> str:
    return f"{SHARE_BASE_URL}/p/{share_page.share_token(_SHARE_KEY, place_id)}"

def _shared_place(db: Session, token: str) -> Optional[dict]:
    """The approved place a share token names, or None."""
    if not share_page.TOKEN_RE.match(token or ""):
        return None
    body = _approved_places_body(db)
    if _SHARE_INDEX["body"] is not body:
        _SHARE_INDEX["map"] = {share_page.share_token(_SHARE_KEY, p["id"]): p for p in body}
        _SHARE_INDEX["body"] = body
    return _SHARE_INDEX["map"].get(token)

@app.get("/api/app/places/{place_id}/share-link")
def get_place_share_link(place_id: int, request: Request, db: Session = Depends(get_db)):
    """The spot's share link, for an account that has completed it.

    The app shows Share only on a completed spot; this makes the rule real.
    A visit still queued offline has no row yet, so it is refused until it
    syncs. Pending, rejected and unknown spots are a 404 like anywhere else.
    """
    found = bearer_account(request)
    if not found:
        raise HTTPException(status_code=401, detail="Please sign in to share")
    place = db.query(Place).filter(Place.id == place_id, Place.status == "approved").first()
    if place is None:
        raise HTTPException(status_code=404, detail="Not found")
    uid = found[1]
    visited = uid is not None and db.query(PlaceVisit.id).filter(
        PlaceVisit.user_id == uid, PlaceVisit.place_id == place_id).first() is not None
    if not visited:
        raise HTTPException(status_code=403, detail="Complete this spot to share it")
    return JSONResponse({"url": share_url_for(place_id)},
                        headers={"Cache-Control": "private, no-store"})

@app.get("/api/app/places/shared/{token}")
def resolve_shared_place(token: str, db: Session = Depends(get_db)):
    """A share link's spot id, for the app opening that link. Public: the
    token itself is the capability, and only approved spots resolve."""
    place = _shared_place(db, token)
    if place is None:
        raise HTTPException(status_code=404, detail="Not found")
    return JSONResponse({"id": place["id"]},
                        headers={"Cache-Control": "public, max-age=300"})

@app.api_route("/p/{token}", methods=["GET", "HEAD"], include_in_schema=False)
def shared_place_page(token: str, db: Session = Depends(get_db)):
    """The page a share link opens in a browser, and what link previews read.

    No user-agent sniffing on the server: crawlers read the tags, and a small
    inline script sends Android to the app or Play and iOS to the App Store.
    A spot that is not public gets a generic page with no place data.
    """
    place = _shared_place(db, token)
    if place is None:
        html_doc = share_page.render_missing_page(
            play_url=PLAY_STORE_URL, app_store_url=APP_STORE_URL,
            app_store_id=APP_STORE_ID, default_image=SHARE_DEFAULT_IMAGE)
        return HTMLResponse(html_doc, status_code=404, headers={
            "Content-Security-Policy": share_page.CSP,
            "Cache-Control": "public, max-age=60"})
    html_doc = share_page.render_place_page(
        name=place.get("place_name") or "",
        description=place.get("description"),
        image_url=_share_image(place.get("image_url")),
        canonical_url=f"{SHARE_BASE_URL}/p/{token}",
        play_url=PLAY_STORE_URL, app_store_url=APP_STORE_URL, app_store_id=APP_STORE_ID,
        android_package=APP_BUNDLE_ID, default_image=SHARE_DEFAULT_IMAGE)
    return HTMLResponse(html_doc, headers={
        "Content-Security-Policy": share_page.CSP,
        "Cache-Control": "public, max-age=300"})

@app.get("/.well-known/assetlinks.json", include_in_schema=False)
def android_asset_links():
    """Lets Android verify GoYo as the handler for goyonders.com/p/* links."""
    return JSONResponse(share_page.assetlinks_json(ANDROID_APP_LINKS),
                        headers={"Cache-Control": "public, max-age=3600"})

@app.get("/.well-known/apple-app-site-association", include_in_schema=False)
def apple_app_site_association():
    """Lets iOS open goyonders.com/p/* links in GoYo (served without a
    redirect, as JSON, as Apple requires). A 404 until GOYO_IOS_TEAM_ID is set."""
    body = share_page.aasa_json(IOS_TEAM_ID, APP_BUNDLE_ID)
    if body is None:
        raise HTTPException(status_code=404, detail="Not found")
    return JSONResponse(body, headers={"Cache-Control": "public, max-age=3600"})

@app.get("/api/app/places", response_model=List[PlaceSchema])
def get_app_places(request: Request, response: Response,
                   email: Optional[str] = None,
                   limit: Optional[int] = None, offset: int = 0,
                   db: Session = Depends(get_db)):
    """Public (approved) places — plus the requester's own pending
    submissions, so a contributed spot shows on their map while it waits
    for review. Rejected places are visible to no one.
    Optional pagination via ?limit=&offset= (default: full list)."""
    places, etag = _approved_places(db)
    cache_control = "public, max-age=30"
    if email:
        # Their own submissions the shared list does not hold: the pending ones,
        # and one just approved by another worker, whose news has not reached
        # this worker's cached list.
        known = {p["id"] for p in places}
        own_ids = [i for (i,) in db.query(Place.id).filter(
            Place.created_by == email, Place.status.in_(("approved", "pending")))
            if i not in known]
        if own_ids:
            own = [PlaceSchema.from_orm(p).dict() for p in db.query(Place)
                   .options(selectinload(Place.categories))
                   .filter(Place.id.in_(own_ids)).order_by(Place.id)]
            places = places + own
            blob = pyjson.dumps([etag, own], sort_keys=True, default=str).encode()
            etag = f'W/"{hashlib.md5(blob).hexdigest()}"'
        if offset or limit is not None:
            # Each page has its own validator, so page one's never says that
            # page two is unchanged.
            blob = f"{etag} {offset} {limit}".encode()
            etag = f'W/"{hashlib.md5(blob).hexdigest()}"'
        # The body may hold the caller's own pending spots, so no shared cache
        # may keep it, and the app revalidates every time anyway.
        cache_control = "private, no-cache"

    headers = {"ETag": etag, "Cache-Control": cache_control}
    if request.headers.get("if-none-match") == etag:
        # A 304 repeats the validator (RFC 9110 §15.4.5): a client refreshing
        # its stored copy from the 304 otherwise has no ETag to refresh with.
        return Response(status_code=304, headers=headers)
    response.headers.update(headers)
    if limit is not None:
        return places[offset:offset + limit]
    return places[offset:] if offset else places

_FUZZY_QUERY_MAX = 100   # characters; a search box, not a document

@app.get("/api/app/places/fuzzy")
def fuzzy_search_places(q: str = "", email: Optional[str] = None,
                        limit: int = 50, db: Session = Depends(get_db)):
    """Typo-tolerant spot search for Explore's search bar (fuzzy_search.py).

    Searches exactly what `/api/app/places` shows the same caller -- the
    approved list, plus their own pending submissions when signed in (the
    `email` is proven by OwnershipGuardMiddleware) -- over each spot's name
    and category names. Ids and scores only: Explore already holds the spots.

    Best match first; equal matches keep Explore's own order (rating, then
    review count), because the list is sorted that way before ranking.
    """
    q = (q or "")[:_FUZZY_QUERY_MAX]
    limit = min(max(limit, 1), 200)
    if not q.strip():
        return {"query": q, "results": []}

    places = list(_approved_places_body(db))
    if email:
        places += [PlaceSchema.from_orm(p).dict() for p in db.query(Place)
                   .options(selectinload(Place.categories)).filter(
                       Place.status == "pending", Place.created_by == email).all()]
    places.sort(key=lambda p: (-(p.get("rating") or 0.0),
                               -(p.get("num_ratings") or 0)))

    def fields(p):
        return [(p.get("place_name") or "", 1.0)] + [
            (c.get("name") or "", 0.8) for c in (p.get("categories") or [])]

    ranked = fuzzy_rank(q, places, fields)[:limit]
    return {"query": q,
            "results": [{"id": p["id"], "score": round(score, 3)}
                        for p, score in ranked]}

@app.get("/api/app/places/in-bounds", response_model=List[PlaceSchema])
def places_in_bounds(south: float, north: float, west: float, east: float,
                     db: Session = Depends(get_db)):
    """Approved places inside a bounding box — powers 'download this area for
    offline use'. Ordered by rating so the best spots come first if capped."""
    rows = (
        db.query(Place)
        .options(selectinload(Place.categories))
        .filter(
            Place.status == "approved",
            Place.latitude.between(south, north),
            Place.longitude.between(west, east),
        )
        .order_by(Place.rating.desc())
        .all()
    )
    return rows

_OWN_UPLOAD_RE = re.compile(r"/uploads/[A-Za-z0-9._-]+")

def _own_upload_url(url: Optional[str]) -> Optional[str]:
    """`url` if it is one of our own stored uploads (/uploads/<file name>), else
    None: no outside address, no query string or fragment, no `..`."""
    url = (url or "").strip()
    return url if _OWN_UPLOAD_RE.fullmatch(url) and ".." not in url else None

@app.post("/api/app/places", response_model=PlaceSchema)
def save_app_place(place: PlaceCreateSchema, request: Request,
                   db: Session = Depends(get_db)):
    """User submission: goes into review as 'pending'. Users can only add —
    editing is the admin's job during review."""
    if not place.created_by or not place.created_by.strip():
        raise HTTPException(status_code=401, detail="Sign in to add new places")
    require_self(request, place.created_by)   # crediting a submission to someone else
    email = place.created_by.strip().lower()
    place.created_by = email

    name = (place.place_name or "").strip()
    if not name:
        raise HTTPException(status_code=400, detail="Give the place a name")
    for label, value in (("Name", name), ("Description", place.description or "")):
        if contains_banned_words(value):
            raise HTTPException(status_code=400, detail=f"{label} contains inappropriate language")

    place.latitude = round(place.latitude, COORD_DP)
    place.longitude = round(place.longitude, COORD_DP)

    # Spacing rule: at most one place per 100 m (against everything that
    # isn't rejected, including other users' pending spots).
    # Only the strip of latitude that can hold one is read (the margin is wider
    # than 100 m everywhere), so this does not grow with every place. No
    # longitude limit: it would have to wrap at the date line.
    strip = MIN_PLACE_SPACING_M / 100_000      # degrees; one is about 111 km
    for other in db.query(Place).filter(
            Place.status != "rejected",
            Place.latitude.between(place.latitude - strip,
                                   place.latitude + strip)).all():
        dist_m = calculate_haversine_km(
            place.latitude, place.longitude, other.latitude, other.longitude) * 1000.0
        if dist_m < MIN_PLACE_SPACING_M:
            if other.status == "approved":
                # Public already, so naming it tells the traveller why.
                detail = (f"'{other.place_name}' is only {int(dist_m)} m away — "
                          f"new places must be at least {MIN_PLACE_SPACING_M} m apart")
            else:
                # Somebody's submission that nobody has approved: neither its name
                # nor how far away it is is ours to give out, and probing
                # coordinates would map them (audit 2026-10-31, finding 12).
                detail = ("Another place is already that close — new places must "
                          f"be at least {MIN_PLACE_SPACING_M} m apart")
            raise HTTPException(status_code=400, detail=detail)

    # Daily quota: 10 submissions per contributor per (server) day.
    today = datetime.utcnow().strftime("%Y-%m-%d")
    todays = (
        db.query(Place)
        .filter(Place.created_by == email, Place.created_at.like(f"{today}%"))
        .count()
    )
    if todays >= MAX_PLACES_PER_DAY:
        raise HTTPException(
            status_code=400,
            detail=f"Daily limit reached — you can add up to {MAX_PLACES_PER_DAY} places a day",
        )

    # Built from the fields a traveller really supplies, not from the whole body
    # (audit 2026-10-31, finding 12). It used to be Place(**place.model_dump(...)),
    # so a submission could carry the admin's seed baseline (a rating that real
    # ratings cannot move, once approved) and any outside image address (a tracking
    # beacon for everyone who opens the spot, the reviewing admin included).
    # rating / num_ratings are derived from user ratings, never set directly.
    # is_paid stays: the app's submit sheet has a Paid toggle, and an admin reviews
    # the place before it shows to anyone.
    db_place = Place(
        latitude=place.latitude, longitude=place.longitude,
        place_name=place.place_name, description=place.description,
        is_paid=bool(place.is_paid),
        opening_time=place.opening_time, closing_time=place.closing_time,
        is_24_hours=bool(place.is_24_hours),
        image_url=_own_upload_url(place.image_url),
        seed_rating=0.0, seed_count=0,
        created_by=place.created_by)
    db_place.status = "pending"
    db_place.created_at = datetime.utcnow().isoformat()
    if place.category_ids:
        db_place.categories = db.query(Category).filter(Category.id.in_(place.category_ids)).all()
    db.add(db_place)
    db.commit()
    db.refresh(db_place)
    return db_place

# ── Location search (geocode + area containment query) ──────────────────────
#
# Searching "Edinburgh" returns the spots that lie inside Edinburgh's actual
# administrative boundary (Nominatim polygon), not within an arbitrary radius.
# Distances (from the area centre, used for display and tie-breaking) are
# computed in kilometres internally; `unit` is a thin conversion layer so
# miles/kilometres stay a presentation concern.
UNIT_TO_KM = {"mi": 1.609344, "km": 1.0}

# Geocoding answers change on OSM's timescale, not a traveller's, so they
# cache for a long time -- but every distinct search a traveller types adds an
# entry, and these dicts live for the life of the worker. Unbounded, that is a
# memory leak with a slow fuse (itinerary/weather.py had the same one). Cap and
# expire them the same way.
_GEO_CACHE_TTL_SECONDS = 24 * 3600
_GEO_CACHE_MAX_ENTRIES = 512


_GEO_CACHE_MISS = object()


def _geo_cache_get(cache: dict, key):
    """The cached value, or `_GEO_CACHE_MISS` when there is nothing usable.

    A distinct sentinel rather than None, because None is a perfectly good
    ANSWER here -- "this coordinate has no country", "this area is a point and
    so has no polygon". Testing `is not None` treated those as cache misses and
    re-asked Nominatim, which rate-limits to a request a second, every single
    time they came up.
    """
    entry = cache.get(key)
    if entry is None:
        return _GEO_CACHE_MISS
    stored_at, value = entry
    if time.time() - stored_at > _GEO_CACHE_TTL_SECONDS:
        cache.pop(key, None)
        return _GEO_CACHE_MISS
    return value


def _geo_cache_put(cache: dict, key, value) -> None:
    if len(cache) >= _GEO_CACHE_MAX_ENTRIES:
        # dicts keep insertion order, so the first key is the least recently
        # stored -- good enough when every entry expires on the same clock.
        cache.pop(next(iter(cache)), None)
    cache[key] = (time.time(), value)


_geocode_cache: dict = {}
_polygon_cache: dict = {}

def geocode_area_candidates(query: str):
    """Resolve a free-text location (city/town/place name) to up to 10
    lightweight candidate interpretations (no polygons — those are fetched
    lazily per candidate). Ambiguous names ("Livingston") resolve to several
    places; the caller picks the best match.

    Nominatim first. It has no typo tolerance: "edinbrugh" and "lake
    distrcit" find nothing, and every area search in the app (the wizard,
    Quick Build, Explore's Enter) came back empty for one slip. So when it
    finds nothing, or is down, Photon -- an OSM geocoder that tolerates typos
    -- is asked instead, and its answer is mapped onto the same candidate
    shape, OSM ids included, so polygons and the planner work unchanged.

    Only for text a traveller typed into a search and will see resolved.
    Code that geocodes silently -- a profile address turned into a country --
    uses geocode_exact_candidates: a guess nobody sees must not become a fact
    about them.
    """
    key = query.strip().lower()
    if not key:
        return []
    found = _cached_lookup(key, _nominatim_area_candidates, key)
    if found:
        return found
    # Its own cache entry, so the exact path never reads a Photon guess.
    return _cached_lookup(f"photon:{key}", _photon_area_candidates, key) or []


def geocode_exact_candidates(query: str):
    """Nominatim only -- no typo tolerance -- for callers that geocode
    silently. Shares Nominatim's cache entries with geocode_area_candidates."""
    key = query.strip().lower()
    if not key:
        return []
    return _cached_lookup(key, _nominatim_area_candidates, key) or []


def _cached_lookup(cache_key: str, fetch, key: str):
    """`fetch(key)` through the geocode cache. An answer is kept, "nowhere"
    included; an outage (None) is not remembered as a fact about the world."""
    cached = _geo_cache_get(_geocode_cache, cache_key)
    if cached is not _GEO_CACHE_MISS:
        return cached
    result = fetch(key)
    if result is not None:
        _geo_cache_put(_geocode_cache, cache_key, result)
    return result


def _nominatim_area_candidates(key: str):
    """Nominatim's candidates for `key`, or None when it could not answer."""
    url = (
        "https://nominatim.openstreetmap.org/search?q="
        f"{urllib.parse.quote(key)}&format=json&limit=10"
    )
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "GoYo-App/1.0"})
        with urllib.request.urlopen(req, timeout=8) as response:
            data = pyjson.loads(response.read().decode("utf-8"))
            candidates = []
            for entry in data:
                bbox_raw = entry.get("boundingbox")  # [south, north, west, east]
                bbox = tuple(float(v) for v in bbox_raw) if bbox_raw else None
                # Third-party data: coerce numerics, sanitize the text that
                # flows back into API responses.
                lat, lon = float(entry["lat"]), float(entry["lon"])
                if not (-90 <= lat <= 90 and -180 <= lon <= 180):
                    continue
                candidates.append({
                    "lat": lat,
                    "lon": lon,
                    "name": sanitize_text(str(entry.get("display_name", key)))[:200],
                    "bbox": bbox,
                    "osm_type": entry.get("osm_type"),
                    "osm_id": entry.get("osm_id"),
                })
            return candidates
    except Exception:
        return None


# Photon names an OSM object by a one-letter type; Nominatim, whose shape
# every caller (fetch_area_polygon, the planner's area payload) expects,
# spells it out.
_PHOTON_OSM_TYPES = {"R": "relation", "W": "way", "N": "node"}

def _photon_fetch(key: str):
    """One Photon search -- the only function that talks to it."""
    url = ("https://photon.komoot.io/api/?q="
           f"{urllib.parse.quote(key)}&limit=10&lang=en")
    req = urllib.request.Request(
        url, headers={"User-Agent": "GoYo-App/1.0 (+https://goyonders.com)"})
    with urllib.request.urlopen(req, timeout=8) as response:
        return pyjson.loads(response.read().decode("utf-8"))

def _photon_area_candidates(key: str):
    """Photon's candidates for `key` in Nominatim's shape, or None when it
    could not answer. Real areas (an `extent`) come before points, so a
    station called "Edinburgh Waverley" never outranks Edinburgh itself."""
    try:
        data = _photon_fetch(key)
    except Exception:
        return None
    features = data.get("features") if isinstance(data, dict) else None
    areas, points = [], []
    for feature in features if isinstance(features, list) else []:
        if not isinstance(feature, dict):
            continue
        try:
            props = feature.get("properties") or {}
            lon, lat = (float(v) for v in feature["geometry"]["coordinates"][:2])
        except Exception:
            continue
        if not (-90 <= lat <= 90 and -180 <= lon <= 180):
            continue
        bbox = None
        try:
            # extent is [west, north, east, south]; candidates carry
            # (south, north, west, east) like Nominatim's boundingbox.
            west, north, east, south = (float(v) for v in props.get("extent") or ())
            if south <= north and west <= east:
                bbox = (south, north, west, east)
        except (TypeError, ValueError):
            bbox = None
        parts = []
        for part in (props.get("name"), props.get("state"), props.get("country")):
            if part and str(part) not in parts:
                parts.append(str(part))
        (areas if bbox else points).append({
            "lat": lat,
            "lon": lon,
            "name": sanitize_text(", ".join(parts) or key)[:200],
            "bbox": bbox,
            "osm_type": _PHOTON_OSM_TYPES.get(props.get("osm_type")),
            "osm_id": props.get("osm_id"),
        })
    return areas + points

_neighbourhood_cache: dict = {}

# Naming is a nice-to-have on a builder whose headline promise is speed. A
# healthy lookup measures ~0.2s, but if Nominatim is slow or rate-limiting,
# one call per day would add timeout x days to every plan. After a failure,
# stop asking for a while and let the days go unnamed -- the trip is worth
# more than the labels.
_NAMING_COOLDOWN_SECONDS = 120
_NAMING_TIMEOUT_SECONDS = 3
# A name that was found is stable for as long as any other geocode. A name
# that was NOT found usually means the lookup was rate-limited or the answer
# arrived without a district field -- transient conditions that must not
# leave a day unnamed for a whole day, so misses are retried far sooner.
_NAMING_MISS_TTL_SECONDS = 600
_naming_paused_until = 0.0


def neighbourhood_name(lat: float, lon: float):
    """Name the district a coordinate sits in -- "Old Town", "Leith".

    Used to title a trip day after where it actually is instead of "Day 2".
    Nominatim at zoom=14 answers with the neighbourhood level; the fields are
    tried from most specific to least so a dense city gives a district and a
    small town still gives the town rather than nothing.

    Cached on ~110 m cells, because a day's centroid barely moves between two
    builds of the same trip and Nominatim asks for one request a second.
    Returns None on anything unexpected -- a day without a name is a cosmetic
    loss, and must never delay or fail a trip.
    """
    global _naming_paused_until
    key = (round(lat, 3), round(lon, 3))
    entry = _neighbourhood_cache.get(key)
    if entry is not None:
        stored_at, value = entry
        age = time.time() - stored_at
        ttl = _GEO_CACHE_TTL_SECONDS if value else _NAMING_MISS_TTL_SECONDS
        if age <= ttl:
            return value or None
        _neighbourhood_cache.pop(key, None)
    if time.time() < _naming_paused_until:
        return None
    url = (
        "https://nominatim.openstreetmap.org/reverse?"
        f"lat={lat}&lon={lon}&format=json&zoom=14&addressdetails=1"
    )
    name = None
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "GoYo-App/1.0"})
        with urllib.request.urlopen(req, timeout=_NAMING_TIMEOUT_SECONDS) as response:
            address = pyjson.loads(response.read().decode("utf-8")).get("address") or {}
            for field in ("neighbourhood", "suburb", "quarter", "city_district",
                          "borough", "town", "village", "city"):
                value = address.get(field)
                if isinstance(value, str) and value.strip():
                    name = sanitize_text(value.strip())[:60]
                    break
    except Exception:
        # A reachable Nominatim that simply does not know this spot is cached
        # as a miss below; an UNREACHABLE one must not be retried once per day
        # for the rest of the plan.
        _naming_paused_until = time.time() + _NAMING_COOLDOWN_SECONDS
        return None
    # Cache the miss too ("" not None), so an unnamed spot is not re-fetched
    # on every rebuild of the same trip.
    _geo_cache_put(_neighbourhood_cache, key, name or "")
    return name


_country_cache: dict = {}

def country_from_latlon(lat: float, lon: float):
    """Reverse-geocode coordinates to a country name (Nominatim, zoom=3).
    Cached on coarse ~10 km cells — country lookups don't need precision."""
    key = (round(lat, 1), round(lon, 1))
    cached = _geo_cache_get(_country_cache, key)
    if cached is not _GEO_CACHE_MISS:
        return cached
    url = (
        "https://nominatim.openstreetmap.org/reverse?"
        f"lat={lat}&lon={lon}&format=json&zoom=3&addressdetails=1"
    )
    country = None
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "GoYo-App/1.0"})
        with urllib.request.urlopen(req, timeout=8) as response:
            data = pyjson.loads(response.read().decode("utf-8"))
            country = (data.get("address") or {}).get("country")
            if country:
                country = sanitize_text(str(country)).strip()[:80] or None
    except Exception:
        country = None
    _geo_cache_put(_country_cache, key, country)
    return country

def place_label_from_latlon(lat: float, lon: float):
    """A human "City, Country" label for coordinates (device history)."""
    url = (
        "https://nominatim.openstreetmap.org/reverse?"
        f"lat={lat}&lon={lon}&format=json&zoom=10&addressdetails=1"
    )
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "GoYo-App/1.0"})
        with urllib.request.urlopen(req, timeout=8) as response:
            addr = (pyjson.loads(response.read().decode("utf-8")).get("address") or {})
        city = addr.get("city") or addr.get("town") or addr.get("village") \
            or addr.get("state") or addr.get("county")
        country = addr.get("country")
        parts = [p for p in (city, country) if p]
        label = ", ".join(parts)
        return sanitize_text(label).strip()[:120] or None
    except Exception:
        return None

def coarsen_place_label(label: str, lat: Optional[float] = None,
                        lon: Optional[float] = None) -> str:
    """Reduce a location label to something safe to show other travellers.

    A Connect profile's location is public, so it must never carry street-level
    detail — "22, Gilmerton Dykes Street" identifies someone's home. Prefer a
    city-level reverse geocode of the coordinates ("Edinburgh, United
    Kingdom"); if that is unavailable, fall back to stripping the label down to
    its least specific parts and dropping anything that looks like a street or
    house number.
    """
    if lat is not None and lon is not None:
        derived = place_label_from_latlon(lat, lon)
        if derived:
            return derived[:120]

    label = sanitize_text(label or "").strip()
    if not label:
        return ""
    # Only reached when the reverse geocode failed, so err on the side of being
    # too vague: it is far better to say "Scotland, United Kingdom" than to
    # leak a doorstep. Anything that looks like a house number, a street or a
    # postcode is dropped, THEN the broadest remaining parts are kept.
    parts = [p.strip() for p in label.split(",") if p.strip()]
    # Whole words only: a substring test would strike "United Kingdom" for
    # containing "unit". Short abbreviations (st, rd, dr) are left out on
    # purpose — "St Albans" is a town, not a street.
    street_re = re.compile(
        r"\b(street|road|lane|avenue|boulevard|crescent|terrace|drive|close|"
        r"flat|apartment)\b", re.IGNORECASE)

    def is_house_number(s: str) -> bool:
        return s.replace("-", "").replace("/", "").replace(" ", "").isdigit()

    def is_postcode(s: str) -> bool:
        # "EH17", "NW1 6XE", "94103" — short, and mixes digits with letters
        # (or is all digits). Real city names don't look like this.
        t = s.replace(" ", "")
        return len(t) <= 8 and any(c.isdigit() for c in t)

    broad = [p for p in parts
             if not is_house_number(p)
             and not is_postcode(p)
             and not street_re.search(p)]
    if not broad:
        return ""          # nothing safe survived — say nothing at all
    return ", ".join(broad[-2:])[:120]

def country_from_text(address: str):
    """Country for a free-text address (profile 'personal information'):
    geocode the address, then reverse the hit at country zoom."""
    if not (address or "").strip():
        return None
    candidates = geocode_exact_candidates(address)
    if not candidates:
        return None
    return country_from_latlon(candidates[0]["lat"], candidates[0]["lon"])

def top_spots_in_country(db: Session, country: str, limit: int = 5):
    """The best-rated approved spots inside a country's boundary — reuses
    the same Nominatim bbox+polygon containment used by location search."""
    for geo in geocode_exact_candidates(country):
        rows = [
            p for p in _places_in_bbox(db, _candidate_bounds(geo))
            if (p.status or "approved") == "approved"
        ]
        if not rows:
            continue
        geometry = fetch_area_polygon(geo["osm_type"], geo["osm_id"])
        # Best first, so the border is checked only until `limit` spots are found.
        rows.sort(key=lambda p: (-(p.rating or 0.0), -(p.num_ratings or 0)))
        inside = list(islice(
            (p for p in rows
             if geometry is None or point_in_area(p.latitude, p.longitude, geometry)),
            limit))
        if inside:
            return inside
    return []

def fetch_area_polygon(osm_type, osm_id):
    """Fetch the boundary polygon for one Nominatim result (lazy — only for
    candidates whose bounding box actually contains spots)."""
    if not osm_type or not osm_id:
        return None
    key = f"{osm_type}:{osm_id}"
    cached = _geo_cache_get(_polygon_cache, key)
    if cached is not _GEO_CACHE_MISS:
        return cached
    prefix = {"relation": "R", "way": "W", "node": "N"}.get(osm_type)
    if prefix is None:
        return None
    url = (
        "https://nominatim.openstreetmap.org/lookup?osm_ids="
        f"{prefix}{osm_id}&format=json&polygon_geojson=1"
    )
    geometry = None
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "GoYo-App/1.0"})
        with urllib.request.urlopen(req, timeout=8) as response:
            data = pyjson.loads(response.read().decode("utf-8"))
            if data:
                geometry = data[0].get("geojson")
                if geometry and geometry.get("type") not in ("Polygon", "MultiPolygon"):
                    geometry = None  # points/lines can't contain spots
    except Exception:
        geometry = None
    _geo_cache_put(_polygon_cache, key, geometry)
    return geometry

def _ring_bands(ring):
    """`ring`'s edges grouped by latitude, so a point is tested against the edges
    at its own latitude rather than the whole border (a country's has tens of
    thousands). Edge i runs from point i-1 to point i; points are [lon, lat].
    Returns (ring, south, north, bands), each band holding edge numbers."""
    lats = [v[1] for v in ring]
    south, north = min(lats, default=0.0), max(lats, default=0.0)
    bands = [array("I") for _ in range(len(ring) // 16 + 1)]
    if north > south:
        rows = [_band(lat, south, north, len(bands)) for lat in lats]
        for i, row in enumerate(rows):
            for k in range(min(row, rows[i - 1]), max(row, rows[i - 1]) + 1):
                bands[k].append(i)
    return ring, south, north, bands

def _band(lat: float, south: float, north: float, count: int) -> int:
    return min(int((lat - south) / (north - south) * count), count - 1)

def _point_in_ring(lat: float, lon: float, banded) -> bool:
    """Ray-casting point-in-ring test on a ring from `_ring_bands`."""
    ring, south, north, bands = banded
    if not south <= lat < north:
        return False
    inside = False
    for i in bands[_band(lat, south, north, len(bands))]:
        xi, yi = ring[i][0], ring[i][1]
        xj, yj = ring[i - 1][0], ring[i - 1][1]
        if (yi > lat) != (yj > lat) and lon < (xj - xi) * (lat - yi) / (yj - yi) + xi:
            inside = not inside
    return inside

def point_in_area(lat: float, lon: float, geometry) -> bool:
    """True if the point lies inside the GeoJSON Polygon/MultiPolygon
    (even-odd rule per polygon, so interior holes are respected)."""
    polygons = geometry.get("_bands")
    if polygons is None:
        # Kept on the geometry, which fetch_area_polygon caches for a day.
        polygons = geometry["_bands"] = [
            [_ring_bands(ring) for ring in rings]
            for rings in ([geometry["coordinates"]] if geometry["type"] == "Polygon"
                          else geometry["coordinates"])]
    for rings in polygons:
        crossings = sum(1 for ring in rings if _point_in_ring(lat, lon, ring))
        if crossings % 2 == 1:
            return True
    return False

def _candidate_bounds(geo: dict):
    if geo["bbox"]:
        return geo["bbox"]
    return (geo["lat"], geo["lat"], geo["lon"], geo["lon"])

def _places_in_bbox(db: Session, bounds, *options):
    """Coarse spatial prune on the (latitude, longitude) index. A caller that
    reads each place's categories passes selectinload(Place.categories)."""
    south, north, west, east = bounds
    return (
        db.query(Place)
        .options(*options)
        .filter(Place.latitude.between(south, north))
        .filter(Place.longitude.between(west, east))
        .all()
    )

# The three place-search routes (this, /api/app/geocode and /api/app/areas/search) all
# resolve free text through Nominatim, with Photon behind it, and none needs a sign-in
# (audit 2026-10-31, finding 11). One shared allowance each for whoever is asking, per
# account when there is a token and per address when there is not. The wizard waits
# 400 ms after the last keystroke before it asks, so a person types a handful of
# searches a minute; answers are cached for a day, so only new text reaches Nominatim.
_GEO_ACCOUNT_LIMIT = 60             # searches per window per account
_GEO_IP_LIMIT = 120                 # ...per address, for callers with no token
_GEO_WINDOW_S = 60.0

@app.get("/api/app/places/search")
def search_places_in_area(request: Request, location: str, unit: str = "mi",
                          db: Session = Depends(get_db)):
    """Geocode `location` and return the places contained in that area's
    boundary, sorted server-side: rating descending, ties broken by
    distance to the area centre, then by review count.

    Ambiguous names resolve to several candidate areas; the first
    interpretation that actually contains spots wins (so "Livingston"
    prefers the Scottish town over the US counties when the spots are
    in Scotland). Boundary polygons are fetched lazily — only for
    candidates whose bounding box has any spots at all."""
    _ration("geo", request, _GEO_ACCOUNT_LIMIT, _GEO_IP_LIMIT, _GEO_WINDOW_S)
    if unit not in UNIT_TO_KM:
        raise HTTPException(status_code=400, detail=f"Unsupported unit '{unit}'. Use one of: {', '.join(UNIT_TO_KM)}")

    geo_candidates = geocode_area_candidates(location)
    if not geo_candidates:
        raise HTTPException(status_code=404, detail=f"Could not resolve location '{location}'")

    geo = geo_candidates[0]
    bounds = _candidate_bounds(geo)
    in_area = []
    used_boundary = False

    for cand in geo_candidates:
        cand_bounds = _candidate_bounds(cand)
        bbox_hits = _places_in_bbox(db, cand_bounds, selectinload(Place.categories))
        if not bbox_hits:
            continue  # cheap skip — no network, no polygon needed

        # Exact containment against the administrative boundary.
        polygon = fetch_area_polygon(cand.get("osm_type"), cand.get("osm_id"))
        matches = []
        for p in bbox_hits:
            if polygon is not None and not point_in_area(p.latitude, p.longitude, polygon):
                continue
            dist_km = calculate_haversine_km(cand["lat"], cand["lon"], p.latitude, p.longitude)
            matches.append((p, dist_km))
        if matches:
            geo, bounds, in_area = cand, cand_bounds, matches
            used_boundary = polygon is not None
            break

    center_lat, center_lon = geo["lat"], geo["lon"]
    south, north, west, east = bounds

    # Rating desc; ties by distance to centre asc, then review count desc.
    in_area.sort(key=lambda t: (-(t[0].rating or 0.0), t[1], -(t[0].num_ratings or 0)))

    return {
        "query": location,
        "resolved_location": {
            "name": geo["name"],
            "latitude": center_lat,
            "longitude": center_lon,
            "bounding_box": {
                "south": south,
                "north": north,
                "west": west,
                "east": east,
            },
            "match": "boundary" if used_boundary else "bounding_box",
        },
        "count": len(in_area),
        "results": [
            {
                "id": p.id,
                "place_name": p.place_name,
                "latitude": p.latitude,
                "longitude": p.longitude,
                "image_url": p.image_url,
                "description": p.description,
                "rating": p.rating or 0.0,
                "num_ratings": p.num_ratings or 0,
                "is_paid": bool(p.is_paid),
                "opening_time": p.opening_time,
                "closing_time": p.closing_time,
                "is_24_hours": bool(p.is_24_hours),
                # Hand-built, so PlaceSchema's key is not inherited: without it
                # a spot opened from this search never shows its Trailhead card.
                "trailheads_enabled": bool(p.trailheads_enabled),
                "categories": [
                    {"id": c.id, "name": c.name, "icon_name": c.icon_name}
                    for c in p.categories
                ],
                "distance": {
                    "value": round(dist_km / UNIT_TO_KM[unit], 2),
                    "unit": unit,
                    "km": round(dist_km, 2),
                },
            }
            for p, dist_km in in_area
        ],
    }

def _lock_place(db: Session, place_id: int) -> bool:
    """Hold the place row until the caller's commit (Postgres; SQLite has one
    writer anyway). Whether it exists. Every change to a place's ratings and
    every recalculation of its average takes this first, so they go one at a
    time and each one's sum sees every rating committed before it."""
    return db.execute(select(Place.id).where(Place.id == place_id)
                      .with_for_update()).first() is not None

def recalc_place_rating(db: Session, place: Place):
    """Derive Place.rating / num_ratings from the OPTIONAL admin seed blended
    with every real user rating. The seed is a fixed baseline (e.g. 4.5 from
    122 people); each genuine rating shifts the average and bumps the count,
    so the displayed number only ever moves because of real people.

    Holds the place row (_lock_place) for the caller's transaction, so the
    sum and the write cannot interleave with another rating change. The
    caller commits and THEN clears the places cache: cleared before the
    commit, a request in between refills it with the old numbers."""
    if _lock_place(db, place.id) and not db.is_modified(place):
        # What the lock now protects, not what was read before it: an admin
        # may have changed the seed in between. A caller that is changing
        # the place itself (the admin edit) keeps its own values.
        db.refresh(place)
    total, count = (
        db.query(func.sum(PlaceRating.rating), func.count(PlaceRating.id))
        .filter(PlaceRating.place_id == place.id)
        .first()
    )
    real_sum = float(total or 0.0)
    real_count = int(count or 0)
    seed_count = int(place.seed_count or 0)
    seed_sum = float(place.seed_rating or 0.0) * seed_count
    denom = real_count + seed_count
    place.rating = round((real_sum + seed_sum) / denom, 2) if denom > 0 else 0.0
    place.num_ratings = denom

# What a stored rating is: a finite number from 1 to 5. The route checks it
# (_rating_is_valid) and, on Postgres, so does the table (PLACE_RATING_CHECK):
# its float columns hold NaN and +/-Infinity, and a single NaN row makes the
# spot's average NaN. 'NaN' sorts above every number in Postgres, so the range
# alone refuses it; the last clause says so for whoever reads this next.
PLACE_RATING_CHECK = "ck_place_ratings_rating_valid"
_PG_RATING_VALID = "rating >= 1 AND rating <= 5 AND rating <> 'NaN'::float8"

def _rating_is_valid(value) -> bool:
    return (isinstance(value, (int, float)) and math.isfinite(value)
            and 1 <= value <= 5)

def repair_place_ratings(bind) -> dict:
    """Delete stored ratings that are not a finite 1 to 5, recalculate the
    places they were part of, and on Postgres add PLACE_RATING_CHECK so the
    table refuses them from then on. Deleted, not quarantined: a NaN or an
    out-of-range value says nothing about the spot that could be kept, and
    the traveller can simply rate again. Places whose stored average is
    itself not a number from 0 to 5 are recalculated too.

    Runs at startup under the schema lock, and is idempotent: once the
    constraint is in place no bad row can exist, so later runs only look.
    SQLite has no constraint here (it stores NaN as NULL, which the NOT NULL
    column refuses), so it is cleaned on every run instead. Returns
    {"deleted": n, "places": [ids recalculated], "constraint": present,
    "owner_index": whether the upsert's conflict target exists}."""
    is_pg = bind.dialect.name == "postgresql"
    if is_pg:
        bad_rating = f"NOT ({_PG_RATING_VALID})"
        bad_average = ("NOT (rating >= 0 AND rating <= 5 "
                       "AND rating <> 'NaN'::float8)")
    else:
        bad_rating = "rating IS NULL OR NOT (rating >= 1 AND rating <= 5)"
        bad_average = "NOT (rating >= 0 AND rating <= 5)"

    def _has_check(conn) -> bool:
        return conn.execute(text(
            "SELECT 1 FROM pg_constraint WHERE conname = :n "
            "AND conrelid = 'place_ratings'::regclass"),
            {"n": PLACE_RATING_CHECK}).first() is not None

    deleted, places, constraint = 0, set(), False
    with bind.connect() as conn:
        if is_pg:
            # Bounded, so a boot waits at most this long for the table -- and
            # so do the requests queued behind the lock meanwhile. A busy
            # table costs a retry at the next start, not a stall.
            conn.execute(text("SET LOCAL lock_timeout = '3s'"))
            constraint = _has_check(conn)
        if not constraint:
            if is_pg:
                # Nothing may write a rating between the clean-up and the
                # ALTER, or the old container still serving mid-deploy could
                # slip in a NaN and the ALTER would fail on it. ACCESS
                # EXCLUSIVE from the start, as the ALTER needs: taking a
                # weaker lock first and upgrading could deadlock with a
                # request that has read the table and is about to write it.
                conn.execute(text(
                    "LOCK TABLE place_ratings IN ACCESS EXCLUSIVE MODE"))
                constraint = _has_check(conn)   # another worker beat us to it
            if not constraint:
                rows = conn.execute(text(
                    f"DELETE FROM place_ratings WHERE {bad_rating} "
                    f"RETURNING place_id")).all()
                deleted = len(rows)
                places = {r[0] for r in rows if r[0] is not None}
                if is_pg:
                    conn.execute(text(
                        f"ALTER TABLE place_ratings ADD CONSTRAINT "
                        f"{PLACE_RATING_CHECK} CHECK ({_PG_RATING_VALID})"))
                    constraint = True
        conn.commit()
        places |= {r[0] for r in conn.execute(text(
            f"SELECT id FROM places WHERE {bad_average}"))}
        conn.commit()
    # The rating upsert's conflict target. Without it every rating is a 500
    # (Postgres refuses an ON CONFLICT that matches no index), so say so loudly.
    from sqlalchemy import inspect as _sa_inspect
    owner_index = "ux_place_ratings_owner" in {
        i["name"] for i in _sa_inspect(bind).get_indexes("place_ratings")}
    if not owner_index:
        log.error("[ratings] ux_place_ratings_owner is missing: ratings will "
                  "fail until it exists (see _ADDITIVE_UNIQUE_INDEXES)")

    if places:
        with Session(bind=bind, autoflush=False) as db:
            for pid in sorted(places):
                place = db.get(Place, pid)
                if place is not None:
                    recalc_place_rating(db, place)
                    db.commit()
        _invalidate_places_cache()
    if deleted or places:
        # Counts only: the rows named no one worth naming in a log.
        log.warning("[ratings] deleted %d invalid ratings, recalculated %d "
                    "places", deleted, len(places))
    return {"deleted": deleted, "places": sorted(places),
            "constraint": constraint, "owner_index": owner_index}

def _place_visible(place: Optional["Place"], caller_key: str) -> bool:
    """THE visibility rule for a spot and everything hung off it -- its
    hours, trailheads, photos, check-ins and ratings: an approved spot for
    everyone, a pending one only for whoever submitted it, a rejected one
    (or none) for nobody. Callers answer anything else as a 404, like a spot
    that does not exist. `caller_key`: the caller's lower-cased address
    (_bearer_key, or the signed-in account's own), "" when signed out.

    A contributor's own content on a spot that stopped being visible stays
    theirs to remove: the photo edit routes go by ownership alone, and the
    photo list still shows the caller their own (get_visit_photos)."""
    if place is None:
        return False
    if place.status == "approved":
        return True
    return (place.status == "pending" and bool(caller_key)
            and (place.created_by or "").strip().lower() == caller_key)

@app.post("/api/app/places/{place_id}/rate", response_model=PlaceSchema)
def rate_app_place(place_id: int, rating: float, user_email: str,
                   request: Request, db: Session = Depends(get_db)):
    if not user_email or not user_email.strip():
        raise HTTPException(status_code=401, detail="Sign in to rate places")
    # `rating < 1 or rating > 5` let NaN through (every comparison with it is
    # false), the query parser hands over "NaN" and "Infinity" as floats, and
    # Postgres keeps both: one such rating made the spot's average NaN.
    if not _rating_is_valid(rating):
        raise HTTPException(status_code=400, detail="Rating must be between 1 and 5")
    db_place = db.query(Place).filter(Place.id == place_id).first()
    if not db_place:
        raise HTTPException(status_code=404, detail="Place not found")

    me = _caller_account(request, db, user_email)
    uid, user_email = me.id, (me.email or "").strip().lower()
    if not _place_visible(db_place, user_email):
        raise HTTPException(status_code=404, detail="Place not found")
    # Only travelers who actually completed the place may rate it.
    if not db.query(PlaceVisit).filter(
        PlaceVisit.user_id == uid, PlaceVisit.place_id == place_id
    ).first():
        raise HTTPException(status_code=403, detail="Visit and complete this place before rating it")

    # Each request used to save its rating, sum the ratings it could see and
    # write that onto the place: two at once each missed the other's row and
    # the count came out one short. Two first ratings from one account both
    # found no row and both inserted, and the loser died on the unique key
    # (a 500). Now the place row is held from before the write to the commit,
    # so rating changes to one place go one at a time and each sums every
    # rating there is, and the write is an upsert on the owner key.
    # The address first, then the place: the order a rename takes its locks
    # in (address, then rows). The upsert is a Core statement, which the
    # flush-time address guard cannot see, so it is held here instead.
    _hold_account_address(db, uid, user_email)
    if not _lock_place(db, place_id):
        db.rollback()
        raise HTTPException(status_code=404, detail="Place not found")
    db.refresh(db_place)
    if not _place_visible(db_place, user_email):   # rejected meanwhile
        db.rollback()
        raise HTTPException(status_code=404, detail="Place not found")
    if db.get_bind().dialect.name == "postgresql":
        from sqlalchemy.dialects.postgresql import insert as insert_new
    else:
        from sqlalchemy.dialects.sqlite import insert as insert_new
    stmt = insert_new(PlaceRating).values(
        user_email=user_email, place_id=place_id, rating=rating, **_owned(uid))
    # ux_place_ratings_owner, the partial one-owner index (_ADDITIVE_UNIQUE_
    # INDEXES): the target must name its columns and predicate exactly.
    stmt = stmt.on_conflict_do_update(
        index_elements=[PlaceRating.user_id, PlaceRating.place_id],
        index_where=PlaceRating.user_id.isnot(None),
        set_={"rating": stmt.excluded.rating})
    try:
        db.execute(stmt)
    except IntegrityError:
        # The other unique key, (user_email, place_id): a row for this
        # address and spot that is not this account's -- one written before
        # account-ID ownership and not settled yet.
        db.rollback()
        raise HTTPException(status_code=409,
                            detail="Couldn't save your rating. Try again later.")

    recalc_place_rating(db, db_place)
    db.commit()
    _invalidate_places_cache()        # after the commit: never refill it stale
    db.refresh(db_place)
    return db_place

@app.get("/api/app/users/{email}/ratings")
def get_user_ratings(email: str, request: Request,
                     db: Session = Depends(get_db)):
    """All ratings this user has submitted, keyed by place."""
    uid = _caller_account(request, db, email).id
    rows = db.query(PlaceRating).filter(PlaceRating.user_id == uid).all()
    return [{"place_id": r.place_id, "rating": r.rating} for r in rows]

# ── Gamification: visits, XP & levels ────────────────────────────────────────
#
# Every place is a real-world "task". The client only ever reports raw
# coordinates; the SERVER decides whether a completion is justified
# (radius check + impossible-travel anti-cheat) and how much XP it pays.

# XP needed to gain each successive level follows a 1-2-5 decade curve:
# 10, 20, 50, 100, 200, 500, 1000, ... (cumulative 10, 30, 80, 180, 380, 880…)
def xp_increment_for_level(level: int) -> int:
    """XP required to go from `level` to `level + 1` (level is 0-based)."""
    series = (1, 2, 5)
    return 10 * series[level % 3] * (10 ** (level // 3))

def level_from_xp(total_xp: int):
    """Resolve total XP into (level, xp_into_level, xp_needed_for_next)."""
    level, remaining = 0, total_xp
    while remaining >= xp_increment_for_level(level):
        remaining -= xp_increment_for_level(level)
        level += 1
    return level, remaining, xp_increment_for_level(level)

# How close (metres) a user must be, by category footprint: sprawling
# outdoor spots get a wider ring than a cafe or bar.
LARGE_AREA_CATEGORIES = {"Mountain", "Beach", "Waterfall", "Campsite"}
BASE_COMPLETION_RADIUS_M = 150.0
LARGE_COMPLETION_RADIUS_M = 200.0

# Anything implying faster travel than this between two claims is spoofing
# (covers cars and fast trains; nobody claims spots mid-flight).
MAX_TRAVEL_SPEED_KMH = 200.0

def completion_radius_m(place: Place) -> float:
    names = {c.name for c in (place.categories or [])}
    return LARGE_COMPLETION_RADIUS_M if names & LARGE_AREA_CATEGORIES else BASE_COMPLETION_RADIUS_M

def place_points(place: Place) -> int:
    """XP a place pays: the best of its categories' configured points."""
    pts = [c.points or 10 for c in (place.categories or [])]
    return max(pts) if pts else 10

# ── GoYo coins (hidden, cryptographically sealed) ────────────────────────────
#
# Economy — two entities:
#   GLOBAL VAULT: 100 coins minted into it per genuinely-new account
#     (10 signups → 1000 coins). The ONLY way coins come into existence.
#   USER WALLET: earned coins only — 5 per completed level, PAID FROM the
#     vault. Vault empty → the payout goes pending until new signups mint
#     more supply, then it's settled automatically.
# Deleting an account returns its wallet to the vault; restoring within 30
# days takes it back out. Re-registering >30 days after deletion mints
# NOTHING (the 5-year DeletedAccount ledger recognises the email) and old
# levels are never re-paid — so delete/re-register can't farm coins.
#
# Balances live ONLY on the server, HMAC-signed with a persistent secret
# key; no app-facing endpoint returns them. The app gets an opaque one-way
# digest to hash and store on the device — useless for reading the balance,
# but it lets the server cross-check the pair later.
COINS_PER_LEVEL = 5
SIGNUP_COIN_GRANT = 100       # minted into the GLOBAL VAULT per new account
RESTORE_WINDOW_DAYS = 30      # deleted accounts can be restored this long
DELETED_RETENTION_YEARS = 5   # ledger kept this long to stop coin farming
ADMIN_EMAIL = "admin@goyo.com"  # excluded from the leaderboard
_COIN_KEY_FILE = "coin_secret.key"

def _load_coin_secret() -> bytes:
    """Server-side signing key for the coin ledger seals. In production set
    GOYO_COIN_SECRET (a stable value kept out of version control) so the app
    is stateless — restarts and multiple hosts share one key and no seal
    breaks. Local dev falls back to a generated, gitignored key file."""
    env_secret = os.getenv("GOYO_COIN_SECRET", "").strip()
    if len(env_secret) >= 32:
        return env_secret.encode("utf-8")
    if os.path.exists(_COIN_KEY_FILE):
        with open(_COIN_KEY_FILE, "rb") as f:
            key = f.read().strip()
        if len(key) >= 32:
            return key
    key = secrets.token_bytes(48)
    with open(_COIN_KEY_FILE, "wb") as f:
        f.write(key)
    return key

_COIN_SECRET = _load_coin_secret()

# Wallets are sealed over the account id (seal_version 2) only once this is set
# on every worker: the build before this one verifies seals over the address and
# would read a v2 wallet as tampered. design.md, "Wallet cutover and rollback".
WALLET_SEAL_V2 = os.getenv("GOYO_WALLET_SEAL", "").strip().lower() == "v2"

def _coin_signature(email: str, coins: int, paid_levels: int, salt: str) -> str:
    return hmac.new(
        _COIN_SECRET, f"{email}|{coins}|{paid_levels}|{salt}".encode(), hashlib.sha256
    ).hexdigest()

def _vault_signature(coins: int, total_minted: int, salt: str) -> str:
    return hmac.new(
        _COIN_SECRET, f"vault|{coins}|{total_minted}|{salt}".encode(), hashlib.sha256
    ).hexdigest()

def _coin_vault_blob(email: str, coins: int) -> str:
    """Opaque digest for device-side storage: HMAC over a separate context
    string, base64-encoded. One-way — the coin count cannot be recovered
    from it without the server secret."""
    mac = hmac.new(
        _COIN_SECRET, f"wallet|{email}|{coins}".encode(), hashlib.sha256
    ).digest()
    return base64.urlsafe_b64encode(mac).decode()

def _coin_signature_v2(user_id: int, coins: int, paid_levels: int, salt: str) -> str:
    """The seal over the ACCOUNT (seal_version 2). `uid:` cannot collide with
    the legacy message: every real address contains an @."""
    return hmac.new(
        _COIN_SECRET, f"uid:{int(user_id)}|{coins}|{paid_levels}|{salt}".encode(),
        hashlib.sha256
    ).hexdigest()

def _coin_row_verified(row: "UserCoin") -> bool:
    """True if the wallet's seal is intact (no direct-DB tampering). Both seals
    are read whatever GOYO_WALLET_SEAL says, so this build can always verify
    what it or the one before it wrote."""
    if row.seal_version == 2:
        if row.user_id is None:
            return False
        expected = _coin_signature_v2(row.user_id, row.coins or 0,
                                      row.paid_levels or 0, row.salt or "")
    else:
        expected = _coin_signature(row.user_email, row.coins or 0,
                                   row.paid_levels or 0, row.salt or "")
    return hmac.compare_digest(row.signature or "", expected)

def _seal_coin_row(row: "UserCoin"):
    """Seal over the account once the cutover is on (WALLET_SEAL_V2) and the
    wallet has an owner; over the address until then. Never back down from 2."""
    row.salt = secrets.token_hex(16)
    if row.user_id is not None and (WALLET_SEAL_V2 or row.seal_version == 2):
        row.seal_version = 2
        row.signature = _coin_signature_v2(
            row.user_id, row.coins or 0, row.paid_levels or 0, row.salt)
    else:
        row.signature = _coin_signature(
            row.user_email, row.coins or 0, row.paid_levels or 0, row.salt)
    row.updated_at = datetime.now().isoformat()

def reseal_wallets(db: Session) -> dict:
    """Move every owned wallet's seal from its address to its account, once.

    Each is verified against the seal it has first; one that fails is reported
    as tampered and left exactly as it is -- resealing it would launder the
    tampering. Quarantined wallets are not touched: they have no owner to seal
    over. Serialised with every other coin write on the vault row, wallets
    refreshed under the lock, one commit. Reports the coin invariant and fixes
    nothing."""
    if not WALLET_SEAL_V2:
        return {"skipped": True}
    vault = _lock_vault(db)
    rows = (db.query(UserCoin)
            .filter(UserCoin.owner_state == account_ownership.OWNED,
                    UserCoin.user_id != None,                    # noqa: E711
                    or_(UserCoin.seal_version == None,           # noqa: E711
                        UserCoin.seal_version != 2))
            .order_by(UserCoin.id).all())
    out = {"resealed": 0, "tampered": 0}
    for row in rows:
        db.refresh(row)          # see _lock_vault
        if _coin_row_verified(row):
            _seal_coin_row(row)
            out["resealed"] += 1
        else:
            out["tampered"] += 1
    in_wallets = int(db.query(func.coalesce(func.sum(UserCoin.coins), 0)).scalar() or 0)
    out["balanced"] = ((vault.total_minted or 0) == (vault.coins or 0) + in_wallets)
    db.commit()
    if out["resealed"] or out["tampered"] or not out["balanced"]:
        log.warning("[ownership] wallets: %d resealed, %d tampered (left as "
                    "they are), vault %s", out["resealed"], out["tampered"],
                    "balanced" if out["balanced"] else "NOT balanced")
    return out

def _get_coin_row(db: Session, email: str,
                  uid: Optional[int] = None) -> "UserCoin":
    """The wallet, created empty on first use. May commit, so coin writers
    call it BEFORE _lock_vault -- a commit would release the lock -- and with
    nothing pending: losing the insert race rolls the session back. `uid`,
    when the caller already holds the account, is used rather than resolving
    `email` again, and a new wallet then takes the address the account holds
    now: `email` may be one a rename has since released."""
    if uid is None:
        uid = _require_account_id(db, email)
    else:
        email = db.query(User.email).filter(User.id == uid).scalar() or email
    row = db.query(UserCoin).filter(UserCoin.user_id == uid).first()
    if row is None:
        row = UserCoin(user_email=email, coins=0, paid_levels=0, **_owned(uid))
        _seal_coin_row(row)
        db.add(row)
        try:
            db.commit()
        except IntegrityError:
            # A new traveller's first screens call /progress more than once
            # at the same moment, and another worker created it first.
            db.rollback()
            row = db.query(UserCoin).filter(UserCoin.user_id == uid).one()
    return row

# ── The global vault (single sealed row; the only coin source) ───────────────

def _vault_verified(v: "GlobalVault") -> bool:
    return hmac.compare_digest(
        v.signature or "",
        _vault_signature(v.coins or 0, v.total_minted or 0, v.salt or ""),
    )

def _seal_vault(v: "GlobalVault"):
    v.salt = secrets.token_hex(16)
    v.signature = _vault_signature(v.coins or 0, v.total_minted or 0, v.salt)
    v.updated_at = datetime.now().isoformat()

# The vault row is the coin mutex (see _lock_vault), but before the first coin
# write on a fresh database there is no row to lock: concurrent first writes
# each found none and each created one, and the mints split across them --
# test_coin_races caught 2 and then 4 vaults on main's CI (2026-10-04).
# Creating it is serialised on an advisory lock of its own instead, and the
# row is looked for again once that lock is held.
_VAULT_CREATE_LOCK_KEY = 0x476F5976   # "GoYv"; any constant, distinct from the schema lock's


def _get_vault(db: Session) -> "GlobalVault":
    # Lowest id, the same row _lock_vault locks, should a stray second exist.
    def first():
        return db.query(GlobalVault).order_by(GlobalVault.id).first()

    v = first()
    if v is None:
        if db.get_bind().dialect.name == "postgresql":
            # Held until the commit below; the next writer in line then finds
            # the row this one made. Only ever on an empty vault table, so it
            # costs nothing once a vault exists.
            db.execute(text("SELECT pg_advisory_xact_lock(:k)"),
                       {"k": _VAULT_CREATE_LOCK_KEY})
            v = first()
        if v is None:
            v = GlobalVault(coins=0, total_minted=0)
            _seal_vault(v)
            db.add(v)
        # Ends the transaction either way, so the advisory lock goes with it.
        db.commit()
    return v

# THE COIN LOCK. Every coin write reads sealed rows, does the sum in Python,
# re-seals and writes back -- and production runs two workers on one Postgres.
# Unlocked, two signups both read vault=1000 and both wrote 1100: a mint gone,
# under a seal that still verified, because the seal is computed from whatever
# was written. The same shape paid a level twice, rewarded a referral twice
# and restored a deleted wallet twice (test_coin_races.py has each one).
#
# So the vault row doubles as a mutex. Every coin write goes:
#   1. _get_coin_row for any wallet it touches (that may commit),
#   2. v = _lock_vault(db),
#   3. db.refresh() the wallet and any record it decides on,
#   4. change them, then ONE commit -- which releases the lock.
# No commit between 2 and 4. One lock in one order means no deadlocks, and
# coin writes are rare and quick, so serialising them costs nothing here.
# SQLite ignores FOR UPDATE; there the WAL write lock is all there is.
def _lock_vault(db: Session) -> "GlobalVault":
    def locked():
        return (db.query(GlobalVault).order_by(GlobalVault.id)
                .with_for_update().populate_existing().first())
    v = locked()
    if v is None:          # first coin write on a brand-new database
        _get_vault(db)
        v = locked()
    return v

def _deposit_into(v: "GlobalVault", amount: int):
    """Coins returning to an already-locked vault (deleted wallets, voided
    levels) — a transfer, not a mint, so total_minted is untouched."""
    if amount > 0 and _vault_verified(v):
        v.coins = (v.coins or 0) + amount
        _seal_vault(v)

def _mint_signup_coins(db: Session):
    """The ONLY way coins are created: 100 minted into the global vault for
    a genuinely-new account. Immediately settles any pending level payouts
    the fresh supply can now cover."""
    v = _lock_vault(db)
    if not _vault_verified(v):
        db.commit()     # nothing written; just release the lock
        return  # tampered vault: freeze minting, stays visible to the admin
    v.coins = (v.coins or 0) + SIGNUP_COIN_GRANT
    v.total_minted = (v.total_minted or 0) + SIGNUP_COIN_GRANT
    _seal_vault(v)
    db.commit()
    _fulfil_pending(db)

def _user_level(db: Session, email: str) -> int:
    """Current level from verified visits (rejected places don't count)."""
    visits = (
        db.query(PlaceVisit)
        .join(Place, Place.id == PlaceVisit.place_id)
        .filter(PlaceVisit.user_id == _require_account_id(db, email),
                Place.status != "rejected")
        .all()
    )
    level, _, _ = level_from_xp(sum(v.points_awarded or 0 for v in visits))
    return level

def _sync_coins(db: Session, email: str, level: int,
                uid: Optional[int] = None) -> int:
    """Settle the wallet against `level`: each unpaid level draws 5 coins
    FROM the global vault. If the vault can't cover everything, the shortfall
    stays pending (`awaiting_coins`) until new signups mint more supply.
    Voided levels (rejected places) send their coins back to the vault.
    Tampered wallets are left untouched so the evidence stays visible.
    `uid` as in _get_coin_row."""
    row = _get_coin_row(db, email, uid=uid)
    if not _coin_row_verified(row):
        return row.coins or 0
    # Settled: write nothing. This runs on every Explore load, and it used to
    # re-seal regardless -- a blind write of a value read earlier, able to land
    # on top of a concurrent credit and erase it.
    if (row.paid_levels or 0) == level and not row.awaiting_coins:
        return row.coins or 0

    v = _lock_vault(db)
    db.refresh(row)   # re-read under the lock; see _lock_vault
    if not _coin_row_verified(row):
        db.commit()   # release the lock
        return row.coins or 0
    paid = row.paid_levels or 0

    if level > paid:
        if _vault_verified(v):
            affordable = min(level - paid, (v.coins or 0) // COINS_PER_LEVEL)
            if affordable > 0:
                v.coins = (v.coins or 0) - affordable * COINS_PER_LEVEL
                _seal_vault(v)
                row.coins = (row.coins or 0) + affordable * COINS_PER_LEVEL
                row.paid_levels = paid + affordable
    elif level < paid:
        # Levels voided after payout: return those coins to the vault.
        refund = min((paid - level) * COINS_PER_LEVEL, row.coins or 0)
        row.coins = (row.coins or 0) - refund
        row.paid_levels = level
        _deposit_into(v, refund)

    if level > paid and (row.paid_levels or 0) == paid and row.awaiting_coins:
        db.commit()   # vault still dry and already pending: nothing to write
        return row.coins or 0
    row.awaiting_coins = (row.paid_levels or 0) < level
    _seal_coin_row(row)
    db.commit()
    return row.coins or 0

def _fulfil_pending(db: Session):
    """After a mint: settle unpaid referral rewards first (small, fixed),
    then travellers whose level payouts went pending while the vault was
    empty (oldest wallets first)."""
    _settle_referrals(db)
    pending = (db.query(UserCoin, User.email)
               .join(User, User.id == UserCoin.user_id)
               .filter(UserCoin.awaiting_coins == True,
                       UserCoin.owner_state == account_ownership.OWNED,
                       # A deleted account's wallet is not paid. A held
                       # deletion leaves the flag as it was (the wallet is not
                       # written), and paying it would move coins the erasure
                       # then cannot settle.
                       User.status != "Deleted")
               .order_by(UserCoin.id.asc())
               .all())
    for _row, owner_email in pending:      # quarantined wallets wait for review
        if _reserve_left(db) <= 0:
            break
        _sync_coins(db, owner_email, _user_level(db, owner_email))

def _reserve_left(db: Session) -> int:
    v = _get_vault(db)
    return v.coins or 0

# ── Refer a friend (codes + 20-coin reward from the vault) ───────────────────
REFERRAL_REWARD = 20

def _referral_code_for(db: Session, user: "User") -> str:
    """The user's shareable code — GOYO- + 6 chars, minted on first ask."""
    if user.referral_code:
        return user.referral_code
    alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"  # no 0/O/1/I lookalikes
    while True:
        code = "GOYO-" + "".join(secrets.choice(alphabet) for _ in range(6))
        if not db.query(User).filter(User.referral_code == code).first():
            break
    user.referral_code = code
    db.commit()
    return code

def _credit_wallet_from_vault(db: Session, email: str, amount: int,
                              referral: "Referral" = None) -> bool:
    """Move `amount` coins vault → wallet (a transfer, never a mint).
    False when the vault can't cover it or a seal is broken.

    With `referral`, this IS that referral's reward: it is marked rewarded in
    the same commit, and one found already rewarded under the lock pays
    nothing and counts as settled (True). Two workers settling the same
    referral used to both see rewarded=False and both pay."""
    row = _get_coin_row(db, email)
    v = _lock_vault(db)
    db.refresh(row)
    if referral is not None:
        db.refresh(referral)
        if referral.rewarded:
            db.commit()   # release the lock
            return True
    if (not _vault_verified(v) or (v.coins or 0) < amount
            or not _coin_row_verified(row)):
        db.commit()
        return False
    v.coins = (v.coins or 0) - amount
    _seal_vault(v)
    row.coins = (row.coins or 0) + amount
    _seal_coin_row(row)
    if referral is not None:
        referral.rewarded = True
    db.commit()
    return True

def _apply_referral(db: Session, new_email: str, code: str):
    """A fresh signup used a referral code: record it and pay the REFERRER
    20 coins from the vault (or leave it recorded-unrewarded for the next
    settlement pass when the vault is short). Silently ignores bad codes —
    a wrong code should never block account creation."""
    code = sanitize_text(code or "").strip().upper()
    if not code:
        return
    referrer = db.query(User).filter(User.referral_code == code,
                                     User.status == "Active").first()
    if referrer is None or referrer.email == new_email:
        return
    if db.query(Referral).filter(Referral.referred_email == new_email).first():
        return  # each new account rewards at most one referrer
    ref = Referral(
        code=code,
        referrer_email=referrer.email,
        referred_email=new_email,
        created_at=datetime.now().isoformat(),
        rewarded=False,
    )
    db.add(ref)
    db.commit()
    _credit_wallet_from_vault(db, referrer.email, REFERRAL_REWARD, referral=ref)

def _settle_referrals(db: Session):
    """Pay any referrals that couldn't be rewarded earlier (vault empty)."""
    owed = (db.query(Referral).filter(Referral.rewarded == False)
            .order_by(Referral.id.asc()).all())
    for ref in owed:
        if _account_id(db, ref.referrer_email) is None:
            # Nobody to pay (a legacy row, or a referrer gone since). It stays
            # owed for review rather than failing every signup that settles.
            continue
        if not _credit_wallet_from_vault(db, ref.referrer_email,
                                         REFERRAL_REWARD, referral=ref):
            break

# ── Account deletion lifecycle (soft delete → restore / recycle) ─────────────

def _deletion_record(db: Session, email: str):
    """Latest non-restored deletion record for this email, if any. A record
    whose ledger has been retired (ledger_retired_at) no longer counts: past
    5 years the address is new again, even while its erasure is still owed."""
    return (db.query(DeletedAccount)
            .filter(DeletedAccount.email == email,
                    DeletedAccount.restored == False,
                    DeletedAccount.ledger_retired_at.is_(None))
            .order_by(DeletedAccount.id.desc())
            .first())

def _utcnow() -> datetime:
    """The deletion lifecycle's clock, aware and in UTC. One seam so the tests
    can stand a second either side of a deadline."""
    return datetime.now(dt_timezone.utc)

def _deadline_from_deleted_at(deleted_at: Optional[str],
                              days: Optional[int] = None) -> Optional[datetime]:
    """`days` after deletion (default: the restore window), for a row from
    before the deadline columns: `deleted_at` was
    written with a naive datetime.now(), i.e. server-local time (UTC in the
    container; compose sets no TZ), so it is read as local. None when it
    cannot be read -- a window nobody can date is not one anybody can prove
    open, and None is treated as already past rather than invented."""
    try:
        deleted = datetime.fromisoformat(deleted_at)
        if deleted.tzinfo is None:
            deleted = deleted.astimezone()      # naive = server-local
        return (deleted.astimezone(dt_timezone.utc)
                + timedelta(days=RESTORE_WINDOW_DAYS if days is None else days))
    except (TypeError, ValueError, OverflowError, OSError):
        # OSError/OverflowError: astimezone() on a date the platform's clock
        # cannot place (year 1, say). Runs at boot, so it must never raise.
        return None

def _utc_moment(value: Optional[str]) -> Optional[datetime]:
    """A stored deadline as an aware UTC datetime (naive reads as UTC), or
    None when it cannot be read."""
    try:
        when = datetime.fromisoformat(value)
    except (TypeError, ValueError):
        return None
    return (when.replace(tzinfo=dt_timezone.utc) if when.tzinfo is None
            else when.astimezone(dt_timezone.utc))

def _restore_deadline(rec: "DeletedAccount") -> Optional[datetime]:
    """The record's restore deadline as an aware UTC datetime, or None."""
    if rec.restore_until:
        return _utc_moment(rec.restore_until)
    return _deadline_from_deleted_at(rec.deleted_at)

# 5 x 365 days: never longer than the "up to 5 years" the policy promises,
# whatever leap years fall inside it, and the cut-off the sweep always used.
LEDGER_RETENTION_DAYS = DELETED_RETENTION_YEARS * 365

def _ledger_expired(rec: "DeletedAccount") -> bool:
    """True once the record's 5-year ledger duty is over. A deadline nobody
    can read counts as over, as the old age check did (1e9 days)."""
    deadline = (_utc_moment(rec.ledger_expires_at) if rec.ledger_expires_at
                else _deadline_from_deleted_at(rec.deleted_at,
                                               LEDGER_RETENTION_DAYS))
    return deadline is None or _utcnow() > deadline

def _deletion_hold(db: Session, rec: "DeletedAccount",
                   account_id: Optional[int]) -> Optional[str]:
    """Why `rec` may not be restored or erased for `account_id`, or None.

    The one identity rule of the deletion lifecycle, asked by restore and
    erase themselves (so by every caller: sign-in, the sweep, ledger expiry).
    A record is acted on only for the account it was filed for (user_id),
    never because of the address it names: an address can have a new holder
    by now, and a legacy record may name no account at all. Restoring the
    wrong record pays its coins into someone else's wallet; erasing by it
    erases someone else. Anything this names stays held for a person to
    review: nothing restored, erased or changed on the record."""
    if rec.held_reason:
        # The ownership backfill could not prove whose it is, or found its
        # binding older than its account's time on the address.
        return f"held for review: {rec.held_reason}"
    if rec.user_id is None:
        return "unbound record"
    if account_id is None or rec.user_id != account_id:
        return "the record belongs to another account"
    holder = _account_id(db, rec.email)
    if holder is not None and holder != rec.user_id:
        return "the address has another holder"
    if holder is None:
        # The erase goes by this address for the rows kept there; if the
        # account now lives somewhere else, those are not its rows.
        moved = db.query(User.id).filter(User.id == rec.user_id).first()
        if moved is not None:
            return "the account has moved to another address"
    # Which record's coins, which record's deadline? Another open record for
    # the same account or address (an erased one is history, not a rival)
    # means nobody can say, so neither is guessed.
    rival = (db.query(DeletedAccount.id)
             .filter(DeletedAccount.id != rec.id,
                     DeletedAccount.restored == False,
                     DeletedAccount.purged_at.is_(None),
                     DeletedAccount.ledger_retired_at.is_(None),
                     or_(DeletedAccount.user_id == rec.user_id,
                         func.lower(DeletedAccount.email)
                         == (rec.email or "").strip().lower()))
             .first())
    if rival is not None:
        return "more than one open deletion record"
    return None

def _deletion_record_for_account(db: Session, account_id: int):
    """Latest open deletion record filed for this account (users.id), never
    one found by address: what a signing-in account may restore or erase.
    Retired records are ledger history, as in _deletion_record."""
    return (db.query(DeletedAccount)
            .filter(DeletedAccount.user_id == account_id,
                    DeletedAccount.restored == False,
                    DeletedAccount.ledger_retired_at.is_(None))
            .order_by(DeletedAccount.id.desc())
            .first())

def _held_for_review() -> HTTPException:
    """What a sign-in is told when its deletion record is held (_deletion_hold).
    The account stays Deleted and untouched until a person has looked."""
    return HTTPException(
        status_code=403,
        detail="This account was deleted and needs a review by our team before "
               "you can use this address again. Contact support@goyonders.com "
               "and we'll sort it out.")

def _erasure_unfinished(db: Session, rec: "DeletedAccount") -> bool:
    """Does this record still owe cleanup? An unrestored one whose rows were
    never erased (held for review, or the erase keeps failing), or whose
    media deletion jobs are still open (account_media_state "pending").
    "unverified" -- erased before media jobs existed -- does not hold the
    ledger: there is no job to wait for, and reconcile_media.py is its check.
    Ledger expiry waits on exactly this, so expiring never drops cleanup."""
    if rec.restored:
        return False
    if not rec.purged_at:
        return True
    return account_media_state(db, rec) == "pending"

def _restorable(rec: Optional["DeletedAccount"]) -> bool:
    """True only while the 30-day window is open: not already restored, not
    erased, and now <= restore_until. Past the deadline the answer is no
    whatever the sweep has or has not got round to -- the Privacy Policy says
    the data is gone by then, so it may not come back by any route."""
    if rec is None or rec.restored or rec.purged_at:
        return False
    deadline = _restore_deadline(rec)
    return deadline is not None and _utcnow() <= deadline

def backfill_deletion_deadlines() -> int:
    """Give every record from before `restore_until` and `ledger_expires_at`
    those deadlines, computed from its deletion time. Idempotent (only NULLs
    are written, and two workers compute the same values), so it is safe on
    every boot; run under the schema lock with the other startup backfills.
    A deletion time that cannot be read leaves both NULL, which both checks
    read as past. Returns rows given at least one deadline."""
    db = SessionLocal()
    try:
        done = 0
        for rec in (db.query(DeletedAccount)
                    .filter(or_(DeletedAccount.restore_until.is_(None),
                                DeletedAccount.ledger_expires_at.is_(None)))
                    .all()):
            restore = _deadline_from_deleted_at(rec.deleted_at)
            ledger = _deadline_from_deleted_at(rec.deleted_at,
                                               LEDGER_RETENTION_DAYS)
            touched = False
            if rec.restore_until is None and restore is not None:
                rec.restore_until = restore.isoformat()
                touched = True
            if rec.ledger_expires_at is None and ledger is not None:
                rec.ledger_expires_at = ledger.isoformat()
                touched = True
            done += touched
        db.commit()
        return done
    finally:
        db.close()

def _settlement_hold(row: "UserCoin", v: "GlobalVault") -> Optional[str]:
    """Why the coins between this wallet and the vault may not move, or None.
    Asked under the vault lock with the wallet re-read: a seal that fails
    means nobody can vouch for the figures, so moving them would launder an
    edit (a tampered wallet into the vault, or back out under a fresh seal),
    and _deposit_into would silently refuse a tampered vault after the wallet
    had already been emptied."""
    if not _coin_row_verified(row):
        return "wallet seal did not verify"
    if not _vault_verified(v):
        return "vault seal did not verify"
    return None

def _hold_settlement(rec: "DeletedAccount", row: "UserCoin", reason: str):
    """Mark the record's coins as held for reconciliation, keeping the first
    reason and the wallet's figures as just read (under the vault lock). The
    caller moves no coin and writes nothing to the wallet."""
    rec.settlement_held_reason = rec.settlement_held_reason or reason
    rec.held_coins = row.coins or 0
    rec.held_paid_levels = row.paid_levels or 0

def _audit_settlement_held(email: str, reason: str, via: str):
    _audit("system", "account_settlement_held", target=email,
           detail=f"{reason} ({via}); no coins moved, held for reconciliation",
           severity="critical")

def _soft_delete_account(db: Session, user: "User"):
    """Mark the account deleted (data retained 5 years), return its wallet
    to the global vault, and open the 30-day restore window.

    The coins move only when the wallet's and the vault's seals both verify
    under the lock (_settlement_hold). Otherwise the deletion goes ahead all
    the same -- access revoked, the record filed, erasure on schedule -- but
    the settlement is held: the wallet is left exactly as it is, the vault is
    not touched, and the record restores nothing (_hold_settlement)."""
    row = _get_coin_row(db, user.email)
    v = _lock_vault(db)
    db.refresh(row)   # see _lock_vault
    db.refresh(user)
    if user.status == "Deleted":
        # A double-tapped delete: the other request got here first. Going on
        # would file a newer ledger record for the now-empty wallet, and a
        # restore -- which reads the newest record -- would return nothing.
        db.commit()   # release the lock
        return
    held = _settlement_hold(row, v)
    # Held: nothing unverified becomes restorable (the figures read go to
    # held_coins/held_paid_levels instead).
    wallet, paid = (0, 0) if held else (row.coins or 0, row.paid_levels or 0)
    if not held:
        row.coins = 0
        row.awaiting_coins = False
        _seal_coin_row(row)
    rec = DeletedAccount(
        email=user.email,
        user_id=user.id,          # the work belongs to the account, not the address
        user_name=user.user_name,
        deleted_at=datetime.now().isoformat(),
        restore_until=(_utcnow()
                       + timedelta(days=RESTORE_WINDOW_DAYS)).isoformat(),
        ledger_expires_at=(_utcnow()
                           + timedelta(days=LEDGER_RETENTION_DAYS)).isoformat(),
        coins_at_deletion=wallet,
        paid_levels_at_deletion=paid,
        restored=False,
    )
    if held:
        _hold_settlement(rec, row, held)
    db.add(rec)
    user.status = "Deleted"
    # The phone only cleared its own copy of the token; the token itself stayed
    # valid for the rest of its 30 days, so a "deleted" account could still
    # read and write its own data. Deleting has to revoke it.
    _bump_token_version(db, user)
    # Wallet out and vault in, in ONE commit: these were two, and a crash
    # between them left the coins in neither.
    if not held:
        _deposit_into(v, wallet)
    email = user.email
    db.commit()
    if held:
        _audit_settlement_held(email, held, "deletion")

def _days_since(iso: str) -> float:
    try:
        return (datetime.now() - datetime.fromisoformat(iso)).total_seconds() / 86400.0
    except (ValueError, TypeError):
        return 1e9

def _lock_deletion_record(db: Session, rec_id: int,
                          account_id: Optional[int] = None
                          ) -> Optional["DeletedAccount"]:
    """Take the row lock that sign-in's restore and the sweep's erase share,
    and re-read the record under it. Every decision about a deleted account's
    fate is made holding this, so exactly one of the two wins and the other
    sees what it did: they used to decide on rows each had read unlocked, and
    a sign-in could mark restored a record the sweep was erasing.

    Lock order is record, then vault, then wallet. Nothing holding the vault
    ever waits for a record, so the order cannot cycle. A no-op on SQLite.

    The vault is made to exist first: on an empty vault table _lock_vault
    creates it and COMMITS, which would drop this lock halfway through a
    restore or an erase. _get_vault only commits when it creates, so here,
    before the lock, that costs nothing.

    With `account_id` the record is locked only if it was filed for that
    account (None otherwise): restore and erase lock this way. Without it,
    by id alone -- ledger expiry's own bookkeeping, which asks _deletion_hold
    before it erases anything."""
    _get_vault(db)
    q = db.query(DeletedAccount).filter(DeletedAccount.id == rec_id)
    if account_id is not None:
        q = q.filter(DeletedAccount.user_id == account_id)
    return q.with_for_update().populate_existing().first()

def _erase_deleted_account(db: Session, rec: "DeletedAccount",
                           account_id: Optional[int],
                           via: str) -> Optional[dict]:
    """Erase the personal data behind a deletion record whose window has
    closed. The caller holds _lock_deletion_record. Shared by the sweep and a
    late sign-in, so "erased" means one thing whichever got there first.

    Only for `account_id`, the account the caller acts for, and only if the
    record is that account's (_deletion_hold). Otherwise nothing is written,
    the lock is released, the hold is audited, and the answer is None.

    purged_at is set BEFORE purge_personal_data, whose commit then carries it:
    the user row's deletion and the record's "erased" mark land in one
    transaction (they were two, and between them the record said "not erased"
    of an account that was already gone). A failure rolls both back.

    What is left is what section 9 of the Privacy Policy lists and nothing
    else: the email and the coin figures, kept 5 years so a fresh sign-up
    mints nothing (_deletion_record). The username the record also carried is
    cleared here -- it is neither."""
    held = _deletion_hold(db, rec, account_id)
    if held is None:
        # However the record came to name this account, erasing one that is
        # not deleted is never what it means.
        status = (db.query(User.status).filter(User.id == rec.user_id)
                  .scalar())
        if status is not None and status != "Deleted":
            held = "the account is not deleted"
    if held:
        db.commit()   # release the lock; nothing was written
        _audit("system", "account_purge_held", target=rec.email,
               detail=f"{held} ({via})", severity="warning")
        return None
    rec.purged_at = datetime.now().isoformat()
    rec.user_name = None
    # Deletion emptied the wallet into the vault, but a referral can still
    # settle into a deleted referrer's wallet afterwards, and the purge
    # deletes the row: without this those coins left vault + wallets and
    # total_minted stopped adding up. Same commit as the purge; a tampered
    # wallet is left as the evidence it is. The vault stays locked until the
    # purge commits, R2 deletes included, so coin writes elsewhere wait those
    # seconds: locking only when the wallet looks non-empty would let a credit
    # land between the look and the purge's delete and vanish with the row.
    # The wallet of the account the record was filed for (user_id), never
    # whichever wallet the address now names: _deletion_hold has just said
    # the record is bound, and to this account.
    # Decided afresh under the lock, whatever was held at deletion: coins
    # whose seals verify now are settled (a vault mended since, a wallet a
    # person has put right); a wallet whose seal fails -- whatever its
    # balance, since paid_levels is sealed too -- or coins the vault cannot
    # take never enter it, and the record keeps the wallet's last figures
    # instead, because the purge is about to delete the row they came from.
    wallet = (db.query(UserCoin).filter(UserCoin.user_id == rec.user_id)
              .first())
    newly_held = released = None
    if wallet is not None:
        v = _lock_vault(db)
        db.refresh(wallet)   # see _lock_vault
        unsettled = _settlement_hold(wallet, v)
        if (unsettled and not (wallet.coins or 0)
                and _coin_row_verified(wallet)):
            unsettled = None       # an empty, genuine wallet: nothing to move
        if unsettled:
            if not rec.settlement_held_reason:
                newly_held = unsettled
            _hold_settlement(rec, wallet, unsettled)
        elif (wallet.coins or 0) > 0:
            if rec.settlement_held_reason:
                released = wallet.coins or 0
            _deposit_into(v, wallet.coins or 0)
        db.flush()           # before the purge bulk-deletes the wallet row
    counts = purge_personal_data(db, rec.email, rec.user_id)
    db.commit()     # purge_personal_data commits too; this covers its {} path
    if newly_held:
        _audit_settlement_held(rec.email, newly_held, via)
    if released:
        # The reason stays on the record as history; this says what became
        # of the coins it held.
        _audit("system", "account_settlement_released", target=rec.email,
               detail=f"{released} coins verified and returned to the vault "
                      f"at erasure ({via})", severity="warning")
    _audit("system", "account_data_purged", target=rec.email,
           detail=f"{sum(counts.values())} rows across {len(counts)} tables"
                  + ("" if via == "sweep" else f" ({via})"),
           severity="info")
    return counts

def _restore_account(db: Session, user: "User", rec: "DeletedAccount") -> bool:
    """Bring a deleted account back (within the 30-day window): the wallet
    comes back out of the vault (it went in at deletion, so it's covered).
    False, with nothing written, when the record can no longer be restored --
    already restored, erased, or past restore_until -- whoever calls; and
    when it is not `user`'s own (_deletion_hold), which is audited."""
    row = _get_coin_row(db, user.email)   # may commit: before any lock
    rec = _lock_deletion_record(db, rec.id, user.id)
    v = _lock_vault(db)
    db.refresh(row)   # see _lock_vault
    held = (_deletion_hold(db, rec, user.id) if rec is not None
            else "the record belongs to another account")
    if held or not _restorable(rec):
        # Two sign-ins both found the record open; the other one got here
        # first and the wallet is already back. Paying it out again used to
        # take the coins from the vault twice. Or the window closed: then the
        # data is not ours to hand back, whatever the sweep has done so far.
        db.commit()   # release the lock
        if held:
            _audit("system", "account_restore_held", target=user.email,
                   detail=held, severity="warning")
        return False
    user.status = "Active"
    rec.restored = True
    # The account comes back whatever the seals say; its coins only when they
    # verify. A held settlement, or a seal that fails now (a wallet edited
    # since the deletion), pays nothing and writes nothing to the wallet: a
    # fresh seal over it would make the edit genuine. coins_at_deletion stays
    # as the verified figure the vault still owes, for whoever reconciles.
    unsettled = rec.settlement_held_reason or _settlement_hold(row, v)
    if unsettled:
        newly_held = not rec.settlement_held_reason
        _hold_settlement(rec, row, unsettled)
        email = user.email
        db.commit()
        if newly_held:
            _audit_settlement_held(email, unsettled, "restore")
        return True
    back = min(rec.coins_at_deletion or 0, v.coins or 0)
    if back > 0:
        v.coins = (v.coins or 0) - back
        _seal_vault(v)
    # Added, not set: a referral can settle into a deleted referrer's wallet
    # (see _erase_deleted_account), and overwriting it lost those coins.
    row.coins = (row.coins or 0) + back
    row.paid_levels = rec.paid_levels_at_deletion or 0
    row.awaiting_coins = False
    _seal_coin_row(row)
    db.commit()
    return True

def _erase_pending() -> HTTPException:
    """What a late sign-in tells the traveller when the erase itself failed.
    The account stays Deleted and unreachable; the next attempt, or the
    sweep, erases it."""
    return HTTPException(
        status_code=503,
        detail="This account was deleted and can no longer be restored. Its "
               "data is still being erased -- try again in a few minutes to "
               "start a new account.")

def _reactivate_on_signin(db: Session, user: "User") -> str:
    """A soft-deleted account signs back in. Returns "active" (it was not
    deleted, or another sign-in restored it first), "restored", or "erased".

    Inside the 30-day window it is a restore: the wallet comes back out of
    the vault. Past `restore_until` the old account is gone -- the Privacy
    Policy says so, and Apple's reviewers were told so -- and this erases it
    on the spot rather than leave it for the daily sweep. "erased" means the
    caller must treat the address as new: no session, no profile, the sign-up
    flow. That flow mints nothing for it (the ledger row, which the erase
    keeps, recognises the email), so the coin rules carry over and nothing
    else does.

    This used to "recycle" a late account instead: set the OLD row Active and
    mark its record restored, which the sweep then skipped for good -- so the
    old profile, chats, trips and sign-in history came back and stayed.

    Decided under the record's row lock, the one the sweep takes, so a
    sign-in racing an erase waits for it and then sees the result. Raises the
    503 above if the erase fails; nothing is reopened then either.

    The record is the one filed for this account (users.id), never the newest
    one for the address: an unbound legacy record, one filed for another
    account, or two open at once are held for review (_deletion_hold) -- the
    403 of _held_for_review, with nothing restored or erased."""
    if user.status != "Deleted":
        return "active"
    email, account_id = user.email, user.id
    _get_coin_row(db, email)      # may commit, so before the lock (see _lock_vault)
    found = _deletion_record_for_account(db, account_id)
    rec = (_lock_deletion_record(db, found.id, account_id)
           if found is not None else None)
    # Re-read under the lock: the sweep may have erased the row while we
    # waited, or a second sign-in restored it.
    user = (db.query(User).filter(User.id == account_id)
            .populate_existing().first())
    if user is None:
        db.commit()   # release the lock
        return "erased"
    if user.status != "Deleted":
        db.commit()
        return "active"
    if rec is None or rec.restored:
        # No open record filed for this account. One for the address alone
        # (unbound, or another account's) is not this account's to restore
        # or erase: held for review.
        stray = (db.query(DeletedAccount)
                 .filter(func.lower(DeletedAccount.email)
                         == (email or "").strip().lower(),
                         DeletedAccount.restored == False,
                         DeletedAccount.purged_at.is_(None),
                         DeletedAccount.ledger_retired_at.is_(None))
                 .order_by(DeletedAccount.id.desc()).first())
        held = _deletion_hold(db, stray, account_id) if stray else None
        db.commit()
        if held:
            _audit("system", "account_restore_held", target=email,
                   detail=f"{held} (sign-in, record {stray.id})",
                   severity="warning")
            raise _held_for_review()
        # Deleted, with no open record to say when it may come back: nothing
        # an ordinary deletion leaves. Refuse rather than erase on a guess or
        # reopen on one, and say so where the owner will see it.
        _audit("system", "deleted_account_without_record", target=email,
               detail="sign-in refused", severity="critical")
        raise HTTPException(status_code=403,
                            detail="This account was deleted")
    held = _deletion_hold(db, rec, account_id)
    if held:
        db.commit()   # release the lock; nothing was written
        _audit("system", "account_restore_held", target=email,
               detail=f"{held} (sign-in, record {rec.id})", severity="warning")
        raise _held_for_review()
    if _restorable(rec):
        if _restore_account(db, user, rec):
            return "restored"
        # The window closed between the two checks, and the declined restore
        # committed -- which released the lock. Decide again from the top.
        return _reactivate_on_signin(db, user)
    # Past the deadline (or erased already while the user row survived, from
    # before the erase and its mark shared a commit: erasing is idempotent).
    try:
        counts = _erase_deleted_account(db, rec, account_id, via="late sign-in")
    except Exception as exc:  # noqa: BLE001 -- the sweep retries tomorrow
        db.rollback()
        log.error("[deletion] late sign-in erase failed: %s", type(exc).__name__)
        _audit("system", "account_purge_failed", target=email,
               detail=f"late sign-in: {type(exc).__name__}", severity="critical")
        raise _erase_pending()
    if counts is None:
        raise _held_for_review()   # held under the lock: nothing erased
    return "erased"

# Reports keep their moderation value once the reporter is gone — what they say
# about a THIRD party is the point — so the reporter's address is replaced
# rather than the record destroyed.
ANONYMOUS_ACTOR = "deleted-user@goyo.invalid"

def purge_personal_data(db: Session, email: str,
                        user_id: Optional[int] = None) -> dict:
    """Erase everything personal about `email`, permanently.

    Runs once the 30-day restore window has closed. Deleting the account used
    to mean only `status="Deleted"`, with a 5-year sweep that removed just the
    user, their saved places and their wallet — so sign-in IP history, Connect
    profiles, chat messages, uploaded photos, visits, ratings and itineraries
    all survived indefinitely, contrary to what the Privacy Policy and the
    /delete-account page promise.

    Three deliberate exceptions, all of them disclosed:
      • `deleted_accounts` keeps the email + coin figures for 5 years. That row
        is what stops someone farming signup coins by deleting and re-creating
        an account (`_deletion_record` gates every mint), and it is the only
        reason the address is retained at all.
      • Places contributed to the public map stay, de-attributed — they are
        community content other travellers now rely on.
      • Reports this user filed about OTHER people, and feedback they sent
        about the app, keep their substance with the sender anonymised.

    Returns a per-table count so the sweep can be audited.
    """
    email = (email or "").strip().lower()
    if not email:
        return {}
    counts: dict[str, int] = {}

    def _n(table: str, deleted: int):
        if deleted:
            counts[table] = deleted

    # ── Uploaded files: rows carry the only pointer to the object in R2, so
    # their URLs are collected now and queued as one MediaDeletionJob in the
    # same commit that deletes the rows (just before it, below). Deleting the
    # bytes here instead, ignoring errors, was how a failed R2 call left a
    # photo public with nothing left that knew its key.
    doomed_media = []
    # The account the work was filed for (deleted_accounts.user_id). The
    # address is only where its MOVED rows are kept, and only while nobody
    # else holds it: _deletion_hold checks that before the erase calls this.
    # Never an account found by address: with no user_id only the address's
    # own rows go, and an address somebody holds is refused -- erasing them
    # has to be asked for by their account id.
    holder = _account_id(db, email)
    if user_id is None and holder is not None:
        raise RuntimeError("address has a holder: erase by account id")
    if user_id is not None and holder is not None and holder != user_id:
        raise RuntimeError("address has another holder")
    user = (db.query(User).filter(User.id == user_id).first()
            if user_id is not None else None)
    if user is not None:
        doomed_media.append(user.profile_image_url)

    # OWNED tables go by the account, never the address. Rows nobody owns
    # under this address (quarantined for review) are not this account's to
    # erase -- nor anyone else's to keep -- so they wait for the owner.
    owner = user_id

    def _owned_rows(model):
        if owner is None:
            return db.query(model).filter(literal(False))
        return db.query(model).filter(model.user_id == owner)

    profile = (db.query(ConnectProfile)
               .filter(ConnectProfile.user_email == email).first())
    if profile is not None:
        doomed_media += [profile.main_image_url, profile.profile_image_url,
                         profile.traveler_image_url]

    photos = _owned_rows(VisitPhoto).all()
    doomed_media += [p.image_url for p in photos]

    # ── Ratings: capture the affected places before deleting so their public
    # averages can be recomputed without this user's contribution.
    rated_place_ids = [r.place_id for r in _owned_rows(PlaceRating).all()]

    # ── Connect: a 1:1 conversation with a deleted account has no future, and
    # keeping it would retain both sides' messages. Matches go with it.
    match_ids = [m.id for m in db.query(ConnectMatch)
                 .filter((ConnectMatch.user_a == email) |
                         (ConnectMatch.user_b == email)).all()]
    # Voice objects live in the bucket, not the table. Deleting the rows alone
    # would leave recordings of a deleted person's voice sitting in R2 with
    # nothing left pointing at them — unreachable, unaccounted for, and still
    # there. Collect the keys before the rows that name them are gone.
    doomed_audio = [m.audio_url for m in db.query(ConnectMessage)
                    .filter(or_(ConnectMessage.match_id.in_(match_ids or [-1]),
                                ConnectMessage.sender_email == email))
                    .all() if m.audio_url]
    doomed_media += doomed_audio
    if doomed_audio:
        _n("connect_voice_objects", len(doomed_audio))
    if match_ids:
        doomed_ids = [m.id for m in db.query(ConnectMessage.id)
                      .filter(ConnectMessage.match_id.in_(match_ids)).all()]
        if doomed_ids:
            _n("connect_message_likes", db.query(MessageLike)
               .filter(MessageLike.message_id.in_(doomed_ids))
               .delete(synchronize_session=False))
        _n("connect_chat_keys", db.query(ChatKey)
           .filter(ChatKey.match_id.in_(match_ids))
           .delete(synchronize_session=False))
        _n("connect_messages", db.query(ConnectMessage)
           .filter(ConnectMessage.match_id.in_(match_ids))
           .delete(synchronize_session=False))
    _n("connect_messages_orphaned", db.query(ConnectMessage)
       .filter(ConnectMessage.sender_email == email)
       .delete(synchronize_session=False))
    _n("connect_chat_keys_owned", db.query(ChatKey)
       .filter(ChatKey.user_email == email)
       .delete(synchronize_session=False))
    _n("connect_master_key", db.query(UserMasterKey)
       .filter(UserMasterKey.user_email == email)
       .delete(synchronize_session=False))
    _n("connect_matches", db.query(ConnectMatch)
       .filter((ConnectMatch.user_a == email) | (ConnectMatch.user_b == email))
       .delete(synchronize_session=False))
    _n("connect_swipes", db.query(SwipeAction)
       .filter((SwipeAction.swiper_email == email) |
               (SwipeAction.target_email == email))
       .delete(synchronize_session=False))
    _n("connect_intros", db.query(IntroMessage)
       .filter((IntroMessage.sender_email == email) |
               (IntroMessage.target_email == email))
       .delete(synchronize_session=False))
    _n("connect_blocks", db.query(ConnectBlock)
       .filter((ConnectBlock.blocker_email == email) |
               (ConnectBlock.blocked_email == email))
       .delete(synchronize_session=False))
    _n("connect_image_hashes", db.query(ConnectImageHash)
       .filter(ConnectImageHash.user_email == email)
       .delete(synchronize_session=False))
    _n("connect_notifications", db.query(ConnectNotification)
       .filter(ConnectNotification.user_email == email)
       .delete(synchronize_session=False))
    _n("connect_profiles", db.query(ConnectProfile)
       .filter(ConnectProfile.user_email == email)
       .delete(synchronize_session=False))

    # Reports ABOUT this user lose their subject; reports BY this user keep
    # their substance with the reporter anonymised.
    _n("connect_reports", db.query(ConnectReport)
       .filter(ConnectReport.reported_email == email)
       .delete(synchronize_session=False))
    _n("connect_reports_anonymised", db.query(ConnectReport)
       .filter(ConnectReport.reporter_email == email)
       .update({ConnectReport.reporter_email: ANONYMOUS_ACTOR},
               synchronize_session=False))
    _n("mesh_reports_anonymised", db.query(MeshReport)
       .filter(MeshReport.reporter_email == email)
       .update({MeshReport.reporter_email: ANONYMOUS_ACTOR},
               synchronize_session=False))

    # Secure Nearby & safety, by the same two rules. Their Nearby keys,
    # preferences, blocks either way, mutes and consents go. Safety reports
    # ABOUT them go with their evidence -- found by account AND by every key
    # they ever held, since a report on a key nobody had resolved yet names no
    # account. Reports BY them keep their substance, anonymised, with a fresh
    # client id: (reporter, client id) is unique and the id is the phone's
    # choice, so two anonymised reporters could otherwise collide and fail
    # every purge after them. Their actions, appeals and signals go too: a
    # deleted account has nothing left to restrict, and the reasons name them.
    # Connect tables keep addresses as typed, so every match ignores case.
    their_keys = [k for (k,) in db.query(NearbyDeviceKey.ed_pub)
                  .filter(func.lower(NearbyDeviceKey.user_email) == email)]
    _n("nearby_device_keys", db.query(NearbyDeviceKey)
       .filter(func.lower(NearbyDeviceKey.user_email) == email)
       .delete(synchronize_session=False))
    _n("nearby_key_challenges", db.query(NearbyKeyChallenge)
       .filter(func.lower(NearbyKeyChallenge.user_email) == email)
       .delete(synchronize_session=False))
    _n("nearby_preferences", db.query(NearbyPreference)
       .filter(func.lower(NearbyPreference.user_email) == email)
       .delete(synchronize_session=False))
    _n("nearby_blocks", db.query(NearbyBlock)
       .filter(func.lower(NearbyBlock.blocker_email) == email)
       .delete(synchronize_session=False))
    # Other people's blocks on their keys stay: an account deleted from the
    # web can leave its keys on a phone, and those blocks are what keep it
    # refused. Only the address in them goes.
    _n("nearby_blocks_unnamed", db.query(NearbyBlock)
       .filter(func.lower(NearbyBlock.blocked_email) == email)
       .update({NearbyBlock.blocked_email: None}, synchronize_session=False))
    _n("connect_mutes", db.query(ConnectMute)
       .filter(func.lower(ConnectMute.user_email) == email)
       .delete(synchronize_session=False))
    _n("nearby_link_consents", db.query(NearbyLinkConsent)
       .filter((func.lower(NearbyLinkConsent.uploaded_by) == email) |
               NearbyLinkConsent.key_lo.in_(their_keys or [""]) |
               NearbyLinkConsent.key_hi.in_(their_keys or [""]))
       .delete(synchronize_session=False))
    about_them = (func.lower(SafetyReport.reported_email) == email) |         SafetyReport.reported_key.in_(their_keys or [""])
    about_ids = [i for (i,) in db.query(SafetyReport.id).filter(about_them)]
    if about_ids:
        _n("safety_evidence", db.query(SafetyEvidence)
           .filter(SafetyEvidence.report_id.in_(about_ids))
           .delete(synchronize_session=False))
    _n("safety_reports", db.query(SafetyReport).filter(about_them)
       .delete(synchronize_session=False))
    _n("safety_reports_anonymised", db.query(SafetyReport)
       .filter(func.lower(SafetyReport.reporter_email) == email)
       .update({SafetyReport.reporter_email: ANONYMOUS_ACTOR,
                SafetyReport.client_report_id:
                    literal("anon-") + cast(SafetyReport.id, String)},
               synchronize_session=False))
    _n("risk_signals", db.query(RiskSignal)
       .filter((func.lower(RiskSignal.subject_email) == email) |
               RiskSignal.subject_key.in_(their_keys or [""]))
       .delete(synchronize_session=False))
    their_actions = [i for (i,) in db.query(ModerationAction.id)
                     .filter(func.lower(ModerationAction.subject_email) == email)]
    _n("moderation_appeals", db.query(ModerationAppeal)
       .filter((func.lower(ModerationAppeal.user_email) == email) |
               (ModerationAppeal.action_id.in_(their_actions or [0])))
       .delete(synchronize_session=False))
    _n("moderation_actions", db.query(ModerationAction)
       .filter(func.lower(ModerationAction.subject_email) == email)
       .delete(synchronize_session=False))
    # App feedback is product input, like a report filed: it keeps its
    # substance and loses its sender -- including any address or number the
    # sender typed into it ("email me when it's fixed").
    feedback = _owned_rows(AppFeedback).all()
    for f in feedback:
        f.text = redact_contact_details(f.text)
        f.user_email = None
        f.user_id = None            # nobody's now, by design rather than by gap
        f.owner_state = account_ownership.UNOWNED
    _n("app_feedback_anonymised", len(feedback))

    # ── Activity, content and security logs owned by this user.
    # A support chat is a private conversation -- and it was the one personal
    # table this sweep had missed.
    _n("support_messages", db.query(SupportMessage)
       .filter(SupportMessage.user_email == email)
       .delete(synchronize_session=False))
    # The admin side of that same conversation, keyed on the TRAVELLER's
    # address as well. Deleted, not anonymised like the reports and feedback
    # above: there is no substance to preserve -- a status, an assignee and
    # two timestamps describing the messages the line above just removed --
    # and `user_email` is the primary key, so anonymising would collide on
    # the second purged traveller and raise in the middle of a sweep that
    # has already deleted half of someone's data.
    _n("support_threads", db.query(SupportThread)
       .filter(SupportThread.user_email == email)
       .delete(synchronize_session=False))
    # Reports this traveller made go with them. Reports other people made
    # about their photos stay (they name nobody), let go of the photo.
    if owner is not None:
        _n("photo_reports", db.query(PhotoReport)
           .filter(PhotoReport.reporter_id == owner)
           .delete(synchronize_session=False))
        _close_photo_reports(db, PhotoReport.photo_id.in_(
            select(VisitPhoto.id).where(VisitPhoto.user_id == owner)), "removed")
    _n("visit_photos", _owned_rows(VisitPhoto)
       .delete(synchronize_session=False))
    _n("place_visits", _owned_rows(PlaceVisit)
       .delete(synchronize_session=False))
    _n("place_ratings", _owned_rows(PlaceRating)
       .delete(synchronize_session=False))
    _n("saved_places", _owned_rows(SavedPlace)
       .delete(synchronize_session=False))
    _n("saved_itineraries", _owned_rows(SavedItinerary)
       .delete(synchronize_session=False))
    _n("login_events", _owned_rows(LoginEvent)
       .delete(synchronize_session=False))
    # Deleting the account revoked its sessions, and that already took its
    # phones (_bump_token_version). This is the purge not leaning on it.
    _n("push_devices", db.query(PushDevice)
       .filter(PushDevice.user_email == email)
       .delete(synchronize_session=False))
    # The learning layer. Both are personal data -- what someone saved and
    # what we concluded from it -- so both go with the account, and the
    # profile especially: it is the one row that would otherwise outlive
    # everything it was derived from.
    _n("behaviour_events", _owned_rows(BehaviourEvent)
       .delete(synchronize_session=False))
    _n("user_preference_profiles", _owned_rows(UserPreferenceProfile)
       .delete(synchronize_session=False))
    # Children first: the item rows are found through their parent, so
    # deleting the parent first would strand them with nothing pointing at
    # them and nothing left to find them by.
    _generated_ids = [row.id for row in _owned_rows(GeneratedItinerary).all()]
    if _generated_ids:
        _n("itinerary_items", db.query(ItineraryItem)
           .filter(ItineraryItem.generated_itinerary_id.in_(_generated_ids))
           .delete(synchronize_session=False))
    _n("generated_itineraries", _owned_rows(GeneratedItinerary)
       .delete(synchronize_session=False))
    _n("login_codes", db.query(LoginCode)
       .filter(LoginCode.email == email)
       .delete(synchronize_session=False))
    _n("deletion_requests", db.query(DeletionRequest)
       .filter(DeletionRequest.email == email)
       .delete(synchronize_session=False))
    _n("referrals", db.query(Referral)
       .filter((Referral.referrer_email == email) |
               (Referral.referred_email == email))
       .delete(synchronize_session=False))
    _n("user_coins", _owned_rows(UserCoin)
       .delete(synchronize_session=False))

    # Public map contributions survive, de-attributed.
    _n("places_deattributed", db.query(Place)
       .filter(Place.created_by == email)
       .update({Place.created_by: None}, synchronize_session=False))

    if user is not None:
        db.delete(user)
        counts["users"] = 1
    # The media job lands in the same commit as the deleted rows, tied to this
    # account's ledger row so account_media_state() can tell when it is done.
    ledger = (db.query(DeletedAccount)
              .filter(func.lower(DeletedAccount.email) == email,
                      DeletedAccount.restored.isnot(True))
              .order_by(DeletedAccount.id.desc()).first())
    if enqueue_media_deletion(db, doomed_media, reason="account_purge",
                              deleted_account_id=ledger.id if ledger else None,
                              always=ledger is not None):
        counts["media_deletion_jobs"] = 1
    db.commit()

    # Recompute the averages this user's ratings were part of.
    # In id order: each recalculation holds its place row until the commit
    # below, and two purges taking the same rows in different orders could
    # deadlock.
    for pid in sorted(set(rated_place_ids)):
        place = db.query(Place).filter(Place.id == pid).first()
        if place is not None:
            recalc_place_rating(db, place)
    if rated_place_ids:
        db.commit()
        _invalidate_places_cache()

    return counts

def _expire_ledger(db: Session, rec_id: int) -> str:
    """One step of a record's 5-year expiry, under its row lock. Returns
    "gone" (someone else finished it), "erased" (its owed erasure just ran;
    call again), "deleted" (only this record removed -- the account behind a
    restored record, and any later account on the address, are untouched), or
    "retired" (cleanup is still owed: see below).

    A record whose cleanup is unfinished (_erasure_unfinished) is never simply
    deleted at expiry: that would drop the cleanup with it. Its erase is tried
    first unless it is held for review (_deletion_hold). If cleanup is still
    owed after that -- the erase failed, it is held, or media jobs are open -- the
    ledger is retired instead: coin figures zeroed, and _deletion_record stops
    recognising the address, so the 5-year promise holds, while the row stays
    as the cleanup still owed, revisited by every sweep until it can go."""
    rec = _lock_deletion_record(db, rec_id)
    if rec is None:
        db.commit()
        return "gone"
    if not rec.restored and not rec.purged_at:
        held = _deletion_hold(db, rec, rec.user_id)
        if held:
            _audit("system", "account_purge_held", target=rec.email,
                   detail=f"{held} (ledger expired)", severity="warning")
        else:
            try:
                if _erase_deleted_account(db, rec, rec.user_id,
                                          via="ledger expiry") is not None:
                    return "erased"
            except Exception as exc:  # noqa: BLE001 -- the next sweep retries
                db.rollback()
                log.error("[deletion] erase at ledger expiry failed: %s",
                          type(exc).__name__)
                _audit("system", "account_purge_failed",
                       target=f"record {rec_id}",
                       detail=f"ledger expiry: {type(exc).__name__}",
                       severity="critical")
            rec = _lock_deletion_record(db, rec_id)
            if rec is None:
                db.commit()
                return "gone"
    if _erasure_unfinished(db, rec):
        if not rec.ledger_retired_at:
            rec.ledger_retired_at = _utcnow().isoformat()
        rec.coins_at_deletion = 0
        rec.granted_at_deletion = 0
        rec.paid_levels_at_deletion = 0
        # A held settlement's figures are coin figures too; its reason stays.
        if rec.held_coins is not None:
            rec.held_coins = 0
        if rec.held_paid_levels is not None:
            rec.held_paid_levels = 0
        rec.user_name = None
        db.commit()
        return "retired"
    db.delete(rec)
    db.commit()
    return "deleted"

def run_deletion_maintenance(db: Session) -> dict:
    """Advance every deleted account to the right stage of its lifecycle.

    Day 0 → soft delete (restorable). Day 30 → personal data erased for good,
    leaving only the coin-integrity ledger. Year 5 → that ledger goes too and
    the address becomes new to us again -- every record's, restored or not,
    each by its own ledger_expires_at (see _expire_ledger).
    """
    purged, expired, retired = 0, 0, 0
    for rec in db.query(DeletedAccount).all():
        # One account at a time, each in its own transaction: an account
        # whose purge fails must not stop every account queued after it (and
        # the expiry steps below) from running, every day, for good.
        try:
            # The 5-year ledger first, for EVERY record. This sat behind
            # "restored: leave it alone", so a record whose account came back
            # within 30 days kept its email and coin figures forever.
            if _ledger_expired(rec):
                outcome = _expire_ledger(db, rec.id)
                if outcome == "erased":
                    purged += 1
                    outcome = _expire_ledger(db, rec.id)
                expired += outcome == "deleted"
                retired += outcome == "retired"
                continue
            # A restored account is live again: nothing else to do.
            if rec.restored:
                continue
            if not rec.purged_at and not _restorable(rec):
                # Erasing goes by the account the record was filed for, never
                # by the address alone: an address can have a new holder by
                # now, and its history must never authorise erasing them.
                # Unbound (legacy) or re-held: held for review, every day.
                held = _deletion_hold(db, rec, rec.user_id)
                if held:
                    _audit("system", "account_purge_held", target=rec.email,
                           detail=held, severity="warning")
                    continue
                # Due by the unlocked read; decide again holding the record,
                # as sign-in does. A sign-in that restored it meanwhile, or
                # erased it itself, wins, and this leaves it alone. The erase
                # asks _deletion_hold again, under the lock.
                rec = _lock_deletion_record(db, rec.id, rec.user_id)
                if (rec is None or rec.restored or rec.purged_at
                        or _restorable(rec)):
                    db.commit()   # release the lock
                    continue
                if _erase_deleted_account(db, rec, rec.user_id,
                                          via="sweep") is not None:
                    purged += 1
        except Exception as exc:  # noqa: BLE001 -- retried tomorrow
            db.rollback()
            log.error("[deletion] purge failed for one account: %s",
                      type(exc).__name__)
            _audit("system", "account_purge_failed", target=rec.email,
                   detail=type(exc).__name__, severity="critical")
    return {"purged": purged, "ledger_expired": expired,
            "ledger_retired": retired,
            "suspensions_lifted": lift_ended_suspensions(db),
            "voice_notes_expired": expire_voice_notes(db),
            "voice_orphans_swept": sweep_orphaned_voice_objects(db),
            "notifications_expired": expire_notifications(db)}


def expire_voice_notes(db: Session) -> int:
    """Delete voice clips older than VOICE_RETENTION_DAYS, object and all.

    Photos are kept because a profile picture is meant to persist. A voice
    note is the opposite: it is a passing remark, it is the only thing in the
    app that grows without bound per conversation, and nobody scrolls back
    three months to replay one. Without this the bucket only ever fills up.
    """
    cutoff = ((datetime.now() - timedelta(days=VOICE_RETENTION_DAYS))
              .strftime("%Y-%m-%d %H:%M:%S"))
    stale = (db.query(ConnectMessage)
             .filter(ConnectMessage.audio_url != None,      # noqa: E711
                     ConnectMessage.audio_url != "",
                     ConnectMessage.created_at < cutoff).all())
    removed = 0
    doomed = [msg.audio_url for msg in stale]
    for msg in stale:
        msg.audio_url = None
        msg.audio_secs = None
        # The bubble stays, so the conversation does not silently lose a turn.
        msg.text = ""
        msg.encrypted = False
        removed += 1
    if removed:
        # The clips go through a deletion job, written in this same commit.
        enqueue_media_deletion(db, doomed, reason="voice_expired")
        db.commit()
    return removed


def sweep_orphaned_voice_objects(db: Session) -> int:
    """Delete voice clips in the bucket that no message points at.

    Uploading and attaching are two requests. Anything that fails in between —
    a dropped connection, a rejected send, a crash on the phone — leaves an
    object nothing references, and expire_voice_notes cannot see it because it
    walks messages, not the bucket. Without this they accumulate silently and
    are billed forever. (One of these was created for real the first time
    sending was broken, which is how the gap was found.)

    Objects younger than the grace period are left alone: a clip uploaded
    seconds ago may still be on its way to being attached.
    """
    if not _USE_R2:
        return 0
    grace = datetime.now(dt_timezone.utc) - timedelta(hours=ORPHAN_GRACE_HOURS)
    referenced = {row[0] for row in
                  db.query(ConnectMessage.audio_url)
                    .filter(ConnectMessage.audio_url != None).all()  # noqa: E711
                  if row[0]}
    removed = 0
    try:
        client = _r2_client()
        paginator = client.get_paginator("list_objects_v2")
        for page in paginator.paginate(Bucket=R2_BUCKET, Prefix="voice/"):
            for obj in page.get("Contents", []):
                if obj["LastModified"] > grace:
                    continue
                if f"/uploads/{obj['Key']}" in referenced:
                    continue
                client.delete_object(Bucket=R2_BUCKET, Key=obj["Key"])
                removed += 1
    except Exception:
        # Storage hiccups must not take the nightly sweep down with them.
        return removed
    if removed:
        _audit("system", "voice_orphans_swept",
               detail=f"{removed} unreferenced clips", severity="info")
    return removed


def expire_notifications(db: Session) -> int:
    """Drop notifications nobody is coming back for.

    Pinned team notices are exempt — they leave when the traveller clears
    them, which is the promise made when they were sent.
    """
    cutoff = ((datetime.now() - timedelta(days=NOTIFICATION_MAX_AGE_DAYS))
              .strftime("%Y-%m-%d %H:%M:%S"))
    removed = (db.query(ConnectNotification)
               .filter(ConnectNotification.pinned == False,   # noqa: E712
                       ConnectNotification.created_at < cutoff)
               .delete(synchronize_session=False))
    if removed:
        db.commit()
    return removed

# ── Scheduled maintenance ────────────────────────────────────────────────────
# Erasure is on a 30-day clock, so it cannot depend on when the container was
# last restarted. This runs the sweep from inside the app rather than from cron
# for one practical reason: the admin endpoint needs a Bearer token, and those
# are 30-day JWTs — a crontab holding a static token would silently stop
# working a month after it was written, exactly the failure you would not
# notice. In-process needs no credential at all.
MAINTENANCE_INTERVAL_HOURS = 24
MAINTENANCE_CHECK_SECONDS = 3600      # wake hourly, act when due
_MAINTENANCE_KEY = "last_maintenance_sweep"

def _claim_maintenance_slot(db: Session) -> bool:
    """True if this worker should run the sweep now.

    The image runs several uvicorn workers and each one starts a scheduler, so
    the due-check is kept in the database rather than in memory: the first
    worker to commit a fresh timestamp takes the slot and the others skip.
    On Postgres the row is locked FOR UPDATE, which serialises the check —
    without it two workers genuinely can both read "due" and both sweep.
    SQLite ignores row locks, so that window remains in local development,
    where there is one worker anyway; and if it ever did overlap the sweep is
    idempotent (`purged_at`), so the cost is wasted work, not wrong data.
    """
    now = datetime.now()
    q = db.query(AppConfig).filter(AppConfig.key == _MAINTENANCE_KEY)
    if not _IS_SQLITE:
        # Serialise the read-then-write: without the row lock two workers can
        # both read "due" before either commits, and both run the sweep.
        q = q.with_for_update()
    row = q.first()

    if row is None:
        # First run ever. AppConfig.key is unique, so if another worker gets
        # there first this insert is the one that loses — and losing means
        # somebody else already claimed the slot.
        try:
            db.add(AppConfig(key=_MAINTENANCE_KEY, value=now.isoformat()))
            db.commit()
            return True
        except IntegrityError:
            db.rollback()
            return False

    if row.value:
        try:
            elapsed = (now - datetime.fromisoformat(row.value)).total_seconds()
            if elapsed < MAINTENANCE_INTERVAL_HOURS * 3600 - 300:
                db.rollback()      # release the lock without taking the slot
                return False
        except ValueError:
            pass   # unparseable timestamp — treat as due and overwrite it
    row.value = now.isoformat()
    db.commit()
    return True

def recompute_place_signals(db: Session) -> int:
    """Refresh every approved place's derived travel attributes.

    Popularity is relative to the busiest place in the SAME area, because
    fifty ratings is a landmark in a small town and a footnote in London, and
    a trip only ever ranks places against others nearby. "Area" here is the
    coarse lat/lon cell a place sits in -- good enough to separate cities from
    each other without needing the polygon the planner uses.

    Run from the daily sweep rather than on every save: these move slowly, and
    recomputing a whole area because one person tapped a bookmark would be a
    lot of writes for a number that barely changed.
    """
    places = (db.query(Place).options(selectinload(Place.categories))
              .filter(Place.status == "approved").all())
    if not places:
        return 0

    save_counts = dict(
        db.query(SavedPlace.place_id, func.count(SavedPlace.id))
          .group_by(SavedPlace.place_id).all())
    visit_counts = dict(
        db.query(PlaceVisit.place_id, func.count(PlaceVisit.id))
          .group_by(PlaceVisit.place_id).all())

    def engagement(place):
        return (save_counts.get(place.id, 0) * 3
                + visit_counts.get(place.id, 0) * 4
                + (place.num_ratings or 0))

    # Coarse ~0.5 degree cells: separates cities without pretending to be the
    # planner's own area boundaries.
    def cell(place):
        return (round((place.latitude or 0) * 2), round((place.longitude or 0) * 2))

    area_max: dict[tuple, float] = {}
    for place in places:
        key = cell(place)
        area_max[key] = max(area_max.get(key, 0.0), float(engagement(place)))

    updated = 0
    for place in places:
        popularity = place_signals.derive_popularity_score(
            saves=save_counts.get(place.id, 0),
            visits=visit_counts.get(place.id, 0),
            num_ratings=place.num_ratings or 0,
            area_max=area_max.get(cell(place), 0.0),
        )
        place.popularity_score = popularity
        place.hidden_gem_score = place_signals.derive_hidden_gem_score(
            rating=place.rating if place.num_ratings else None, popularity=popularity)
        place.tourist_level = place_signals.derive_tourist_level(popularity)
        # The LONGEST of the place's categories, because that is what the
        # engine allows for it (itinerary/enrichment._visit_minutes). Taking
        # the first category instead made this figure disagree with the
        # planner's own baseline on every multi-category place.
        category_defaults = [
            c.default_spending_minutes for c in place.categories
            if c.default_spending_minutes]
        category_default = max(category_defaults) if category_defaults else None
        place.avg_visit_minutes = place_signals.derive_visit_minutes(
            category_default=category_default, observed=[])
        updated += 1
    db.commit()
    _invalidate_places_cache()
    return updated


def run_scheduled_maintenance(force: bool = False) -> dict:
    """The daily housekeeping: erase accounts past their restore window, and
    apply every retention policy in retention.POLICIES."""
    db = SessionLocal()
    try:
        if not force and not _claim_maintenance_slot(db):
            return {"skipped": True}
        result = run_deletion_maintenance(db)
        # Everything with a retention window, in one declarative table --
        # including telemetry, which retention.py now owns (at 30 days, not
        # the 90 this used to keep). See retention.POLICIES.
        result.update(run_retention(db))
        result["place_signals"] = recompute_place_signals(db)
        # Rows the previous container wrote mid-deploy, before it stopped.
        # Under the schema lock, as at startup: a booting worker may be at it.
        lock = _begin_schema_lock(engine)
        try:
            settled = backfill_account_ownership().get("tables", {})
        finally:
            _end_schema_lock(lock)
        result["ownership_settled"] = sum(
            c[account_ownership.OWNED] + c[account_ownership.UNOWNED]
            + sum(c[account_ownership.QUARANTINED].values())
            for c in settled.values())
        if any(v for k, v in result.items() if k != "skipped"):
            print(f"[maintenance] {result}")
        return result
    finally:
        db.close()

def run_media_deletion_sweep() -> dict:
    """The hourly pass over media_deletion_jobs, on a session of its own. Every
    worker runs it; the per-job advisory lock keeps them off each other's jobs,
    and it runs after the daily sweep so a purge's job is tried the same hour."""
    db = SessionLocal()
    try:
        result = run_media_deletion_jobs(db)
        if result.get("done") or result.get("failed"):
            print(f"[maintenance] media deletion {result}")
        return result
    finally:
        db.close()

def _maintenance_worker():
    # Stagger the workers so they don't wake in lockstep and race the claim.
    time.sleep(random.uniform(0, 60))
    while True:
        try:
            run_scheduled_maintenance()
        except Exception as e:            # never let housekeeping kill the thread
            print(f"[maintenance] sweep failed: {e}")
        try:
            run_media_deletion_sweep()
        except Exception as e:
            print(f"[maintenance] media deletion failed: {type(e).__name__}")
        time.sleep(MAINTENANCE_CHECK_SECONDS)

def start_maintenance_scheduler():
    """Daemon thread so it dies with the worker and never blocks shutdown."""
    threading.Thread(target=_maintenance_worker, name="goyo-maintenance",
                     daemon=True).start()

def user_progress(db: Session, email: str, uid: Optional[int] = None):
    """`uid`, when the caller already holds the account, is used rather than
    resolving `email` again (claim_place_visit: the address may have moved
    since its visit committed)."""
    if uid is None:
        uid = _require_account_id(db, email)
    # Visits to places an admin later rejected don't count — the completion
    # stood only for as long as the place did. Columns, not rows: _sync_coins
    # commits, and a row read after a commit is fetched again, one by one.
    visits = (
        db.query(PlaceVisit.place_id, PlaceVisit.points_awarded)
        .join(Place, Place.id == PlaceVisit.place_id)
        .filter(PlaceVisit.user_id == uid,
                Place.status != "rejected")
        .all()
    )
    total_xp = sum(v.points_awarded or 0 for v in visits)
    level, into, needed = level_from_xp(total_xp)
    # Keep the sealed coin ledger in step with the level. The response gets
    # only the opaque vault digest — never the balance itself.
    coins = _sync_coins(db, email, level, uid=uid)
    return {
        "total_xp": total_xp,
        "level": level,
        "xp_into_level": into,
        "xp_for_next_level": needed,
        "level_progress": round(into / needed, 4) if needed else 1.0,
        "completed_count": len(visits),
        "completed_place_ids": [v.place_id for v in visits],
        "vault": _coin_vault_blob(email, coins),
    }

class VisitClaimSchema(BaseModel):
    user_email: str
    lat: Latitude       # raw client coordinates — server decides everything else
    lon: Longitude
    accuracy_m: Optional[AccuracyM] = None
    # Store-and-forward: when a claim was validated offline (hill top, no
    # signal) and synced later, this is the ISO UTC time the user was
    # actually AT the spot. Clamped server-side; absent = claimed live.
    captured_at: Optional[str] = None

@app.post("/api/app/places/{place_id}/visit")
def claim_place_visit(place_id: int, claim: VisitClaimSchema,
                      request: Request, db: Session = Depends(get_db)):
    me = _caller_account(request, db, claim.user_email)    # earning XP as someone else
    uid, email = me.id, (me.email or "").strip().lower()

    place = db.query(Place).filter(Place.id == place_id).first()
    if not _place_visible(place, email):
        raise HTTPException(status_code=404, detail="Place not found")

    if db.query(PlaceVisit).filter(
        PlaceVisit.user_id == uid, PlaceVisit.place_id == place_id
    ).first():
        raise HTTPException(status_code=400, detail="You already completed this place")

    # Unreliable fixes can't prove presence. Every check below is written
    # `not (value <= limit)` so a NaN that still gets here (from a stored
    # place or visit) is a refusal: `NaN > limit` is False and would pass.
    if claim.accuracy_m is not None and not (claim.accuracy_m <= 150):
        raise HTTPException(status_code=422, detail="GPS signal too weak — move to open sky and retry")

    # 1. Presence: within the place's completion ring, computed server-side.
    radius = completion_radius_m(place)
    dist_m = calculate_haversine_km(claim.lat, claim.lon, place.latitude, place.longitude) * 1000.0
    if not (dist_m <= radius):
        if not math.isfinite(dist_m):
            raise HTTPException(status_code=422,
                                detail="This spot has no valid location, so it can't be completed yet")
        raise HTTPException(
            status_code=422,
            detail=f"You are {int(dist_m)} m away — get within {int(radius)} m to complete this spot",
        )

    # 2. Effective visit time. Offline (store-and-forward) claims carry the
    # moment the user actually stood at the spot; clamp it to a sane window
    # (no future stamps, max 7 days old) or fall back to "now".
    now = datetime.utcnow()
    visit_time = now
    if claim.captured_at:
        try:
            t = datetime.fromisoformat(claim.captured_at.replace("Z", "+00:00"))
            if t.tzinfo is not None:
                t = t.astimezone(dt_timezone.utc).replace(tzinfo=None)
            if now - timedelta(days=7) <= t <= now + timedelta(minutes=5):
                visit_time = t
        except (ValueError, TypeError):
            pass  # bad stamp: treat as a live claim

    # 3. Anti-cheat: impossible travel between this and the previous claim.
    # abs() so late-synced offline claims that arrive out of order are
    # compared by real elapsed time, not sync order.
    last = (
        db.query(PlaceVisit)
        .filter(PlaceVisit.user_id == uid)
        .order_by(PlaceVisit.id.desc())
        .first()
    )
    if last and last.visited_at:
        try:
            last_time = datetime.fromisoformat(last.visited_at)
            hours = max(abs((visit_time - last_time).total_seconds()), 1.0) / 3600.0
            travel_km = calculate_haversine_km(last.lat, last.lon, claim.lat, claim.lon)
            if not (travel_km / hours <= MAX_TRAVEL_SPEED_KMH):
                raise HTTPException(
                    status_code=422,
                    detail="Impossible travel speed detected — claim rejected",
                )
        except ValueError:
            pass  # unparsable legacy timestamp: skip the speed check

    points = place_points(place)
    # A Core insert never reaches the flush, so _guard_address_writes cannot
    # see it (security report 2026-11-25): hold the address here as the guard
    # would, and write only while this account still holds it. A rename racing
    # this either waits for the commit below and moves the visit with the rest,
    # or has already moved the address, and this answers a retryable 409.
    _hold_account_address(db, uid, email)
    # The look-up at the top is only the fast path. Two requests for the same
    # visit -- a double tap, or the offline queue retrying while a live claim
    # is still in flight -- could both get past it, and the plain insert's
    # loser died on the unique constraint at commit: a 500 for a visit that
    # had succeeded (owner report 2026-11-20). ON CONFLICT DO NOTHING lets
    # the constraint decide. On Postgres the loser's insert waits for the
    # winner's commit and then writes nothing, so it gets the same 400 a
    # repeat claim always got, which the app's offline queue and place sheet
    # read as "done". Nothing else is awarded here: XP is summed from visit
    # rows and coins settle from that level in user_progress, so only the
    # request whose row went in can change either.
    # The owner index (ux_place_visits_owner) is a conflict too, and the same
    # answer: this account already has this place.
    # No conflict target: (user_email, place_id) is the table's only unique
    # key besides the serial id, and a target naming columns is an error on
    # any database whose unique index does not match it exactly. A unique key
    # added to place_visits later would be read as "already completed" here
    # too, so name it as the target then.
    if db.get_bind().dialect.name == "postgresql":
        from sqlalchemy.dialects.postgresql import insert as insert_new
    else:
        from sqlalchemy.dialects.sqlite import insert as insert_new
    recorded = db.execute(
        insert_new(PlaceVisit).values(
            user_email=email,
            **_owned(uid),
            place_id=place_id,
            visited_at=visit_time.isoformat(),
            lat=claim.lat,
            lon=claim.lon,
            points_awarded=points,
        ).on_conflict_do_nothing().returning(PlaceVisit.id)
    ).first()
    if recorded is None:
        db.rollback()
        raise HTTPException(status_code=400, detail="You already completed this place")
    db.commit()

    # By the account: the commit let the address go, and a rename may already
    # have moved it, leaving `email` naming no account at all. The commit also
    # expired everything this request had read, so the address guard's clock
    # starts again: a rename that landed meanwhile did not move under any read
    # the progress below relies on, and must not 409 a visit that is recorded.
    db.info.pop("opened_at", None)
    progress = user_progress(db, me.email, uid=uid)
    return {"status": "completed", "points_awarded": points, **progress}

@app.get("/api/app/users/{email}/progress")
def get_user_progress(email: str, request: Request,
                      db: Session = Depends(get_db)):
    # The account's own address: lower-casing the path's picked the lower-case
    # twin's visits and wallet.
    return user_progress(db, _caller_account(request, db, email).email)

# ── Visit photos (up to 3 per user per completed place) ─────────────────────
# Owner request 2026-11-22: a traveller's own visit photos can be replaced and
# deleted, and there are never more than three of them per spot. Replace keeps
# the row (and so its place on the wall, which is ordered by id) and swaps the
# file; the file let go of is queued in the same commit (enqueue_media_deletion,
# which leaves alone a file another row still shows: a visit photo promoted to
# the spot's own picture). Owned by users.id; anyone else gets a 404.
VISIT_PHOTO_LIMIT = 3
_VISIT_PHOTO_FULL = ("You've added 3 photos of this spot, the most there can "
                     "be. Replace or delete one to add another.")
# Adds and replaces each store a new file (three objects in R2), so they share
# one allowance; the cap on photos held does not bound how often one is
# swapped. Deleting is never rationed: it costs nothing and must always work.
_VISIT_PHOTO_ACCOUNT_LIMIT = 30
_VISIT_PHOTO_IP_LIMIT = 30
_VISIT_PHOTO_WINDOW_S = 3600.0


def _ration_visit_photo(request: Request) -> None:
    _ration("visit_photo", request, _VISIT_PHOTO_ACCOUNT_LIMIT,
            _VISIT_PHOTO_IP_LIMIT, _VISIT_PHOTO_WINDOW_S)


def _visit_photo_count(db: Session, uid: int, place_id: int) -> int:
    return db.query(VisitPhoto).filter(
        VisitPhoto.user_id == uid, VisitPhoto.place_id == place_id
    ).count()


def _visit_photo_caller(request: Request) -> int:
    """The account the bearer token is bound to, or 401. The photo routes that
    name no address take the actor from the token alone."""
    found = bearer_account(request)
    uid = found[1] if found else None
    if uid is None:
        _log_session_refusal(request)
        raise _no_account()
    return uid


def _my_visit_photo(db: Session, uid: int, place_id: int, photo_id: int,
                    lock: bool = False):
    """The caller's own photo at this spot, or None -- whether it does not
    exist, is at another spot, or is someone else's (or nobody's: a row with
    no account id). `lock` re-reads it FOR UPDATE, so two replaces of one
    photo queue each other's file instead of orphaning one."""
    q = db.query(VisitPhoto).filter(VisitPhoto.id == photo_id,
                                    VisitPhoto.place_id == place_id,
                                    VisitPhoto.user_id == uid)
    if lock:
        q = q.with_for_update().populate_existing()
    return q.first()


def _drop_unsaved_upload(db: Session, url: str) -> None:
    """Queue a file this request stored but did not keep: the re-check after
    the upload refused it, the photo went away meanwhile, or the commit
    failed. Best effort -- the caller re-raises what went wrong either way."""
    try:
        db.rollback()
        job = enqueue_media_deletion(db, [url], reason="visit_photo_unsaved")
        job_id = job.id if job is not None else None
        db.commit()
    except Exception:  # noqa: BLE001 -- an orphan costs little; the error matters
        db.rollback()
        return
    _run_media_job_now(job_id)


@app.post("/api/app/places/{place_id}/photos")
def add_visit_photo(
    place_id: int,
    request: Request,
    user_email: str = Form(...),
    file: UploadFile = File(...),
    client_verdict: Optional[str] = Form(None),
    db: Session = Depends(get_db),
):
    # Actor is in a Form field (middleware doesn't parse bodies), so prove it
    # here -- otherwise anyone can post photos in another traveller's name.
    me = _caller_account(request, db, user_email)
    uid, email = me.id, (me.email or "").strip().lower()
    if not _place_visible(db.query(Place).filter(Place.id == place_id).first(),
                          email):
        raise HTTPException(status_code=404, detail="Place not found")
    if not db.query(PlaceVisit).filter(
        PlaceVisit.user_id == uid, PlaceVisit.place_id == place_id
    ).first():
        raise HTTPException(status_code=403, detail="Complete this place before adding photos")
    if _visit_photo_count(db, uid, place_id) >= VISIT_PHOTO_LIMIT:
        raise HTTPException(status_code=400, detail=_VISIT_PHOTO_FULL)

    _ration_visit_photo(request)
    # The checks above only read: end their transaction rather than hold a
    # pooled connection idle through the upload.
    db.rollback()
    url, (status, info) = _store_upload(
        file, personal=True, gate=_visit_photo_gate(uid, client_verdict))
    try:
        # Counted again after the upload, under a lock on this traveller's
        # check-in here: two uploads at once with two photos held both passed
        # the count above, and the spot ended up with four.
        visit = (db.query(PlaceVisit)
                 .filter(PlaceVisit.user_id == uid, PlaceVisit.place_id == place_id)
                 .with_for_update().first())
        count = _visit_photo_count(db, uid, place_id)
        # Asked again too: the spot may have been rejected while the file
        # uploaded (the 404 drops the stored file, as every refusal here does).
        if not _place_visible(db.query(Place).filter(Place.id == place_id)
                              .first(), email):
            raise HTTPException(status_code=404, detail="Place not found")
        if visit is None:
            raise HTTPException(status_code=403, detail="Complete this place before adding photos")
        if count >= VISIT_PHOTO_LIMIT:
            raise HTTPException(status_code=400, detail=_VISIT_PHOTO_FULL)
        photo = VisitPhoto(
            user_email=email,
            **_owned(uid),
            place_id=place_id,
            image_url=url,
            created_at=datetime.utcnow().isoformat(),
            moderation_status=status,
            moderation_info=info,
        )
        db.add(photo)
        db.commit()
    except Exception:
        _drop_unsaved_upload(db, url)
        raise
    return {"status": "added", "id": photo.id, "image_url": photo.image_url,
            "review": status == "pending",
            "photos_used": count + 1, "photos_left": VISIT_PHOTO_LIMIT - 1 - count}

@app.put("/api/app/places/{place_id}/photos/{photo_id}")
def replace_visit_photo(
    place_id: int,
    photo_id: int,
    request: Request,
    file: UploadFile = File(...),
    client_verdict: Optional[str] = Form(None),
    db: Session = Depends(get_db),
):
    """Swap the file of one of your own visit photos, keeping the photo (its
    id, and so its place on the wall). The old file is queued for deletion in
    the commit that lets go of it. A file that fails the upload checks leaves
    the photo as it was."""
    uid = _visit_photo_caller(request)
    if _my_visit_photo(db, uid, place_id, photo_id) is None:
        raise HTTPException(status_code=404, detail="Photo not found")
    _ration_visit_photo(request)
    db.rollback()       # as in add_visit_photo: no transaction across the upload
    url, (status, info) = _store_upload(
        file, personal=True, gate=_visit_photo_gate(uid, client_verdict))
    try:
        photo = _my_visit_photo(db, uid, place_id, photo_id, lock=True)
        if photo is None:       # deleted while the new file was uploading
            raise HTTPException(status_code=404, detail="Photo not found")
        old, photo.image_url = photo.image_url, url
        # A new picture is judged afresh, and the reports were about the old
        # one -- unless reports had hidden it. Then an admin still has to look:
        # the same picture sent again would otherwise walk straight back out.
        hidden_by = (_moderation_info(photo).get("hidden_by_reports")
                     if photo.moderation_status == "pending" else None)
        if hidden_by:
            status = "pending"
            info = pyjson.dumps({**pyjson.loads(info),
                                 "hidden_by_reports": hidden_by})
        photo.moderation_status, photo.moderation_info = status, info
        _close_photo_reports(db, PhotoReport.photo_id == photo_id, "replaced")
        job = enqueue_media_deletion(db, [old], reason="visit_photo_replaced")
        job_id = job.id if job is not None else None
        db.commit()
    except Exception:
        _drop_unsaved_upload(db, url)
        raise
    _run_media_job_now(job_id)
    return {"status": "replaced", "id": photo_id, "image_url": url,
            "review": status == "pending"}

@app.delete("/api/app/places/{place_id}/photos/{photo_id}")
def delete_visit_photo(place_id: int, photo_id: int, request: Request,
                       db: Session = Depends(get_db)):
    """Delete one of your own visit photos. Its file is queued for deletion in
    the same commit, unless another row still shows it."""
    uid = _visit_photo_caller(request)
    photo = _my_visit_photo(db, uid, place_id, photo_id, lock=True)
    if photo is None:
        raise HTTPException(status_code=404, detail="Photo not found")
    _delete_visit_photo(db, photo, reason="visit_photo_deleted")
    return {"status": "deleted", "id": photo_id}

def _close_photo_reports(db: Session, which, outcome: str,
                         unlink: bool = True) -> None:
    """Close the open reports `which` selects, saying how it ended. `unlink`
    lets go of the photo as well: it is gone or is a different picture now.
    Done here rather than left to ON DELETE SET NULL, which SQLite does not
    enforce -- and it reuses ids, so a stale report would land on the next
    photo. The caller commits."""
    (db.query(PhotoReport).filter(which, PhotoReport.closed_at.is_(None))
     .update({PhotoReport.closed_at: datetime.utcnow().isoformat(),
              PhotoReport.outcome: outcome}, synchronize_session=False))
    if unlink:
        (db.query(PhotoReport).filter(which)
         .update({PhotoReport.photo_id: None}, synchronize_session=False))


def _delete_visit_photo(db: Session, photo: VisitPhoto, reason: str) -> None:
    """Delete one visit photo row and queue its file (original and both
    thumbnails) in the SAME commit, unless another row still shows it; then
    one attempt at the storage delete right away (the CDN purge is the
    worker's). The owner's delete and the admin's both come through here."""
    old = photo.image_url
    _close_photo_reports(db, PhotoReport.photo_id == photo.id, "removed")
    db.delete(photo)
    job = enqueue_media_deletion(db, [old], reason=reason)
    job_id = job.id if job is not None else None
    db.commit()
    _run_media_job_now(job_id)

@app.get("/api/app/places/{place_id}/photos")
def get_visit_photos(place_id: int, request: Request, db: Session = Depends(get_db)):
    """A spot's traveller photos, newest first, under the spot's own
    visibility (_place_visible). On a spot nobody else may see -- rejected,
    or someone else's pending one -- a signed-in caller still gets their OWN
    photos there, so they can find them to replace or delete; anyone else,
    and a caller with none, gets the 404 a missing spot gets."""
    found = bearer_account(request)
    caller = found[1] if found else None
    place = db.query(Place).filter(Place.id == place_id).first()
    q = db.query(VisitPhoto).filter(VisitPhoto.place_id == place_id)
    if not _place_visible(place, _bearer_key(request, strict=False)):
        if place is None or caller is None:
            raise HTTPException(status_code=404, detail="Not found")
        q = q.filter(VisitPhoto.user_id == caller)
        if q.first() is None:
            raise HTTPException(status_code=404, detail="Not found")
    # A photo held for review is its owner's to see, nobody else's.
    shown = or_(VisitPhoto.moderation_status.is_(None),
                VisitPhoto.moderation_status == "approved")
    q = q.filter(or_(shown, VisitPhoto.user_id == caller) if caller is not None
                 else shown)
    rows = q.order_by(VisitPhoto.id.desc()).all()
    # Photos are public, but a contributor's email is not: only ever echo the
    # caller's own address (the client uses it to mark "your photos"); everyone
    # else's is redacted so this endpoint can't enumerate who visited a place.
    # `mine` is what the app offers Replace and Delete on: the same account
    # test the edit routes make.
    out = []
    for p in rows:
        mine = caller is not None and p.user_id == caller
        row = {"id": p.id, "user_email": p.user_email if mine else None,
               "image_url": p.image_url, "mine": mine}
        if mine:
            # Only the owner learns a photo is waiting: to everyone else it
            # simply is not there yet.
            row["status"] = ("pending" if p.moderation_status == "pending"
                             else "approved")
        out.append(row)
    return out


# Why a photo can be reported. The app shows the same list in the same order
# (lib/services/visit_photos.dart, kPhotoReportReasons); a test on each side
# pins the keys. A key is stored, so one that has shipped is never renamed.
PHOTO_REPORT_REASONS = {
    "wrong_place": "Wrong place",
    "poor_quality": "Poor image quality",
    "explicit": "Pornography or explicit content",
    "hate_violence": "Hate speech or graphic violence",
    "spam": "Spam",
    "legal": "Copyright or legal issue",
}
# The reasons that can hide a photo before an admin has looked. A blurry photo
# or one of the wrong spot does no harm while it waits, and counting those
# would let three people take down any picture they dislike.
PHOTO_REPORT_HIDING_REASONS = ("explicit", "hate_violence", "spam", "legal")

# Enough distinct travellers hide a photo until an admin looks; one alone
# cannot take down someone else's picture.
VISIT_PHOTO_REPORTS_TO_HIDE = 3
_VISIT_PHOTO_REPORT_LIMIT = 20
_VISIT_PHOTO_REPORT_WINDOW_S = 3600.0

# ── Cases (case-support, 2026-12-06) ────────────────────────────────────────
# A photo report is a case. The admin names for where it stands; the
# traveller reads CASE_STATUS_LABELS instead.
CASE_STATUSES = ("New", "Under Review", "Awaiting More Information",
                 "Action Required", "Resolved", "Rejected", "Closed")
CASE_SOLVED = ("Resolved", "Rejected", "Closed")
CASE_PRIORITIES = ("Low", "Normal", "High", "Urgent")
# What a traveller reads. "Action Required" means an admin has to act, which
# to the traveller is still being reviewed.
CASE_STATUS_LABELS = {
    "New": "Received",
    "Under Review": "Under review",
    "Awaiting More Information": "We need more information",
    "Action Required": "Under review",
    "Resolved": "Resolved",
    "Rejected": "Reviewed \u2013 no action taken",
    "Closed": "Closed",
}
# Evidence and attachments go this many days after their case or
# conversation is solved: a case reopened by mistake keeps its proof.
CASE_FILE_KEEP_DAYS = 7
# Reasons whose new cases start at High.
_CASE_HIGH_PRIORITY_REASONS = ("explicit", "hate_violence")
# The sender names support messages go out under; the first is the default.
_SEED_SUPPORT_IDENTITIES = (("goyo_support", "GoYo Chat Support"),
                            ("goyo_team", "GoYo Team"))
DEFAULT_SUPPORT_IDENTITY = "goyo_support"
# GY- and six Crockford base32 characters: no I, L, O or U to misread.
_CASE_REF_ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"


def _case_status_expr():
    """A case's status, the ONLY safe way to read it in SQL: a report from
    before cases has none, and reads as Resolved once it was answered or
    decided (settled_at / closed_at), else New."""
    return func.coalesce(PhotoReport.status, case(
        (or_(PhotoReport.settled_at.isnot(None),
             PhotoReport.closed_at.isnot(None)), "Resolved"),
        else_="New"))


def _case_status_of(report) -> str:
    """_case_status_expr for a loaded row."""
    if report.status:
        return report.status
    return "Resolved" if (report.settled_at or report.closed_at) else "New"


def _case_priority_expr():
    """A case's priority in SQL; a report from before cases reads Normal."""
    return func.coalesce(PhotoReport.priority, "Normal")


def _new_case_ref(db) -> str:
    """A fresh GY-XXXXXX, checked against the reports. 30 random bits, so a
    clash is rare; the unique index is the last word if two land at once."""
    for _ in range(20):
        ref = "GY-" + "".join(secrets.choice(_CASE_REF_ALPHABET)
                              for _ in range(6))
        if not db.query(PhotoReport.id).filter(
                PhotoReport.case_ref == ref).first():
            return ref
    raise RuntimeError("could not find a free case reference")


def _opaque_ref() -> str:
    """A random name for a conversation or file: no id, no order, no count."""
    return secrets.token_urlsafe(18)


def seed_case_defaults(db) -> None:
    """Insert the six shipped report reasons and the two sender names where
    missing. Never updates a row: once there, they are the admins' to edit."""
    now = datetime.now().isoformat()
    have = {k for (k,) in db.query(ReportCategory.key)}
    for order, (key, label) in enumerate(PHOTO_REPORT_REASONS.items()):
        if key in have:
            continue
        db.add(ReportCategory(
            key=key, label=label, enabled=True,
            hides_photo=key in PHOTO_REPORT_HIDING_REASONS,
            default_priority=("High" if key in _CASE_HIGH_PRIORITY_REASONS
                              else "Normal"),
            sort_order=order, created_at=now))
    have = {k for (k,) in db.query(SupportIdentity.key)}
    for order, (key, name) in enumerate(_SEED_SUPPORT_IDENTITIES):
        if key in have:
            continue
        db.add(SupportIdentity(key=key, display_name=name, enabled=True,
                               is_default=key == DEFAULT_SUPPORT_IDENTITY,
                               sort_order=order, created_at=now))
    db.commit()


def _seed_case_defaults_at_startup():
    db = SessionLocal()
    try:
        seed_case_defaults(db)
    except Exception as exc:  # noqa: BLE001 -- tried again at the next start
        db.rollback()
        print(f"[schema] could not seed report categories or support "
              f"sender names: {type(exc).__name__}")
    finally:
        db.close()


class PhotoReportSchema(BaseModel):
    reason: str
    # Since cases (2026-12-06). An older app sends the reason alone.
    description: Optional[str] = None
    file_tokens: Optional[List[str]] = None
    client_ref: Optional[str] = None


CASE_DESCRIPTION_MAX = 1000
CASE_FILES_PER_REPORT = 5
# The app's retry key for one report: a retry after a lost answer finds the
# case it already opened instead of a 409.
_CLIENT_REF_RE = re.compile(r"[A-Za-z0-9_-]{8,64}")
CASE_RECEIVED_TEXT = ("Thanks for your report. Your case number is {ref}. "
                      "Our team will look into it and reply here.")


def _shipped_category(key: str) -> "ReportCategory":
    """A shipped reason as its seeded row would be, for when the table is
    empty (seeding failed at startup): reporting must not stop for that."""
    return ReportCategory(
        key=key, label=PHOTO_REPORT_REASONS[key], enabled=True,
        hides_photo=key in PHOTO_REPORT_HIDING_REASONS,
        default_priority=("High" if key in _CASE_HIGH_PRIORITY_REASONS
                          else "Normal"),
        sort_order=list(PHOTO_REPORT_REASONS).index(key))


def _report_category(db: Session, key) -> Optional["ReportCategory"]:
    """The category a report names, as admins have set it, or None when it
    is unknown or switched off."""
    if not isinstance(key, str):
        return None
    row = db.get(ReportCategory, key)
    if row is not None:
        return row if row.enabled else None
    if key in PHOTO_REPORT_REASONS and db.query(ReportCategory.key).first() is None:
        return _shipped_category(key)
    return None


def _hiding_reasons(db: Session) -> list:
    """The reasons whose reports can hold a photo for review."""
    keys = [k for (k,) in db.query(ReportCategory.key).filter(
        ReportCategory.hides_photo == True)]                    # noqa: E712
    if not keys and db.query(ReportCategory.key).first() is None:
        return list(PHOTO_REPORT_HIDING_REASONS)
    return keys


def _claim_case_files(db: Session, tokens, uid: int, limit: int,
                      uploader: str = "traveller") -> list:
    """The CaseFile rows behind `tokens`, locked: each the caller's own
    upload (`uploader` "traveller", or "admin" for an admin's), not yet
    claimed or deleted, at most `limit` of them. One that fails refuses the
    lot (400), so nothing is half attached. The caller sets what claims
    them."""
    tokens = list(dict.fromkeys(tokens or []))
    if len(tokens) > limit:
        raise HTTPException(status_code=400,
                            detail=f"Attach at most {limit} images")
    if not tokens:
        return []
    rows = (db.query(CaseFile).filter(CaseFile.ref.in_(tokens))
            .with_for_update().all())
    usable = [r for r in rows
              if r.uploader == uploader and r.uploader_id == uid
              and r.claimed_at is None and r.deleted_at is None]
    if len(usable) != len(tokens):
        raise HTTPException(status_code=400,
                            detail="An image couldn't be attached. Add it again.")
    return usable


def _report_receipt(db: Session, report) -> dict:
    """What the reporter is told about their case: its reference, their
    conversation's ref and where it stands. No id of any kind."""
    conv = db.query(SupportConversation.ref).filter(
        SupportConversation.case_id == report.id,
        SupportConversation.party == "reporter").first()
    status = _case_status_of(report)
    return {"status": "reported", "case_ref": report.case_ref,
            "conversation_ref": conv[0] if conv else None,
            "status_label": CASE_STATUS_LABELS.get(status, status)}


def _report_conflict(db: Session, photo_id: int, uid: int, client_ref):
    """After a lost race to open the case: the case a retry already opened,
    else the existing 409."""
    done = db.query(PhotoReport).filter(PhotoReport.photo_id == photo_id,
                                        PhotoReport.reporter_id == uid).first()
    if done is not None and client_ref and done.client_ref == client_ref:
        return _report_receipt(db, done)
    if done is not None:
        raise HTTPException(status_code=409,
                            detail="You've already reported this photo")
    raise HTTPException(status_code=503,
                        detail="Couldn't send your report. Try again.")


@app.post("/api/app/places/{place_id}/photos/{photo_id}/report")
def report_visit_photo(place_id: int, photo_id: int, data: PhotoReportSchema,
                       request: Request, db: Session = Depends(get_db)):
    """Report another traveller's photo. It opens a case: a reference the
    reporter is told instead of any id, their own conversation with GoYo Chat
    Support (with a first message saying it arrived), and, if they gave them,
    their own words and up to CASE_FILES_PER_REPORT images. A retry with the
    same client_ref returns the case it already opened.

    At VISIT_PHOTO_REPORTS_TO_HIDE open reports from different accounts, of
    kinds that hide photos (report_categories.hides_photo), the photo is held
    until an admin decides. That is all a report does by itself: nothing ever
    happens to the owner's account without an admin."""
    uid = _visit_photo_caller(request)
    client_ref = (data.client_ref or "").strip() or None
    if client_ref is not None and not _CLIENT_REF_RE.fullmatch(client_ref):
        raise HTTPException(status_code=400, detail="Invalid request key")
    if client_ref:
        done = db.query(PhotoReport).filter(
            PhotoReport.reporter_id == uid, PhotoReport.photo_id == photo_id,
            PhotoReport.client_ref == client_ref).first()
        if done is not None:
            return _report_receipt(db, done)
    category = _report_category(db, data.reason)
    if category is None:
        raise HTTPException(status_code=400, detail="Choose a reason")
    description = sanitize_text(data.description or "").strip()
    if len(description) > CASE_DESCRIPTION_MAX:
        raise HTTPException(
            status_code=400,
            detail=f"Keep the description under {CASE_DESCRIPTION_MAX:,} characters")
    place = db.query(Place).filter(Place.id == place_id).first()
    photo = (db.query(VisitPhoto)
             .filter(VisitPhoto.id == photo_id, VisitPhoto.place_id == place_id)
             .first())
    # Only a photo the caller can actually see on the public wall.
    if (photo is None
            or not _place_visible(place, _bearer_key(request, strict=False))
            or photo.moderation_status in ("pending", "hidden")):
        raise HTTPException(status_code=404, detail="Photo not found")
    if photo.user_id == uid:
        raise HTTPException(status_code=400,
                            detail="You can't report your own photo")
    if db.query(PhotoReport.id).filter(PhotoReport.photo_id == photo_id,
                                       PhotoReport.reporter_id == uid).first():
        raise HTTPException(status_code=409,
                            detail="You've already reported this photo")
    _ration("visit_photo_report", request, _VISIT_PHOTO_REPORT_LIMIT,
            _VISIT_PHOTO_REPORT_LIMIT, _VISIT_PHOTO_REPORT_WINDOW_S)
    files = _claim_case_files(db, data.file_tokens, uid, CASE_FILES_PER_REPORT)
    reporter = db.get(User, uid)
    now = datetime.utcnow().isoformat()
    report = PhotoReport(
        photo_id=photo_id, place_id=place_id, place_name=place.place_name,
        reporter_id=uid, reason=category.key, created_at=now,
        case_ref=_new_case_ref(db), description=description or None,
        client_ref=client_ref, owner_id=photo.user_id, status="New",
        priority=(category.default_priority
                  if category.default_priority in CASE_PRIORITIES else "Normal"),
        updated_at=now)
    db.add(report)
    try:
        db.flush()
        stamp = datetime.now().isoformat()
        conv = SupportConversation(ref=_opaque_ref(), user_id=uid,
                                   case_id=report.id, party="reporter",
                                   status="Open", created_at=stamp,
                                   updated_at=stamp)
        db.add(conv)
        db.flush()
        for f in files:
            f.case_id, f.conversation_id, f.claimed_at = report.id, conv.id, stamp
        # Read already: the reporter is looking at the receipt that says it.
        db.add(SupportMessage(
            user_email=(reporter.email or "").strip().lower(), sender="support",
            text=CASE_RECEIVED_TEXT.format(ref=report.case_ref),
            created_at=stamp, read=True, conversation_id=conv.id,
            identity=DEFAULT_SUPPORT_IDENTITY, kind="text"))
        db.add(CaseEvent(case_id=report.id, at=stamp, actor="reporter",
                         event="created", to_value="New",
                         detail=(pyjson.dumps({"files": len(files)})
                                 if files else None)))
        db.commit()
    except IntegrityError:
        db.rollback()
        return _report_conflict(db, photo_id, uid, client_ref)
    photo = (db.query(VisitPhoto).filter(VisitPhoto.id == photo_id)
             .with_for_update().populate_existing().first())
    reports = (db.query(PhotoReport)
               .filter(PhotoReport.photo_id == photo_id,
                       PhotoReport.closed_at.is_(None),
                       PhotoReport.reason.in_(_hiding_reasons(db)))
               .count())
    hidden = False
    if (photo is not None and reports >= VISIT_PHOTO_REPORTS_TO_HIDE
            and photo.moderation_status not in ("pending", "hidden")):
        info = _moderation_info(photo)
        info["hidden_by_reports"] = reports
        photo.moderation_status = "pending"
        photo.moderation_info = pyjson.dumps(info)
        db.add(CaseEvent(case_id=report.id, at=datetime.now().isoformat(),
                         actor="system", event="photo_held",
                         detail=f"{reports} reports"))
        hidden = True
    db.commit()
    if hidden:
        _audit("photo-check", "visit_photo_hidden_by_reports",
               target=place.place_name if place else f"place #{place_id}",
               detail=f"photo #{photo_id} · {reports} reports",
               severity="warning")
    return _report_receipt(db, report)


@app.get("/api/app/report-categories")
def app_report_categories(db: Session = Depends(get_db)):
    """The reasons a photo can be reported, as admins have set them: enabled
    ones, in order, label only (what each does stays on the server)."""
    if db.query(ReportCategory.key).first() is None:
        rows = [_shipped_category(k) for k in PHOTO_REPORT_REASONS]
    else:
        rows = (db.query(ReportCategory)
                .filter(ReportCategory.enabled == True)          # noqa: E712
                .order_by(ReportCategory.sort_order, ReportCategory.key).all())
    return {"categories": [{"key": c.key, "label": c.label} for c in rows]}


def _moderation_info(photo) -> dict:
    """A photo's moderation_info, read back as a dict ({} when absent)."""
    try:
        info = pyjson.loads(photo.moderation_info or "{}")
    except ValueError:
        return {}
    return info if isinstance(info, dict) else {}


@app.get("/api/admin/photo-review")
def get_photo_review(actor: str = Depends(admin_actor),
                     db: Session = Depends(get_db)):
    """Traveller photos waiting for an admin, newest first: those the safety
    check held (unsure, or it could not run), and those travellers reported.
    The account id says whose a photo is; the address is never sent."""
    reasons: dict = {}
    for pid, reason, n in (
            db.query(PhotoReport.photo_id, PhotoReport.reason,
                     func.count(PhotoReport.id))
            .filter(PhotoReport.closed_at.is_(None),
                    PhotoReport.photo_id.isnot(None))
            .group_by(PhotoReport.photo_id, PhotoReport.reason).all()):
        reasons.setdefault(pid, {})[reason] = int(n)
    rows = (db.query(VisitPhoto, Place.place_name)
            .outerjoin(Place, Place.id == VisitPhoto.place_id)
            .filter(or_(VisitPhoto.moderation_status == "pending",
                        VisitPhoto.id.in_(list(reasons) or [-1])))
            .order_by(VisitPhoto.id.desc()).limit(200).all())
    out = []
    for p, place_name in rows:
        info = _moderation_info(p)
        out.append({
            "id": p.id, "place_id": p.place_id, "place_name": place_name,
            "image_url": p.image_url, "created_at": p.created_at,
            "user_id": p.user_id, "pending": p.moderation_status == "pending",
            "verdict": info.get("verdict"), "client": info.get("client"),
            "flags": info.get("flags") or [],
            "scores": info.get("scores"),
            "reports": sum(reasons.get(p.id, {}).values()),
            "report_reasons": [
                {"reason": label, "count": reasons[p.id][key]}
                for key, label in PHOTO_REPORT_REASONS.items()
                if key in reasons.get(p.id, {})],
        })
    return out


def _photo_for_review(db: Session, photo_id: int) -> VisitPhoto:
    photo = (db.query(VisitPhoto).filter(VisitPhoto.id == photo_id)
             .with_for_update().populate_existing().first())
    if photo is None:
        raise HTTPException(status_code=404, detail="Photo not found")
    return photo


def _place_name(db: Session, place_id) -> str:
    place = db.query(Place).filter(Place.id == place_id).first()
    return place.place_name if place is not None else f"place #{place_id}"


@app.post("/api/admin/photo-review/{photo_id}/approve")
def approve_reviewed_photo(photo_id: int, actor: str = Depends(require_perm("photo.moderate")),
                           db: Session = Depends(get_db)):
    """Show a held or reported photo to everyone, and close its reports as
    "kept". They stay readable, and answerable, in the reports list."""
    photo = _photo_for_review(db, photo_id)
    name = _place_name(db, photo.place_id)
    photo.moderation_status = "approved"
    _close_photo_reports(db, PhotoReport.photo_id == photo_id, "kept",
                         unlink=False)
    db.commit()
    _audit(actor, "visit_photo_approve", target=name, detail=f"photo #{photo_id}")
    return {"status": "approved", "id": photo_id}


@app.post("/api/admin/photo-review/{photo_id}/reject")
def reject_reviewed_photo(photo_id: int, actor: str = Depends(require_perm("photo.remove")),
                          db: Session = Depends(get_db)):
    """Delete a held or reported photo, the way the owner's own delete does
    (_delete_visit_photo: the file and its thumbnails are queued for deletion
    and the CDN purge)."""
    photo = _photo_for_review(db, photo_id)
    name = _place_name(db, photo.place_id)
    _delete_visit_photo(db, photo, reason="visit_photo_rejected")
    _audit(actor, "visit_photo_reject", target=name, detail=f"photo #{photo_id}",
           severity="warning")
    return {"status": "rejected", "id": photo_id}


PHOTO_REPORT_PAGE = 50
PHOTO_REPORT_REPLY_MAX = 600      # what the traveller's bell keeps of a notice


def _photo_report_row(r: PhotoReport, photo, reporter) -> dict:
    return {
        "id": r.id, "reason": r.reason,
        "reason_label": PHOTO_REPORT_REASONS.get(r.reason, r.reason),
        "created_at": r.created_at, "outcome": r.outcome,
        "photo_id": r.photo_id,
        "image_url": photo.image_url if photo is not None else None,
        "place_name": r.place_name,
        "reporter_id": r.reporter_id,
        # A name, never the address: the reply goes by the report's own id.
        "reporter_name": (reporter.user_name if reporter is not None
                          and "@" not in (reporter.user_name or "") else None),
        "reply": r.reply, "replied_at": r.replied_at,
        "settled": r.settled_at is not None,
    }


@app.get("/api/admin/photo-reports")
def get_photo_reports(needs_reply: bool = True, page: int = 1,
                      actor: str = Depends(admin_actor),
                      db: Session = Depends(get_db)):
    """Every report travellers made about a photo, newest first: those still
    to be answered (or marked as needing no answer), or all of them. Includes
    reports whose photo is gone."""
    page = max(1, page)
    q = (db.query(PhotoReport, VisitPhoto, User)
         .outerjoin(VisitPhoto, VisitPhoto.id == PhotoReport.photo_id)
         .outerjoin(User, User.id == PhotoReport.reporter_id))
    waiting = (db.query(PhotoReport)
               .filter(PhotoReport.settled_at.is_(None)).count())
    if needs_reply:
        q = q.filter(PhotoReport.settled_at.is_(None))
    total = waiting if needs_reply else db.query(PhotoReport).count()
    rows = (q.order_by(PhotoReport.id.desc())
            .offset((page - 1) * PHOTO_REPORT_PAGE).limit(PHOTO_REPORT_PAGE).all())
    return {"reports": [_photo_report_row(*row) for row in rows],
            "total": total, "waiting": waiting, "page": page,
            "page_size": PHOTO_REPORT_PAGE}


@app.post("/api/admin/photo-reports/{report_id}/settle")
def settle_photo_report(report_id: int, actor: str = Depends(require_perm("case.manage")),
                        db: Session = Depends(get_db)):
    """Take a report off the waiting list without answering it. Nobody is
    told, and it can still be answered later from the full list."""
    report = (db.query(PhotoReport).filter(PhotoReport.id == report_id)
              .with_for_update().populate_existing().first())
    if report is None:
        raise HTTPException(status_code=404, detail="Report not found")
    if report.settled_at is None:
        report.settled_at = datetime.utcnow().isoformat()
        place = report.place_name
        db.commit()
        _audit(actor, "photo_report_settled", target=place,
               detail=f"report #{report_id}")
    return {"status": "settled", "id": report_id}


class PhotoReportReplySchema(BaseModel):
    text: str


@app.post("/api/admin/photo-reports/{report_id}/reply")
def reply_to_photo_report(report_id: int, data: PhotoReportReplySchema,
                          actor: str = Depends(require_perm("case.message")),
                          db: Session = Depends(get_db)):
    """Answer the traveller who made a report, once. It reaches them as a
    notice from the GoYo team: pinned in their bell until they clear it, and
    a push that says there is a reply without showing it, because a lock
    screen is no place for what a report was about."""
    text_ = sanitize_text(data.text).strip()
    if not text_:
        raise HTTPException(status_code=400, detail="Reply is empty")
    if len(text_) > PHOTO_REPORT_REPLY_MAX:
        # Refused, not cut: the traveller would read half a sentence.
        raise HTTPException(
            status_code=400,
            detail=f"Keep the reply under {PHOTO_REPORT_REPLY_MAX} characters")
    # Locked, so two admins answering at once cannot both send one.
    report = (db.query(PhotoReport).filter(PhotoReport.id == report_id)
              .with_for_update().populate_existing().first())
    reporter = (db.query(User).filter(User.id == report.reporter_id).first()
                if report is not None else None)
    if report is None or reporter is None:
        raise HTTPException(status_code=404, detail="Report not found")
    if report.reply is not None:
        raise HTTPException(status_code=409,
                            detail="This report has already been answered")
    # The bell is the only place a reply can be read, so one that cannot get
    # there is refused: an admin must not believe someone was told.
    if reporter.status != "Active":
        raise HTTPException(
            status_code=409,
            detail="This account isn't active, so a reply can't reach it")
    if reporter.notif_in_app is False:
        raise HTTPException(
            status_code=409,
            detail="This traveller has turned off in-app notifications, so a "
                   "reply can't reach them")
    _admin_budget("admin_notice", actor, ADMIN_NOTICE_BUDGET,
                  ADMIN_NOTICE_WINDOW_S,
                  "Too many notices in the last hour — try again later")
    title = "About the photo you reported"
    report.reply = text_
    report.replied_at = report.settled_at = datetime.utcnow().isoformat()
    # type "admin", which every app version already shows; `kind` lets newer
    # ones show the whole reply instead of two lines of it.
    db.add(ConnectNotification(
        user_email=reporter.email, type="admin", created_at=_now_str(),
        seen=False, pinned=True,
        payload=pyjson.dumps({"title": title, "body": text_,
                              "kind": "photo_report_reply"})))
    place = report.place_name
    address, replied_at = reporter.email, report.replied_at
    db.commit()
    _push_to_devices(db, [address], "admin",
                     {"title": title, "body": "Open GoYo to read our reply."})
    _audit(actor, "photo_report_reply", target=place,
           detail=f"report #{report_id}")
    return {"status": "sent", "id": report_id, "reply": text_,
            "replied_at": replied_at}

@app.get("/api/app/places/{place_id}/hours")
def get_place_week_hours(place_id: int, request: Request, db: Session = Depends(get_db)):
    """The spot card's week of opening hours, Monday first.

    Each day comes from itinerary.hours.resolve_week, the rule the planner
    uses too: the day's own place_hours row, else the place's usual
    opening/closing time, else "unlisted". Visible for approved spots, and a
    pending one only to whoever submitted it (the bearer token proves who
    is asking); anything else is a 404, like a spot that does not exist.
    """
    place = db.query(Place).filter(Place.id == place_id).first()
    if not _place_visible(place, _bearer_key(request, strict=False)):
        raise HTTPException(status_code=404, detail="Not found")
    rows = [{"weekday": h.weekday, "opens": h.opens, "closes": h.closes, "closed": bool(h.closed)}
            for h in db.query(PlaceHours).filter(PlaceHours.place_id == place_id).all()]
    return {
        "days": itinerary_resolve_week(rows, place.opening_time, place.closing_time,
                                       bool(place.is_24_hours)),
        "last_admission_minutes": place.last_admission_minutes,
    }

@app.get("/api/app/places/{place_id}/trailheads")
def get_place_trailheads(place_id: int, request: Request, db: Session = Depends(get_db)):
    """The spot card's Trailhead section: recommended trailhead first, then
    by the admin's order, each with its routes (primary first) as
    `[[lat, lon]]` lines. Visibility is _place_visible: approved spots for
    everyone, a pending one only for its submitter, else 404.

    An empty list when the spot has trailheads switched off, rows or not:
    the switch is how an admin hides them without deleting their work.
    """
    place = db.query(Place).filter(Place.id == place_id).first()
    if not _place_visible(place, _bearer_key(request, strict=False)):
        raise HTTPException(status_code=404, detail="Not found")
    if not place.trailheads_enabled:
        return {"trailheads": []}
    ths = (db.query(Trailhead).filter(Trailhead.place_id == place_id)
           .order_by(Trailhead.sort_order, Trailhead.id).all())
    ths.sort(key=lambda t: not t.is_recommended)   # stable: keeps the order within each
    routes = _routes_by_trailhead(db, [t.id for t in ths])
    return {"trailheads": [
        _trailhead_out(t, sorted(routes.get(t.id, []), key=lambda r: not r.is_primary))
        for t in ths]}

# User Saved Places Endpoints
@app.get("/api/app/users/{email}/saved-places", response_model=List[int])
def get_saved_places(email: str, request: Request, db: Session = Depends(get_db)):
    uid = _caller_account(request, db, email).id
    saved = db.query(SavedPlace).filter(SavedPlace.user_id == uid).all()
    return [s.place_id for s in saved]

@app.post("/api/app/users/{email}/saved-places/{place_id}")
def save_user_place(email: str, place_id: int, request: Request,
                    db: Session = Depends(get_db)):
    me = _caller_account(request, db, email)
    uid = me.id
    # The spot first: a spot that does not exist, or that this caller cannot
    # see, is not saved and teaches nothing -- a 404 like the spot card's own.
    place = db.query(Place).filter(Place.id == place_id).first()
    if not _place_visible(place, (me.email or "").strip().lower()):
        raise HTTPException(status_code=404, detail="Place not found")
    dimensions = {c.name: 1.0 for c in place.categories}
    existing = db.query(SavedPlace).filter(SavedPlace.user_id == uid, SavedPlace.place_id == place_id).first()
    if existing:
        return {"status": "already_saved"}
    db_saved = SavedPlace(user_email=email, place_id=place_id, **_owned(uid))
    db.add(db_saved)
    try:
        db.commit()
    except IntegrityError:
        db.rollback()
        # The spot was deleted since the look-up above
        # (saved_places_place_id_fkey); otherwise a second tap won the race
        # (ux_saved_places_owner, or _user_place_uc on the address).
        if db.query(Place.id).filter(Place.id == place_id).first() is None:
            raise HTTPException(status_code=404, detail="Place not found")
        return {"status": "already_saved"}
    # Saving a spot card is a smaller, narrower "yes" than saving a whole
    # trip -- it says something about this place, not about a kind of day --
    # so it teaches at a fraction of the weight.
    record_behaviour(
        db, me.email, "place_saved",
        weight=preferences.SAVED_PLACE_WEIGHT, place_id=place_id,
        dimensions=dimensions,
    )
    return {"status": "saved"}

@app.delete("/api/app/users/{email}/saved-places/clear")
def clear_user_saved_places(email: str, request: Request,
                            db: Session = Depends(get_db)):
    uid = _caller_account(request, db, email).id
    db.query(SavedPlace).filter(SavedPlace.user_id == uid).delete()
    db.commit()
    return {"status": "cleared"}

@app.delete("/api/app/users/{email}/saved-places/{place_id}")
def unsave_user_place(email: str, place_id: int, request: Request,
                      db: Session = Depends(get_db)):
    uid = _caller_account(request, db, email).id
    db_saved = db.query(SavedPlace).filter(SavedPlace.user_id == uid, SavedPlace.place_id == place_id).first()
    if db_saved:
        db.delete(db_saved)
        db.commit()
        return {"status": "unsaved"}
    return {"status": "not_found"}

class TelemetryEventSchema(BaseModel):
    kind: str
    name: str = ""
    message: str = ""
    stack: str = ""
    context: str = ""
    ms: Optional[int] = None
    status: Optional[int] = None
    error: str = ""
    at: str = ""

class TelemetryBatchSchema(BaseModel):
    install_id: str = ""
    app_version: str = ""
    platform: str = ""
    os_version: str = ""
    device_model: str = ""
    debug: bool = False
    events: List[TelemetryEventSchema] = []

TELEMETRY_MAX_BATCH = 200

def redact_telemetry_text(value: str) -> str:
    """Strip addresses out of a telemetry field, server-side.

    The client templates paths before sending, but an early build checked for a
    literal "@" and so walked straight past the percent-encoded form —
    `/api/app/users/ada%40example.com/itineraries` reached the database intact.
    That client is fixed, but copies of it are installed and will keep sending
    the old shape for as long as people delay updating, so the boundary that
    can actually stop it today is this one.

    Deliberately blunt: telemetry has no business holding an address in any
    field, so anything shaped like one is replaced wherever it appears.
    """
    if not value:
        return value
    # Handles ada@example.com, ada%40example.com and %2540 double-encoding.
    return re.sub(
        r"[A-Za-z0-9._+-]+(?:@|%40|%2540)[A-Za-z0-9.-]+\.[A-Za-z]{2,}",
        "{email}", value, flags=re.IGNORECASE)

def redact_contact_details(value: str) -> str:
    """Addresses and phone numbers out of free text a person wrote.

    Emails go the way redact_telemetry_text sends them. A phone number is a
    run of 9+ digits with the usual separators -- nine, so that dates
    (2026-09-24) and build numbers (1.0.0+39) survive.
    """
    value = redact_telemetry_text(value)
    if not value:
        return value
    def _phone(m):
        digits = sum(c.isdigit() for c in m.group(0))
        return "{phone}" if digits >= 9 else m.group(0)
    return re.sub(r"\+?\d[\d\s().-]{6,}\d", _phone, value)

_TELEMETRY_HITS: dict = {}          # ip -> [timestamps]
_TELEMETRY_LIMIT = 30               # batches per window per IP
_TELEMETRY_WINDOW_S = 60.0
# What the database is asked to HOLD, not just how often it is asked. A batch is up to
# 200 events of up to ~5 KB each, so one address at its limit could write about 30 MB
# a minute, and an address is cheap to change. So: a budget of stored bytes per hour
# across every address. A row counts its text plus _TELEMETRY_ROW_OVERHEAD for the
# other columns and their indexes. The busiest hour production has seen comes to about
# 70 KB by this measure; 2 MB is thirty times that. Telemetry is lossy by design (the
# app drops a batch the server refuses), so running out costs reports and nothing else.
_TELEMETRY_BUDGET_BYTES = 2 * 1024 * 1024
_TELEMETRY_BUDGET_WINDOW_S = 3600.0
_TELEMETRY_ROW_OVERHEAD = 200

@app.post("/api/app/telemetry")
def ingest_telemetry(batch: TelemetryBatchSchema, request: Request,
                     db: Session = Depends(get_db)):
    """Crash and performance reports from the app.

    Unauthenticated on purpose: crashes matter most when they happen to a
    signed-out user, or before sign-in finishes, and requiring a token would
    lose exactly the reports worth having. Nothing here is tied to an account,
    so there is no ownership to prove. It stays anonymous but is rate-limited
    per IP (plus the batch cap and 90-day sweep below) so it can't be flooded.
    """
    ip = _ip_bucket(request.client.host if request.client else None)
    if _ip_rate_limited(_TELEMETRY_HITS, ip, _TELEMETRY_LIMIT, _TELEMETRY_WINDOW_S):
        raise HTTPException(status_code=429, detail="Slow down")
    if not batch.events:
        return {"status": "ok", "accepted": 0}
    now = datetime.now().isoformat()
    rows = []
    for e in batch.events[:TELEMETRY_MAX_BATCH]:
        # "signin" is deliberately separate from "error": a failed sign-in is
        # usually a configuration problem on our side, and burying it among
        # crashes is how it goes unnoticed.
        if e.kind not in ("error", "metric", "api", "signin"):
            continue
        rows.append(TelemetryEvent(
            install_id=sanitize_text(batch.install_id).strip()[:64],
            app_version=sanitize_text(batch.app_version).strip()[:20],
            platform=sanitize_text(batch.platform).strip()[:20],
            os_version=sanitize_text(batch.os_version).strip()[:40],
            device_model=sanitize_text(batch.device_model).strip()[:60],
            debug=bool(batch.debug),
            kind=e.kind,
            # Redacted here as well as on the device: older installs still send
            # percent-encoded addresses (see redact_telemetry_text).
            name=redact_telemetry_text(sanitize_text(e.name).strip())[:200],
            message=redact_telemetry_text(
                sanitize_text(e.message).strip())[:500] or None,
            stack=redact_telemetry_text(
                sanitize_text(e.stack).strip())[:4000] or None,
            context=redact_telemetry_text(
                sanitize_text(e.context or e.error).strip())[:200] or None,
            duration_ms=e.ms,
            status_code=e.status,
            occurred_at=sanitize_text(e.at).strip()[:40] or now,
            created_at=now,
        ))
    # Priced before anything is stored: a batch that does not fit what is left of the
    # hour's budget is refused whole, and takes nothing from it.
    cost = sum(len(r.name or "") + len(r.message or "") + len(r.stack or "")
               + len(r.context or "") + _TELEMETRY_ROW_OVERHEAD for r in rows)
    if not _spend_budget("telemetry_bytes", cost, _TELEMETRY_BUDGET_BYTES,
                         _TELEMETRY_BUDGET_WINDOW_S):
        raise HTTPException(status_code=429, detail="Slow down")
    db.add_all(rows)
    db.commit()
    return {"status": "ok", "accepted": len(rows)}

@app.get("/api/app/categories", response_model=List[CategorySchema])
def get_categories(response: Response, db: Session = Depends(get_db)):
    # Categories rarely change — let app clients keep them for 5 minutes.
    response.headers["Cache-Control"] = "public, max-age=300"
    return db.query(Category).all()

@app.get("/api/admin/categories", response_model=List[CategorySchema])
def get_admin_categories(response: Response, db: Session = Depends(get_db)):
    # The admin panel must always see the current list (it edits it), so no
    # caching here — unlike the public /api/app/categories endpoint.
    response.headers["Cache-Control"] = "no-store"
    return db.query(Category).order_by(Category.id).all()

class CategoryUpdateSchema(BaseModel):
    name: Optional[str] = None
    icon_name: Optional[str] = None
    default_spending_minutes: Optional[int] = None
    points: Optional[int] = None

class CategoryCreateSchema(BaseModel):
    name: str
    icon_name: Optional[str] = None
    default_spending_minutes: int = 60
    points: int = 10

def _clean_category_name(raw: str) -> str:
    name = sanitize_text(raw or "").strip()
    if not (1 <= len(name) <= 40):
        raise HTTPException(status_code=400, detail="Category name must be 1–40 characters")
    return name

@app.post("/api/admin/categories", response_model=CategorySchema)
def create_category(data: CategoryCreateSchema,
                    actor: str = Depends(admin_actor),
                    db: Session = Depends(get_db)):
    name = _clean_category_name(data.name)
    if db.query(Category).filter(func.lower(Category.name) == name.lower()).first():
        raise HTTPException(status_code=400, detail="A category with that name already exists")
    if data.points < 0 or data.default_spending_minutes < 0:
        raise HTTPException(status_code=400, detail="Points and minutes cannot be negative")
    icon = sanitize_text(data.icon_name or "").strip() or name.lower().replace(" ", "_")
    cat = Category(name=name, icon_name=icon,
                   default_spending_minutes=data.default_spending_minutes,
                   points=data.points)
    db.add(cat)
    db.commit()
    db.refresh(cat)
    _invalidate_places_cache()
    _audit(actor, "category_create", target=name)
    return cat

@app.put("/api/admin/categories/{category_id}", response_model=CategorySchema)
def update_category(category_id: int, data: CategoryUpdateSchema,
                    actor: str = Depends(admin_actor),
                    db: Session = Depends(get_db)):
    cat = db.query(Category).filter(Category.id == category_id).first()
    if not cat:
        raise HTTPException(status_code=404, detail="Category not found")
    if data.name is not None:
        new_name = _clean_category_name(data.name)
        clash = (db.query(Category)
                 .filter(func.lower(Category.name) == new_name.lower(),
                         Category.id != category_id).first())
        if clash:
            raise HTTPException(status_code=400, detail="Another category already uses that name")
        cat.name = new_name
    if data.icon_name is not None:
        cat.icon_name = sanitize_text(data.icon_name).strip() or cat.icon_name
    if data.default_spending_minutes is not None:
        if data.default_spending_minutes < 0:
            raise HTTPException(status_code=400, detail="Minutes cannot be negative")
        cat.default_spending_minutes = data.default_spending_minutes
    if data.points is not None:
        if data.points < 0:
            raise HTTPException(status_code=400, detail="Points cannot be negative")
        cat.points = data.points
    db.commit()
    db.refresh(cat)
    _invalidate_places_cache()   # categories are embedded in place payloads
    _audit(actor, "category_update", target=cat.name)
    return cat

@app.delete("/api/admin/categories/{category_id}")
def delete_category(category_id: int, actor: str = Depends(admin_actor),
                    db: Session = Depends(get_db)):
    cat = db.query(Category).filter(Category.id == category_id).first()
    if not cat:
        raise HTTPException(status_code=404, detail="Category not found")
    # Unlink from every place first (SQLite has no cascade on the M2M table),
    # so no place is left pointing at a category that no longer exists.
    used_by = db.execute(
        text("SELECT COUNT(*) FROM place_categories WHERE category_id=:cid"),
        {"cid": category_id}).scalar() or 0
    db.execute(text("DELETE FROM place_categories WHERE category_id=:cid"),
               {"cid": category_id})
    name = cat.name
    db.delete(cat)
    db.commit()
    _invalidate_places_cache()
    _audit(actor, "category_delete", target=name,
           detail=f"unlinked from {used_by} place(s)", severity="warning")
    return {"status": "success", "unlinked_places": used_by}

@app.get("/api/admin/places", response_model=List[AdminPlaceSchema])
def get_admin_places(db: Session = Depends(get_db)):
    return db.query(Place).options(selectinload(Place.categories)).all()

_PLACE_FIELDS = (
    ("place_name", "name", _or_none), ("latitude", "lat", _or_none),
    ("longitude", "lon", _or_none), ("image_url", "image", _or_none),
    ("description", "description", None), ("is_paid", "paid", _yes_no),
    ("is_24_hours", "24 hours", _yes_no), ("opening_time", "opens", _or_none),
    ("closing_time", "closes", _or_none),
    ("seed_rating", "seed rating", _or_none),
    ("seed_count", "seed count", _or_none),
    ("categories", "categories", _or_none),
    ("created_by", "contributor", _or_none),
    ("trailheads_enabled", "trailheads", _yes_no))

def _place_snapshot(p: Place) -> dict:
    """What an admin edit can change, as comparable values. Categories are
    sorted names, so re-picking the same set in another order is no change."""
    snap = {k: getattr(p, k) for k, _l, _r in _PLACE_FIELDS if k != "categories"}
    snap["categories"] = ", ".join(sorted(c.name for c in p.categories)) or None
    return snap

def _place_detail(p: Place) -> str:
    """`#id · lat, lon · <image>` for a spot created or deleted."""
    return f"#{p.id} · {p.latitude}, {p.longitude} · {p.image_url or 'no image'}"

@app.post("/api/admin/places", response_model=AdminPlaceSchema)
def create_admin_place(place: PlaceCreateSchema,
                       actor: str = Depends(admin_actor),
                       db: Session = Depends(get_db)):
    place.latitude = round(place.latitude, COORD_DP)
    place.longitude = round(place.longitude, COORD_DP)
    
    existing = (db.query(Place)
                  .filter(Place.latitude.between(place.latitude - PLACE_DUPLICATE_DEG,
                                                 place.latitude + PLACE_DUPLICATE_DEG),
                          Place.longitude.between(place.longitude - PLACE_DUPLICATE_DEG,
                                                  place.longitude + PLACE_DUPLICATE_DEG))
                  .first())
    if existing:
        raise HTTPException(status_code=400, detail="Location already exists")
        
    # rating / num_ratings are derived (seed blended with real ratings)
    db_place = Place(**place.model_dump(exclude={"category_ids", "rating", "num_ratings",
                                                 "trailheads_enabled"}),
                     trailheads_enabled=bool(place.trailheads_enabled))
    if place.category_ids:
        db_place.categories = db.query(Category).filter(Category.id.in_(place.category_ids)).all()
    db.add(db_place)
    db.commit()
    db.refresh(db_place)
    recalc_place_rating(db, db_place)   # reflect the seed immediately
    db.commit()
    _invalidate_places_cache()
    _audit(actor, "place_create", target=db_place.place_name,
           detail=_place_detail(db_place))
    return db_place

@app.put("/api/admin/places/{place_id}", response_model=AdminPlaceSchema)
def update_admin_place(place_id: int, place: PlaceCreateSchema,
                       actor: str = Depends(admin_actor),
                       db: Session = Depends(get_db)):
    db_place = db.query(Place).filter(Place.id == place_id).first()
    if not db_place:
        raise HTTPException(status_code=404, detail="Not found")
    
    place.latitude = round(place.latitude, COORD_DP)
    place.longitude = round(place.longitude, COORD_DP)

    before = _place_snapshot(db_place)
    old_img = before["image_url"]
    # rating / num_ratings are derived (seed blended with real ratings).
    # Only what the request sent is written. Writing every schema field
    # rebuilt the row from defaults: the dashboard never sends created_by, the
    # contributor's credit (Connect contributions, the rejection notice), so
    # every admin edit wiped it, and an omitted category_ids ([]) would clear
    # the categories. Explicit nulls still count as sent, and the hours/seed
    # validator always sets its four fields, so those behave as before.
    for k, v in place.model_dump(exclude={"category_ids", "rating", "num_ratings"},
                                 exclude_unset=True).items():
        if k == "trailheads_enabled" and v is None:
            continue   # a switch is on or off; null would read as neither
        setattr(db_place, k, v)
    if "category_ids" in place.model_fields_set and place.category_ids is not None:
        db_place.categories = db.query(Category).filter(Category.id.in_(place.category_ids)).all()
    recalc_place_rating(db, db_place)   # re-blend seed with any real ratings
    db.commit()
    db.refresh(db_place)
    if old_img and old_img != db_place.image_url:
        release_upload(old_img)   # unless a highlight still shows it
    _invalidate_places_cache()
    _audit(actor, "place_update", target=db_place.place_name,
           detail=_audit_changes(db_place.id, before,
                                 _place_snapshot(db_place), _PLACE_FIELDS))
    return db_place

@app.delete("/api/admin/places/{place_id}")
def delete_admin_place(place_id: int, actor: str = Depends(admin_actor),
                       db: Session = Depends(get_db)):
    db_place = db.query(Place).filter(Place.id == place_id).first()
    if not db_place:
        raise HTTPException(status_code=404, detail="Not found")
    old_img = db_place.image_url
    name, detail = db_place.place_name, _place_detail(db_place)
    # SQLite doesn't enforce FK cascades by default; clean up ratings + the
    # place's own image and any traveller visit photos of it.
    n_ratings = db.query(PlaceRating).filter(PlaceRating.place_id == place_id).delete()
    # Postgres cascades the spot's saved rows itself; SQLite does not, and a
    # left-over bookmark would attach to the next spot given this id.
    (db.query(SavedPlace).filter(SavedPlace.place_id == place_id)
     .delete(synchronize_session=False))
    # Postgres nulls the spot's highlight links itself (ON DELETE SET NULL);
    # SQLite does not, so do it here for both, and name them in the trail: a
    # highlight losing its spot is a Home change this delete caused.
    unlinked = [h for (h,) in
                db.query(Highlight.id).filter(Highlight.place_id == place_id)]
    if unlinked:
        (db.query(Highlight).filter(Highlight.place_id == place_id)
         .update({Highlight.place_id: None}, synchronize_session=False))
    visit_imgs = [vp.image_url for vp in
                  db.query(VisitPhoto).filter(VisitPhoto.place_id == place_id).all()]
    _close_photo_reports(db, PhotoReport.photo_id.in_(
        select(VisitPhoto.id).where(VisitPhoto.place_id == place_id)), "removed")
    (db.query(PhotoReport).filter(PhotoReport.place_id == place_id)
     .update({PhotoReport.place_id: None}, synchronize_session=False))
    db.query(VisitPhoto).filter(VisitPhoto.place_id == place_id).delete()
    # Postgres cascades these itself; SQLite does not, and a left-over
    # trailhead would attach to the next spot that is given this id.
    th_ids = [i for (i,) in db.query(Trailhead.id).filter(Trailhead.place_id == place_id)]
    if th_ids:
        (db.query(HikingRoute).filter(HikingRoute.trailhead_id.in_(th_ids))
         .delete(synchronize_session=False))
        (db.query(Trailhead).filter(Trailhead.place_id == place_id)
         .delete(synchronize_session=False))
    db.delete(db_place)
    db.commit()
    release_upload(old_img)
    for _img in visit_imgs:
        release_upload(_img)
    _invalidate_places_cache()
    _audit(actor, "place_delete", target=name,
           detail=f"{detail} · {len(visit_imgs)} visit photo(s) · "
                  f"{n_ratings} rating(s)"
                  + (" · unlinked highlight(s) "
                     + ", ".join(f"#{i}" for i in unlinked) if unlinked else ""),
           severity="warning")
    return {"status": "success"}

@app.get("/api/admin/places/{place_id}/photos")
def get_admin_visit_photos(place_id: int, actor: str = Depends(admin_actor),
                           db: Session = Depends(get_db)):
    """Every traveller photo on a spot, newest first, for moderation -- on a
    pending or rejected spot too. The account id says whose it is; the
    address is never sent."""
    if not db.query(Place.id).filter(Place.id == place_id).first():
        raise HTTPException(status_code=404, detail="Not found")
    rows = (db.query(VisitPhoto).filter(VisitPhoto.place_id == place_id)
            .order_by(VisitPhoto.id.desc()).all())
    return [{"id": p.id, "image_url": p.image_url, "created_at": p.created_at,
             "user_id": p.user_id} for p in rows]

@app.delete("/api/admin/places/{place_id}/photos/{photo_id}")
def delete_admin_visit_photo(place_id: int, photo_id: int,
                             actor: str = Depends(admin_actor),
                             db: Session = Depends(get_db)):
    """Remove one traveller's photo from a spot, the way its owner's own
    delete does (_delete_visit_photo). A photo at another spot is a 404."""
    photo = (db.query(VisitPhoto)
             .filter(VisitPhoto.id == photo_id, VisitPhoto.place_id == place_id)
             .with_for_update().populate_existing().first())
    if photo is None:
        raise HTTPException(status_code=404, detail="Photo not found")
    place = db.query(Place).filter(Place.id == place_id).first()
    name = place.place_name if place is not None else f"place #{place_id}"
    _delete_visit_photo(db, photo, reason="visit_photo_deleted")
    # The trail names the spot and the photo, never whose it was: the
    # traveller's address stays out of the audit log.
    _audit(actor, "visit_photo_delete", target=name,
           detail=f"photo #{photo_id}", severity="warning")
    return {"status": "deleted", "id": photo_id}

class PlaceReviewSchema(BaseModel):
    status: str  # approved | rejected | pending
    rejection_reason: Optional[str] = None

@app.put("/api/admin/places/{place_id}/status", response_model=AdminPlaceSchema)
def review_admin_place(place_id: int, data: PlaceReviewSchema,
                       actor: str = Depends(admin_actor),
                       db: Session = Depends(get_db)):
    """Review decision for a user-submitted place. Approving makes it
    public; rejecting hides it everywhere and voids any completion points
    earned while it was pending (user_progress skips rejected places)."""
    if data.status not in ("approved", "rejected", "pending"):
        raise HTTPException(status_code=400, detail="status must be approved, rejected or pending")
    db_place = db.query(Place).filter(Place.id == place_id).first()
    if not db_place:
        raise HTTPException(status_code=404, detail="Not found")
    db_place.status = data.status
    if data.status == "rejected":
        db_place.rejection_reason = data.rejection_reason
        if db_place.created_by:
            reason_text = data.rejection_reason or "No reason provided."
            payload_str = pyjson.dumps({
                "place_name": db_place.place_name,
                "reason": reason_text
            })
            db.add(ConnectNotification(
                user_email=db_place.created_by,
                type="place_rejected",
                payload=payload_str,
                created_at=_now_str()
            ))
            db.commit()
            _push_to_devices(db, [db_place.created_by], "place_rejected",
                             {"place_name": db_place.place_name})
            
            # Send live WS push if online
            _connect_ws.push(db_place.created_by, {
                "type": "place_rejected",
                "place_name": db_place.place_name,
                "reason": reason_text
            })
    else:
        db_place.rejection_reason = None

    db.commit()
    db.refresh(db_place)
    _invalidate_places_cache()   # approval/rejection changes the public list
    _audit(actor, f"place_{data.status}", target=db_place.place_name,
           detail=data.rejection_reason if data.status == "rejected" else None)
    return db_place

_HHMM_RE = re.compile(r"^([01][0-9]|2[0-3]):[0-5][0-9]$")

def _clean_hhmm(value: Optional[str]) -> Optional[str]:
    v = (value or "").strip()
    return v or None

def _validate_place_hours_update(data: PlaceHoursUpdateSchema) -> None:
    """Raise 400 with a clear message for anything the admin hours editor
    must not be allowed to save. Deliberately NOT rejected here: `closes`
    <= `opens` (an overnight window, e.g. a bar open 22:00-02:00) -- that
    is a legitimate crossing-midnight window, not a data-entry mistake, so
    don't "fix" it into a same-day-only check."""
    if data.last_admission_minutes is not None:
        if data.last_admission_minutes < 0 or data.last_admission_minutes > 1440:
            raise HTTPException(status_code=400,
                detail="last_admission_minutes must be between 0 and 1440 (a full day)")
    seen_weekdays = set()
    for entry in data.hours:
        if entry.weekday < 0 or entry.weekday > 6:
            raise HTTPException(status_code=400,
                detail=f"weekday must be 0-6, got {entry.weekday}")
        if entry.weekday in seen_weekdays:
            raise HTTPException(status_code=400,
                detail=f"weekday {entry.weekday} was submitted more than once")
        seen_weekdays.add(entry.weekday)
        entry.opens = _clean_hhmm(entry.opens)
        entry.closes = _clean_hhmm(entry.closes)
        for label, value in (("opens", entry.opens), ("closes", entry.closes)):
            if value is not None and not _HHMM_RE.match(value):
                raise HTTPException(status_code=400,
                    detail=f"{label} must be HH:MM (00-23:00-59), got {value!r}")
        if not entry.closed and (bool(entry.opens) != bool(entry.closes)):
            raise HTTPException(status_code=400,
                detail=f"weekday {entry.weekday}: opens and closes must both be set "
                        "for an open day (half a window isn't a window)")

def _place_hours_response(place_id: int, db: Session) -> PlaceHoursSchema:
    """Shared by GET and PUT: always seven weekdays -- a weekday with no
    PlaceHours row comes back as an empty entry (opens/closes null,
    closed false) rather than being omitted, so the editor always has a
    full week to render."""
    db_place = db.query(Place).filter(Place.id == place_id).first()
    rows = {r.weekday: r for r in
            db.query(PlaceHours).filter(PlaceHours.place_id == place_id).all()}
    hours = [
        PlaceHourEntrySchema(
            weekday=wd,
            opens=rows[wd].opens if wd in rows else None,
            closes=rows[wd].closes if wd in rows else None,
            closed=rows[wd].closed if wd in rows else False,
        )
        for wd in range(7)
    ]
    return PlaceHoursSchema(
        last_admission_minutes=db_place.last_admission_minutes if db_place else None,
        hours=hours)

@app.get("/api/admin/places/{place_id}/hours", response_model=PlaceHoursSchema)
def get_admin_place_hours(place_id: int, db: Session = Depends(get_db)):
    """Per-weekday hours for the admin editor -- see PlaceHours for the
    underlying table. Nothing else reads this yet."""
    if not db.query(Place).filter(Place.id == place_id).first():
        raise HTTPException(status_code=404, detail="Not found")
    return _place_hours_response(place_id, db)

@app.put("/api/admin/places/{place_id}/hours", response_model=PlaceHoursSchema)
def update_admin_place_hours(place_id: int, data: PlaceHoursUpdateSchema,
                             actor: str = Depends(admin_actor),
                             db: Session = Depends(get_db)):
    """Replaces this place's per-weekday hours outright -- the editor
    always submits the full week it has, not a diff. Legacy
    opening_time/closing_time/is_24_hours are untouched; this table only
    overrides days it has a row for (see PlaceHours)."""
    db_place = db.query(Place).filter(Place.id == place_id).first()
    if not db_place:
        raise HTTPException(status_code=404, detail="Not found")
    _validate_place_hours_update(data)
    db_place.last_admission_minutes = data.last_admission_minutes
    db.query(PlaceHours).filter(PlaceHours.place_id == place_id).delete()
    for entry in data.hours:
        # A day marked closed means closed, full stop -- never persist
        # whatever opens/closes a client sent alongside that flag. The admin
        # editor already nulls them client-side, but nothing here requires
        # every caller to; without this a row meant to say "no window today"
        # could keep stale, misleading times.
        opens = None if entry.closed else entry.opens
        closes = None if entry.closed else entry.closes
        db.add(PlaceHours(place_id=place_id, weekday=entry.weekday,
                          opens=opens, closes=closes,
                          closed=entry.closed))
    db.commit()
    _audit(actor, "place_hours_update", target=db_place.place_name)
    return _place_hours_response(place_id, db)

# ── Admin: trailheads ────────────────────────────────────────────────────────
# None of these routes writes places.latitude/longitude: the spot's coordinate
# stays its summit and its check-in point (test_trailheads_api pins it).

_TRAILHEAD_FIELDS = (
    ("name", "name", _or_none), ("description", "description", None),
    ("latitude", "lat", _or_none), ("longitude", "lon", _or_none),
    ("is_recommended", "recommended", _yes_no))

def _trailhead_snapshot(th) -> dict:
    return {k: getattr(th, k) for k, _l, _r in _TRAILHEAD_FIELDS}

def _trailhead_or_404(db: Session, trailhead_id: int):
    th = db.query(Trailhead).filter(Trailhead.id == trailhead_id).first()
    if not th:
        raise HTTPException(status_code=404, detail="Not found")
    return th

def _routes_by_trailhead(db: Session, trailhead_ids) -> dict:
    """{trailhead id: [routes by sort_order, then id]}, in one query."""
    out: dict = {}
    if not trailhead_ids:
        return out
    for r in (db.query(HikingRoute)
              .filter(HikingRoute.trailhead_id.in_(list(trailhead_ids)))
              .order_by(HikingRoute.sort_order, HikingRoute.id)):
        out.setdefault(r.trailhead_id, []).append(r)
    return out

def _admin_trailhead_out(db: Session, th) -> dict:
    return _trailhead_out(th, _routes_by_trailhead(db, [th.id]).get(th.id, []),
                          with_path_ele=True)

def _place_name(db: Session, place_id) -> Optional[str]:
    p = db.query(Place.place_name).filter(Place.id == place_id).first()
    return p[0] if p else None

@app.get("/api/admin/places/{place_id}/trailheads")
def get_admin_trailheads(place_id: int, db: Session = Depends(get_db)):
    if not db.query(Place.id).filter(Place.id == place_id).first():
        raise HTTPException(status_code=404, detail="Not found")
    ths = (db.query(Trailhead).filter(Trailhead.place_id == place_id)
           .order_by(Trailhead.sort_order, Trailhead.id).all())
    routes = _routes_by_trailhead(db, [t.id for t in ths])
    return [_trailhead_out(t, routes.get(t.id, []), with_path_ele=True) for t in ths]

@app.post("/api/admin/places/{place_id}/trailheads")
def create_admin_trailhead(place_id: int, data: TrailheadIn,
                           actor: str = Depends(admin_actor),
                           db: Session = Depends(get_db)):
    place_name = _place_name(db, place_id)
    if place_name is None:
        raise HTTPException(status_code=404, detail="Not found")
    siblings = db.query(Trailhead).filter(Trailhead.place_id == place_id).all()
    # The first trailhead is the recommended one, so a spot with trailheads
    # always has one to show first; asking for it moves it from the others.
    recommended = data.is_recommended or not any(t.is_recommended for t in siblings)
    if recommended:
        for t in siblings:
            t.is_recommended = False
    now = datetime.utcnow().isoformat()
    th = Trailhead(place_id=place_id, name=data.name, description=data.description,
                   latitude=round(data.latitude, COORD_DP),
                   longitude=round(data.longitude, COORD_DP),
                   is_recommended=recommended,
                   sort_order=max((t.sort_order or 0 for t in siblings), default=-1) + 1,
                   created_at=now, updated_at=now)
    db.add(th)
    db.commit()   # one transaction: the old recommendation never outlives the new
    db.refresh(th)
    _audit(actor, "trailhead_create", target=place_name,
           detail=f"#{th.id} · {th.name} · {th.latitude}, {th.longitude}")
    return _trailhead_out(th, [], with_path_ele=True)

@app.put("/api/admin/trailheads/{trailhead_id}")
def update_admin_trailhead(trailhead_id: int, data: TrailheadUpdate,
                           actor: str = Depends(admin_actor),
                           db: Session = Depends(get_db)):
    th = _trailhead_or_404(db, trailhead_id)
    before = _trailhead_snapshot(th)
    # Only what was sent. A null clears the optional description and is
    # skipped for everything else, which has no "empty" value.
    changes = {k: v for k, v in data.model_dump(exclude_unset=True).items()
               if v is not None or k == "description"}
    if changes.get("is_recommended"):
        (db.query(Trailhead)
         .filter(Trailhead.place_id == th.place_id, Trailhead.id != th.id)
         .update({Trailhead.is_recommended: False}, synchronize_session=False))
    for key in ("latitude", "longitude"):
        if key in changes:
            changes[key] = round(changes[key], COORD_DP)
    for key, value in changes.items():
        setattr(th, key, value)
    th.updated_at = datetime.utcnow().isoformat()
    db.commit()
    db.refresh(th)
    _audit(actor, "trailhead_update", target=_place_name(db, th.place_id),
           detail=_audit_changes(th.id, before, _trailhead_snapshot(th),
                                 _TRAILHEAD_FIELDS))
    return _admin_trailhead_out(db, th)

@app.delete("/api/admin/trailheads/{trailhead_id}")
def delete_admin_trailhead(trailhead_id: int, actor: str = Depends(admin_actor),
                           db: Session = Depends(get_db)):
    th = _trailhead_or_404(db, trailhead_id)
    place_id, name, was_recommended = th.place_id, th.name, bool(th.is_recommended)
    # Both backends: SQLite does not enforce the FK cascade.
    n_routes = (db.query(HikingRoute).filter(HikingRoute.trailhead_id == trailhead_id)
                .delete(synchronize_session=False))
    db.delete(th)
    db.flush()
    if was_recommended:
        # The spot keeps a recommended trailhead while it has any.
        nxt = (db.query(Trailhead).filter(Trailhead.place_id == place_id)
               .order_by(Trailhead.sort_order, Trailhead.id).first())
        if nxt:
            nxt.is_recommended = True
    db.commit()
    _audit(actor, "trailhead_delete", target=_place_name(db, place_id),
           detail=f"#{trailhead_id} · {name} · {n_routes} route(s)", severity="warning")
    return {"status": "success", "deleted_routes": n_routes}

# ── Admin: hiking routes and their previews ──────────────────────────────────
# Overpass and Open-Meteo are reached only from here, while an admin waits on
# a preview or a save; the app only ever reads stored rows.

# The User-Agent the planner's Overpass and Nominatim calls send, so OSM
# operators can attribute this traffic to GoYo too.
_TRAILS_USER_AGENT = "GoYo-App/1.0"
# An Overpass answer for a padded box around a city-edge hill is a few MB; a
# body far past that is not a footpath network worth parsing.
_TRAILS_MAX_RESPONSE_BYTES = 16 * 1024 * 1024

def _trails_http_get(url, *, params=None, data=None, timeout=20):
    """trails/'s network seam: parsed JSON as a dict, or None. Never raises.

    `data` is form-encoded and POSTed (Overpass, the way
    itinerary/osm_venues.py asks it); otherwise a GET with `params` in the
    query string (Open-Meteo). Every failure (timeout, HTTP error, a body
    that is not a JSON object, an oversized one) is None, which trails/
    turns into a named reason or a route saved without a climb.
    """
    try:
        headers = {"User-Agent": _TRAILS_USER_AGENT}
        if data is not None:
            req = urllib.request.Request(
                url, data=urllib.parse.urlencode(data).encode("utf-8"), headers=headers)
        else:
            if params:
                url = f"{url}?{urllib.parse.urlencode(params)}"
            req = urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read(_TRAILS_MAX_RESPONSE_BYTES + 1)
        if len(raw) > _TRAILS_MAX_RESPONSE_BYTES:
            return None
        body = pyjson.loads(raw.decode("utf-8"))
        return body if isinstance(body, dict) else None
    except Exception:  # noqa: BLE001 -- the seam's contract is "never raises"
        return None

_ROUTE_FIELDS = (
    ("name", "name", _or_none), ("source", "source", _or_none),
    ("terrain", "terrain", _or_none), ("is_primary", "primary", _yes_no),
    ("distance_m", "metres", _or_none), ("elevation_gain_m", "climb", _or_none),
    ("duration_min", "minutes", _or_none))

def _route_snapshot(r) -> dict:
    return {k: getattr(r, k) for k, _l, _r in _ROUTE_FIELDS}

def _route_or_404(db: Session, route_id: int):
    r = db.query(HikingRoute).filter(HikingRoute.id == route_id).first()
    if not r:
        raise HTTPException(status_code=404, detail="Not found")
    return r

def _summarise_route(points, terrain) -> dict:
    # `_trails_http_get` is looked up here, at call time, so a test can
    # replace it on the module.
    try:
        return trails_summarise(points, terrain, _trails_http_get)
    except ValueError as exc:   # fewer than 2 points; the schema stops it first
        raise HTTPException(status_code=422, detail=str(exc))

def _apply_summary(r, summary: dict):
    r.path = pyjson.dumps(summary["path"])
    r.distance_m = summary["distance_m"]
    r.elevation_gain_m = summary["elevation_gain_m"]
    r.duration_min = summary["duration_min"]
    r.terrain = summary["terrain"]

@app.post("/api/admin/trailheads/{trailhead_id}/routes")
def create_admin_route(trailhead_id: int, data: RouteIn,
                       actor: str = Depends(admin_actor),
                       db: Session = Depends(get_db)):
    _trailhead_or_404(db, trailhead_id)
    # Hand the pooled connection back while the height lookup runs (up to
    # three 10 s calls): fifteen connections serve the whole API.
    db.rollback()
    summary = _summarise_route(data.points, data.terrain)
    th = _trailhead_or_404(db, trailhead_id)
    siblings = db.query(HikingRoute).filter(HikingRoute.trailhead_id == trailhead_id).all()
    # The first route is primary, so a trailhead with routes always has one
    # for the card; asking for it moves it from the others.
    primary = data.is_primary or not any(r.is_primary for r in siblings)
    if primary:
        for r in siblings:
            r.is_primary = False
    now = datetime.utcnow().isoformat()
    route = HikingRoute(trailhead_id=trailhead_id, name=data.name, source=data.source,
                        is_primary=primary,
                        sort_order=max((r.sort_order or 0 for r in siblings), default=-1) + 1,
                        created_at=now, updated_at=now)
    _apply_summary(route, summary)
    db.add(route)
    db.commit()
    db.refresh(route)
    _audit(actor, "hiking_route_create", target=_place_name(db, th.place_id),
           detail=f"#{route.id} · {route.name} · trailhead #{trailhead_id} · "
                  f"{route.source} · {route.distance_m} m")
    return _admin_route_out(route)

@app.put("/api/admin/routes/{route_id}")
def update_admin_route(route_id: int, data: RouteUpdate,
                       actor: str = Depends(admin_actor),
                       db: Session = Depends(get_db)):
    """Partial. New points are summarised again from scratch; a terrain-only
    change re-times the stored distance and climb without a lookup."""
    route = _route_or_404(db, route_id)
    before = _route_snapshot(route)
    # Only what was sent, and a null changes nothing: every field here has a value.
    changes = {k: v for k, v in data.model_dump(exclude_unset=True).items()
               if v is not None}
    terrain = changes.get("terrain", route.terrain)
    if "points" in changes:
        db.rollback()   # the connection goes back to the pool for the lookup
        summary = _summarise_route(data.points, terrain)
        route = _route_or_404(db, route_id)
        _apply_summary(route, summary)
    elif "terrain" in changes:
        route.terrain = terrain
        # None stays None: an unmeasured climb is never timed as flat.
        route.duration_min = trails_hike_minutes(route.distance_m,
                                                 route.elevation_gain_m, terrain)
    for key in ("name", "source"):
        if key in changes:
            setattr(route, key, changes[key])
    if "is_primary" in changes:
        if changes["is_primary"]:
            (db.query(HikingRoute)
             .filter(HikingRoute.trailhead_id == route.trailhead_id,
                     HikingRoute.id != route.id)
             .update({HikingRoute.is_primary: False}, synchronize_session=False))
        route.is_primary = changes["is_primary"]
    route.updated_at = datetime.utcnow().isoformat()
    db.commit()
    db.refresh(route)
    th = db.query(Trailhead).filter(Trailhead.id == route.trailhead_id).first()
    _audit(actor, "hiking_route_update",
           target=_place_name(db, th.place_id) if th else None,
           detail=_audit_changes(route.id, before, _route_snapshot(route), _ROUTE_FIELDS)
                  + (" · path replaced" if "points" in changes else ""))
    return _admin_route_out(route)

@app.delete("/api/admin/routes/{route_id}")
def delete_admin_route(route_id: int, actor: str = Depends(admin_actor),
                       db: Session = Depends(get_db)):
    route = _route_or_404(db, route_id)
    trailhead_id, name, was_primary = route.trailhead_id, route.name, bool(route.is_primary)
    db.delete(route)
    db.flush()
    if was_primary:
        # The trailhead keeps a primary route while it has any.
        nxt = (db.query(HikingRoute).filter(HikingRoute.trailhead_id == trailhead_id)
               .order_by(HikingRoute.sort_order, HikingRoute.id).first())
        if nxt:
            nxt.is_primary = True
    db.commit()
    th = db.query(Trailhead).filter(Trailhead.id == trailhead_id).first()
    _audit(actor, "hiking_route_delete",
           target=_place_name(db, th.place_id) if th else None,
           detail=f"#{route_id} · {name} · trailhead #{trailhead_id}", severity="warning")
    return {"status": "success"}

@app.post("/api/admin/routes/preview")
def preview_admin_route(data: RoutePreviewIn):
    """The summary a save would store for these points, with
    `elevation_source`. Nothing is written: the admin's Save is the
    verification step."""
    return _summarise_route(data.points, data.terrain)

@app.post("/api/admin/trailheads/{trailhead_id}/routes/osm-preview")
def preview_admin_osm_route(trailhead_id: int, db: Session = Depends(get_db)):
    """The mapped footpath from the trailhead to its spot, summarised, or
    `{"reason": ...}` with a 200 when there is none: "nothing connects" is an
    answer the admin reads and then draws, pastes or uploads instead, not an
    error. Nothing is written."""
    th = _trailhead_or_404(db, trailhead_id)
    place = db.query(Place).filter(Place.id == th.place_id).first()
    if not place:
        raise HTTPException(status_code=404, detail="Not found")
    start, end = (th.latitude, th.longitude), (place.latitude, place.longitude)
    # Up to 40 s of Overpass mirrors (trails/osm_path.py's budget), then the
    # height lookup: none of it needs the database.
    db.rollback()
    found = trails_osm_route(start, end, _trails_http_get)
    if not found.points:
        return {"reason": found.reason or "No mapped footpath connects the trailhead to the spot"}
    # `points` is the unsimplified line for the dashboard to save: saving the
    # simplified `path` would store a shorter distance than this preview
    # showed. Rounded first and measured as rounded, so a save of exactly
    # these points reproduces this summary.
    points = [[round(p[0], 7), round(p[1], 7), None] for p in found.points]
    summary = _summarise_route(points, found.terrain)
    summary["points"] = points
    return summary

# Itinerary Calculation Engine
def calculate_haversine_km(lat1, lon1, lat2, lon2):
    R = 6371.0
    dlat = math.radians(lat2 - lat1)
    dlon = math.radians(lon2 - lon1)
    a = math.sin(dlat / 2)**2 + math.cos(math.radians(lat1)) * math.cos(math.radians(lat2)) * math.sin(dlon / 2)**2
    c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a))
    return round(R * c, 2)

# Distance to another traveller is measured to a coarsened copy of their saved
# home, snapped to a ~1 km grid. The raw coordinate is never exposed anywhere,
# but distance itself leaks position: /connect/discover and /connect/nearby both
# take a caller-supplied origin, so a handful of chosen origins triangulate a
# home from the returned distances. Measuring to the grid cell (not the true
# point) caps that resolution at the grid size -- the same reason home_name is
# only ever city-level.
_HOME_SNAP_DEG = 0.01

def _snap_home(coord: float) -> float:
    return round(coord / _HOME_SNAP_DEG) * _HOME_SNAP_DEG

def _coarse_distance_km(from_lat, from_lon, home_lat, home_lon):
    return calculate_haversine_km(from_lat, from_lon,
                                  _snap_home(home_lat), _snap_home(home_lon))

# Memo for OSRM leg lookups: rebuilds/reorders re-request the same pairs
# over and over — serving repeats from memory keeps the itinerary engine
# fast and spreads far less traffic onto the public OSRM server.
_ROUTE_CACHE: dict = {}
_ROUTE_CACHE_MAX = 2000

def get_route_info(lat1, lon1, lat2, lon2, mode="driving"):
    cache_key = (round(lat1, 4), round(lon1, 4),
                 round(lat2, 4), round(lon2, 4), mode)
    hit = _ROUTE_CACHE.get(cache_key)
    if hit is not None:
        return hit
    result = _fetch_route_info(lat1, lon1, lat2, lon2, mode)
    if len(_ROUTE_CACHE) >= _ROUTE_CACHE_MAX:   # FIFO cap
        _ROUTE_CACHE.pop(next(iter(_ROUTE_CACHE)))
    _ROUTE_CACHE[cache_key] = result
    return result

def _fetch_route_info(lat1, lon1, lat2, lon2, mode="driving"):
    """(road km, minutes) for one hop by `mode`.

    The public OSRM server serves the car profile ONLY: asked for walking,
    cycling or foot it answers with the car's route and the car's minutes
    (measured 2026-11-09). So it is asked for the car every time, its
    distance is used for every mode, and its minutes only for driving; every
    other mode's minutes come from itinerary/travel_time.py. Asking for the
    mode's own profile used to label car times "walking", and "transit" had
    no branch at all -- a transit trip was a driving trip.
    """
    # https, not http: this carries a traveller's origin and destination, and
    # was the only cleartext request in the system. The app already uses TLS
    # for the same host (itinerary_map_page.dart).
    url = f"https://router.project-osrm.org/route/v1/driving/{lon1},{lat1};{lon2},{lat2}?overview=false"
    try:
        req = urllib.request.Request(url, headers={'User-Agent': 'GoYo-ItineraryBuilder/1.0'})
        with urllib.request.urlopen(req, timeout=1.5) as response:
            data = pyjson.loads(response.read().decode('utf-8'))
            if data.get("code") == "Ok" and data.get("routes"):
                route = data["routes"][0]
                dist_km = round(route["distance"] / 1000.0, 2)
                driving_mins = route["duration"] / 60.0
                return dist_km, itinerary_travel_time.minutes_for(
                    mode, dist_km, routed_driving_minutes=driving_mins)
    except Exception:
        pass
    dist_km = calculate_haversine_km(lat1, lon1, lat2, lon2)
    route_dist = round(dist_km * 1.35, 2)
    return route_dist, itinerary_travel_time.minutes_for(mode, route_dist)

# ── New pipeline (Task C11): itinerary/plan.plan_trip as a thin HTTP adapter ─
# All planning logic lives in itinerary/ (see that package's own __init__.py
# docstring for the staged pipeline). This route's only job is translating
# between main.py's DB/HTTP world and that package's plain-dict/dataclass
# contract, then serialising the resulting Plan back to JSON -- nothing here
# decides which place is good, which day it lands on, or how a day's clock
# works.
#
# This is now the only itinerary-building route: the legacy v1 engine
# (run_itinerary_engine, /api/app/itinerary/build, /quick-build) has been
# removed -- the app no longer calls it.

_PLAN_VENUE_RADIUS_M = 1000  # meal-venue search radius around the traveller's position
_PLAN_VENUE_LIMIT = 5
# With a diet or wheelchair need the scheduler picks the venue whose OSM tags
# CONFIRM it (itinerary/needs.py), and five venues in Overpass order rarely
# include that one. Same query and same cache -- only the slice is wider.
_PLAN_VENUE_LIMIT_WITH_NEEDS = 100
_PLAN_FALLBACK_SPEED_KMH = 30.0  # matches itinerary/plan.py's own _default_travel_fn

# How long one plan may spend looking up places to eat, in total.
#
# Meal venues are the slowest thing in a build by a wide margin -- 18.5s of a
# 20.9s cold plan, in six successful lookups of about three seconds each. They
# are also the most disposable: an empty result costs a named restaurant and
# nothing else, because the scheduler falls back to a generic meal block.
_PLAN_VENUE_BUDGET_S = 6.0

def _plan_travel_fn(from_lat, from_lon, to_lat, to_lon, mode):
    """travel_fn for plan_trip(): the real OSRM-backed get_route_info(),
    degrading to a straight-line estimate on ANY failure.

    get_route_info() already swallows its own network errors and falls back
    internally (see _fetch_route_info above), so this second layer should
    never actually trigger in production -- it exists so this request can
    never 500 even if that inner contract is ever broken, matching the
    "never raise across a network boundary" rule the rest of itinerary/
    (osm_venues.py, weather.py) already follows.
    """
    try:
        return get_route_info(from_lat, from_lon, to_lat, to_lon, mode)
    except Exception:
        dist_km = calculate_haversine_km(from_lat, from_lon, to_lat, to_lon)
        try:
            # Still the mode's own pace: a car-speed guess here would be a
            # walking or transit trip timed by car with nothing to say so.
            return dist_km, itinerary_travel_time.minutes_for(mode, dist_km)
        except Exception:
            minutes = max(1, round((dist_km / _PLAN_FALLBACK_SPEED_KMH) * 60))
            return dist_km, minutes

def _plan_place_rows(db: Session, bbox) -> tuple[list[dict], list]:
    """Approved Place rows inside `bbox`, adapted to the plain dicts
    itinerary.discovery.discover() expects.

    Only approved places are loaded at all -- unlike discovery.py's own
    "not approved" exclusion branch (for a place row it's handed but that
    isn't approved), this route never hands one over in the first place,
    matching /api/app/areas/search's own approved-only bbox prefilter.
    """
    south, north, west, east = bbox
    rows = _places_in_bbox(db, (south, north, west, east), selectinload(Place.categories))
    approved = [p for p in rows if (p.status or "approved") == "approved"]
    return [
        {
            "id": p.id,
            "name": p.place_name,
            "lat": p.latitude,
            "lon": p.longitude,
            "categories": [c.name for c in p.categories],
            "rating": p.rating,
            "num_ratings": p.num_ratings,
            # None until the maintenance sweep has run; scoring reads None as
            # "no measurement", never as "unpopular".
            "popularity": p.popularity_score,
            "is_paid": bool(p.is_paid),
            "status": p.status or "approved",
        }
        for p in approved
    ], approved

def _plan_hours_by_place_id(db: Session, approved_places: list) -> dict[int, dict]:
    """Raw, DB-shaped hours records keyed by place id, in the shape
    itinerary.enrichment.enrich() expects (see its own _build_hours): the
    new per-weekday place_hours rows plus each place's legacy
    opening_time/closing_time/is_24_hours/last_admission_minutes fields."""
    place_ids = [p.id for p in approved_places]
    hours_by_place_id: dict[int, dict] = {
        p.id: {
            "weekday_rows": [],
            "opening_time": p.opening_time,
            "closing_time": p.closing_time,
            "is_24_hours": bool(p.is_24_hours),
            "last_admission_minutes": p.last_admission_minutes,
        }
        for p in approved_places
    }
    if place_ids:
        for h in db.query(PlaceHours).filter(PlaceHours.place_id.in_(place_ids)).all():
            hours_by_place_id[h.place_id]["weekday_rows"].append({
                "weekday": h.weekday, "opens": h.opens, "closes": h.closes, "closed": bool(h.closed),
            })
    return hours_by_place_id

def _effective_preferences(db: Session, email: str | None) -> dict:
    """The preference scores the ranker should use for this request.

    Learned behaviour blended with stated interests -- see preferences.blend.
    Best effort: a personalisation lookup that fails must produce a plain
    plan, never a failed one.
    """
    if not email:
        return {}
    try:
        user = db.query(User).filter(User.email == email).first()
        if user is None:
            return {}
        stated = set(_travel_prefs_payload(user)["interests"])
        return preferences.blend(learned_profile(db, email), stated=stated)
    except Exception as exc:  # noqa: BLE001 -- never fail a plan for this
        print(f"[behaviour] preference lookup failed for {email}: {exc}")
        return {}


# A plan fans out to Nominatim, OSRM and Overpass, and the route is open to anyone
# (audit 2026-10-31, finding 11). Counted per account when the request carries a token
# and per address when it does not -- the wizard sends none, so for now the address
# allowance is the one that matters, and it is the larger. A person plans a few trips
# in a sitting; production has logged 13 slow or failed plans in all. And one budget
# across everybody, sized to what those free services will bear from this server, so
# a caller who changes address cannot get GoYo's own address banned.
_PLAN_ACCOUNT_LIMIT = 20            # plans per window per account
_PLAN_IP_LIMIT = 30                 # ...per address, for callers with no token
_PLAN_WINDOW_S = 600.0
_PLAN_GLOBAL_LIMIT = 30             # plans a minute, everybody
_PLAN_GLOBAL_WINDOW_S = 60.0

@app.post("/api/app/itinerary/plan")
def plan_itinerary(payload: dict, request: Request, db: Session = Depends(get_db)):
    """New (v2) planner pipeline, exposed as a thin adapter over
    itinerary.plan.plan_trip(). See the module-level comment above for what
    this route does and does not own.
    """
    _ration("plan", request, _PLAN_ACCOUNT_LIMIT, _PLAN_IP_LIMIT, _PLAN_WINDOW_S)
    _spend("plan_all", "*", _PLAN_GLOBAL_LIMIT, _PLAN_GLOBAL_WINDOW_S)
    try:
        requirements = build_requirements(payload)
    except RequirementsError as e:
        raise HTTPException(status_code=400, detail=str(e))

    # Who is asking, taken from the SESSION TOKEN and never from the body.
    # An email in the payload would be a claim anybody could make, and this
    # route is not behind the ownership guard -- so trusting it would let one
    # traveller plan a trip against another's learned tastes and read them
    # back off the results. A guest simply has no caller, which is fine:
    # planning works signed out, it just is not personalised.
    # Its account's own address, not a lower-cased copy: with a case pair the
    # copy is the other account's (report 2026-11-25).
    found = bearer_account(request)
    me = db.get(User, found[1]) if found and found[1] is not None else None
    caller = me.email if me is not None else None

    # Where a plan's time actually goes. "Make it faster" needs evidence, not
    # a guess: a cold build measured 49s against 1.2s warm, and the caches
    # that explain that gap are per-worker and invisible from outside.
    _t0 = time.time()
    _timings: dict[str, float] = {}

    def _mark(stage: str) -> None:
        nonlocal _t0
        now = time.time()
        _timings[stage] = round(now - _t0, 3)
        _t0 = now

    # Personalisation: what this traveller has been saving, blended with what
    # they stated on their profile. Empty for a guest, and empty is NEUTRAL --
    # a traveller with no history ranks exactly as they did before any of this
    # existed (see scoring._preference_fit_factor).
    requirements.preference_scores = _effective_preferences(db, caller)

    south, north, west, east = requirements.area.bbox
    place_rows, approved_places = _plan_place_rows(db, requirements.area.bbox)
    _mark("place_rows")

    # The destination knowledge layer, IN FRONT of the engine and never inside
    # it: find what the open data considers notable here, match it against what
    # GoYo already has, and hand the combined pool to the Quick Build that
    # follows. It chooses no days, no order and no times.
    #
    # Quick build only. The guided wizard's traveller has already said what
    # they want, so widening the pool there would be answering a question they
    # did not ask -- and it keeps the slower path off the flow that promises
    # one tap.
    knowledge_report = None
    if getattr(requirements, "mode", "guided") == "quick":
        knowledge_report = knowledge_pipeline.enrich_candidate_pool(
            db,
            {"PlaceExternalSource": PlaceExternalSource,
             "PlaceImportCandidate": PlaceImportCandidate,
             "DestinationKnowledge": DestinationKnowledge},
            destination=requirements.area.name,
            bbox=requirements.area.bbox,
            place_rows=place_rows,
        )
        place_rows = knowledge_report.pop("place_rows", place_rows)
    _mark("knowledge")
    hours_by_place_id = _plan_hours_by_place_id(db, approved_places)
    category_minutes = {c.name: c.default_spending_minutes for c in db.query(Category).all()}
    _mark("hours_and_categories")
    db.commit()     # no connection held while the plan waits on outside services

    # A polygon that can't be fetched (network down, unrecognised osm_type,
    # Nominatim rate-limiting) degrades to bbox-only discovery rather than
    # failing the whole request -- fetch_area_polygon already returns None
    # for every failure mode itself; the try/except is a second layer for
    # the same "never raise across a network boundary" reason as
    # _plan_travel_fn above.
    try:
        polygon = fetch_area_polygon(requirements.area.osm_type, requirements.area.osm_id)
    except Exception:
        polygon = None
    is_inside = (lambda lat, lon: point_in_area(lat, lon, polygon)) if polygon is not None else None
    _mark("polygon")

    # plan_trip is 62s of a 64s cold build, and the only network inside it is
    # routing and meal venues. Count both so the next change targets whichever
    # one it actually is.
    _calls = {"travel": 0, "travel_s": 0.0, "venue": 0, "venue_s": 0.0}

    def counted_travel_fn(from_lat, from_lon, to_lat, to_lon, mode):
        started = time.time()
        try:
            return _plan_travel_fn(from_lat, from_lon, to_lat, to_lon, mode)
        finally:
            _calls["travel"] += 1
            _calls["travel_s"] += time.time() - started

    venue_fn = None
    if requirements.include_meals:
        _venue_limit = (_PLAN_VENUE_LIMIT_WITH_NEEDS if itinerary_needs.meal_needs(requirements)
                        else _PLAN_VENUE_LIMIT)

        def venue_fn(lat, lon, _radius=_PLAN_VENUE_RADIUS_M, _limit=_venue_limit):
            # A budget for the WHOLE request, not per call. The circuit
            # breaker in osm_venues catches an Overpass that is failing; this
            # catches one that is merely slow, which is the commoner case and
            # the one that cost a cold build 18.5 of its 20.9 seconds across
            # six successful three-second lookups.
            #
            # Spent in order, so the early days of a trip get named venues and
            # only the later ones fall back to the generic meal block the
            # scheduler already uses when Overpass says nothing.
            if _calls["venue_s"] >= _PLAN_VENUE_BUDGET_S:
                return []
            started = time.time()
            try:
                return itinerary_osm_venues.find_food_venues(lat, lon, _radius, _limit)
            finally:
                _calls["venue"] += 1
                _calls["venue_s"] += time.time() - started

    # A failed forecast means no weather data for scoring, not a failed
    # request -- fetch_weather() already returns {} for every failure mode
    # itself; the try/except is the same defensive second layer as above.
    centre_lat, centre_lon = (south + north) / 2.0, (west + east) / 2.0
    try:
        weather_by_date = itinerary_weather.fetch_weather(
            centre_lat, centre_lon, requirements.start_date, requirements.end_date)
    except Exception:
        weather_by_date = {}

    _mark("weather")
    plan = plan_trip(
        requirements, place_rows, hours_by_place_id, category_minutes,
        is_inside=is_inside, travel_fn=counted_travel_fn, venue_fn=venue_fn,
        weather_by_date=weather_by_date, area_name_fn=neighbourhood_name,
    )
    _mark("plan_trip")
    plan_dict = dataclasses.asdict(plan)
    # The mode every travel time was worked out for -- after aliases, so an
    # old build's "bus" visibly comes back as "transit" -- and, for transit,
    # the sentence saying those times are estimates. GoYo has no timetable
    # data; the times must never pass for routed ones.
    plan_summary = plan_dict.setdefault("summary", {})
    plan_summary["travel_mode"] = requirements.travel_mode
    if requirements.travel_mode == "transit":
        plan_summary["travel_notice"] = itinerary_travel_time.TRANSIT_NOTICE
    # print, not log: uvicorn's logging config does not pick up this
    # module's logger, and the maintenance sweep already reports this way.
    print(f"[itinerary] timings {_timings} total={sum(_timings.values()):.2f}s "
          f"travel={_calls['travel']}x/{_calls['travel_s']:.1f}s "
          f"venue={_calls['venue']}x/{_calls['venue_s']:.1f}s", flush=True)
    # What the knowledge layer contributed, so the effect is observable rather
    # than a silent change in which places appear. Absent on a guided build,
    # and absent when the layer is switched off.
    if knowledge_report:
        plan_dict.setdefault("summary", {})["knowledge"] = knowledge_report

    # Record what was proposed, and to whom. The plan is returned either way
    # -- this is a side effect of planning, never a precondition for it.
    generated = record_generated_itinerary(
        db, caller, area_name=requirements.area.name, plan=plan_dict)
    if generated is not None:
        # Recorded at weight zero on purpose: a plan that has merely been
        # GENERATED teaches nothing, because not saving it is not the same as
        # rejecting it (see preferences.py). Kept anyway so the save rate
        # stays measurable, and so the itinerary_id below has something to
        # point at when the traveller does save it.
        record_behaviour(
            db, caller, "itinerary_generated",
            weight=preferences.UNSAVED_ITINERARY_WEIGHT,
            itinerary_id=generated.id,
        )
        plan_dict["generated_itinerary_id"] = generated.id
    return plan_dict

# ── Itinerary history (max 10 per user) ──────────────────────────────────────
MAX_ITINERARY_HISTORY = 10

class ItinerarySaveSchema(BaseModel):
    name: str
    payload: dict
    plan: dict

class CompletedDaysSchema(BaseModel):
    completed_days: List[int]

def _serialize_saved_itinerary(rec: SavedItinerary, include_body: bool = True):
    data = {
        "id": rec.id,
        "name": rec.name,
        "created_at": rec.created_at,
        "completed_days": [int(x) for x in rec.completed_days.split(",") if x] if rec.completed_days else [],
    }
    if include_body:
        data["payload"] = pyjson.loads(rec.payload_json) if rec.payload_json else None
        data["plan"] = pyjson.loads(rec.plan_json) if rec.plan_json else None
    return data

@app.get("/api/app/users/{email}/itineraries")
def list_saved_itineraries(email: str, request: Request,
                           db: Session = Depends(get_db)):
    # The token's account, not whichever account the path's spelling names.
    uid = _caller_account(request, db, email).id
    recs = (
        db.query(SavedItinerary)
        .filter(SavedItinerary.user_id == uid)
        .order_by(SavedItinerary.id.desc())
        .all()
    )
    return {
        "max": MAX_ITINERARY_HISTORY,
        "count": len(recs),
        "itineraries": [_serialize_saved_itinerary(r) for r in recs],
    }

@app.post("/api/app/users/{email}/itineraries")
def save_itinerary_history(email: str, data: ItinerarySaveSchema, request: Request,
                           evict_oldest: bool = False, db: Session = Depends(get_db)):
    """History keeps the last MAX_ITINERARY_HISTORY builds. Automatic
    after-build saves pass evict_oldest=true so the history rolls (oldest
    drops off); manual saves without it still get the explicit 400."""
    me = _caller_account(request, db, email)
    uid = me.id
    count = db.query(SavedItinerary).filter(SavedItinerary.user_id == uid).count()
    while evict_oldest and count >= MAX_ITINERARY_HISTORY:
        oldest = (
            db.query(SavedItinerary)
            .filter(SavedItinerary.user_id == uid)
            .order_by(SavedItinerary.id.asc())
            .first()
        )
        if not oldest:
            break
        db.delete(oldest)
        db.commit()
        count -= 1
    if count >= MAX_ITINERARY_HISTORY:
        raise HTTPException(
            status_code=400,
            detail=f"History is full ({MAX_ITINERARY_HISTORY} itineraries). Delete one or clear history first.",
        )
    rec = SavedItinerary(
        user_email=email,
        **_owned(uid),
        name=data.name.strip() or "My itinerary",
        created_at=datetime.now().strftime("%Y-%m-%d %H:%M"),
        payload_json=pyjson.dumps(data.payload),
        plan_json=pyjson.dumps(data.plan),
        completed_days="",
    )
    db.add(rec)
    db.commit()
    db.refresh(rec)
    # THE signal. Saving a trip is the clearest statement a traveller makes
    # about the kind of trip they want, so it is the one the profile is built
    # from. Best effort -- see record_behaviour.
    record_behaviour(
        db, me.email, "itinerary_saved",
        weight=preferences.SAVED_ITINERARY_WEIGHT,
        itinerary_id=rec.id,
        dimensions=_itinerary_dimensions(db, data.payload, data.plan),
    )
    return _serialize_saved_itinerary(rec, include_body=False)

@app.put("/api/app/itineraries/{itinerary_id}/completed-days")
def update_completed_days(itinerary_id: int, data: CompletedDaysSchema,
                          request: Request, db: Session = Depends(get_db)):
    rec = db.query(SavedItinerary).filter(SavedItinerary.id == itinerary_id).first()
    if not rec:
        raise HTTPException(status_code=404, detail="Itinerary not found")
    require_owner(request, rec.user_id)     # editing someone else's trip
    rec.completed_days = ",".join(str(d) for d in sorted(set(data.completed_days)))
    db.commit()
    return {"status": "success", "completed_days": sorted(set(data.completed_days))}

@app.delete("/api/app/itineraries/{itinerary_id}")
def delete_saved_itinerary(itinerary_id: int, request: Request,
                           db: Session = Depends(get_db)):
    rec = db.query(SavedItinerary).filter(SavedItinerary.id == itinerary_id).first()
    if not rec:
        raise HTTPException(status_code=404, detail="Itinerary not found")
    require_owner(request, rec.user_id)     # deleting someone else's trip
    db.delete(rec)
    db.commit()
    return {"status": "success"}

@app.delete("/api/app/users/{email}/itineraries")
def clear_itinerary_history(email: str, request: Request,
                            db: Session = Depends(get_db)):
    uid = _caller_account(request, db, email).id
    db.query(SavedItinerary).filter(SavedItinerary.user_id == uid).delete()
    db.commit()
    return {"status": "cleared"}

# ═════════════════════════════════════════════════════════════════════════════
# Connect: traveller discovery, mutual matching, chat & automated moderation
# ═════════════════════════════════════════════════════════════════════════════
from PIL import Image as PILImage

class ConnectProfile(Base):
    __tablename__ = "connect_profiles"
    id = Column(Integer, primary_key=True, index=True)
    user_email = Column(String, unique=True, index=True)
    display_name = Column(String)
    age = Column(Integer)
    gender = Column(String)          # male | female | other
    bio = Column(String, default="")
    interests = Column(String, default="")   # CSV
    home_lat = Column(Float)
    home_lon = Column(Float)
    home_name = Column(String, default="")
    main_image_url = Column(String, nullable=True)
    profile_image_url = Column(String, nullable=True)
    traveler_image_url = Column(String, nullable=True)
    show_gender = Column(Boolean, default=True)  # gender visibility in Discover
    discoverable = Column(Boolean, default=True)
    trust_score = Column(Float, default=100.0)   # moderation-internal
    shadowbanned = Column(Boolean, default=False)  # never exposed in responses
    created_at = Column(String)
    job_title = Column(String, nullable=True)
    work = Column(String, nullable=True)
    education = Column(String, nullable=True)
    languages = Column(String, nullable=True)  # CSV
    ethnicity = Column(String, nullable=True)
    diet = Column(String, nullable=True)
    dob = Column(String, nullable=True)
    drinking = Column(String, default="Prefer not to say")
    smoking = Column(String, default="Prefer not to say")
    drugs = Column(String, default="Prefer not to say")
    show_job_title = Column(Boolean, default=True)
    show_work = Column(Boolean, default=True)
    show_education = Column(Boolean, default=True)
    show_languages = Column(Boolean, default=True)
    show_ethnicity = Column(Boolean, default=True)
    show_diet = Column(Boolean, default=True)
    show_drinking = Column(Boolean, default=True)
    show_smoking = Column(Boolean, default=True)
    show_drugs = Column(Boolean, default=True)
    user_id = Column(Integer, ForeignKey("users.id"), unique=True)
    user = relationship("User", back_populates="connect_profile")
    # X25519 public key this traveller's device published, base64. Other
    # devices encrypt to it; the matching private key never leaves the phone,
    # so the server cannot read what it stores.
    # Opaque handle used by clients instead of the email address.
    #
    # Discovery hands out profiles in bulk — a deck, a nearby list, a username
    # search — and every one of those responses used to carry the person's real
    # email, which made harvesting addresses a matter of scrolling. The email
    # stays the internal key (it is what every swipe, match and block row is
    # written against); this is what leaves the server.
    public_id = Column(String, unique=True, index=True, nullable=True)


class SwipeAction(Base):
    __tablename__ = "connect_swipes"
    id = Column(Integer, primary_key=True, index=True)
    swiper_email = Column(String, index=True)
    target_email = Column(String, index=True)
    action = Column(String)          # like | pass | star
    created_at = Column(String, index=True)
    # Where the swipe came from — the deck, a username search, or the nearby
    # list. Kept because the limits differ: a search like is aimed at a
    # specific person and is scarcer than a deck swipe.
    source = Column(String, default="deck", index=True)
    # How long the profile was on screen before the decision, in milliseconds.
    # This is what separates "read the profile, then liked" from "liked
    # everything as fast as the thumb moves"; it is a behavioural signal, not
    # a limit in itself.
    dwell_ms = Column(Integer, nullable=True)
    __table_args__ = (UniqueConstraint('swiper_email', 'target_email', name='_swipe_pair_uc'),)

class ConnectMatch(Base):
    __tablename__ = "connect_matches"
    id = Column(Integer, primary_key=True, index=True)
    user_a = Column(String, index=True)   # lexicographically smaller email
    user_b = Column(String, index=True)
    created_at = Column(String)
    __table_args__ = (UniqueConstraint('user_a', 'user_b', name='_match_pair_uc'),)

class ConnectMessage(Base):
    __tablename__ = "connect_messages"
    id = Column(Integer, primary_key=True, index=True)
    match_id = Column(Integer, index=True)
    sender_email = Column(String)
    # Ciphertext when `encrypted` is set, sealed with the conversation's chat
    # key. Messages predating encryption stay readable so old conversations do
    # not turn into gibberish.
    text = Column(String)
    encrypted = Column(Boolean, default=False)
    created_at = Column(String)
    read = Column(Boolean, default=False)
    # Voice notes. The object at audio_url is ciphertext — we store and serve
    # bytes we cannot interpret — and audio_secs is kept in the clear only so
    # the bubble can size itself without downloading the whole thing.
    audio_url = Column(String, nullable=True)
    audio_secs = Column(Integer, nullable=True)
    # Set when the sender edits or retracts, both capped to EDIT_WINDOW.
    # A retraction is a tombstone rather than a row delete: the other person
    # should see that something was taken back, not find a silent gap, and
    # replies that quote it keep pointing somewhere real.
    edited_at = Column(String, nullable=True)
    deleted_at = Column(String, nullable=True)
    # The message this one answers. Nullable and deliberately not a foreign
    # key: the quoted message can be deleted or expire (a voice note does
    # after 30 days) and the reply should survive that as a plain message.
    reply_to_id = Column(Integer, nullable=True, index=True)

class UserMasterKey(Base):
    """One traveller's master key, wrapped with the server's env secret.

    This is what makes reinstalling recoverable: signing back in with the same
    Google account fetches this row, and the master key unlocks every chat key
    the account holds. The cost of that convenience is stated plainly in
    key_service — the server can decrypt, so this is recoverable encryption
    rather than end-to-end.
    """
    __tablename__ = "connect_master_keys"
    id = Column(Integer, primary_key=True, index=True)
    user_email = Column(String, unique=True, index=True)
    wrapped_key = Column(String)
    created_at = Column(String)


class ChatKey(Base):
    """One conversation's key, wrapped under one participant's master key.

    A row per participant rather than a row per conversation: the same chat key
    sealed separately for each side, so one person's copy can be reissued
    without re-keying the conversation for the other.
    """
    __tablename__ = "connect_chat_keys"
    id = Column(Integer, primary_key=True, index=True)
    match_id = Column(Integer, index=True)
    user_email = Column(String, index=True)
    wrapped_key = Column(String)
    created_at = Column(String)
    __table_args__ = (UniqueConstraint("match_id", "user_email",
                                       name="_chat_key_per_member_uc"),)


class MessageLike(Base):
    """One person's like on one message.

    A row rather than a flag on the message: both people in a conversation can
    like the same message, and a boolean cannot say who did.
    """
    __tablename__ = "connect_message_likes"
    id = Column(Integer, primary_key=True, index=True)
    message_id = Column(Integer, index=True)
    user_email = Column(String, index=True)
    created_at = Column(String)
    __table_args__ = (UniqueConstraint("message_id", "user_email",
                                       name="_like_once_uc"),)

class ConnectReport(Base):
    __tablename__ = "connect_reports"
    id = Column(Integer, primary_key=True, index=True)
    reporter_email = Column(String, index=True)
    reported_email = Column(String, index=True)
    reason = Column(String)
    created_at = Column(String)
    status = Column(String, default="auto-processed")
    __table_args__ = (UniqueConstraint('reporter_email', 'reported_email', name='_report_pair_uc'),)

class MeshReport(Base):
    """A report filed from Offline Nearby (the BLE mesh).

    Distinct from ConnectReport because the subject is not an account: mesh
    peers are identified only by their cryptographic node id and a self-chosen
    nickname, and the offending message travelled phone-to-phone, end-to-end
    encrypted, so the server never saw it. The reporter's device is the only
    witness — which is why `message_text` carries a snapshot of the content and
    `captured_at` records when it was seen, not when it reached us (a report
    filed with no signal may arrive days later).
    """
    __tablename__ = "mesh_reports"
    id = Column(Integer, primary_key=True, index=True)
    reporter_email = Column(String, index=True)
    node_id = Column(String, index=True)     # the reported peer's mesh node id
    peer_name = Column(String)               # the nickname they were using
    reason = Column(String)
    context = Column(String)                 # chat | broadcast | people
    message_text = Column(String, nullable=True)   # evidence snapshot
    captured_at = Column(String)             # when the reporter saw it
    created_at = Column(String)              # when it reached the server
    status = Column(String, default="Pending")

class ConnectBlock(Base):
    """One traveller blocking another.

    Distinct from a report: reporting flags someone for moderation, blocking is
    a personal boundary. A block is enforced in BOTH directions — if A blocks
    B, then B must not see, match with, or message A either, otherwise the
    block is trivially defeated by the other party simply carrying on.
    """
    __tablename__ = "connect_blocks"
    id = Column(Integer, primary_key=True, index=True)
    blocker_email = Column(String, index=True)
    blocked_email = Column(String, index=True)
    created_at = Column(String)
    __table_args__ = (UniqueConstraint('blocker_email', 'blocked_email',
                                       name='_block_pair_uc'),)

class ConnectImageHash(Base):
    __tablename__ = "connect_image_hashes"
    id = Column(Integer, primary_key=True, index=True)
    user_email = Column(String, index=True)
    category = Column(String)        # main | profile | traveler
    image_hash = Column(String, index=True)
    created_at = Column(String)

class ConnectNotification(Base):
    __tablename__ = "connect_notifications"
    id = Column(Integer, primary_key=True, index=True)
    user_email = Column(String, index=True)
    type = Column(String)            # match | message | intro | admin
    payload = Column(String)         # JSON blob for the client
    created_at = Column(String)
    seen = Column(Boolean, default=False)
    # When it was viewed. Viewing used to delete a notification outright, so
    # anyone who opened the sheet on the bus lost the thing they meant to come
    # back to. It now lingers for NOTIFICATION_GRACE after being seen.
    seen_at = Column(String, nullable=True)
    # Notices from the GoYo team. These outlive the grace period entirely and
    # only leave when the person clears them, because "we are changing the
    # refund policy" should not vanish because they glanced at the bell.
    pinned = Column(Boolean, default=False)

# How long a viewed notification stays visible before it drops off by itself.
NOTIFICATION_GRACE = timedelta(hours=1)
# ...and how long the row survives at all. Unread notifications from months ago
# are not a backlog, they are litter; pinned notices are exempt.
NOTIFICATION_MAX_AGE_DAYS = 30

class PushDevice(Base):
    """One phone that can receive push notifications, and whose account it is.

    `token` is the address Firebase Cloud Messaging gave this install of the
    app. It names a phone, not a person, so it is unique: one phone, one row.
    When someone else signs in on that phone the row is re-owned rather than
    duplicated, and the previous account's notifications stop landing there.
    """
    __tablename__ = "push_devices"
    id = Column(Integer, primary_key=True, index=True)
    user_email = Column(String, index=True)
    token = Column(String, unique=True, index=True)
    platform = Column(String)            # android | ios
    created_at = Column(String)
    # Refreshed every time the app registers: at most once a day since app
    # 1.0.0+41 (sooner if the token, session or account changed).
    # An uninstalled app never says goodbye, so this is how a retention sweep
    # tells a dead install from a phone that is simply not used every day.
    last_seen_at = Column(String)

# ── Push notifications: sending ──────────────────────────────────────────────
# The five things that notify someone -- a match, a chat message, an intro, a
# team notice, a place not approved -- each write a bell row and tell any open
# WebSocket. Neither reaches a phone whose app is closed; _push_to_devices is
# the one extra line each of them makes so that it does.
#
# Push is an addition, never a dependency. With no credential the app behaves
# exactly as it did before push existed, bell and WebSocket untouched, and no
# failure anywhere in sending can fail or slow the request that caused it.
# What a push may SAY is push_service's business; this block only decides who
# gets one, and moves the sending off the request.
#
# The credential is read here rather than with the other env settings near the
# top of the file because that is the house pattern -- R2, Resend and Google
# sign-in each read theirs next to the code that uses them -- and because this
# block is its only reader.

def _load_push_sender():
    """(project_id, post) for FCM, or None when push is off.

    The credential is a Firebase service account, base64-encoded into one
    variable so the multi-line JSON key survives being an env value. The
    project id is read from that same JSON rather than configured on its own,
    so the two can never disagree about which project the tokens belong to.

    Unset is a normal state -- dev, CI, a fresh server -- so it is a single
    warning and the app carries on. Set but unusable is an error in the log,
    and still not a crash: a bad secret should cost phone notifications, not
    the API. Neither message quotes the value; it contains a private key.
    """
    encoded = os.getenv("GOYO_FCM_SERVICE_ACCOUNT_B64", "").strip()
    if not encoded:
        log.warning("[push] GOYO_FCM_SERVICE_ACCOUNT_B64 is not set -- "
                    "phone notifications are off")
        return None
    step = "decode base64"
    try:
        raw = base64.b64decode(encoded)
        step = "parse JSON"
        info = pyjson.loads(raw)
        step = "load the service account"
        # Only the messaging scope: a leaked key then sends notifications and
        # can do nothing else in the project (see push_service.FCM_SCOPE).
        credentials = service_account.Credentials.from_service_account_info(
            info, scopes=[push_service.FCM_SCOPE])
        step = "find project_id"
        project_id = str(info.get("project_id") or "").strip()
        if not project_id:
            raise ValueError("project_id is missing")
        session = AuthorizedSession(credentials)
    except Exception as exc:  # noqa: BLE001 -- a bad secret must not stop boot
        # The exception's type, never its text: a parser's message can quote
        # the input, and the input is the key.
        log.error("[push] GOYO_FCM_SERVICE_ACCOUNT_B64 is set but unusable "
                  "(could not %s: %s) -- phone notifications are off",
                  step, type(exc).__name__)
        return None

    def post(url, body):
        # A timeout, because a hung connection would otherwise hold one of the
        # pool's two threads, and every push queued behind it, indefinitely.
        resp = session.post(url, json=body, timeout=10)
        try:
            return resp.status_code, resp.json()
        except ValueError:
            # A proxy's HTML error page. classify() reads a missing body as
            # "keep the token", which is the right answer to a reply that is
            # not from FCM at all.
            return resp.status_code, None

    return project_id, post

_PUSH_SENDER = _load_push_sender()
# The sends happen here, not in the request: FCM is one HTTPS round trip per
# phone, and its latency -- or a 10 s timeout -- must never become the latency
# of the chat message or match that caused it. Two threads is plenty at tester
# scale, and on a 956 MB box every idle thread is memory. The executor starts
# its threads on first use, so a server with push off never starts one.
_PUSH_POOL = ThreadPoolExecutor(max_workers=2, thread_name_prefix="push")

@app.on_event("shutdown")
def _stop_push_pool():
    """A deploy restart must not wait on FCM. The pool's threads are not
    daemons, so without this a notice fanning out while FCM hangs would hold
    the worker's exit for a 10 s timeout per phone. What is still queued is
    dropped -- the bell rows are committed, only the buzz is lost."""
    _PUSH_POOL.shutdown(wait=False, cancel_futures=True)
# Addresses per token query. A team notice to everyone is one IN list holding
# every active account, and SQLite caps the parameters in one statement.
_PUSH_LOOKUP_CHUNK = 500

def _push_to_devices(db: Session, emails, kind: str, payload: dict) -> None:
    """Queue a phone notification of `kind` to every registered phone of
    `emails`, and return straight away; the sending happens on _PUSH_POOL.

    Called after the commit that stores the bell row, so a push never
    announces something that was then rolled back.

    Who gets one: an Active account -- suspending or deleting one already
    removes its phones (_bump_token_version), and this is the second line for
    a status changed any other way -- that has not switched phone
    notifications off. NULL counts as on: the setting is newer than some
    accounts, and its default is on.

    Never raises. The callers are five places where a traveller's action has
    already succeeded, and the synchronous notice route fans out to every
    account, so a push problem must cost a notification, never the request.
    The bell row is committed and the WebSocket still fires either way.
    """
    try:
        if _PUSH_SENDER is None:
            return
        # push_devices stores addresses lower-cased; callers pass them as they
        # found them, and a place with no contributor passes None.
        wanted = sorted({e.strip().lower() for e in (emails or ())
                         if isinstance(e, str) and e.strip()})
        if kind == "message" and wanted and payload.get("match_id"):
            # A muted conversation reaches the bell and the live socket, never
            # the phone. ConnectMute is defined further down; this runs later.
            now = datetime.now().isoformat()
            muted = {e for (e,) in db.query(ConnectMute.user_email).filter(
                ConnectMute.match_id == payload["match_id"],
                ConnectMute.user_email.in_(wanted),
                or_(ConnectMute.until.is_(None), ConnectMute.until > now))}
            wanted = [e for e in wanted if e not in muted]
        if not wanted:
            return
        tokens = []
        for i in range(0, len(wanted), _PUSH_LOOKUP_CHUNK):
            tokens += [t for (t,) in (
                db.query(PushDevice.token)
                  # lower() on the users side too: older rows may be mixed-case.
                  .join(User, func.lower(User.email) == PushDevice.user_email)
                  .filter(PushDevice.user_email.in_(
                              wanted[i:i + _PUSH_LOOKUP_CHUNK]),
                          User.status == "Active",
                          or_(User.notif_device.is_(None),
                              User.notif_device == True))
                  .all())]
        if tokens:
            _PUSH_POOL.submit(_deliver_push, tokens, kind, payload)
    except Exception as exc:  # noqa: BLE001 -- a push never fails the request
        # The type only: SQLAlchemy errors quote their bound parameters, and
        # those are email addresses.
        log.error("[push] %s not queued: %s", kind, type(exc).__name__)
        try:
            # Leave the caller's session usable. On Postgres one failed
            # statement poisons the transaction for every query after it, and
            # the route still has a WebSocket payload to build. Nothing is
            # lost: every call site has just committed.
            db.rollback()
        except Exception:  # noqa: BLE001
            pass

def _deliver_push(tokens: list, kind: str, payload: dict) -> None:
    """Send one notification to each token, then delete the dead ones.
    Runs on _PUSH_POOL.

    Only an "unregistered" outcome deletes a row. push_service.classify keeps
    that verdict for the two FCM replies that are about the TOKEN, because a
    deleted token is gone until the app runs again -- pruning on anything
    broader (a 400, a 401) would empty the table the first time our payload
    or credential had a bad day. Every other outcome keeps the row.

    Never raises: an exception here would sit in a Future nobody reads and
    vanish, so the log is the only place anyone would ever learn of it.
    """
    try:
        sender = _PUSH_SENDER
        if sender is None:
            return
        project_id, post = sender
        outcomes = push_service.send_all(project_id, tokens, kind, payload,
                                         post)
        dead = [token for token, outcome in outcomes.items()
                if outcome == push_service.UNREGISTERED]
        if not dead:
            return
        # A session of its own: this is a pool thread, and the request that
        # queued the push closed its session when the response went out.
        db = SessionLocal()
        try:
            (db.query(PushDevice).filter(PushDevice.token.in_(dead))
               .delete(synchronize_session=False))
            db.commit()
        finally:
            db.close()
        log.info("[push] %s: removed %d unregistered phone(s)", kind, len(dead))
    except Exception as exc:  # noqa: BLE001 -- nobody reads this Future
        log.error("[push] %s not delivered: %s", kind, type(exc).__name__)

class IntroMessage(Base):
    """One short hello sent without connecting — capped at 30 words, one per
    sender/recipient pair."""
    __tablename__ = "connect_intros"
    id = Column(Integer, primary_key=True, index=True)
    sender_email = Column(String, index=True)
    target_email = Column(String, index=True)
    text = Column(String)
    created_at = Column(String)
    read = Column(Boolean, default=False)
    dismissed = Column(Boolean, default=False)
    __table_args__ = (UniqueConstraint('sender_email', 'target_email', name='_intro_pair_uc'),)

# ── Secure Nearby & safety: models ───────────────────────────────────────────
# Keys are stored and exchanged as lowercase hex (64 characters); binary blobs
# -- certificates, envelopes, signatures -- travel as standard base64. Times are
# ISO strings, as AuditLog writes them. The routes are in the "Secure Nearby &
# safety" section near the end of this file.

class NearbyDeviceKey(Base):
    """One phone's Nearby keys, registered against its account.

    The account link never leaves the server: peers see only the certificate
    (nearby_ca.py), which names keys and times. The link exists so a report or
    a block on a key can reach the person behind it. A revoked key is kept a
    year (retention.py), because reports filed against it arrive late.
    """
    __tablename__ = "nearby_device_keys"
    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, index=True)
    user_email = Column(String, index=True)
    ed_pub = Column(String, unique=True, index=True)
    x_pub = Column(String, unique=True, index=True)
    platform = Column(String)
    created_at = Column(String)
    last_cert_at = Column(String, nullable=True)
    revoked_at = Column(String, nullable=True, index=True)

class NearbyKeyChallenge(Base):
    """A single-use nonce a phone must sign to register keys (10 minutes)."""
    __tablename__ = "nearby_key_challenges"
    id = Column(Integer, primary_key=True, index=True)
    user_email = Column(String, index=True)
    nonce = Column(String, unique=True, index=True)
    created_at = Column(String)
    used = Column(Boolean, default=False)

class NearbyPreference(Base):
    """Whether this person's Connect matches may recognise them nearby.

    On by default (owner decision, 2026-10-23): Nearby itself starts
    Invisible, so turning a mode on is the consent, and this is the way out.
    """
    __tablename__ = "nearby_preferences"
    id = Column(Integer, primary_key=True, index=True)
    user_email = Column(String, unique=True, index=True)
    share_with_matches = Column(Boolean, default=True)
    excluded_match_ids = Column(Text, default="[]")
    updated_at = Column(String)

class NearbyBlock(Base):
    """A block made offline on a Nearby key, synced when the phone was online.

    `blocked_email` is the account the key resolved to, if any. It is never
    returned to the blocker -- they blocked a person they met, not an account
    name -- but it is how the block also reaches Connect and the person's
    other phones.
    """
    __tablename__ = "nearby_blocks"
    id = Column(Integer, primary_key=True, index=True)
    blocker_email = Column(String, index=True)
    blocked_key = Column(String, index=True)
    blocked_email = Column(String, nullable=True, index=True)
    created_at = Column(String)
    __table_args__ = (UniqueConstraint('blocker_email', 'blocked_key',
                                       name='_nearby_block_uc'),)

class ConnectMute(Base):
    """Silence one conversation's notifications without blocking anyone."""
    __tablename__ = "connect_mutes"
    id = Column(Integer, primary_key=True, index=True)
    user_email = Column(String, index=True)
    match_id = Column(Integer, index=True)
    until = Column(String, nullable=True)      # None = until unmuted
    created_at = Column(String)
    __table_args__ = (UniqueConstraint('user_email', 'match_id',
                                       name='_connect_mute_uc'),)

class NearbyLinkConsent(Base):
    """An "Add on Connect" both people signed offline, as uploaded."""
    __tablename__ = "nearby_link_consents"
    id = Column(Integer, primary_key=True, index=True)
    consent_id = Column(String, unique=True, index=True)
    key_lo = Column(String)
    key_hi = Column(String)
    statement = Column(Text)
    sig_lo = Column(String)
    sig_hi = Column(String)
    uploaded_by = Column(String, index=True)
    status = Column(String)              # linked | pending | not_linked
    match_id = Column(Integer, nullable=True)
    expires_at = Column(String)
    created_at = Column(String)

class SafetyReport(Base):
    """An allegation: someone says another person did something.

    Kept apart from what a machine noticed (RiskSignal) and from what a
    moderator decided (ModerationAction). A report is a claim until a human
    acts on it, however many there are -- repeated reports raise its priority,
    never its verdict. `source` says where it came from: `nearby` (this
    system, with signed evidence), `nearby_legacy` (/api/app/mesh-reports from
    builds before it, unverifiable) or `connect`.
    """
    __tablename__ = "safety_reports"
    id = Column(Integer, primary_key=True, index=True)
    client_report_id = Column(String)
    source = Column(String, index=True)
    reporter_email = Column(String, index=True)
    reported_email = Column(String, nullable=True, index=True)
    reported_key = Column(String, nullable=True, index=True)
    reason = Column(String)
    note = Column(Text, nullable=True)
    context = Column(String, nullable=True)
    captured_at = Column(String)
    created_at = Column(String)
    status = Column(String, default="Open", index=True)
    assigned_to = Column(String, nullable=True)
    resolution = Column(Text, nullable=True)
    resolved_at = Column(String, nullable=True)
    evidence_count = Column(Integer, default=0)
    evidence_verified = Column(Boolean, default=False)
    __table_args__ = (UniqueConstraint('reporter_email', 'client_report_id',
                                       name='_safety_report_client_uc'),)

class SafetyEvidence(Base):
    """One reported message, wrapped at rest (key_service.wrap_evidence).

    `sig_valid`: the reported key signed exactly this. `recipient_bound`: it
    was addressed to one of the reporter's own keys, so it was said TO them,
    not forwarded from someone else's conversation. `purge_after` is set when
    the case closes; the retention sweep deletes the row once it passes.
    """
    __tablename__ = "safety_evidence"
    id = Column(Integer, primary_key=True, index=True)
    report_id = Column(Integer, index=True)
    kind = Column(String)          # message | request | legacy_text | quote
    wrapped = Column(Text)
    sig_valid = Column(Boolean, default=False)
    recipient_bound = Column(Boolean, default=False)
    sha256 = Column(String)
    sent_at = Column(String, nullable=True)
    created_at = Column(String)
    purge_after = Column(String, nullable=True, index=True)

class RiskSignal(Base):
    """Something a rule noticed, never a verdict: a count with a kind.

    Phones only send these attached to a block or a report the person made,
    so the server never learns who simply met whom.
    """
    __tablename__ = "risk_signals"
    id = Column(Integer, primary_key=True, index=True)
    subject_email = Column(String, nullable=True, index=True)
    subject_key = Column(String, nullable=True, index=True)
    kind = Column(String)
    count = Column(Integer, default=1)
    weight = Column(Float, default=1.0)
    source = Column(String)        # block | report | server
    report_id = Column(Integer, nullable=True)
    created_at = Column(String)

class ModerationAction(Base):
    """A moderator's decision: a confirmed violation and what follows from it.

    `kind` is proportionate, smallest first: warning, nearby_restricted (no
    new Nearby certificates, no linking), connect_restricted (no sending on
    Connect), suspended (no sign-in). `reason` is shown to the person;
    `internal_note` never is. An action ends when it expires or is revoked,
    and each may be appealed once (ModerationAppeal).
    """
    __tablename__ = "moderation_actions"
    id = Column(Integer, primary_key=True, index=True)
    subject_email = Column(String, index=True)
    kind = Column(String, index=True)
    category = Column(String)
    reason = Column(Text)
    internal_note = Column(Text, nullable=True)
    report_ids = Column(Text, default="[]")
    actor = Column(String)
    created_at = Column(String)
    expires_at = Column(String, nullable=True)
    revoked_at = Column(String, nullable=True)
    revoked_by = Column(String, nullable=True)
    revoke_reason = Column(Text, nullable=True)
    # True when this suspension is what set users.status to Suspended. Only
    # then may its ending set the account Active again -- a suspension made by
    # hand on the Users page belongs to that admin, not to an expiry date.
    applied_status = Column(Boolean, default=False)
    # The photo-report case it was taken from, if any (_LATE_ADDITIVE_COLUMNS).
    case_id = Column(Integer, nullable=True)

class ModerationAppeal(Base):
    """One appeal against one action -- unique, so a decision is final."""
    __tablename__ = "moderation_appeals"
    id = Column(Integer, primary_key=True, index=True)
    action_id = Column(Integer, unique=True, index=True)
    user_email = Column(String, index=True)
    text = Column(Text)
    status = Column(String, default="Open", index=True)
    created_at = Column(String)
    decided_by = Column(String, nullable=True)
    decided_at = Column(String, nullable=True)
    decision_note = Column(Text, nullable=True)

# ── Who owns a row: the account, never the address ─────────────────────────
# Every column that names a person by address, and what an address change does
# with it (design: .claude/workflow/account-id-ownership/design.md). A rename
# used to move users.email and nothing else, so the renamed admin lost their
# data and the next holder of the old address inherited it.
#   ACCOUNT  users.email itself.
#   OWNED    the row also carries user_id, and that is the owner; the address
#            is a copy. Reads go by user_id. A rename refreshes the copy.
#   MOVED    still keyed by address (mostly two-party references). A rename
#            moves these to the new address, under the exclusive address lock.
#   HISTORY  the address as it was at the time; never rewritten.
# test_account_ownership fails on any address column missing from this list.
ACCOUNT_EMAIL_COLUMNS = [
    (User, "email", "ACCOUNT"),
    (SavedItinerary, "user_email", "OWNED"),
    (SavedPlace, "user_email", "OWNED"),
    (PlaceVisit, "user_email", "OWNED"),
    (VisitPhoto, "user_email", "OWNED"),
    (PlaceRating, "user_email", "OWNED"),
    (UserCoin, "user_email", "OWNED"),
    (GeneratedItinerary, "user_email", "OWNED"),
    (BehaviourEvent, "user_email", "OWNED"),
    (UserPreferenceProfile, "user_email", "OWNED"),
    (LoginEvent, "user_email", "OWNED"),
    (AppFeedback, "user_email", "OWNED"),
    (AppFeedback, "assignee_email", "MOVED"),
    (ConnectProfile, "user_email", "MOVED"),
    (SwipeAction, "swiper_email", "MOVED"),
    (SwipeAction, "target_email", "MOVED"),
    (ConnectMatch, "user_a", "MOVED"),
    (ConnectMatch, "user_b", "MOVED"),
    (ConnectMessage, "sender_email", "MOVED"),
    (UserMasterKey, "user_email", "MOVED"),
    (ChatKey, "user_email", "MOVED"),
    (MessageLike, "user_email", "MOVED"),
    (ConnectReport, "reporter_email", "MOVED"),
    (ConnectReport, "reported_email", "MOVED"),
    (MeshReport, "reporter_email", "MOVED"),
    (ConnectBlock, "blocker_email", "MOVED"),
    (ConnectBlock, "blocked_email", "MOVED"),
    (ConnectImageHash, "user_email", "MOVED"),
    (ConnectNotification, "user_email", "MOVED"),
    (IntroMessage, "sender_email", "MOVED"),
    (IntroMessage, "target_email", "MOVED"),
    (ConnectMute, "user_email", "MOVED"),
    (NearbyDeviceKey, "user_email", "MOVED"),
    (NearbyKeyChallenge, "user_email", "MOVED"),
    (NearbyPreference, "user_email", "MOVED"),
    (NearbyBlock, "blocker_email", "MOVED"),
    (NearbyBlock, "blocked_email", "MOVED"),
    (NearbyLinkConsent, "uploaded_by", "MOVED"),
    (SafetyReport, "reporter_email", "MOVED"),
    (SafetyReport, "reported_email", "MOVED"),
    (SafetyReport, "assigned_to", "MOVED"),
    (RiskSignal, "subject_email", "MOVED"),
    (ModerationAction, "subject_email", "MOVED"),   # a ban follows the account
    (ModerationAppeal, "user_email", "MOVED"),
    (Referral, "referrer_email", "MOVED"),
    (Referral, "referred_email", "MOVED"),
    (SupportMessage, "user_email", "MOVED"),
    (SupportThread, "user_email", "MOVED"),
    (SupportThread, "assignee_email", "MOVED"),
    (PhotoReport, "assignee_email", "MOVED"),
    (SupportConversation, "assignee_email", "MOVED"),
    (PushDevice, "user_email", "MOVED"),
    (Place, "created_by", "MOVED"),
    (AuditLog, "actor", "HISTORY"),
    (AuditLog, "target", "HISTORY"),
    (FeedbackEvent, "actor", "HISTORY"),
    (ModerationAction, "actor", "HISTORY"),
    (ModerationAction, "revoked_by", "HISTORY"),
    (ModerationAppeal, "decided_by", "HISTORY"),
    (SupportMessage, "author_email", "HISTORY"),
    (CaseEvent, "actor", "HISTORY"),
    (InternalNote, "author_email", "HISTORY"),
    (LoginCode, "email", "HISTORY"),            # #92 burns both addresses' codes
    (DeletedAccount, "email", "HISTORY"),       # anti-farming ledger; work binds to user_id
    (DeletionRequest, "email", "HISTORY"),
    (AdminEmailChange, "old_email", "HISTORY"),
    (AdminEmailChange, "new_email", "HISTORY"),
    (OwnershipReview, "address", "HISTORY"),
    (OwnershipReview, "resolved_by", "HISTORY"),
    (AddressEvent, "address", "HISTORY"),
]
OWNED_MODELS = [m for m, _c, kind in ACCOUNT_EMAIL_COLUMNS if kind == "OWNED"]

# ── Addresses changing hands ────────────────────────────────────────────────
# An address is taken (a new account, a rename's new address) or released (a
# rename's old one). Three rules keep anything from following the address
# instead of the account:
#   * taking one: _claim_address refuses an address that still has anything
#     attached -- an account, leftovers in a MOVED or OWNED table, unsettled
#     deletion work -- or that was released less than ADDRESS_REUSE_FENCE_S ago,
#     longer than a cached session check lives (_TV_TTL_S);
#   * the rename and the taking hold the address's advisory lock exclusively;
#   * every write naming an address holds it shared (_guard_address_writes), and
#     is refused if the address moved after the writer's session began, or was
#     released and nobody holds it now. So a write racing a rename either lands
#     before it and is moved with everything else, or is refused.
ADDRESS_REUSE_FENCE_S = 120
_ADDRESS_LOCK_NS = 0x476F4164        # "GoAd"; the two-int key space, like the chat-key lock

_LIVE_REF_COLUMNS: dict = {}
for _m, _c, _k in ACCOUNT_EMAIL_COLUMNS:
    if _k in ("OWNED", "MOVED"):
        _LIVE_REF_COLUMNS.setdefault(_m, []).append(_c)

class AddressInMotion(HTTPException):
    """A write named an address that changed hands under it. Retryable: the
    retry reads the address afresh."""
    def __init__(self):
        super().__init__(status_code=409,
                         detail="Please try again in a moment.")

# The one answer to an address that cannot be taken, on every path that takes
# one (signup, admin create-user, the login-email change): 409, an account-state
# conflict rather than bad input, and the same words whatever the reason, since
# the reason would say whose data is there. The reason goes to the audit log.
ADDRESS_UNAVAILABLE = ("This email can't be used for an account yet. "
                       "Contact support.")

def _norm_address(address) -> str:
    return (address or "").strip().lower() if isinstance(address, str) else ""

def _lock_address(db: Session, address: str, shared: bool) -> None:
    """The address's transaction-scoped advisory lock (Postgres; SQLite has one
    writer anyway). Shared for writers, exclusive for taking and releasing."""
    if db.get_bind().dialect.name != "postgresql":
        return
    fn = "pg_advisory_xact_lock_shared" if shared else "pg_advisory_xact_lock"
    db.execute(text(f"SELECT {fn}(:ns, hashtext(:a))"),
               {"ns": _ADDRESS_LOCK_NS, "a": address})

def _hold_account_address(db: Session, uid: int, address: str) -> None:
    """For a write naming `address` that never reaches the flush (a Core
    insert, which _guard_address_writes cannot see): hold the address shared,
    under the key the rename holds exclusively, until the caller's commit, and
    409 (AddressInMotion, with nothing written) unless account `uid` holds it
    now. One lock, taken before the account row is read, which is the order
    the rename takes them in (_move_account_email, then users FOR UPDATE), so
    the two cannot deadlock. The read needs no row lock: users.email only
    changes under the exclusive address lock, so once this lock is held what
    the read sees stays true until the commit."""
    a = _norm_address(address)
    _lock_address(db, a, shared=True)
    held = db.query(User.email).filter(User.id == uid).scalar()
    if not a or _norm_address(held) != a:
        db.rollback()                       # releases the lock
        raise AddressInMotion()

def _record_address_event(db: Session, address: str, kind: str,
                          user_id: Optional[int]) -> None:
    """Note that `address` was taken or released. This session's own writes
    under it are then exempt from _guard_address_writes."""
    address = _norm_address(address)
    db.add(AddressEvent(address=address, kind=kind, user_id=user_id,
                        at=time.time()))
    db.info.setdefault("own_address_events", set()).add(address)

def _address_blockers(db: Session, address: str,
                      acquirer_id: Optional[int] = None) -> List[str]:
    """Why `address` cannot be taken now, or [] when it can. `acquirer_id` is
    the account taking it, when one exists already (a rename): its own rows
    are no obstacle. Compared lower-cased, as the addresses were written by
    code that did not always lower-case them."""
    a = _norm_address(address)
    out: List[str] = []
    # lower(trim()), USERS_EMAIL_INDEX's own expression: a stored " A@x" the
    # index would refuse must be a 409 here, not an IntegrityError later.
    held = db.query(User.id).filter(func.lower(func.trim(User.email)) == a)
    if acquirer_id is not None:
        held = held.filter(User.id != acquirer_id)
    if held.first() is not None:
        out.append("held")
    released = (db.query(AddressEvent.at)
                .filter(AddressEvent.address == a,
                        AddressEvent.kind == "released")
                .order_by(AddressEvent.at.desc()).first())
    if released is not None and time.time() - (released[0] or 0) < ADDRESS_REUSE_FENCE_S:
        out.append("recently_released")
    for model, col, kind in ACCOUNT_EMAIL_COLUMNS:
        if kind != "MOVED":
            continue
        column = getattr(model, col)
        if db.query(column).filter(func.lower(column) == a).first() is not None:
            out.append("moved_rows")
            break
    for model in OWNED_MODELS:
        q = db.query(model.id).filter(func.lower(model.user_email) == a)
        if acquirer_id is not None:
            q = q.filter(or_(model.user_id == None,          # noqa: E711
                             model.user_id != acquirer_id))
        if q.first() is not None:
            out.append("owned_rows")
            break
    else:
        # A quarantined row keeps its address only in its review
        # (account_ownership.quarantined_copy); until that is resolved, the
        # address is not free for anyone new.
        if (db.query(OwnershipReview.id)
                .filter(OwnershipReview.address == a,
                        OwnershipReview.resolved_at == None)     # noqa: E711
                .first() is not None):
            out.append("owned_rows")
    if (db.query(DeletedAccount.id)
            .filter(func.lower(DeletedAccount.email) == a,
                    or_(DeletedAccount.restored == False,      # noqa: E712
                        DeletedAccount.restored == None),      # noqa: E711
                    DeletedAccount.purged_at == None)          # noqa: E711
            .first() is not None):
        out.append("deletion_pending")
    return out

def _claim_address(db: Session, address: str,
                   acquirer_id: Optional[int] = None,
                   actor: str = "system") -> None:
    """Hold `address` exclusively for the caller's transaction, or 409 when it
    still has anything attached (_address_blockers). The caller commits."""
    a = _norm_address(address)
    _lock_address(db, a, shared=False)
    blockers = _address_blockers(db, a, acquirer_id)
    if blockers:
        raise _acquisition_held(db, a, blockers, actor=actor)

def _acquisition_held(db: Session, address: str, reasons: List[str],
                      context: str = "", actor: str = "system") -> HTTPException:
    """Roll back (which releases the address lock), audit why, and return the
    409 for the caller to raise: ADDRESS_UNAVAILABLE, whatever the reasons."""
    db.rollback()
    _audit(actor, "address_acquisition_held", target=_norm_address(address),
           detail=context + ",".join(reasons), severity="warning")
    return HTTPException(status_code=409, detail=ADDRESS_UNAVAILABLE)

def _session_opened(session, transaction, connection) -> None:
    session.info.setdefault("opened_at", time.time())

def _guard_address_writes(session, flush_context, instances) -> None:
    """Every write naming an address, from every path: the listener is on the
    session factory, so a background job cannot forget it either."""
    from sqlalchemy import inspect as _sa_inspect
    addresses = set()
    for obj in list(session.new) + list(session.dirty):
        cols = _LIVE_REF_COLUMNS.get(type(obj))
        if not cols:
            continue
        fresh = obj in session.new
        state = _sa_inspect(obj)
        for col in cols:
            if fresh:
                value = getattr(obj, col, None)
            else:
                added = state.attrs[col].history.added
                if not added:
                    continue
                value = added[-1]
            a = _norm_address(value)
            if "@" in a:
                addresses.add(a)
    own = session.info.get("own_address_events", set())
    opened = session.info.get("opened_at", time.time())
    for a in sorted(addresses - own):
        _lock_address(session, a, shared=True)
        last = (session.query(AddressEvent.kind, AddressEvent.at)
                .filter(AddressEvent.address == a)
                .order_by(AddressEvent.at.desc(), AddressEvent.id.desc())
                .first())
        if last is None:
            continue
        if (last[1] or 0) >= opened:
            raise AddressInMotion()     # moved under this writer
        if last[0] == "released" and _account_id(session, a) is None:
            raise AddressInMotion()     # an address its account has left

from sqlalchemy import event as _sa_event
_sa_event.listen(SessionLocal, "after_begin", _session_opened)
_sa_event.listen(SessionLocal, "before_flush", _guard_address_writes)

def _move_account_email(db: Session, user: "User", old_email: str,
                        new_email: str) -> None:
    """Everything an address change does to the data, in the caller's
    transaction (the caller then sets users.email and commits).

    OWNED rows keep their owner -- it is user_id -- and only their address copy
    is refreshed, which keeps the email-unique indexes free for whoever takes
    the old address next. MOVED rows are re-keyed to the new address. HISTORY
    keeps what it said. Both addresses are held exclusively first, so a write
    racing this either committed before it (and is moved with the rest) or is
    refused by _guard_address_writes.

    Refuses, with nothing written, when the new address still has anything
    attached, or when the Connect master key cannot be unwrapped: its wrapping
    is derived from the address, so a key that did not move is chats lost.
    """
    old, new = _norm_address(old_email), _norm_address(new_email)
    for address in sorted({old, new}):
        _lock_address(db, address, shared=False)
    blockers = _address_blockers(db, new, acquirer_id=user.id)
    if blockers:
        raise _acquisition_held(db, new, blockers, "rename: ")
    key = (db.query(UserMasterKey)
           .filter(func.lower(UserMasterKey.user_email) == old).first())
    if key is not None:
        master = key_service.unwrap_master(old, key.wrapped_key)
        if master is None:
            db.rollback()
            raise HTTPException(
                status_code=409,
                detail="This account's chat keys could not be moved, so nothing "
                       "was changed. Contact the GoYo team.")
        (db.query(UserMasterKey).filter(UserMasterKey.id == key.id)
           .update({UserMasterKey.user_email: new,
                    UserMasterKey.wrapped_key: key_service.wrap_master(new, master)},
                   synchronize_session=False))
    # Phones go rather than move: every session of the account ends with the
    # rename, and _bump_token_version, which takes them for a revocation, looks
    # under the address the account holds when it runs -- by then, none.
    (db.query(PushDevice).filter(func.lower(PushDevice.user_email) == old)
       .delete(synchronize_session=False))
    for model, col, kind in ACCOUNT_EMAIL_COLUMNS:
        if kind != "MOVED" or model in (UserMasterKey, PushDevice):
            continue
        column = getattr(model, col)
        (db.query(model).filter(func.lower(column) == old)
           .update({column: new}, synchronize_session=False))
    # Matches are looked up by the sorted pair; the move may have broken it.
    for mid, a, b in (db.query(ConnectMatch.id, ConnectMatch.user_a,
                               ConnectMatch.user_b)
                      .filter(or_(ConnectMatch.user_a == new,
                                  ConnectMatch.user_b == new)).all()):
        if (a or "") > (b or ""):
            (db.query(ConnectMatch).filter(ConnectMatch.id == mid)
               .update({ConnectMatch.user_a: b, ConnectMatch.user_b: a},
                       synchronize_session=False))
    for model in OWNED_MODELS:
        (db.query(model).filter(model.user_id == user.id)
           .update({model.user_email: new}, synchronize_session=False))
    user.email_since = int(time.time())
    _record_address_event(db, old, "released", user.id)
    _record_address_event(db, new, "acquired", user.id)

def account_cutover_status(db: Session) -> dict:
    """Whether address changes may run: the account-ID cutover is finished.

    The rollback table in design.md says why each matters. Renames stay off
    (409) until every check holds; nothing here repairs anything."""
    from sqlalchemy import inspect as _sa_inspect
    pending = {m.__tablename__: db.query(m).filter(m.owner_state == None).count()   # noqa: E711
               for m in OWNED_MODELS}
    present = set()
    inspector = _sa_inspect(db.get_bind())
    for _name, table, _cols in _ADDITIVE_UNIQUE_INDEXES:
        present |= {i["name"] for i in inspector.get_indexes(table)}
    vault = db.query(GlobalVault).first()
    in_wallets = int(db.query(func.coalesce(func.sum(UserCoin.coins), 0)).scalar() or 0)
    checks = {
        "backfill_complete": not any(pending.values()),
        "unique_indexes": all(n in present for n, _t, _c in _ADDITIVE_UNIQUE_INDEXES),
        "wallets_v2": (WALLET_SEAL_V2 and db.query(UserCoin).filter(
            UserCoin.owner_state == account_ownership.OWNED,
            or_(UserCoin.seal_version == None,          # noqa: E711
                UserCoin.seal_version != 2)).count() == 0),
        "vault_balanced": (vault is not None and (vault.total_minted or 0)
                           == (vault.coins or 0) + in_wallets),
        "deletions_bound": db.query(DeletedAccount).filter(
            DeletedAccount.user_id == None,                # noqa: E711
            or_(DeletedAccount.restored == False,          # noqa: E712
                DeletedAccount.restored == None),          # noqa: E711
            DeletedAccount.purged_at == None).count() == 0,  # noqa: E711
    }
    return {"ok": all(checks.values()), "checks": checks, "pending": pending}

_schema_lock = _begin_schema_lock(engine)   # see _SCHEMA_LOCK_KEY
Base.metadata.create_all(bind=engine)

# Column migrations for databases created before these fields existed.
with engine.connect() as _conn:
    for _stmt in (
        "ALTER TABLE places ADD COLUMN created_by VARCHAR",
        "ALTER TABLE places ADD COLUMN rejection_reason VARCHAR",
        "ALTER TABLE connect_profiles ADD COLUMN show_gender BOOLEAN DEFAULT 1",
        "ALTER TABLE connect_profiles ADD COLUMN job_title VARCHAR",
        "ALTER TABLE connect_profiles ADD COLUMN work VARCHAR",
        "ALTER TABLE connect_profiles ADD COLUMN education VARCHAR",
        "ALTER TABLE connect_profiles ADD COLUMN languages VARCHAR",
        "ALTER TABLE connect_profiles ADD COLUMN ethnicity VARCHAR",
        "ALTER TABLE connect_profiles ADD COLUMN diet VARCHAR",
        "ALTER TABLE connect_profiles ADD COLUMN dob VARCHAR",
        "ALTER TABLE connect_profiles ADD COLUMN drinking VARCHAR DEFAULT 'Prefer not to say'",
        "ALTER TABLE connect_profiles ADD COLUMN smoking VARCHAR DEFAULT 'Prefer not to say'",
        "ALTER TABLE connect_profiles ADD COLUMN drugs VARCHAR DEFAULT 'Prefer not to say'",
        "ALTER TABLE connect_profiles ADD COLUMN show_job_title BOOLEAN DEFAULT 1",
        "ALTER TABLE connect_profiles ADD COLUMN show_work BOOLEAN DEFAULT 1",
        "ALTER TABLE connect_profiles ADD COLUMN show_education BOOLEAN DEFAULT 1",
        "ALTER TABLE connect_profiles ADD COLUMN show_languages BOOLEAN DEFAULT 1",
        "ALTER TABLE connect_profiles ADD COLUMN show_ethnicity BOOLEAN DEFAULT 1",
        "ALTER TABLE connect_profiles ADD COLUMN show_diet BOOLEAN DEFAULT 1",
        "ALTER TABLE connect_profiles ADD COLUMN show_drinking BOOLEAN DEFAULT 1",
        "ALTER TABLE connect_profiles ADD COLUMN show_smoking BOOLEAN DEFAULT 1",
        "ALTER TABLE connect_profiles ADD COLUMN show_drugs BOOLEAN DEFAULT 1",
        "ALTER TABLE connect_profiles ADD COLUMN user_id INTEGER REFERENCES users(id)",
        "UPDATE connect_profiles SET user_id = (SELECT id FROM users WHERE users.email = connect_profiles.user_email) WHERE user_id IS NULL",
        "ALTER TABLE users ADD COLUMN dob VARCHAR",
        "ALTER TABLE users ADD COLUMN gender VARCHAR",
        "UPDATE users SET dob = (SELECT dob FROM connect_profiles WHERE connect_profiles.user_email = users.email) WHERE dob IS NULL",
        "UPDATE users SET gender = (SELECT gender FROM connect_profiles WHERE connect_profiles.user_email = users.email) WHERE gender IS NULL",
        # Connect profiles gained an opaque public id, and swipes gained the
        # source + dwell columns behind the daily like limits.
        "ALTER TABLE connect_profiles ADD COLUMN public_id VARCHAR",
        # DEFAULT FALSE, not DEFAULT 0: Postgres rejects an integer literal for
        # a boolean, the ALTER then fails, and the try/except around this list
        # swallows it — leaving the model expecting a column the table has not
        # got. Caught in production; verify new columns after every deploy.
        "ALTER TABLE connect_messages ADD COLUMN encrypted BOOLEAN DEFAULT FALSE",
        "ALTER TABLE connect_swipes ADD COLUMN source VARCHAR DEFAULT 'deck'",
        "ALTER TABLE connect_swipes ADD COLUMN dwell_ms INTEGER",
        # Notifications linger for an hour after viewing instead of being
        # deleted, and team notices are pinned until cleared by hand.
        "ALTER TABLE connect_notifications ADD COLUMN seen_at VARCHAR",
        "ALTER TABLE connect_notifications ADD COLUMN pinned BOOLEAN DEFAULT FALSE",
        # Voice notes: the encrypted audio object and how long it runs.
        "ALTER TABLE connect_messages ADD COLUMN audio_url VARCHAR",
        "ALTER TABLE connect_messages ADD COLUMN audio_secs INTEGER",
        "ALTER TABLE connect_messages ADD COLUMN reply_to_id INTEGER",
        "ALTER TABLE connect_messages ADD COLUMN edited_at VARCHAR",
        "ALTER TABLE connect_messages ADD COLUMN deleted_at VARCHAR",
        # Email codes gained a purpose ("admin" sign-in vs "signup" confirmation).
        "ALTER TABLE login_codes ADD COLUMN purpose VARCHAR DEFAULT 'admin'",
        "UPDATE login_codes SET purpose = 'admin' WHERE purpose IS NULL",
        # Deletion now erases personal data 30 days in; this records when.
        # Left NULL on existing rows on purpose: any account already past its
        # restore window is then swept on the next startup.
        "ALTER TABLE deleted_accounts ADD COLUMN purged_at VARCHAR",
        # Connect chats moved from per-device X25519 identities to per-
        # conversation keys held in connect_chat_keys, so the published public
        # key has nothing left to do. Dropping it rather than leaving it to rot
        # keeps the table honest: a column nobody writes is one somebody later
        # mistakes for live data. What it held was public halves whose private
        # counterparts are long gone, so nothing recoverable goes with it.
        #
        # DROP COLUMN needs SQLite 3.35+; on an older one this fails and the
        # rollback below leaves the column in place, which is harmless.
        "ALTER TABLE connect_profiles DROP COLUMN identity_key",
        # Per-weekday hours (place_hours table) can shift a place's effective
        # closing time earlier for last admission, independent of the day.
        "ALTER TABLE places ADD COLUMN last_admission_minutes INTEGER",
    ):
        try:
            _conn.execute(text(_stmt))
            _conn.commit()
        except Exception:
            # Expected when the column already exists. Postgres marks the whole
            # transaction aborted after a failed statement, so WITHOUT this
            # rollback every later migration in the list would silently fail
            # too ("current transaction is aborted") and never apply.
            _conn.rollback()
    _apply_additive_columns(_conn, _IS_SQLITE, _LATE_ADDITIVE_COLUMNS)
_end_schema_lock(_schema_lock)

# ── Content moderation: inappropriate-language filter ────────────────────────
import re as _re

BANNED_WORDS = {
    "fuck", "shit", "bitch", "asshole", "bastard", "cunt", "dick", "pussy",
    "slut", "whore", "nigger", "nigga", "faggot", "retard", "rape", "nazi",
    "porn", "nude", "hooker", "escort", "cocaine", "heroin",
}
_LEET_MAP = str.maketrans({"0": "o", "1": "i", "3": "e", "4": "a", "5": "s",
                           "7": "t", "@": "a", "$": "s", "!": "i"})

def contains_banned_words(text: str) -> bool:
    """Normalises basic leetspeak/punctuation tricks before matching.
    Longer banned stems also catch derived forms ("fucking", "sluts")."""
    norm = _re.sub(r"[^a-z]+", " ", (text or "").lower().translate(_LEET_MAP))
    tokens = set(norm.split())
    if tokens & BANNED_WORDS:
        return True
    return any(
        len(banned) >= 4 and token.startswith(banned)
        for token in tokens
        for banned in BANNED_WORDS
    )

# ── "Is there a person in this photo?" check for the main Connect photo ──────
# Works on the uploaded BYTES, never a file path: with Cloudflare R2 enabled
# nothing is written to local disk, so the old path-based cv2.imread() always
# returned None and every main photo was rejected in production.
#
# The goal is only to keep out landscapes, memes, logos and blank images — NOT
# to demand a perfect passport shot. So it is deliberately permissive: several
# cascades, mirrored passes for side-on faces, small images upscaled so distant
# faces reach the detector's minimum, and a whole-body fallback for photos
# where the face is only a few pixels across.
# LOADED ON FIRST USE, NOT AT IMPORT. opencv, numpy, four Haar cascades and
# the HOG people detector together cost a few hundred MB resident, and every
# uvicorn worker was paying that at startup, forever, for a check that only
# runs when somebody uploads a Connect profile photo.
#
# The box is a 956 MB Oracle micro instance. Two workers each holding that
# much idle is what put it into swap and got the container OOM-killed --
# which the app saw as Caddy returning 504 in 69ms because `backend:8000`
# had stopped resolving. On a bad day a fifth to a half of all API calls
# failed that way, across every endpoint, including ones that touch no
# images at all.
_cv2 = None
_np = None
_FACE_CASCADES = None
_UPPER_BODY_CASCADE = None
_HOG_PEOPLE = None
_VISION_LOCK = threading.Lock()


def _load_vision():
    """Import the vision stack and build its detectors, once.

    Idempotent and safe to call from several request threads at once. Kept as
    one function so there is a single place that knows the cost is deferred --
    a second lazy path added elsewhere would quietly reintroduce the problem.
    """
    global _cv2, _np, _FACE_CASCADES, _UPPER_BODY_CASCADE, _HOG_PEOPLE
    if _cv2 is not None:
        return
    with _VISION_LOCK:
        if _cv2 is not None:   # another thread got here first
            return
        import cv2
        import numpy
        _FACE_CASCADES = [
            cv2.CascadeClassifier(cv2.data.haarcascades + name)
            for name in (
                "haarcascade_frontalface_default.xml",
                "haarcascade_frontalface_alt2.xml",
                "haarcascade_profileface.xml",
            )
        ]
        _UPPER_BODY_CASCADE = cv2.CascadeClassifier(
            cv2.data.haarcascades + "haarcascade_upperbody.xml")
        hog = cv2.HOGDescriptor()
        hog.setSVMDetector(cv2.HOGDescriptor_getDefaultPeopleDetector())
        _HOG_PEOPLE = hog
        _np = numpy
        # Assigned LAST: _cv2 is the flag every caller checks, so it must not
        # become non-None until everything above it is ready.
        _cv2 = cv2


def _decode_image(data: bytes):
    """Decode raw upload bytes to an OpenCV BGR image. No filesystem."""
    _load_vision()
    try:
        arr = _np.frombuffer(data, dtype=_np.uint8)
        return _cv2.imdecode(arr, _cv2.IMREAD_COLOR)
    except Exception:
        return None

def image_has_person(data: bytes) -> bool:
    """True if the image plausibly contains a person."""
    _load_vision()
    try:
        img = _decode_image(data)
        if img is None or img.size == 0:
            return False
        gray = _cv2.cvtColor(img, _cv2.COLOR_BGR2GRAY)

        # A face 30 px across in the original is undetectable; enlarging the
        # whole image makes it clear the minimum size instead of failing.
        longest = max(gray.shape[:2])
        if longest < 1000:
            factor = min(3.0, 1000.0 / max(longest, 1))
            gray = _cv2.resize(gray, None, fx=factor, fy=factor,
                               interpolation=_cv2.INTER_CUBIC)
        gray = _cv2.equalizeHist(gray)
        mirrored = _cv2.flip(gray, 1)   # profileface only matches one direction

        for cascade in _FACE_CASCADES:
            if cascade.empty():
                continue
            for candidate in (gray, mirrored):
                found = cascade.detectMultiScale(
                    candidate, scaleFactor=1.05, minNeighbors=3,
                    minSize=(24, 24))
                if len(found) > 0:
                    return True

        # No face found — accept a clear head-and-shoulders shape, which
        # covers back-turned, hatted, masked and far-away subjects.
        if not _UPPER_BODY_CASCADE.empty():
            found = _UPPER_BODY_CASCADE.detectMultiScale(
                gray, scaleFactor=1.05, minNeighbors=3, minSize=(60, 60))
            if len(found) > 0:
                return True

        # Last resort: full-body pedestrian detector, for photos taken at a
        # distance. Downscaled first — HOG is slow and needs a tall window.
        h, w = img.shape[:2]
        scale = 400.0 / max(w, 1)
        small = _cv2.resize(img, (400, max(int(h * scale), 1))) if scale < 1 else img
        if small.shape[0] >= 128 and small.shape[1] >= 64:
            rects, _ = _HOG_PEOPLE.detectMultiScale(
                small, winStride=(8, 8), padding=(8, 8), scale=1.05)
            if len(rects) > 0:
                return True
        return False
    except Exception:
        # Never block an upload because the detector itself fell over.
        return True

def _build_hog():
    """The people detector. Built by _load_vision on first use; this stays as
    a named function because the detector it returns is worth being able to
    rebuild on its own."""
    _load_vision()
    return _HOG_PEOPLE

# ── Moderation tuning ────────────────────────────────────────────────────────
TRUST_REPORT_PENALTY = 15.0
TRUST_DUPLICATE_IMAGE_PENALTY = 40.0
TRUST_SHADOWBAN_THRESHOLD = 50.0
CONNECT_GENDERS = {"male", "female", "other"}
# Accounts start at 13 (SIGNUP_MIN_AGE); meeting and messaging strangers does not.
CONNECT_MIN_AGE = 18

def _now_str():
    return datetime.now().strftime("%Y-%m-%d %H:%M:%S")

def _apply_trust_penalty(db: Session, profile: "ConnectProfile", penalty: float):
    """Trust-score-driven shadowban: penalties accumulate silently; once the
    score drops below the threshold the profile vanishes from discovery and
    its likes stop producing matches. Nothing is revealed to the user."""
    profile.trust_score = max(0.0, (profile.trust_score or 100.0) - penalty)
    if profile.trust_score < TRUST_SHADOWBAN_THRESHOLD:
        profile.shadowbanned = True
    db.commit()

def _dhash_image(data: bytes, hash_size: int = 8):
    """Perceptual difference-hash: survives re-compression/resizing, so the
    same stolen photo uploaded by a second account still collides.

    Takes bytes, not a path — with R2 the upload never touches local disk, so
    the old path-based version silently returned None and the duplicate-photo
    check never fired in production."""
    try:
        from io import BytesIO as _BIO
        with PILImage.open(_BIO(data)) as img:
            img = img.convert("L").resize((hash_size + 1, hash_size), PILImage.LANCZOS)
            pixels = list(img.get_flattened_data())
        bits = []
        for row in range(hash_size):
            for col in range(hash_size):
                left = pixels[row * (hash_size + 1) + col]
                right = pixels[row * (hash_size + 1) + col + 1]
                bits.append("1" if left > right else "0")
        return f"{int(''.join(bits), 2):016x}"
    except Exception:
        return None

def _calculate_age(dob_str: str) -> int:
    try:
        from datetime import datetime
        dob = datetime.strptime(dob_str, "%Y-%m-%d")
        today = datetime.today()
        return today.year - dob.year - ((today.month, today.day) < (dob.month, dob.day))
    except Exception:
        return 0

def _connect_age_refusal(db: Session, email: str) -> Optional[JSONResponse]:
    """The 403 for an account too young for Connect, or None to carry on.

    Reads the account's date of birth, the one sign-up checked, not the card's:
    the card's is typed on the card, so a 15-year-old could make it say 1990. An
    account with no usable date (made before sign-up asked for one) is left to
    the card's own check, as it always was."""
    if not _too_young_for_connect(db, email):
        return None
    return _refusal(403, CONNECT_ADULTS_ONLY, "adults_only")

CONNECT_ADULTS_ONLY = f"Connect is for travellers {CONNECT_MIN_AGE} and over."

def _too_young_for_connect(db: Session, email: str) -> bool:
    """True when the account's own date of birth makes it under CONNECT_MIN_AGE.
    No usable date (an account from before sign-up asked) is not a refusal."""
    # The account this spelling resolves to (exact first, never a guess
    # between case twins): `.first()` over lower(email) could read the
    # twin's date of birth.
    uid = _account_id(db, email)
    user = db.get(User, uid) if uid is not None else None
    try:
        born = datetime.strptime((user.dob or "") if user else "", "%Y-%m-%d")
    except ValueError:
        return False
    today = datetime.now()
    age = today.year - born.year - ((today.month, today.day) < (born.month, born.day))
    return age < CONNECT_MIN_AGE

def _my_profile_or_404(db: Session, email: str) -> "ConnectProfile":
    """The CALLER's own card, for every Connect action they take: a card held by
    an account under 18 (its birth date changed after the card was made) opens
    nothing. Lookups of the other person -- the one being reported, blocked or
    swiped on -- stay on _get_profile_or_404, so safety tools reach any card."""
    if _too_young_for_connect(db, email):
        raise HTTPException(status_code=403, detail=CONNECT_ADULTS_ONLY)
    return _get_profile_or_404(db, email)

def _discovery_profiles(db: Session, profiles: list) -> list:
    """`_discovery_profile` for each, in a fixed number of queries. Call it with
    the people actually being returned, after any sort and limit."""
    ids = [p.id for p in profiles]
    keys = [(p.user_id, p.user_email) for p in profiles]
    new = [p for p in profiles if not p.public_id]
    if new:
        # All at once: _public_id_for commits for each, and a commit makes
        # every profile be read again.
        for p in new:
            p.public_id = secrets.token_urlsafe(16)
        db.commit()
        db.query(ConnectProfile).filter(ConnectProfile.id.in_(ids)).all()
    users = db.query(User).filter(or_(User.id.in_([i for i, _ in keys if i]),
                                      User.email.in_([e for _, e in keys]))).all()
    by_id, by_email = {u.id: u for u in users}, {u.email: u for u in users}
    return [_discovery_profile(db, p, by_id.get(i) or by_email.get(e))
            for p, (i, e) in zip(profiles, keys)]

def _discovery_profile(db: Session, p: "ConnectProfile",
                       user: Optional["User"] = None) -> dict:
    """A profile as handed to Discover, Nearby and search.

    Identical to the normal public view minus the email address. These three
    endpoints return strangers in bulk, so leaving the address in made
    collecting them a matter of scrolling; everything the client needs to act
    (swipe, intro, report, block) now goes through the opaque handle instead.
    """
    entry = _public_profile(db, p, for_discover=True, user=user)
    entry.pop("email", None)
    # Exact date of birth too. `age` is already here, which is the whole of
    # what Discover needs, and there is no show_dob toggle beside the nine
    # other show_* flags -- so nobody ever chose to publish this.
    entry.pop("dob", None)
    # Their public key, so this device can encrypt to them without a round
    # trip. Public by design — it is useless without the private half.
    return entry

def _public_profile(db: Session, p: "ConnectProfile", for_discover: bool = False, is_owner: bool = False,
                    user: Optional["User"] = None):
    """Public view — trust score and shadowban state are moderation-internal
    and must never leak. The dp is the account picture from the profile page
    (users table); when it was never uploaded there, it stays null and the
    client shows no image. Gender is hidden in Discover when the user opted
    out via show_gender."""
    # `user`: the account, when the caller has already loaded it.
    user = user or p.user or db.query(User).filter(User.email == p.user_email).first()
    dp = user.profile_image_url if user else None
    first = (user.first_name if user and user.first_name else None) or p.display_name
    show_gender = p.show_gender if p.show_gender is not None else True

    # Check flags
    s_job = bool(p.show_job_title if p.show_job_title is not None else True)
    s_work = bool(p.show_work if p.show_work is not None else True)
    s_edu = bool(p.show_education if p.show_education is not None else True)
    s_lang = bool(p.show_languages if p.show_languages is not None else True)
    s_eth = bool(p.show_ethnicity if p.show_ethnicity is not None else True)
    s_diet = bool(p.show_diet if p.show_diet is not None else True)
    s_drink = bool(p.show_drinking if p.show_drinking is not None else True)
    s_smoke = bool(p.show_smoking if p.show_smoking is not None else True)
    s_drugs = bool(p.show_drugs if p.show_drugs is not None else True)

    job_val = p.job_title or "" if (is_owner or s_job) else ""
    work_val = p.work or "" if (is_owner or s_work) else ""
    edu_val = p.education or "" if (is_owner or s_edu) else ""
    lang_list = [l for l in (p.languages or "").split(",") if l] if (is_owner or s_lang) else []
    eth_val = p.ethnicity or "" if (is_owner or s_eth) else ""
    diet_val = p.diet or "" if (is_owner or s_diet) else ""
    drink_val = p.drinking or "Prefer not to say" if (is_owner or s_drink) else "Prefer not to say"
    smoke_val = p.smoking or "Prefer not to say" if (is_owner or s_smoke) else "Prefer not to say"
    drugs_val = p.drugs or "Prefer not to say" if (is_owner or s_drugs) else "Prefer not to say"

    return {
        # The handle clients act with. `email` is still included below for the
        # owner's own record and for builds that predate handles, but discovery
        # responses drop it — see the caller.
        "id": _public_id_for(db, p),
        "email": p.user_email,
        "first_name": first,
        "display_name": first,
        "age": p.age,
        "gender": p.gender if (show_gender or not for_discover) else None,
        "show_gender": bool(show_gender),
        "bio": p.bio or "",
        "interests": [i for i in (p.interests or "").split(",") if i],
        "home_name": p.home_name or "",
        "discoverable": bool(p.discoverable),
        "images": {
            "main": p.main_image_url,
            "dp": dp,
        },
        "job_title": job_val,
        "work": work_val,
        "education": edu_val,
        "languages": lang_list,
        "ethnicity": eth_val,
        "diet": diet_val,
        "dob": p.dob or "",
        "drinking": drink_val,
        "smoking": smoke_val,
        "drugs": drugs_val,
        "show_job_title": s_job,
        "show_work": s_work,
        "show_education": s_edu,
        "show_languages": s_lang,
        "show_ethnicity": s_eth,
        "show_diet": s_diet,
        "show_drinking": s_drink,
        "show_smoking": s_smoke,
        "show_drugs": s_drugs,
    }

# ── Opaque profile handles ───────────────────────────────────────────────────
def _public_id_for(db: Session, p: "ConnectProfile") -> str:
    """This profile's public handle, minting one on first use.

    Generated lazily rather than in a migration so existing rows pick one up
    the first time they are served, with no backfill pass to get wrong.
    """
    if not p.public_id:
        p.public_id = secrets.token_urlsafe(16)
        db.commit()
    return p.public_id

def _email_for_public_id(db: Session, public_id: str) -> Optional[str]:
    """Resolve a public handle back to the internal key. None if unknown."""
    pid = sanitize_text(public_id or "").strip()
    if not pid:
        return None
    p = (db.query(ConnectProfile)
         .filter(ConnectProfile.public_id == pid).first())
    return p.user_email if p else None

def _resolve_subject(db: Session, public_id: Optional[str],
                     label: str = "traveller") -> str:
    """The account behind a profile handle, or the 4xx to send.

    Handles only (audit 2026-10-31, finding 13). Builds from before handles were
    allowed to send the raw email they had been given, which answered "does this
    address have a Connect profile?" for anyone (a 404 or not) and let a like or a
    message be aimed at an address that was only guessed. Every build in use sends
    handles: they have since build +5 (14 August), and the oldest build seen in the
    last 45 days is +24.
    """
    if not public_id:
        raise HTTPException(status_code=400, detail=f"No {label} given")
    email = _email_for_public_id(db, public_id)
    if not email:
        raise HTTPException(status_code=404, detail=f"No such {label}")
    return email

def _refuse_if_unreachable(db: Session, target: "ConnectProfile") -> None:
    """404, the answer for a handle nobody has, when `target` has switched
    themselves off or is under a live Connect restriction.

    A handle outlives the visibility it was handed out under: without this a like
    or an intro still reached someone who had since gone invisible (audit
    2026-10-31, finding 13). Only the two that reach the person call it; a pass, a
    block and a report do not. A shadowbanned traveller stays reachable on purpose:
    their swipes and intros are dropped silently elsewhere, and a refusal here would
    tell the sender what moderation decided."""
    if (not target.discoverable
            or _live_action(db, target.user_email, "connect_restricted")
            or _live_action(db, target.user_email, "suspended")):
        raise HTTPException(status_code=404, detail="No such traveller")

# ── Daily like limits ────────────────────────────────────────────────────────
# Two separate budgets, because the two actions mean different things. A deck
# swipe is a quick yes/no on whoever comes up; a search like is aimed at a
# specific person you went looking for, which is the one worth rationing
# hardest — it is also the one that scales into unsolicited contact.
DAILY_LIKE_LIMIT = {"deck": 50, "nearby": 20, "search": 10}
# Under this, a profile cannot plausibly have been read before deciding.
CONSIDERED_DWELL_MS = 1500

def _likes_today(db: Session, email: str, source: str) -> int:
    today = datetime.now().strftime("%Y-%m-%d")
    return (db.query(SwipeAction)
            .filter(SwipeAction.swiper_email == email,
                    SwipeAction.action.in_(("like", "star")),
                    SwipeAction.source == source,
                    SwipeAction.created_at.startswith(today))
            .count())

def _like_budget(db: Session, email: str, source: str) -> dict:
    limit = DAILY_LIKE_LIMIT.get(source, DAILY_LIKE_LIMIT["deck"])
    used = _likes_today(db, email, source)
    return {"limit": limit, "used": used, "remaining": max(0, limit - used)}

def _get_profile_or_404(db: Session, email: str) -> "ConnectProfile":
    p = db.query(ConnectProfile).filter(ConnectProfile.user_email == email).first()
    if not p:
        raise HTTPException(status_code=404, detail="Connect profile not found. Create one first.")
    return p

# ── Profile detail page data ─────────────────────────────────────────────────
# First/last name and phone are the SAME fields as "Personal information" in
# account settings: they live on the users table, so editing either place
# updates both. Connect-specific fields stay on connect_profiles.
class ConnectProfileSchema(BaseModel):
    first_name: str
    last_name: str = ""
    phone: Optional[str] = None
    age: int
    gender: str
    show_gender: bool = True
    bio: str = ""
    interests: List[str] = []
    # The saved home every other traveller's Discover / Nearby measures to.
    lat: Latitude
    lon: Longitude
    location_name: str = ""
    discoverable: bool = True
    job_title: Optional[str] = ""
    work: Optional[str] = ""
    education: Optional[str] = ""
    languages: List[str] = []
    ethnicity: Optional[str] = ""
    diet: Optional[str] = ""
    dob: Optional[str] = ""
    drinking: Optional[str] = "Prefer not to say"
    smoking: Optional[str] = "Prefer not to say"
    drugs: Optional[str] = "Prefer not to say"
    show_job_title: bool = True
    show_work: bool = True
    show_education: bool = True
    show_languages: bool = True
    show_ethnicity: bool = True
    show_diet: bool = True
    show_drinking: bool = True
    show_smoking: bool = True
    show_drugs: bool = True

MAX_INTERESTS = 8
MAX_LANGUAGES = 8

# Field caps for the traveller card, mirrored in flutter_app/lib/services/
# field_limits.dart. The client stops the typing; this is what actually holds,
# because a client is a suggestion.
CONNECT_NAME_MAX = 40          # a long real name, not a paragraph
CONNECT_SHORT_TEXT_MAX = 60    # job title, employer, education, ethnicity, diet
CONNECT_BIO_MAX = 300          # unchanged; already enforced client-side
CONNECT_LOCATION_MAX = 120

@app.get("/api/connect/profile/{email}")
def get_connect_profile(email: str, request: Request,
                        db: Session = Depends(get_db)):
    """Self view — the edit form's data.

    This returns the OWNER projection: exact home coordinates, phone number,
    last name and every field the user chose to hide from others. It is
    therefore token-gated; without proof of the session it would let anyone
    who knows an email address read all of that.
    """
    require_self(request, email)
    too_young = _connect_age_refusal(db, email)
    if too_young:
        return too_young
    p = _get_profile_or_404(db, email)
    out = _public_profile(db, p, is_owner=True)
    # Self view: include the personal-information fields for the edit form.
    user = _caller_account(request, db, email)
    out["last_name"] = user.last_name if user else None
    out["phone"] = user.phone_no if user else None
    out["location_name"] = p.home_name or ""
    out["lat"] = p.home_lat
    out["lon"] = p.home_lon
    return out

@app.put("/api/connect/profile/{email}")
def upsert_connect_profile(email: str, data: ConnectProfileSchema,
                           request: Request, db: Session = Depends(get_db)):
    """Create or update your own Connect profile.

    Token-gated: the email in the path is not proof of anything, and without
    this anyone could rewrite another traveller's bio, photos, visibility
    flags and home location, or create a profile in their name."""
    require_self(request, email)
    too_young = _connect_age_refusal(db, email)
    if too_young:
        return too_young
    # The account's date of birth, once stored, is the only one: the card shows
    # it and cannot replace or clear it (corrections go through support), so a
    # date typed on the card is neither checked nor kept.
    account = _caller_account(request, db, email)
    account_dob = (account.dob or "").strip()
    calculated_age = data.age
    if account_dob:
        calculated_age = _calculate_age(account_dob)
    elif data.dob:
        calculated_age = _calculate_age(data.dob)
        if not (CONNECT_MIN_AGE <= calculated_age <= 100):
            raise HTTPException(status_code=400, detail=f"Age calculated from Date of Birth must be between {CONNECT_MIN_AGE} and 100")
    else:
        if not (CONNECT_MIN_AGE <= calculated_age <= 100):
            raise HTTPException(status_code=400, detail=f"Age must be between {CONNECT_MIN_AGE} and 100")

    if data.gender not in CONNECT_GENDERS:
        raise HTTPException(status_code=400, detail=f"Gender must be one of: {', '.join(sorted(CONNECT_GENDERS))}")
    first_name = data.first_name.strip()
    if not first_name:
        raise HTTPException(status_code=400, detail="First name is required")

    # Length caps on every free-text field.
    #
    # There were none. A traveller card accepted a name, a job title or an
    # ethnicity of any length at all -- the only bound was the database
    # column, which on Postgres VARCHAR with no size is unbounded. The bio and
    # the interest list were capped and nothing else was, so the caps read as
    # deliberate when they were just the two fields anyone had thought about.
    for _label, _value, _cap in (
        ("First name", first_name, CONNECT_NAME_MAX),
        ("Last name", data.last_name, CONNECT_NAME_MAX),
        ("Bio", data.bio, CONNECT_BIO_MAX),
        ("Job title", data.job_title, CONNECT_SHORT_TEXT_MAX),
        ("Work", data.work, CONNECT_SHORT_TEXT_MAX),
        ("Education", data.education, CONNECT_SHORT_TEXT_MAX),
        ("Ethnicity", data.ethnicity, CONNECT_SHORT_TEXT_MAX),
        ("Diet", data.diet, CONNECT_SHORT_TEXT_MAX),
        ("Location name", data.location_name, CONNECT_LOCATION_MAX),
    ):
        if _value and len(_value.strip()) > _cap:
            raise HTTPException(
                status_code=400,
                detail=f"{_label} is too long ({_cap} characters max)")

    # The phone number.
    #
    # This field reached the database unchecked: the route never called
    # validate_phone, which every other phone entry point does, so a traveller
    # card accepted "12345678901234567890" or a line of letters and stored it.
    # PHONE_RE allows an optional +, then 6-20 characters of digits, spaces,
    # hyphens and brackets.
    phone = validate_phone(data.phone or "")

    # Languages: same treatment the interest list already had.
    languages = []
    for _raw in data.languages:
        _lang = _raw.strip()
        if not _lang or _lang.lower() in {x.lower() for x in languages}:
            continue
        if len(_lang) > CONNECT_SHORT_TEXT_MAX:
            raise HTTPException(
                status_code=400,
                detail=f"Language '{_lang[:24]}…' is too long")
        if contains_banned_words(_lang):
            raise HTTPException(
                status_code=400,
                detail=f"Language '{_lang}' contains inappropriate language")
        languages.append(_lang)
    if len(languages) > MAX_LANGUAGES:
        raise HTTPException(
            status_code=400,
            detail=f"Up to {MAX_LANGUAGES} languages allowed")

    # Language moderation on every free-text field.
    for label, value in (
        ("First name", first_name),
        ("Last name", data.last_name),
        ("Bio", data.bio),
        ("Job title", data.job_title),
        ("Work", data.work),
        ("Education", data.education),
        ("Ethnicity", data.ethnicity),
        ("Diet", data.diet)
    ):
        if value and contains_banned_words(value):
            raise HTTPException(status_code=400, detail=f"{label} contains inappropriate language")

    # Interests: dedup, cap at 8, moderate each.
    interests = []
    for raw in data.interests:
        i = raw.strip()
        if not i or i.lower() in {x.lower() for x in interests}:
            continue
        if len(i) > 24:
            raise HTTPException(status_code=400, detail=f"Interest '{i}' is too long (24 chars max)")
        if contains_banned_words(i):
            raise HTTPException(status_code=400, detail=f"Interest '{i}' contains inappropriate language")
        interests.append(i)
    if len(interests) > MAX_INTERESTS:
        raise HTTPException(status_code=400, detail=f"Up to {MAX_INTERESTS} interests allowed")

    p = db.query(ConnectProfile).filter(ConnectProfile.user_email == email).first()
    if not p:
        p = ConnectProfile(user_email=email, created_at=_now_str())
        db.add(p)
    p.display_name = first_name
    p.age = calculated_age
    p.gender = data.gender
    p.show_gender = data.show_gender
    p.bio = data.bio.strip()
    p.interests = ",".join(interests)
    p.home_lat = data.lat
    p.home_lon = data.lon
    # home_name is shown to other travellers, so never store what the client
    # sent verbatim — it can be a full street address. Derive a city-level
    # label from the coordinates instead. The precise lat/lon are kept for
    # distance filtering but are not exposed by _public_profile.
    p.home_name = coarsen_place_label(data.location_name, data.lat, data.lon)
    p.discoverable = data.discoverable

    # Save new fields
    p.job_title = data.job_title.strip() if data.job_title else ""
    p.work = data.work.strip() if data.work else ""
    p.education = data.education.strip() if data.education else ""
    p.languages = ",".join(languages)
    p.ethnicity = data.ethnicity.strip() if data.ethnicity else ""
    p.diet = data.diet.strip() if data.diet else ""
    if account_dob:
        p.dob = account_dob
        p.age = _calculate_age(account_dob)
    else:
        p.dob = data.dob.strip() if data.dob else ""
    p.drinking = data.drinking.strip() if data.drinking else "Prefer not to say"
    p.smoking = data.smoking.strip() if data.smoking else "Prefer not to say"
    p.drugs = data.drugs.strip() if data.drugs else "Prefer not to say"
    p.show_job_title = data.show_job_title
    p.show_work = data.show_work
    p.show_education = data.show_education
    p.show_languages = data.show_languages
    p.show_ethnicity = data.show_ethnicity
    p.show_diet = data.show_diet
    p.show_drinking = data.show_drinking
    p.show_smoking = data.show_smoking
    p.show_drugs = data.show_drugs

    # Keep account settings in sync — these are the same personal-info fields.
    user = account                      # the token's account, read above
    if user:
        p.user_id = user.id
        user.first_name = first_name
        user.last_name = data.last_name.strip()
        if data.phone is not None:
            # The validated value, not the raw one -- this is the traveller's
            # account phone number, shared with the personal-info screen.
            user.phone_no = phone
        if not account_dob and p.dob:
            user.dob = p.dob      # an account with no date takes the card's, once
        user.gender = data.gender

    db.commit()
    db.refresh(p)
    return _public_profile(db, p, is_owner=True)

@app.post("/api/connect/profile/{email}/image")
def upload_connect_image(email: str, category: str, request: Request,
                         file: UploadFile = File(...),
                         db: Session = Depends(get_db)):
    """Replace one of your own Connect photos. Token-gated — otherwise anyone
    could swap another traveller's pictures, and the replaced image is deleted
    from storage, so it would be destructive as well."""
    require_self(request, email)
    if category not in ("main", "profile", "traveler"):
        raise HTTPException(status_code=400, detail="category must be main, profile or traveler")
    p = _my_profile_or_404(db, email)

    # Read the ORIGINAL bytes once and run every check on them, before storing
    # anything. Full resolution helps the detector (save_upload_image
    # downscales to 1600 px), and with R2 there is no local file to inspect
    # afterwards anyway.
    raw = file.file.read(MAX_UPLOAD_BYTES + 1)
    file.file.seek(0)
    # Judged before anything decodes it (audit 2026-10-31, finding 10): the detector
    # below is OpenCV, which takes any format and any size it is handed.
    _check_image_bytes(raw)

    # The main Connect photo has to show an actual person — this keeps out
    # landscapes, logos and memes, not imperfect selfies.
    if category == "main" and not image_has_person(raw):
        raise HTTPException(
            status_code=400,
            detail="We couldn't find a person in that photo. Your main photo "
                   "should show you — try one where you're a bit closer to the "
                   "camera.",
        )

    owner = (db.query(User.id)
             .filter(func.lower(User.email) == email.strip().lower()).first())
    url, _ = _store_upload(file, personal=True, gate=_own_photo_gate(
        "connect_photo", owner[0] if owner else None,
        source=None if owner else "profile:" + hashlib.sha256(
            email.strip().lower().encode()).hexdigest()[:16]))

    # Scammer detection: the same perceptual hash on a *different* account
    # means this uploader is reusing someone else's photos.
    img_hash = _dhash_image(raw)
    if img_hash:
        clash = (
            db.query(ConnectImageHash)
            .filter(ConnectImageHash.image_hash == img_hash,
                    ConnectImageHash.user_email != email)
            .first()
        )
        db.add(ConnectImageHash(user_email=email, category=category,
                                image_hash=img_hash, created_at=_now_str()))
        db.commit()
        if clash:
            _apply_trust_penalty(db, p, TRUST_DUPLICATE_IMAGE_PENALTY)

    if category == "main":
        old_img, p.main_image_url = p.main_image_url, url
    elif category == "profile":
        old_img, p.profile_image_url = p.profile_image_url, url
    else:
        old_img, p.traveler_image_url = p.traveler_image_url, url
    # The replaced Connect photo is queued in the commit that lets go of it.
    job = (enqueue_media_deletion(db, [old_img], reason="connect_photo_replaced")
           if old_img and old_img != url else None)
    job_id = job.id if job is not None else None
    db.commit()
    _run_media_job_now(job_id)
    return {"url": url, "category": category}

@app.get("/api/app/geocode")
def app_geocode(request: Request, q: str):
    """Resolve a place/area name to a coordinate — powers the Connect
    'my neighbourhood' search (and any searchable-location field)."""
    _ration("geo", request, _GEO_ACCOUNT_LIMIT, _GEO_IP_LIMIT, _GEO_WINDOW_S)
    q = (q or "").strip()
    if len(q) < 2:
        raise HTTPException(status_code=400, detail="Type at least 2 characters")
    cands = geocode_area_candidates(q)
    if not cands:
        raise HTTPException(status_code=404, detail=f'Couldn\'t find "{q}"')
    top = cands[0]
    return {"name": top["name"], "latitude": top["lat"], "longitude": top["lon"]}

@app.get("/api/app/areas/search")
def app_areas_search(request: Request, q: str, db: Session = Depends(get_db)):
    """Resolve free text to up to 8 candidate areas for the itinerary wizard's
    "where do you want to go" step (Edinburgh, London, Glasgow…), each tagged
    with how many approved GoYo places actually fall inside that area's real
    boundary. Unlike `/api/app/geocode` (single best match, no OSM ids) this
    hands back enough per-candidate detail — osm_type/osm_id, bbox — for the
    planner to later fetch that same area's polygon and discover spots inside
    it. `spot_count` lets a traveller see an empty area is empty *before*
    planning a trip into it, which matters while production has few
    approved places.

    Reuses the same bbox-prefilter-then-polygon pattern as
    `search_places_in_area`: `fetch_area_polygon` is a network call, so it is
    only made for candidates whose bounding box already contains an approved
    place.
    """
    _ration("geo", request, _GEO_ACCOUNT_LIMIT, _GEO_IP_LIMIT, _GEO_WINDOW_S)
    q = (q or "").strip()
    if len(q) < 2:
        raise HTTPException(status_code=400, detail="Type at least 2 characters")

    # geocode_area_candidates already swallows Nominatim errors and returns
    # [] on failure, so a search outage degrades to an empty (200) list here.
    areas = []
    for geo in geocode_area_candidates(q)[:8]:
        bounds = _candidate_bounds(geo)
        approved_hits = [
            p for p in _places_in_bbox(db, bounds)
            if (p.status or "approved") == "approved"
        ]

        spot_count = 0
        if approved_hits:
            # Cost control: only pay for the polygon fetch when the cheap
            # bbox prefilter found something worth checking precisely.
            polygon = fetch_area_polygon(geo.get("osm_type"), geo.get("osm_id"))
            if polygon is not None:
                spot_count = sum(
                    1 for p in approved_hits
                    if point_in_area(p.latitude, p.longitude, polygon)
                )
            # else: polygon fetch failed/unavailable — degrade to 0 rather
            # than over-count on a bbox that may span neighbouring areas.

        area = {
            "name": geo["name"],
            "osm_type": geo.get("osm_type"),
            "osm_id": geo.get("osm_id"),
            "bbox": list(bounds),
            "lat": geo["lat"],
            "lon": geo["lon"],
            "spot_count": spot_count,
        }
        areas.append(area)

    # Areas holding GoYo spots first, otherwise the geocoder's own order --
    # the same preference search_places_in_area applies. Quick Build takes
    # the first area with no picker, and for "lake distrcit" Photon ranks a
    # German district above the English Lake District, where the spots are.
    areas.sort(key=lambda a: a["spot_count"] == 0)
    return {"areas": areas}

# ── Discovery: spatial radius + age + gender + interest-weighted ranking ─────
# Smoking/drinking are stored as Never|Socially|Regularly|Prefer not to say.
# The discovery filter buckets them: "user" = Socially/Regularly, "non" = Never;
# "Prefer not to say" matches neither when a specific bucket is requested.
_HABIT_USER = {"socially", "regularly"}
_HABIT_NON = {"never"}

def _habit_ok(value: str, want: str) -> bool:
    want = (want or "any").lower()
    if want == "any":
        return True
    v = (value or "").strip().lower()
    if want == "user":
        return v in _HABIT_USER
    if want == "non":
        return v in _HABIT_NON
    return True

@app.get("/api/connect/discover")
def connect_discover(
    email: str,
    radius_km: float = 100.0,
    min_age: int = 18,
    max_age: int = 100,
    gender: str = "any",
    # My neighbourhood: distance is measured from here when both are given,
    # otherwise from the requester's saved home. Live/searched location is
    # resolved to lat/lon on the client (see /api/app/geocode).
    from_lat: Optional[float] = None,
    from_lon: Optional[float] = None,
    # Comma-separated allowed ethnicities; empty/"any" = open to all.
    ethnicity: str = "",
    smoking: str = "any",    # any | user | non
    drinking: str = "any",   # any | user | non
    limit: int = 25,
    recycle_passed: bool = False,
    db: Session = Depends(get_db),
):
    me = _my_profile_or_404(db, email)
    # A filter can narrow the ages shown, never open Discover to under-18 cards.
    min_age = max(min_age, CONNECT_MIN_AGE)
    my_interests = {i.lower() for i in (me.interests or "").split(",") if i}

    # Distance origin: chosen neighbourhood centre, else my saved home.
    center_lat = from_lat if from_lat is not None else me.home_lat
    center_lon = from_lon if from_lon is not None else me.home_lon

    wanted_ethnicities = {
        e.strip().lower() for e in (ethnicity or "").split(",")
        if e.strip() and e.strip().lower() != "any"
    }

    # Likes/stars stay excluded forever; passes come back when the deck runs
    # dry and the user refreshes with recycle_passed.
    my_swipes = db.query(SwipeAction).filter(SwipeAction.swiper_email == email).all()
    swiped = {
        s.target_email
        for s in my_swipes
        if s.action in ("like", "star") or not recycle_passed
    }
    reported = {
        r.reported_email
        for r in db.query(ConnectReport).filter(ConnectReport.reporter_email == email).all()
    }
    # Priority stars: anyone who starred me jumps to the top of my deck.
    blocked = _blocked_emails(db, email)   # both directions
    starred_me = {
        s.swiper_email
        for s in db.query(SwipeAction)
        .filter(SwipeAction.target_email == email, SwipeAction.action == "star")
        .all()
    }

    candidates = (
        db.query(ConnectProfile)
        .filter(
            ConnectProfile.user_email != email,
            ConnectProfile.discoverable == True,
            ConnectProfile.shadowbanned == False,
            ConnectProfile.age >= min_age,
            ConnectProfile.age <= max_age,
            func.lower(ConnectProfile.user_email).notin_(
                _restricted_subjects()),
        )
        .all()
    )

    results = []
    for c in candidates:
        if c.user_email in swiped or c.user_email in reported                 or c.user_email in blocked:
            continue
        if gender != "any" and c.gender != gender:
            continue
        # Ethnicity / smoking / drinking preferences.
        if wanted_ethnicities and (c.ethnicity or "").strip().lower() not in wanted_ethnicities:
            continue
        if not _habit_ok(c.smoking, smoking):
            continue
        if not _habit_ok(c.drinking, drinking):
            continue
        if c.home_lat is None or c.home_lon is None:
            continue
        # Distance from the chosen neighbourhood (or my home). If no origin is
        # known, distance filtering is skipped rather than crashing.
        if center_lat is None or center_lon is None:
            dist = 0.0
        else:
            dist = _coarse_distance_km(center_lat, center_lon, c.home_lat, c.home_lon)
            if dist > radius_km:
                continue
        shared = len(my_interests & {i.lower() for i in (c.interests or "").split(",") if i})
        # Rank: closer is better, each shared interest is worth ~4 km of
        # distance; trust breaks ties so consistently good actors surface.
        score = dist - 4.0 * shared - 0.01 * (c.trust_score or 100.0)
        starred_you = c.user_email in starred_me
        if starred_you:
            score -= 100000  # priority star: always surfaces first
        results.append((score, c, {"distance_km": round(dist, 1),
                                   "shared_interests": shared,
                                   "starred_you": starred_you}))

    results.sort(key=lambda t: t[0])
    shown = results[:limit]
    entries = _discovery_profiles(db, [c for _, c, _ in shown])
    return {"count": len(results),
            "profiles": [{**e, **extra} for e, (_, _, extra) in zip(entries, shown)]}

# Search is the one Connect route that walks every discoverable profile on a typed
# term, so it is rationed: a page of at most CONNECT_SEARCH_MAX_RESULTS (the app's
# own page size -- it never sends `limit`) and _CONNECT_SEARCH_LIMIT searches a
# minute per account (the app searches 350 ms after the last keystroke, so a person
# never gets near it). Per account, not per IP: a carrier NAT shares one address
# across many travellers.
CONNECT_SEARCH_MAX_RESULTS = 30
_CONNECT_SEARCH_HITS: dict = {}     # account -> [timestamps]
_CONNECT_SEARCH_LIMIT = 60
_CONNECT_SEARCH_WINDOW_S = 60.0

@app.get("/api/connect/search")
def connect_search(email: str, q: str, request: Request, limit: int = 30,
                   db: Session = Depends(get_db)):
    """Find travellers by username or display name.

    Deliberately not a directory: it matches only people who are already
    discoverable, so searching cannot reach someone who has switched
    themselves off. Blocks apply in both directions, and the same
    shadowban/self exclusions as Discover — otherwise search would be a way
    around every one of them.

    The caller is proven HERE. OwnershipGuardMiddleware only treats an `email`
    value as a claim when it contains an "@", so `email=x` with no token walked
    straight past it, and unlike Discover and Nearby this route never loaded the
    caller's profile (_get_profile_or_404) -- the only reason those two did not
    hand every discoverable traveller to anyone (audit 2026-10-31, finding 1).
    """
    me = require_self(request, email)
    if _too_young_for_connect(db, me):
        raise HTTPException(status_code=403, detail=CONNECT_ADULTS_ONLY)
    term = sanitize_text(q).strip().lower()
    if len(term) < 2:
        raise HTTPException(status_code=400,
                            detail="Type at least 2 characters to search")
    if _ip_rate_limited(_CONNECT_SEARCH_HITS, me, _CONNECT_SEARCH_LIMIT,
                        _CONNECT_SEARCH_WINDOW_S):
        raise HTTPException(status_code=429,
                            detail="Too many searches — try again in a minute")
    limit = min(max(limit, 1), CONNECT_SEARCH_MAX_RESULTS)
    blocked = _blocked_emails(db, me)
    swiped = {
        s.target_email for s in
        db.query(SwipeAction).filter(SwipeAction.swiper_email == me).all()
    }

    candidates = (db.query(ConnectProfile)
                  .filter(ConnectProfile.user_email != me,
                          ConnectProfile.age >= CONNECT_MIN_AGE,
                          ConnectProfile.discoverable == True,
                          ConnectProfile.shadowbanned == False,
                          func.lower(ConnectProfile.user_email).notin_(
                              _restricted_subjects()))
                  .all())
    usernames = dict(db.query(User.email, User.user_name)
                     .join(ConnectProfile, ConnectProfile.user_email == User.email)
                     .all())
    results = []
    for c in candidates:
        if c.user_email in blocked:
            continue
        username = usernames.get(c.user_email) or ""
        display = c.display_name or ""
        haystack = f"{username} {display}".lower()
        if term not in haystack:
            continue
        extra = {
            "user_name": username,
            # Someone already swiped on stays findable — you may be looking for a
            # person you passed — but the client can tell and not re-offer a like.
            "already_swiped": c.user_email in swiped,
        }
        # Exact username match first, then prefix, then the rest.
        rank = (0 if username.lower() == term
                else 1 if username.lower().startswith(term)
                else 2)
        results.append((rank, username.lower(), c, extra))

    results.sort(key=lambda t: (t[0], t[1]))
    shown = results[:limit]
    entries = _discovery_profiles(db, [t[2] for t in shown])
    return {"count": len(results),
            "profiles": [{**e, **t[3]} for e, t in zip(entries, shown)]}

@app.get("/api/connect/likes/{email}")
def connect_likes(email: str, request: Request, limit: int = 50,
                  db: Session = Depends(get_db)):
    """Travellers who have liked you and are still waiting on an answer.

    Shown as a row above the chats so a mutual interest does not depend on
    the deck happening to deal the right card. Only people you have not
    already answered appear — once you like back you are matched and belong
    in the conversation list, and once you pass, the question is settled.

    Requires a session token: this is the single most sensitive list in
    Connect, since it says who is interested in whom.
    """
    require_self(request, email)
    me = email.strip().lower()
    _my_profile_or_404(db, me)

    blocked = _blocked_emails(db, me)
    answered = {
        s.target_email
        for s in db.query(SwipeAction)
        .filter(SwipeAction.swiper_email == me).all()
    }
    rows = (db.query(SwipeAction)
            .filter(SwipeAction.target_email == me,
                    SwipeAction.action.in_(("like", "star")))
            .order_by(SwipeAction.id.desc()).all())

    admirers = [r for r in rows
                if r.swiper_email not in blocked
                and r.swiper_email not in answered and r.swiper_email != me]
    cards = {
        p.user_email: p for p in
        db.query(ConnectProfile)
        .filter(ConnectProfile.user_email.in_({r.swiper_email for r in admirers}),
                ConnectProfile.discoverable == True,
                ConnectProfile.shadowbanned == False,
                func.lower(ConnectProfile.user_email).notin_(
                    _restricted_subjects())).all()}
    # A priority like is worth surfacing as one.
    shown = [(cards[r.swiper_email], r.action == "star") for r in admirers
             if r.swiper_email in cards][:max(limit, 1)]
    out = [{**entry, "starred": starred} for entry, (_, starred) in
           zip(_discovery_profiles(db, [p for p, _ in shown]), shown)]
    return {"count": len(out), "profiles": out}

# ── Nearby: people closest to a live coordinate ──────────────────────────────
@app.get("/api/connect/nearby")
def connect_nearby(
    email: str,
    lat: float,
    lon: float,
    radius_km: float = 25.0,
    limit: int = 50,
    db: Session = Depends(get_db),
):
    """Travellers physically nearest a live coordinate, closest first — powers
    the Connect 'Nearby' view. The client fills (lat, lon) from GPS; distance
    is to each person's saved home area (we never track anyone live)."""
    me = _my_profile_or_404(db, email)
    swiped = {
        s.target_email
        for s in db.query(SwipeAction).filter(SwipeAction.swiper_email == email).all()
        if s.action in ("like", "star")
    }
    reported = {
        r.reported_email
        for r in db.query(ConnectReport)
        .filter(ConnectReport.reporter_email == email).all()
    }
    blocked = _blocked_emails(db, email)   # both directions
    candidates = (
        db.query(ConnectProfile)
        .filter(
            ConnectProfile.user_email != email,
            ConnectProfile.discoverable == True,
            ConnectProfile.shadowbanned == False,
            func.lower(ConnectProfile.user_email).notin_(
                _restricted_subjects()),
        )
        .all()
    )
    out = []
    for c in candidates:
        if c.user_email in swiped or c.user_email in reported                 or c.user_email in blocked:
            continue
        if c.home_lat is None or c.home_lon is None:
            continue
        dist = _coarse_distance_km(lat, lon, c.home_lat, c.home_lon)
        if dist > radius_km:
            continue
        out.append((dist, c))
    out.sort(key=lambda t: t[0])
    shown = out[:limit]
    entries = _discovery_profiles(db, [c for _, c in shown])
    return {"count": len(out),
            "profiles": [{**e, "distance_km": round(dist, 1)}
                         for e, (dist, _) in zip(entries, shown)]}

# ── Full profile details (matched travellers only) ───────────────────────────
@app.get("/api/connect/profile/{email}/details")
def connect_profile_details(email: str, viewer: str, db: Session = Depends(get_db)):
    # `email` is a profile handle. The ownership guard treats this segment as a
    # SUBJECT, not the caller, so the match check below is what gates it. An address
    # is no longer accepted (audit 2026-10-31, finding 13): the 404 for an address
    # with no profile against the 403 for one that has a profile but no match told
    # any signed-in traveller who was on Connect.
    email = _resolve_subject(db, email)
    """Basic profile + travel footprint: contributions (places this user added
    to the app, with their images) and places they actually visited (completed
    itinerary days). Gated: only the person themselves or a matched traveller
    can see it."""
    p = _get_profile_or_404(db, email)
    if viewer != email:
        if email in _blocked_emails(db, viewer):
            raise HTTPException(status_code=403,
                                detail="This profile is unavailable")
        a, b = sorted([viewer, email])
        match = db.query(ConnectMatch).filter(
            ConnectMatch.user_a == a, ConnectMatch.user_b == b).first()
        if not match:
            raise HTTPException(status_code=403, detail="Only matched travellers can view full profiles")

    # A match has agreed to talk to you, not to hand over their address.
    out = (_public_profile(db, p, is_owner=True) if viewer == email
           else _discovery_profile(db, p))
    out["gender"] = p.gender  # matched view always shows it

    # Contributions: places (and their photos) this user added to the app.
    contributed = (
        db.query(Place)
        .filter(Place.created_by == email)
        .order_by(Place.id.desc())
        .limit(12)
        .all()
    )
    out["contribution_count"] = db.query(Place).filter(Place.created_by == email).count()
    out["contributions"] = [
        {"id": pl.id, "place_name": pl.place_name, "image_url": pl.image_url,
         "rating": pl.rating or 0.0}
        for pl in contributed
    ]

    # Traveled places: spots on itinerary days the user marked complete.
    traveled, seen = [], set()
    owner = _account_id(db, email)
    trips = (db.query(SavedItinerary).filter(SavedItinerary.user_id == owner).all()
             if owner is not None else [])
    for rec in trips:
        try:
            done = {int(x) for x in (rec.completed_days or "").split(",") if x}
            if not done:
                continue
            plan = pyjson.loads(rec.plan_json or "{}")
            for day in plan.get("days", []):
                if day.get("day_index") not in done:
                    continue
                for leg in day.get("legs", []):
                    name = leg.get("name")
                    if leg.get("type") == "spot" and name and name not in seen:
                        seen.add(name)
                        traveled.append(name)
        except Exception:
            continue
    out["traveled_places"] = traveled[:15]
    # When they joined GoYo, not when they set up a Connect profile — the
    # Connect date makes a long-standing traveller look brand new. Date only:
    # the hour someone signed up is nobody's business.
    joiner = db.query(User).filter(User.email == email).first()
    out["member_since"] = ((joiner.joined if joiner and joiner.joined
                            else p.created_at) or "")[:10]
    return out

class MessageReportSchema(BaseModel):
    reporter_email: str
    match_id: int
    reason: str
    # The message as the reporter read it. Required for encrypted chats: the
    # server never saw the plaintext, so without this a report says only that
    # somebody was upset, with nothing to act on.
    message_text: str = ""

@app.post("/api/connect/report-message")
def connect_report_message(data: MessageReportSchema, request: Request,
                           db: Session = Depends(get_db)):
    """Report a specific message in a chat.

    Reporting a person was already possible; this reports what was actually
    said, which matters more now that encrypted conversations cannot be read
    server-side. The reporter's own copy is the evidence.
    """
    require_self(request, data.reporter_email)
    match = _match_or_403(db, data.match_id, data.reporter_email)
    other = (match.user_b if match.user_a == data.reporter_email
             else match.user_a)

    existing = (db.query(ConnectReport)
                .filter(ConnectReport.reporter_email == data.reporter_email,
                        ConnectReport.reported_email == other).first())
    reason = sanitize_text(data.reason).strip()[:200]
    quoted = sanitize_text(data.message_text).strip()[:500]
    detail = f'{reason} — "{quoted}"' if quoted else reason
    # The reporter's copy of the message: unverifiable (Connect messages are
    # not signed), so it joins the queue as a quote, never as verified.
    _feed_safety_queue_quietly(
        db, source="connect", reporter=data.reporter_email.strip().lower(),
        reason=reason, reported_email=other, note=reason,
        quote=quoted or None)
    if existing:
        # Keep the newest evidence rather than silently dropping it.
        existing.reason = detail[:500]
        db.commit()
        return {"status": "received"}

    db.add(ConnectReport(reporter_email=data.reporter_email,
                         reported_email=other, reason=detail[:500],
                         created_at=_now_str()))
    db.commit()
    reported_profile = db.query(ConnectProfile).filter(
        ConnectProfile.user_email == other).first()
    if reported_profile is not None:
        _apply_trust_penalty(db, reported_profile, TRUST_REPORT_PENALTY)
    _audit("system", "message_report", target=other, detail=reason,
           severity="warning")
    return {"status": "received"}

# ── Swipe + mutual-opt-in matching ───────────────────────────────────────────
class SwipeSchema(BaseModel):
    swiper_email: str
    target_id: Optional[str] = None       # opaque profile handle
    action: str  # like | pass | star
    source: str = "deck"                  # deck | nearby | search
    dwell_ms: Optional[int] = None        # time the profile was on screen

_PAIR_LOCK = threading.Lock()

def _one_at_a_time(route):
    """Two taps on one person, or two people liking each other at once, are handled
    one after the other in a worker: each looks for a row before adding it."""
    @functools.wraps(route)
    def run(*args, **kwargs):
        with _PAIR_LOCK:
            return route(*args, **kwargs)
    return run

def _create_match(db: Session, email_x: str, prof_x: "ConnectProfile",
                  email_y: str, prof_y: "ConnectProfile") -> "ConnectMatch":
    """The match between two travellers, created with its bell rows, phone
    pushes and live events if it does not exist yet; an existing one is
    returned untouched. A mutual like and an offline "Add on Connect" both come
    through here, so a match announces itself the same way whichever made it.
    """
    a, b = sorted([email_x, email_y])
    # Found whatever case either address was written in: a pair matched by a
    # swipe with a typed capital must not get a second match from a link.
    lx, ly = email_x.lower(), email_y.lower()
    match = (db.query(ConnectMatch)
               .filter(or_(and_(func.lower(ConnectMatch.user_a) == lx,
                                func.lower(ConnectMatch.user_b) == ly),
                           and_(func.lower(ConnectMatch.user_a) == ly,
                                func.lower(ConnectMatch.user_b) == lx)))
               .first())
    if not match:
        match = ConnectMatch(user_a=a, user_b=b, created_at=_now_str())
        db.add(match)
        db.commit()
        db.refresh(match)
        for who, other in ((email_x, prof_y), (email_y, prof_x)):
            payload = pyjson.dumps({
                "match_id": match.id,
                "other": _discovery_profile(db, other),
            })
            db.add(ConnectNotification(user_email=who, type="match",
                                       payload=payload, created_at=_now_str()))
        db.commit()
        _push_to_devices(db, [email_x, email_y], "match",
                         {"match_id": match.id})
        for who, other in ((email_x, prof_y), (email_y, prof_x)):
            _connect_ws.push(who, {
                "type": "match",
                "match_id": match.id,
                "other": _discovery_profile(db, other),
            })
    return match

@app.post("/api/connect/swipe")
@_one_at_a_time
def connect_swipe(data: SwipeSchema, request: Request,
                  db: Session = Depends(get_db)):
    require_self(request, data.swiper_email)   # swiping AS someone else
    # 'star' is a priority like: it counts as a like for matching AND boosts
    # the swiper to the top of the target's discovery deck.
    if data.action not in ("like", "pass", "star"):
        raise HTTPException(status_code=400, detail="action must be 'like', 'pass' or 'star'")
    if data.action in ("like", "star"):
        _refuse_if_restricted(db, data.swiper_email)
    target_email = _resolve_subject(db, data.target_id)
    source = data.source if data.source in DAILY_LIKE_LIMIT else "deck"
    if data.swiper_email == target_email:
        raise HTTPException(status_code=400, detail="Cannot swipe on yourself")

    # Passing costs nothing — the budget is on saying yes, which is what
    # reaches another person. Checked before anything is written so a refused
    # like leaves no trace and can be retried tomorrow.
    if data.action in ("like", "star"):
        budget = _like_budget(db, data.swiper_email, source)
        if budget["remaining"] <= 0:
            raise HTTPException(
                status_code=429,
                detail=("You have used today's "
                        f"{budget['limit']} "
                        + ("search connects" if source == "search" else "likes")
                        + ". More tomorrow — it keeps Connect feeling human."))
    swiper = _my_profile_or_404(db, data.swiper_email)
    target = _get_profile_or_404(db, target_email)
    if data.action in ("like", "star"):
        _refuse_if_unreachable(db, target)    # a pass reaches no one
    # Discover already omits blocked travellers, but this endpoint can be
    # called directly — without this, a block could still be turned into a
    # match.
    if target_email in _blocked_emails(db, data.swiper_email):
        raise HTTPException(status_code=403,
                            detail="This traveller is unavailable")

    swipe = (
        db.query(SwipeAction)
        .filter(SwipeAction.swiper_email == data.swiper_email,
                SwipeAction.target_email == target_email)
        .first()
    )
    if swipe:
        swipe.action = data.action
        swipe.created_at = _now_str()
        swipe.source = source
        swipe.dwell_ms = data.dwell_ms
    else:
        db.add(SwipeAction(swiper_email=data.swiper_email, target_email=target_email,
                           action=data.action, created_at=_now_str(),
                           source=source, dwell_ms=data.dwell_ms))
    db.commit()

    budget = _like_budget(db, data.swiper_email, source)
    if data.action == "pass":
        return {"matched": False, "budget": budget}

    reciprocal = (
        db.query(SwipeAction)
        .filter(SwipeAction.swiper_email == target_email,
                SwipeAction.target_email == data.swiper_email,
                SwipeAction.action.in_(["like", "star"]))
        .first()
    )
    # Shadowbanned accounts keep swiping normally but silently never match.
    if not reciprocal or swiper.shadowbanned or target.shadowbanned:
        return {"matched": False, "budget": budget}

    match = _create_match(db, data.swiper_email, swiper,
                          target_email, target)

    return {"matched": True, "match_id": match.id,
            "other": _discovery_profile(db, target), "budget": budget}

class SwipeUndoSchema(BaseModel):
    swiper_email: str
    target_id: Optional[str] = None

@app.post("/api/connect/swipe/undo")
def connect_swipe_undo(data: SwipeUndoSchema, request: Request,
                       db: Session = Depends(get_db)):
    """Take back a pass so the profile shows up in Discover again. Only
    passes can be undone — likes/stars may already have produced a match."""
    require_self(request, data.swiper_email)
    target_email = _resolve_subject(db, data.target_id)
    swipe = (
        db.query(SwipeAction)
        .filter(SwipeAction.swiper_email == data.swiper_email,
                SwipeAction.target_email == target_email,
                SwipeAction.action == "pass")
        .first()
    )
    if not swipe:
        return {"restored": False}
    db.delete(swipe)
    db.commit()
    return {"restored": True}

# ── Intro messages: one short hello without connecting (≤30 words) ───────────
MAX_INTRO_WORDS = 30

class IntroSendSchema(BaseModel):
    sender_email: str
    target_id: Optional[str] = None
    text: str

@app.post("/api/connect/intro")
@_one_at_a_time
def connect_send_intro(data: IntroSendSchema, request: Request,
                       db: Session = Depends(get_db)):
    require_self(request, data.sender_email)   # messaging AS someone else
    _refuse_if_restricted(db, data.sender_email)
    target_email = _resolve_subject(db, data.target_id)
    if data.sender_email == target_email:
        raise HTTPException(status_code=400, detail="Cannot message yourself")
    sender = _my_profile_or_404(db, data.sender_email)
    _refuse_if_unreachable(db, _get_profile_or_404(db, target_email))
    if target_email in _blocked_emails(db, data.sender_email):
        raise HTTPException(status_code=403,
                            detail="You can't message this traveller")

    text = data.text.strip()
    if not text:
        raise HTTPException(status_code=400, detail="Message is empty")
    if len(text.split()) > MAX_INTRO_WORDS:
        raise HTTPException(
            status_code=400,
            detail=f"Intro messages are capped at {MAX_INTRO_WORDS} words")
    if contains_banned_words(text):
        raise HTTPException(status_code=400, detail="Message contains inappropriate language")

    existing = (
        db.query(IntroMessage)
        .filter(IntroMessage.sender_email == data.sender_email,
                IntroMessage.target_email == target_email)
        .first()
    )
    if existing:
        raise HTTPException(status_code=400, detail="You already sent them an intro message")

    db.add(IntroMessage(sender_email=data.sender_email,
                        target_email=target_email,
                        text=text, created_at=_now_str()))
    db.commit()

    # Shadowbanned senders get a normal-looking response, but their intro
    # is never surfaced to the recipient (filtered on read) and no alert
    # goes out.
    if not sender.shadowbanned:
        db.add(ConnectNotification(
            user_email=target_email, type="intro",
            # The opaque profile, never the address. An intro is a cold message
            # from a stranger with no match, so storing sender_email here handed
            # the recipient that stranger's real email -- and the sender the
            # recipient's, on the way back. The match notification already does
            # it this way; these two were the exceptions the handle design was
            # built to prevent.
            payload=pyjson.dumps({"other": _discovery_profile(db, sender),
                                  "text": text[:120]}),
            created_at=_now_str(),
        ))
        db.commit()
        _push_to_devices(db, [target_email], "intro", {})
        _connect_ws.push(target_email, {
            "type": "intro",
            "sender": _discovery_profile(db, sender),
            "text": text,
        })
    return {"status": "sent"}

@app.get("/api/connect/intros/{email}")
def connect_intros(email: str, db: Session = Depends(get_db)):
    """Intro messages received, newest first, with the sender's card. Intros
    from shadowbanned accounts are silently withheld."""
    intros = (
        db.query(IntroMessage)
        .filter(IntroMessage.target_email == email,
                IntroMessage.dismissed == False)
        .order_by(IntroMessage.id.desc())
        .limit(30)
        .all()
    )
    out = []
    for i in intros:
        sender = (
            db.query(ConnectProfile)
            .filter(ConnectProfile.user_email == i.sender_email)
            .first()
        )
        if not sender or sender.shadowbanned:
            continue
        out.append({
            "id": i.id,
            "text": i.text,
            "created_at": i.created_at,
            "sender": _discovery_profile(db, sender),
        })
        if not i.read:
            i.read = True
    db.commit()
    return {"intros": out}

@app.post("/api/connect/intros/{intro_id}/dismiss")
def connect_intro_dismiss(intro_id: int, email: str, db: Session = Depends(get_db)):
    intro = db.query(IntroMessage).filter(IntroMessage.id == intro_id).first()
    if not intro:
        raise HTTPException(status_code=404, detail="Intro not found")
    if intro.target_email != email:
        raise HTTPException(status_code=403, detail="Not your inbox")
    intro.dismissed = True
    db.commit()
    return {"status": "dismissed"}

# ── Matches & chat ───────────────────────────────────────────────────────────
def _match_or_403(db: Session, match_id: int, email: str) -> "ConnectMatch":
    match = db.query(ConnectMatch).filter(ConnectMatch.id == match_id).first()
    if not match:
        raise HTTPException(status_code=404, detail="Match not found")
    if email not in (match.user_a, match.user_b):
        raise HTTPException(status_code=403, detail="Not a member of this match")
    # Every chat read and write funnels through here, so blocking one pair
    # closes the whole conversation for both sides in one place.
    other = match.user_b if match.user_a == email else match.user_a
    if other in _blocked_emails(db, email):
        raise HTTPException(status_code=403,
                            detail="This conversation is unavailable")
    return match

@app.get("/api/connect/matches/{email}")
def connect_matches(email: str, db: Session = Depends(get_db)):
    _my_profile_or_404(db, email)
    blocked = _blocked_emails(db, email)
    matches = (
        db.query(ConnectMatch)
        .filter((ConnectMatch.user_a == email) | (ConnectMatch.user_b == email))
        .order_by(ConnectMatch.id.desc())
        .all()
    )
    # Everything below is read for all the chats at once, not chat by chat.
    chats = [(m.id, m.created_at, m.user_b if m.user_a == email else m.user_a)
             for m in matches]
    chats = [c for c in chats if c[2] not in blocked]
    people = (db.query(ConnectProfile)
              .filter(ConnectProfile.user_email.in_({c[2] for c in chats})).all())
    emails = [p.user_email for p in people]
    others = dict(zip(emails, _discovery_profiles(db, people)))
    match_ids = [c[0] for c in chats]
    newest = (select(func.max(ConnectMessage.id))
              .where(ConnectMessage.match_id.in_(match_ids))
              .group_by(ConnectMessage.match_id))
    last_by_match = {
        msg.match_id: msg for msg in
        db.query(ConnectMessage).filter(ConnectMessage.id.in_(newest)).all()}
    unread_by_match = dict(
        db.query(ConnectMessage.match_id, func.count(ConnectMessage.id))
        .filter(ConnectMessage.match_id.in_(match_ids),
                ConnectMessage.sender_email != email,
                ConnectMessage.read == False)
        .group_by(ConnectMessage.match_id).all())
    out = []
    for match_id, matched_at, other_email in chats:
        if other_email not in others:
            continue
        last = last_by_match.get(match_id)
        out.append({
            "match_id": match_id,
            "matched_at": matched_at,
            "other": others[other_email],
            "last_message": {
                # Ciphertext when encrypted — the preview is decrypted on the
                # device, because the server has nothing to decrypt it with.
                # A voice note has no words at all, so it is labelled instead:
                # decrypting one just to caption the list would mean pulling
                # every clip on every refresh.
                "text": ("" if (last.audio_url or last.deleted_at)
                         else last.text),
                "voice": bool(last.audio_url),
                "deleted": bool(last.deleted_at),
                # A withdrawn message carries no ciphertext, so leaving this
                # true would send the client off to decrypt an empty string
                # and print "can't be read" where it should say "deleted".
                "encrypted": bool(last.encrypted) and not last.audio_url
                             and not last.deleted_at,
                "mine": last.sender_email == email,
                "created_at": last.created_at,
            } if last else None,
            "unread": unread_by_match.get(match_id, 0),
        })
    return {"matches": out}

class ChatSendSchema(BaseModel):
    # True when `text` is a sealed blob rather than words.
    encrypted: bool = False
    sender_email: str
    text: str
    reply_to_id: Optional[int] = None
    # Set for a voice note: the key of an already-uploaded encrypted clip.
    audio_url: str = ""
    audio_secs: int = 0

# A voice note is capped hard, for three separate reasons that happen to agree:
# storage cost, the awkwardness of a five-minute monologue, and the fact that
# the recipient must download the whole blob before a single second plays.
# How long a sender can still change their mind. Long enough to catch a typo
# or a message sent to the wrong chat, short enough that a conversation cannot
# be quietly rewritten days later.
EDIT_WINDOW = timedelta(minutes=10)

VOICE_MAX_SECS = 60
VOICE_MAX_BYTES = 1024 * 1024          # 1 MB — ~4x a 60s AAC clip at 32 kbps
VOICE_RETENTION_DAYS = 30
# How long an unattached clip is left alone before it is treated as litter.
ORPHAN_GRACE_HOURS = 24
# Exactly what connect_voice_upload produces: /uploads/voice/<match id>-<uuid4>.bin.
# Anchored, so no traversal or query string can ride along. Clips uploaded before
# they were named for their chat have no "<match id>-" part, and still match.
_VOICE_KEY_RE = _re.compile(
    r"/uploads/voice/(?:(?P<match>[0-9]{1,12})-)?"
    r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\.bin")

def _voice_clip_is_free_for(db: Session, match_id: int, key: str) -> bool:
    """Whether `key` may be attached to a new message in this chat.

    Retracting or expiring a message deletes the object its clip points at, so a
    clip has to belong to exactly one message in exactly one chat. Without that,
    a member could attach a clip someone else sent (the key is in their copy of
    the chat), retract that message, and take the original recording out of
    storage. Refused: a reference that is not ours, a clip recorded for another
    chat, and a clip already on a message. The caller answers all three alike,
    so none says where a clip actually is. A clip uploaded before keys carried
    the chat has no chat to compare, so for those the one-message rule is all
    there is, and the lookup has to look in every chat.
    """
    clip = _VOICE_KEY_RE.fullmatch(key)
    if clip is None:
        return False
    chat = clip.group("match")
    if chat is not None and int(chat) != match_id:
        return False
    attached = db.query(ConnectMessage.id).filter(ConnectMessage.audio_url == key)
    if chat is not None:
        attached = attached.filter(ConnectMessage.match_id == match_id)
    return attached.first() is None

@app.post("/api/connect/voice")
def connect_voice_upload(request: Request,
                         file: UploadFile = File(...),
                         sender_email: str = Form(...),
                         match_id: int = Form(...),
                         db: Session = Depends(get_db)):
    """Accept one encrypted voice clip and return the key to reference it.

    The body is ciphertext, so none of the usual upload defences apply: there
    are no magic bytes to sniff and no decoder to validate with, because
    correctly encrypted audio is indistinguishable from noise. What is left is
    the part that actually bounds the risk — proving the caller belongs to
    this conversation, and a hard size cap. Anything claiming to be audio but
    readable by us is rejected rather than stored: it means the client failed
    to encrypt, and quietly keeping a plaintext recording of someone's voice
    would break the promise the padlock makes.
    """
    require_self(request, sender_email)
    _match_or_403(db, match_id, sender_email)

    data = file.file.read(VOICE_MAX_BYTES + 1)
    if not data:
        raise HTTPException(status_code=400, detail="Empty recording")
    if len(data) > VOICE_MAX_BYTES:
        raise HTTPException(status_code=413,
                            detail="Recording too large (60 seconds max)")
    # Plaintext audio containers all announce themselves in the first bytes;
    # ciphertext cannot. Written as hex rather than escapes so this list keeps
    # its meaning through every editor and shell that touches the file.
    _AUDIO_MAGIC = (
        bytes.fromhex("0000001866747970"),   # MP4/M4A  ....ftyp
        bytes.fromhex("0000002066747970"),   # MP4/M4A  ....ftyp
        b"OggS", b"RIFF", b"ID3",
        bytes.fromhex("fffb"),               # MPEG frame header
    )
    for magic in _AUDIO_MAGIC:
        if data.startswith(magic):
            raise HTTPException(
                status_code=400,
                detail="Recording was not encrypted")

    # Named for the chat it is recorded for, so a send can tell a clip that
    # belongs here from one that does not (see _voice_clip_is_free_for).
    key = f"voice/{match_id}-{uuid.uuid4()}.bin"
    if _USE_R2:
        _r2_client().put_object(
            Bucket=R2_BUCKET, Key=key, Body=data,
            ContentType="application/octet-stream",
            # Short cache: these are deleted after VOICE_RETENTION_DAYS, and a
            # year-long immutable cache would outlive the object itself.
            CacheControl="private, max-age=86400",
        )
    else:
        os.makedirs(os.path.join("uploads", "voice"), exist_ok=True)
        with open(os.path.join("uploads", key), "wb") as f:
            f.write(data)
    return {"audio_url": f"/uploads/{key}", "bytes": len(data)}

@app.get("/api/connect/chat/{match_id}/messages")
def connect_chat_messages(match_id: int, email: str, mark_read: bool = True, db: Session = Depends(get_db)):
    _match_or_403(db, match_id, email)
    msgs = (
        db.query(ConnectMessage)
        .filter(ConnectMessage.match_id == match_id)
        .order_by(ConnectMessage.id.asc())
        .all()
    )
    if mark_read:
        for m in msgs:
            if m.sender_email != email and not m.read:
                m.read = True
        db.commit()
    by_id = {m.id: m for m in msgs}
    likes = (db.query(MessageLike)
             .filter(MessageLike.message_id.in_(list(by_id) or [-1])).all())
    like_count, liked_by_me = {}, set()
    for lk in likes:
        like_count[lk.message_id] = like_count.get(lk.message_id, 0) + 1
        if lk.user_email == email:
            liked_by_me.add(lk.message_id)

    def quoted(mid):
        """The message being replied to, as much of it as we can honestly say.

        The text is whatever is stored — ciphertext for an encrypted chat —
        so the quote is decrypted on the device exactly like the message it
        quotes. A reply to something since deleted or expired returns None
        and the client just shows the reply on its own.
        """
        src = by_id.get(mid)
        if src is None:
            return None
        if src.deleted_at:
            return {"id": src.id, "mine": src.sender_email == email,
                    "text": "", "encrypted": False, "voice": False,
                    "deleted": True}
        return {"id": src.id, "mine": src.sender_email == email,
                "text": src.text, "encrypted": bool(src.encrypted),
                "voice": bool(src.audio_url), "deleted": False}

    return {
        "messages": [
            # "mine" rather than an address: the only thing a chat needs to
            # know is which side wrote it, and sending the other person's
            # email with every message was a needless copy of it.
            {"id": m.id, "mine": m.sender_email == email, "text": m.text,
             "encrypted": bool(m.encrypted),
             "audio_url": m.audio_url, "audio_secs": m.audio_secs,
             "created_at": m.created_at, "read": m.read,
             "reply_to": quoted(m.reply_to_id) if m.reply_to_id else None,
             "likes": like_count.get(m.id, 0),
             "liked_by_me": m.id in liked_by_me,
             "edited": bool(m.edited_at),
             "deleted": bool(m.deleted_at)}
            for m in msgs
        ]
    }

class MessageEditSchema(BaseModel):
    email: str
    text: str
    encrypted: bool = False

def _own_recent_message(db: Session, match_id: int, message_id: int,
                        email: str) -> ConnectMessage:
    """The message, if this caller may still change it.

    Three conditions, each its own refusal so the client can say which:
    it must be theirs, it must not already be retracted, and it must be
    inside EDIT_WINDOW.
    """
    msg = db.query(ConnectMessage).filter(
        ConnectMessage.id == message_id,
        ConnectMessage.match_id == match_id).first()
    if msg is None:
        raise HTTPException(status_code=404, detail="No such message")
    if msg.sender_email != email:
        raise HTTPException(status_code=403,
                            detail="You can only change your own messages")
    if msg.deleted_at:
        raise HTTPException(status_code=400, detail="Message was deleted")
    try:
        sent = datetime.strptime(msg.created_at, "%Y-%m-%d %H:%M:%S")
    except (TypeError, ValueError):
        # An unparseable timestamp must not become an unlimited edit window.
        raise HTTPException(status_code=400, detail="Message is too old")
    if datetime.now() - sent > EDIT_WINDOW:
        mins = int(EDIT_WINDOW.total_seconds() // 60)
        raise HTTPException(
            status_code=403,
            detail=f"Messages can only be changed within {mins} minutes")
    return msg

@app.patch("/api/connect/chat/{match_id}/messages/{message_id}")
def connect_edit_message(match_id: int, message_id: int,
                         data: MessageEditSchema, request: Request,
                         db: Session = Depends(get_db)):
    """Change the words of a message you just sent."""
    require_self(request, data.email)
    _match_or_403(db, match_id, data.email)
    # An edit says new words to the other person, so it is a send.
    _refuse_if_restricted(db, data.email)
    msg = _own_recent_message(db, match_id, message_id, data.email)
    if msg.audio_url:
        raise HTTPException(status_code=400,
                            detail="A voice note can't be edited")
    text = data.text.strip()
    if not text:
        raise HTTPException(status_code=400, detail="Message is empty")
    if len(text) > 2000:
        raise HTTPException(status_code=400,
                            detail="Message too long (2000 chars max)")
    # Same rule as sending — otherwise anything blocked on the way in could be
    # sent clean and then edited into place inside the ten-minute window.
    check = _readable_for_moderation(db, match_id, data.email, text,
                                     data.encrypted)
    if check is not None and contains_banned_words(check):
        raise HTTPException(status_code=400,
                            detail="Message contains inappropriate language")
    msg.text = text
    msg.encrypted = data.encrypted
    msg.edited_at = _now_str()
    db.commit()
    return {"status": "ok", "edited_at": msg.edited_at}

@app.delete("/api/connect/chat/{match_id}/messages/{message_id}")
def connect_delete_message(match_id: int, message_id: int, email: str,
                           request: Request, db: Session = Depends(get_db)):
    """Retract a message you just sent.

    A tombstone, not a row delete: the other person sees that something was
    taken back rather than finding a silent gap, and a reply quoting it still
    points at a real row. The content itself goes — text cleared, voice object
    removed from the bucket — so retracting genuinely removes it.
    """
    require_self(request, email)
    _match_or_403(db, match_id, email)
    msg = _own_recent_message(db, match_id, message_id, email)
    job_id = None
    if msg.audio_url:
        doomed = msg.audio_url
        msg.audio_url = None
        msg.audio_secs = None
        # Queued in the commit below, and tried once straight after it.
        job = enqueue_media_deletion(db, [doomed], reason="voice_retracted")
        job_id = job.id if job is not None else None
    msg.text = ""
    msg.encrypted = False
    msg.deleted_at = _now_str()
    db.query(MessageLike).filter(
        MessageLike.message_id == message_id).delete(synchronize_session=False)
    db.commit()
    _run_media_job_now(job_id)
    return {"status": "ok"}

# ── Key custody ─────────────────────────────────────────────────────────────
# See key_service for the design and, importantly, for what it does and does
# not protect against.

def _master_key_for(db: Session, email: str) -> bytes:
    """This traveller's master key, creating one on first use.

    Called on sign-in and before any chat key is issued. Generating it here
    rather than on the phone means a reinstall has something to come back to;
    that is the entire point of the scheme.
    """
    email = email.strip().lower()
    row = db.query(UserMasterKey).filter(
        UserMasterKey.user_email == email).first()
    if row is not None:
        master = key_service.unwrap_master(email, row.wrapped_key)
        if master is not None:
            return master
        # The row exists but will not open. Replacing it would silently orphan
        # every chat key it wraps, which is precisely the failure this whole
        # rewrite exists to remove — so refuse loudly instead.
        _audit("system", "master_key_unwrap_failed", target=email,
               severity="critical")
        raise HTTPException(
            status_code=500,
            detail="Encryption keys are unavailable — please contact support")

    master = key_service.new_key()
    db.add(UserMasterKey(user_email=email,
                         wrapped_key=key_service.wrap_master(email, master),
                         created_at=_now_str()))
    db.commit()
    _audit("system", "master_key_created", target=email, severity="info")
    return master


class MasterKeySchema(BaseModel):
    email: str


@app.post("/api/connect/master-key")
def connect_master_key(data: MasterKeySchema, request: Request,
                       db: Session = Depends(get_db)):
    """Hand the signed-in traveller their master key.

    POST rather than GET on purpose: a key must not end up in a URL, where it
    would be written to access logs, proxy logs and browser history.
    """
    require_self(request, data.email)
    master = _master_key_for(db, data.email)
    return {"master_key": key_service.b64(master)}


def _existing_master_key(db: Session, email: str) -> Optional[bytes]:
    """This traveller's master key if they already have one, else None.

    Never creates one, so it never commits: safe inside the chat-key lock. A
    row that will not open refuses loudly, as _master_key_for does.
    """
    email = email.strip().lower()
    row = db.query(UserMasterKey).filter(
        UserMasterKey.user_email == email).first()
    if row is None:
        return None
    master = key_service.unwrap_master(email, row.wrapped_key)
    if master is None:
        _audit("system", "master_key_unwrap_failed", target=email,
               severity="critical")
        raise HTTPException(
            status_code=500,
            detail="Encryption keys are unavailable — please contact support")
    return master


def _open_own_chat_key(email: str, match_id: int, master: bytes,
                       row: "ChatKey") -> dict:
    """The caller's stored copy, opened for the response — or a loud 500."""
    chat_key = key_service.unwrap_chat_key(email, match_id, master,
                                           row.wrapped_key)
    if chat_key is not None:
        return {"chat_key": key_service.b64(chat_key)}
    _audit("system", "chat_key_unwrap_failed", target=email,
           detail=f"match {match_id}", severity="critical")
    raise HTTPException(status_code=500,
                        detail="Encryption keys are unavailable")


# Serialises the first chat-key request for each conversation (see
# connect_chat_key). The two-int advisory-lock key space, keyed on the match,
# which never overlaps the single-bigint schema and vault locks.
_CHAT_KEY_LOCK_CLASS = 0x476F436B   # "GoCk"; any constant below 2**31


def _lock_chat_key(db: Session, match_id: int) -> None:
    """Hold this conversation's key lock until the transaction ends.

    Transaction-scoped, like the schema and vault locks: the commit that
    writes the key releases it, as does the rollback when a request dies.
    SQLite has no advisory locks; there the rows connect_chat_key writes
    collide on their unique constraint instead, and the loser reads again.
    """
    if db.get_bind().dialect.name == "postgresql":
        db.execute(text("SELECT pg_advisory_xact_lock(:c, :m)"),
                   {"c": _CHAT_KEY_LOCK_CLASS, "m": int(match_id)})


@app.post("/api/connect/chat/{match_id}/key")
def connect_chat_key(match_id: int, data: MasterKeySchema, request: Request,
                     db: Session = Depends(get_db)):
    """The key for this conversation, wrapped under the caller's master key.

    Created on first request and shared by both sides — a conversation has one
    key, stored once per participant. _match_or_403 is what stops it being
    handed to anyone who is not in the conversation.
    """
    require_self(request, data.email)
    match = _match_or_403(db, match_id, data.email)
    email = data.email.strip().lower()
    master = _master_key_for(db, email)

    mine = db.query(ChatKey).filter(ChatKey.match_id == match_id,
                                    ChatKey.user_email == email).first()
    if mine is not None:
        return _open_own_chat_key(email, match_id, master, mine)

    # No copy for this participant yet. When both people opened a new chat at
    # the same moment, each request used to find no key on either side and
    # mint its own; the unique rule is per participant, so both rows went in
    # and neither side could read the other again. So the first key is made
    # under the conversation's lock, looked for again once it is held, and
    # written for both sides in one go. Nothing between the lock and the
    # commit may commit: that would release it. Key rows are stored under
    # lower-case emails, so the other side is looked up the same way.
    other = (match.user_b if (match.user_a or "").strip().lower() == email
             else match.user_a)
    other = (other or "").strip().lower()
    for _attempt in range(2):
        _lock_chat_key(db, match_id)
        rows = {r.user_email: r for r in db.query(ChatKey).filter(
            ChatKey.match_id == match_id,
            ChatKey.user_email.in_((email, other))).all()}
        if email in rows:
            # Another device of ours, or the other side, got here first while
            # this request waited. Nothing pending: the commit just ends the
            # transaction, and the lock with it.
            db.commit()
            return _open_own_chat_key(email, match_id, master, rows[email])

        # If the other side already has a copy, the conversation HAS a key and
        # we must reissue that same key — minting a new one would make
        # everything already sent unreadable for one of them.
        theirs = rows.get(other)
        their_master = _existing_master_key(db, other)
        chat_key = None
        if theirs is not None and their_master is not None:
            chat_key = key_service.unwrap_chat_key(
                other, match_id, their_master, theirs.wrapped_key)
        if theirs is not None and chat_key is None:
            # Their copy exists but will not open, so the key minted below
            # splits the conversation. Unavoidable, but never silent.
            _audit("system", "chat_key_unwrap_failed", target=other,
                   detail=f"match {match_id}: re-keyed for {email}",
                   severity="critical")
        if chat_key is None:
            chat_key = key_service.new_key()

        # The same key, wrapped for each participant who has a master key.
        # Fixed order, so two writers without the lock (SQLite) collide on the
        # same row first rather than each holding one the other wants.
        holders = {email: master}
        if theirs is None and their_master is not None:
            holders[other] = their_master
        for who in sorted(holders):
            db.add(ChatKey(match_id=match_id, user_email=who,
                           wrapped_key=key_service.wrap_chat_key(
                               who, match_id, holders[who], chat_key),
                           created_at=_now_str()))
        try:
            db.commit()
            return {"chat_key": key_service.b64(chat_key)}
        except IntegrityError:
            # Another request wrote one of these rows first -- only possible
            # where the lock is a no-op. Look again: its key is the one.
            db.rollback()
    raise HTTPException(status_code=500,
                        detail="Encryption keys are unavailable")


def _readable_for_moderation(db: Session, match_id: int, sender_email: str,
                             text: str, encrypted: bool) -> Optional[str]:
    """Open a message just long enough to run the language filter over it.

    The plaintext returned here is checked and dropped: it is never logged,
    stored, or sent anywhere. This is the one place the server's ability to
    decrypt is used for anything other than handing keys back.

    Returns None when the message cannot be read — a missing key, a voice
    note, a message sealed under the old scheme. Callers treat that as
    "cannot check", not as grounds to reject: refusing everything unreadable
    would break the conversation for anyone mid-migration, and the client
    filter plus reporting still apply.
    """
    if not encrypted:
        return text
    try:
        email = sender_email.strip().lower()
        row = db.query(ChatKey).filter(ChatKey.match_id == match_id,
                                       ChatKey.user_email == email).first()
        if row is None:
            return None
        master_row = db.query(UserMasterKey).filter(
            UserMasterKey.user_email == email).first()
        if master_row is None:
            return None
        master = key_service.unwrap_master(email, master_row.wrapped_key)
        if master is None:
            return None
        chat_key = key_service.unwrap_chat_key(email, match_id, master,
                                               row.wrapped_key)
        if chat_key is None:
            return None
        return key_service.open_message(chat_key, text)
    except Exception:
        # Moderation must never be the reason a message fails to send.
        return None


class MessageLikeSchema(BaseModel):
    email: str

@app.post("/api/connect/chat/{match_id}/messages/{message_id}/like")
def connect_toggle_like(match_id: int, message_id: int,
                        data: MessageLikeSchema, request: Request,
                        db: Session = Depends(get_db)):
    """Toggle a like. Returns the new state so the client never guesses."""
    require_self(request, data.email)
    _match_or_403(db, match_id, data.email)
    msg = db.query(ConnectMessage).filter(
        ConnectMessage.id == message_id,
        ConnectMessage.match_id == match_id).first()
    if msg is None:
        raise HTTPException(status_code=404, detail="No such message")

    existing = db.query(MessageLike).filter(
        MessageLike.message_id == message_id,
        MessageLike.user_email == data.email).first()
    if existing is not None:
        db.delete(existing)
        liked = False
    else:
        db.add(MessageLike(message_id=message_id, user_email=data.email,
                           created_at=_now_str()))
        liked = True
    db.commit()
    count = db.query(MessageLike).filter(
        MessageLike.message_id == message_id).count()
    return {"liked": liked, "likes": count}

@app.post("/api/connect/chat/{match_id}/messages")
def connect_chat_send(match_id: int, data: ChatSendSchema,
                      request: Request, db: Session = Depends(get_db)):
    require_self(request, data.sender_email)   # posting AS someone else
    match = _match_or_403(db, match_id, data.sender_email)
    _refuse_if_restricted(db, data.sender_email)
    text = data.text.strip()
    audio_url = (data.audio_url or "").strip()
    # startswith alone is not enough: "/uploads/voice/../profile.jpg" passes it
    # while pointing outside the prefix. The stored value is later handed to a
    # delete and served to the other traveller, so it has to be exactly the
    # shape connect_voice_upload hands out and nothing else -- and a clip of
    # this chat that no message carries yet (see _voice_clip_is_free_for).
    if audio_url and not _voice_clip_is_free_for(db, match_id, audio_url):
        raise HTTPException(status_code=400, detail="Bad recording reference")
    # A voice note carries no words, so "empty" only means empty when there is
    # no clip attached either.
    if not text and not audio_url:
        raise HTTPException(status_code=400, detail="Message is empty")
    if len(text) > 2000:
        raise HTTPException(status_code=400, detail="Message too long (2000 chars max)")
    # Intros were filtered but ongoing chats were not, so anything blocked at
    # the intro stage could simply be said once the match existed.
    #
    # Encrypted messages are checked too. The client filters before sealing,
    # but that runs on the sender's phone, and anyone willing to modify the
    # app skips it — which is exactly the sender worth catching. The server
    # holds the chat keys, so it opens the message, judges it, and drops the
    # plaintext. Nothing is logged and nothing is kept.
    check = _readable_for_moderation(db, match_id, data.sender_email,
                                     text, data.encrypted)
    if check is not None and contains_banned_words(check):
        raise HTTPException(status_code=400,
                            detail="Message contains inappropriate language")

    # A reply may only point at a message in THIS conversation. Without the
    # match_id filter, an id from someone else's chat would be accepted and
    # then quoted straight back to both people here.
    reply_to_id = None
    if data.reply_to_id:
        parent = db.query(ConnectMessage).filter(
            ConnectMessage.id == data.reply_to_id,
            ConnectMessage.match_id == match_id).first()
        if parent is None:
            raise HTTPException(status_code=400,
                                detail="Replying to a message that is not here")
        reply_to_id = parent.id

    msg = ConnectMessage(match_id=match_id, sender_email=data.sender_email,
                         text=text, created_at=_now_str(),
                         encrypted=data.encrypted,
                         reply_to_id=reply_to_id,
                         audio_url=audio_url or None,
                         audio_secs=(max(1, min(VOICE_MAX_SECS,
                                                data.audio_secs))
                                     if audio_url else None))
    db.add(msg)
    db.commit()
    db.refresh(msg)

    other_email = match.user_b if match.user_a == data.sender_email else match.user_a
    db.add(ConnectNotification(
        user_email=other_email, type="message",
        payload=pyjson.dumps({
            # match_id is what the client opens the chat from; the sender's
            # address was never read and only sat here waiting to leak.
            "match_id": match_id,
            # An encrypted message has no preview we could honestly show.
            "text": ("Voice message" if audio_url
                     else "New message" if data.encrypted else text[:120]),
        }),
        created_at=_now_str(),
    ))
    db.commit()
    _push_to_devices(db, [other_email], "message", {"match_id": match_id})
    _connect_ws.push(other_email, {
        "type": "message",
        "match_id": match_id,
        "message": {"id": msg.id, "mine": False, "text": msg.text,
                    "encrypted": bool(msg.encrypted),
                    "audio_url": msg.audio_url, "audio_secs": msg.audio_secs,
                    "created_at": msg.created_at},
    })
    return {"id": msg.id, "mine": True, "text": msg.text,
            "encrypted": bool(msg.encrypted), "created_at": msg.created_at}

# ── Reports & automated moderation ───────────────────────────────────────────
class ReportSchema(BaseModel):
    reporter_email: str
    reported_id: Optional[str] = None
    reason: str

class BlockSchema(BaseModel):
    blocker_email: str
    blocked_id: Optional[str] = None

def _blocked_emails(db: Session, email: str) -> set:
    """Everyone invisible to `email` because of a block, in EITHER direction.

    A one-way block is not a block: if A blocks B but B keeps seeing A in
    Discover and can still open the chat, A has gained nothing. So this returns
    both the people you blocked and the people who blocked you.
    """
    rows = (
        db.query(ConnectBlock)
        .filter((ConnectBlock.blocker_email == email) |
                (ConnectBlock.blocked_email == email))
        .all()
    )
    return {(r.blocked_email if r.blocker_email == email else r.blocker_email)
            for r in rows}

@app.post("/api/connect/block")
def connect_block(data: BlockSchema, request: Request,
                  db: Session = Depends(get_db)):
    """Block a traveller: they disappear from your Discover and Nearby decks
    and from your matches, and neither of you can message the other."""
    require_self(request, data.blocker_email)
    blocked_email_in = _resolve_subject(db, data.blocked_id)
    blocker = (data.blocker_email or "").strip().lower()
    blocked = (blocked_email_in or "").strip().lower()
    if not blocked:
        raise HTTPException(status_code=400, detail="No one to block")
    if blocker == blocked:
        raise HTTPException(status_code=400, detail="Cannot block yourself")
    _get_profile_or_404(db, blocker)
    _get_profile_or_404(db, blocked)

    existing = (
        db.query(ConnectBlock)
        .filter(ConnectBlock.blocker_email == blocker,
                ConnectBlock.blocked_email == blocked)
        .first()
    )
    if not existing:
        db.add(ConnectBlock(blocker_email=blocker, blocked_email=blocked,
                            created_at=_now_str()))
        db.commit()
    # The status alone. This used to add `blocked_email`: the real address behind
    # whatever opaque handle the caller sent, which turned a handle back into an
    # address for any signed-in account (audit 2026-10-31, finding 1). No client
    # reads it -- they check the status code.
    return {"status": "blocked"}

@app.post("/api/connect/unblock")
def connect_unblock(data: BlockSchema, request: Request,
                    db: Session = Depends(get_db)):
    """Undo a block you made. Only the blocker can lift it — being blocked is
    not something the blocked party gets to reverse."""
    require_self(request, data.blocker_email)
    blocked_email_in = _resolve_subject(db, data.blocked_id)
    blocker = (data.blocker_email or "").strip().lower()
    blocked = (blocked_email_in or "").strip().lower()
    (db.query(ConnectBlock)
       .filter(ConnectBlock.blocker_email == blocker,
               ConnectBlock.blocked_email == blocked).delete())
    db.commit()
    # Status only, for the reason connect_block gives.
    return {"status": "unblocked"}

@app.get("/api/connect/blocks/{email}")
def connect_blocks(email: str, request: Request,
                   db: Session = Depends(get_db)):
    """The people YOU blocked (not the ones who blocked you — revealing that
    would tell someone they've been blocked)."""
    require_self(request, email)
    rows = (db.query(ConnectBlock)
            .filter(ConnectBlock.blocker_email == email.strip().lower())
            .order_by(ConnectBlock.id.desc()).all())
    out = []
    for r in rows:
        p = (db.query(ConnectProfile)
             .filter(ConnectProfile.user_email == r.blocked_email).first())
        u = db.query(User).filter(User.email == r.blocked_email).first()
        out.append({
            "id": (_public_id_for(db, p) if p else None),
            "display_name": (u.first_name if u and u.first_name else None)
                            or (p.display_name if p else r.blocked_email),
            "image": (p.main_image_url if p else None),
            "created_at": r.created_at,
        })
    return {"blocked": out}

# Reports are cheap to file and expensive to receive, so two things bound them:
# a per-reporter window, and the rule that only a report from someone you have
# actually met moves the automated trust score.
_REPORT_LIMIT = 5            # reports per reporter per window
_REPORT_WINDOW_S = 3600.0
_report_hits: dict = {}      # reporter email -> [timestamps]

def _report_rate_ok(reporter: str) -> bool:
    now = time.time()
    hits = [t for t in _report_hits.get(reporter, [])
            if now - t < _REPORT_WINDOW_S]
    if len(hits) >= _REPORT_LIMIT:
        return False
    hits.append(now)
    if len(_report_hits) > 10000:
        _report_hits.clear()
    _report_hits[reporter] = hits
    return True

def _has_interacted(db: Session, a: str, b: str) -> bool:
    """Did these two actually meet? A match, an intro either way, or a swipe.

    Without this the trust score was a weapon anyone could pick up: a report
    needed only a session and a resolvable handle -- no match, no message, no
    contact of any kind. At -15 a report from a start of 100 and a shadowban
    threshold of 50, four throwaway accounts removed any traveller from
    Discover, Nearby and search, and stopped their likes ever matching, with
    nothing shown to them. Reports from strangers are still recorded for a
    human to read; they just no longer move the score on their own.
    """
    lo, hi = sorted([a, b])
    if db.query(ConnectMatch.id).filter(ConnectMatch.user_a == lo,
                                        ConnectMatch.user_b == hi).first():
        return True
    if db.query(IntroMessage.id).filter(
            ((IntroMessage.sender_email == a) & (IntroMessage.target_email == b)) |
            ((IntroMessage.sender_email == b) & (IntroMessage.target_email == a))
    ).first():
        return True
    if db.query(SwipeAction.id).filter(SwipeAction.swiper_email == a,
                                       SwipeAction.target_email == b).first():
        return True
    return False

@app.post("/api/connect/report")
def connect_report(data: ReportSchema, request: Request,
                   db: Session = Depends(get_db)):
    require_self(request, data.reporter_email)  # framing someone else
    reported_email = _resolve_subject(db, data.reported_id)
    if data.reporter_email == reported_email:
        raise HTTPException(status_code=400, detail="Cannot report yourself")
    _get_profile_or_404(db, data.reporter_email)
    reported = _get_profile_or_404(db, reported_email)

    existing = (
        db.query(ConnectReport)
        .filter(ConnectReport.reporter_email == data.reporter_email,
                ConnectReport.reported_email == reported_email)
        .first()
    )
    if existing:
        return {"status": "received"}  # idempotent; no double penalty

    if not _report_rate_ok(data.reporter_email):
        # Same opaque answer as every other outcome here: telling a griefer
        # they have been throttled is telling them what to wait for.
        return {"status": "received"}

    db.add(ConnectReport(reporter_email=data.reporter_email,
                         reported_email=reported_email,
                         reason=data.reason.strip()[:500], created_at=_now_str()))
    db.commit()
    _feed_safety_queue_quietly(
        db, source="connect", reporter=data.reporter_email.strip().lower(),
        reason=data.reason, reported_email=reported_email,
        note=sanitize_text(data.reason).strip()[:500])
    if _has_interacted(db, data.reporter_email, reported_email):
        _apply_trust_penalty(db, reported, TRUST_REPORT_PENALTY)
    # Deliberately opaque: moderation outcomes are never revealed.
    return {"status": "received"}

class MeshReportSchema(BaseModel):
    reporter_email: str
    node_id: str
    peer_name: str = ""
    reason: str
    context: str = ""
    message_text: str = ""
    captured_at: str = ""

@app.post("/api/app/mesh-reports")
def create_mesh_report(data: MeshReportSchema, request: Request,
                       db: Session = Depends(get_db)):
    """Receive a report filed on the offline mesh.

    These arrive late by design — the reporter had no signal at the time, so
    the client queues them and posts when the network returns (see
    MeshReportQueue). Accept the client's `captured_at` as the true moment the
    content was seen, exactly as offline visit claims do.
    """
    require_self(request, data.reporter_email)   # framing someone else
    node_id = sanitize_text(data.node_id).strip()[:64]
    if not node_id:
        raise HTTPException(status_code=400, detail="No one to report")

    # One standing report per reporter/peer pair, same as a Connect report —
    # repeats would just inflate the queue without adding signal.
    existing = (
        db.query(MeshReport)
        .filter(MeshReport.reporter_email == data.reporter_email,
                MeshReport.node_id == node_id,
                MeshReport.status == "Pending")
        .first()
    )
    if existing:
        return {"status": "received"}

    db.add(MeshReport(
        reporter_email=data.reporter_email,
        node_id=node_id,
        peer_name=sanitize_text(data.peer_name).strip()[:80] or "Traveller",
        reason=sanitize_text(data.reason).strip()[:200],
        context=sanitize_text(data.context).strip()[:20],
        message_text=sanitize_text(data.message_text).strip()[:1000] or None,
        captured_at=(sanitize_text(data.captured_at).strip()[:40]
                     or datetime.now().isoformat()),
        created_at=datetime.now().isoformat(),
        status="Pending",
    ))
    db.commit()
    _feed_safety_queue_quietly(
        db, source="nearby_legacy",
        reporter=data.reporter_email.strip().lower(), reason=data.reason,
        reported_key=node_id, context=sanitize_text(data.context).strip()[:20],
        quote=sanitize_text(data.message_text).strip()[:1000] or None,
        quote_kind="legacy_text")
    _audit("system", "mesh_report", target=node_id,
           detail=f"{data.reason} (via {data.context})", severity="warning")
    # Deliberately opaque, like the Connect report: outcomes are never revealed.
    return {"status": "received"}

# ── Secure Nearby & safety ───────────────────────────────────────────────────
# The server's half of Offline Nearby (Bluetooth chat), and the moderation
# system every report now feeds. Nearby itself runs phone to phone with no
# server in the loop; what happens here is everything that needs one:
#
#   * device keys and their certificates (nearby_ca.py), which are how a
#     phone shows peers it belongs to an account in good standing, without
#     saying which account;
#   * the keys of Connect matches, so two matched people recognise each
#     other offline and their Bluetooth messages join the Connect thread;
#   * blocks, mutes and "Add on Connect" consents made offline, synced late;
#   * reports with signed evidence (safety_evidence.py), the admin queue that
#     reviews them, moderation actions, and appeals.
#
# Three kinds of record, kept apart on purpose: a SafetyReport is an
# allegation, a RiskSignal is something a rule noticed, a ModerationAction is
# a decision a person made. Only the last restricts anyone.
#
# What cannot be promised, and is never claimed in copy: a restriction cannot
# reach a phone that stays offline. It applies when that phone next connects,
# and other phones stop trusting its certificate within CERT_DAYS.
#
# Every limit here is a database count, like DAILY_LIKE_LIMIT -- the in-memory
# windows elsewhere in this file count per uvicorn worker.

import nearby_ca  # noqa: E402
import safety_evidence  # noqa: E402

_ca = nearby_ca.load_ca()

ACTION_KINDS = ("warning", "nearby_restricted", "connect_restricted",
                "suspended")


def _iso_now() -> str:
    return datetime.now().isoformat()


def _caller(request: Request) -> str:
    """The account proven by the Bearer token, lower-cased, or 401.

    These routes take the account from the token alone, never from a body or
    path, so there is no field to forge. Same message as require_self.
    """
    email = _bearer_key(request)
    if not email:
        _log_session_refusal(request)
        raise HTTPException(status_code=401,
                            detail="Please sign in again to continue")
    return email


def _live_action(db: Session, email: str, kind: str) -> Optional["ModerationAction"]:
    """The action of `kind` in force on `email`, if any: unrevoked, unexpired."""
    now = _iso_now()
    return (db.query(ModerationAction)
              .filter(func.lower(ModerationAction.subject_email)
                      == (email or "").strip().lower(),
                      ModerationAction.kind == kind,
                      ModerationAction.revoked_at.is_(None),
                      or_(ModerationAction.expires_at.is_(None),
                          ModerationAction.expires_at > now))
              .order_by(ModerationAction.id.desc())
              .first())


def _client_time(value: str) -> Optional[datetime]:
    """A time a phone sent, as this server's naive local time, or None.

    Phones send UTC (`toUtc().toIso8601String()`, with a Z, or without one
    from an older build), and a stated offset is honoured. Every other time in
    this schema is naive local, so comparing the raw string would be hours out
    on any server whose clock is not set to UTC.
    """
    try:
        dt = datetime.fromisoformat((value or "").strip().replace("Z", "+00:00"))
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=dt_timezone.utc)
    return dt.astimezone().replace(tzinfo=None)


def _blocked_emails_ci(db: Session, email: str) -> set:
    """_blocked_emails, compared case-insensitively and returned lower-case.

    Connect tables keep addresses as the client sent them, so an exact match
    misses a block written in another case. The Nearby routes compare in
    lower case throughout, and must not be dodged by a capital letter.
    """
    email = (email or "").strip().lower()
    rows = (db.query(ConnectBlock)
              .filter(or_(func.lower(ConnectBlock.blocker_email) == email,
                          func.lower(ConnectBlock.blocked_email) == email))
              .all())
    return {((r.blocked_email if (r.blocker_email or "").lower() == email
              else r.blocker_email) or "").lower() for r in rows}


def _matched(db: Session, a: str, b: str) -> bool:
    """Whether two accounts share a Connect match, in any letter case."""
    a, b = sorted([(a or "").lower(), (b or "").lower()])
    return db.query(ConnectMatch.id).filter(
        func.lower(ConnectMatch.user_a) == a,
        func.lower(ConnectMatch.user_b) == b).first() is not None


def _nearby_eligible(db: Session, email: str) -> tuple[bool, str]:
    """(True, "") when `email` may hold a Nearby certificate, else (False, why).

    `why` is one of: ineligible (no Active account), needs_card (no Connect
    profile -- Nearby lives inside Connect), restricted (a live
    nearby_restricted or suspended action).
    """
    email = (email or "").strip().lower()
    uid = _account_id(db, email)            # never a guess between case twins
    u = db.get(User, uid) if uid is not None else None
    if u is None or u.status != "Active" or _too_young_for_connect(db, email):
        return False, "ineligible"
    if not db.query(ConnectProfile.id).filter(
            func.lower(ConnectProfile.user_email) == email).first():
        return False, "needs_card"
    if (_live_action(db, email, "nearby_restricted")
            or _live_action(db, email, "suspended")):
        return False, "restricted"
    return True, ""


_RESTRICTED_COPY = ("Your account can't do this right now. "
                    "Open Account → Safety for details.")


def _refuse_if_restricted(db: Session, email: str) -> None:
    """403 when `email` may not send on Connect: a live connect_restricted or
    suspended action. Reading is never refused -- a restriction stops someone
    reaching others, it does not take their own conversations away."""
    if (_live_action(db, email, "connect_restricted")
            or _live_action(db, email, "suspended")):
        raise HTTPException(status_code=403, detail=_RESTRICTED_COPY)


def _restricted_subjects():
    """SQL for every account a live Connect restriction keeps out of others'
    decks, for use as `func.lower(col).notin_(_restricted_subjects())`.

    NULLs are excluded explicitly: `x NOT IN (..., NULL)` is never true, so a
    single action row without a subject would empty every deck in the app.
    """
    now = _iso_now()
    return (select(func.lower(ModerationAction.subject_email))
            .where(ModerationAction.subject_email.isnot(None),
                   ModerationAction.kind.in_(("connect_restricted",
                                              "suspended")),
                   ModerationAction.revoked_at.is_(None),
                   or_(ModerationAction.expires_at.is_(None),
                       ModerationAction.expires_at > now))
            .scalar_subquery())


def _count_since(db: Session, owner_col, owner: str, time_col,
                 since: datetime) -> int:
    """Rows owned by `owner` with `time_col` after `since` -- a DB rate limit."""
    return (db.query(func.count())
              .filter(owner_col == owner, time_col > since.isoformat())
              .scalar() or 0)


_HEX_KEY = re.compile(r"^[0-9a-f]{64}$")


def _key_hex(value: str) -> str:
    """A key in its one canonical form -- 64 lowercase hex -- or 422.

    One form only, because keys are compared as strings everywhere (uniqueness,
    blocks, reports); accepting upper case too would let one key be two rows.
    """
    if not isinstance(value, str) or not _HEX_KEY.match(value):
        raise HTTPException(status_code=422, detail="Malformed key")
    return value


def _unb64(value: str, max_bytes: int, exact: Optional[int] = None) -> bytes:
    try:
        raw = base64.b64decode(value or "", validate=True)
    except (ValueError, TypeError):
        raise HTTPException(status_code=422, detail="Malformed field")
    if len(raw) > max_bytes or (exact is not None and len(raw) != exact):
        raise HTTPException(status_code=422, detail="Malformed field")
    return raw


def _refusal(status: int, detail: str, reason: str) -> JSONResponse:
    """A refusal the app can act on: `reason` is a fixed word it switches on."""
    return JSONResponse(status_code=status,
                        content={"detail": detail, "reason": reason})


_ELIGIBILITY_COPY = {
    "ineligible": "Nearby isn't available on this account.",
    "needs_card": "Make your traveller card first -- Nearby is part of Connect.",
    "restricted": ("Nearby is restricted on this account. "
                   "Open Account → Safety for details."),
}

NEARBY_CHALLENGE_TTL = timedelta(minutes=10)
NEARBY_CHALLENGES_PER_HOUR = 10
NEARBY_MAX_ACTIVE_KEYS = 3
NEARBY_NEW_KEYS_PER_WEEK = 3


def _certificate_response(db: Session, key: "NearbyDeviceKey") -> dict:
    now_s = int(time.time())
    cert = _ca.issue(bytes.fromhex(key.ed_pub), bytes.fromhex(key.x_pub),
                     now_s=now_s)
    key.last_cert_at = _iso_now()
    db.commit()
    expires = datetime.fromtimestamp(now_s + nearby_ca.CERT_DAYS * 86400)
    return {"key_id": key.id, "certificate": base64.b64encode(cert).decode(),
            "expires_at": expires.isoformat()}


@app.post("/api/nearby/device-keys/challenge")
def nearby_key_challenge(request: Request, db: Session = Depends(get_db)):
    """A single-use nonce for registering keys, and the key the MAC is under."""
    email = _caller(request)
    if _ca is None:
        raise HTTPException(status_code=503,
                            detail="Nearby verification isn't set up yet.")
    if _count_since(db, NearbyKeyChallenge.user_email, email,
                    NearbyKeyChallenge.created_at,
                    datetime.now() - timedelta(hours=1)) \
            >= NEARBY_CHALLENGES_PER_HOUR:
        raise HTTPException(status_code=429,
                            detail="Too many attempts. Try again in an hour.")
    nonce = base64.b64encode(secrets.token_bytes(nearby_ca.NONCE_LEN)).decode()
    db.add(NearbyKeyChallenge(user_email=email, nonce=nonce,
                              created_at=_iso_now(), used=False))
    db.commit()
    return {"nonce": nonce,
            "pop_pub": base64.b64encode(_ca.pop_pub).decode()}


class DeviceKeySchema(BaseModel):
    ed_pub: str
    x_pub: str
    platform: str = ""
    nonce: str
    ed_sig: str
    x_mac: str


@app.post("/api/nearby/device-keys")
def nearby_register_key(data: DeviceKeySchema, request: Request,
                        db: Session = Depends(get_db)):
    """Register this phone's Nearby keys and get its first certificate.

    The nonce is spent before anything is checked, so a failed attempt cannot
    be retried with the same one. A key already held by another account is a
    409: proof of possession means that can only be the same phone under a
    different account, and the app answers it by making new keys -- one key,
    one account, or a block on the key would land on the wrong person.
    """
    email = _caller(request)
    if _ca is None:
        raise HTTPException(status_code=503,
                            detail="Nearby verification isn't set up yet.")
    ed_hex, x_hex = _key_hex(data.ed_pub), _key_hex(data.x_pub)
    nonce = _unb64(data.nonce, nearby_ca.NONCE_LEN, exact=nearby_ca.NONCE_LEN)
    ed_sig = _unb64(data.ed_sig, 64)
    x_mac = _unb64(data.x_mac, 32)

    # Spent in one conditional UPDATE, so two requests racing with the same
    # nonce cannot both see it unused: exactly one of them changes the row.
    spent = (db.query(NearbyKeyChallenge)
               .filter(NearbyKeyChallenge.nonce == data.nonce,
                       NearbyKeyChallenge.user_email == email,
                       NearbyKeyChallenge.used == False,  # noqa: E712
                       NearbyKeyChallenge.created_at
                       > (datetime.now() - NEARBY_CHALLENGE_TTL).isoformat())
               .update({NearbyKeyChallenge.used: True},
                       synchronize_session=False))
    db.commit()
    if spent != 1:
        raise HTTPException(status_code=400,
                            detail="That step expired. Please try again.")
    if not _ca.verify_pop(bytes.fromhex(ed_hex), bytes.fromhex(x_hex), nonce,
                          ed_sig, x_mac):
        raise HTTPException(status_code=400,
                            detail="These keys could not be verified.")

    ok, why = _nearby_eligible(db, email)
    if not ok:
        return _refusal(403, _ELIGIBILITY_COPY[why], why)

    def _existing_or_409():
        found = (db.query(NearbyDeviceKey)
                   .filter(or_(NearbyDeviceKey.ed_pub == ed_hex,
                               NearbyDeviceKey.x_pub == x_hex))
                   .first())
        if found is not None and (
                found.user_email != email or found.ed_pub != ed_hex
                or found.x_pub != x_hex or found.revoked_at):
            # Revoked keys stay revoked: re-registering one would quietly undo
            # the retirement that a fourth phone, or the person, asked for.
            raise HTTPException(status_code=409,
                                detail="These keys can't be used. "
                                       "Make new ones and try again.")
        return found

    existing = _existing_or_409()
    if existing is not None:
        return _certificate_response(db, existing)

    # The account row is locked for the count-then-insert below, so ten
    # registrations at once cannot all see "fewer than three" (Postgres; SQLite
    # serialises writers anyway). Same idiom as the session refresh.
    u = (db.query(User).filter(func.lower(User.email) == email)
           .with_for_update().first())
    week_ago = datetime.now() - timedelta(days=7)
    recent = (db.query(NearbyDeviceKey)
                .filter(NearbyDeviceKey.user_email == email,
                        NearbyDeviceKey.created_at > week_ago.isoformat())
                .order_by(NearbyDeviceKey.created_at).all())
    if len(recent) >= NEARBY_NEW_KEYS_PER_WEEK:
        # Bounds how fast a blocked person can come back as a "new" phone:
        # every key is one more identity a blocker would have to block again.
        when = datetime.fromisoformat(recent[0].created_at) + timedelta(days=7)
        raise HTTPException(
            status_code=429,
            detail=f"You can add another phone on {when:%d %b %Y}.")

    key = NearbyDeviceKey(
        user_id=u.id if u else None, user_email=email, ed_pub=ed_hex,
        x_pub=x_hex,
        platform=data.platform if data.platform in ("android", "ios") else "",
        created_at=_iso_now())
    db.add(key)
    try:
        db.flush()
    except IntegrityError:
        # A double tap raced this one in: answer as the re-registration it is.
        db.rollback()
        existing = _existing_or_409()
        if existing is None:
            raise HTTPException(status_code=409, detail="Please try again.")
        return _certificate_response(db, existing)
    active = (db.query(NearbyDeviceKey)
                .filter(NearbyDeviceKey.user_email == email,
                        NearbyDeviceKey.revoked_at.is_(None))
                .order_by(NearbyDeviceKey.created_at, NearbyDeviceKey.id).all())
    for old in active[:max(0, len(active) - NEARBY_MAX_ACTIVE_KEYS)]:
        old.revoked_at = _iso_now()
    db.commit()
    db.refresh(key)
    _audit(email, "nearby_key_register", target=email, detail=ed_hex[:8])
    return _certificate_response(db, key)


@app.get("/api/nearby/certificate")
def nearby_renew_certificate(key_id: int, request: Request,
                             db: Session = Depends(get_db)):
    """A fresh certificate for one of the caller's active keys.

    The phone renews when fewer than 7 days remain. A restricted account is
    refused here, and that refusal is the whole offline reach of a
    restriction: the old certificate lapses on everyone's phone in days.
    """
    email = _caller(request)
    if _ca is None:
        raise HTTPException(status_code=503,
                            detail="Nearby verification isn't set up yet.")
    key = (db.query(NearbyDeviceKey)
             .filter(NearbyDeviceKey.id == key_id,
                     NearbyDeviceKey.user_email == email).first())
    if key is None:
        raise HTTPException(status_code=404, detail="Not found")
    if key.revoked_at:
        return _refusal(403, "This phone's Nearby keys were retired.",
                        "revoked")
    ok, why = _nearby_eligible(db, email)
    if not ok:
        return _refusal(403, _ELIGIBILITY_COPY[why], why)
    return _certificate_response(db, key)


@app.delete("/api/nearby/device-keys/{key_id}")
def nearby_revoke_key(key_id: int, request: Request,
                      db: Session = Depends(get_db)):
    """Retire one of the caller's keys (sign-out, a lost phone). Idempotent."""
    email = _caller(request)
    key = (db.query(NearbyDeviceKey)
             .filter(NearbyDeviceKey.id == key_id,
                     NearbyDeviceKey.user_email == email).first())
    if key is None:
        raise HTTPException(status_code=404, detail="Not found")
    if not key.revoked_at:
        key.revoked_at = _iso_now()
        db.commit()
        _audit(email, "nearby_key_revoke", target=email,
               detail=key.ed_pub[:8])
    return {"status": "revoked"}


def _excluded_ids(pref: Optional["NearbyPreference"]) -> set:
    try:
        return {int(i) for i in pyjson.loads(pref.excluded_match_ids or "[]")}
    except (ValueError, TypeError, AttributeError):
        return set()


def _shares_with_matches(pref: Optional["NearbyPreference"]) -> bool:
    # No row is the default, and the default is on.
    return pref is None or pref.share_with_matches is not False


def _match_ids_of(db: Session, email: str) -> dict:
    """{match_id: the other person's email, lower-case} for every match of
    `email`, whatever case the match row was written in."""
    email = (email or "").lower()
    rows = (db.query(ConnectMatch)
              .filter(or_(func.lower(ConnectMatch.user_a) == email,
                          func.lower(ConnectMatch.user_b) == email)).all())
    return {m.id: ((m.user_b if (m.user_a or "").lower() == email
                    else m.user_a) or "").lower() for m in rows}


@app.get("/api/nearby/preferences")
def nearby_get_preferences(request: Request, db: Session = Depends(get_db)):
    email = _caller(request)
    pref = (db.query(NearbyPreference)
              .filter(NearbyPreference.user_email == email).first())
    return {"share_with_matches": _shares_with_matches(pref),
            "excluded_match_ids": sorted(_excluded_ids(pref))}


class NearbyPreferenceSchema(BaseModel):
    share_with_matches: bool = True
    excluded_match_ids: List[int] = []


@app.put("/api/nearby/preferences")
def nearby_put_preferences(data: NearbyPreferenceSchema, request: Request,
                           db: Session = Depends(get_db)):
    """Whether matches may recognise you nearby: all of them, or all but some."""
    email = _caller(request)
    wanted = set(data.excluded_match_ids)
    if len(wanted) > 500 or not wanted <= set(_match_ids_of(db, email)):
        raise HTTPException(status_code=422,
                            detail="Those aren't your conversations.")
    pref = (db.query(NearbyPreference)
              .filter(NearbyPreference.user_email == email).first())
    if pref is None:
        pref = NearbyPreference(user_email=email)
        db.add(pref)
    pref.share_with_matches = data.share_with_matches
    pref.excluded_match_ids = pyjson.dumps(sorted(wanted))
    pref.updated_at = _iso_now()
    try:
        db.commit()
    except IntegrityError:
        # Two saves raced to create the row; the later one wins, as a save does.
        db.rollback()
        pref = (db.query(NearbyPreference)
                  .filter(NearbyPreference.user_email == email).first())
        pref.share_with_matches = data.share_with_matches
        pref.excluded_match_ids = pyjson.dumps(sorted(wanted))
        pref.updated_at = _iso_now()
        db.commit()
    return {"share_with_matches": pref.share_with_matches,
            "excluded_match_ids": sorted(wanted)}


@app.get("/api/nearby/match-keys")
def nearby_match_keys(request: Request, db: Session = Depends(get_db)):
    """The Nearby keys of the caller's matches, so their phones recognise each
    other offline and file Bluetooth messages under the right Connect thread.

    This tells a match when you are near them, so it is as narrow as it can
    be: no one blocked either way; no one who switched sharing off or excluded
    this match; nobody at all for a caller who switched it off (recognition
    needs both phones, so they could not use the list); nobody who could not
    hold a certificate themselves (suspended, restricted, no card) and no
    shadowbanned account; active keys only; public ids, never emails.
    """
    email = _caller(request)
    mine = (db.query(NearbyPreference)
              .filter(NearbyPreference.user_email == email).first())
    if not _shares_with_matches(mine) or not _nearby_eligible(db, email)[0]:
        return {"matches": []}
    others = _match_ids_of(db, email)
    my_excluded = _excluded_ids(mine)
    blocked = _blocked_emails_ci(db, email)
    candidates = {mid: o for mid, o in others.items()
                  if o not in blocked and mid not in my_excluded}
    if not candidates:
        return {"matches": []}
    emails = set(candidates.values())
    prefs = {p.user_email: p for p in db.query(NearbyPreference)
             .filter(NearbyPreference.user_email.in_(emails))}
    profiles = {(p.user_email or "").lower(): p for p in db.query(ConnectProfile)
                .filter(func.lower(ConnectProfile.user_email).in_(emails))}
    keys_by: dict = {}
    for k in (db.query(NearbyDeviceKey)
                .filter(NearbyDeviceKey.user_email.in_(emails),
                        NearbyDeviceKey.revoked_at.is_(None))
                .order_by(NearbyDeviceKey.id)):
        keys_by.setdefault(k.user_email, []).append(
            {"ed_pub": k.ed_pub, "x_pub": k.x_pub})
    # _nearby_eligible for the whole set at once: an Active account, a card
    # (the profiles above) and no live nearby_restricted or suspended action.
    active = {(e or "").lower() for (e,) in db.query(User.email).filter(
        func.lower(User.email).in_(emails), User.status == "Active")}
    now = _iso_now()
    restricted = {(e or "").lower() for (e,) in db.query(
        ModerationAction.subject_email).filter(
            func.lower(ModerationAction.subject_email).in_(emails),
            ModerationAction.kind.in_(("nearby_restricted", "suspended")),
            ModerationAction.revoked_at.is_(None),
            or_(ModerationAction.expires_at.is_(None),
                ModerationAction.expires_at > now))}
    out = []
    for mid, other in sorted(candidates.items()):
        prof, pref = profiles.get(other), prefs.get(other)
        if (prof is None or prof.shadowbanned or not keys_by.get(other)
                or not _shares_with_matches(pref)
                or mid in _excluded_ids(pref)
                or other not in active or other in restricted):
            continue
        out.append({"match_id": mid, "public_id": _public_id_for(db, prof),
                    "keys": keys_by[other]})
    return {"matches": out}


# What a phone may say about someone it blocked, beyond the block itself:
# counts of what its local safety rules saw, never the content.
SIGNAL_KINDS = ("duplicate_messages", "rate_limited", "link_warning",
                "money_request", "code_request", "malformed_packets")
NEARBY_BLOCKS_PER_CALL = 50
NEARBY_SIGNAL_COUNT_CAP = 1000


class NearbyBlockItem(BaseModel):
    key: str
    created_at: str = ""


class NearbySignalItem(BaseModel):
    key: str
    kind: str
    count: int = 1


class NearbyBlocksSchema(BaseModel):
    blocks: List[NearbyBlockItem] = []
    signals: List[NearbySignalItem] = []


def _key_owner(db: Session, key_hex: str) -> Optional[str]:
    """The account a key was registered to, revoked or not."""
    row = (db.query(NearbyDeviceKey.user_email)
             .filter(NearbyDeviceKey.ed_pub == key_hex).first())
    return row[0] if row else None


def _store_signals(db: Session, signals, allowed_keys: set, source: str,
                   report_id: Optional[int] = None) -> None:
    for s in signals[:NEARBY_BLOCKS_PER_CALL]:
        if (s.kind not in SIGNAL_KINDS or not _HEX_KEY.match(s.key or "")
                or s.key not in allowed_keys):
            continue
        db.add(RiskSignal(subject_key=s.key,
                          subject_email=_key_owner(db, s.key),
                          kind=s.kind,
                          count=max(1, min(int(s.count),
                                           NEARBY_SIGNAL_COUNT_CAP)),
                          source=source, report_id=report_id,
                          created_at=_iso_now()))


@app.post("/api/nearby/blocks")
def nearby_sync_blocks(data: NearbyBlocksSchema, request: Request,
                       db: Session = Depends(get_db)):
    """Store blocks made offline. Idempotent: the phone resends until it hears
    back, so a replay must change nothing -- signals included, which are
    accepted only for a block this call actually stored.

    The block reaches Connect only when the two already share a match. For a
    stranger it must NOT: a Connect block shows up in the blocker's Connect
    block list (name, photo, handle), and even a silent one makes the person
    vanish from the blocker's search -- either way, blocking a key heard over
    Bluetooth would answer "whose key is this?", which is exactly what the
    certificate is built never to say. A matched pair already know each
    other's accounts, so for them it reveals nothing. A malformed key is
    skipped rather than failing the batch: the phone resends until it gets an
    answer, and one bad entry must not wedge every block behind it.
    """
    email = _caller(request)
    if len(data.blocks) > NEARBY_BLOCKS_PER_CALL:
        raise HTTPException(status_code=422, detail="Too many at once")
    own = {k for (k,) in db.query(NearbyDeviceKey.ed_pub)
           .filter(NearbyDeviceKey.user_email == email)}
    new_keys: set = set()
    for item in data.blocks:
        key = (item.key or "").strip()
        if not _HEX_KEY.match(key) or key in own:
            continue
        owner = _key_owner(db, key)
        row = (db.query(NearbyBlock)
                 .filter(NearbyBlock.blocker_email == email,
                         NearbyBlock.blocked_key == key).first())
        if row is None:
            db.add(NearbyBlock(blocker_email=email, blocked_key=key,
                               blocked_email=owner, created_at=_iso_now()))
            new_keys.add(key)
        elif row.blocked_email is None and owner:
            # The key was registered after it was first blocked.
            row.blocked_email = owner
        if (owner and owner != email and _matched(db, email, owner)
                # The caller's own block, not "blocked either way": if only
                # the other side had blocked, skipping this would lose the
                # caller's block the moment they unblocked.
                and not db.query(ConnectBlock.id).filter(
                    func.lower(ConnectBlock.blocker_email) == email,
                    func.lower(ConnectBlock.blocked_email) == owner).first()):
            db.add(ConnectBlock(blocker_email=email, blocked_email=owner,
                                created_at=_now_str()))
        try:
            # Per item, so a race on one cannot roll back the others.
            db.commit()
        except IntegrityError:
            # The phone's own resend raced this call; that block is stored.
            db.rollback()
            new_keys.discard(key)
    _store_signals(db, data.signals, new_keys, "block")
    db.commit()
    if new_keys:
        _audit(email, "nearby_block_sync", target=email,
               detail=f"{len(new_keys)} new")
    return {"status": "ok", "stored": len(new_keys)}


@app.delete("/api/nearby/blocks/{key}")
def nearby_unblock(key: str, request: Request, db: Session = Depends(get_db)):
    """Lift a Nearby block. A Connect block it made stays until it is lifted in
    Connect (Account settings): undoing one should not silently undo both."""
    email = _caller(request)
    key = _key_hex(key)
    (db.query(NearbyBlock)
       .filter(NearbyBlock.blocker_email == email,
               NearbyBlock.blocked_key == key)
       .delete(synchronize_session=False))
    db.commit()
    return {"status": "ok"}


BLOCK_HASH_DOMAIN = b"GoYoBlockHash/2"
NEARBY_BLOCK_LIST_CAP = 2000


def block_hash(ed_hex: str) -> str:
    """SHA-256(GoYoBlockHash/2 ‖ ed_pub), hex: how a blocker's phone knows a
    blocked person's OTHER phones.

    A hash and not the key, on purpose: with the key a phone can run trust
    probes. But the domain is public, so anyone holding a key can test it
    against a list of hashes -- a hash is a recognition list, never a secret.
    That is why the route below hands out hashes only for people the caller
    already knows: an account they met through one of its keys (so they learn
    only that its phones are one person's), or a Connect match. Hashing the
    keys of anyone blocked from a Discover card would let block/fetch/unblock
    answer "is this the account behind the key I heard over Bluetooth?".
    """
    return hashlib.sha256(BLOCK_HASH_DOMAIN + bytes.fromhex(ed_hex)).hexdigest()


@app.get("/api/nearby/blocks")
def nearby_blocked_keys(request: Request, db: Session = Depends(get_db)):
    """What this phone should refuse, as two lists.

    `keys`: the keys the caller blocked themselves -- they already hold them.
    `key_hashes`: block_hash() of every OTHER active key of an account the
    caller blocked on Nearby, or blocked on Connect while they were matched,
    so that person's new phone is still refused. A Connect block of anyone
    else adds nothing here (see block_hash: it would be an account oracle);
    that person's phone is refused once it contacts them and is blocked.
    Only the caller's own blocks: being blocked never hands you anything.
    """
    email = _caller(request)
    keys = {k for (k,) in db.query(NearbyBlock.blocked_key)
            .filter(NearbyBlock.blocker_email == email)}
    accounts = {(e or "").lower() for (e,) in db.query(NearbyBlock.blocked_email)
                .filter(NearbyBlock.blocker_email == email,
                        NearbyBlock.blocked_email.isnot(None))}
    accounts |= {other for other in (
                     (e or "").lower() for (e,) in db.query(ConnectBlock.blocked_email)
                     .filter(func.lower(ConnectBlock.blocker_email) == email))
                 if _matched(db, email, other)}
    hashes = set()
    if accounts:
        hashes = {block_hash(k) for (k,) in db.query(NearbyDeviceKey.ed_pub)
                  .filter(NearbyDeviceKey.user_email.in_(accounts),
                          NearbyDeviceKey.revoked_at.is_(None))
                  if k not in keys}
    return {"keys": sorted(keys)[:NEARBY_BLOCK_LIST_CAP],
            "key_hashes": sorted(hashes)[:NEARBY_BLOCK_LIST_CAP],
            "truncated": (len(keys) > NEARBY_BLOCK_LIST_CAP
                          or len(hashes) > NEARBY_BLOCK_LIST_CAP)}


class ConnectMuteSchema(BaseModel):
    until: Optional[str] = None


@app.put("/api/connect/mutes/{match_id}")
def connect_mute(match_id: int, data: ConnectMuteSchema, request: Request,
                 db: Session = Depends(get_db)):
    """Silence this conversation's phone notifications. Nothing else changes:
    no block, the bell and the live socket still carry it. `until` is UTC (a
    time with no offset is read as UTC), stored as this server's local time
    like every other time it compares."""
    email = _caller(request)
    _match_or_403(db, match_id, email)
    until = None
    if data.until:
        parsed = _client_time(data.until)
        if parsed is None:
            raise HTTPException(status_code=422, detail="Malformed time")
        until = parsed.isoformat()

    def _upsert():
        row = (db.query(ConnectMute)
                 .filter(ConnectMute.user_email == email,
                         ConnectMute.match_id == match_id).first())
        if row is None:
            row = ConnectMute(user_email=email, match_id=match_id,
                              created_at=_iso_now())
            db.add(row)
        row.until = until
        db.commit()

    try:
        _upsert()
    except IntegrityError:
        db.rollback()      # a double tap made the row first; set it again
        _upsert()
    return {"match_id": match_id, "until": until}


@app.delete("/api/connect/mutes/{match_id}")
def connect_unmute(match_id: int, request: Request,
                   db: Session = Depends(get_db)):
    email = _caller(request)
    (db.query(ConnectMute)
       .filter(ConnectMute.user_email == email,
               ConnectMute.match_id == match_id)
       .delete(synchronize_session=False))
    db.commit()
    return {"match_id": match_id, "until": None}


# ── Safety reports ──────────────────────────────────────────────────────────
REPORT_REASONS = ("harassment", "spam", "impersonation", "suspicious",
                  "threats", "other")
REPORT_CONTEXTS = ("request", "chat", "profile")
REPORT_STATUSES = ("Open", "Under review", "Actioned", "Dismissed")
_OPEN_STATUSES = ("Open", "Under review")
NEARBY_REPORTS_PER_DAY = 10
NEARBY_OPEN_REPORTS_PER_SUBJECT = 3
REPORT_EVIDENCE_MAX = 10
EVIDENCE_PER_REPORT_CAP = 30
_CLIENT_ID = re.compile(r"^[A-Za-z0-9_-]{1,64}$")

# What the reporter sees. Deliberately coarse: the outcome is theirs to know
# happened, but what was done to someone else is not.
_REPORTER_STATUS = {"Open": "Received", "Under review": "Under review",
                    "Actioned": "Reviewed — action taken",
                    "Dismissed": "Reviewed — no action"}

_EVIDENCE_KIND = {safety_evidence.KIND_MESSAGE: "message",
                  safety_evidence.KIND_REQUEST: "request",
                  safety_evidence.KIND_ACCEPT: "accept"}


def _reason_word(text: str) -> str:
    """The queue's vocabulary for a free-text reason from an older client."""
    t = (text or "").lower()
    for needle, word in (("harass", "harassment"), ("abuse", "harassment"),
                         ("spam", "spam"), ("scam", "spam"),
                         ("impersonat", "impersonation"), ("fake", "impersonation"),
                         ("threat", "threats"), ("violen", "threats"),
                         ("suspicious", "suspicious")):
        if needle in t:
            return word
    return "other"


def _clamped_capture(value: str) -> str:
    """The client's 'when I saw it', held to the last 30 days and now.

    Reports filed offline arrive late, so the client's time is the right
    one -- but only within reason, as offline visit claims are. It arrives in
    UTC and is stored as local time, like every other time here.
    """
    now = datetime.now()
    seen = _client_time(value)
    if seen is None:
        return now.isoformat()
    return max(now - timedelta(days=30),
               min(seen, now + timedelta(minutes=5))).isoformat()


def _add_evidence(db: Session, report: "SafetyReport", raw: bytes, kind: str,
                  sig_valid: bool = False, recipient_bound: bool = False,
                  sent_at: Optional[str] = None) -> None:
    db.add(SafetyEvidence(report_id=report.id, kind=kind,
                          wrapped=key_service.wrap_evidence(report.id, raw),
                          sig_valid=sig_valid, recipient_bound=recipient_bound,
                          sha256=hashlib.sha256(raw).hexdigest(),
                          sent_at=sent_at, created_at=_iso_now()))
    report.evidence_count = (report.evidence_count or 0) + 1
    if sig_valid and recipient_bound:
        report.evidence_verified = True


def _feed_safety_queue(db: Session, *, source: str, reporter: str,
                       reason: str, reported_email: Optional[str] = None,
                       reported_key: Optional[str] = None,
                       note: Optional[str] = None,
                       context: Optional[str] = None,
                       quote: Optional[str] = None,
                       quote_kind: str = "quote") -> None:
    """Put a report from one of the older routes into the review queue.

    Those routes keep their own tables and answers (older builds depend on
    both); this adds the queue row moderators work from. A second report on
    the same person while the first is still open adds its quote to it
    rather than a new case, the same rule those routes follow.
    """
    # Lower-case like every other Nearby/safety row: the Connect routes pass
    # addresses as the match or profile row spells them.
    reported_email = (reported_email or "").lower() or None
    q = db.query(SafetyReport).filter(SafetyReport.source == source,
                                      SafetyReport.reporter_email == reporter,
                                      SafetyReport.status.in_(_OPEN_STATUSES))
    q = (q.filter(SafetyReport.reported_email == reported_email)
         if reported_email else
         q.filter(SafetyReport.reported_key == reported_key))
    report = q.first()
    if report is None:
        report = SafetyReport(
            client_report_id=f"{source}-{uuid.uuid4().hex}", source=source,
            reporter_email=reporter, reported_email=reported_email,
            reported_key=reported_key, reason=_reason_word(reason),
            note=(note or None), context=context, captured_at=_iso_now(),
            created_at=_iso_now(), status="Open", evidence_count=0,
            evidence_verified=False)
        db.add(report)
        db.flush()
    if quote and (report.evidence_count or 0) < EVIDENCE_PER_REPORT_CAP:
        _add_evidence(db, report, quote.encode("utf-8"), quote_kind)
    db.commit()


def _feed_safety_queue_quietly(db: Session, **kw) -> None:
    """_feed_safety_queue for routes whose answer must not change: a queue
    problem costs the queue row, never the report the older route stored."""
    try:
        _feed_safety_queue(db, **kw)
    except Exception as exc:  # noqa: BLE001 -- the report itself is saved
        db.rollback()
        log.error("[safety] queue row not written: %s", type(exc).__name__)


class NearbyReportSchema(BaseModel):
    client_report_id: str
    reason: str
    note: str = ""
    context: str = "chat"
    reported_key: str
    captured_at: str = ""
    evidence: List[str] = []
    signals: List[NearbySignalItem] = []


@app.post("/api/nearby/reports")
def nearby_report(data: NearbyReportSchema, request: Request,
                  db: Session = Depends(get_db)):
    """A report filed offline, with the reported messages as evidence.

    Each piece of evidence is the sender's signed envelope as it arrived. It
    is checked twice: `sig_valid`, the reported key signed it; and
    `recipient_bound`, it was addressed to one of the reporter's own keys. A
    report whose evidence fails either check is still stored -- it is still
    an allegation -- but is never shown to a moderator as verified.

    No automatic penalty follows. A report is a claim; only a moderator's
    action restricts anyone (the Connect routes' trust score is unchanged).
    """
    email = _caller(request)
    if not _CLIENT_ID.match(data.client_report_id or ""):
        raise HTTPException(status_code=422, detail="Malformed report id")
    if data.reason not in REPORT_REASONS or data.context not in REPORT_CONTEXTS:
        raise HTTPException(status_code=422, detail="Unknown reason")
    key = _key_hex(data.reported_key)

    existing = (db.query(SafetyReport)
                  .filter(SafetyReport.reporter_email == email,
                          SafetyReport.client_report_id == data.client_report_id)
                  .first())
    if existing is not None:
        return {"report_id": existing.id, "status": "received",
                "evidence_verified": bool(existing.evidence_verified)}

    if len(data.evidence) > REPORT_EVIDENCE_MAX:
        raise HTTPException(status_code=422, detail="Too many messages")
    envelopes = []
    for item in data.evidence:
        raw = _unb64(item, nearby_ca.MAX_TLV)
        try:
            env = safety_evidence.parse_envelope(raw)
        except safety_evidence.EvidenceError:
            raise HTTPException(status_code=422, detail="Malformed message")
        if env.kind not in _EVIDENCE_KIND:
            raise HTTPException(status_code=422, detail="Malformed message")
        envelopes.append((raw, env))

    own = {k for (k,) in db.query(NearbyDeviceKey.ed_pub)
           .filter(NearbyDeviceKey.user_email == email)}
    if key in own:
        raise HTTPException(status_code=422, detail="Cannot report yourself")
    # Nearby reports only: rows the Connect and legacy routes feed into the
    # queue have their own limits and must not use up this one.
    if (db.query(func.count(SafetyReport.id))
          .filter(SafetyReport.reporter_email == email,
                  SafetyReport.source == "nearby",
                  SafetyReport.created_at
                  > (datetime.now() - timedelta(days=1)).isoformat())
          .scalar() or 0) >= NEARBY_REPORTS_PER_DAY:
        raise HTTPException(status_code=429,
                            detail="You've sent a lot of reports today. "
                                   "This one will go tomorrow.")
    open_on_subject = (db.query(func.count(SafetyReport.id))
                         .filter(SafetyReport.reporter_email == email,
                                 SafetyReport.reported_key == key,
                                 SafetyReport.status.in_(_OPEN_STATUSES))
                         .scalar() or 0)
    if open_on_subject >= NEARBY_OPEN_REPORTS_PER_SUBJECT:
        # 409, which the app treats as delivered: the earlier reports are
        # still open, and a fourth adds nothing a moderator does not have.
        raise HTTPException(status_code=409,
                            detail="You've already reported this person.")

    report = SafetyReport(
        client_report_id=data.client_report_id, source="nearby",
        reporter_email=email, reported_email=_key_owner(db, key),
        reported_key=key, reason=data.reason,
        note=sanitize_text(data.note).strip()[:500] or None,
        context=data.context, captured_at=_clamped_capture(data.captured_at),
        created_at=_iso_now(), status="Open", evidence_count=0,
        evidence_verified=False)
    db.add(report)
    try:
        db.flush()
    except IntegrityError:
        # The same client id raced in on another request; answer as a replay.
        db.rollback()
        existing = (db.query(SafetyReport)
                      .filter(SafetyReport.reporter_email == email,
                              SafetyReport.client_report_id
                              == data.client_report_id).first())
        return {"report_id": existing.id, "status": "received",
                "evidence_verified": bool(existing.evidence_verified)}
    own_bytes = {bytes.fromhex(k) for k in own}
    for raw, env in envelopes:
        signed = (safety_evidence.verify_envelope(env)
                  and env.sender_pub.hex() == key)
        bound = signed and env.recipient_pub in own_bytes
        _add_evidence(db, report, raw, _EVIDENCE_KIND[env.kind],
                      sig_valid=signed, recipient_bound=bound,
                      sent_at=datetime.fromtimestamp(
                          min(env.sent_at_ms, 32503680000000) / 1000)
                      .isoformat())
    _store_signals(db, data.signals, {key}, "report", report_id=report.id)
    db.commit()
    _audit(email, "nearby_report", target=f"report:{report.id}",
           detail=data.reason, severity="warning")
    return {"report_id": report.id, "status": "received",
            "evidence_verified": bool(report.evidence_verified)}


@app.get("/api/nearby/reports/mine")
def nearby_my_reports(request: Request, db: Session = Depends(get_db)):
    """The caller's own reports and where each stands -- nothing more.

    Never who it was about, never what was done: the reporter learns that a
    moderator looked and whether action followed, which is theirs to know.
    """
    email = _caller(request)
    rows = (db.query(SafetyReport)
              .filter(SafetyReport.reporter_email == email)
              .order_by(SafetyReport.id.desc()).limit(100).all())
    return {"reports": [{"report_id": r.id,
                         "client_report_id": r.client_report_id,
                         "source": r.source, "created_at": r.created_at,
                         "status": _REPORTER_STATUS.get(r.status, "Received")}
                        for r in rows]}


# ── "Add on Connect" ────────────────────────────────────────────────────────
LINK_CONSENT_MAX_S = 72 * 3600


class LinkConsentSchema(BaseModel):
    statement: str
    sig_lo: str
    sig_hi: str


def _link_answer(db: Session, row: "NearbyLinkConsent", email: str) -> dict:
    if row.status != "linked" or row.match_id is None:
        return {"status": row.status}
    m = db.query(ConnectMatch).get(row.match_id)
    if m is None:
        # The match is gone (unmatched, or an account was deleted); a resend
        # of the old consent must not bring it back or fail.
        return {"status": "not_linked"}
    other = (m.user_b if (m.user_a or "").lower() == email else m.user_a) or ""
    prof = (db.query(ConnectProfile)
              .filter(func.lower(ConnectProfile.user_email)
                      == other.lower()).first())
    if prof is None:
        return {"status": "not_linked"}
    return {"status": "linked", "match_id": m.id,
            "public_id": _public_id_for(db, prof)}


def _active_key_owner(db: Session, key_hex: str) -> Optional[str]:
    """The account holding a key that is still in use -- never a retired one.

    A consent links two people now, so a key retired after a lost or stolen
    phone must not still speak for its owner: whoever holds that phone could
    otherwise link the owner to a stranger and learn their handle.
    """
    row = (db.query(NearbyDeviceKey.user_email)
             .filter(NearbyDeviceKey.ed_pub == key_hex,
                     NearbyDeviceKey.revoked_at.is_(None)).first())
    return row[0].lower() if row else None


@app.post("/api/nearby/link-consents")
@_one_at_a_time
def nearby_link_consent(data: LinkConsentSchema, request: Request,
                        db: Session = Depends(get_db)):
    """Turn an "Add on Connect" both people signed offline into a match.

    Either phone may upload it; the uploader must be one of the two signers,
    through a key they still hold. Accounts are never revealed over Bluetooth,
    so this is the first moment either side's account is involved -- and what
    the answer reveals is only the other person's public id.

    `not_linked` is the one answer for a block either way, a restriction or a
    shadowban, so it tells nobody which. `pending` means it may still work:
    the other phone has not registered its keys yet, or someone has no
    traveller card. The phone resends a pending consent until it expires.
    """
    email = _caller(request)
    statement = _unb64(data.statement, 1024)
    sig_lo = _unb64(data.sig_lo, 64, exact=64)
    sig_hi = _unb64(data.sig_hi, 64, exact=64)
    try:
        lc = safety_evidence.parse_link_consent(statement)
    except safety_evidence.EvidenceError:
        raise HTTPException(status_code=422, detail="Malformed consent")
    if not safety_evidence.verify_link_consent(lc, sig_lo, sig_hi):
        raise HTTPException(status_code=422,
                            detail="Both of you need to agree to this.")
    now_s = int(time.time())
    # Bounded on both sides: a consent "made" in the future would otherwise
    # stay usable for as long as its maker chose.
    if (lc.expires_at < now_s
            or lc.expires_at - lc.created_at > LINK_CONSENT_MAX_S
            or lc.created_at > now_s + 300
            or lc.expires_at > now_s + LINK_CONSENT_MAX_S + 300):
        raise HTTPException(status_code=400,
                            detail="This request expired. Ask again nearby.")

    lo_hex, hi_hex = lc.key_lo.hex(), lc.key_hi.hex()
    mine = {k for (k,) in db.query(NearbyDeviceKey.ed_pub)
            .filter(NearbyDeviceKey.user_email == email,
                    NearbyDeviceKey.revoked_at.is_(None),
                    NearbyDeviceKey.ed_pub.in_([lo_hex, hi_hex]))}
    if not mine:
        raise HTTPException(status_code=403,
                            detail="Only the two people who agreed can do this.")

    cid = lc.consent_id.hex()
    row = (db.query(NearbyLinkConsent)
             .filter(NearbyLinkConsent.consent_id == cid).first())
    stmt_b64 = base64.b64encode(statement).decode()
    if row is not None and row.statement != stmt_b64:
        raise HTTPException(status_code=409, detail="Conflicting request")
    if row is not None and row.status != "pending":
        return _link_answer(db, row, email)
    if row is None:
        row = NearbyLinkConsent(
            consent_id=cid, key_lo=lo_hex, key_hi=hi_hex, statement=stmt_b64,
            sig_lo=base64.b64encode(sig_lo).decode(),
            sig_hi=base64.b64encode(sig_hi).decode(), uploaded_by=email,
            status="pending",
            expires_at=datetime.fromtimestamp(lc.expires_at).isoformat(),
            created_at=_iso_now())
        db.add(row)
        try:
            db.flush()
        except IntegrityError:
            # The other phone uploaded the same consent at the same moment.
            db.rollback()
            row = (db.query(NearbyLinkConsent)
                     .filter(NearbyLinkConsent.consent_id == cid).first())
            if row is None or row.statement != stmt_b64:
                raise HTTPException(status_code=409,
                                    detail="Conflicting request")
            if row.status != "pending":
                return _link_answer(db, row, email)

    owner_lo = _active_key_owner(db, lo_hex)
    owner_hi = _active_key_owner(db, hi_hex)
    if owner_lo is None or owner_hi is None:
        db.commit()
        return {"status": "pending"}
    other = owner_hi if owner_lo == email else owner_lo
    prof_me = (db.query(ConnectProfile)
                 .filter(func.lower(ConnectProfile.user_email) == email).first())
    prof_other = (db.query(ConnectProfile)
                    .filter(func.lower(ConnectProfile.user_email)
                            == other).first())

    def _unusable(who):
        # Eligible, or only missing a traveller card (that is "pending"):
        # a deleted, suspended or restricted account is never linked.
        ok, why = _nearby_eligible(db, who)
        return not ok and why != "needs_card"

    refused = (owner_lo == owner_hi
               or _unusable(email) or _unusable(other)
               or other in _blocked_emails_ci(db, email)
               # A Nearby block either way counts too: the uploader signed
               # this, so it tells them nothing they do not already know.
               or db.query(NearbyBlock.id).filter(or_(
                   (NearbyBlock.blocker_email == email)
                   & (NearbyBlock.blocked_email == other),
                   (NearbyBlock.blocker_email == other)
                   & (NearbyBlock.blocked_email == email))).first() is not None
               or any(_live_action(db, who, kind)
                      for who in (email, other)
                      for kind in ("nearby_restricted", "connect_restricted",
                                   "suspended"))
               or (prof_me is not None and prof_me.shadowbanned)
               or (prof_other is not None and prof_other.shadowbanned))
    if refused:
        row.status = "not_linked"
        db.commit()
        return {"status": "not_linked"}
    if prof_me is None or prof_other is None:
        db.commit()
        return {"status": "pending", "detail": "Needs a traveller card"}

    match = _create_match(db, email, prof_me, other, prof_other)
    row.status, row.match_id = "linked", match.id
    db.commit()
    _audit(email, "nearby_link", target=f"match:{match.id}")
    return _link_answer(db, row, email)


# ── Restrictions and appeals, as the person sees them ───────────────────────
APPEAL_MAX_CHARS = 1000


def _live_actions_of(db: Session, email: str) -> list:
    now = _iso_now()
    return (db.query(ModerationAction)
              .filter(func.lower(ModerationAction.subject_email) == email,
                      ModerationAction.revoked_at.is_(None),
                      or_(ModerationAction.expires_at.is_(None),
                          ModerationAction.expires_at > now))
              .order_by(ModerationAction.id).all())


@app.get("/api/moderation/restrictions")
def my_restrictions(request: Request, db: Session = Depends(get_db)):
    """The caller's actions in force, in the words written for them.

    `internal_note` never leaves the admin side. A suspended account cannot
    sign in to read this; their way to appeal is support.
    """
    email = _caller(request)
    actions = _live_actions_of(db, email)
    appeals = {a.action_id: a for a in db.query(ModerationAppeal).filter(
        ModerationAppeal.action_id.in_([x.id for x in actions] or [0]))}
    out = []
    for a in actions:
        ap = appeals.get(a.id)
        out.append({
            "action_id": a.id, "kind": a.kind, "category": a.category,
            "reason": a.reason, "created_at": a.created_at,
            "expires_at": a.expires_at,
            "appeal": ({"status": ap.status, "created_at": ap.created_at,
                        "decided_at": ap.decided_at,
                        "decision_note": ap.decision_note} if ap else None)})
    return {"restrictions": out}


class AppealSchema(BaseModel):
    action_id: int
    text: str


@app.post("/api/moderation/appeals")
def file_appeal(data: AppealSchema, request: Request,
                db: Session = Depends(get_db)):
    """Appeal one action, once, while it is in force. A decision is final --
    the table's unique action_id is what makes it so."""
    email = _caller(request)
    text = sanitize_text(data.text or "").strip()
    if not text or len(text) > APPEAL_MAX_CHARS:
        raise HTTPException(status_code=422,
                            detail=f"Write up to {APPEAL_MAX_CHARS} characters.")
    action = next((a for a in _live_actions_of(db, email)
                   if a.id == data.action_id), None)
    if action is None:
        raise HTTPException(status_code=404, detail="Not found")
    if db.query(ModerationAppeal.id).filter(
            ModerationAppeal.action_id == action.id).first():
        raise HTTPException(status_code=409,
                            detail="You've already appealed this.")
    db.add(ModerationAppeal(action_id=action.id, user_email=email, text=text,
                            status="Open", created_at=_iso_now()))
    try:
        db.commit()
    except IntegrityError:
        db.rollback()
        raise HTTPException(status_code=409,
                            detail="You've already appealed this.")
    _audit(email, "moderation_appeal_filed", target=f"action:{action.id}")
    return {"status": "Open"}


# ── Admin: the safety queue ─────────────────────────────────────────────────
# Behind AccessGuardMiddleware (/api/admin*), so every caller is an Active
# Admin. Every write is audited with the admin's own address; so is every
# evidence view, which is the only route that turns evidence back into words.

APPEAL_WINDOW = timedelta(days=30)
EVIDENCE_KEEP_CLOSED = timedelta(days=90)
EVIDENCE_KEEP_MAX = timedelta(days=365)


def _mask_email(email: Optional[str]) -> str:
    """'a***@domain' -- enough to tell reporters apart, not to name them."""
    if not email or "@" not in email:
        return email or ""
    local, domain = email.split("@", 1)
    return f"{local[:1]}***@{domain}"


def _report_item(r: "SafetyReport") -> dict:
    return {"id": r.id, "created_at": r.created_at, "source": r.source,
            "reason": r.reason, "context": r.context, "status": r.status,
            "assigned_to": r.assigned_to,
            "reporter": _mask_email(r.reporter_email),
            "reported_email": r.reported_email,
            "reported_key": r.reported_key,
            "evidence_count": r.evidence_count or 0,
            "evidence_verified": bool(r.evidence_verified)}


def _action_item(a: "ModerationAction") -> dict:
    return {"id": a.id, "subject_email": a.subject_email, "kind": a.kind,
            "category": a.category, "reason": a.reason,
            "internal_note": a.internal_note,
            "report_ids": pyjson.loads(a.report_ids or "[]"),
            "actor": a.actor, "created_at": a.created_at,
            "expires_at": a.expires_at, "revoked_at": a.revoked_at,
            "revoked_by": a.revoked_by, "revoke_reason": a.revoke_reason,
            "live": a.revoked_at is None and (a.expires_at is None
                                              or a.expires_at > _iso_now())}


def _subject_filter(db: Session, report: "SafetyReport"):
    """Reports about the same person: their account, or any key they hold."""
    keys = set()
    if report.reported_email:
        keys = {k for (k,) in db.query(NearbyDeviceKey.ed_pub).filter(
            NearbyDeviceKey.user_email == report.reported_email)}
    if report.reported_key:
        keys.add(report.reported_key)
    conds = []
    if report.reported_email:
        conds.append(SafetyReport.reported_email == report.reported_email)
    if keys:
        conds.append(SafetyReport.reported_key.in_(keys))
    return or_(*conds) if conds else (SafetyReport.id == report.id), keys


def _subject_summary(db: Session, report: "SafetyReport") -> dict:
    """What a moderator needs to judge proportion: how many different people
    reported this person lately, how much of it is verified, what the rules
    noticed, and what was decided before. Counts only -- the reports
    themselves stay allegations."""
    cond, keys = _subject_filter(db, report)
    now = datetime.now()

    def distinct_since(days):
        return (db.query(func.count(func.distinct(SafetyReport.reporter_email)))
                  .filter(cond, SafetyReport.created_at
                          > (now - timedelta(days=days)).isoformat())
                  .scalar() or 0)

    ids = [i for (i,) in db.query(SafetyReport.id).filter(cond)]
    verified = (db.query(func.count(SafetyEvidence.id))
                  .filter(SafetyEvidence.report_id.in_(ids or [0]),
                          SafetyEvidence.sig_valid == True,  # noqa: E712
                          SafetyEvidence.recipient_bound == True)  # noqa: E712
                  .scalar() or 0)
    sig_conds = []
    if report.reported_email:
        sig_conds.append(RiskSignal.subject_email == report.reported_email)
    if keys:
        sig_conds.append(RiskSignal.subject_key.in_(keys))
    signals = {}
    if sig_conds:
        for kind, total in (db.query(RiskSignal.kind, func.sum(RiskSignal.count))
                              .filter(or_(*sig_conds))
                              .group_by(RiskSignal.kind)):
            signals[kind] = int(total or 0)
    actions = []
    if report.reported_email:
        actions = [_action_item(a) for a in db.query(ModerationAction)
                   .filter(func.lower(ModerationAction.subject_email)
                           == report.reported_email.lower())
                   .order_by(ModerationAction.id.desc())]
    open_appeals = (db.query(func.count(ModerationAppeal.id))
                      .filter(ModerationAppeal.action_id.in_(
                          [a["id"] for a in actions] or [0]),
                              ModerationAppeal.status == "Open")
                      .scalar() or 0)
    return {"reports_total": len(ids),
            "distinct_reporters_30d": distinct_since(30),
            "distinct_reporters_90d": distinct_since(90),
            "verified_evidence": verified, "signals": signals,
            "actions": actions, "open_appeals": open_appeals}


@app.get("/api/admin/safety/reports")
def admin_safety_reports(status: str = "", source: str = "", reason: str = "",
                         verified: str = "", q: str = "", page: int = 1,
                         page_size: int = 25, db: Session = Depends(get_db)):
    query = db.query(SafetyReport)
    if status:
        query = query.filter(SafetyReport.status == status)
    if source:
        query = query.filter(SafetyReport.source == source)
    if reason:
        query = query.filter(SafetyReport.reason == reason)
    if verified in ("true", "false"):
        query = query.filter(SafetyReport.evidence_verified
                             == (verified == "true"))
    term = (q or "").strip().lower()
    if term:
        like = f"%{term}%"
        # The reported side only. Matching reporters' addresses would let a
        # search answer "did this person report anyone?", which is exactly
        # what masking the reporter column is there to keep quiet.
        query = query.filter(or_(func.lower(SafetyReport.reported_email).like(like),
                                 SafetyReport.reported_key.like(f"{term}%")))
    page_size = max(1, min(int(page_size), 100))
    page = max(1, int(page))
    total = query.count()
    rows = (query.order_by(SafetyReport.id.desc())
                 .offset((page - 1) * page_size).limit(page_size).all())
    # Whole-table, so the tabs keep meaning the same thing on every page.
    counts = {s: 0 for s in REPORT_STATUSES}
    for s, n in (db.query(SafetyReport.status, func.count(SafetyReport.id))
                   .group_by(SafetyReport.status)):
        if s in counts:
            counts[s] = n
    return {"items": [_report_item(r) for r in rows], "total": total,
            "page": page, "page_size": page_size, "counts": counts}


@app.get("/api/admin/safety/reports/{report_id}")
def admin_safety_report(report_id: int, db: Session = Depends(get_db)):
    """One case: the allegation, evidence metadata (never its words -- those
    need a reason and an audit row, below) and the subject's history."""
    r = db.query(SafetyReport).get(report_id)
    if r is None:
        raise HTTPException(status_code=404, detail="Not found")
    evidence = (db.query(SafetyEvidence)
                  .filter(SafetyEvidence.report_id == r.id)
                  .order_by(SafetyEvidence.id).all())
    return {"report": dict(_report_item(r), note=r.note,
                           captured_at=r.captured_at, resolution=r.resolution,
                           resolved_at=r.resolved_at),
            "evidence": [{"id": e.id, "kind": e.kind, "sent_at": e.sent_at,
                          "sig_valid": bool(e.sig_valid),
                          "recipient_bound": bool(e.recipient_bound)}
                         for e in evidence],
            "subject": _subject_summary(db, r)}


def _schedule_evidence(db: Session, report: "SafetyReport") -> None:
    """Set when a closed case's evidence is deleted (retention sweeps it).

    Dismissed: 90 days after closing. Actioned: until the longest linked
    action has ended plus the 30-day appeal window, if that is later -- the
    evidence is what an appeal is judged on. Never more than a year, and a
    permanent action keeps it the full year. Reopening clears the schedule.
    """
    rows = db.query(SafetyEvidence).filter(SafetyEvidence.report_id == report.id)
    if report.resolved_at is None:
        rows.update({SafetyEvidence.purge_after: None},
                    synchronize_session=False)
        return
    resolved = datetime.fromisoformat(report.resolved_at)
    purge = resolved + EVIDENCE_KEEP_CLOSED
    cap = resolved + EVIDENCE_KEEP_MAX
    if report.status == "Actioned" and report.reported_email:
        for a in db.query(ModerationAction).filter(
                func.lower(ModerationAction.subject_email)
                == report.reported_email.lower()):
            if report.id not in pyjson.loads(a.report_ids or "[]"):
                continue
            if a.expires_at is None:
                purge = cap
                break
            purge = max(purge,
                        datetime.fromisoformat(a.expires_at) + APPEAL_WINDOW)
    rows.update({SafetyEvidence.purge_after: min(purge, cap).isoformat()},
                synchronize_session=False)


def _close_report(db: Session, report: "SafetyReport", status: str) -> None:
    report.status = status
    report.resolved_at = (_iso_now() if status in ("Actioned", "Dismissed")
                          else None)
    db.flush()
    _schedule_evidence(db, report)


class SafetyReportPatch(BaseModel):
    status: Optional[str] = None
    assigned_to: Optional[str] = None
    resolution: Optional[str] = None


@app.patch("/api/admin/safety/reports/{report_id}")
def admin_update_safety_report(report_id: int, data: SafetyReportPatch,
                               actor: str = Depends(require_perm("case.manage")),
                               db: Session = Depends(get_db)):
    r = db.query(SafetyReport).get(report_id)
    if r is None:
        raise HTTPException(status_code=404, detail="Not found")
    if data.status is not None and data.status not in REPORT_STATUSES:
        raise HTTPException(status_code=422, detail="Unknown status")
    changes = []
    if data.assigned_to is not None:
        asked = sanitize_text(data.assigned_to or "").strip()
        if asked:
            # Whitelisted against the Active Admins, exactly as the Feedback
            # board and the Support inbox already do. This queue was the one
            # that took any string (audit 2026-11-07, A5), and it is the most
            # sensitive of the three: a report handed to someone who cannot
            # sign in looks owned while nobody owns it.
            assignee = _active_admin_addresses(db).get(asked.lower())
            if assignee is None:
                raise HTTPException(status_code=400,
                                    detail="Assignee must be an active admin")
        else:
            assignee = None     # an explicit blank hands the report back
        r.assigned_to = assignee
        changes.append("assignee")
    if data.resolution is not None:
        r.resolution = sanitize_text(data.resolution).strip()[:1000] or None
        changes.append("resolution")
    if data.status is not None and data.status != r.status:
        changes.append(f"{r.status} -> {data.status}")
        _close_report(db, r, data.status)
    db.commit()
    if changes:
        _audit(actor, "safety_report_update", target=f"report:{r.id}",
               detail=", ".join(changes))
    return {"report": dict(_report_item(r), note=r.note,
                           captured_at=r.captured_at, resolution=r.resolution,
                           resolved_at=r.resolved_at)}


class EvidenceViewSchema(BaseModel):
    reason: str


@app.post("/api/admin/safety/evidence/{report_id}/view")
def admin_view_evidence(report_id: int, data: EvidenceViewSchema,
                        request: Request, actor: str = Depends(require_perm("evidence.view")),
                        db: Session = Depends(get_db)):
    """The words of a report's evidence -- the one place they are readable.

    A POST with a written reason, never a GET, so it cannot be prefetched,
    cached or opened by accident, and every view is an audit row naming the
    admin and the reason (never the text). Signatures are checked again here
    rather than trusting the stored flag: the flag is a column, the bytes are
    the evidence.
    """
    reason = sanitize_text(data.reason or "").strip()
    if len(reason) < 10:
        raise HTTPException(status_code=422,
                            detail="Say why you need to read this.")
    r = db.query(SafetyReport).get(report_id)
    if r is None:
        raise HTTPException(status_code=404, detail="Not found")
    items = []
    for e in (db.query(SafetyEvidence)
                .filter(SafetyEvidence.report_id == r.id)
                .order_by(SafetyEvidence.id)):
        raw = key_service.unwrap_evidence(r.id, e.wrapped)
        text, recheck = None, False
        if raw is not None and e.kind in ("message", "request", "accept"):
            try:
                env = safety_evidence.parse_envelope(raw)
                text = env.text
                recheck = (safety_evidence.verify_envelope(env)
                           and env.sender_pub.hex() == r.reported_key)
            except safety_evidence.EvidenceError:
                pass
        elif raw is not None:
            text = raw.decode("utf-8", errors="replace")
        items.append({"id": e.id, "kind": e.kind, "sent_at": e.sent_at,
                      "text": text, "readable": raw is not None,
                      "sig_valid": bool(e.sig_valid), "sig_recheck": recheck,
                      "recipient_bound": bool(e.recipient_bound)})
    _audit(actor, "evidence_view", target=f"report:{r.id}",
           detail=reason[:300],
           ip=request.client.host if request.client else None,
           severity="warning")
    return {"items": items}


# ── Admin: actions ──────────────────────────────────────────────────────────
WARNING_DAYS = 30


class ModerationActionSchema(BaseModel):
    subject_email: str
    kind: str
    category: str = "other"
    reason: str
    internal_note: str = ""
    duration_days: Optional[int] = None
    report_ids: List[int] = []


@app.get("/api/admin/safety/actions")
def admin_moderation_actions(subject: str = "", live: str = "",
                             page: int = 1, page_size: int = 25,
                             db: Session = Depends(get_db)):
    query = db.query(ModerationAction)
    if subject.strip():
        query = query.filter(func.lower(ModerationAction.subject_email)
                             == subject.strip().lower())
    now = _iso_now()
    in_force = and_(ModerationAction.revoked_at.is_(None),
                    or_(ModerationAction.expires_at.is_(None),
                        ModerationAction.expires_at > now))
    if live == "true":
        query = query.filter(in_force)
    elif live == "false":
        query = query.filter(~in_force)
    page_size = max(1, min(int(page_size), 100))
    page = max(1, int(page))
    total = query.count()
    rows = (query.order_by(ModerationAction.id.desc())
                 .offset((page - 1) * page_size).limit(page_size).all())
    return {"items": [_action_item(a) for a in rows], "total": total,
            "page": page, "page_size": page_size}


@app.post("/api/admin/safety/actions")
def admin_issue_action(data: ModerationActionSchema, request: Request,
                       actor: str = Depends(require_perm("account.restrict")),
                       db: Session = Depends(get_db)):
    """Record a decision and put it in force.

    The reason is shown to the person, so it is required and must say
    something. A warning lapses on its own after WARNING_DAYS; anything else
    lasts `duration_days`, or until revoked when none is given. Reports named
    here must be about this person, and are closed as Actioned.
    """
    if data.kind not in ACTION_KINDS:
        raise HTTPException(status_code=422, detail="Unknown action")
    if (data.kind == "suspended"
            and not admin_roles.has(admin_role_of(request), "account.suspend")):
        raise HTTPException(status_code=403, detail=ADMIN_ROLE_REFUSAL)
    reason = sanitize_text(data.reason or "").strip()
    if not 10 <= len(reason) <= 1000:
        raise HTTPException(status_code=422,
                            detail="Write a reason the person will understand.")
    if data.duration_days is not None and not 1 <= data.duration_days <= 3650:
        raise HTTPException(status_code=422, detail="Duration out of range")
    subject = data.subject_email.strip().lower()
    u = db.query(User).filter(func.lower(User.email) == subject).first()
    if u is None:
        raise HTTPException(status_code=404, detail="No such account")
    if data.kind == "suspended" and u.role == "Admin":
        raise HTTPException(status_code=400,
                            detail="Admin accounts cannot be suspended")
    reports = (db.query(SafetyReport)
                 .filter(SafetyReport.id.in_(data.report_ids or [0])).all())
    if (len(reports) != len(set(data.report_ids))
            or any((r.reported_email or "").lower() != subject
                   for r in reports)):
        raise HTTPException(status_code=422,
                            detail="Those reports aren't about this person.")
    days = data.duration_days or (WARNING_DAYS if data.kind == "warning"
                                  else None)
    now = datetime.now()
    action = ModerationAction(
        subject_email=subject, kind=data.kind,
        category=sanitize_text(data.category).strip()[:40] or "other",
        reason=reason,
        internal_note=sanitize_text(data.internal_note).strip()[:2000] or None,
        report_ids=pyjson.dumps(sorted(set(data.report_ids))), actor=actor,
        created_at=now.isoformat(),
        expires_at=(now + timedelta(days=days)).isoformat() if days else None)
    db.add(action)
    if data.kind == "suspended" and u.status == "Active":
        # This action now owns the status, so its end may restore it. Only
        # from Active: taking over a Deleted or Pending account would let the
        # suspension's end make it Active, undoing a deletion.
        _set_user_status(db, u, "Suspended")
        action.applied_status = True
    db.flush()
    for r in reports:
        _close_report(db, r, "Actioned")
    db.commit()
    db.refresh(action)
    _audit(actor, "moderation_action_issue", target=f"action:{action.id}",
           detail=f"{data.kind} on {subject}", severity="warning")
    return {"action": _action_item(action)}


def _revoke_action(db: Session, action: "ModerationAction", by: str,
                   why: str) -> None:
    action.revoked_at = _iso_now()
    action.revoked_by = by
    action.revoke_reason = why[:1000]
    db.flush()
    if action.kind == "suspended":
        # Active again only if no other suspension is in force and moderation,
        # not a hand-set status on the Users page, is what suspended them.
        _lift_suspension_if_due(db, db.query(User).filter(
            func.lower(User.email) == action.subject_email.lower()).first())


class RevokeSchema(BaseModel):
    reason: str


@app.post("/api/admin/safety/actions/{action_id}/revoke")
def admin_revoke_action(action_id: int, data: RevokeSchema,
                        actor: str = Depends(require_perm("account.restrict")),
                        db: Session = Depends(get_db)):
    """End an action early. A suspension it carried is lifted only when no
    other suspension is still in force on the account."""
    action = db.query(ModerationAction).get(action_id)
    if action is None:
        raise HTTPException(status_code=404, detail="Not found")
    why = sanitize_text(data.reason or "").strip()
    if not why:
        raise HTTPException(status_code=422, detail="Say why")
    if action.revoked_at is None:
        _revoke_action(db, action, actor, why)
        db.commit()
        _audit(actor, "moderation_action_revoke", target=f"action:{action.id}",
               detail=why[:300], severity="warning")
    return {"action": _action_item(action)}


# ── Admin: appeals ──────────────────────────────────────────────────────────
@app.get("/api/admin/safety/appeals")
def admin_appeals(status: str = "", page: int = 1, page_size: int = 25,
                  db: Session = Depends(get_db)):
    query = db.query(ModerationAppeal)
    if status:
        query = query.filter(ModerationAppeal.status == status)
    total = query.count()
    page_size = max(1, min(int(page_size), 100))
    page = max(1, int(page))
    rows = (query.order_by(ModerationAppeal.id.desc())
                 .offset((page - 1) * page_size).limit(page_size).all())
    actions = {a.id: a for a in db.query(ModerationAction).filter(
        ModerationAction.id.in_([r.action_id for r in rows] or [0]))}
    return {"items": [{"id": r.id, "user_email": r.user_email, "text": r.text,
                       "status": r.status, "created_at": r.created_at,
                       "decided_by": r.decided_by, "decided_at": r.decided_at,
                       "decision_note": r.decision_note,
                       "action": (_action_item(actions[r.action_id])
                                  if r.action_id in actions else None)}
                      for r in rows],
            "total": total, "page": page, "page_size": page_size}


class AppealDecisionSchema(BaseModel):
    status: str
    decision_note: str


@app.patch("/api/admin/safety/appeals/{appeal_id}")
def admin_decide_appeal(appeal_id: int, data: AppealDecisionSchema,
                        actor: str = Depends(require_perm("account.restrict")),
                        db: Session = Depends(get_db)):
    """Uphold or overturn, once. Overturning lifts the action.

    `same_admin` tells the moderator they are reviewing their own decision.
    GoYo has one admin today, so it is a prompt, not a block -- a fair second
    look is better asked for than pretended.
    """
    if data.status not in ("Upheld", "Overturned"):
        raise HTTPException(status_code=422, detail="Upheld or Overturned")
    note = sanitize_text(data.decision_note or "").strip()
    if not note:
        raise HTTPException(status_code=422,
                            detail="Write a note the person will read.")
    appeal = db.query(ModerationAppeal).get(appeal_id)
    if appeal is None:
        raise HTTPException(status_code=404, detail="Not found")
    if appeal.status != "Open":
        raise HTTPException(status_code=409, detail="Already decided")
    action = db.query(ModerationAction).get(appeal.action_id)
    appeal.status = data.status
    appeal.decided_by = actor
    appeal.decided_at = _iso_now()
    appeal.decision_note = note[:1000]
    if data.status == "Overturned" and action is not None \
            and action.revoked_at is None:
        _revoke_action(db, action, actor, f"appeal overturned: {note}")
    db.commit()
    _audit(actor, "moderation_appeal_decide", target=f"appeal:{appeal.id}",
           detail=data.status, severity="warning")
    return {"status": appeal.status,
            "same_admin": bool(action and action.actor == actor)}

# ── Notifications (offline inbox behind the live WS push) ────────────────────
@app.get("/api/connect/notifications/{email}")
def connect_notifications(email: str, request: Request, unseen_only: bool = True,
                          db: Session = Depends(get_db)):
    # In-app notifications honour the user's preference: if they turned them
    # off, the notification centre stays empty.
    user = _caller_account(request, db, email)
    if user.notif_in_app is False:
        return {"notifications": []}
    q = db.query(ConnectNotification).filter(ConnectNotification.user_email == email)
    if unseen_only:
        # "Unseen only" no longer means "never looked at". A notification stays
        # for NOTIFICATION_GRACE after being viewed, so opening the sheet to
        # check one does not destroy the other four. Pinned team notices ignore
        # the clock entirely and leave only when cleared by hand.
        cutoff = (datetime.now() - NOTIFICATION_GRACE).strftime("%Y-%m-%d %H:%M:%S")
        q = q.filter(or_(
            ConnectNotification.seen == False,
            ConnectNotification.pinned == True,
            ConnectNotification.seen_at >= cutoff,
        ))
    notifs = q.order_by(ConnectNotification.id.desc()).limit(50).all()
    return {
        "notifications": [
            {"id": n.id, "type": n.type, "payload": pyjson.loads(n.payload),
             "created_at": n.created_at, "seen": n.seen,
             "pinned": bool(n.pinned)}
            for n in notifs
        ]
    }

@app.post("/api/connect/notifications/{email}/seen")
def connect_notifications_seen(email: str, db: Session = Depends(get_db)):
    """Stamp everything as viewed, without deleting anything.

    This used to delete message/intro/place notices on sight, which meant a
    glance at the bell was indistinguishable from dealing with them. Now the
    stamp starts a one-hour clock (see connect_notifications) and the traveller
    can clear the list themselves whenever they like.
    """
    db.query(ConnectNotification).filter(
        ConnectNotification.user_email == email,
        ConnectNotification.seen == False,
    ).update({"seen": True, "seen_at": _now_str()}, synchronize_session=False)
    db.commit()
    return {"status": "ok"}

@app.delete("/api/connect/notifications/{email}/{notif_id}")
def connect_notification_dismiss(email: str, notif_id: int,
                                 db: Session = Depends(get_db)):
    """Remove one notification.

    Scoped by user_email as well as id, so an id alone cannot delete someone
    else's — the middleware proves who the caller is, and this makes sure the
    row they are deleting is actually theirs.

    Idempotent on purpose: a swipe that is retried after a dropped connection
    should not come back as an error the second time.
    """
    removed = (db.query(ConnectNotification)
               .filter(ConnectNotification.id == notif_id,
                       ConnectNotification.user_email == email)
               .delete(synchronize_session=False))
    db.commit()
    return {"status": "ok", "cleared": removed}

@app.delete("/api/connect/notifications/{email}")
def connect_notifications_clear(email: str, db: Session = Depends(get_db)):
    """Clear the list on purpose — the only thing that removes a pinned notice.

    Ownership is enforced by OwnershipGuardMiddleware, which treats the
    {email} in /api/connect/notifications/ as the caller and demands a token.
    """
    removed = db.query(ConnectNotification).filter(
        ConnectNotification.user_email == email,
    ).delete(synchronize_session=False)
    db.commit()
    return {"status": "ok", "cleared": removed}

# ── App update notices (config-driven, shown in the notification centre) ─────
@app.get("/api/app/app-updates")
def get_app_updates(db: Session = Depends(get_db)):
    """A single announced update, managed via app_config keys
    (app_update_id / _title / _body). Clients remember the id they've
    dismissed so the notice only shows once per device."""
    keys = {}
    for key in ("app_update_id", "app_update_title", "app_update_body"):
        row = db.query(AppConfig).filter(AppConfig.key == key).first()
        keys[key] = row.value if row else None
    if not keys["app_update_id"] or not keys["app_update_title"]:
        return {"updates": []}
    return {
        "updates": [
            {
                "id": keys["app_update_id"],
                "title": keys["app_update_title"],
                "body": keys["app_update_body"] or "",
            }
        ]
    }

# ── Live events: match & message alerts over WebSocket ───────────────────────
class _ConnectWSManager:
    def __init__(self):
        self._sockets: dict = {}

    async def register(self, email: str, ws: WebSocket, accept: bool = True):
        """Track a live socket. `accept=False` when the caller already
        accepted the handshake in order to authenticate it first."""
        if accept:
            await ws.accept()
        self._loop = asyncio.get_running_loop()
        self._sockets.setdefault(email, []).append(ws)

    def unregister(self, email: str, ws: WebSocket):
        conns = self._sockets.get(email, [])
        if ws in conns:
            conns.remove(ws)
        if not conns:
            self._sockets.pop(email, None)

    @property
    def online_emails(self) -> list:
        """Emails with at least one live socket — real-time presence.
        (Per-process: with multiple workers, sum across them for a global
        count, or move presence to Redis.)"""
        return [e for e, conns in self._sockets.items() if conns]

    async def send(self, email: str, payload: dict):
        for ws in list(self._sockets.get(email, [])):
            try:
                await ws.send_text(pyjson.dumps(payload))
            except Exception:
                self.unregister(email, ws)

    def push(self, email: str, payload: dict):
        """send() from a route's thread, without waiting for the phone."""
        if self._sockets.get(email):
            asyncio.run_coroutine_threadsafe(self.send(email, payload), self._loop)

_connect_ws = _ConnectWSManager()

WS_AUTH_TIMEOUT_S = 10
# How often a connected socket reads its token again (see the loop below).
WS_RECHECK_S = 60

def _socket_session_live(token: str, spelled: str) -> Optional[bool]:
    """True: `token` is the live session of the account `spelled` names, and
    the lower-cased channel key is that account's (_key_is_callers). False:
    it is not. None: it cannot be checked right now (SessionCheckUnavailable).
    The socket skips OwnershipGuardMiddleware, so this is its binding."""
    claimed = (spelled or "").strip().lower()
    try:
        found = decode_session_account(token)
        if not found or (found[0] or "").strip().lower() != claimed:
            return False
        return (_addresses_name_caller(found, [spelled])
                and _key_is_callers(found, claimed))
    except SessionCheckUnavailable:
        return None

@app.websocket("/ws/connect/{email}")
async def connect_websocket(websocket: WebSocket, email: str):
    """Live push channel: match alerts and incoming chat messages.

    Authenticated by a first frame, NOT a query parameter — a `?token=` would
    be written into uvicorn/Caddy access logs on every reconnect. WebSocket
    handshakes also skip BaseHTTPMiddleware entirely, so OwnershipGuard never
    sees this route: without the check below, anyone could subscribe to
    someone else's channel and read their messages as they arrive.

    The socket is accepted (the handshake must complete before frames can be
    exchanged) but is NOT registered for delivery until the token checks out.
    """
    await websocket.accept()
    claimed = (email or "").strip().lower()
    try:
        raw = await asyncio.wait_for(websocket.receive_text(),
                                     timeout=WS_AUTH_TIMEOUT_S)
        token = ""
        try:
            payload = pyjson.loads(raw)
            if isinstance(payload, dict):
                token = str(payload.get("token") or "")
        except ValueError:
            token = raw.strip()          # tolerate a bare token frame
        # Off the event loop: a cache miss reads the database, and a pooler
        # that is not answering would stall every socket and request here.
        live = await asyncio.to_thread(_socket_session_live, token, email)
        if live is False or not claimed:
            await websocket.close(code=1008)   # policy violation
            return
    except (asyncio.TimeoutError, WebSocketDisconnect, RuntimeError):
        try:
            await websocket.close(code=1008)
        except RuntimeError:
            pass
        return

    # Unknown (live is None) pauses delivery rather than closing: the app resets its
    # reconnect backoff once a socket opens, so a close here would bring every phone
    # back every 5 s for the whole outage, each with another read of the database.
    registered = bool(live)
    if registered:
        await _connect_ws.register(claimed, websocket, accept=False)
    try:
        while True:
            try:
                await asyncio.wait_for(websocket.receive_text(),   # pings; content ignored
                                       timeout=WS_RECHECK_S)
            except asyncio.TimeoutError:
                pass                      # a quiet minute still gets the check below
            # The first frame's token is read again on every wake with the decode an HTTP
            # request gets, so a token that has expired, been revoked (a sign-out, a
            # suspension) or outlived its session limit loses the channel that carries
            # every chat message as it arrives. It used to be checked once.
            # A token that cannot be checked is paused: nothing is delivered to it
            # until a later check vouches for it again.
            live = await asyncio.to_thread(_socket_session_live, token, email)
            if live is False:
                _connect_ws.unregister(claimed, websocket)
                try:
                    await websocket.close(code=1008)    # policy violation
                except RuntimeError:
                    pass                  # the phone had already gone
                return
            if live is None and registered:
                _connect_ws.unregister(claimed, websocket)
                registered = False
            elif live and not registered:
                await _connect_ws.register(claimed, websocket, accept=False)
                registered = True
    except WebSocketDisconnect:
        _connect_ws.unregister(claimed, websocket)

def backfill_coin_economy():
    """Startup reconciliation for the vault+wallet economy:
    - one-time migration from the old per-user-grant model: every `granted`
      allotment (and the old admin reserve) moves into the GLOBAL VAULT;
      wallets keep only their level earnings, with paid_levels derived;
    - as part of that same migration, every pre-existing Active user mints
      their one-time 100 coins into the vault. Accounts created since mint
      at signup, so this never runs again once the flag is set.

    Deletion erasure and diagnostics expiry are NOT here — they run on a
    24-hour clock in start_maintenance_scheduler().
    """
    db = SessionLocal()
    try:
        # Deletion erasure and diagnostics expiry used to run here, once per
        # startup and once per worker. They now belong to the scheduler
        # (start_maintenance_scheduler), which claims the slot in the database
        # so exactly one worker does the work, on a real 24-hour clock rather
        # than whenever the container happened to restart.

        # One-time migration off the old model (flag in AppConfig).
        migrated = db.query(AppConfig).filter(AppConfig.key == "coin_model").first()
        if not migrated or migrated.value != "vault":
            vault_total = 0
            # `granted` is a legacy (v1) column that only ever existed on
            # SQLite deployments (added via ALTER). Fresh Postgres DBs never
            # had the old per-user-grant model, so skip the read entirely —
            # there is nothing to migrate — and just set the flag below.
            from sqlalchemy import inspect as _sa_inspect
            _has_granted = any(
                c["name"] == "granted"
                for c in _sa_inspect(engine).get_columns("user_coins")
            )
            # Old per-user grants (and the old admin reserve) → the vault.
            legacy = db.execute(text(
                "SELECT user_email, coins, granted FROM user_coins")).fetchall() \
                if _has_granted else []
            for lr in legacy:
                lr_email, lr_coins, lr_granted = lr[0], lr[1] or 0, lr[2] or 0
                row = db.query(UserCoin).filter(
                    UserCoin.user_email == lr_email).first()  # legacy-address-read: pre-owner rows
                if lr_email == ADMIN_EMAIL:
                    vault_total += lr_coins        # whole reserve → vault
                    if row:
                        db.delete(row)
                    continue
                vault_total += min(lr_granted, lr_coins)
                if row:
                    level_part = max(0, lr_coins - lr_granted)
                    row.coins = level_part
                    row.paid_levels = level_part // COINS_PER_LEVEL
                    row.awaiting_coins = False
                    _seal_coin_row(row)
            db.commit()
            v = _get_vault(db)
            v.coins = (v.coins or 0) + vault_total
            v.total_minted = (v.total_minted or 0) + vault_total
            _seal_vault(v)
            db.add(AppConfig(key="coin_model", value="vault"))
            db.commit()

            # Mint the one-time 100 coins per pre-existing user into the vault.
            # Part of the migration, and only of it: this used to run on every
            # boot, reading "no wallet row" as "never minted" -- but signup
            # mints without creating one, so anyone who had not yet opened
            # Explore was minted a second time by the next deploy (the
            # 2026-09-25 audit: 15 mints for 14 accounts).
            for u in db.query(User).filter(User.status == "Active").all():
                if u.role == "Admin" or u.email == ADMIN_EMAIL:
                    continue
                row = db.query(UserCoin).filter(UserCoin.user_id == u.id).first()
                if row is None:
                    _get_coin_row(db, u.email)   # create the wallet (marker)
                    if _deletion_record(db, u.email) is None:
                        _mint_signup_coins(db)
    finally:
        db.close()

# Under the schema lock too: both check-then-insert in every worker. Unlocked,
# a fresh Postgres lost workers to UniqueViolations on user_coins, and the
# vault's total_minted came out 100-200 coins off -- two workers minting for
# one user, or two mints reading the vault before either wrote.
def _owned_specs():
    """The OWNED tables for the ownership backfill: the column that dates a
    row (None: no creation stamp -- updated_at moves on every write, so wallets
    and profiles count as undated), and what makes an owner's row unique."""
    S = account_ownership.OwnedSpec
    return [S(SavedItinerary, "created_at", None),
            S(SavedPlace, None, ("place_id",)),
            S(PlaceVisit, "visited_at", ("place_id",)),
            S(VisitPhoto, "created_at", None),
            S(PlaceRating, None, ("place_id",)),
            S(UserCoin, None, ()),
            S(GeneratedItinerary, "created_at", None),
            S(BehaviourEvent, "created_at", None),
            S(UserPreferenceProfile, None, ()),
            S(LoginEvent, "created_at", None),
            S(AppFeedback, "created_at", None)]

def backfill_account_ownership(db: Optional[Session] = None) -> dict:
    """Settle every OWNED row written before account-ID ownership, and bind
    legacy deletion records to their account. Idempotent and evidence-only
    (account_ownership.backfill): what it cannot prove it quarantines, and
    never looks at again. Runs at startup under the schema lock and daily, so
    a row the previous container wrote during a deploy is settled too. Logs
    counts only, never an address."""
    own = db is None
    db = db or SessionLocal()
    try:
        users = db.query(User).all()
        renames = (db.query(AuditLog.actor, AuditLog.target, AuditLog.detail,
                            AuditLog.created_at)
                   .filter(AuditLog.action == account_ownership.RENAME_ACTION)
                   .all())
        deletions = db.query(DeletedAccount.email, DeletedAccount.restored,
                             DeletedAccount.purged_at).all()
        tables = account_ownership.backfill(
            db, specs=_owned_specs(), users=users, rename_rows=renames,
            deletion_rows=deletions, review_model=OwnershipReview,
            now=lambda: datetime.now().isoformat())
        # When each account took each address, to the second (since #99).
        acquisitions = {}
        for addr, uid, at in (db.query(AddressEvent.address,
                                       AddressEvent.user_id, AddressEvent.at)
                              .filter(AddressEvent.kind == "acquired")):
            key = (account_ownership.norm(addr), uid)
            if at is not None and at > acquisitions.get(key, 0):
                acquisitions[key] = at
        bound = account_ownership.bind_deletions(
            db.query(DeletedAccount).all(), users,
            history=account_ownership.read_rename_history(renames),
            acquisitions=acquisitions)
        db.commit()
        if any(c[account_ownership.OWNED] or c[account_ownership.UNOWNED]
               or c[account_ownership.QUARANTINED] for c in tables.values()):
            log.warning(account_ownership.summarise(tables))
        for rec_id, reason in bound.pop("newly_held"):
            _audit("system", "deletion_record_held", target=f"record {rec_id}",
                   detail=reason, severity="warning")
        if bound["held"] or bound["bound"]:
            log.warning("[ownership] deletion records: %d bound, held: %s",
                        bound["bound"], ", ".join(
                            f"{r} {n}" for r, n in sorted(bound["held"].items()))
                        or "none")
        return {"tables": tables, "deletions": bound}
    except Exception as exc:  # noqa: BLE001 -- retried at the next run
        db.rollback()
        log.error("[ownership] backfill failed: %s", type(exc).__name__)
        return {}
    finally:
        if own:
            db.close()

def _reseal_wallets_at_startup():
    db = SessionLocal()
    try:
        reseal_wallets(db)
    except Exception as exc:  # noqa: BLE001 -- retried at the next start
        db.rollback()
        log.error("[ownership] wallet reseal failed: %s", type(exc).__name__)
    finally:
        db.close()

_schema_lock = _begin_schema_lock(engine)
seed_data()
backfill_coin_economy()
# Here, not beside the column migration: it needs RESTORE_WINDOW_DAYS, which
# is defined far below that block. Before the sweep's scheduler starts. A
# failure must not keep the API down: a NULL deadline reads as "past", which
# closes windows early (loud, recoverable) rather than reopening any.
try:
    backfill_deletion_deadlines()
except Exception as _exc:  # noqa: BLE001
    print(f"[schema] could not backfill deleted_accounts deadlines: {_exc}")
# Before the constraint can go on, the NaN and out-of-range ratings the old
# route let in must go (repair_place_ratings). A failure leaves the API up
# without the constraint, and the next start tries again.
try:
    repair_place_ratings(engine)
except Exception as _exc:  # noqa: BLE001
    print(f"[schema] could not repair place ratings or add "
          f"{PLACE_RATING_CHECK}: {_exc}")
backfill_account_ownership()
_reseal_wallets_at_startup()      # only with GOYO_WALLET_SEAL=v2
_seed_case_defaults_at_startup()  # report reasons + support sender names
_end_schema_lock(_schema_lock)
# Daily housekeeping from here on: deletion erasure + diagnostics expiry.
start_maintenance_scheduler()

if __name__ == "__main__":
    import uvicorn
    # Scale-out: WEB_CONCURRENCY=N runs N workers over the WAL-mode SQLite
    # file (reads in parallel, writes serialised) — put nginx or any HTTP
    # load balancer in front for real traffic distribution across hosts.
    workers = int(os.getenv("WEB_CONCURRENCY", "1"))
    if workers > 1:
        uvicorn.run("main:app", host="0.0.0.0", port=8000, workers=workers)
    else:
        uvicorn.run("main:app", host="0.0.0.0", port=8000, reload=True)

