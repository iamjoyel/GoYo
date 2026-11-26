"""Changing an admin's login email needs both mailboxes, never a session alone.

Owner's security report, 2026-11-20. PUT /api/admin/login-email switched the address
sign-in codes go to the moment any code-signed dashboard session asked, and handed
back a token for the new address. Nobody had to prove they held either mailbox, so a
few minutes with somebody's admin session (an unlocked laptop, a token lifted from
localStorage) was enough to move the login to a mailbox of your own and keep admin
access after the stolen 12-hour session ended -- while the owner's own login quietly
stopped receiving codes.

The change is now three steps: start (a code to the CURRENT address), prove that
mailbox (a second code to the NEW address), prove the new one. Only the last step
writes, and it ends every session of the account and returns no token, so the admin
signs in again at the new address. The old address keeps working until then.

Wrong codes here are 400, never 401: the panel signs itself out on any 401 from
/api/admin/*, and a typo must not end the session.

Same DB hazard as test_app_security.py: import `main` only after GOYO_DATABASE_URL
points at a scratch file.
"""
import os
import re
import sys
from datetime import datetime, timedelta

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_admin_email_change.db")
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
# The real hashing, kept before the autouse fixture swaps in cheap stand-ins.
_REAL_HASH = main.get_password_hash
_REAL_VERIFY = main.verify_password

ADMIN = "owner@example.com"
OTHER_ADMIN = "second.admin@example.com"
TRAVELLER = "traveller@example.com"
NEW = "moved.owner@example.com"
UNAVAILABLE = "This email can't be used for an account yet. Contact support."

START = "/api/admin/login-email/start"
VERIFY_CURRENT = "/api/admin/login-email/verify-current"
CONFIRM = "/api/admin/login-email/confirm"

# By name, so the file loads (and fails on behaviour) before the model exists.
_CHANGE_MODEL = lambda: getattr(main, "AdminEmailChange", None)  # noqa: E731
# Read at import, before any fixture patches it: the value main.py ships with.
_SHIPPED_RENAME_FLAG = getattr(main, "ADMIN_EMAIL_RENAME_ENABLED", None)
RENAME_OFF = "Changing the login email is temporarily unavailable"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _reset_db():
    db = main.SessionLocal()
    try:
        db.query(main.User).delete()
        db.query(main.LoginCode).delete()
        if _CHANGE_MODEL() is not None:
            db.query(_CHANGE_MODEL()).delete()
        db.query(main.AuditLog).delete()
        db.commit()
    finally:
        db.close()


@pytest.fixture(autouse=True)
def _clean(monkeypatch):
    # /api/auth/* is capped per IP and the limiter is process-wide.
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()
    main._TOKEN_VERSIONS.clear()
    main._CODE_FAILURES.clear()
    # bcrypt's cost has nothing to do with any of this, and each test hashes a
    # handful of codes; cheap stand-ins keep the file to a few seconds.
    monkeypatch.setattr(main, "get_password_hash", lambda s: "h:" + s)
    monkeypatch.setattr(main, "verify_password",
                        lambda plain, hashed: hashed == "h:" + plain)
    # Several sign-ins and starts per test; the cooldown has its own test.
    monkeypatch.setattr(main, "LOGIN_CODE_COOLDOWN_S", 0)
    # The rename itself is switched off until other tables follow the address
    # (see test_the_rename_is_switched_off_*). Everything else here tests the
    # flow it guards, so it runs with the switch on. raising=False so the file
    # still loads, and fails on behaviour, before the flag exists.
    monkeypatch.setattr(main, "ADMIN_EMAIL_RENAME_ENABLED", True, raising=False)
    # The account-ID cutover gate is database-wide; test_account_ownership tests it.
    monkeypatch.setattr(main, "account_cutover_status",
                        lambda db: {"ok": True, "checks": {}}, raising=False)
    # These tests rename the same two fixed addresses in CI's one shared
    # database, and each successful rename really moves rows other files left
    # under ADMIN (support assignments, ...) onto NEW -- which the next rename
    # onto NEW then rightly refuses as leftovers. That refusal is tested in
    # test_account_ownership; here it would only couple these tests to the order.
    # Another account holding the address is still seen: start checks it here.
    monkeypatch.setattr(main, "_address_blockers",
                        lambda db, a, acquirer_id=None:
                        ["held"] if main._address_taken(db, a, acquirer_id) else [],
                        raising=False)
    _reset_db()
    _user(ADMIN, "owner_admin", "Admin")
    yield
    main.AccessGuardMiddleware._auth_hits.clear()
    main._LOGIN_FAILURES.clear()
    main._CODE_FAILURES.clear()


