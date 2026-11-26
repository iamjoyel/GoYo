"""A saved spot is a spot that exists and the saver can see.

save_user_place used to insert and commit the SavedPlace before looking the
place up, so any integer could be saved -- a spot that never existed, a
rejected one, someone else's pending submission -- and the save then wrote
place_saved behaviour for it. Deleting a spot also left its saved rows behind.

What these tests pin:
  * the save asks _place_visible first: a missing, rejected or someone else's
    pending spot is a 404 that writes nothing (no SavedPlace, no behaviour
    event, no preference profile); the submitter may save their pending spot;
  * a duplicate save stays {"status": "already_saved"}: one row, one event;
  * saved_places.place_id references places.id ON DELETE CASCADE, and the
    admin delete removes the spot's saved rows on SQLite too;
  * on Postgres, startup removes the orphaned rows, logs how many, and adds
    the key -- idempotently, through _run_additive_migrations (needs
    GOYO_TEST_POSTGRES_URL, as in CI).

The R2/CDN/Resend variables are blanked before `main` is imported
(backend/.env holds live ones). The maintenance thread is idled.
"""
import os
import sys
import uuid

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_saved_place_check.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
for _var in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
             "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
             "GOYO_R2_PUBLIC_BASE", "GOYO_CF_ZONE_ID", "GOYO_CF_PURGE_TOKEN",
             "GOYO_RESEND_API_KEY"):
    os.environ[_var] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from sqlalchemy import create_engine, text  # noqa: E402
from sqlalchemy.exc import IntegrityError  # noqa: E402

client = TestClient(main.app)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _quiet(monkeypatch):
    monkeypatch.setattr(main, "run_scheduled_maintenance", lambda *a, **k: {})
    monkeypatch.setattr(main, "run_media_deletion_sweep", lambda: {})
    main._TOKEN_VERSIONS.clear()
    main.AccessGuardMiddleware._auth_hits.clear()


# ── fixtures ─────────────────────────────────────────────────────────────────

LAT, LON = -33.8568, 151.2153


def _addr(tag):
    return f"{tag}-{uuid.uuid4().hex[:8]}@saved.test"


def _account(email, role="User"):
    db = main.SessionLocal()
    try:
        u = main.User(user_name="u" + uuid.uuid4().hex[:12], email=email,
                      password="x", role=role, status="Active",
                      joined="2026-01-01")
        db.add(u)
        db.commit()
        token = main.create_session_token(
            email, 0, uid=u.id, es=u.email_since,
            **({"amr": "otp"} if role == "Admin" else {}))
        return {"email": email, "id": u.id,
                "headers": {"Authorization": f"Bearer {token}"}}
    finally:
        db.close()


def _spot(status, created_by=None, category=True):
    db = main.SessionLocal()
    try:
        p = main.Place(place_name="Spot " + uuid.uuid4().hex[:6],
                       latitude=LAT + uuid.uuid4().int % 10**6 / 10**9,
                       longitude=LON, description="x", rating=0,
                       num_ratings=0, status=status, created_by=created_by,
                       created_at="2026-01-01")
        if category:
            c = main.Category(name="Cat " + uuid.uuid4().hex[:6],
                              icon_name="leaf")
            db.add(c)
            p.categories = [c]
        db.add(p)
        db.commit()
        return p.id
    finally:
        db.close()


def _missing_id():
    db = main.SessionLocal()
    try:
        top = db.query(main.Place.id).order_by(main.Place.id.desc()).first()
        return (top[0] if top else 0) + 1000
    finally:
        db.close()


def _save(account, place_id):
    return client.post(
        f"/api/app/users/{account['email']}/saved-places/{place_id}",
        headers=account["headers"])


def _written(account, place_id):
    """(saved rows, place_saved events, has a profile) for this account."""
    db = main.SessionLocal()
    try:
        saved = (db.query(main.SavedPlace)
                 .filter(main.SavedPlace.user_id == account["id"],
                         main.SavedPlace.place_id == place_id).count())
        events = (db.query(main.BehaviourEvent)
                  .filter(main.BehaviourEvent.user_id == account["id"],
                          main.BehaviourEvent.event_type == "place_saved",
                          main.BehaviourEvent.place_id == place_id).count())
        profile = (db.query(main.UserPreferenceProfile)
                   .filter(main.UserPreferenceProfile.user_id == account["id"])
                   .first() is not None)
        return saved, events, profile
    finally:
        db.close()


# ── the save route ───────────────────────────────────────────────────────────

