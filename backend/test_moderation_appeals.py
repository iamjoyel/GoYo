"""Restrictions as the restricted person sees them, and the appeal they get.

The fairness rules, each of which is easy to lose:

* a person sees their own live actions -- with the reason written for them,
  never the moderator's internal note -- and nobody else's;
* each action can be appealed once, by the person it is on, while it is in
  force; the decision is final;
* overturning an appeal lifts the action (and a suspension it carried), and
  the moderator is told when they are deciding on their own action, so a
  second pair of eyes is at least prompted;
* only an admin decides, and every decision is in the audit log.
"""
from datetime import datetime, timedelta

from test_support_nearby import use_scratch_db

_DB = use_scratch_db(__file__)

import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from test_support_nearby import (add_action, admin_headers,  # noqa: E402
                                 drop_scratch_db, headers, user)

client = TestClient(main.app)


def teardown_module(module):
    drop_scratch_db(_DB)


def _issue(subject, kind="connect_restricted", duration_days=7,
           admin="appeals_admin@goyo.test", **extra):
    body = {"subject_email": subject, "kind": kind, "category": "harassment",
            "reason": "You sent repeated unwanted messages.",
            "internal_note": "3 verified reports, see #12",
            "duration_days": duration_days}
    body.update(extra)
    r = client.post("/api/admin/safety/actions", json=body,
                    headers=admin_headers(admin))
    assert r.status_code == 200, r.text
    return r.json()["action"]["id"]


def _restrictions(email):
    r = client.get("/api/moderation/restrictions", headers=headers(email))
    assert r.status_code == 200, r.text
    return r.json()["restrictions"]


def _appeal(email, action_id, text="I think this was a misunderstanding."):
    return client.post("/api/moderation/appeals",
                       json={"action_id": action_id, "text": text},
                       headers=headers(email))


def test_you_see_your_own_live_actions_without_the_internal_note():
    user("ap_a@goyo.test")
    user("ap_other@goyo.test")
    mine = _issue("ap_a@goyo.test")
    _issue("ap_other@goyo.test")
    got = _restrictions("ap_a@goyo.test")
    assert [g["action_id"] for g in got] == [mine]
    assert got[0]["reason"] == "You sent repeated unwanted messages."
    assert got[0]["kind"] == "connect_restricted"
    assert got[0]["appeal"] is None
    raw = client.get("/api/moderation/restrictions",
                     headers=headers("ap_a@goyo.test")).text
    assert "3 verified reports" not in raw


def test_expired_and_revoked_actions_are_not_listed():
    user("ap_b@goyo.test")
    add_action("ap_b@goyo.test", "connect_restricted",
               expires_at=(datetime.now() - timedelta(hours=1)).isoformat())
    add_action("ap_b@goyo.test", "nearby_restricted", revoked=True)
    assert _restrictions("ap_b@goyo.test") == []


def test_an_appeal_is_filed_once_and_shows_its_state():
    user("ap_c@goyo.test")
    aid = _issue("ap_c@goyo.test")
    assert _appeal("ap_c@goyo.test", aid).status_code == 200
    assert _appeal("ap_c@goyo.test", aid).status_code == 409
    got = _restrictions("ap_c@goyo.test")
    assert got[0]["appeal"]["status"] == "Open"


def test_you_cannot_appeal_someone_elses_action():
    user("ap_d@goyo.test")
    user("ap_e@goyo.test")
    aid = _issue("ap_d@goyo.test")
    assert _appeal("ap_e@goyo.test", aid).status_code == 404


def test_you_cannot_appeal_an_action_that_has_ended():
    user("ap_f@goyo.test")
    aid = add_action("ap_f@goyo.test", "connect_restricted",
                     expires_at=(datetime.now() - timedelta(hours=1)).isoformat())
    assert _appeal("ap_f@goyo.test", aid).status_code == 404


def test_an_empty_appeal_is_refused():
    user("ap_g@goyo.test")
    aid = _issue("ap_g@goyo.test")
    assert _appeal("ap_g@goyo.test", aid, text="  ").status_code == 422
    assert _appeal("ap_g@goyo.test", aid, text="x" * 1001).status_code == 422


