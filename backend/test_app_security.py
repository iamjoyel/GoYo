"""Authorization and input-hardening on the /api/app surface.

These tests exist because a QA pass (2026-09-09) found two write endpoints
that took the actor in a Form field and so slipped past both the ownership
middleware (which never parses bodies) and require_self -- anyone could
overwrite any user's avatar or post photos in another user's name. They also
cover the contributor-email redaction on the public photos listing, the
verify_password crash guard, and the JSON body-size cap.

Same DB hazard as test_itinerary_plan_api.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file, or a bare import elsewhere in the
suite could aim it at the real database.
"""
import io
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_app_security.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

# Force LOCAL disk storage. These tests upload images, and main.py calls
# load_dotenv() — on a developer machine backend/.env holds real R2 keys, so
# without this every local run wrote its test PNGs into the PRODUCTION bucket
# (it did: 12 had to be deleted by hand). CI has no .env, so it was only ever
# visible locally. load_dotenv() never overrides an already-set variable.
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from PIL import Image  # noqa: E402

client = TestClient(main.app)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


# ── helpers ──────────────────────────────────────────────────────────────────

def _png_bytes(color=(180, 40, 40)):
    buf = io.BytesIO()
    Image.new("RGB", (8, 8), color).save(buf, "PNG")
    return buf.getvalue()


def _auth(email):
    return {"Authorization": f"Bearer {main.create_session_token(email)}"}


@pytest.fixture(autouse=True)
def _clean_db():
    db = main.SessionLocal()
    # Wallets too: they belong to the accounts deleted here, and an orphan
    # would hold its address against the next account at that address.
    for model in (main.VisitPhoto, main.PlaceVisit, main.UserCoin, main.Place,
                  main.User):
        db.query(model).delete()
    db.commit()
    db.close()
    # The accounts are re-created with fresh ids, so a cached session check
    # from the previous test would name an account that is gone.
    main._TOKEN_VERSIONS.clear()
    yield


def _user(email, name, password="x"):
    db = main.SessionLocal()
    db.add(main.User(user_name=name, email=email, password=password, role="User",
                     status="Active", joined="2026-01-01"))
    db.commit()
    db.close()


def _place(name="Tower Bridge"):
    db = main.SessionLocal()
    p = main.Place(place_name=name, latitude=51.5, longitude=-0.07,
                   description="x", rating=0, num_ratings=0, status="approved",
                   created_at="2026-01-01", created_by="admin@goyo.com")
    db.add(p)
    db.commit()
    pid = p.id
    db.close()
    return pid


def _visit(email, place_id):
    db = main.SessionLocal()
    # Owned by the account, as the visit route writes it.
    db.add(main.PlaceVisit(user_email=email, place_id=place_id,
                           visited_at="2026-01-02",
                           user_id=main._account_id(db, email),
                           owner_state="owned"))
    db.commit()
    db.close()


# ── profile-image: must prove ownership ──────────────────────────────────────

def test_profile_image_rejects_no_token():
    _user("ann@x.com", "Ann")
    r = client.post("/api/app/user/profile-image",
                    data={"email": "ann@x.com"},
                    files={"file": ("a.png", _png_bytes(), "image/png")})
    assert r.status_code == 401, "avatar upload with no token must be refused"


def test_profile_image_rejects_another_users_token():
    _user("ann@x.com", "Ann")
    _user("mal@x.com", "Mal")
    r = client.post("/api/app/user/profile-image",
                    data={"email": "ann@x.com"},
                    files={"file": ("a.png", _png_bytes(), "image/png")},
                    headers=_auth("mal@x.com"))
    assert r.status_code == 401, "one user must not overwrite another's avatar"


def test_profile_image_accepts_the_owner():
    _user("ann@x.com", "Ann")
    r = client.post("/api/app/user/profile-image",
                    data={"email": "ann@x.com"},
                    files={"file": ("a.png", _png_bytes(), "image/png")},
                    headers=_auth("ann@x.com"))
    assert r.status_code == 200
    assert r.json()["url"], "the owner's own upload still works"


# ── place photos: must prove the claimed identity ────────────────────────────

def test_place_photo_rejects_no_token():
    _user("ann@x.com", "Ann")
    pid = _place()
    _visit("ann@x.com", pid)
    r = client.post(f"/api/app/places/{pid}/photos",
                    data={"user_email": "ann@x.com"},
                    files={"file": ("a.png", _png_bytes(), "image/png")})
    assert r.status_code == 401


def test_place_photo_rejects_another_users_token():
    _user("ann@x.com", "Ann")
    _user("mal@x.com", "Mal")
    pid = _place()
    _visit("ann@x.com", pid)
    r = client.post(f"/api/app/places/{pid}/photos",
                    data={"user_email": "ann@x.com"},
                    files={"file": ("a.png", _png_bytes(), "image/png")},
                    headers=_auth("mal@x.com"))
    assert r.status_code == 401, "cannot post a photo in another traveller's name"


