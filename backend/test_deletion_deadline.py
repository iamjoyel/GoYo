"""A deleted account can be restored for 30 days, and never after.

The Privacy Policy (section 9) and the delete-account page say that once the
30-day window closes "your personal data is permanently erased ... and we cannot
recover it for you afterwards"; Apple's reviewers were told the same. Signing
in late broke that: `_reactivate_on_signin` took a "recycled" branch past the
window that set the OLD user row Active again and marked its deletion record
restored -- and the daily sweep skips restored records, so the old profile,
Connect chats, trips and sign-in history came back and were never erased. All
it took was signing in before the sweep happened to run.

What must hold now:
  * each record carries an explicit UTC `restore_until`, and a record past it
    is never restorable, whatever the sweep has or has not done yet;
  * a late sign-in erases the old account on the spot (the same erase the
    sweep runs) and the traveller signs up fresh, carrying only what section 9
    says is kept: the ledger row's email and coin figures, which stop a second
    sign-up mint;
  * sign-in and the sweep decide under one lock on the record, so exactly one
    of them wins and the other respects it (the Postgres tests at the bottom);
  * a refresh or passkey never revives a deleted account.

The concurrency tests need a real Postgres (FOR UPDATE is a no-op on SQLite)
and run only when GOYO_TEST_POSTGRES_URL points at a throwaway database, as in
test_coin_races.py. The rest are hermetic.
"""
import os
import sys
import threading
import time
import uuid
from datetime import datetime, timedelta, timezone

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_deletion_deadline.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
# main.py calls load_dotenv(), and on a developer machine backend/.env holds
# real R2 keys; the erase deletes uploads. See test_app_security.py.
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

import pytest  # noqa: E402
from sqlalchemy import create_engine, text  # noqa: E402
from sqlalchemy.orm import sessionmaker  # noqa: E402

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

DEADLINE = datetime(2026, 12, 1, 12, 0, 0, tzinfo=timezone.utc)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _clear_limiters():
    # /api/auth/* is capped at 15 a minute per IP and the limiter is
    # process-wide; cleared after too, for the next file (test_auth_hardening).
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()
    main._TOKEN_VERSIONS.clear()
    yield
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()
    main._TOKEN_VERSIONS.clear()


def _email(tag):
    return f"{tag}-{uuid.uuid4().hex[:10]}@deadline.test"


def _at(moment, monkeypatch):
    """Stop the deletion clock at `moment` (an aware UTC datetime)."""
    monkeypatch.setattr(main, "_utcnow", lambda: moment)


def _deleted_account(db, email, *, restore_until=DEADLINE, coins=40, paid=3,
                     password="old-password-1"):
    """An account with `coins` earned from the vault and some personal data,
    deleted the real way (so its wallet is back in the vault and its token
    version bumped to 1), then given the deadline the test wants."""
    old = main.User(user_name="old_" + uuid.uuid4().hex[:8], email=email,
                    password=main.get_password_hash(password), role="User",
                    status="Active", first_name="Oldname",
                    joined="Oct 01, 2026")
    db.add(old)
    db.flush()
    # Owned by the account, as the app's own routes write them.
    db.add(main.LoginEvent(user_email=email, device_name="Old phone",
                           ip_address="203.0.113.9",
                           created_at=datetime.now().isoformat(),
                           user_id=old.id, owner_state="owned"))
    db.add(main.SavedItinerary(user_email=email, name="Old trip",
                               created_at=datetime.now().isoformat(),
                               payload_json="{}", plan_json="{}",
                               user_id=old.id, owner_state="owned"))
    db.commit()
    if (main._get_vault(db).coins or 0) < coins:
        main._mint_signup_coins(db)
    main._get_coin_row(db, email)
    assert main._credit_wallet_from_vault(db, email, coins)
    row = main._get_coin_row(db, email)
    row.paid_levels = paid
    main._seal_coin_row(row)
    db.commit()
    user = db.query(main.User).filter(main.User.email == email).one()
    main._soft_delete_account(db, user)
    rec = _ledger_row(db, email)
    rec.restore_until = restore_until.isoformat()
    db.commit()


def _ledger_row(db, email):
    return (db.query(main.DeletedAccount)
            .filter(main.DeletedAccount.email == email).one())


