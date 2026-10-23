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

from test_support_nearby import use_scratch_db

_DB = use_scratch_db(__file__)

import key_service  # noqa: E402
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from test_support_nearby import (drop_scratch_db, ensure_ca,  # noqa: E402
                                 envelope, headers, keys, match, register,
                                 user)

client = TestClient(main.app)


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