def test_a_spot_that_does_not_exist_is_a_404_that_writes_nothing():
    me = _account(_addr("ghost"))
    pid = _missing_id()
    r = _save(me, pid)
    assert r.status_code == 404, r.text
    # The app's guest migration drops a spot on exactly this body
    # (GuestStore._spotGone); a bare 404 keeps it.
    assert r.json() == {"detail": "Place not found"}
    assert _written(me, pid) == (0, 0, False)
    listed = client.get(f"/api/app/users/{me['email']}/saved-places",
                        headers=me["headers"])
    assert listed.json() == []


def test_a_rejected_spot_is_a_404_that_writes_nothing():
    me = _account(_addr("rejected"))
    pid = _spot("rejected", created_by=me["email"])
    r = _save(me, pid)
    assert r.status_code == 404, r.text
    assert _written(me, pid) == (0, 0, False)


def test_someone_elses_pending_spot_is_a_404_that_writes_nothing():
    submitter = _addr("submitter")
    me = _account(_addr("stranger"))
    pid = _spot("pending", created_by=submitter)
    r = _save(me, pid)
    assert r.status_code == 404, r.text
    assert _written(me, pid) == (0, 0, False)


def test_the_submitter_may_save_their_own_pending_spot():
    me = _account(_addr("mine"))
    pid = _spot("pending", created_by=me["email"].upper())
    r = _save(me, pid)
    assert r.status_code == 200, r.text
    assert r.json() == {"status": "saved"}
    assert _written(me, pid) == (1, 1, True)


def test_a_valid_save_writes_the_row_and_one_behaviour_event():
    me = _account(_addr("valid"))
    pid = _spot("approved")
    r = _save(me, pid)
    assert r.status_code == 200, r.text
    assert r.json() == {"status": "saved"}
    assert _written(me, pid) == (1, 1, True)
    listed = client.get(f"/api/app/users/{me['email']}/saved-places",
                        headers=me["headers"])
    assert listed.json() == [pid]


def test_a_duplicate_save_is_idempotent():
    me = _account(_addr("twice"))
    pid = _spot("approved")
    assert _save(me, pid).json() == {"status": "saved"}
    again = _save(me, pid)
    assert again.status_code == 200, again.text
    assert again.json() == {"status": "already_saved"}
    assert _written(me, pid) == (1, 1, True)


def test_a_save_that_loses_to_the_spots_deletion_is_a_404(monkeypatch):
    """The spot is visible when looked up and gone by the insert: the key
    refuses the row, and that is a 404, not "already_saved"."""
    me = _account(_addr("race"))
    pid = _spot("approved")
    real_commit = main.Session.commit
    fired = {"n": 0}

    def commit_hits_the_key(self):
        if any(isinstance(o, main.SavedPlace) for o in self.new) and not fired["n"]:
            fired["n"] += 1
            other = main.SessionLocal()
            try:        # the admin delete, landing between look-up and insert
                other.query(main.Place).filter(main.Place.id == pid).delete()
                real_commit(other)
            finally:
                other.close()
            raise IntegrityError("INSERT INTO saved_places", {}, Exception("fk"))
        return real_commit(self)

    monkeypatch.setattr(main.Session, "commit", commit_hits_the_key)
    r = _save(me, pid)
    assert fired["n"] == 1
    assert r.status_code == 404, r.text
    assert _written(me, pid) == (0, 0, False)


def test_a_unique_clash_while_the_spot_exists_stays_already_saved(monkeypatch):
    """Any other refused insert -- a second tap, or a legacy row under the
    same address -- is the old answer, not a 404 for a spot that is there."""
    me = _account(_addr("clash"))
    pid = _spot("approved")
    real_commit = main.Session.commit

    def commit_clashes(self):
        if any(isinstance(o, main.SavedPlace) for o in self.new):
            raise IntegrityError("INSERT INTO saved_places", {}, Exception("uc"))
        return real_commit(self)

    monkeypatch.setattr(main.Session, "commit", commit_clashes)
    r = _save(me, pid)
    assert r.status_code == 200, r.text
    assert r.json() == {"status": "already_saved"}
    assert _written(me, pid) == (0, 0, False)


# ── the key and the admin delete ─────────────────────────────────────────────

def test_the_model_declares_the_key_with_cascade():
    fks = list(main.SavedPlace.__table__.c.place_id.foreign_keys)
    assert [fk.target_fullname for fk in fks] == ["places.id"]
    assert fks[0].ondelete == "CASCADE"