@pytest.fixture
def mail(monkeypatch):
    sent = []
    monkeypatch.setattr(main, "send_email",
                        lambda to, subject, html, sender=None:
                        sent.append((to, subject, html)) or True)
    return sent


# -- helpers --------------------------------------------------------------------

def _user(email, name, role):
    db = main.SessionLocal()
    try:
        db.add(main.User(user_name=name, email=email,
                         password=main.get_password_hash("unused-password"),
                         role=role, status="Active", joined="2026-01-01"))
        db.commit()
    finally:
        db.close()


def _bearer(token):
    return {"Authorization": f"Bearer {token}"}


def _code_in(html):
    found = re.search(r">(\d{6})</p>", html)
    return found.group(1) if found else None


def _last_code_to(mail, address):
    for to, _subject, html in reversed(mail):
        if to == address and _code_in(html):
            return _code_in(html)
    raise AssertionError(f"no code was mailed to {address}")


def _mail_to(mail, address):
    return [m for m in mail if m[0] == address]


def _sign_in(mail, email=ADMIN):
    assert client.post("/api/auth/request-code",
                       json={"email": email}).status_code == 200
    r = client.post("/api/auth/verify-code",
                    json={"email": email, "code": _last_code_to(mail, email)})
    assert r.status_code == 200, r.text
    return r.json()["token"]


def _opens_admin_api(token):
    return client.get("/api/admin/stats", headers=_bearer(token)).status_code == 200


def _start(token, new=NEW):
    return client.post(START, headers=_bearer(token), json={"new_email": new})


def _verify_current(token, code, new=NEW):
    return client.post(VERIFY_CURRENT, headers=_bearer(token),
                       json={"new_email": new, "code": code})


def _confirm(token, code, new=NEW):
    return client.post(CONFIRM, headers=_bearer(token),
                       json={"new_email": new, "code": code})


def _to_new_stage(mail, token, new=NEW, old=ADMIN):
    """Start a change and prove the current mailbox. Returns the code mailed to
    the new address."""
    assert _start(token, new).status_code == 200
    r = _verify_current(token, _last_code_to(mail, old), new)
    assert r.status_code == 200, r.text
    return _last_code_to(mail, new)


def _exists(email):
    db = main.SessionLocal()
    try:
        return db.query(main.User).filter(main.User.email == email).first() is not None
    finally:
        db.close()


def _expire_pending():
    db = main.SessionLocal()
    try:
        for row in db.query(_CHANGE_MODEL()).all():
            row.expires_at = (datetime.utcnow() - timedelta(minutes=1)).isoformat()
        db.commit()
    finally:
        db.close()


def _audit_rows(action):
    db = main.SessionLocal()
    try:
        return db.query(main.AuditLog).filter(main.AuditLog.action == action).all()
    finally:
        db.close()


# -- starting a change ------------------------------------------------------------

def test_starting_mails_a_code_to_the_current_address_and_changes_nothing(mail):
    token = _sign_in(mail)
    r = _start(token)
    assert r.status_code == 200, r.text
    assert "token" not in r.json()

    to_current = _mail_to(mail, ADMIN)[-1]
    assert _code_in(to_current[2]), "the current mailbox must get a code"
    assert NEW in to_current[2], "the mail must say which address was asked for"
    assert not _mail_to(mail, NEW), "nothing goes to the new address yet"
    assert _exists(ADMIN) and not _exists(NEW)
    assert _opens_admin_api(token)


