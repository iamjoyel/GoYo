"""What the server does with the photo safety check's answer, and the review
queue behind it (owner request, 2026-11-27).

- A visit photo the check rejects is refused and never stored; one it is
  unsure of, or could not check, is stored but held ("pending"): its owner
  sees it, nobody else does, until an admin approves it.
- The app's own verdict (client_verdict) only ever makes it stricter.
- A profile or Connect picture has no hidden state, so unsure is refused too;
  a check that could not run lets it through.
- Travellers report other people's photos (violence and gore, which the
  model does not cover); three reports hide one until an admin looks.
- Admins approve or reject what is waiting; a rejection deletes the photo the
  way its owner's own delete does. The audit never carries an address.

image_safety.check is scripted here (the real model is test_image_safety's).
"""
import io
import json
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_photo_review.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
for _var in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
             "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
             "GOYO_R2_PUBLIC_BASE", "GOYO_CF_ZONE_ID", "GOYO_CF_PURGE_TOKEN",
             "GOYO_RESEND_API_KEY"):
    os.environ[_var] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
import image_safety  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from PIL import Image  # noqa: E402

client = TestClient(main.app)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


class FakeR2:
    def __init__(self):
        self.puts = []
        self.deleted = []

    def put_object(self, **kw):
        self.puts.append(kw)

    def delete_object(self, Bucket, Key):
        self.deleted.append(Key)


@pytest.fixture(autouse=True)
def r2(monkeypatch):
    fake = FakeR2()
    monkeypatch.setattr(main, "_USE_R2", True)
    monkeypatch.setattr(main, "_r2_client", lambda: fake)
    monkeypatch.setattr(main, "R2_BUCKET", "test-bucket")
    monkeypatch.setattr(main, "R2_PUBLIC_BASE", "https://media.example.test")
    monkeypatch.setattr(main.cdn_purge, "configured", lambda: False)
    return fake


@pytest.fixture(autouse=True)
def _no_background_sweeps(monkeypatch):
    monkeypatch.setattr(main, "run_scheduled_maintenance", lambda force=False: {})
    monkeypatch.setattr(main, "run_media_deletion_sweep", lambda: {})


@pytest.fixture(autouse=True)
def _clean_db():
    db = main.SessionLocal()
    # A report opens a case; its rows go first. SQLite reuses a deleted
    # report's id, and a conversation left behind would collide with the
    # next case to get it.
    for model in (main.CaseEvent, main.InternalNote, main.CaseFile,
                  main.SupportConversation, main.SupportMessage,
                  main.PhotoReport, main.ConnectNotification,
                  main.MediaDeletionJob,
                  main.VisitPhoto, main.PlaceVisit, main.ConnectProfile,
                  main.Place, main.User):
        db.query(model).delete()
    db.query(main.AuditLog).delete()
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()
    yield


SCORES = {
    "safe": {"drawings": 0.0, "hentai": 0.0, "neutral": 0.99, "porn": 0.0,
             "sexy": 0.01},
    "uncertain": {"drawings": 0.0, "hentai": 0.1, "neutral": 0.5, "porn": 0.3,
                  "sexy": 0.1},
    "rejected": {"drawings": 0.0, "hentai": 0.1, "neutral": 0.0, "porn": 0.85,
                 "sexy": 0.05},
}


@pytest.fixture
def check(monkeypatch):
    """Script the safety check: check.answer = "safe" | "uncertain" |
    "rejected" | "unchecked"."""
    class Script:
        answer = "safe"
        seen = 0
    script = Script()

    def fake(img):
        script.seen += 1
        if script.answer == "unchecked":
            return "unchecked", None
        return script.answer, dict(SCORES[script.answer])
    monkeypatch.setattr(image_safety, "check", fake)
    return script


# ── fixtures ─────────────────────────────────────────────────────────────────

OWNER = "review_owner@x.com"
VIEWER = "review_viewer@x.com"
ADMIN = "review_admin@x.com"
REPORTERS = [f"review_rep{i}@x.com" for i in range(4)]


def _user(db, email, role="User"):
    u = main.User(user_name=email.split("@")[0].replace(".", "_"), email=email,
                  password="x", role=role, status="Active", joined="2026-01-01")
    db.add(u)
    db.flush()
    return u


_coords = iter(range(1, 10_000))


