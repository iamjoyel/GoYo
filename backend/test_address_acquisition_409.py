"""A blocked address acquisition is a 409, the same answer on every path.

The account-ID ownership design says an address that is still tied up -- another
account holds it, rows are still filed under it, a deletion is unsettled, it was let
go a moment ago -- is refused with 409 and one generic message, with the reason only
in the audit log. Signup did that. The admin login-email change (the only rename)
and admin create-user answered 400, the status of a typo, and create-user said why.
So a client could not tell "this address is tied up" from "you typed it wrong".

For each path: the 409, the generic body (the same whatever the reason), nothing
written (no account, no rename, no token), and the reason in the audit row. Bad
input stays 400 -- a wrong code must never be a 401, which signs the panel out.
(design: .claude/workflow/acquire-409/design.md)
"""
import os
import re
import time
import uuid
from datetime import datetime, timedelta

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_address_acquisition_409.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

import jwt
import pytest
from fastapi.testclient import TestClient

import main

client = TestClient(main.app)

GENERIC = {"detail": "This email can't be used for an account yet. Contact support."}

_START = "/api/admin/login-email/start"
_VERIFY = "/api/admin/login-email/verify-current"
_CONFIRM = "/api/admin/login-email/confirm"


@pytest.fixture(autouse=True)
def _quiet(monkeypatch):
    """No maintenance sweep mid-test (main starts it at import), and a clean slate
    for the process-wide limiters and the token cache."""
    monkeypatch.setattr(main, "run_scheduled_maintenance", lambda *a, **k: {})
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()
    main._CODE_FAILURES.clear()
    main._TOKEN_VERSIONS.clear()
    yield
    main.AccessGuardMiddleware._auth_hits.clear()
    main._CODE_FAILURES.clear()
    # CI runs every file on one database: an unbound, unsettled deletion
    # record left behind would turn account_cutover_status's deletions_bound
    # off for every file after this one.
    s = main.SessionLocal()
    try:
        s.query(main.DeletedAccount).filter(
            main.DeletedAccount.email.like("%@acq.test")).delete(
                synchronize_session=False)
        s.commit()
    finally:
        s.close()


@pytest.fixture
def db():
    s = main.SessionLocal()
    yield s
    s.close()


def _addr(tag):
    return f"{tag}-{uuid.uuid4().hex[:10]}@acq.test"


def _user(db, email, role="User", status="Active"):
    u = main.User(user_name=f"u{uuid.uuid4().hex[:12]}", email=email, role=role,
                  status=status, joined="Nov 10, 2026",
                  password=main.get_password_hash("acq-pw-123"))
    db.add(u)
    db.commit()
    return u


def _users(db, email):
    db.expire_all()
    return db.query(main.User).filter(main.User.email == email).count()


def _held_rows(db, address):
    db.expire_all()
    return [r.detail for r in db.query(main.AuditLog).filter(
        main.AuditLog.action == "address_acquisition_held",
        main.AuditLog.target == address).all()]


# The ways an address can be tied up, each staged on a fresh address. The body
# must not change with the reason: that would say whose data is there.
def _leftover_support(db, a):
    db.add(main.SupportMessage(user_email=a, sender="user", text="hi",
                               created_at="2026-11-01T00:00:00"))
    db.commit()
    return "moved_rows"


def _pending_deletion(db, a):
    db.add(main.DeletedAccount(email=a, user_name="gone", restored=False,
                               deleted_at="2026-11-20T00:00:00"))
    db.commit()
    return "deletion_pending"


def _just_released(db, a):
    db.add(main.AddressEvent(address=a, kind="released", at=time.time()))
    db.commit()
    return "recently_released"


def _unowned_trip(db, a):
    db.add(main.SavedItinerary(user_email=a, name="t", created_at="2026-11-01 10:00",
                               payload_json="{}", plan_json="{}"))
    db.commit()
    return "owned_rows"


BLOCKERS = [_leftover_support, _pending_deletion, _just_released, _unowned_trip]


# ── Signup ──────────────────────────────────────────────────────────────────

def _signup(db, email):
    db.query(main.LoginCode).filter(main.LoginCode.email == email).delete()
    db.add(main.LoginCode(
        email=email, code_hash=main.get_password_hash("424242"), attempts=0,
        expires_at=(datetime.utcnow() + timedelta(minutes=10)).isoformat(),
        created_at=datetime.utcnow().isoformat(), purpose="signup"))
    db.commit()
    ticket = jwt.encode({"sub": email, "typ": "signup", "provider": "google",
                         "name": "", "picture": "", "iat": int(time.time()),
                         "exp": int(time.time()) + 600},
                        main.JWT_SECRET_KEY, algorithm=main.JWT_ALGORITHM)
    return client.post("/api/auth/signup/complete", json={
        "signup_ticket": ticket, "code": "424242", "first_name": "Ann",
        "last_name": "B", "dob": "1990-01-01", "gender": "female"})


