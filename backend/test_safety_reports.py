"""Safety reports: one queue for every report, and evidence that can be checked.

What this pins, most important first:

1. **Evidence is checked, not trusted.** A Nearby report carries the reported
   person's signed messages. `sig_valid` is true only when the reported key
   really signed them; `recipient_bound` only when they were addressed to one
   of the reporter's own keys -- so a message sent to someone else cannot be
   passed off as harassment of the reporter. Anything else is still kept, as
   an allegation, but never shown as verified.
2. **Evidence is never readable at rest and never in the audit log.**
3. **A queued report can be sent twice.** The phone resends until it hears
   back; `(reporter, client_report_id)` makes the second send a no-op.
4. **Limits are global, not per worker**: database counts.
5. **Old builds still work.** /api/app/mesh-reports and the Connect report
   routes answer exactly as before, and now also feed the queue.
6. **A reporter sees only their own reports, and never the outcome's detail.**
"""
import base64
import hashlib
import uuid
from datetime import datetime, timedelta

import pytest

from test_support_nearby import keyring, use_scratch_db

_DB = use_scratch_db(__file__)

import key_service  # noqa: E402
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from test_support_nearby import (drop_scratch_db, ensure_ca,  # noqa: E402
                                 envelope, headers, match, register,
                                 user)

client = TestClient(main.app)
keys = keyring(__name__)


def setup_module(module):
    ensure_ca()


def teardown_module(module):
    drop_scratch_db(_DB)


def _report(email, reported_key, evidence=(), *, reason="harassment",
            client_id=None, **extra):
    body = {"client_report_id": client_id or uuid.uuid4().hex,
            "reason": reason, "note": extra.pop("note", ""),
            "context": extra.pop("context", "chat"),
            "reported_key": reported_key, "evidence": list(evidence),
            "captured_at": extra.pop("captured_at", "")}
    body.update(extra)
    return client.post("/api/nearby/reports", json=body, headers=headers(email))


def _people(reporter, reported, seed_r, seed_d):
    user(reporter)
    user(reported)
    register(client, reporter, keys(seed_r))
    register(client, reported, keys(seed_d))
    return keys(seed_r), keys(seed_d)


def _report_row(report_id):
    db = main.SessionLocal()
    try:
        r = db.query(main.SafetyReport).get(report_id)
        ev = (db.query(main.SafetyEvidence)
                .filter(main.SafetyEvidence.report_id == report_id).all())
        return r, ev
    finally:
        db.close()


def test_a_signed_message_to_the_reporter_is_verified_evidence():
    me, them = _people("rep_a@goyo.test", "rep_b@goyo.test", 100, 101)
    ev = envelope(them, recipient=me.ed_pub, text="send me your OTP now")
    r = _report("rep_a@goyo.test", them.ed_hex, [ev], note="kept asking")
    assert r.status_code == 200, r.text
    assert r.json()["evidence_verified"] is True
    report, rows = _report_row(r.json()["report_id"])
    assert report.source == "nearby"
    assert report.reported_email == "rep_b@goyo.test"
    assert report.status == "Open"
    assert report.evidence_count == 1
    assert rows[0].sig_valid and rows[0].recipient_bound
    assert rows[0].kind == "message"
    # Wrapped at rest: neither the text nor the raw bytes appear in the row.
    assert "OTP" not in rows[0].wrapped
    raw = key_service.unwrap_evidence(report.id, rows[0].wrapped)
    assert raw == base64.b64decode(ev)
    assert rows[0].sha256 == hashlib.sha256(raw).hexdigest()


def test_a_forged_message_is_kept_but_never_verified():
    me, them = _people("rep_c@goyo.test", "rep_d@goyo.test", 102, 103)
    mallory = keys(104)
    # Signed by Mallory, but claiming to be "them": the signature check uses
    # the sender key inside the envelope, which is Mallory's -- not them.
    forged = envelope(mallory, recipient=me.ed_pub, text="I am going to hurt you")
    r = _report("rep_c@goyo.test", them.ed_hex, [forged])
    assert r.status_code == 200
    assert r.json()["evidence_verified"] is False
    _, rows = _report_row(r.json()["report_id"])
    assert rows[0].sig_valid is False