def _setup():
    db = main.SessionLocal()
    users = {e: _user(db, e) for e in [OWNER, VIEWER, *REPORTERS]}
    _user(db, ADMIN, role="Admin")
    n = next(_coords)
    place = main.Place(place_name="Cliff Walk", latitude=30.0 + n * 0.01,
                       longitude=40.0 + n * 0.01, description="x", rating=0,
                       num_ratings=0, status="approved", created_at="2026-01-01")
    db.add(place)
    db.flush()
    db.add(main.PlaceVisit(user_email=OWNER, place_id=place.id,
                           visited_at="2026-01-02", user_id=users[OWNER].id,
                           owner_state="owned"))
    db.commit()
    ids = {"place": place.id,
           "auth": {e: (u.id, u.email_since) for e, u in users.items()}}
    db.close()
    return ids


def _h(ids, email):
    uid, es = ids["auth"][email]
    token = main.create_session_token(email, 0, uid=uid, es=es)
    return {"Authorization": f"Bearer {token}"}


def _admin():
    return {"Authorization":
            f"Bearer {main.create_session_token(ADMIN, amr='otp')}"}


def _jpeg(colour=(20, 140, 90)):
    buf = io.BytesIO()
    Image.new("RGB", (640, 480), colour).save(buf, "JPEG")
    return buf.getvalue()


def _gif():
    buf = io.BytesIO()
    frames = [Image.new("RGB", (64, 64), c) for c in ((200, 0, 0), (0, 200, 0))]
    frames[0].save(buf, "GIF", save_all=True, append_images=frames[1:],
                   duration=100, loop=0)
    return buf.getvalue()


def _add(ids, extra=None, data=b"", name="a.jpg", mime="image/jpeg"):
    form = {"user_email": OWNER}
    form.update(extra or {})
    return client.post(f"/api/app/places/{ids['place']}/photos", data=form,
                       files={"file": (name, data or _jpeg(), mime)},
                       headers=_h(ids, OWNER))


def _wall(ids, email=None):
    r = client.get(f"/api/app/places/{ids['place']}/photos",
                   headers=_h(ids, email) if email else {})
    assert r.status_code == 200, r.text
    return r.json()


def _photo(photo_id):
    db = main.SessionLocal()
    try:
        return db.query(main.VisitPhoto).filter(main.VisitPhoto.id == photo_id).first()
    finally:
        db.close()


def _audit_rows(action):
    db = main.SessionLocal()
    try:
        return [(a.actor, a.target, a.detail) for a in db.query(main.AuditLog)
                .filter(main.AuditLog.action == action).all()]
    finally:
        db.close()


# ── the upload gate ──────────────────────────────────────────────────────────

def test_a_rejected_visit_photo_is_refused_and_never_stored(check, r2):
    ids = _setup()
    check.answer = "rejected"
    r = _add(ids)
    assert r.status_code == 400
    assert "content guidelines" in r.json()["detail"]
    assert r2.puts == [], "nothing reaches storage"
    db = main.SessionLocal()
    assert db.query(main.VisitPhoto).count() == 0
    db.close()
    rows = _audit_rows("photo_refused")
    assert len(rows) == 1
    assert OWNER not in json.dumps(rows), "the audit names the account id only"
    assert '"porn": 0.85' in rows[0][2]


def test_a_safe_visit_photo_is_shown_to_everyone(check):
    ids = _setup()
    r = _add(ids)
    assert r.status_code == 200, r.text
    assert r.json()["review"] is False
    assert [p["id"] for p in _wall(ids)] == [r.json()["id"]]
    assert _wall(ids, OWNER)[0]["status"] == "approved"
    assert "status" not in _wall(ids, VIEWER)[0], "only the owner is told"


@pytest.mark.parametrize("answer", ["uncertain", "unchecked"])
def test_an_unsure_or_unchecked_photo_is_held_for_its_owner_only(check, answer):
    ids = _setup()
    check.answer = answer
    r = _add(ids)
    assert r.status_code == 200, r.text
    assert r.json()["review"] is True
    pid = r.json()["id"]
    assert _photo(pid).moderation_status == "pending"
    assert _wall(ids) == [], "signed out: not there"
    assert _wall(ids, VIEWER) == [], "another traveller: not there"
    mine = _wall(ids, OWNER)
    assert [(p["id"], p["status"]) for p in mine] == [(pid, "pending")]


def test_the_apps_verdict_only_makes_it_stricter(check):
    ids = _setup()
    check.answer = "safe"
    held = _add(ids, {"client_verdict": "uncertain"})
    assert held.json()["review"] is True
    assert json.loads(_photo(held.json()["id"]).moderation_info)["client"] == "uncertain"
    # A modified app saying "safe" changes nothing the server found.
    check.answer = "uncertain"
    still = _add(ids, {"client_verdict": "safe"})
    assert still.json()["review"] is True
    check.answer = "rejected"
    assert _add(ids, {"client_verdict": "safe"}).status_code == 400