@pytest.mark.parametrize("stage", BLOCKERS, ids=lambda f: f.__name__)
def test_signup_onto_a_tied_up_address_is_a_generic_409(db, stage):
    a = _addr("signup")
    reason = stage(db, a)
    r = _signup(db, a)
    assert r.status_code == 409, r.text
    assert r.json() == GENERIC
    assert "session_token" not in r.text
    assert _users(db, a) == 0
    assert any(reason in (d or "") for d in _held_rows(db, a))


def test_a_blocked_signup_keeps_its_code(db):
    """The code was burned before the address check, so a block that clears
    (the reuse fence lasts two minutes) left the traveller with a dead code."""
    a = _addr("signup-keep")
    _just_released(db, a)
    assert _signup(db, a).status_code == 409
    db.expire_all()
    assert db.query(main.LoginCode).filter(
        main.LoginCode.email == a, main.LoginCode.purpose == "signup").count() == 1


@pytest.mark.parametrize("stage", BLOCKERS, ids=lambda f: f.__name__)
def test_signup_send_code_for_a_tied_up_address_is_a_generic_409(db, stage, monkeypatch):
    """No code is mailed for a sign-up the last step will refuse."""
    sent = []
    monkeypatch.setattr(main, "send_email",
                        lambda to, subject, html, sender=None: sent.append(to) or True)
    a = _addr("sendcode")
    stage(db, a)
    ticket = main.create_signup_ticket(a, "google")
    r = client.post("/api/auth/signup/send-code", json={"signup_ticket": ticket})
    assert r.status_code == 409, r.text
    assert r.json() == GENERIC
    assert a not in sent
    db.expire_all()
    assert db.query(main.LoginCode).filter(main.LoginCode.email == a).count() == 0


def test_signup_send_code_for_a_free_address_still_mails(db, monkeypatch):
    sent = []
    monkeypatch.setattr(main, "send_email",
                        lambda to, subject, html, sender=None: sent.append(to) or True)
    a = _addr("sendcode-free")
    ticket = main.create_signup_ticket(a, "google")
    r = client.post("/api/auth/signup/send-code", json={"signup_ticket": ticket})
    assert r.status_code == 200 and r.json()["status"] == "sent"
    assert a in sent


def test_signup_onto_a_free_address_still_works(db):
    a = _addr("signup-free")
    r = _signup(db, a)
    assert r.status_code == 200, r.text
    assert r.json()["session_token"]


def test_a_wrong_signup_code_is_still_a_401_not_a_409(db):
    a = _addr("signup-badcode")
    _leftover_support(db, a)
    db.add(main.LoginCode(
        email=a, code_hash=main.get_password_hash("111111"), attempts=0,
        expires_at=(datetime.utcnow() + timedelta(minutes=10)).isoformat(),
        created_at=datetime.utcnow().isoformat(), purpose="signup"))
    db.commit()
    ticket = jwt.encode({"sub": a, "typ": "signup", "iat": int(time.time()),
                         "exp": int(time.time()) + 600},
                        main.JWT_SECRET_KEY, algorithm=main.JWT_ALGORITHM)
    r = client.post("/api/auth/signup/complete", json={
        "signup_ticket": ticket, "code": "999999", "first_name": "Ann",
        "last_name": "B", "dob": "1990-01-01", "gender": "female"})
    assert r.status_code == 401
    assert _users(db, a) == 0


# ── Admin create-user ───────────────────────────────────────────────────────

def _admin_headers(db):
    a = _addr("boss")
    _user(db, a, role="Admin")
    return {"Authorization": f"Bearer {main.create_session_token(a, amr='otp')}"}


def _create(headers, email):
    return client.post("/api/admin/users", headers=headers, json={
        "user_name": f"n{uuid.uuid4().hex[:10]}", "email": email,
        "password": "newcomer-pw"})