def test_a_message_sent_to_someone_else_is_signed_but_not_bound():
    me, them = _people("rep_e@goyo.test", "rep_f@goyo.test", 105, 106)
    elsewhere = keys(107)
    ev = envelope(them, recipient=elsewhere.ed_pub, text="forwarded text")
    r = _report("rep_e@goyo.test", them.ed_hex, [ev])
    assert r.json()["evidence_verified"] is False
    _, rows = _report_row(r.json()["report_id"])
    assert rows[0].sig_valid is True and rows[0].recipient_bound is False


def test_a_request_is_signed_evidence_without_a_recipient():
    me, them = _people("rep_g@goyo.test", "rep_h@goyo.test", 108, 109)
    ev = envelope(them, kind=2, request_hash=b"\x07" * 32,
                  text="hey send money pls")
    r = _report("rep_g@goyo.test", them.ed_hex, [ev], context="request")
    assert r.status_code == 200
    _, rows = _report_row(r.json()["report_id"])
    assert rows[0].kind == "request"
    assert rows[0].sig_valid is True and rows[0].recipient_bound is False


def test_an_unregistered_key_is_reported_without_an_account():
    user("rep_i@goyo.test")
    stranger = keys(110)
    r = _report("rep_i@goyo.test", stranger.ed_hex,
                [envelope(stranger, recipient=b"\x09" * 32, text="hi")])
    assert r.status_code == 200
    report, _ = _report_row(r.json()["report_id"])
    assert report.reported_email is None
    assert report.reported_key == stranger.ed_hex


def test_resending_the_same_report_changes_nothing():
    me, them = _people("rep_j@goyo.test", "rep_k@goyo.test", 111, 112)
    ev = envelope(them, recipient=me.ed_pub, text="again")
    first = _report("rep_j@goyo.test", them.ed_hex, [ev], client_id="abc-123")
    second = _report("rep_j@goyo.test", them.ed_hex, [ev], client_id="abc-123")
    assert first.status_code == second.status_code == 200
    assert first.json() == second.json()
    db = main.SessionLocal()
    try:
        assert db.query(main.SafetyReport).filter(
            main.SafetyReport.reporter_email == "rep_j@goyo.test").count() == 1
    finally:
        db.close()


def test_eleven_reports_in_a_day_is_too_many():
    user("rep_spammer@goyo.test")
    codes = [_report("rep_spammer@goyo.test", f"{i + 1:064x}").status_code
             for i in range(11)]
    assert codes[:10] == [200] * 10
    assert codes[10] == 429


def test_a_fourth_open_report_on_one_person_is_already_covered():
    user("rep_l@goyo.test")
    target = keys(113).ed_hex
    codes = [_report("rep_l@goyo.test", target).status_code for _ in range(4)]
    assert codes == [200, 200, 200, 409]


@pytest.mark.parametrize("change", [
    dict(reason="being annoying"),
    dict(context="broadcast"),
    dict(reported_key="ABC"),
    dict(client_report_id="has spaces!"),
    dict(evidence=["%%%"]),
    dict(evidence=[base64.b64encode(b"\x00" * 5000).decode()]),
    dict(evidence=[base64.b64encode(b"not an envelope").decode()]),
    dict(evidence=[envelope(keys(1), recipient=b"\x09" * 32, text=None,
                            kind=4)]),          # a receipt says nothing
])
def test_malformed_reports_are_refused(change):
    user("rep_bad@goyo.test")
    body = {"client_report_id": uuid.uuid4().hex, "reason": "spam",
            "context": "chat", "reported_key": keys(114).ed_hex,
            "evidence": [], "note": ""}
    body.update(change)
    r = client.post("/api/nearby/reports", json=body,
                    headers=headers("rep_bad@goyo.test"))
    assert r.status_code == 422, r.text


def test_too_much_evidence_is_refused():
    me, them = _people("rep_m@goyo.test", "rep_n@goyo.test", 115, 116)
    ev = [envelope(them, recipient=me.ed_pub, text=f"m{i}",
                   msg_id=bytes([i]) * 16) for i in range(11)]
    assert _report("rep_m@goyo.test", them.ed_hex, ev).status_code == 422