def _old_data_left(db, email):
    return (db.query(main.LoginEvent).filter(
                main.LoginEvent.user_email == email).count()
            + db.query(main.SavedItinerary).filter(
                main.SavedItinerary.user_email == email).count())


def _google(monkeypatch, email):
    monkeypatch.setattr(
        main.id_token, "verify_oauth2_token",
        lambda token, request: {"email": email, "email_verified": True,
                                "name": "Fresh Start",
                                "iss": "https://accounts.google.com",
                                "aud": "any-client"})
    monkeypatch.setattr(main, "GOOGLE_CLIENT_IDS", [])
    return client.post("/api/auth/google", json={"id_token": "stand-in"})


def _apple(monkeypatch, email):
    monkeypatch.setattr(main, "_verify_apple_token",
                        lambda token: {"email": email, "email_verified": "true"})
    return client.post("/api/auth/apple", json={"identity_token": "stand-in"})


SIGN_INS = [pytest.param(_google, id="google"),
            pytest.param(_apple, id="apple")]


# ── The deadline itself ──────────────────────────────────────────────────────

def test_deleting_an_account_stores_an_explicit_utc_deadline(monkeypatch):
    now = datetime(2026, 11, 20, 8, 30, tzinfo=timezone.utc)
    _at(now, monkeypatch)
    email = _email("leaving")
    with main.SessionLocal() as db:
        db.add(main.User(user_name="leaving_" + uuid.uuid4().hex[:6],
                         email=email, password="x", role="User",
                         status="Active", joined="Oct 01, 2026"))
        db.commit()
        user = db.query(main.User).filter(main.User.email == email).one()
        main._soft_delete_account(db, user)
        rec = _ledger_row(db, email)
        stored = datetime.fromisoformat(rec.restore_until)
        assert stored.utcoffset() == timedelta(0), rec.restore_until
        assert stored == now + timedelta(days=main.RESTORE_WINDOW_DAYS)


@pytest.mark.parametrize("sign_in", SIGN_INS)
def test_sign_in_one_second_before_the_deadline_restores(monkeypatch, sign_in):
    email = _email("early")
    with main.SessionLocal() as db:
        _deleted_account(db, email)
    _at(DEADLINE - timedelta(seconds=1), monkeypatch)
    r = sign_in(monkeypatch, email)
    assert r.status_code == 200, r.text
    assert r.json()["status"] == "ok"
    with main.SessionLocal() as db:
        user = db.query(main.User).filter(main.User.email == email).one()
        assert user.status == "Active" and user.first_name == "Oldname"
        assert _ledger_row(db, email).restored is True
        assert main._get_coin_row(db, email).coins == 40   # wallet came back
        assert _old_data_left(db, email) == 2


@pytest.mark.parametrize("sign_in", SIGN_INS)
def test_sign_in_one_second_after_the_deadline_never_reaches_the_old_account(
        monkeypatch, sign_in):
    """The sweep has not run (nothing here calls it): this is exactly the
    window in which the old code handed the whole account back."""
    email = _email("late")
    with main.SessionLocal() as db:
        _deleted_account(db, email)
    _at(DEADLINE + timedelta(seconds=1), monkeypatch)
    r = sign_in(monkeypatch, email)
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["status"] == "signup_required", body
    assert not body.get("session_token") and body.get("user") is None
    with main.SessionLocal() as db:
        # Isolated on the spot, not left for the sweep.
        assert db.query(main.User).filter(main.User.email == email).count() == 0
        assert _old_data_left(db, email) == 0
        rec = _ledger_row(db, email)
        assert rec.restored is False and rec.purged_at
        # Section 9 keeps the email and coin figures, nothing more.
        assert rec.user_name is None
        assert (rec.coins_at_deletion, rec.paid_levels_at_deletion) == (40, 3)


def test_a_late_password_sign_in_is_refused_and_erases(monkeypatch):
    email = _email("late-password")
    with main.SessionLocal() as db:
        _deleted_account(db, email, password="right-password-1")
    _at(DEADLINE + timedelta(seconds=1), monkeypatch)
    r = client.post("/api/auth/login",
                    json={"email": email, "password": "right-password-1"})
    assert r.status_code == 401, r.text
    assert "token" not in r.json()
    with main.SessionLocal() as db:
        assert db.query(main.User).filter(main.User.email == email).count() == 0
        assert _old_data_left(db, email) == 0


