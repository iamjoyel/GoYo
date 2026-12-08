"""The wide check-in ring belongs to the category ROW, not to its name.

Spots in sprawling categories get a 200 m completion ring instead of 150 m.
That used to be decided by a set of category names in the code -- and names
are editable from the admin panel, so the rule came apart silently. It had:
the set said "Mountain" while the category in production is called
"Mountain peak", so not one of those spots ever got the wider ring, and
"Campsite" matched nothing at all either.

So the flag now lives on `categories.large_area` and a rename cannot touch
it. `test_renaming_a_category_keeps_its_ring` is the whole point of the
change; the rest pins the parts that make the flag usable -- the one-time
seed for rows that predate the column, the admin routes that set it, and the
payload the app reads it from.

Same database hazard as the other API test modules: a full-suite run must set
GOYO_DATABASE_URL in the shell before pytest starts.
"""
import os
import sys

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_large_area_ring.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
# main.py calls load_dotenv() and backend/.env holds production R2 keys.
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
import pytest  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from sqlalchemy import text  # noqa: E402

client = TestClient(main.app)

_ADMIN_EMAIL = "ring_admin@test.com"
_USER_EMAIL = "ring_walker@test.com"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


# ── helpers ─────────────────────────────────────────────────────────────────

def _account(email, role="User", name=None):
    """The account row, created once; returns its id."""
    db = main.SessionLocal()
    try:
        row = db.query(main.User).filter(main.User.email == email).first()
        if not row:
            row = main.User(user_name=name or email.split("@")[0], email=email,
                            role=role, status="Active")
            db.add(row)
            db.commit()
            db.refresh(row)
        return row.id
    finally:
        db.close()


def _headers(email, role="User"):
    uid = _account(email, role=role)
    return {"Authorization": "Bearer " + main.create_session_token(
        email, amr="otp", uid=uid)}


def _admin_headers():
    return _headers(_ADMIN_EMAIL, role="Admin")


_seq = iter(range(1, 10_000))


def _category(name, large_area=None):
    """A category row with that exact name and flag (None = never decided).

    The name has to be the real one -- "Beach", "Mountain peak" -- because
    that is what the seed matches on, and `categories.name` is unique, so
    any row the boot seed already made under that name is dropped first.
    Safe here and nowhere else: this module owns a throwaway database."""
    db = main.SessionLocal()
    try:
        old = db.query(main.Category).filter(main.Category.name == name).all()
        for row in old:
            row.places.clear()
            db.delete(row)
        if old:
            db.commit()
        cat = main.Category(name=name, icon_name="pin", large_area=large_area)
        db.add(cat)
        db.commit()
        db.refresh(cat)
        return cat.id
    finally:
        db.close()


def _place(*category_ids, lat=None, lon=None):
    """An approved place in those categories. Latitudes are spaced out so
    the 100 m spacing rule and the duplicate guard never collide."""
    n = next(_seq)
    db = main.SessionLocal()
    try:
        p = main.Place(place_name=f"Ring spot {n}",
                       latitude=lat if lat is not None else 10.0 + n * 0.01,
                       longitude=lon if lon is not None else 20.0,
                       status="approved")
        for cid in category_ids:
            p.categories.append(db.query(main.Category).get(cid))
        db.add(p)
        db.commit()
        db.refresh(p)
        return p.id
    finally:
        db.close()


def _ring(place_id):
    db = main.SessionLocal()
    try:
        return main.completion_radius_m(
            db.query(main.Place).filter(main.Place.id == place_id).first())
    finally:
        db.close()


def _flag(cat_id):
    db = main.SessionLocal()
    try:
        return db.query(main.Category).get(cat_id).large_area
    finally:
        db.close()


# ── the rule ────────────────────────────────────────────────────────────────

