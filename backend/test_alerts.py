"""The owner is told, by email, when something that matters happens.

Security audit 2026-10-31, finding 18: the audit trail was there, but only a person who opened
the dashboard saw it, and nothing watched the service itself. With GOYO_ALERT_EMAIL set, a short
email goes out for the few events worth being woken for: a critical audit row (a locked admin
sign-in, a promotion to Admin, a failed purge, a chat key that will not open), a successful
admin sign-in, a flood of refused admin calls, and a burst of server errors. Unset, nothing is
sent. Each kind is capped, so the alert cannot become a way to mail-bomb the owner, and delivery
is on its own thread, so a slow or broken mail provider never holds up or breaks the request that
raised the alert.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import sys
import threading
import time

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_alerts.db")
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

OWNER = "owner@example.com"
ADMIN = "admin@example.com"
TRAVELLER = "traveller@example.com"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _reset_state():
    # By name, so the file loads (and fails on behaviour) before the state exists.
    getattr(main, "_ALERT_SENT", {}).clear()
    getattr(main, "_ERRORS_SEEN", []).clear() if hasattr(
        getattr(main, "_ERRORS_SEEN", []), "clear") else None
    main._AUDIT_SEEN.clear()
    main._AUDIT_TOTAL.clear()


@pytest.fixture
def mail(monkeypatch):
    """Every email the app tries to send, with delivery run inline so a test can read it."""
    sent = []
    monkeypatch.setattr(main, "ALERT_EMAIL", OWNER, raising=False)
    monkeypatch.setattr(main, "send_email",
                        lambda to, subject, html, sender=None:
                        sent.append((to, subject, html)) or True)
    monkeypatch.setattr(main, "_run_in_background", lambda fn, *a: fn(*a), raising=False)
    _reset_state()
    yield sent
    _reset_state()


# -- the audit trail raises them --------------------------------------------------

def test_a_critical_audit_row_sends_one_alert(mail):
    main._audit("system", "account_purge_failed", target=TRAVELLER,
                detail="OperationalError", severity="critical")
    assert len(mail) == 1
    to, subject, body = mail[0]
    assert to == OWNER
    assert "account_purge_failed" in subject
    assert "OperationalError" in body


def test_nothing_is_sent_unless_an_alert_address_is_set(mail, monkeypatch):
    monkeypatch.setattr(main, "ALERT_EMAIL", "", raising=False)
    main._audit("system", "account_purge_failed", severity="critical")
    main._audit(ADMIN, "admin_login", severity="info")
    assert mail == []


def test_an_admin_sign_in_is_reported_but_ordinary_rows_are_not(mail):
    main._audit(ADMIN, "admin_login", ip="203.0.113.9", severity="info")
    assert len(mail) == 1
    assert "sign-in" in mail[0][1].lower()
    assert "203.0.113.9" in mail[0][2]
    main._audit(ADMIN, "admin_code_requested", severity="info")
    main._audit("system", "voice_orphans_swept", severity="info")
    main._audit(ADMIN, "user_role_change", target=TRAVELLER, detail="User -> Moderator",
                severity="warning")
    assert len(mail) == 1


def test_a_promotion_to_admin_is_reported(mail):
    main._audit(ADMIN, "user_role_change", target=TRAVELLER, detail="User -> Admin",
                severity="critical")
    assert len(mail) == 1
    assert "User -&gt; Admin" in mail[0][2]      # the detail, escaped for HTML


def test_the_alert_says_what_happened_and_never_who_it_happened_to(mail):
    main._audit("system", "chat_key_unwrap_failed", target=TRAVELLER,
                detail="match 7", ip="203.0.113.9", severity="critical")
    _, subject, body = mail[0]
    assert TRAVELLER not in subject + body, "a traveller's address belongs in the audit log, not in mail"
    assert "chat_key_unwrap_failed" in body


def test_what_an_event_carries_is_escaped_before_it_goes_into_the_mail(mail):
    main._audit("system", "account_purge_failed", detail="<script>alert(1)</script>",
                severity="critical")
    assert "<script>" not in mail[0][2]


def test_each_kind_is_capped_so_an_alert_cannot_mail_bomb_the_owner(mail):
    for _ in range(20):
        main._audit("system", "account_purge_failed", severity="critical")
    assert len(mail) == 6
    for _ in range(30):
        main._audit(ADMIN, "admin_login", severity="info")
    assert len(mail) == 6 + 10


# -- delivery never hurts the request that raised it ------------------------------

def test_a_failing_mail_provider_never_reaches_the_caller(monkeypatch):
    monkeypatch.setattr(main, "ALERT_EMAIL", OWNER, raising=False)
    monkeypatch.setattr(main, "_run_in_background", lambda fn, *a: fn(*a), raising=False)

    def _boom(*args, **kwargs):
        raise RuntimeError("provider down")
    monkeypatch.setattr(main, "send_email", _boom)
    _reset_state()
    main._audit("system", "account_purge_failed", severity="critical")   # must not raise
    _reset_state()


def test_a_slow_mail_provider_does_not_hold_up_the_caller(monkeypatch):
    release = threading.Event()
    started = threading.Event()

    def _slow(to, subject, html, sender=None):
        started.set()
        release.wait(10)
        return True
    monkeypatch.setattr(main, "ALERT_EMAIL", OWNER, raising=False)
    monkeypatch.setattr(main, "send_email", _slow)
    _reset_state()
    t0 = time.time()
    main._audit("system", "account_purge_failed", severity="critical")
    took = time.time() - t0
    try:
        assert took < 2, f"the request waited {took:.1f}s for the mail provider"
        assert started.wait(5), "the alert was never handed to the mail provider"
    finally:
        release.set()
        _reset_state()


# -- a flood of refused admin calls -----------------------------------------------

def test_a_flood_from_many_addresses_sends_one_alert(mail):
    for n in range(40):
        main._audit_limited(f"198.51.100.{n}", "198.51.100.1", "admin_auth_denied",
                            severity="warning")
    floods = [m for m in mail if "flood" in m[1].lower() or "refused" in m[1].lower()]
    assert len(floods) == 1, [m[1] for m in mail]


def test_one_address_hammering_the_admin_api_sends_one_alert(mail):
    for _ in range(120):
        main._audit_limited("198.51.100.77", "198.51.100.77", "admin_auth_denied",
                            severity="warning")
    floods = [m for m in mail if "flood" in m[1].lower() or "refused" in m[1].lower()]
    assert len(floods) == 1, [m[1] for m in mail]


def test_a_few_refused_calls_are_not_a_flood(mail):
    for n in range(5):
        main._audit_limited(f"198.51.100.{n}", "198.51.100.1", "admin_auth_denied",
                            severity="warning")
    assert mail == []


# -- server errors ----------------------------------------------------------------

def test_a_burst_of_server_errors_sends_one_alert(mail):
    for _ in range(19):
        main._note_server_error()
    assert mail == []
    for _ in range(30):
        main._note_server_error()
    assert len(mail) == 1
    assert "error" in mail[0][1].lower()


def test_an_unhandled_error_in_a_route_counts_as_a_server_error(mail):
    async def _boom():
        raise RuntimeError("deliberate, for the alert test")

    main.app.add_api_route("/__alert_test_boom", _boom, methods=["GET"])
    try:
        client = TestClient(main.app, raise_server_exceptions=False)
        for _ in range(25):
            assert client.get("/__alert_test_boom").status_code == 500
    finally:
        main.app.router.routes[:] = [r for r in main.app.router.routes
                                     if getattr(r, "path", "") != "/__alert_test_boom"]
    assert len(mail) == 1, [m[1] for m in mail]
