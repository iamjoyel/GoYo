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


# ── Issuing and revoking (admin) ────────────────────────────────────────────

from test_support_nearby import admin_headers  # noqa: E402


def _issue(subject, kind, **extra):
    body = {"subject_email": subject, "kind": kind, "category": "spam",
            "reason": "Sending the same link to many people.",
            "duration_days": 7}
    body.update(extra)
    return client.post("/api/admin/safety/actions", json=body,
                       headers=admin_headers())


def _status(email):
    db = main.SessionLocal()
    try:
        return db.query(main.User).filter(main.User.email == email).first()
    finally:
        db.close()


def test_suspending_bumps_the_token_and_revoking_restores_active():
    user("ad_s@goyo.test")
    before = _status("ad_s@goyo.test").token_version or 0
    r = _issue("ad_s@goyo.test", "suspended", duration_days=None)
    assert r.status_code == 200, r.text
    after = _status("ad_s@goyo.test")
    assert after.status == "Suspended"
    assert (after.token_version or 0) > before
    aid = r.json()["action"]["id"]
    rv = client.post(f"/api/admin/safety/actions/{aid}/revoke",
                     json={"reason": "Issued in error"}, headers=admin_headers())
    assert rv.status_code == 200
    assert _status("ad_s@goyo.test").status == "Active"


def test_revoking_one_of_two_suspensions_keeps_the_account_suspended():
    user("ad_t@goyo.test")
    a = _issue("ad_t@goyo.test", "suspended").json()["action"]["id"]
    _issue("ad_t@goyo.test", "suspended", duration_days=30)
    client.post(f"/api/admin/safety/actions/{a}/revoke",
                json={"reason": "Duplicate"}, headers=admin_headers())
    assert _status("ad_t@goyo.test").status == "Suspended"


def test_an_admin_cannot_be_suspended():
    user("ad_admin@goyo.test", role="Admin", profile=False)
    assert _issue("ad_admin@goyo.test", "suspended").status_code == 400


def test_an_action_needs_a_real_reason_a_known_kind_and_a_real_person():
    user("ad_u@goyo.test")
    assert _issue("ad_u@goyo.test", "connect_restricted",
                  reason="bad").status_code == 422
    assert _issue("ad_u@goyo.test", "banished").status_code == 422
    assert _issue("nobody_here@goyo.test", "warning").status_code == 404
    assert _issue("ad_u@goyo.test", "connect_restricted",
                  duration_days=0).status_code == 422


def test_a_warning_lapses_by_itself():
    user("ad_w@goyo.test")
    r = _issue("ad_w@goyo.test", "warning", duration_days=None)
    assert r.json()["action"]["expires_at"] is not None


def test_issuing_needs_an_admin():
    user("ad_v@goyo.test")
    r = client.post("/api/admin/safety/actions", json={
        "subject_email": "ad_v@goyo.test", "kind": "warning",
        "category": "spam", "reason": "Sending the same link."},
        headers=headers("ad_v@goyo.test"))
    assert r.status_code in (401, 403)


def test_actions_are_listed_live_or_all():
    user("ad_x@goyo.test")
    live = _issue("ad_x@goyo.test", "nearby_restricted").json()["action"]["id"]
    gone = _issue("ad_x@goyo.test", "connect_restricted").json()["action"]["id"]
    client.post(f"/api/admin/safety/actions/{gone}/revoke",
                json={"reason": "Too harsh"}, headers=admin_headers())
    every = client.get("/api/admin/safety/actions?subject=ad_x@goyo.test",
                       headers=admin_headers()).json()["items"]
    live_only = client.get(
        "/api/admin/safety/actions?subject=ad_x@goyo.test&live=true",
        headers=admin_headers()).json()["items"]
    assert {a["id"] for a in every} == {live, gone}
    assert [a["id"] for a in live_only] == [live]


def test_an_action_written_in_another_case_still_applies():
    user("case_subject@goyo.test")
    add_action("Case_Subject@GoYo.test", "connect_restricted")
    assert _live("case_subject@goyo.test", "connect_restricted") is not None


def test_an_account_stored_in_mixed_case_is_one_account_in_lower_case():
    """Some older accounts were stored as typed. The Nearby tables compare in
    lower case, so their rows must be written in lower case too -- or a block
    or a preference saved under one spelling misses the other."""
    user("Mixed.Caller@GoYo.test")
    r = client.put("/api/nearby/preferences",
                   json={"share_with_matches": False, "excluded_match_ids": []},
                   headers=headers("Mixed.Caller@GoYo.test"))
    assert r.status_code == 200, r.text
    db = main.SessionLocal()
    try:
        row = db.query(main.NearbyPreference).filter(
            main.NearbyPreference.share_with_matches == False).filter(  # noqa: E712
            main.NearbyPreference.user_email.like("%caller%")).first()
        assert row.user_email == "mixed.caller@goyo.test"
    finally:
        db.close()