def test_the_flag_decides_the_ring_not_the_name():
    wide = _category("Sprawling nowhere", large_area=True)
    narrow = _category("Beach but narrow", large_area=False)
    assert _ring(_place(wide)) == main.LARGE_COMPLETION_RADIUS_M == 200.0
    # The name is on nobody's list and the flag is all that is read.
    assert _ring(_place(narrow)) == main.BASE_COMPLETION_RADIUS_M == 150.0
    # Widest wins when a place is in several.
    assert _ring(_place(narrow, wide)) == 200.0
    # No categories at all, and a category nobody ever decided about.
    assert _ring(_place()) == 150.0
    assert _ring(_place(_category("Undecided", large_area=None))) == 150.0


def test_a_category_nobody_decided_about_falls_back_to_the_seed_names():
    """NULL is "never decided", not "no".

    The boot seed swallows its own failures (it must not block a boot), so
    if it ever fails the rows stay NULL -- and reading that as narrow would
    quietly drop every beach from 200 m to 150 m with only a log line. The
    app does the same thing with a place list it cached before the field
    existed, so this also keeps the two sides from disagreeing."""
    assert _ring(_place(_category("Beach", large_area=None))) == 200.0
    assert _ring(_place(_category("Cafe", large_area=None))) == 150.0
    # An admin who says narrow outranks the names; that is a decision.
    assert _ring(_place(_category("Beach", large_area=False))) == 150.0