def test_a_gif_is_judged_by_its_first_frame(check):
    ids = _setup()
    check.answer = "uncertain"
    r = _add(ids, data=_gif(), name="a.gif", mime="image/gif")
    assert r.status_code == 200, r.text
    assert check.seen == 1
    assert r.json()["review"] is True


def test_held_photos_count_towards_the_limit(check):
    ids = _setup()
    check.answer = "uncertain"
    for _ in range(main.VISIT_PHOTO_LIMIT):
        assert _add(ids).status_code == 200
    assert _add(ids).status_code == 400


def test_a_replace_is_judged_afresh(check):
    ids = _setup()
    pid = _add(ids).json()["id"]
    check.answer = "uncertain"
    r = client.put(f"/api/app/places/{ids['place']}/photos/{pid}",
                   files={"file": ("b.jpg", _jpeg((90, 90, 90)), "image/jpeg")},
                   headers=_h(ids, OWNER))
    assert r.status_code == 200, r.text
    assert r.json()["review"] is True
    assert _wall(ids, VIEWER) == []
    check.answer = "rejected"
    r = client.put(f"/api/app/places/{ids['place']}/photos/{pid}",
                   files={"file": ("c.jpg", _jpeg((10, 10, 10)), "image/jpeg")},
                   headers=_h(ids, OWNER))
    assert r.status_code == 400
    assert _photo(pid) is not None, "a refused replace leaves the photo as it was"


def test_profile_picture_refuses_rejected_and_unsure_but_not_unchecked(check):
    ids = _setup()
    for answer, code in (("rejected", 400), ("uncertain", 400),
                         ("unchecked", 200), ("safe", 200)):
        check.answer = answer
        r = client.post("/api/app/user/profile-image", data={"email": OWNER},
                        files={"file": ("p.jpg", _jpeg(), "image/jpeg")},
                        headers=_h(ids, OWNER))
        assert r.status_code == code, (answer, r.text)
    assert _audit_rows("photo_unchecked"), "a check that could not run is noted"


def test_admin_uploads_are_not_checked(check):
    _setup()
    check.answer = "rejected"
    r = client.post("/api/admin/upload",
                    files={"file": ("a.jpg", _jpeg(), "image/jpeg")},
                    headers=_admin())
    assert r.status_code == 200, r.text
    assert check.seen == 0


# ── reports ──────────────────────────────────────────────────────────────────

def _report(ids, pid, email, reason="explicit"):
    return client.post(f"/api/app/places/{ids['place']}/photos/{pid}/report",
                       json={"reason": reason}, headers=_h(ids, email))


def _reports(needs_reply=True):
    r = client.get("/api/admin/photo-reports",
                   params={"needs_reply": needs_reply}, headers=_admin())
    assert r.status_code == 200, r.text
    return r.json()


def _reply(report_id, text="Thanks, we have removed it."):
    return client.post(f"/api/admin/photo-reports/{report_id}/reply",
                       json={"text": text}, headers=_admin())


def _bell(ids, email):
    r = client.get(f"/api/connect/notifications/{email}", headers=_h(ids, email))
    assert r.status_code == 200, r.text
    return r.json()["notifications"]


def test_the_reasons_are_the_ones_the_app_lists():
    # lib/services/visit_photos.dart (kPhotoReportReasons) has the same keys
    # in the same order; its own test pins them there. Keys are stored, so one
    # that has shipped is never renamed.
    assert main.PHOTO_REPORT_REASONS == {
        "wrong_place": "Wrong place",
        "poor_quality": "Poor image quality",
        "explicit": "Pornography or explicit content",
        "hate_violence": "Hate speech or graphic violence",
        "spam": "Spam",
        "legal": "Copyright or legal issue",
    }


def test_a_report_needs_a_reason_from_the_list(check):
    ids = _setup()
    pid = _add(ids).json()["id"]
    assert _report(ids, pid, VIEWER, reason="because").status_code == 400
    assert client.post(f"/api/app/places/{ids['place']}/photos/{pid}/report",
                       headers=_h(ids, VIEWER)).status_code == 422
    assert _reports()["total"] == 0
    assert _report(ids, pid, VIEWER, reason="wrong_place").status_code == 200
    row = _reports()["reports"][0]
    assert (row["reason"], row["reason_label"]) == ("wrong_place", "Wrong place")