def test_the_current_address_keeps_signing_in_while_a_change_is_pending(mail):
    token = _sign_in(mail)
    _to_new_stage(mail, token)
    # The pending change moves nothing: the owner can still sign in at the old one.
    assert _opens_admin_api(_sign_in(mail, ADMIN))
    assert not _exists(NEW)


@pytest.mark.parametrize("bad", ["", "no-at-sign", "a@b", "x@nodot"])
def test_an_invalid_address_is_refused(mail, bad):
    token = _sign_in(mail)
    assert _start(token, bad).status_code == 400
    assert len(_mail_to(mail, ADMIN)) == 1     # only the sign-in code


def test_the_current_address_is_refused_as_the_new_one(mail):
    token = _sign_in(mail)
    assert _start(token, ADMIN.upper()).status_code == 400


def test_an_address_already_in_use_is_refused_without_saying_whose(mail):
    _user(TRAVELLER, "a_traveller", "User")
    _user(OTHER_ADMIN, "second_admin", "Admin")
    token = _sign_in(mail)
    traveller = _start(token, TRAVELLER)
    admin = _start(token, OTHER_ADMIN)
    assert traveller.status_code == admin.status_code == 409
    assert traveller.json() == admin.json() == {"detail": UNAVAILABLE}
    assert not _mail_to(mail, TRAVELLER) and not _mail_to(mail, OTHER_ADMIN)
    assert len(_mail_to(mail, ADMIN)) == 1, "no code is mailed for a refused address"


def test_starting_again_within_the_cooldown_is_refused(mail, monkeypatch):
    token = _sign_in(mail)
    monkeypatch.setattr(main, "LOGIN_CODE_COOLDOWN_S", 60)
    assert _start(token).status_code == 200
    again = _start(token, "another@example.com")
    assert again.status_code == 429
    assert len(_mail_to(mail, ADMIN)) == 2     # sign-in code + the first start


# -- a stolen session alone ---------------------------------------------------------

def test_a_dashboard_session_alone_cannot_complete_the_change(mail):
    """Somebody holds the token and nothing else. Every door they can reach without
    the owner's mailbox stays shut, and the session itself stays the owner's."""
    stolen = _sign_in(mail)
    assert _start(stolen).status_code == 200     # the code goes to the OWNER

    # The route that used to do it in one call no longer exists.
    put = client.put("/api/admin/login-email", headers=_bearer(stolen),
                     json={"new_email": NEW})
    assert put.status_code in (404, 405), put.text

    # Skipping the current-mailbox step, and guessing at either step.
    for guess in ("000000", "123456"):
        assert _confirm(stolen, guess).status_code == 400
        assert _verify_current(stolen, guess).status_code == 400

    assert _exists(ADMIN) and not _exists(NEW)
    assert not _mail_to(mail, NEW), "no code may reach the new mailbox"
    assert _opens_admin_api(stolen), "a wrong code must not sign the tab out"


def test_the_current_mailbox_code_cannot_stand_in_for_the_new_one(mail):
    token = _sign_in(mail)
    assert _start(token).status_code == 200
    current_code = _last_code_to(mail, ADMIN)
    assert _confirm(token, current_code).status_code == 400
    assert not _exists(NEW)
    # Once it HAS moved on to the new address, the old code still cannot finish it.
    assert _verify_current(token, current_code).status_code == 200
    assert _confirm(token, current_code).status_code == 400
    assert not _exists(NEW)


# -- wrong, reused, expired codes -----------------------------------------------------

def test_a_wrong_code_is_a_400_and_the_right_one_still_works(mail):
    token = _sign_in(mail)
    assert _start(token).status_code == 200
    r = _verify_current(token, "999999")
    assert r.status_code == 400
    assert _opens_admin_api(token)
    assert _verify_current(token, _last_code_to(mail, ADMIN)).status_code == 200
    assert _audit_rows("admin_email_change_failed")


def test_five_wrong_codes_burn_the_change(mail):
    token = _sign_in(mail)
    assert _start(token).status_code == 200
    right = _last_code_to(mail, ADMIN)
    for _ in range(main.LOGIN_CODE_MAX_ATTEMPTS):
        assert _verify_current(token, "999999").status_code == 400
    assert _verify_current(token, right).status_code == 400
    assert not _mail_to(mail, NEW)