def test_the_sweep_after_a_late_sign_in_has_nothing_left_to_do(monkeypatch):
    email = _email("swept")
    with main.SessionLocal() as db:
        _deleted_account(db, email)
    _at(DEADLINE + timedelta(seconds=1), monkeypatch)
    assert _google(monkeypatch, email).json()["status"] == "signup_required"
    calls = []
    real = main.purge_personal_data
    monkeypatch.setattr(main, "purge_personal_data",
                        lambda db, e: calls.append(e) or real(db, e))
    with main.SessionLocal() as db:
        main.run_deletion_maintenance(db)
    assert email not in calls


def test_the_sweep_waits_for_the_deadline_not_the_day_count(monkeypatch):
    email = _email("sweep-edge")
    with main.SessionLocal() as db:
        _deleted_account(db, email)
        _at(DEADLINE - timedelta(seconds=1), monkeypatch)
        main.run_deletion_maintenance(db)
        assert _ledger_row(db, email).purged_at is None
        assert db.query(main.User).filter(main.User.email == email).count() == 1
        _at(DEADLINE + timedelta(seconds=1), monkeypatch)
        main.run_deletion_maintenance(db)
        db.expire_all()
        assert _ledger_row(db, email).purged_at
        assert db.query(main.User).filter(main.User.email == email).count() == 0


def test_a_record_past_its_deadline_is_never_restorable(monkeypatch):
    """Whatever the sweep's progress: called straight, restore refuses."""
    email = _email("direct")
    with main.SessionLocal() as db:
        _deleted_account(db, email)
        _at(DEADLINE + timedelta(seconds=1), monkeypatch)
        user = db.query(main.User).filter(main.User.email == email).one()
        before = main._get_vault(db).coins
        assert main._restore_account(db, user, _ledger_row(db, email)) is False
        db.expire_all()
        assert db.query(main.User).filter(
            main.User.email == email).one().status == "Deleted"
        assert _ledger_row(db, email).restored is False
        assert main._get_vault(db).coins == before


def test_a_failed_erase_refuses_honestly_and_keeps_the_account_shut(
        monkeypatch):
    email = _email("erase-fails")
    with main.SessionLocal() as db:
        _deleted_account(db, email)
    _at(DEADLINE + timedelta(seconds=1), monkeypatch)

    def boom(db, e):
        raise RuntimeError("bucket unreachable")
    monkeypatch.setattr(main, "purge_personal_data", boom)
    r = _google(monkeypatch, email)
    assert r.status_code == 503, r.text
    assert "session_token" not in r.text
    with main.SessionLocal() as db:
        user = db.query(main.User).filter(main.User.email == email).one()
        assert user.status == "Deleted"
        rec = _ledger_row(db, email)
        assert rec.restored is False and rec.purged_at is None


def test_coins_credited_after_deletion_go_back_to_the_vault_on_erase(
        monkeypatch):
    """A referral can still settle into a deleted referrer's wallet. Erasing
    deletes the wallet row, so those coins must return to the vault first or
    total_minted == vault + wallets stops holding."""
    email = _email("late-credit")
    with main.SessionLocal() as db:
        _deleted_account(db, email)
        if (main._get_vault(db).coins or 0) < 20:
            main._mint_signup_coins(db)
        vault_before = main._get_vault(db).coins
        assert main._credit_wallet_from_vault(db, email, 20)
    _at(DEADLINE + timedelta(seconds=1), monkeypatch)
    assert _google(monkeypatch, email).json()["status"] == "signup_required"
    with main.SessionLocal() as db:
        assert db.query(main.UserCoin).filter(
            main.UserCoin.user_email == email).count() == 0
        v = main._get_vault(db)
        assert main._vault_verified(v) and v.coins == vault_before


# ── Tokens and passkeys ──────────────────────────────────────────────────────

def test_a_passkey_from_before_the_deletion_cannot_refresh(monkeypatch):
    """The passkey is a keystore copy of the session token; deletion bumped
    the version, so the copy is dead before and after the deadline."""
    email = _email("passkey")
    with main.SessionLocal() as db:
        _deleted_account(db, email)       # token_version 1 after the bump
    passkey = main.create_session_token(email, 0)
    _at(DEADLINE + timedelta(seconds=1), monkeypatch)
    r = client.post("/api/auth/refresh",
                    headers={"Authorization": f"Bearer {passkey}"})
    assert r.status_code == 401
    with main.SessionLocal() as db:
        user = db.query(main.User).filter(main.User.email == email).one()
        assert user.status == "Deleted"
        assert _ledger_row(db, email).restored is False


