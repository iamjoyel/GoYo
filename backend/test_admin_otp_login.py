"""An admin signs in with the emailed code and nothing else.

Security audit 2026-10-31, finding 4. POST /api/auth/login took an email and a
password for any account, an Admin's included, and answered with a session token that
opens the whole back office (users, coins, content, safety evidence). The emailed
6-digit code was only an alternative, not a second factor, so the admin account was
as strong as the weakest password anyone ever set on it -- and the seeded one was
"admin". Now the password route refuses the Admin role outright, and the code
(request-code / verify-code) is the only way in.

What must still hold: ordinary accounts keep their password sign-in, and the code
flow still ends in a token that opens the admin API. The refusal must look exactly
like a wrong password, or this route would tell a stranger which addresses are
admins.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import re
import sys
from datetime import datetime, timedelta

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_admin_otp_login.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

ADMIN = "owner@example.com"
ADMIN_PW = "a-long-admin-password"
TRAVELLER = "traveller@example.com"
TRAVELLER_PW = "traveller-pw"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _clean():
    # /api/auth/* is capped at 15 a minute per IP and the limiter is process-wide.
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()
    main._TOKEN_VERSIONS.clear()
    # By name, so the file still loads (and fails on behaviour) before it exists.
    getattr(main, "_CODE_FAILURES", {}).clear()
    db = main.SessionLocal()
    db.query(main.User).delete()
    db.query(main.LoginCode).delete()
    db.query(main.AuditLog).filter(main.AuditLog.action.in_(
        ("admin_password_login_refused", "admin_login", "admin_login_failed",
         "admin_code_requested",
         "admin_code_refused"))).delete(synchronize_session=False)
    db.commit()
    db.close()
    yield
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()


def _user(email, name, role, password):
    db = main.SessionLocal()
    try:
        db.add(main.User(user_name=name, email=email,
                         password=main.get_password_hash(password), role=role,
                         status="Active", joined="2026-01-01"))
        db.commit()
    finally:
        db.close()


def _login(email, password):
    return client.post("/api/auth/login",
                       json={"email": email, "password": password})


def _audit_rows(action, actor):
    db = main.SessionLocal()
    try:
        return (db.query(main.AuditLog)
                .filter(main.AuditLog.action == action,
                        main.AuditLog.actor == actor).all())
    finally:
        db.close()


# -- the password route is closed to admins ----------------------------------

def test_an_admin_cannot_sign_in_with_a_password():
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    r = _login(ADMIN, ADMIN_PW)                 # the RIGHT password
    assert r.status_code == 401, r.text
    assert "token" not in r.text


def test_the_refusal_is_exactly_a_wrong_passwords_answer():
    # If the three answers differed, this route would say which addresses are admins.
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    _user(TRAVELLER, "traveller", "User", TRAVELLER_PW)
    admin = _login(ADMIN, ADMIN_PW)
    wrong = _login(TRAVELLER, "not-the-password")
    nobody = _login("nobody@example.com", "whatever")
    assert admin.status_code == wrong.status_code == nobody.status_code == 401
    assert admin.json() == wrong.json() == nobody.json()


def test_a_refused_admin_password_attempt_is_audited():
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    _login(ADMIN, ADMIN_PW)
    rows = _audit_rows("admin_password_login_refused", ADMIN)
    assert len(rows) == 1 and rows[0].severity == "warning"


def test_admin_password_attempts_count_toward_the_lockout():
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    for _ in range(main._LOGIN_MAX_FAILURES):
        assert _login(ADMIN, ADMIN_PW).status_code == 401
    assert _login(ADMIN, ADMIN_PW).status_code == 429


def test_ordinary_users_still_sign_in_with_a_password():
    _user(TRAVELLER, "traveller", "User", TRAVELLER_PW)
    r = _login(TRAVELLER, TRAVELLER_PW)
    assert r.status_code == 200, r.text
    assert r.json()["token"]


# -- the security panel still sees a failed admin sign-in ---------------------

def test_the_failed_admin_login_tile_counts_every_way_a_sign_in_can_fail(monkeypatch):
    # The tile counted only the password route's 'admin_login_failed', which that
    # route no longer writes for admins: with the code as the only way in, it would
    # have read 0 while someone guessed codes.
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    headers = {"Authorization": "Bearer "
               + main.create_session_token(ADMIN, amr="otp")}
    monkeypatch.setattr(main, "send_email",
                        lambda to, subject, html, sender=None: True)

    def tile():
        r = client.get("/api/admin/analytics", headers=headers)
        assert r.status_code == 200, r.text
        return r.json()["security"]["admin_login_failed_24h"]

    before = tile()
    assert _login(ADMIN, ADMIN_PW).status_code == 401        # refused password
    client.post("/api/auth/request-code", json={"email": ADMIN})
    wrong = client.post("/api/auth/verify-code",
                        json={"email": ADMIN, "code": "not-a-code"})
    assert wrong.status_code == 401                          # wrong code
    assert tile() == before + 2


# -- the emailed code is the way in ------------------------------------------

def test_an_admin_can_sign_in_with_the_emailed_code(monkeypatch):
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    sent = []
    # Capture the mail instead of sending it.
    monkeypatch.setattr(main, "send_email",
                        lambda to, subject, html, sender=None:
                        sent.append((to, html)) or True)
    assert client.post("/api/auth/request-code",
                       json={"email": ADMIN}).status_code == 200
    assert sent and sent[0][0] == ADMIN
    code = re.search(r">(\d{6})</p>", sent[0][1]).group(1)

    r = client.post("/api/auth/verify-code", json={"email": ADMIN, "code": code})
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["role"] == "Admin" and body["token"]
    # ...and that token is what opens the admin API.
    stats = client.get("/api/admin/stats",
                       headers={"Authorization": f"Bearer {body['token']}"})
    assert stats.status_code == 200, stats.text
    assert len(_audit_rows("admin_login", ADMIN)) == 1


# -- the admin API takes only a session the emailed code produced -------------
#
# Audit 2026-10-31, finding 4, second half. Closing the password route left another
# way to an admin token: Google or Apple sign-in on an Admin-role account mints a
# session, and the admin gate accepted any session whose account was an Active Admin.
# A session now records HOW it signed in (`amr`, RFC 8176; "otp" is the emailed
# code), only that kind opens /api/admin, and every re-issue of a session carries
# the claim across without ever granting it.

def _bearer(token):
    return {"Authorization": f"Bearer {token}"}


def _plain_admin_token():
    """What Google/Apple sign-in on an Admin-role account holds, or a dashboard
    session from before this rule: a valid session for an Admin, minted without the
    emailed code."""
    return main.create_session_token(ADMIN)


def _mail(monkeypatch):
    sent = []
    monkeypatch.setattr(main, "send_email",
                        lambda to, subject, html, sender=None:
                        sent.append((to, html)) or True)
    return sent


def _sign_in_with_code(monkeypatch):
    sent = _mail(monkeypatch)
    assert client.post("/api/auth/request-code",
                       json={"email": ADMIN}).status_code == 200
    code = re.search(r">(\d{6})</p>", sent[-1][1]).group(1)
    r = client.post("/api/auth/verify-code", json={"email": ADMIN, "code": code})
    assert r.status_code == 200, r.text
    return r.json()["token"]


def _opens_admin_api(token):
    return client.get("/api/admin/stats", headers=_bearer(token)).status_code == 200


def test_an_admin_token_not_minted_by_the_code_does_not_open_the_admin_api():
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    r = client.get("/api/admin/stats", headers=_bearer(_plain_admin_token()))
    assert r.status_code == 401, r.text
    denied = _audit_rows("admin_auth_denied", ADMIN)
    assert denied and "emailed code" in (denied[-1].detail or "")


def test_that_same_token_still_works_for_the_app():
    # The owner's admin account is also a traveller account in the app.
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    r = client.get(f"/api/app/user/{ADMIN}/travel-prefs",
                   headers=_bearer(_plain_admin_token()))
    assert r.status_code == 200, r.text


def test_google_sign_in_on_an_admin_account_does_not_open_the_admin_api():
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    db = main.SessionLocal()
    try:
        result = main._oauth_result(db, "google", ADMIN, None, None)
    finally:
        db.close()
    assert result.status == "ok"
    assert not _opens_admin_api(result.session_token)
    # ...and it is still a perfectly good app session.
    assert client.get(f"/api/app/user/{ADMIN}/travel-prefs",
                      headers=_bearer(result.session_token)).status_code == 200


def test_refresh_does_not_renew_a_code_session_and_cannot_upgrade_another(monkeypatch):
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    code_token = _sign_in_with_code(monkeypatch)
    # Audit finding 19: an admin's code session ends on schedule and is renewed by
    # signing in again (test_session_limits.py), so refresh refuses it.
    assert client.post("/api/auth/refresh",
                       headers=_bearer(code_token)).status_code == 401
    plain = client.post("/api/auth/refresh",
                        headers=_bearer(_plain_admin_token()))
    assert plain.status_code == 200, plain.text
    assert not _opens_admin_api(plain.json()["token"])


def test_logout_reissue_keeps_a_code_session_and_cannot_upgrade_another(monkeypatch):
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    code_token = _sign_in_with_code(monkeypatch)
    again = client.post("/api/auth/logout", headers=_bearer(code_token),
                        json={"reissue": True})
    assert again.status_code == 200, again.text
    assert _opens_admin_api(again.json()["token"])
    # The logout bumped the account's token version; mint a plain session at it.
    db = main.SessionLocal()
    try:
        version = (db.query(main.User).filter(main.User.email == ADMIN)
                   .one().token_version)
    finally:
        db.close()
    plain = client.post("/api/auth/logout", headers=_bearer(
        main.create_session_token(ADMIN, version)), json={"reissue": True})
    assert plain.status_code == 200, plain.text
    assert not _opens_admin_api(plain.json()["token"])


def test_changing_the_password_keeps_the_session_on_the_admin_api(monkeypatch):
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    code_token = _sign_in_with_code(monkeypatch)
    r = client.post("/api/auth/reset-password", headers=_bearer(code_token),
                    json={"email": ADMIN, "current_password": ADMIN_PW,
                          "new_password": "another-long-password"})
    assert r.status_code == 200, r.text
    assert _opens_admin_api(r.json()["token"])


def test_the_one_call_login_email_change_is_gone(monkeypatch):
    # It switched the address on the session alone. The two-mailbox flow that
    # replaced it lives in test_admin_email_change.py.
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    code_token = _sign_in_with_code(monkeypatch)
    r = client.put("/api/admin/login-email", headers=_bearer(code_token),
                   json={"new_email": "renamed.owner@example.com"})
    assert r.status_code in (404, 405), r.text
    assert _opens_admin_api(code_token)


# -- the attempt cap holds -----------------------------------------------------
#
# Audit finding 8. The count of wrong codes lived on the code row, and the row was
# deleted when its five guesses ran out, so the "20 wrong guesses across resends"
# cap and the 60 s resend cooldown both restarted every cycle: five guesses per
# code, unlimited codes, against the only way into the back office. A resend also
# carried the old count into the new row, so after three typos the new code had two
# guesses left. Wrong codes are now counted per address over an hour, apart from
# the row, and each code gets its own five.

@pytest.fixture
def fast_codes(monkeypatch):
    """The cap does not depend on bcrypt's cost, and one cycle is a hash plus six
    verifications. Cheap stand-ins keep these tests to a second or two instead of
    adding half a minute to every CI run."""
    monkeypatch.setattr(main, "get_password_hash", lambda s: "h:" + s)
    monkeypatch.setattr(main, "verify_password",
                        lambda plain, hashed: hashed == "h:" + plain)


def _plant_code(code):
    """A live code the test knows, replacing whatever was issued."""
    now = datetime.utcnow()
    db = main.SessionLocal()
    try:
        db.query(main.LoginCode).filter(main.LoginCode.email == ADMIN).delete()
        db.add(main.LoginCode(
            email=ADMIN, code_hash=main.get_password_hash(code),
            expires_at=(now + timedelta(minutes=10)).isoformat(), attempts=0,
            created_at=now.isoformat(), purpose="admin"))
        db.commit()
    finally:
        db.close()


def _burn_a_code(sent):
    """Ask for a code, spend its five guesses, then one more, which retires it."""
    main.AccessGuardMiddleware._auth_hits.clear()   # the per-IP cap is not under test
    issued = len(sent)
    client.post("/api/auth/request-code", json={"email": ADMIN})
    assert len(sent) == issued + 1, "no code was issued"
    for _ in range(main.LOGIN_CODE_MAX_ATTEMPTS + 1):
        client.post("/api/auth/verify-code",
                    json={"email": ADMIN, "code": "not-a-code"})


def test_twenty_wrong_codes_lock_the_address_across_fresh_codes(monkeypatch, fast_codes):
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    sent = _mail(monkeypatch)
    cycles = (getattr(main, "_CODE_MAX_FAILURES", 20)
              // main.LOGIN_CODE_MAX_ATTEMPTS)
    for _ in range(cycles):
        _burn_a_code(sent)
    main.AccessGuardMiddleware._auth_hits.clear()
    issued = len(sent)
    # Locked: no further code is mailed (and nothing says so)...
    assert client.post("/api/auth/request-code",
                       json={"email": ADMIN}).status_code == 200
    assert len(sent) == issued
    # ...and even the right code is refused.
    _plant_code("123456")
    r = client.post("/api/auth/verify-code",
                    json={"email": ADMIN, "code": "123456"})
    assert r.status_code == 401, r.text
    assert len(_audit_rows("admin_code_locked", ADMIN)) == 1


def test_a_successful_sign_in_clears_the_count(monkeypatch, fast_codes):
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    sent = _mail(monkeypatch)
    _burn_a_code(sent)
    assert getattr(main, "_CODE_FAILURES", {}).get(ADMIN)
    _plant_code("123456")
    r = client.post("/api/auth/verify-code",
                    json={"email": ADMIN, "code": "123456"})
    assert r.status_code == 200, r.text
    assert ADMIN not in main._CODE_FAILURES


def test_the_lock_ends_when_the_window_does(monkeypatch, fast_codes):
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    sent = _mail(monkeypatch)
    for _ in range(main._CODE_MAX_FAILURES // main.LOGIN_CODE_MAX_ATTEMPTS):
        _burn_a_code(sent)
    # An hour and a bit later: the failures have aged out AND the last code row (kept
    # while the address was locked) is old enough that the resend cooldown is over.
    main._CODE_FAILURES[ADMIN] = [t - 3700 for t in main._CODE_FAILURES[ADMIN]]
    db = main.SessionLocal()
    try:
        db.query(main.LoginCode).update(
            {"created_at": (datetime.utcnow() - timedelta(hours=2)).isoformat()})
        db.commit()
    finally:
        db.close()
    main.AccessGuardMiddleware._auth_hits.clear()
    issued = len(sent)
    client.post("/api/auth/request-code", json={"email": ADMIN})
    assert len(sent) == issued + 1


def test_a_few_typos_never_lock_the_owner_out(monkeypatch, fast_codes):
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    sent = _mail(monkeypatch)
    client.post("/api/auth/request-code", json={"email": ADMIN})
    code = re.search(r">(\d{6})</p>", sent[-1][1]).group(1)
    for _ in range(3):
        client.post("/api/auth/verify-code",
                    json={"email": ADMIN, "code": "not-a-code"})
    r = client.post("/api/auth/verify-code", json={"email": ADMIN, "code": code})
    assert r.status_code == 200, r.text


def test_locking_one_address_leaves_another_admin_alone(monkeypatch, fast_codes):
    other = "second.owner@example.com"
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    _user(other, "second_admin", "Admin", ADMIN_PW)
    sent = _mail(monkeypatch)
    for _ in range(main._CODE_MAX_FAILURES // main.LOGIN_CODE_MAX_ATTEMPTS):
        _burn_a_code(sent)                          # ADMIN is now locked
    main.AccessGuardMiddleware._auth_hits.clear()
    issued = len(sent)
    client.post("/api/auth/request-code", json={"email": other})
    assert len(sent) == issued + 1 and sent[-1][0] == other


def test_a_resend_gives_the_new_code_its_own_five_guesses(monkeypatch, fast_codes):
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    sent = _mail(monkeypatch)
    client.post("/api/auth/request-code", json={"email": ADMIN})
    for _ in range(3):
        client.post("/api/auth/verify-code",
                    json={"email": ADMIN, "code": "not-a-code"})
    # Past the 60 s resend cooldown.
    db = main.SessionLocal()
    try:
        db.query(main.LoginCode).update(
            {"created_at": (datetime.utcnow() - timedelta(minutes=2)).isoformat()})
        db.commit()
    finally:
        db.close()
    client.post("/api/auth/request-code", json={"email": ADMIN})
    assert len(sent) == 2, "the resend was not issued"
    code = re.search(r">(\d{6})</p>", sent[-1][1]).group(1)
    for _ in range(4):
        client.post("/api/auth/verify-code",
                    json={"email": ADMIN, "code": "not-a-code"})
    # Four wrong guesses on the NEW code leaves it one; the old count must not carry.
    r = client.post("/api/auth/verify-code", json={"email": ADMIN, "code": code})
    assert r.status_code == 200, r.text


# -- the issuer asks for exactly what the gate asks for ----------------------
#
# Audit 2026-11-07, A9. AccessGuardMiddleware wants an Active Admin; both
# halves of the code door stopped at `!= "Suspended"`. A Pending admin was
# therefore mailed a code, allowed to exchange it, handed a real session
# token -- and then refused by the gate on every single request, which reads
# as a broken panel rather than an account nobody has activated yet.


def _set_status(email, status):
    db = main.SessionLocal()
    try:
        db.query(main.User).filter(main.User.email == email).update(
            {main.User.status: status}, synchronize_session=False)
        db.commit()
    finally:
        db.close()


@pytest.mark.parametrize("status", ["Pending", "Suspended", "Deleted"])
def test_only_an_active_admin_is_sent_a_code(monkeypatch, status):
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    _set_status(ADMIN, status)
    sent = _mail(monkeypatch)
    r = client.post("/api/auth/request-code", json={"email": ADMIN})
    # Still the same generic answer: this route never says who can sign in.
    assert r.status_code == 200, r.text
    assert "on its way" in r.json()["message"]
    assert sent == [], f"a {status} admin was mailed a sign-in code"


@pytest.mark.parametrize("status", ["Pending", "Suspended", "Deleted"])
def test_only_an_active_admin_can_exchange_a_code(monkeypatch, status):
    """The code is issued while the account is Active, then it changes."""
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    sent = _mail(monkeypatch)
    assert client.post("/api/auth/request-code",
                       json={"email": ADMIN}).status_code == 200
    code = re.search(r">(\d{6})</p>", sent[-1][1]).group(1)
    _set_status(ADMIN, status)

    r = client.post("/api/auth/verify-code",
                    json={"email": ADMIN, "code": code})
    assert r.status_code == 401, r.text
    # Word for word a wrong code's answer: this route must not report status.
    assert r.json() == {"detail": "Invalid or expired code"}


def test_a_pending_admin_is_never_handed_a_token(monkeypatch):
    """The whole point of A9: no status the issuer accepts and the gate won't."""
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    sent = _mail(monkeypatch)
    client.post("/api/auth/request-code", json={"email": ADMIN})
    code = re.search(r">(\d{6})</p>", sent[-1][1]).group(1)
    _set_status(ADMIN, "Pending")
    r = client.post("/api/auth/verify-code",
                    json={"email": ADMIN, "code": code})
    assert "token" not in r.json()
    # And the gate would have refused that token anyway -- which is the
    # 401-on-every-page the old behaviour produced.
    assert not _opens_admin_api(main.create_session_token(ADMIN, amr="otp"))