def test_deleting_a_spot_removes_its_saved_rows():
    admin = _account(_addr("admin"), role="Admin")
    me = _account(_addr("bookmark"))
    pid = _spot("approved")
    assert _save(me, pid).json() == {"status": "saved"}
    r = client.delete(f"/api/admin/places/{pid}", headers=admin["headers"])
    assert r.status_code == 200, r.text
    db = main.SessionLocal()
    try:
        assert db.query(main.SavedPlace).filter(
            main.SavedPlace.place_id == pid).count() == 0
    finally:
        db.close()


def test_the_repair_is_a_no_op_on_sqlite(tmp_path):
    eng = create_engine(f"sqlite:///{tmp_path / 'lite.db'}")
    main.Base.metadata.create_all(bind=eng)
    with eng.connect() as conn:
        assert main._ensure_saved_places_place_fk(conn) is False
    eng.dispose()


# ── the startup repair, on Postgres ──────────────────────────────────────────

pg = pytest.mark.skipif(
    not os.getenv("GOYO_TEST_POSTGRES_URL"),
    reason="needs a throwaway Postgres in GOYO_TEST_POSTGRES_URL")


def _place_fks(conn):
    return conn.execute(text(
        "SELECT conname, confdeltype FROM pg_constraint "
        "WHERE contype = 'f' AND conrelid = 'saved_places'::regclass "
        "AND confrelid = 'places'::regclass")).all()


@pytest.fixture
def pg_old_saved_places():
    """The shared CI Postgres, with saved_places as production has it: no
    key to places, and orphans already in it. TRUNCATE ... CASCADE empties
    every table that references places too; each Postgres module truncates
    its own tables before it starts, so none relies on what this leaves."""
    eng = create_engine(os.environ["GOYO_TEST_POSTGRES_URL"])
    main.Base.metadata.create_all(eng)
    with eng.connect() as conn:
        conn.execute(text(
            "TRUNCATE saved_places, place_categories, places "
            "RESTART IDENTITY CASCADE"))
        for name, _ in _place_fks(conn):
            conn.execute(text(f'ALTER TABLE saved_places DROP CONSTRAINT "{name}"'))
        conn.execute(text(
            "INSERT INTO places (id, place_name, latitude, longitude, status) "
            "VALUES (1, 'Kept', -33.1, 151.1, 'approved')"))
        conn.execute(text(
            "INSERT INTO saved_places (user_email, place_id) VALUES "
            "('kept@orphans.test', 1), ('gone@orphans.test', 424242), "
            "('null@orphans.test', NULL)"))
        conn.commit()
    yield eng
    with eng.connect() as conn:
        # Leave the shared database with its key, whatever happened above.
        main._ensure_saved_places_place_fk(conn)
        conn.execute(text(
            "TRUNCATE saved_places, place_categories, places "
            "RESTART IDENTITY CASCADE"))
        conn.commit()
    eng.dispose()


@pg
def test_startup_removes_the_orphans_logs_the_count_and_adds_the_key(
        pg_old_saved_places, capsys):
    with pg_old_saved_places.connect() as conn:
        assert _place_fks(conn) == []
        main._run_additive_migrations(conn, False)
        assert [d for _, d in _place_fks(conn)] == ["c"]     # ON DELETE CASCADE
        left = conn.execute(text(
            "SELECT user_email FROM saved_places ORDER BY id")).scalars().all()
        assert left == ["kept@orphans.test"]
    out = capsys.readouterr().out
    assert "removed 2 orphaned saved_places row(s)" in out
    assert "orphans.test" not in out      # counts only, never an address


@pg
def test_the_key_refuses_orphans_and_cascades_deletes(pg_old_saved_places):
    with pg_old_saved_places.connect() as conn:
        assert main._ensure_saved_places_place_fk(conn) is True
        with pytest.raises(IntegrityError):
            conn.execute(text(
                "INSERT INTO saved_places (user_email, place_id) "
                "VALUES ('late@orphans.test', 999999)"))
        conn.rollback()
        conn.execute(text("DELETE FROM places WHERE id = 1"))
        conn.commit()
        assert conn.execute(text(
            "SELECT count(*) FROM saved_places")).scalar() == 0


@pg
def test_a_second_start_is_a_no_op(pg_old_saved_places, capsys):
    with pg_old_saved_places.connect() as conn:
        assert main._ensure_saved_places_place_fk(conn) is True
        capsys.readouterr()
        assert main._ensure_saved_places_place_fk(conn) is True
        assert len(_place_fks(conn)) == 1
        assert conn.execute(text(
            "SELECT count(*) FROM saved_places")).scalar() == 1
    assert "orphaned" not in capsys.readouterr().out