def test_refresh_refuses_a_deleted_account_even_at_its_current_version(
        monkeypatch):
    """Defence in depth: should a token at the current version ever exist for
    a deleted row (a version-cache blip, a hand edit), refresh still says no."""
    email = _email("refresh")
    with main.SessionLocal() as db:
        _deleted_account(db, email)
    token = main.create_session_token(email, 1)
    _at(DEADLINE + timedelta(seconds=1), monkeypatch)
    r = client.post("/api/auth/refresh",
                    headers={"Authorization": f"Bearer {token}"})
    assert r.status_code == 401, r.text
    with main.SessionLocal() as db:
        assert db.query(main.User).filter(
            main.User.email == email).one().status == "Deleted"


def test_the_profile_route_never_hands_back_a_late_account(monkeypatch):
    """GET /api/app/user/{email} also reactivated on load. Past the deadline it
    must not return the old profile, whatever token it is shown."""
    email = _email("profile")
    with main.SessionLocal() as db:
        _deleted_account(db, email)
    token = main.create_session_token(email, 1)
    _at(DEADLINE + timedelta(seconds=1), monkeypatch)
    r = client.get(f"/api/app/user/{email}",
                   headers={"Authorization": f"Bearer {token}"})
    assert r.status_code == 404, r.text
    assert "Oldname" not in r.text
    with main.SessionLocal() as db:
        assert db.query(main.User).filter(main.User.email == email).count() == 0


# ── Fresh sign-up afterwards ─────────────────────────────────────────────────

def test_a_returning_traveller_signs_up_fresh_with_only_the_ledger_carried(
        monkeypatch):
    email = _email("returning")
    with main.SessionLocal() as db:
        _deleted_account(db, email)
    _at(DEADLINE + timedelta(seconds=1), monkeypatch)
    ticket = _google(monkeypatch, email).json()["signup_ticket"]

    with main.SessionLocal() as db:
        v = main._get_vault(db)
        vault_before, minted_before = v.coins, v.total_minted
        now = datetime.utcnow()
        db.add(main.LoginCode(
            email=email, code_hash=main.get_password_hash("424242"),
            expires_at=(now + timedelta(minutes=10)).isoformat(), attempts=0,
            created_at=now.isoformat(), purpose="signup"))
        db.commit()
    r = client.post("/api/auth/signup/complete", json={
        "signup_ticket": ticket, "code": "424242", "first_name": "Fresh",
        "last_name": "Start", "dob": "1990-05-05", "gender": "other"})
    assert r.status_code == 200, r.text
    assert r.json()["status"] == "ok"

    with main.SessionLocal() as db:
        user = db.query(main.User).filter(main.User.email == email).one()
        assert user.status == "Active" and user.first_name == "Fresh"
        assert _old_data_left(db, email) == 0
        # No second sign-up mint, and the old wallet stays in the vault: the
        # ledger row is what recognised the address.
        v = main._get_vault(db)
        assert (v.coins, v.total_minted) == (vault_before, minted_before)
        assert main._get_coin_row(db, email).coins == 0
        rec = _ledger_row(db, email)
        assert rec.restored is False and rec.purged_at
        assert rec.coins_at_deletion == 40


def test_signup_complete_past_the_deadline_never_signs_into_the_old_account(
        monkeypatch):
    """The 'raced with another device' branch used to sign the ticket holder
    straight into whatever account had the address. Past the deadline that
    account is erased instead, and the request goes on as a new sign-up --
    whose mailed code the erase took with it, so it is refused as any wrong
    code is and a resend starts clean."""
    email = _email("ticket")
    with main.SessionLocal() as db:
        _deleted_account(db, email)
    ticket = main.create_signup_ticket(email, "google")
    _at(DEADLINE + timedelta(seconds=1), monkeypatch)
    r = client.post("/api/auth/signup/complete", json={
        "signup_ticket": ticket, "code": "000000", "first_name": "Fresh",
        "last_name": "Start", "dob": "1990-05-05", "gender": "other"})
    assert r.status_code == 401, r.text
    assert "Invalid or expired code" in r.text and "Oldname" not in r.text
    with main.SessionLocal() as db:
        assert db.query(main.User).filter(main.User.email == email).count() == 0
        assert _old_data_left(db, email) == 0