def test_you_cannot_report_your_own_key():
    user("rep_self@goyo.test")
    register(client, "rep_self@goyo.test", keys(117))
    assert _report("rep_self@goyo.test", keys(117).ed_hex).status_code == 422


def test_the_capture_time_is_clamped():
    user("rep_time@goyo.test")
    far_future = (datetime.now() + timedelta(days=400)).isoformat()
    long_ago = (datetime.now() - timedelta(days=400)).isoformat()
    a = _report("rep_time@goyo.test", keys(118).ed_hex, captured_at=far_future)
    b = _report("rep_time@goyo.test", keys(119).ed_hex, captured_at=long_ago)
    ra, _ = _report_row(a.json()["report_id"])
    rb, _ = _report_row(b.json()["report_id"])
    assert ra.captured_at <= (datetime.now() + timedelta(minutes=6)).isoformat()
    assert rb.captured_at >= (datetime.now() - timedelta(days=31)).isoformat()


def test_the_audit_names_the_report_never_the_words():
    me, them = _people("rep_o@goyo.test", "rep_p@goyo.test", 120, 121)
    ev = envelope(them, recipient=me.ed_pub, text="ZebraPassphrase42")
    r = _report("rep_o@goyo.test", them.ed_hex, [ev], note="NoteSecret77")
    db = main.SessionLocal()
    try:
        rows = db.query(main.AuditLog).filter(
            main.AuditLog.action == "nearby_report").all()
        assert any(a.target == f"report:{r.json()['report_id']}" for a in rows)
        assert all("ZebraPassphrase42" not in (a.detail or "")
                   and "NoteSecret77" not in (a.detail or "") for a in rows)
    finally:
        db.close()


def test_signals_attach_only_to_the_reported_key():
    me, them = _people("rep_q@goyo.test", "rep_r@goyo.test", 122, 123)
    r = _report("rep_q@goyo.test", them.ed_hex, signals=[
        {"key": them.ed_hex, "kind": "money_request", "count": 2},
        {"key": keys(124).ed_hex, "kind": "money_request", "count": 2}])
    db = main.SessionLocal()
    try:
        rows = db.query(main.RiskSignal).filter(
            main.RiskSignal.report_id == r.json()["report_id"]).all()
        assert [(s.subject_key, s.kind, s.source) for s in rows] == [
            (them.ed_hex, "money_request", "report")]
    finally:
        db.close()


def test_you_see_only_your_own_reports_and_only_a_status():
    me, them = _people("rep_s@goyo.test", "rep_t@goyo.test", 125, 126)
    mine = _report("rep_s@goyo.test", them.ed_hex,
                   client_id="mine-1").json()["report_id"]
    _report("rep_t@goyo.test", me.ed_hex, client_id="theirs-1")
    got = client.get("/api/nearby/reports/mine",
                     headers=headers("rep_s@goyo.test"))
    assert got.status_code == 200
    items = got.json()["reports"]
    assert [i["report_id"] for i in items] == [mine]
    assert items[0]["status"] == "Received"
    assert items[0]["client_report_id"] == "mine-1"
    assert "rep_t" not in got.text and them.ed_hex not in got.text


def test_reports_need_a_token():
    assert client.post("/api/nearby/reports", json={}).status_code in (401, 422)
    assert client.get("/api/nearby/reports/mine").status_code == 401


# ── Old routes feed the same queue ──────────────────────────────────────────

def _safety_reports(**eq):
    db = main.SessionLocal()
    try:
        q = db.query(main.SafetyReport)
        for k, v in eq.items():
            q = q.filter(getattr(main.SafetyReport, k) == v)
        return q.all()
    finally:
        db.close()