def test_five_wrong_new_mailbox_codes_burn_the_change(mail):
    token = _sign_in(mail)
    right = _to_new_stage(mail, token)
    for _ in range(main.LOGIN_CODE_MAX_ATTEMPTS):
        assert _confirm(token, "999999").status_code == 400
    assert _confirm(token, right).status_code == 400
    assert not _exists(NEW)


def test_a_used_current_mailbox_code_cannot_be_used_again(mail):
    token = _sign_in(mail)
    assert _start(token).status_code == 200
    code = _last_code_to(mail, ADMIN)
    assert _verify_current(token, code).status_code == 200
    assert _verify_current(token, code).status_code == 400
    assert len(_mail_to(mail, NEW)) == 1, "a replay must not mail the new address again"


def test_a_used_new_mailbox_code_cannot_be_used_again(mail):
    token = _sign_in(mail)
    code = _to_new_stage(mail, token)
    assert _confirm(token, code).status_code == 200
    fresh = _sign_in(mail, NEW)
    assert _confirm(fresh, code).status_code == 400


def test_an_expired_current_mailbox_code_is_refused(mail):
    token = _sign_in(mail)
    assert _start(token).status_code == 200
    _expire_pending()
    assert _verify_current(token, _last_code_to(mail, ADMIN)).status_code == 400
    assert not _mail_to(mail, NEW)


def test_an_expired_new_mailbox_code_is_refused(mail):
    token = _sign_in(mail)
    code = _to_new_stage(mail, token)
    _expire_pending()
    assert _confirm(token, code).status_code == 400
    assert not _exists(NEW)


def test_wrong_codes_lock_the_change_for_the_hour(mail, monkeypatch):
    """The login flow's hour-long lock, on its own key: restarting does not buy
    fresh guesses, and the owner's sign-in is not locked by guesses made here."""
    monkeypatch.setattr(main, "_CODE_MAX_FAILURES", 3)
    token = _sign_in(mail)
    for _ in range(3):
        assert _start(token).status_code == 200
        assert _verify_current(token, "999999").status_code == 400
    assert _start(token).status_code == 429
    assert _audit_rows("admin_email_change_locked")
    assert _opens_admin_api(_sign_in(mail, ADMIN)), "the login itself is not locked"


# -- codes are bound to their change -------------------------------------------------------

def test_a_code_for_one_change_cannot_confirm_another(mail):
    token = _sign_in(mail)
    assert _start(token, "first@example.com").status_code == 200
    code_a = _last_code_to(mail, ADMIN)
    assert _start(token, "second@example.com").status_code == 200
    code_b = _last_code_to(mail, ADMIN)

    # A's code against B, A's code against A (replaced by B), B's code named as A.
    assert _verify_current(token, code_a, "second@example.com").status_code == 400
    assert _verify_current(token, code_a, "first@example.com").status_code == 400
    assert _verify_current(token, code_b, "first@example.com").status_code == 400
    assert not _mail_to(mail, "first@example.com")
    assert _verify_current(token, code_b, "second@example.com").status_code == 200


def test_a_new_mailbox_code_cannot_confirm_a_different_address(mail):
    token = _sign_in(mail)
    code = _to_new_stage(mail, token, "first@example.com")
    assert _confirm(token, code, "second@example.com").status_code == 400
    assert not _exists("second@example.com") and not _exists("first@example.com")


def test_one_admins_code_cannot_complete_another_admins_change(mail):
    _user(OTHER_ADMIN, "second_admin", "Admin")
    owner = _sign_in(mail, ADMIN)
    other = _sign_in(mail, OTHER_ADMIN)
    assert _start(owner, NEW).status_code == 200
    owner_current = _last_code_to(mail, ADMIN)
    assert _start(other, NEW).status_code == 200
    other_current = _last_code_to(mail, OTHER_ADMIN)

    # Same target address, unused codes: the owner's still cannot move the other's.
    assert _verify_current(other, owner_current).status_code == 400
    assert _verify_current(owner, owner_current).status_code == 200
    owner_new = _last_code_to(mail, NEW)
    assert _verify_current(other, other_current).status_code == 200
    assert _confirm(other, owner_new).status_code == 400
    assert _exists(ADMIN) and _exists(OTHER_ADMIN) and not _exists(NEW)


