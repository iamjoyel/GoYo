"""Invite links point at our own site.

Security audit 2026-10-31, finding 23. The refer-a-friend screen shares a link and a message
that named goyo.app, a domain this project neither owns nor serves (the site is goyonders.com,
and nothing in the app, the website or the Android manifest handles goyo.app links). Every
invite therefore sent its recipient to whoever held that domain, with the sender's code in the
address. The link now points at the home page of our own site, which carries the Play badge;
the code is also in the message text, which is how a friend enters it at sign-up.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_referral_link.db")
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

EMAIL = "inviter@example.com"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


@pytest.fixture(autouse=True)
def _inviter():
    def _wipe():
        db = main.SessionLocal()
        db.query(main.Referral).delete()
        db.query(main.User).delete()
        db.commit()
        db.close()
        main._TOKEN_VERSIONS.clear()
    _wipe()
    db = main.SessionLocal()
    db.add(main.User(user_name="inviter", email=EMAIL, password="x", role="User",
                     status="Active", joined="2026-01-01"))
    db.commit()
    db.close()
    yield
    _wipe()          # the CI run shares one database across files: leave no rows behind


def _referral():
    r = client.get(f"/api/app/users/{EMAIL}/referral",
                   headers={"Authorization": f"Bearer {main.create_session_token(EMAIL)}"})
    assert r.status_code == 200, r.text
    return r.json()


def test_the_invite_link_points_at_our_own_site():
    body = _referral()
    assert body["share_link"].startswith("https://goyonders.com/"), body["share_link"]
    assert body["code"] in body["share_link"], "the sender's code rides along in the link"


def test_the_invite_message_carries_the_same_link_and_the_code():
    body = _referral()
    assert body["share_link"] in body["share_text"]
    assert body["code"] in body["share_text"], "a friend types the code at sign-up"


def test_no_invite_text_names_a_domain_we_do_not_own():
    body = _referral()
    assert "goyo.app" not in body["share_link"] + body["share_text"]