def test_a_poor_photo_is_never_hidden_by_reports(check):
    ids = _setup()
    pid = _add(ids).json()["id"]
    for who, reason in zip(REPORTERS, ("poor_quality", "wrong_place",
                                       "poor_quality", "explicit")):
        assert _report(ids, pid, who, reason=reason).status_code == 200
    assert [p["id"] for p in _wall(ids, VIEWER)] == [pid], \
        "four reports, one of them serious: still shown"


def test_the_admin_reads_every_report_and_sees_no_address(check):
    ids = _setup()
    pid = _add(ids).json()["id"]
    _report(ids, pid, REPORTERS[0], reason="legal")
    _report(ids, pid, REPORTERS[1], reason="spam")
    body = _reports()
    assert body["total"] == body["waiting"] == 2
    assert [r["reason"] for r in body["reports"]] == ["spam", "legal"]
    row = body["reports"][0]
    assert row["place_name"] == "Cliff Walk" and row["photo_id"] == pid
    assert row["image_url"].startswith("/uploads/")
    assert row["reporter_id"] == ids["auth"][REPORTERS[1]][0]
    assert "@" not in json.dumps(body)
    queue = client.get("/api/admin/photo-review", headers=_admin()).json()
    assert queue[0]["report_reasons"] == [
        {"reason": "Spam", "count": 1},
        {"reason": "Copyright or legal issue", "count": 1}]
    for method, url in (("get", "/api/admin/photo-reports"),
                        ("post", "/api/admin/photo-reports/1/reply")):
        kw = {"json": {"text": "x"}} if method == "post" else {}
        assert getattr(client, method)(
            url, headers=_h(ids, VIEWER), **kw).status_code in (401, 403)


def test_a_reply_reaches_only_the_traveller_who_reported(check, monkeypatch):
    pushes = []
    monkeypatch.setattr(main, "_push_to_devices",
                        lambda db, who, kind, payload: pushes.append(
                            (list(who), kind, payload)))
    ids = _setup()
    pid = _add(ids).json()["id"]
    _report(ids, pid, REPORTERS[0])
    _report(ids, pid, REPORTERS[1])
    rid = next(r["id"] for r in _reports()["reports"]
               if r["reporter_id"] == ids["auth"][REPORTERS[0]][0])
    r = _reply(rid, "  We checked the photo and removed it. Thank you.  ")
    assert r.status_code == 200, r.text

    note = _bell(ids, REPORTERS[0])
    assert len(note) == 1
    assert note[0]["type"] == "admin" and note[0]["pinned"] is True
    assert note[0]["payload"]["body"] == "We checked the photo and removed it. Thank you."
    assert note[0]["payload"]["kind"] == "photo_report_reply"
    assert _bell(ids, REPORTERS[1]) == [], "the other reporter was not answered"
    assert _bell(ids, OWNER) == [], "the photo's owner is not told"
    # The push says there is a reply; a lock screen does not show it.
    assert pushes == [([REPORTERS[0]], "admin", {
        "title": "About the photo you reported",
        "body": "Open GoYo to read our reply."})]

    assert _reply(rid).status_code == 409, "one answer per report"
    assert len(_bell(ids, REPORTERS[0])) == 1
    assert _reports()["total"] == 1, "answered ones leave the waiting list"
    done = next(x for x in _reports(False)["reports"] if x["id"] == rid)
    assert done["reply"].startswith("We checked") and done["replied_at"]
    rows = _audit_rows("photo_report_reply")
    assert len(rows) == 1 and REPORTERS[0] not in json.dumps(rows)


def test_a_reply_must_say_something_and_fit(check):
    ids = _setup()
    _report(ids, _add(ids).json()["id"], VIEWER)
    rid = _reports()["reports"][0]["id"]
    assert _reply(rid, "   ").status_code == 400
    assert _reply(rid, "x" * 601).status_code == 400, "refused, not cut short"
    assert _reply(999999).status_code == 404
    assert _bell(ids, VIEWER) == []
    assert _reply(rid, "x" * 600).status_code == 200