@pytest.mark.parametrize("status", ["Active", "Deleted", "Suspended"])
def test_admin_create_onto_an_account_s_address_is_a_generic_409(db, status):
    """Whatever state the holder is in: a deleted holder used to get its own
    message ("...sign in to recover it"), which said a deleted account was there."""
    headers = _admin_headers(db)
    a = _addr("create-held")
    _user(db, a, status=status)
    r = _create(headers, a)
    assert r.status_code == 409, r.text
    assert r.json() == GENERIC
    assert _users(db, a) == 1                     # only the holder
    assert any("held" in (d or "") for d in _held_rows(db, a))


@pytest.mark.parametrize("stage", BLOCKERS, ids=lambda f: f.__name__)
def test_admin_create_onto_a_tied_up_address_is_a_generic_409(db, stage):
    headers = _admin_headers(db)
    a = _addr("create")
    reason = stage(db, a)
    r = _create(headers, a)
    assert r.status_code == 409, r.text
    assert r.json() == GENERIC
    assert _users(db, a) == 0
    assert any(reason in (d or "") for d in _held_rows(db, a))


def test_a_refused_admin_create_names_the_admin_in_the_audit(db):
    a_admin = _addr("boss")
    _user(db, a_admin, role="Admin")
    headers = {"Authorization": f"Bearer {main.create_session_token(a_admin, amr='otp')}"}
    a = _addr("create-actor")
    _leftover_support(db, a)
    assert _create(headers, a).status_code == 409
    db.expire_all()
    row = db.query(main.AuditLog).filter(
        main.AuditLog.action == "address_acquisition_held",
        main.AuditLog.target == a).one()
    assert row.actor == a_admin


def test_admin_create_with_a_malformed_address_is_still_a_400(db):
    r = _create(_admin_headers(db), "not-an-address")
    assert r.status_code == 400


# ── Admin login-email change (the rename) ───────────────────────────────────

@pytest.fixture
def change(monkeypatch):
    """The three steps, switched on, mail captured. The cutover gate is DB-wide
    and other test files share this database, so it is opened here."""
    sent = []
    monkeypatch.setattr(main, "send_email",
                        lambda to, subject, html, sender=None:
                        sent.append((to, html)) or True)
    monkeypatch.setattr(main, "ADMIN_EMAIL_RENAME_ENABLED", True)
    monkeypatch.setattr(main, "account_cutover_status",
                        lambda db: {"ok": True, "checks": {}})
    monkeypatch.setattr(main, "LOGIN_CODE_COOLDOWN_S", 0)

    class Change:
        mail = sent

        @staticmethod
        def code_to(address):
            for to, html in reversed(sent):
                m = re.search(r">(\d{6})</p>", html)
                if to == address and m:
                    return m.group(1)
            raise AssertionError(f"no code mailed to {address}")

        @classmethod
        def sign_in(cls, address):
            assert client.post("/api/auth/request-code",
                               json={"email": address}).status_code == 200
            token = client.post("/api/auth/verify-code", json={
                "email": address, "code": cls.code_to(address)}).json()["token"]
            return {"Authorization": f"Bearer {token}"}

        @staticmethod
        def start(h, new):
            return client.post(_START, headers=h, json={"new_email": new})

        @classmethod
        def to_new_stage(cls, h, old, new):
            assert cls.start(h, new).status_code == 200
            r = client.post(_VERIFY, headers=h,
                            json={"new_email": new, "code": cls.code_to(old)})
            assert r.status_code == 200, r.text
            return cls.code_to(new)

        @staticmethod
        def confirm(h, new, code):
            return client.post(_CONFIRM, headers=h,
                               json={"new_email": new, "code": code})
    return Change


def _opens_admin_api(h):
    return client.get("/api/admin/stats", headers=h).status_code == 200


def _pending(db, uid):
    db.expire_all()
    return db.query(main.AdminEmailChange).filter(
        main.AdminEmailChange.user_id == uid).count()


def test_start_onto_another_account_s_address_is_a_generic_409(db, change):
    old, new = _addr("st-old"), _addr("st-held")
    _user(db, old, role="Admin")
    _user(db, new)
    h = change.sign_in(old)
    r = change.start(h, new)
    assert r.status_code == 409, r.text
    assert r.json() == GENERIC
    assert not [to for to, _ in change.mail if to == new], "nothing mailed to it"