def test_a_legacy_mesh_report_answers_as_before_and_joins_the_queue():
    user("legacy_rep@goyo.test")
    r = client.post("/api/app/mesh-reports", json={
        "reporter_email": "legacy_rep@goyo.test", "node_id": "a1b2c3d4e5f6",
        "peer_name": "Bob", "reason": "Scam or spam", "context": "chat",
        "message_text": "click this link", "captured_at": ""},
        headers=headers("legacy_rep@goyo.test"))
    assert r.status_code == 200 and r.json() == {"status": "received"}
    rows = _safety_reports(reporter_email="legacy_rep@goyo.test")
    assert len(rows) == 1
    assert (rows[0].source, rows[0].reason, rows[0].reported_key) == (
        "nearby_legacy", "spam", "a1b2c3d4e5f6")
    _, ev = _report_row(rows[0].id)
    assert len(ev) == 1 and ev[0].kind == "legacy_text"
    assert ev[0].sig_valid is False
    assert key_service.unwrap_evidence(rows[0].id, ev[0].wrapped) == \
        b"click this link"
    # The legacy route's own idempotency still holds.
    client.post("/api/app/mesh-reports", json={
        "reporter_email": "legacy_rep@goyo.test", "node_id": "a1b2c3d4e5f6",
        "reason": "Other"}, headers=headers("legacy_rep@goyo.test"))
    assert len(_safety_reports(reporter_email="legacy_rep@goyo.test")) == 1


def test_a_connect_report_joins_the_queue_once():
    user("conn_rep@goyo.test")
    user("conn_rep_them@goyo.test")
    db = main.SessionLocal()
    try:
        pid = main._public_id_for(db, db.query(main.ConnectProfile).filter(
            main.ConnectProfile.user_email == "conn_rep_them@goyo.test").first())
    finally:
        db.close()
    for _ in range(2):
        r = client.post("/api/connect/report", json={
            "reporter_email": "conn_rep@goyo.test", "reported_id": pid,
            "reason": "Harassment or abuse"},
            headers=headers("conn_rep@goyo.test"))
        assert r.json() == {"status": "received"}
    rows = _safety_reports(reporter_email="conn_rep@goyo.test")
    assert [(x.source, x.reported_email, x.reason) for x in rows] == [
        ("connect", "conn_rep_them@goyo.test", "harassment")]


def test_a_reported_connect_message_becomes_unverified_evidence():
    user("conn_msg@goyo.test")
    user("conn_msg_them@goyo.test")
    mid = match("conn_msg@goyo.test", "conn_msg_them@goyo.test")
    for text in ("first nasty thing", "second nasty thing"):
        r = client.post("/api/connect/report-message", json={
            "reporter_email": "conn_msg@goyo.test", "match_id": mid,
            "reason": "Harassment or abuse", "message_text": text},
            headers=headers("conn_msg@goyo.test"))
        assert r.json() == {"status": "received"}
    rows = _safety_reports(reporter_email="conn_msg@goyo.test")
    assert len(rows) == 1
    _, ev = _report_row(rows[0].id)
    assert sorted(key_service.unwrap_evidence(rows[0].id, e.wrapped)
                  for e in ev) == [b"first nasty thing", b"second nasty thing"]
    assert all(e.kind == "quote" and not e.sig_valid for e in ev)


# ── The admin queue ─────────────────────────────────────────────────────────

from test_support_nearby import admin_headers  # noqa: E402


def _admin(method, path, **kw):
    return getattr(client, method)(path, headers=admin_headers(), **kw)


def _verified_case(a, b, sa, sb, text):
    me, them = _people(a, b, sa, sb)
    ev = envelope(them, recipient=me.ed_pub, text=text)
    return _report(a, them.ed_hex, [ev]).json()["report_id"], them


def test_only_an_admin_reads_the_queue():
    user("q_plain@goyo.test")
    r = client.get("/api/admin/safety/reports", headers=headers("q_plain@goyo.test"))
    assert r.status_code in (401, 403)
    assert client.get("/api/admin/safety/reports").status_code in (401, 403)