def test_an_address_taken_during_the_change_is_refused_at_the_end(mail):
    token = _sign_in(mail)
    code = _to_new_stage(mail, token)
    _user(NEW, "squatter", "User")
    r = _confirm(token, code)
    assert r.status_code == 409 and r.json() == {"detail": UNAVAILABLE}
    assert _exists(ADMIN)
    assert _opens_admin_api(token), "nothing was changed, so nothing was revoked"


# -- success ----------------------------------------------------------------------------

# -- the rename is switched off for now ---------------------------------------------------
#
# Owner decision 2026-11-21. A rename moves users.email and the login codes, but
# trips, the wallet, Connect data and the rest stay keyed to the old address, and
# an account that later registers that address would inherit them. Until rows are
# keyed to the account id and follow a rename, the final step refuses before it
# writes anything. One module-level flag lifts it.

def test_the_rename_switch_ships_on_behind_the_cutover_gate():
    # Off while the data was still keyed by address; account-ID ownership made it
    # safe, and account_cutover_status now holds it until that migration is done
    # (test_account_ownership.test_renames_wait_for_the_cutover_gate).
    assert _SHIPPED_RENAME_FLAG is True


def test_the_rename_is_switched_off_before_anything_is_written(mail, monkeypatch):
    token = _sign_in(mail)
    code = _to_new_stage(mail, token)
    monkeypatch.setattr(main, "ADMIN_EMAIL_RENAME_ENABLED", False)
    mailed = len(mail)

    r = _confirm(token, code)
    assert r.status_code == 409, r.text
    assert r.json() == {"detail": RENAME_OFF}
    assert _exists(ADMIN) and not _exists(NEW)
    assert _opens_admin_api(token), "nothing was revoked"
    assert len(mail) == mailed, "no mail goes out, the old-address notice included"
    assert not _audit_rows("admin_login_email_changed")
    db = main.SessionLocal()
    try:
        row = db.query(_CHANGE_MODEL()).one()
        assert row.stage == "new" and (row.attempts or 0) == 0, \
            "the pending change and its code must be left exactly as they were"
    finally:
        db.close()

    # Proof that nothing was written: with the switch on, the same code finishes it.
    monkeypatch.setattr(main, "ADMIN_EMAIL_RENAME_ENABLED", True)
    assert _confirm(token, code).status_code == 200
    assert _exists(NEW)


def test_the_switch_does_not_turn_a_wrong_code_into_a_free_guess(mail, monkeypatch):
    # The 409 comes first, so a guess made while it is off is never checked at all.
    token = _sign_in(mail)
    _to_new_stage(mail, token)
    monkeypatch.setattr(main, "ADMIN_EMAIL_RENAME_ENABLED", False)
    for _ in range(main.LOGIN_CODE_MAX_ATTEMPTS + 1):
        assert _confirm(token, "999999").status_code == 409
    assert not _audit_rows("admin_email_change_failed")


def test_success_switches_the_address_and_ends_every_session(mail):
    first = _sign_in(mail)
    second = _sign_in(mail)                     # another tab, same admin
    code = _to_new_stage(mail, first)
    r = _confirm(first, code)
    assert r.status_code == 200, r.text
    body = r.json()
    assert body.get("email") == NEW
    assert "token" not in body, "the admin signs in again at the new address"

    assert _exists(NEW) and not _exists(ADMIN)
    assert not _opens_admin_api(first)
    assert not _opens_admin_api(second)
    rows = _audit_rows("admin_login_email_changed")
    assert rows and ADMIN in (rows[-1].detail or "") and NEW in (rows[-1].detail or "")