def test_a_reply_that_cannot_arrive_is_refused(check):
    ids = _setup()
    _report(ids, _add(ids).json()["id"], VIEWER)
    rid = _reports()["reports"][0]["id"]

    def set_(**kw):
        db = main.SessionLocal()
        db.query(main.User).filter(main.User.email == VIEWER).update(kw)
        db.commit()
        db.close()
    for off, back in (({"notif_in_app": False}, {"notif_in_app": True}),
                      ({"status": "Suspended"}, {"status": "Active"})):
        set_(**off)
        r = _reply(rid)
        assert r.status_code == 409 and "can't reach" in r.json()["detail"]
        assert _reports()["total"] == 1, "still waiting: nobody was told"
        set_(**back)
    assert _reply(rid).status_code == 200


def test_a_report_can_be_settled_without_a_reply_and_answered_later(check):
    ids = _setup()
    _report(ids, _add(ids).json()["id"], VIEWER, reason="poor_quality")
    rid = _reports()["reports"][0]["id"]
    url = f"/api/admin/photo-reports/{rid}/settle"
    assert client.post(url, headers=_h(ids, VIEWER)).status_code in (401, 403)
    assert client.post(url, headers=_admin()).status_code == 200
    assert client.post(url, headers=_admin()).status_code == 200
    assert _reports()["total"] == _reports()["waiting"] == 0
    assert _reports(False)["reports"][0]["settled"] is True
    assert _bell(ids, VIEWER) == [], "nobody is told"
    assert len(_audit_rows("photo_report_settled")) == 1
    assert _reply(rid).status_code == 200
    assert len(_bell(ids, VIEWER)) == 1


def test_replacing_a_photo_hidden_by_reports_does_not_bring_it_back(check):
    ids = _setup()
    pid = _add(ids).json()["id"]
    for who in REPORTERS[:3]:
        assert _report(ids, pid, who, reason="hate_violence").status_code == 200
    assert _wall(ids, VIEWER) == []

    def replace():
        r = client.put(f"/api/app/places/{ids['place']}/photos/{pid}",
                       files={"file": ("b.jpg", _jpeg(), "image/jpeg")},
                       headers=_h(ids, OWNER))
        assert r.status_code == 200, r.text
        return r.json()["review"]
    assert replace() is True, "the same picture again: an admin still looks"
    assert replace() is True, "and again"
    assert _wall(ids, VIEWER) == []
    assert [p["id"] for p in client.get("/api/admin/photo-review",
                                        headers=_admin()).json()] == [pid]
    client.post(f"/api/admin/photo-review/{pid}/approve", headers=_admin())
    assert replace() is False, "decided: the next one is judged afresh"


def test_a_report_outlives_its_photo_and_can_still_be_answered(check):
    ids = _setup()
    pid = _add(ids).json()["id"]
    _report(ids, pid, VIEWER, reason="legal")
    assert client.post(f"/api/admin/photo-review/{pid}/reject",
                       headers=_admin()).status_code == 200
    row = _reports()["reports"][0]
    assert (row["photo_id"], row["image_url"], row["outcome"]) == (None, None, "removed")
    assert row["place_name"] == "Cliff Walk"
    assert _reply(row["id"]).status_code == 200
    assert len(_bell(ids, VIEWER)) == 1
    # SQLite gives the next photo the old id: no report may follow it there.
    again = _add(ids).json()["id"]
    assert _report(ids, again, VIEWER).status_code == 200


def test_a_kept_photo_closes_its_reports_and_a_replaced_one_can_be_reported_again(
        check):
    ids = _setup()
    pid = _add(ids).json()["id"]
    _report(ids, pid, VIEWER)
    client.post(f"/api/admin/photo-review/{pid}/approve", headers=_admin())
    assert _reports()["reports"][0]["outcome"] == "kept"
    assert _report(ids, pid, VIEWER).status_code == 409, "decided: not again"
    r = client.put(f"/api/app/places/{ids['place']}/photos/{pid}",
                   files={"file": ("b.jpg", _jpeg((9, 9, 9)), "image/jpeg")},
                   headers=_h(ids, OWNER))
    assert r.status_code == 200, r.text
    assert _report(ids, pid, VIEWER).status_code == 200, "a different picture"


def test_deleting_the_spot_keeps_its_reports(check):
    ids = _setup()
    _report(ids, _add(ids).json()["id"], VIEWER, reason="legal")
    r = client.delete(f"/api/admin/places/{ids['place']}", headers=_admin())
    assert r.status_code == 200, r.text
    row = _reports()["reports"][0]
    assert row["place_name"] == "Cliff Walk" and row["outcome"] == "removed"