def test_the_queue_filters_counts_and_masks_reporters():
    rid, _ = _verified_case("q_rep@goyo.test", "q_sub@goyo.test", 130, 131,
                            "pay me or else")
    r = _admin("get", "/api/admin/safety/reports?source=nearby&verified=true"
                      "&q=q_sub@goyo.test")
    assert r.status_code == 200, r.text
    body = r.json()
    [item] = [i for i in body["items"] if i["id"] == rid]
    assert item["reporter"] == "q***@goyo.test"
    assert item["reported_email"] == "q_sub@goyo.test"
    assert item["evidence_verified"] is True
    assert "pay me" not in r.text
    assert set(body["counts"]) == {"Open", "Under review", "Actioned",
                                   "Dismissed"}
    assert body["counts"]["Open"] >= 1
    unverified = _admin("get", "/api/admin/safety/reports?verified=false"
                               "&q=q_sub@goyo.test").json()["items"]
    assert rid not in [i["id"] for i in unverified]


def test_the_detail_lists_evidence_without_its_words():
    rid, them = _verified_case("q_det@goyo.test", "q_det_s@goyo.test", 132, 133,
                               "WordsNobodyShouldSee")
    user("q_det_2@goyo.test")
    _report("q_det_2@goyo.test", them.ed_hex)
    r = _admin("get", f"/api/admin/safety/reports/{rid}")
    assert r.status_code == 200
    body = r.json()
    assert "WordsNobodyShouldSee" not in r.text
    assert body["evidence"][0]["sig_valid"] is True
    assert body["evidence"][0]["recipient_bound"] is True
    subject = body["subject"]
    assert subject["distinct_reporters_30d"] == 2
    assert subject["verified_evidence"] >= 1
    assert subject["actions"] == []


def test_viewing_evidence_needs_a_reason_and_is_audited_without_the_text():
    rid, _ = _verified_case("q_view@goyo.test", "q_view_s@goyo.test", 134, 135,
                            "SecretEvidenceText")
    short = _admin("post", f"/api/admin/safety/evidence/{rid}/view",
                   json={"reason": "look"})
    assert short.status_code == 422
    r = _admin("post", f"/api/admin/safety/evidence/{rid}/view",
               json={"reason": "Reviewing harassment report"})
    assert r.status_code == 200, r.text
    [item] = r.json()["items"]
    assert item["text"] == "SecretEvidenceText"
    assert item["sig_valid"] is True and item["sig_recheck"] is True
    db = main.SessionLocal()
    try:
        rows = db.query(main.AuditLog).filter(
            main.AuditLog.action == "evidence_view",
            main.AuditLog.target == f"report:{rid}").all()
        assert len(rows) == 1
        assert rows[0].severity == "warning"
        assert "Reviewing harassment report" in rows[0].detail
        assert "SecretEvidenceText" not in rows[0].detail
    finally:
        db.close()


def test_closing_a_case_schedules_its_evidence_for_deletion():
    rid, _ = _verified_case("q_close@goyo.test", "q_close_s@goyo.test", 136,
                            137, "close me")
    r = _admin("patch", f"/api/admin/safety/reports/{rid}",
               json={"status": "Dismissed", "resolution": "Not a violation"})
    assert r.status_code == 200, r.text
    report, ev = _report_row(rid)
    assert report.resolved_at is not None
    resolved = datetime.fromisoformat(report.resolved_at)
    purge = datetime.fromisoformat(ev[0].purge_after)
    assert timedelta(days=89) < purge - resolved < timedelta(days=91)
    # Reopening cancels the schedule.
    _admin("patch", f"/api/admin/safety/reports/{rid}", json={"status": "Open"})
    report, ev = _report_row(rid)
    assert report.resolved_at is None and ev[0].purge_after is None


def test_an_action_on_a_report_keeps_its_evidence_until_the_appeal_window_ends():
    rid, _ = _verified_case("q_act@goyo.test", "q_act_s@goyo.test", 138, 139,
                            "act on me")
    r = _admin("post", "/api/admin/safety/actions", json={
        "subject_email": "q_act_s@goyo.test", "kind": "connect_restricted",
        "category": "harassment", "reason": "Verified harassment.",
        "duration_days": 200, "report_ids": [rid]})
    assert r.status_code == 200, r.text
    report, ev = _report_row(rid)
    assert report.status == "Actioned"
    resolved = datetime.fromisoformat(report.resolved_at)
    purge = datetime.fromisoformat(ev[0].purge_after)
    # 200 days of restriction + 30 days to appeal.
    assert timedelta(days=229) < purge - resolved < timedelta(days=231)