def test_overturning_an_appeal_lifts_the_action():
    user("ap_h@goyo.test")
    aid = _issue("ap_h@goyo.test", admin="ap_issuer@goyo.test")
    _appeal("ap_h@goyo.test", aid)
    appeal_id = client.get("/api/admin/safety/appeals?status=Open",
                           headers=admin_headers("ap_decider@goyo.test")) \
        .json()["items"]
    appeal_id = [a for a in appeal_id if a["action"]["id"] == aid][0]["id"]
    r = client.patch(f"/api/admin/safety/appeals/{appeal_id}",
                     json={"status": "Overturned",
                           "decision_note": "Messages were mutual banter."},
                     headers=admin_headers("ap_decider@goyo.test"))
    assert r.status_code == 200, r.text
    assert r.json()["same_admin"] is False
    assert _restrictions("ap_h@goyo.test") == []
    # The decision is final.
    again = client.patch(f"/api/admin/safety/appeals/{appeal_id}",
                         json={"status": "Upheld", "decision_note": "changed mind"},
                         headers=admin_headers("ap_decider@goyo.test"))
    assert again.status_code == 409


def test_upholding_keeps_the_action_and_flags_a_self_review():
    user("ap_i@goyo.test")
    aid = _issue("ap_i@goyo.test", admin="ap_self@goyo.test")
    _appeal("ap_i@goyo.test", aid)
    items = client.get("/api/admin/safety/appeals?status=Open",
                       headers=admin_headers("ap_self@goyo.test")).json()["items"]
    appeal_id = [a for a in items if a["action"]["id"] == aid][0]["id"]
    r = client.patch(f"/api/admin/safety/appeals/{appeal_id}",
                     json={"status": "Upheld",
                           "decision_note": "Evidence is verified."},
                     headers=admin_headers("ap_self@goyo.test"))
    assert r.json()["same_admin"] is True
    got = _restrictions("ap_i@goyo.test")
    assert got[0]["appeal"]["status"] == "Upheld"
    assert got[0]["appeal"]["decision_note"] == "Evidence is verified."


def test_overturning_a_suspension_restores_the_account():
    user("ap_j@goyo.test")
    aid = _issue("ap_j@goyo.test", kind="suspended", duration_days=None)
    db = main.SessionLocal()
    try:
        u = db.query(main.User).filter(main.User.email == "ap_j@goyo.test").first()
        assert u.status == "Suspended"
        # A suspended account cannot sign in to appeal; the appeal is filed
        # for them through support. Here it is written directly.
        db.add(main.ModerationAppeal(action_id=aid, user_email="ap_j@goyo.test",
                                     text="Please review", status="Open",
                                     created_at=datetime.now().isoformat()))
        db.commit()
        appeal_id = db.query(main.ModerationAppeal).filter(
            main.ModerationAppeal.action_id == aid).first().id
    finally:
        db.close()
    r = client.patch(f"/api/admin/safety/appeals/{appeal_id}",
                     json={"status": "Overturned", "decision_note": "Mistaken identity."},
                     headers=admin_headers("ap_decider@goyo.test"))
    assert r.status_code == 200
    db = main.SessionLocal()
    try:
        u = db.query(main.User).filter(main.User.email == "ap_j@goyo.test").first()
        assert u.status == "Active"
    finally:
        db.close()


def test_only_admins_decide_and_every_decision_is_audited():
    user("ap_k@goyo.test")
    aid = _issue("ap_k@goyo.test")
    _appeal("ap_k@goyo.test", aid)
    items = client.get("/api/admin/safety/appeals?status=Open",
                       headers=admin_headers()).json()["items"]
    appeal_id = [a for a in items if a["action"]["id"] == aid][0]["id"]
    user("ap_k_friend@goyo.test")
    as_user = client.patch(f"/api/admin/safety/appeals/{appeal_id}",
                           json={"status": "Overturned", "decision_note": "pls"},
                           headers=headers("ap_k@goyo.test"))
    assert as_user.status_code in (401, 403)
    client.patch(f"/api/admin/safety/appeals/{appeal_id}",
                 json={"status": "Upheld", "decision_note": "Verified."},
                 headers=admin_headers())
    db = main.SessionLocal()
    try:
        actions = {a.action for a in db.query(main.AuditLog).filter(
            main.AuditLog.target.in_([f"action:{aid}", f"appeal:{appeal_id}"]))}
        assert {"moderation_action_issue", "moderation_appeal_filed",
                "moderation_appeal_decide"} <= actions
    finally:
        db.close()


def test_restrictions_need_a_token():
    assert client.get("/api/moderation/restrictions").status_code == 401
    assert client.post("/api/moderation/appeals",
                       json={"action_id": 1, "text": "hello there"}).status_code == 401