def test_success_burns_outstanding_codes_and_the_pending_change(mail):
    token = _sign_in(mail)
    code = _to_new_stage(mail, token)
    # An outstanding sign-in code for the old address, e.g. from a second browser.
    assert client.post("/api/auth/request-code", json={"email": ADMIN}).status_code == 200
    login_code = _last_code_to(mail, ADMIN)
    assert _confirm(token, code).status_code == 200

    db = main.SessionLocal()
    try:
        assert db.query(main.LoginCode).count() == 0
        assert db.query(_CHANGE_MODEL()).count() == 0
    finally:
        db.close()
    assert client.post("/api/auth/verify-code",
                       json={"email": ADMIN, "code": login_code}).status_code == 401


def test_success_notifies_the_old_address(mail):
    token = _sign_in(mail)
    code = _to_new_stage(mail, token)
    before = len(_mail_to(mail, ADMIN))
    assert _confirm(token, code).status_code == 200
    to_old = _mail_to(mail, ADMIN)
    assert len(to_old) == before + 1, "the old address must be told"
    notice = to_old[-1][2]
    assert NEW in notice
    assert _code_in(notice) is None, "the notice carries no code"


def test_after_the_change_only_the_new_address_signs_in(mail):
    token = _sign_in(mail)
    code = _to_new_stage(mail, token)
    assert _confirm(token, code).status_code == 200
    mailed_before = len(_mail_to(mail, ADMIN))
    assert client.post("/api/auth/request-code", json={"email": ADMIN}).status_code == 200
    assert len(_mail_to(mail, ADMIN)) == mailed_before, "the old address gets no code"
    assert _opens_admin_api(_sign_in(mail, NEW))


def test_the_new_address_is_stored_lower_case(mail):
    token = _sign_in(mail)
    typed = "  Moved.Owner@Example.com "
    assert _start(token, typed).status_code == 200
    assert _verify_current(token, _last_code_to(mail, ADMIN), typed).status_code == 200
    assert _confirm(token, _last_code_to(mail, NEW), NEW).status_code == 200
    assert _exists(NEW)


# -- found in review ------------------------------------------------------------------

@pytest.mark.parametrize("bad", ["a b@example.com", "x@example.io, owner@example.com",
                                 "a" * 250 + "@example.io", "<b>@example.io"])
def test_an_address_the_shared_validator_refuses_is_refused(mail, bad):
    # This becomes the sign-in address and a mail recipient.
    token = _sign_in(mail)
    assert _start(token, bad).status_code == 400
    assert len(mail) == 1                       # only the sign-in code


def test_refused_in_use_addresses_count_toward_the_lock(mail, monkeypatch):
    """Otherwise start is a free, silent "does this address have an account?"."""
    monkeypatch.setattr(main, "_CODE_MAX_FAILURES", 3)
    _user(TRAVELLER, "a_traveller", "User")
    token = _sign_in(mail)
    for _ in range(3):
        assert _start(token, TRAVELLER).status_code == 409
    assert _start(token, NEW).status_code == 429
    assert len(_audit_rows("admin_email_change_refused")) == 3
    assert _audit_rows("admin_email_change_locked")


def test_an_admin_can_hold_only_one_pending_change():
    db = main.SessionLocal()
    try:
        uid = db.query(main.User).filter(main.User.email == ADMIN).one().id
        for target in ("first@example.com", "second@example.com"):
            db.add(main.AdminEmailChange(user_id=uid, old_email=ADMIN,
                                         new_email=target, stage="current"))
        with pytest.raises(main.IntegrityError):
            db.commit()
        db.rollback()
    finally:
        db.close()


def test_a_failed_send_never_puts_a_code_in_the_log(monkeypatch, capsys):
    """With a provider configured, a failed send must not fall back to printing
    the code, as the login code's rule already says."""
    sent = []
    monkeypatch.setattr(main, "RESEND_API_KEY", "configured")
    monkeypatch.setattr(main, "send_email",
                        lambda to, subject, html, sender=None:
                        sent.append((to, subject, html)) and False)
    token = main.create_session_token(ADMIN, 0, amr="otp")
    assert _start(token).status_code == 200
    first = _last_code_to(sent, ADMIN)
    assert _verify_current(token, first).status_code == 200
    second = _last_code_to(sent, NEW)
    out = capsys.readouterr().out
    assert first not in out and second not in out
    assert "withheld" in out