def test_an_action_cannot_claim_someone_elses_report():
    rid, _ = _verified_case("q_mis@goyo.test", "q_mis_s@goyo.test", 140, 141,
                            "hi")
    user("q_innocent@goyo.test")
    r = _admin("post", "/api/admin/safety/actions", json={
        "subject_email": "q_innocent@goyo.test", "kind": "warning",
        "category": "spam", "reason": "Wrong person entirely.",
        "report_ids": [rid]})
    assert r.status_code == 422


def test_an_unknown_status_is_refused():
    rid, _ = _verified_case("q_st@goyo.test", "q_st_s@goyo.test", 142, 143, "x")
    assert _admin("patch", f"/api/admin/safety/reports/{rid}",
                  json={"status": "Closed"}).status_code == 422


# ── Account deletion ────────────────────────────────────────────────────────

def test_purge_leaves_no_safety_row_that_names_the_person():
    gone, other = "purge_me@goyo.test", "purge_other@goyo.test"
    me, them = _people(gone, other, 150, 151)
    # Everything a person can leave behind in the new tables.
    client.put("/api/nearby/preferences", json={"share_with_matches": False,
                                                "excluded_match_ids": []},
               headers=headers(gone))
    client.post("/api/nearby/blocks", json={"blocks": [{"key": them.ed_hex}]},
                headers=headers(gone))
    client.post("/api/nearby/blocks", json={"blocks": [{"key": me.ed_hex}]},
                headers=headers(other))
    mid = match(gone, other)
    client.put(f"/api/connect/mutes/{mid}", json={}, headers=headers(gone))
    by_them = _report(gone, them.ed_hex,
                      [envelope(them, recipient=me.ed_pub, text="by")])
    about_them = _report(other, me.ed_hex,
                         [envelope(me, recipient=them.ed_pub, text="about")])
    aid = _admin("post", "/api/admin/safety/actions", json={
        "subject_email": gone, "kind": "connect_restricted",
        "category": "spam", "reason": "Sent the same link to many people.",
        "duration_days": 7}).json()["action"]["id"]
    client.post("/api/moderation/appeals",
                json={"action_id": aid, "text": "Please reconsider."},
                headers=headers(gone))

    db = main.SessionLocal()
    try:
        main.purge_personal_data(db, gone, main._account_id(db, gone))
        db.commit()
        tables = (main.NearbyDeviceKey, main.NearbyKeyChallenge,
                  main.NearbyPreference, main.NearbyBlock, main.ConnectMute,
                  main.NearbyLinkConsent, main.SafetyReport, main.RiskSignal,
                  main.ModerationAction, main.ModerationAppeal)
        for model in tables:
            for row in db.query(model):
                for col in model.__table__.columns:
                    assert getattr(row, col.name) != gone, (
                        f"{model.__tablename__}.{col.name} still names them")
        # A report they filed keeps its substance, anonymised...
        kept = db.query(main.SafetyReport).get(by_them.json()["report_id"])
        assert kept is not None
        assert kept.reporter_email == main.ANONYMOUS_ACTOR
        # ...and one about them goes, with its evidence.
        rid = about_them.json()["report_id"]
        assert db.query(main.SafetyReport).get(rid) is None
        assert db.query(main.SafetyEvidence).filter(
            main.SafetyEvidence.report_id == rid).count() == 0
    finally:
        db.close()



def test_two_anonymised_reporters_with_the_same_client_id_both_purge():
    """The phone chooses its report ids, so two people can pick the same one.
    Anonymising both under one address must not collide and stop the purge."""
    for who in ("same_id_1@goyo.test", "same_id_2@goyo.test"):
        user(who)
        assert _report(who, keys(170).ed_hex, client_id="x1").status_code == 200
    db = main.SessionLocal()
    try:
        for who in ("same_id_1@goyo.test", "same_id_2@goyo.test"):
            main.purge_personal_data(db, who, main._account_id(db, who))
            db.commit()
        rows = db.query(main.SafetyReport).filter(
            main.SafetyReport.reporter_email == main.ANONYMOUS_ACTOR).all()
        assert len({r.client_report_id for r in rows}) == len(rows)
    finally:
        db.close()


