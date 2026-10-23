"""Moderation actions: when one is in force, and what it stops.

An action is a moderator's decision, and every place that enforces one asks
the same question through `_live_action`: not revoked, and not past its
expiry. Getting the boundary wrong in either direction is a real harm -- a
lapsed restriction that still refuses a traveller, or a live one that does
not -- so the boundary is tested on its own before anything relies on it.
"""
from datetime import datetime, timedelta

from test_support_nearby import use_scratch_db

_DB = use_scratch_db(__file__)

import main  # noqa: E402
from test_support_nearby import (add_action, drop_scratch_db,  # noqa: E402
                                 user)


def teardown_module(module):
    drop_scratch_db(_DB)


def _live(email, kind):
    db = main.SessionLocal()
    try:
        return main._live_action(db, email, kind)
    finally:
        db.close()


def _eligible(email):
    db = main.SessionLocal()
    try:
        return main._nearby_eligible(db, email)
    finally:
        db.close()


def test_an_action_with_no_expiry_is_live_until_revoked():
    user("live_forever@goyo.test")
    add_action("live_forever@goyo.test", "nearby_restricted")
    assert _live("live_forever@goyo.test", "nearby_restricted") is not None
    assert _live("live_forever@goyo.test", "connect_restricted") is None


def test_expiry_in_the_future_is_live_and_in_the_past_is_not():
    soon = (datetime.now() + timedelta(minutes=5)).isoformat()
    gone = (datetime.now() - timedelta(minutes=5)).isoformat()
    add_action("expiring@goyo.test", "connect_restricted", expires_at=soon)
    add_action("expired@goyo.test", "connect_restricted", expires_at=gone)
    assert _live("expiring@goyo.test", "connect_restricted") is not None
    assert _live("expired@goyo.test", "connect_restricted") is None


def test_a_revoked_action_is_not_live():
    add_action("revoked@goyo.test", "nearby_restricted", revoked=True)
    assert _live("revoked@goyo.test", "nearby_restricted") is None


def test_the_email_is_matched_whatever_its_case():
    add_action("mixed.case@goyo.test", "warning")
    assert _live("Mixed.Case@GoYo.test", "warning") is not None


def test_nearby_needs_an_active_account_with_a_traveller_card():
    user("eligible@goyo.test")
    user("no_card@goyo.test", profile=False)
    user("suspended_user@goyo.test", status="Suspended")
    assert _eligible("eligible@goyo.test") == (True, "")
    assert _eligible("no_card@goyo.test") == (False, "needs_card")
    assert _eligible("suspended_user@goyo.test") == (False, "ineligible")
    assert _eligible("nobody@goyo.test") == (False, "ineligible")


def test_a_live_nearby_restriction_or_suspension_makes_it_ineligible():
    user("restricted_n@goyo.test")
    add_action("restricted_n@goyo.test", "nearby_restricted")
    user("suspended_a@goyo.test")
    add_action("suspended_a@goyo.test", "suspended")
    user("warned@goyo.test")
    add_action("warned@goyo.test", "warning")
    assert _eligible("restricted_n@goyo.test") == (False, "restricted")
    assert _eligible("suspended_a@goyo.test") == (False, "restricted")
    # A warning is a record, not a restriction.
    assert _eligible("warned@goyo.test") == (True, "")


# ── What a connect_restricted action stops ──────────────────────────────────
# Sending is refused; reading is not. And the person stops being shown to
# others, so a restriction is not a quiet way to keep collecting likes.

from fastapi.testclient import TestClient  # noqa: E402
from test_support_nearby import headers, match  # noqa: E402

client = TestClient(main.app)


def _restricted_pair(a, b):
    user(a)
    user(b)
    add_action(a, "connect_restricted",
               expires_at=(datetime.now() + timedelta(days=3)).isoformat())
    db = main.SessionLocal()
    try:
        pid = main._public_id_for(db, db.query(main.ConnectProfile).filter(
            main.ConnectProfile.user_email == b).first())
    finally:
        db.close()
    return pid


def test_a_restricted_account_cannot_like_intro_or_send():
    pid = _restricted_pair("rs_a@goyo.test", "rs_b@goyo.test")
    mid = match("rs_a@goyo.test", "rs_b@goyo.test")
    like = client.post("/api/connect/swipe", json={
        "swiper_email": "rs_a@goyo.test", "target_id": pid, "action": "like"},
        headers=headers("rs_a@goyo.test"))
    intro = client.post("/api/connect/intro", json={
        "sender_email": "rs_a@goyo.test", "target_id": pid, "text": "hello"},
        headers=headers("rs_a@goyo.test"))
    send = client.post(f"/api/connect/chat/{mid}/messages", json={
        "sender_email": "rs_a@goyo.test", "text": "hello"},
        headers=headers("rs_a@goyo.test"))
    for r in (like, intro, send):
        assert r.status_code == 403, r.text
        assert "Safety" in r.json()["detail"]


def test_a_restricted_account_can_still_pass_and_read():
    pid = _restricted_pair("rs_c@goyo.test", "rs_d@goyo.test")
    mid = match("rs_c@goyo.test", "rs_d@goyo.test")
    passed = client.post("/api/connect/swipe", json={
        "swiper_email": "rs_c@goyo.test", "target_id": pid, "action": "pass"},
        headers=headers("rs_c@goyo.test"))
    read = client.get(f"/api/connect/chat/{mid}/messages?email=rs_c@goyo.test",
                      headers=headers("rs_c@goyo.test"))
    assert passed.status_code == 200
    assert read.status_code == 200


def test_a_restricted_account_is_not_shown_to_others():
    _restricted_pair("rs_e@goyo.test", "rs_f@goyo.test")
    deck = client.get("/api/connect/discover?email=rs_f@goyo.test&radius_km=20000",
                      headers=headers("rs_f@goyo.test"))
    assert deck.status_code == 200
    assert "rs_e" not in deck.text


def test_once_it_expires_sending_works_again():
    user("rs_g@goyo.test")
    user("rs_h@goyo.test")
    add_action("rs_g@goyo.test", "connect_restricted",
               expires_at=(datetime.now() - timedelta(seconds=1)).isoformat())
    mid = match("rs_g@goyo.test", "rs_h@goyo.test")
    send = client.post(f"/api/connect/chat/{mid}/messages", json={
        "sender_email": "rs_g@goyo.test", "text": "hello again"},
        headers=headers("rs_g@goyo.test"))
    assert send.status_code == 200, send.text