def test_renaming_a_category_keeps_its_ring():
    """The bug this change exists for.

    Under the old rule the ring was `place.categories & {"Mountain", ...}`,
    so renaming the category in the admin panel moved its spots back to the
    150 m ring without a word. Here the rename goes through the real admin
    route, the same way it did in production."""
    cat = _category("Mountain", large_area=True)
    place = _place(cat)
    assert _ring(place) == 200.0

    res = client.put(f"/api/admin/categories/{cat}",
                     json={"name": "Mountain peak"}, headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert res.json()["name"] == "Mountain peak"

    assert _ring(place) == 200.0, "a rename must not narrow the ring"
    assert _flag(cat) is True


# ── admin control ───────────────────────────────────────────────────────────

def test_admin_creates_a_wide_area_category():
    res = client.post("/api/admin/categories",
                      json={"name": "Salt flat", "large_area": True},
                      headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert res.json()["large_area"] is True
    assert _ring(_place(res.json()["id"])) == 200.0


def test_a_new_category_is_narrow_unless_asked_otherwise():
    res = client.post("/api/admin/categories", json={"name": "Kiosk"},
                      headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert res.json()["large_area"] is False
    assert _ring(_place(res.json()["id"])) == 150.0


def test_admin_toggles_the_flag_both_ways():
    cat = _category("Dune field", large_area=False)
    place = _place(cat)

    res = client.put(f"/api/admin/categories/{cat}", json={"large_area": True},
                     headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert res.json()["large_area"] is True
    assert _ring(place) == 200.0

    res = client.put(f"/api/admin/categories/{cat}", json={"large_area": False},
                     headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert _ring(place) == 150.0


def test_an_edit_that_says_nothing_about_the_flag_leaves_it_alone():
    """The panel sends whole-row updates, but the app and any other caller
    may send one field; `large_area: None` must not read as False."""
    cat = _category("Estuary", large_area=True)
    res = client.put(f"/api/admin/categories/{cat}",
                     json={"default_spending_minutes": 90},
                     headers=_admin_headers())
    assert res.status_code == 200, res.text
    assert _flag(cat) is True
    assert res.json()["large_area"] is True


def test_the_categories_payload_carries_the_flag():
    cat = _category("Reef", large_area=True)
    res = client.get("/api/admin/categories", headers=_admin_headers())
    assert res.status_code == 200, res.text
    row = next(c for c in res.json() if c["id"] == cat)
    assert row["large_area"] is True, "the app sizes its offline ring from this"


def test_the_app_place_payload_carries_the_flag():
    """The app mirrors the ring offline (OfflineVisitQueue.completionRadiusM),
    so the flag has to ride along with the place list it caches."""
    cat = _category("Moor", large_area=True)
    place = _place(cat)
    main._invalidate_places_cache()
    res = client.get("/api/app/places")
    assert res.status_code == 200, res.text
    row = next(p for p in res.json() if p["id"] == place)
    assert row["categories"][0]["large_area"] is True


# ── the one-time seed for rows that predate the column ──────────────────────

def _run_seed():
    with main.engine.connect() as conn:
        main._seed_large_area_flags(conn)
        conn.commit()


_WIDE_SEED = ("Mountain peak", "Lake", "Beach", "Waterfall", "Cave",
              "Mountain", "Campsite")


def test_the_seed_marks_the_sprawling_categories_and_only_those():
    """"Mountain peak" and "Lake" are in that list because the owner asked
    for them on 2026-12-08; the rest were what the old name set covered, so
    nothing that was already wide narrows."""
    narrow = ("Seed cafe", "Seed museum")
    ids = {n: _category(n, large_area=None) for n in _WIDE_SEED + narrow}
    _run_seed()
    for n in _WIDE_SEED:
        assert _flag(ids[n]) is True, f"{n} should seed wide"
    for n in narrow:
        assert _flag(ids[n]) is False, f"{n} should seed narrow"
    assert set(_WIDE_SEED) == set(main._LARGE_AREA_SEED_NAMES)


def test_the_seed_matches_a_whole_name_and_does_not_guess():
    """It decides a row once and an admin may never look at it again, so a
    near-miss has to come out narrow rather than nearly-right."""
    for name in ("Mountain peak trail", "Lakeside", "Nude beach"):
        assert _flag(_category(name, large_area=None)) is None
    _run_seed()
    for name in ("Mountain peak trail", "Lakeside", "Nude beach"):
        db = main.SessionLocal()
        try:
            row = db.query(main.Category).filter(
                main.Category.name == name).first()
            assert row.large_area is False, name
        finally:
            db.close()


def test_the_seed_is_case_insensitive():
    """Admins type what they like; the seed lower-cases both sides."""
    cid = _category("mountain PEAK", large_area=None)
    _run_seed()
    assert _flag(cid) is True


def test_the_seed_never_overrules_a_decision_already_made():
    """It runs on every boot, so it has to be idempotent AND it has to keep
    its hands off anything an admin has set -- including an admin who
    deliberately made a beach narrow."""
    narrowed = _category("Beach", large_area=False)
    widened = _category("Seed bistro", large_area=True)
    _run_seed()
    _run_seed()
    assert _flag(narrowed) is False
    assert _flag(widened) is True


def test_the_column_exists_after_the_additive_migration():
    """There is no Alembic here: a column arrives only by being listed in
    _ADDITIVE_COLUMNS, and a column that is not there is read as NULL
    forever on an existing database."""
    assert ("categories", "large_area", "BOOLEAN", "BOOLEAN") \
        in main._ADDITIVE_COLUMNS
    with main.engine.connect() as conn:
        conn.execute(text("SELECT large_area FROM categories LIMIT 1"))


# ── end to end: the check-in a traveller actually makes ─────────────────────

@pytest.mark.parametrize("wide,expect", [(True, 200), (False, 422)])
def test_a_check_in_180_m_out_lands_on_the_right_side_of_the_ring(wide, expect):
    cat = _category(f"E2E {wide}", large_area=wide)
    place = _place(cat)
    db = main.SessionLocal()
    try:
        row = db.query(main.Place).filter(main.Place.id == place).first()
        lat, lon = row.latitude, row.longitude
    finally:
        db.close()
    # ~180 m north: between the two rings, so the flag is the whole verdict.
    res = client.post(f"/api/app/places/{place}/visit",
                      json={"user_email": _USER_EMAIL,
                            "lat": lat + 180 / 111_320.0, "lon": lon,
                            "accuracy_m": 10},
                      headers=_headers(_USER_EMAIL))
    assert res.status_code == expect, res.text
    if expect == 422:
        assert "get within 150 m" in res.json()["detail"]