def test_one_failing_purge_does_not_stop_the_others(monkeypatch):
    db = main.SessionLocal()
    try:
        for who in ("fail_purge@goyo.test", "ok_purge@goyo.test"):
            uid = user(who)
            # Filed against the account, as _soft_delete_account files it --
            # which also marks the account Deleted (an Active one is never
            # erased, whatever a record says).
            db.query(main.User).filter(main.User.id == uid).update(
                {"status": "Deleted"})
            db.add(main.DeletedAccount(email=who, user_id=uid, deleted_at=(
                datetime.now() - timedelta(days=40)).isoformat()))
            db.commit()     # before the next user(): SQLite has one writer
        real = main.purge_personal_data

        def flaky(session, email, *args):
            if email == "fail_purge@goyo.test":
                raise RuntimeError("boom")
            return real(session, email, *args)

        monkeypatch.setattr(main, "purge_personal_data", flaky)
        main.run_deletion_maintenance(db)
        recs = {r.email: r.purged_at for r in db.query(main.DeletedAccount)
                .filter(main.DeletedAccount.email.in_(
                    ["fail_purge@goyo.test", "ok_purge@goyo.test"]))}
        assert recs["fail_purge@goyo.test"] is None
        assert recs["ok_purge@goyo.test"] is not None
    finally:
        db.close()


def test_purge_finds_reports_by_key_and_in_any_case():
    gone = "purge_key@goyo.test"
    user(gone)
    user("purge_key_rep@goyo.test")
    k = keys(171)
    # Reported before their phone ever registered: the report names only a key.
    early = _report("purge_key_rep@goyo.test", k.ed_hex).json()["report_id"]
    register(client, gone, k)
    db = main.SessionLocal()
    try:
        # And a Connect report on the address as the profile spelled it.
        main._feed_safety_queue(db, source="connect",
                                reporter="purge_key_rep@goyo.test",
                                reason="spam",
                                reported_email="Purge_Key@GoYo.test")
        main.purge_personal_data(db, gone, main._account_id(db, gone))
        db.commit()
        assert db.query(main.SafetyReport).get(early) is None
        assert db.query(main.SafetyReport).filter(
            main.func.lower(main.SafetyReport.reported_email) == gone
        ).count() == 0
    finally:
        db.close()


def test_a_queue_failure_never_changes_what_the_old_route_answers(monkeypatch):
    user("quiet_feed@goyo.test")

    def explode(*a, **kw):
        raise RuntimeError("queue down")

    monkeypatch.setattr(main, "_feed_safety_queue", explode)
    r = client.post("/api/app/mesh-reports", json={
        "reporter_email": "quiet_feed@goyo.test", "node_id": "feedfeedfeed",
        "reason": "Other"}, headers=headers("quiet_feed@goyo.test"))
    assert r.status_code == 200 and r.json() == {"status": "received"}


def test_searching_the_queue_never_finds_a_report_by_its_reporter():
    rid, _ = _verified_case("q_secret_rep@goyo.test", "q_secret_sub@goyo.test",
                            172, 173, "x")
    by_reporter = _admin("get", "/api/admin/safety/reports?q=q_secret_rep")
    by_subject = _admin("get", "/api/admin/safety/reports?q=q_secret_sub")
    assert rid not in [i["id"] for i in by_reporter.json()["items"]]
    assert rid in [i["id"] for i in by_subject.json()["items"]]



def test_connect_reports_do_not_use_up_the_nearby_daily_cap():
    user("cap_mixed@goyo.test")
    db = main.SessionLocal()
    try:
        for i in range(12):
            main._feed_safety_queue(db, source="connect",
                                    reporter="cap_mixed@goyo.test",
                                    reason="spam",
                                    reported_email=f"someone{i}@goyo.test")
    finally:
        db.close()
    assert _report("cap_mixed@goyo.test", keys(174).ed_hex).status_code == 200