def test_a_deleted_account_with_no_open_record_is_refused_not_guessed(
        monkeypatch):
    """No ordinary deletion leaves this, so there is no deadline to read:
    neither reopen it nor erase it on a guess."""
    email = _email("no-record")
    with main.SessionLocal() as db:
        db.add(main.User(user_name="norec_" + uuid.uuid4().hex[:6],
                         email=email, password="x", role="User",
                         status="Deleted", first_name="Oldname",
                         joined="Oct 01, 2026"))
        db.commit()
    r = _google(monkeypatch, email)
    assert r.status_code == 403, r.text
    assert "session_token" not in r.text
    with main.SessionLocal() as db:
        user = db.query(main.User).filter(main.User.email == email).one()
        assert user.status == "Deleted" and user.first_name == "Oldname"


# ── Existing rows ────────────────────────────────────────────────────────────

def test_existing_records_get_a_deadline_from_their_deletion_time():
    email, broken = _email("legacy"), _email("legacy-broken")
    deleted = datetime(2026, 11, 1, 9, 15, 0)      # naive, server-local
    with main.SessionLocal() as db:
        db.add(main.DeletedAccount(email=email, deleted_at=deleted.isoformat(),
                                   restored=False))
        db.add(main.DeletedAccount(email=broken, deleted_at="not a date",
                                   restored=False))
        # A date the platform clock cannot place must not stop the boot.
        db.add(main.DeletedAccount(email=_email("legacy-year-one"),
                                   deleted_at="0001-01-01T00:00:00",
                                   restored=False))
        db.commit()
    main.backfill_deletion_deadlines()
    main.backfill_deletion_deadlines()       # idempotent: a second worker
    with main.SessionLocal() as db:
        rec = _ledger_row(db, email)
        expected = (deleted.astimezone(timezone.utc)
                    + timedelta(days=main.RESTORE_WINDOW_DAYS))
        assert datetime.fromisoformat(rec.restore_until) == expected
        # A deletion time nobody can read is a window nobody can prove open.
        assert not main._restorable(_ledger_row(db, broken))


# ── Real Postgres: sign-in racing the sweep ──────────────────────────────────

pg_only = pytest.mark.skipif(
    not os.getenv("GOYO_TEST_POSTGRES_URL"),
    reason="needs a throwaway Postgres in GOYO_TEST_POSTGRES_URL")


@pytest.fixture(scope="module")
def pg_sessions():
    engine = create_engine(os.environ["GOYO_TEST_POSTGRES_URL"],
                           pool_size=20, max_overflow=10)
    main.Base.metadata.create_all(engine)
    # create_all never adds a column to a table that exists; CI's Postgres is
    # shared with test_coin_races, so run the real additive migration too --
    # which is also the Postgres path restore_until takes in production.
    with engine.connect() as conn:
        main._run_additive_migrations(conn, is_sqlite=False)
    yield sessionmaker(bind=engine, autoflush=False)
    engine.dispose()


@pytest.fixture
def S(pg_sessions):
    with pg_sessions() as db:
        db.execute(text(
            "TRUNCATE global_vault, user_coins, referrals, deleted_accounts, "
            "login_events, saved_itineraries, users RESTART IDENTITY CASCADE"))
        db.commit()
        for _ in range(10):
            main._mint_signup_coins(db)
    return pg_sessions


def _race(S, n, work):
    """Run work(session, i) on n threads released together; return results."""
    gate, errors, results = threading.Barrier(n), [], [None] * n

    def run(i):
        db = S()
        try:
            gate.wait()
            results[i] = work(db, i)
        except Exception as exc:  # noqa: BLE001
            errors.append(exc)
        finally:
            db.close()

    threads = [threading.Thread(target=run, args=(i,)) for i in range(n)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=120)
    assert not any(t.is_alive() for t in threads), "a worker hung on the lock"
    assert not errors, errors
    return results


def _ledger(S):
    """total_minted == vault + wallets; return the vault's coins."""
    with S() as db:
        v = db.query(main.GlobalVault).one()
        assert main._vault_verified(v)
        held = (v.coins or 0) + sum(w.coins or 0
                                    for w in db.query(main.UserCoin).all())
        assert v.total_minted == held, (v.total_minted, held)
        return v.coins