def test_reports_one_each_not_your_own_and_three_hide_a_photo(check):
    ids = _setup()
    pid = _add(ids).json()["id"]
    assert _report(ids, pid, OWNER).status_code == 400
    assert _report(ids, pid, REPORTERS[0]).status_code == 200
    assert _report(ids, pid, REPORTERS[0]).status_code == 409
    assert client.post(f"/api/app/places/{ids['place']}/photos/{pid}/report",
                       json={"reason": "explicit"}).status_code == 401
    assert [p["id"] for p in _wall(ids, VIEWER)] == [pid], "one report: still shown"
    assert _report(ids, pid, REPORTERS[1]).status_code == 200
    assert _report(ids, pid, REPORTERS[2]).status_code == 200
    assert _wall(ids, VIEWER) == [], "three reports: held until an admin looks"
    assert _wall(ids, OWNER)[0]["status"] == "pending"
    assert _report(ids, pid, REPORTERS[3]).status_code == 404


def test_a_held_photo_cannot_be_reported(check):
    ids = _setup()
    check.answer = "uncertain"
    pid = _add(ids).json()["id"]
    assert _report(ids, pid, REPORTERS[0]).status_code == 404


# ── the admin queue ──────────────────────────────────────────────────────────

def test_the_queue_lists_held_and_reported_photos_without_addresses(check):
    ids = _setup()
    check.answer = "uncertain"
    held = _add(ids).json()["id"]
    check.answer = "safe"
    reported = _add(ids).json()["id"]
    quiet = _add(ids).json()["id"]
    _report(ids, reported, REPORTERS[0])
    r = client.get("/api/admin/photo-review", headers=_admin())
    assert r.status_code == 200, r.text
    rows = {row["id"]: row for row in r.json()}
    assert set(rows) == {held, reported}
    assert quiet not in rows
    assert rows[held]["pending"] is True and rows[held]["verdict"] == "uncertain"
    assert rows[reported]["reports"] == 1 and rows[reported]["pending"] is False
    assert rows[held]["place_name"] == "Cliff Walk"
    assert "@" not in json.dumps(r.json())
    assert client.get("/api/admin/photo-review",
                      headers=_h(ids, VIEWER)).status_code in (401, 403)


def test_the_queue_says_which_check_held_a_photo(check, monkeypatch):
    ids = _setup()
    # The CLIP check found possible violence: held, and the queue says why.
    monkeypatch.setattr(image_safety, "check", lambda img: (
        "uncertain", {**SCORES["safe"], "violence": 0.8, "nudity": 0.02}))
    pid = _add(ids).json()["id"]
    row = next(r for r in client.get("/api/admin/photo-review",
                                     headers=_admin()).json() if r["id"] == pid)
    assert row["flags"] == ["violence"]
    assert row["pending"] is True


def test_approve_shows_it_and_leaves_the_queue(check):
    ids = _setup()
    check.answer = "uncertain"
    pid = _add(ids).json()["id"]
    r = client.post(f"/api/admin/photo-review/{pid}/approve", headers=_admin())
    assert r.status_code == 200, r.text
    assert [p["id"] for p in _wall(ids, VIEWER)] == [pid]
    assert client.get("/api/admin/photo-review", headers=_admin()).json() == []
    assert _audit_rows("visit_photo_approve")[0][1] == "Cliff Walk"


def test_reject_deletes_the_photo_and_queues_its_files(check, r2):
    ids = _setup()
    check.answer = "uncertain"
    added = _add(ids).json()
    _report_ids = added["id"]
    r = client.post(f"/api/admin/photo-review/{added['id']}/reject",
                    headers=_admin())
    assert r.status_code == 200, r.text
    assert _photo(added["id"]) is None
    db = main.SessionLocal()
    jobs = db.query(main.MediaDeletionJob).all()
    assert [j.reason for j in jobs] == ["visit_photo_rejected"]
    db.close()
    rows = _audit_rows("visit_photo_reject")
    assert rows and OWNER not in json.dumps(rows)
    assert client.post(f"/api/admin/photo-review/{added['id']}/approve",
                       headers=_admin()).status_code == 404
    assert _report_ids


def test_deleting_your_own_reported_photo_closes_its_reports(check):
    ids = _setup()
    pid = _add(ids).json()["id"]
    _report(ids, pid, REPORTERS[0])
    assert client.delete(f"/api/app/places/{ids['place']}/photos/{pid}",
                         headers=_h(ids, OWNER)).status_code == 200
    db = main.SessionLocal()
    left = db.query(main.PhotoReport).one()
    assert (left.photo_id, left.outcome) == (None, "removed")
    db.close()