def test_the_silent_refusal_says_why_in_the_audit_trail(monkeypatch):
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    sent = _mail(monkeypatch)
    client.post("/api/auth/request-code", json={"email": ADMIN})
    code = re.search(r">(\d{6})</p>", sent[-1][1]).group(1)
    _set_status(ADMIN, "Pending")
    client.post("/api/auth/verify-code", json={"email": ADMIN, "code": code})
    rows = _audit_rows("admin_code_refused", ADMIN)
    assert len(rows) == 1, "the one record that explains an otherwise mute 401"
    assert "Pending" in (rows[0].detail or "")
    assert rows[0].severity == "warning"


def test_a_code_for_an_address_with_no_account_leaves_no_row(monkeypatch):
    """The row is for an admin who cannot sign in, not for every probe."""
    _user(ADMIN, "owner_admin", "Admin", ADMIN_PW)
    sent = _mail(monkeypatch)
    client.post("/api/auth/request-code", json={"email": ADMIN})
    code = re.search(r">(\d{6})</p>", sent[-1][1]).group(1)
    db = main.SessionLocal()
    try:
        db.query(main.User).filter(main.User.email == ADMIN).delete()
        db.commit()
    finally:
        db.close()
    r = client.post("/api/auth/verify-code",
                    json={"email": ADMIN, "code": code})
    assert r.status_code == 401
    assert _audit_rows("admin_code_refused", ADMIN) == []