@pytest.mark.parametrize("stage", BLOCKERS, ids=lambda f: f.__name__)
def test_start_onto_a_tied_up_address_is_refused_before_any_code(db, change, stage):
    """It used to pass start, mail both mailboxes, and fail only at the end."""
    old, new = _addr("st-old"), _addr("st-new")
    admin = _user(db, old, role="Admin")
    reason = stage(db, new)
    h = change.sign_in(old)
    r = change.start(h, new)
    assert r.status_code == 409, r.text
    assert r.json() == GENERIC
    assert not [to for to, _ in change.mail if to == new]
    assert _pending(db, admin.id) == 0
    db.expire_all()
    refused = db.query(main.AuditLog).filter(
        main.AuditLog.action == "admin_email_change_refused",
        main.AuditLog.target == new).all()
    assert len(refused) == 1 and reason in (refused[0].detail or "")


def test_start_refusals_still_count_toward_the_lock(db, change, monkeypatch):
    """Otherwise start is a free, silent "is this address tied up?"."""
    monkeypatch.setattr(main, "_CODE_MAX_FAILURES", 3)
    old = _addr("st-lock")
    _user(db, old, role="Admin")
    h = change.sign_in(old)
    for _ in range(3):
        a = _addr("st-lock-held")
        _leftover_support(db, a)
        assert change.start(h, a).status_code == 409
    assert change.start(h, _addr("st-lock-free")).status_code == 429


def test_confirm_onto_an_address_taken_meanwhile_is_a_generic_409(db, change):
    old, new = _addr("cf-old"), _addr("cf-taken")
    admin = _user(db, old, role="Admin")
    h = change.sign_in(old)
    code = change.to_new_stage(h, old, new)
    _user(db, new)                                # a squatter, after the codes
    r = change.confirm(h, new, code)
    assert r.status_code == 409, r.text
    assert r.json() == GENERIC
    db.expire_all()
    assert db.query(main.User).get(admin.id).email == old
    assert _users(db, new) == 1
    assert _opens_admin_api(h), "nothing changed, so nothing was revoked"
    assert _pending(db, admin.id) == 0, "it can never succeed, so it is gone"
    assert any("held" in (d or "") for d in _held_rows(db, new))


@pytest.mark.parametrize("stage", BLOCKERS, ids=lambda f: f.__name__)
def test_confirm_onto_an_address_tied_up_meanwhile_changes_nothing(db, change, stage):
    old, new = _addr("cf-old"), _addr("cf-new")
    admin = _user(db, old, role="Admin")
    trip = main.SavedItinerary(user_email=old, name="mine", payload_json="{}",
                               created_at="2026-11-20 10:00", plan_json="{}",
                               **main._owned(admin.id))
    db.add(trip)
    db.commit()
    h = change.sign_in(old)
    code = change.to_new_stage(h, old, new)
    reason = stage(db, new)                       # after the codes went out
    r = change.confirm(h, new, code)
    assert r.status_code == 409, r.text
    assert r.json() == GENERIC
    db.expire_all()
    assert db.query(main.User).get(admin.id).email == old, "no partial rename"
    assert db.query(main.SavedItinerary).get(trip.id).user_email == old
    assert _opens_admin_api(h), "no session was ended"
    assert any(reason in (d or "") for d in _held_rows(db, new))


def test_confirm_losing_the_race_at_the_write_is_a_generic_409(db, change, monkeypatch):
    """Every check passed, then the unique index refused the address."""
    old, new = _addr("cf-race-old"), _addr("cf-race")
    admin = _user(db, old, role="Admin")
    h = change.sign_in(old)
    code = change.to_new_stage(h, old, new)
    _user(db, new)
    monkeypatch.setattr(main, "_address_taken", lambda db, email, user_id: False)
    monkeypatch.setattr(main, "_address_blockers", lambda db, a, acquirer_id=None: [])
    r = change.confirm(h, new, code)
    assert r.status_code == 409, r.text
    assert r.json() == GENERIC
    db.expire_all()
    assert db.query(main.User).get(admin.id).email == old
    assert _opens_admin_api(h)
    assert any("integrity" in (d or "") for d in _held_rows(db, new))


def test_a_wrong_code_at_confirm_is_still_a_400(db, change):
    """Never 401 (the panel signs out on it) and never 409 (it is a typo)."""
    old, new = _addr("cf-typo-old"), _addr("cf-typo")
    _user(db, old, role="Admin")
    h = change.sign_in(old)
    code = change.to_new_stage(h, old, new)
    wrong = "000000" if code != "000000" else "111111"
    assert change.confirm(h, new, wrong).status_code == 400
    assert _opens_admin_api(h)


def test_a_malformed_new_address_at_start_is_still_a_400(db, change):
    old = _addr("st-bad")
    _user(db, old, role="Admin")
    assert change.start(change.sign_in(old), "no-at-sign").status_code == 400