def test_an_action_row_without_a_subject_does_not_empty_every_deck():
    """`x NOT IN (..., NULL)` is never true in SQL: one such row would hide
    every traveller from everyone."""
    user("deck_viewer@goyo.test")
    user("deck_visible@goyo.test")
    db = main.SessionLocal()
    try:
        db.add(main.ModerationAction(subject_email=None, kind="suspended",
                                     category="x", reason="orphan row",
                                     actor="t", created_at=datetime.now()
                                     .isoformat()))
        db.commit()
    finally:
        db.close()
    # Asked of the filter itself: a deck is one page of 25, and in CI's shared
    # database this traveller may simply not be on it.
    db = main.SessionLocal()
    try:
        shown = {e for (e,) in db.query(main.ConnectProfile.user_email).filter(
            main.func.lower(main.ConnectProfile.user_email).notin_(
                main._restricted_subjects()))}
        assert "deck_visible@goyo.test" in shown
    finally:
        db.close()



def test_a_restricted_account_cannot_edit_a_message_into_new_words():
    user("rs_edit_a@goyo.test")
    user("rs_edit_b@goyo.test")
    mid = match("rs_edit_a@goyo.test", "rs_edit_b@goyo.test")
    sent = client.post(f"/api/connect/chat/{mid}/messages", json={
        "sender_email": "rs_edit_a@goyo.test", "text": "hello"},
        headers=headers("rs_edit_a@goyo.test"))
    assert sent.status_code == 200, sent.text
    add_action("rs_edit_a@goyo.test", "connect_restricted")
    db = main.SessionLocal()
    try:
        msg_id = db.query(main.ConnectMessage).filter(
            main.ConnectMessage.match_id == mid).first().id
    finally:
        db.close()
    r = client.patch(f"/api/connect/chat/{mid}/messages/{msg_id}",
                     json={"email": "rs_edit_a@goyo.test", "text": "new words"},
                     headers=headers("rs_edit_a@goyo.test"))
    assert r.status_code == 403


# -- A timed suspension ends by itself; a hand-set one does not -------------

def _expire_actions(email):
    db = main.SessionLocal()
    try:
        for a in db.query(main.ModerationAction).filter(
                main.ModerationAction.subject_email == email):
            a.expires_at = (datetime.now() - timedelta(minutes=1)).isoformat()
        db.commit()
    finally:
        db.close()


def _sweep():
    db = main.SessionLocal()
    try:
        return main.lift_ended_suspensions(db)
    finally:
        db.close()


def test_a_timed_suspension_lifts_once_it_has_ended():
    user("susp_timed@goyo.test")
    _issue("susp_timed@goyo.test", "suspended", duration_days=1)
    assert _status("susp_timed@goyo.test").status == "Suspended"
    _expire_actions("susp_timed@goyo.test")
    assert _sweep() >= 1
    assert _status("susp_timed@goyo.test").status == "Active"


def test_signing_in_lifts_an_ended_suspension_without_waiting_for_the_sweep():
    user("susp_signin@goyo.test")
    _issue("susp_signin@goyo.test", "suspended", duration_days=1)
    _expire_actions("susp_signin@goyo.test")
    db = main.SessionLocal()
    try:
        u = db.query(main.User).filter(
            main.User.email == "susp_signin@goyo.test").first()
        assert main._lift_suspension_if_due(db, u) is True
    finally:
        db.close()
    assert _status("susp_signin@goyo.test").status == "Active"


def test_a_suspension_set_by_hand_is_never_lifted_by_an_expiry():
    user("susp_manual@goyo.test")
    _issue("susp_manual@goyo.test", "suspended", duration_days=1)
    uid = _status("susp_manual@goyo.test").id
    # An admin then suspends them by hand on the Users page.
    r = client.put(f"/api/admin/users/{uid}/status", json={"status": "Suspended"},
                   headers=admin_headers())
    assert r.status_code == 200, r.text
    _expire_actions("susp_manual@goyo.test")
    _sweep()
    assert _status("susp_manual@goyo.test").status == "Suspended"


def test_revoking_a_suspension_that_did_not_set_the_status_leaves_it_alone():
    user("susp_prior@goyo.test", status="Suspended")    # suspended by hand
    aid = _issue("susp_prior@goyo.test", "suspended").json()["action"]["id"]
    client.post(f"/api/admin/safety/actions/{aid}/revoke",
                json={"reason": "Not needed"}, headers=admin_headers())
    assert _status("susp_prior@goyo.test").status == "Suspended"



def test_suspending_a_deleted_account_never_reactivates_it_when_it_ends():
    user("susp_deleted@goyo.test", status="Deleted")
    _issue("susp_deleted@goyo.test", "suspended", duration_days=1)
    assert _status("susp_deleted@goyo.test").status == "Deleted"
    _expire_actions("susp_deleted@goyo.test")
    _sweep()
    assert _status("susp_deleted@goyo.test").status == "Deleted"