def test_a_failed_notice_does_not_undo_the_change(monkeypatch):
    sent = []
    monkeypatch.setattr(main, "send_email",
                        lambda to, subject, html, sender=None:
                        sent.append((to, subject, html)) and False)
    token = main.create_session_token(ADMIN, 0, amr="otp")
    assert _start(token).status_code == 200
    assert _verify_current(token, _last_code_to(sent, ADMIN)).status_code == 200
    r = _confirm(token, _last_code_to(sent, NEW))
    assert r.status_code == 200, r.text
    assert _exists(NEW) and not _exists(ADMIN)


def test_losing_the_race_for_the_address_at_the_write_changes_nothing(mail, monkeypatch):
    """The check passed, then another account took the address before the write:
    the unique index refuses it, and the whole change rolls back -- revocation too."""
    token = _sign_in(mail)
    code = _to_new_stage(mail, token)
    _user(NEW, "squatter", "User")
    monkeypatch.setattr(main, "_address_taken", lambda db, email, user_id: False)
    r = _confirm(token, code)
    assert r.status_code == 409 and r.json() == {"detail": UNAVAILABLE}
    assert _exists(ADMIN)
    assert _opens_admin_api(token), "the rollback must undo the revocation too"


def test_an_abandoned_change_is_swept_by_retention():
    from retention import run_retention
    db = main.SessionLocal()
    try:
        uid = db.query(main.User).filter(main.User.email == ADMIN).one().id
        old = (datetime.utcnow() - timedelta(days=2)).isoformat()
        db.add(main.AdminEmailChange(user_id=uid, old_email=ADMIN, new_email=NEW,
                                     stage="current", expires_at=old, created_at=old))
        db.commit()
        run_retention(db)
        assert db.query(main.AdminEmailChange).count() == 0
    finally:
        db.close()


def test_a_live_change_survives_retention(mail):
    from retention import run_retention
    token = _sign_in(mail)
    assert _start(token).status_code == 200
    db = main.SessionLocal()
    try:
        run_retention(db)
        assert db.query(main.AdminEmailChange).count() == 1
    finally:
        db.close()


def test_long_addresses_work_with_real_bcrypt(mail, monkeypatch):
    """bcrypt reads at most 72 bytes, and the installed one raises ValueError past
    that. The bound secret is the admin id, both addresses, the stage and the code,
    so two long addresses made start a 500. The cheap stand-ins every other test
    uses hid it; this one runs the real hash end to end."""
    monkeypatch.setattr(main, "get_password_hash", _REAL_HASH)
    monkeypatch.setattr(main, "verify_password", _REAL_VERIFY)
    old = "a.rather.long.admin.address.for.goyo@example-company.com"
    new = "another.equally.long.mailbox.name.here@example-company.com"
    _user(old, "long_admin", "Admin")
    token = _sign_in(mail, old)

    r = _start(token, new)
    assert r.status_code == 200, r.text
    r = _verify_current(token, _last_code_to(mail, old), new)
    assert r.status_code == 200, r.text
    assert _verify_current(token, "000000", new).status_code == 400, \
        "the spent code's step is over; a guess must still be a plain 400"
    r = _confirm(token, _last_code_to(mail, new), new)
    assert r.status_code == 200, r.text
    assert _exists(new) and not _exists(old)


def test_a_wrong_code_is_still_refused_with_real_bcrypt(mail, monkeypatch):
    # The binding survives the digest: the right code for another address fails.
    monkeypatch.setattr(main, "get_password_hash", _REAL_HASH)
    monkeypatch.setattr(main, "verify_password", _REAL_VERIFY)
    token = _sign_in(mail)
    assert _start(token, "first@example.com").status_code == 200
    code_a = _last_code_to(mail, ADMIN)
    assert _start(token, "second@example.com").status_code == 200
    assert _verify_current(token, code_a, "second@example.com").status_code == 400
    assert _verify_current(token, "000000", "second@example.com").status_code == 400
    assert _verify_current(token, _last_code_to(mail, ADMIN),
                           "second@example.com").status_code == 200