def test_place_photo_accepts_the_owner():
    _user("ann@x.com", "Ann")
    pid = _place()
    _visit("ann@x.com", pid)
    r = client.post(f"/api/app/places/{pid}/photos",
                    data={"user_email": "ann@x.com"},
                    files={"file": ("a.png", _png_bytes(), "image/png")},
                    headers=_auth("ann@x.com"))
    assert r.status_code == 200
    assert r.json()["status"] == "added"


# ── public photos listing: no email harvesting ───────────────────────────────

def _seed_two_photos():
    _user("ann@x.com", "Ann")
    _user("ben@x.com", "Ben")
    pid = _place()
    _visit("ann@x.com", pid)
    _visit("ben@x.com", pid)
    for who in ("ann@x.com", "ben@x.com"):
        client.post(f"/api/app/places/{pid}/photos",
                    data={"user_email": who},
                    files={"file": ("a.png", _png_bytes(), "image/png")},
                    headers=_auth(who))
    return pid


def test_photos_listing_shows_only_the_callers_own_email():
    pid = _seed_two_photos()
    r = client.get(f"/api/app/places/{pid}/photos", headers=_auth("ann@x.com"))
    assert r.status_code == 200
    by_owner = {row["user_email"] for row in r.json()}
    assert "ann@x.com" in by_owner, "the caller still sees their own photo tagged"
    assert "ben@x.com" not in by_owner, "another contributor's email must be redacted"
    assert None in by_owner, "the other photo is present but its email is null"


def test_photos_listing_redacts_all_emails_for_a_guest():
    pid = _seed_two_photos()
    r = client.get(f"/api/app/places/{pid}/photos")   # no token
    assert r.status_code == 200
    assert all(row["user_email"] is None for row in r.json()), \
        "a signed-out viewer must not learn any contributor's email"


# ── login robustness: a bad stored hash is 401, never 500 ─────────────────────

def test_login_with_malformed_hash_is_401_not_500():
    # An account whose stored password is not valid bcrypt (empty here) must
    # not crash verify_password; it should just fail the check.
    _user("empty@x.com", "Empty", password="")
    r = client.post("/api/auth/login",
                    json={"email": "empty@x.com", "password": "guess"})
    assert r.status_code == 401
    # and a non-existent account returns the same 401 -- no existence oracle.
    r2 = client.post("/api/auth/login",
                     json={"email": "nobody@x.com", "password": "guess"})
    assert r2.status_code == 401


# ── request-body size cap ─────────────────────────────────────────────────────

def test_oversized_json_body_is_rejected():
    big = {"email": "x@x.com", "password": "p", "junk": "A" * (main.MAX_JSON_BODY_BYTES + 1000)}
    r = client.post("/api/auth/login", json=big)
    assert r.status_code == 413, "a body over the cap must be refused before the handler"


def test_normal_json_body_still_passes_the_cap():
    r = client.post("/api/auth/login",
                    json={"email": "nobody@x.com", "password": "p"})
    assert r.status_code == 401, "a normal small body reaches the handler as before"


# ── per-account sign-in lockout ──────────────────────────────────────────────

def test_login_locks_an_account_after_repeated_failures():
    main._LOGIN_FAILURES.clear()
    main.AccessGuardMiddleware._auth_hits.clear()   # don't let the per-IP cap interfere
    _user("lock@x.com", "Lock", password=main.get_password_hash("correct-horse"))
    for _ in range(main._LOGIN_MAX_FAILURES):
        r = client.post("/api/auth/login",
                        json={"email": "lock@x.com", "password": "wrong"})
        assert r.status_code == 401
    # budget spent: even the RIGHT password is now refused with 429, not 200.
    r = client.post("/api/auth/login",
                    json={"email": "lock@x.com", "password": "correct-horse"})
    assert r.status_code == 429, "the account must be locked after too many failures"
    main._LOGIN_FAILURES.clear()


def test_a_successful_login_clears_the_failure_counter():
    main._LOGIN_FAILURES.clear()
    main.AccessGuardMiddleware._auth_hits.clear()
    _user("ok@x.com", "Ok", password=main.get_password_hash("right"))
    for _ in range(main._LOGIN_MAX_FAILURES - 1):    # one short of the lock
        client.post("/api/auth/login", json={"email": "ok@x.com", "password": "no"})
    good = client.post("/api/auth/login", json={"email": "ok@x.com", "password": "right"})
    assert good.status_code == 200
    # the counter reset, so a fresh wrong attempt is a plain 401, not a 429.
    again = client.post("/api/auth/login", json={"email": "ok@x.com", "password": "no"})
    assert again.status_code == 401
    main._LOGIN_FAILURES.clear()


# ── telemetry rate limit ─────────────────────────────────────────────────────

def test_telemetry_is_rate_limited_per_ip():
    main._TELEMETRY_HITS.clear()
    ev = {"install_id": "qa", "events": [{"kind": "metric", "name": "m"}]}
    for _ in range(main._TELEMETRY_LIMIT):
        assert client.post("/api/app/telemetry", json=ev).status_code == 200
    assert client.post("/api/app/telemetry", json=ev).status_code == 429, \
        "telemetry past the per-IP budget must be throttled"
    main._TELEMETRY_HITS.clear()