def _sign_in(email):
    def work(db):
        user = db.query(main.User).filter(main.User.email == email).first()
        return main._reactivate_on_signin(db, user) if user else "erased"
    return work


def _sweep(db):
    main.run_deletion_maintenance(db)
    return "swept"


@pg_only
def test_late_sign_ins_racing_the_sweep_erase_exactly_once(S, monkeypatch):
    email = _email("pg-late")
    with S() as db:
        _deleted_account(db, email,
                         restore_until=datetime.now(timezone.utc)
                         - timedelta(seconds=1))
    erased = []
    real = main.purge_personal_data
    monkeypatch.setattr(main, "purge_personal_data",
                        lambda db, e, *a: erased.append(e) or real(db, e, *a))
    sign_in = _sign_in(email)
    # Every worker has read the user row before any of them locks: the
    # interleaving in which the old code restored a record the sweep was
    # erasing.
    results = _race(S, 6, lambda db, i: _sweep(db) if i == 0 else sign_in(db))
    assert set(results[1:]) == {"erased"}, results
    assert erased.count(email) == 1
    with S() as db:
        assert db.query(main.User).filter(main.User.email == email).count() == 0
        assert _old_data_left(db, email) == 0
        rec = _ledger_row(db, email)
        assert rec.restored is False and rec.purged_at
    assert _ledger(S) == 1000          # the old wallet never left the vault


@pg_only
def test_sign_ins_racing_the_sweep_inside_the_window_restore_once(S):
    email = _email("pg-early")
    with S() as db:
        _deleted_account(db, email,
                         restore_until=datetime.now(timezone.utc)
                         + timedelta(days=1))
    sign_in = _sign_in(email)
    results = _race(S, 6, lambda db, i: _sweep(db) if i == 0 else sign_in(db))
    assert results[1:].count("restored") == 1, results
    assert set(results[1:]) <= {"restored", "active"}, results
    with S() as db:
        user = db.query(main.User).filter(main.User.email == email).one()
        assert user.status == "Active" and _old_data_left(db, email) == 2
        assert _ledger_row(db, email).restored is True
        assert main._get_coin_row(db, email).coins == 40
    assert _ledger(S) == 960           # the wallet came out exactly once


@pg_only
def test_a_sign_in_during_cleanup_waits_and_then_respects_it(S, monkeypatch):
    """The sweep holds the record while it erases; a sign-in arriving then
    must wait for it rather than read a half-erased account, and must not
    restore what the sweep finished erasing."""
    email = _email("pg-cleanup")
    with S() as db:
        _deleted_account(db, email,
                         restore_until=datetime.now(timezone.utc)
                         - timedelta(seconds=1))
    inside, release = threading.Event(), threading.Event()
    real, erased = main.purge_personal_data, []

    def slow_purge(db, e, *a):
        if e != email:
            # The app's own maintenance thread (started at import) may be
            # sweeping some other account in the SQLite file meanwhile.
            return real(db, e, *a)
        erased.append(threading.current_thread().name)
        # Only the sweep is slowed: a sign-in that got past the lock would
        # run straight through, finish, and fail the is_alive check below.
        if threading.current_thread().name == "sweeper":
            inside.set()
            assert release.wait(30)
        return real(db, e, *a)
    monkeypatch.setattr(main, "purge_personal_data", slow_purge)

    outcome = {}

    def sweeper():
        with S() as db:
            main.run_deletion_maintenance(db)

    def signer():
        with S() as db:
            outcome["result"] = _sign_in(email)(db)

    sweep_thread = threading.Thread(target=sweeper, name="sweeper")
    sweep_thread.start()
    assert inside.wait(30), "the sweep never reached the erase"
    sign_thread = threading.Thread(target=signer)
    sign_thread.start()
    time.sleep(1.0)
    assert sign_thread.is_alive(), "sign-in did not wait for the cleanup"
    release.set()
    sweep_thread.join(60)
    sign_thread.join(60)
    assert not sweep_thread.is_alive() and not sign_thread.is_alive()
    assert outcome["result"] == "erased"
    assert erased == ["sweeper"]           # the sign-in did not erase again
    with S() as db:
        assert db.query(main.User).filter(main.User.email == email).count() == 0
        assert _ledger_row(db, email).restored is False
    assert _ledger(S) == 1000
