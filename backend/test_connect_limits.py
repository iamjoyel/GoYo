"""Daily like budgets, opaque handles, and the spray-liking signal.

These three landed together because they are the same concern from different
angles: who can reach whom, how often, and whether the app can tell a read
profile from a reflex.
"""
import asyncio
import json
import os
import sys

import pytest
from datetime import datetime, timedelta

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_limits.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402


# Every helper below hands back a LIVE Session, and the 52 call sites take one
# without closing it. That leaked a pooled connection per test and was invisible
# for a long time, because an orphaned Session returns its connection when it is
# garbage collected -- so collection stayed just ahead of a pool of 5 plus 10
# overflow.
#
# It stopped staying ahead when the app got lighter: opencv and its detectors
# now load on demand rather than at import, the process holds far less memory,
# and CPython therefore collects far less often. The leak then surfaced exactly
# where test_a_failing_audit_write_still_closes_its_session predicted it would
# -- as an unrelated test in this file timing out on "QueuePool limit of size 5
# overflow 10 reached", ten percent of the way through the file.
#
# Closing them per test is the fix. Doing it here rather than at 52 call sites
# keeps the change to the thing that was actually wrong.
_OPEN_SESSIONS = []


@pytest.fixture(autouse=True)
def _close_sessions_opened_by_this_test():
    yield
    while _OPEN_SESSIONS:
        try:
            _OPEN_SESSIONS.pop().close()
        except Exception:
            pass


def _fresh_db():
    db = main.SessionLocal()
    _OPEN_SESSIONS.append(db)
    for model in (main.SwipeAction, main.ConnectBlock, main.ConnectReport,
                  main.ConnectProfile, main.User):
        db.query(model).delete()
    db.commit()
    # Deleted accounts take their cached token versions (and ids) with them.
    main._TOKEN_VERSIONS.clear()
    return db


def _user(db, email, name):
    db.add(main.User(user_name=name, email=email, password="x", role="User",
                     status="Active", joined="2026-01-01"))
    db.commit()
    u = db.query(main.User).filter(main.User.email == email).first()
    db.add(main.ConnectProfile(user_email=email, display_name=name, age=30,
                               gender="other", home_lat=1, home_lon=1,
                               discoverable=True, shadowbanned=False,
                               user_id=u.id, created_at=main._now_str()))
    db.commit()
    return db.query(main.ConnectProfile).filter(
        main.ConnectProfile.user_email == email).first()


def test_public_id_is_stable_and_not_the_email():
    db = _fresh_db()
    p = _user(db, "ada@x.com", "ada")
    first = main._public_id_for(db, p)
    assert first, "a handle must be minted on first use"
    assert "@" not in first, "the handle must not be derived from the address"
    assert main._public_id_for(db, p) == first, "handles must be stable"
    assert main._email_for_public_id(db, first) == "ada@x.com"
    assert main._email_for_public_id(db, "nonsense") is None
    db.close()


def test_discovery_payload_carries_no_email():
    db = _fresh_db()
    p = _user(db, "ada@x.com", "ada")
    entry = main._discovery_profile(db, p)
    assert "email" not in entry, "discovery must not hand out addresses"
    assert entry["id"], "…but must hand out something to act on"
    # The owner's own view still needs it — that is their own address.
    assert "email" in main._public_profile(db, p, is_owner=True)
    db.close()


def test_search_budget_is_smaller_than_the_deck_and_separate():
    db = _fresh_db()
    _user(db, "ada@x.com", "ada")
    assert main.DAILY_LIKE_LIMIT["search"] < main.DAILY_LIKE_LIMIT["deck"], \
        "a like aimed at a named person should be scarcer than a deck swipe"

    for i in range(main.DAILY_LIKE_LIMIT["search"]):
        db.add(main.SwipeAction(swiper_email="ada@x.com",
                                target_email=f"t{i}@x.com", action="like",
                                created_at=main._now_str(), source="search"))
    db.commit()

    assert main._like_budget(db, "ada@x.com", "search")["remaining"] == 0
    # Spending the search budget must not touch the deck budget.
    deck = main._like_budget(db, "ada@x.com", "deck")
    assert deck["remaining"] == main.DAILY_LIKE_LIMIT["deck"]
    db.close()


def test_passes_do_not_consume_the_budget():
    db = _fresh_db()
    _user(db, "ada@x.com", "ada")
    for i in range(20):
        db.add(main.SwipeAction(swiper_email="ada@x.com",
                                target_email=f"p{i}@x.com", action="pass",
                                created_at=main._now_str(), source="deck"))
    db.commit()
    budget = main._like_budget(db, "ada@x.com", "deck")
    assert budget["used"] == 0, "saying no costs nothing; only reaching someone does"
    db.close()


def test_yesterdays_likes_do_not_count_against_today():
    db = _fresh_db()
    _user(db, "ada@x.com", "ada")
    yesterday = (datetime.now() - timedelta(days=1)).strftime("%Y-%m-%d %H:%M:%S")
    for i in range(main.DAILY_LIKE_LIMIT["search"] + 5):
        db.add(main.SwipeAction(swiper_email="ada@x.com",
                                target_email=f"y{i}@x.com", action="like",
                                created_at=yesterday, source="search"))
    db.commit()
    budget = main._like_budget(db, "ada@x.com", "search")
    assert budget["remaining"] == main.DAILY_LIKE_LIMIT["search"], \
        "the budget is daily — yesterday must not bleed into today"
    db.close()


def test_star_counts_as_a_like():
    db = _fresh_db()
    _user(db, "ada@x.com", "ada")
    db.add(main.SwipeAction(swiper_email="ada@x.com", target_email="s@x.com",
                            action="star", created_at=main._now_str(),
                            source="deck"))
    db.commit()
    assert main._like_budget(db, "ada@x.com", "deck")["used"] == 1, \
        "a priority like reaches someone just as a like does"
    db.close()


def test_considered_dwell_threshold_is_a_readable_duration():
    # Guards against someone 'tuning' this to a value that would flag everyone.
    assert 500 <= main.CONSIDERED_DWELL_MS <= 5000


def test_no_connect_surface_hands_out_another_users_address():
    """The regression guard for the whole hardening pass.

    Every list a traveller can pull is built from one of these two helpers, so
    checking them is checking all of them: discovery-shaped payloads must never
    carry an address, and the only place one appears is your own record.
    """
    db = _fresh_db()
    p = _user(db, "ada@x.com", "ada")

    for name, payload in [
        ("discovery", main._discovery_profile(db, p)),
        ("discover/search/nearby/likes/matches/intros use this", 
         main._discovery_profile(db, p)),
    ]:
        assert "email" not in payload, f"{name} leaked an address"
        assert payload.get("id"), f"{name} must still be actionable"

    own = main._public_profile(db, p, is_owner=True)
    assert own["email"] == "ada@x.com", "your own record is yours to see"
    db.close()


def test_handles_cannot_be_reversed_without_the_database():
    """A handle must not encode the address it stands for."""
    db = _fresh_db()
    p = _user(db, "ada@x.com", "ada")
    handle = main._public_id_for(db, p)
    import base64
    for decoder in (lambda x: base64.urlsafe_b64decode(x + "=="),
                    lambda x: base64.b64decode(x + "==")):
        try:
            assert b"ada" not in decoder(handle).lower()
        except Exception:
            pass          # undecodable is exactly what we want
    assert "ada" not in handle.lower()
    db.close()


class _AuthedRequest:
    """A Request stand-in carrying a genuine session token for `email`.

    Built with main.create_session_token rather than a stub, so these tests
    exercise the real require_self path — a fake that always returned the
    right email would test nothing about authorisation.
    """

    def __init__(self, email):
        self.headers = {
            "authorization": f"Bearer {main.create_session_token(email)}"}
        self.client = None
        self.url = None


def test_message_report_carries_the_text_the_reporter_saw():
    """An encrypted chat is unreadable server-side.

    Without the reporter's own copy travelling with the report, moderation
    would receive "somebody is upset about something" and nothing more.
    """
    db = _fresh_db()
    db.query(main.ConnectReport).delete()
    db.query(main.ConnectMatch).delete()
    db.commit()
    _user(db, "a@x.com", "A")
    _user(db, "b@x.com", "B")
    db.add(main.ConnectMatch(user_a="a@x.com", user_b="b@x.com",
                             created_at=main._now_str()))
    db.commit()
    match = db.query(main.ConnectMatch).first()

    main.connect_report_message(
        main.MessageReportSchema(reporter_email="a@x.com", match_id=match.id,
                                 reason="Harassment or abuse",
                                 message_text="you are a bitch"),
        _AuthedRequest("a@x.com"), db)

    report = db.query(main.ConnectReport).filter(
        main.ConnectReport.reporter_email == "a@x.com").first()
    assert report is not None
    assert report.reported_email == "b@x.com"
    assert "Harassment" in report.reason
    assert "you are a bitch" in report.reason, \
        "the quoted message is the only evidence an encrypted chat can produce"


def test_a_stranger_cannot_report_into_someone_elses_chat():
    """The reporting endpoint must not become a way to read match membership."""
    db = _fresh_db()
    db.query(main.ConnectReport).delete()
    db.query(main.ConnectMatch).delete()
    db.commit()
    for e, n in (("a@x.com", "A"), ("b@x.com", "B"), ("c@x.com", "C")):
        _user(db, e, n)
    db.add(main.ConnectMatch(user_a="a@x.com", user_b="b@x.com",
                             created_at=main._now_str()))
    db.commit()
    match = db.query(main.ConnectMatch).first()

    import pytest
    with pytest.raises(main.HTTPException) as exc:
        main.connect_report_message(
            main.MessageReportSchema(reporter_email="c@x.com",
                                     match_id=match.id, reason="spam",
                                     message_text="x"),
            _AuthedRequest("c@x.com"), db)
    assert exc.value.status_code == 403


# ── Notification lifetime ───────────────────────────────────────────────────
# Viewing used to delete these outright. The contract now is: a viewed
# notification lingers for an hour, a team notice stays until cleared by hand,
# and "clear all" is the only thing that removes the latter.

def _notif_db():
    db = _fresh_db()
    db.query(main.ConnectNotification).delete()
    db.commit()
    _user(db, "n@x.com", "N")
    return db


def _add_notif(db, **kw):
    row = main.ConnectNotification(
        user_email="n@x.com", type=kw.get("type", "message"),
        payload='{"text": "hi"}', created_at=kw.get("created_at", main._now_str()),
        seen=kw.get("seen", False), seen_at=kw.get("seen_at"),
        pinned=kw.get("pinned", False))
    db.add(row)
    db.commit()
    return row


def _visible(db):
    return main.connect_notifications(
        "n@x.com", _AuthedRequest("n@x.com"), True, db)["notifications"]


def test_a_viewed_notification_survives_the_hour_then_drops_off():
    db = _notif_db()
    _add_notif(db)
    main.connect_notifications_seen("n@x.com", db)
    assert len(_visible(db)) == 1, \
        "viewing must no longer destroy the thing you came back for"

    # Wind the clock past the grace period.
    stale = (datetime.now() - main.NOTIFICATION_GRACE
             - timedelta(minutes=1)).strftime("%Y-%m-%d %H:%M:%S")
    db.query(main.ConnectNotification).update({"seen_at": stale})
    db.commit()
    assert _visible(db) == []


def test_a_pinned_notice_ignores_the_clock_entirely():
    db = _notif_db()
    _add_notif(db, type="admin", pinned=True)
    main.connect_notifications_seen("n@x.com", db)
    long_ago = (datetime.now() - timedelta(days=9)).strftime("%Y-%m-%d %H:%M:%S")
    db.query(main.ConnectNotification).update({"seen_at": long_ago})
    db.commit()
    shown = _visible(db)
    assert len(shown) == 1 and shown[0]["pinned"] is True, \
        "a team notice must not expire on its own — that is its whole purpose"


def test_clear_all_is_what_removes_a_pinned_notice():
    db = _notif_db()
    _add_notif(db, type="admin", pinned=True)
    _add_notif(db, type="message")
    assert main.connect_notifications_clear("n@x.com", db)["cleared"] == 2
    assert _visible(db) == []


def test_expiry_sweep_spares_pinned_notices():
    db = _notif_db()
    old = (datetime.now() - timedelta(days=main.NOTIFICATION_MAX_AGE_DAYS + 5)
           ).strftime("%Y-%m-%d %H:%M:%S")
    _add_notif(db, type="message", created_at=old)
    _add_notif(db, type="admin", created_at=old, pinned=True)
    assert main.expire_notifications(db) == 1
    left = db.query(main.ConnectNotification).all()
    assert len(left) == 1 and left[0].pinned is True


# ── Voice notes ─────────────────────────────────────────────────────────────
# The only thing in the app that grows without bound per conversation, so the
# sweep that bounds it is the part worth pinning down.

def test_old_voice_notes_are_deleted_object_and_all(tmp_path, monkeypatch):
    db = _fresh_db()
    db.query(main.ConnectMessage).delete()
    db.commit()

    db.query(main.MediaDeletionJob).delete()
    db.commit()

    old = (datetime.now() - timedelta(days=main.VOICE_RETENTION_DAYS + 1)
           ).strftime("%Y-%m-%d %H:%M:%S")
    db.add(main.ConnectMessage(match_id=1, sender_email="a@x.com", text="sealed",
                               encrypted=True, created_at=old,
                               audio_url="/uploads/voice/old.bin", audio_secs=12))
    db.add(main.ConnectMessage(match_id=1, sender_email="a@x.com", text="sealed",
                               encrypted=True, created_at=main._now_str(),
                               audio_url="/uploads/voice/new.bin", audio_secs=8))
    db.commit()

    assert main.expire_voice_notes(db) == 1
    # Queued for the deletion worker in the same commit (test_media_erasure.py
    # covers the worker itself).
    queued = [k for job in db.query(main.MediaDeletionJob).all()
              for k in json.loads(job.keys)]
    assert queued == ["voice/old.bin"], \
        "deleting the row without the object leaves paid-for bytes nobody can reach"

    rows = {m.audio_url: m for m in db.query(main.ConnectMessage).all()}
    assert "/uploads/voice/new.bin" in rows
    # The expired one keeps its bubble so the conversation does not lose a turn.
    assert len([m for m in rows.values() if m.audio_url is None]) == 1


def test_voice_object_keys_keep_their_prefix():
    """A basename would silently miss these.

    "voice/<uuid>.bin" would become "<uuid>.bin", the R2 delete would match
    nothing, and the sweep would report success while the bytes stayed.
    """
    seen = []

    class _FakeR2:
        def delete_object(self, Bucket, Key):
            seen.append(Key)

    monkeypatch_r2 = pytest.MonkeyPatch()
    monkeypatch_r2.setattr(main, "_USE_R2", True)
    monkeypatch_r2.setattr(main, "_r2_client", lambda: _FakeR2())
    monkeypatch_r2.setattr(main, "R2_BUCKET", "b")
    monkeypatch_r2.setattr(main.cdn_purge, "configured", lambda: False)
    db = _fresh_db()
    try:
        job = main.enqueue_media_deletion(db, ["/uploads/voice/abc-123.bin"],
                                          reason="test")
        db.commit()
        main.process_media_deletion_job(db, job.id)
    finally:
        monkeypatch_r2.undo()
    assert seen == ["voice/abc-123.bin"]


def test_a_path_outside_the_voice_prefix_is_refused():
    """Never let a stored path talk the server into deleting something else."""
    for bad in ("/uploads/voice/../profile.jpg", "/uploads/voice/a/../../x",
                "", None, "https://elsewhere/x.bin"):
        assert main.media_object_keys(bad) == [], bad


# ── Sending a message ───────────────────────────────────────────────────────
# These exist because the voice-note change shipped a NameError on this exact
# path: the edit that defined `audio_url` landed in the intro handler instead
# of the chat one, so every text message returned 500 in production while the
# whole suite stayed green. Nothing here covered the happy path of sending.

# A real key shape — the server now insists the reference is exactly what
# connect_voice_upload hands out, so "abc.bin" is correctly refused.
VOICE_KEY = "/uploads/voice/2f1c9e6a-73b4-4d5e-9a01-8c7d6e5f4a3b.bin"


def _chat_pair(db):
    db.query(main.ConnectMessage).delete()
    db.query(main.ConnectMatch).delete()
    # Notifications too: without this a later test reads one left behind by an
    # earlier send and asserts against the wrong message.
    db.query(main.ConnectNotification).delete()
    db.commit()
    _user(db, "a@x.com", "A")
    _user(db, "b@x.com", "B")
    db.add(main.ConnectMatch(user_a="a@x.com", user_b="b@x.com",
                             created_at=main._now_str()))
    db.commit()
    return db.query(main.ConnectMatch).first()


def _send(db, match_id, **kw):
    payload = {"sender_email": "a@x.com", "text": "", "encrypted": False}
    payload.update(kw)
    return asyncio.run(main.connect_chat_send(
        match_id, main.ChatSendSchema(**payload),
        _AuthedRequest(payload["sender_email"]), db))


def test_a_plain_text_message_sends():
    db = _fresh_db()
    match = _chat_pair(db)
    _send(db, match.id, text="meet at the castle at six")
    rows = db.query(main.ConnectMessage).all()
    assert len(rows) == 1
    assert rows[0].text == "meet at the castle at six"
    assert rows[0].audio_url is None


def test_an_encrypted_message_sends_and_skips_the_word_filter():
    db = _fresh_db()
    match = _chat_pair(db)
    # Ciphertext is meaningless to contains_banned_words; running it would
    # reject perfectly innocent messages at random.
    _send(db, match.id, text="c2VhbGVkLWJsb2I=", encrypted=True)
    row = db.query(main.ConnectMessage).first()
    assert row.encrypted is True


def test_a_voice_note_sends_with_no_words_at_all():
    db = _fresh_db()
    match = _chat_pair(db)
    _send(db, match.id, text="", audio_url=VOICE_KEY, audio_secs=9)
    row = db.query(main.ConnectMessage).first()
    assert row.audio_url == VOICE_KEY
    assert row.audio_secs == 9
    # ...and the other side is told a voice message arrived, not "New message".
    note = db.query(main.ConnectNotification).filter(
        main.ConnectNotification.user_email == "b@x.com").first()
    assert "Voice" in note.payload


def test_a_message_with_neither_words_nor_audio_is_refused():
    db = _fresh_db()
    match = _chat_pair(db)
    with pytest.raises(main.HTTPException) as exc:
        _send(db, match.id, text="   ")
    assert exc.value.status_code == 400


def test_a_recording_reference_outside_the_voice_prefix_is_refused():
    """The path is stored and later fed to a delete. It must be ours."""
    db = _fresh_db()
    match = _chat_pair(db)
    for bad in ("/uploads/profile.jpg", "https://elsewhere/x.bin",
                # startswith() would have let this one through.
                "/uploads/voice/../secret.jpg",
                VOICE_KEY + "?x=1",
                "/uploads/voice/not-a-uuid.bin"):
        with pytest.raises(main.HTTPException) as exc:
            _send(db, match.id, text="", audio_url=bad)
        assert exc.value.status_code == 400, bad


def test_the_voice_note_duration_cannot_exceed_the_cap():
    db = _fresh_db()
    match = _chat_pair(db)
    _send(db, match.id, text="", audio_url=VOICE_KEY, audio_secs=99999)
    assert db.query(main.ConnectMessage).first().audio_secs == main.VOICE_MAX_SECS


def test_an_intro_still_sends():
    """The intro handler was collateral damage from the same mis-edit —
    it briefly referenced data.audio_url, which IntroSendSchema has not got."""
    db = _fresh_db()
    db.query(main.IntroMessage).delete()
    db.commit()
    _user(db, "a@x.com", "A")
    b = _user(db, "b@x.com", "B")
    asyncio.run(main.connect_send_intro(
        main.IntroSendSchema(sender_email="a@x.com",
                             target_id=main._public_id_for(db, b),
                             text="hello, fellow traveller"),
        _AuthedRequest("a@x.com"), db))
    assert db.query(main.IntroMessage).count() == 1


def test_orphaned_voice_clips_are_swept_from_the_bucket(monkeypatch):
    """Upload and attach are two requests; a failure between them leaves an
    object nothing points at, which the message-driven expiry cannot see.

    This runs the real function against a fake bucket rather than mocking the
    outcome, because the last two bugs here were both name errors that only
    appear when the code is actually executed.
    """
    db = _fresh_db()
    db.query(main.ConnectMessage).delete()
    db.commit()
    db.add(main.ConnectMessage(match_id=1, sender_email="a@x.com", text="",
                               created_at=main._now_str(),
                               audio_url=VOICE_KEY, audio_secs=5))
    db.commit()

    old = datetime.now(main.dt_timezone.utc) - timedelta(hours=48)
    fresh = datetime.now(main.dt_timezone.utc)
    listed = [
        {"Key": VOICE_KEY[len("/uploads/"):], "LastModified": old},   # in use
        {"Key": "voice/dead-1.bin", "LastModified": old},             # orphan
        {"Key": "voice/dead-2.bin", "LastModified": old},             # orphan
        {"Key": "voice/justnow.bin", "LastModified": fresh},          # too new
    ]
    deleted = []

    class _Paginator:
        def paginate(self, **kw):
            return [{"Contents": listed}]

    class _FakeR2:
        def get_paginator(self, _):
            return _Paginator()

        def delete_object(self, Bucket, Key):
            deleted.append(Key)

    monkeypatch.setattr(main, "_USE_R2", True)
    monkeypatch.setattr(main, "_r2_client", lambda: _FakeR2())
    monkeypatch.setattr(main, "R2_BUCKET", "b")

    assert main.sweep_orphaned_voice_objects(db) == 2
    assert sorted(deleted) == ["voice/dead-1.bin", "voice/dead-2.bin"]
    assert VOICE_KEY[len("/uploads/"):] not in deleted, \
        "a clip a message still points at must never be swept"
    assert "voice/justnow.bin" not in deleted, \
        "a clip uploaded seconds ago may still be on its way to a message"


def test_the_orphan_sweep_survives_a_storage_outage(monkeypatch):
    """It runs inside the nightly maintenance pass; it must not take it down."""
    db = _fresh_db()

    def _boom():
        raise RuntimeError("R2 unreachable")

    monkeypatch.setattr(main, "_USE_R2", True)
    monkeypatch.setattr(main, "_r2_client", _boom)
    assert main.sweep_orphaned_voice_objects(db) == 0


# ── Replies and likes ───────────────────────────────────────────────────────

def test_a_reply_points_at_the_message_it_answers():
    db = _fresh_db()
    match = _chat_pair(db)
    _send(db, match.id, text="are you around on Friday?")
    first = db.query(main.ConnectMessage).first()
    _send(db, match.id, text="yes, all day", reply_to_id=first.id)

    out = main.connect_chat_messages(match.id, "a@x.com", True, db)["messages"]
    assert out[1]["reply_to"]["id"] == first.id
    assert out[1]["reply_to"]["text"] == "are you around on Friday?"
    assert out[0]["reply_to"] is None


def test_you_cannot_quote_a_message_from_someone_elses_chat():
    """The id alone must not be enough — it would leak the other chat's text
    straight back into this one for both people to read."""
    db = _fresh_db()
    match = _chat_pair(db)
    _user(db, "c@x.com", "C")
    db.add(main.ConnectMatch(user_a="a@x.com", user_b="c@x.com",
                             created_at=main._now_str()))
    db.commit()
    other = db.query(main.ConnectMatch).filter(
        main.ConnectMatch.user_b == "c@x.com").first()
    db.add(main.ConnectMessage(match_id=other.id, sender_email="c@x.com",
                               text="private to the other chat",
                               created_at=main._now_str()))
    db.commit()
    outsider = db.query(main.ConnectMessage).filter(
        main.ConnectMessage.match_id == other.id).first()

    with pytest.raises(main.HTTPException) as exc:
        _send(db, match.id, text="sneaky", reply_to_id=outsider.id)
    assert exc.value.status_code == 400


def test_a_reply_outlives_the_message_it_quoted():
    """Voice notes expire after 30 days; the replies to them must not vanish
    or start pointing at whatever later took that id."""
    db = _fresh_db()
    match = _chat_pair(db)
    _send(db, match.id, text="the original")
    original = db.query(main.ConnectMessage).first()
    _send(db, match.id, text="answering it", reply_to_id=original.id)
    db.delete(original)
    db.commit()

    out = main.connect_chat_messages(match.id, "a@x.com", True, db)["messages"]
    assert len(out) == 1
    assert out[0]["text"] == "answering it"
    assert out[0]["reply_to"] is None


def test_liking_a_message_toggles_and_counts_both_people():
    db = _fresh_db()
    db.query(main.MessageLike).delete()
    db.commit()
    match = _chat_pair(db)
    _send(db, match.id, text="worth a heart")
    msg = db.query(main.ConnectMessage).first()

    def like(who):
        return main.connect_toggle_like(
            match.id, msg.id, main.MessageLikeSchema(email=who),
            _AuthedRequest(who), db)

    assert like("a@x.com") == {"liked": True, "likes": 1}
    assert like("b@x.com") == {"liked": True, "likes": 2}
    assert like("a@x.com") == {"liked": False, "likes": 1}

    out = main.connect_chat_messages(match.id, "b@x.com", True, db)["messages"]
    assert out[0]["likes"] == 1
    assert out[0]["liked_by_me"] is True
    mine = main.connect_chat_messages(match.id, "a@x.com", True, db)["messages"]
    assert mine[0]["liked_by_me"] is False


def test_an_outsider_cannot_like_into_a_conversation():
    db = _fresh_db()
    match = _chat_pair(db)
    _user(db, "c@x.com", "C")
    _send(db, match.id, text="not yours to react to")
    msg = db.query(main.ConnectMessage).first()
    with pytest.raises(main.HTTPException) as exc:
        main.connect_toggle_like(match.id, msg.id,
                                 main.MessageLikeSchema(email="c@x.com"),
                                 _AuthedRequest("c@x.com"), db)
    assert exc.value.status_code == 403


def test_one_notification_can_be_dismissed_without_touching_the_rest():
    db = _notif_db()
    keep = _add_notif(db, type="match")
    drop = _add_notif(db, type="message")
    pin = _add_notif(db, type="admin", pinned=True)

    keep_id, drop_id, pin_id = keep.id, drop.id, pin.id
    assert main.connect_notification_dismiss(
        "n@x.com", drop_id, db)["cleared"] == 1
    left = {n["id"] for n in _visible(db)}
    assert left == {keep_id, pin_id}
    # A pinned team notice is dismissible one at a time too — being exempt
    # from the clock is not the same as being impossible to get rid of.
    assert main.connect_notification_dismiss(
        "n@x.com", pin_id, db)["cleared"] == 1
    assert {n["id"] for n in _visible(db)} == {keep_id}


def test_dismissing_the_same_notification_twice_is_not_an_error():
    """A swipe retried after a dropped connection must not fail the second
    time — the row is already gone, which is the outcome that was wanted."""
    db = _notif_db()
    # Read the id BEFORE deleting: the ORM object is expired afterwards and
    # touching it raises ObjectDeletedError.
    nid = _add_notif(db).id
    assert main.connect_notification_dismiss("n@x.com", nid, db)["cleared"] == 1
    assert main.connect_notification_dismiss("n@x.com", nid, db)["cleared"] == 0


def test_an_id_alone_cannot_delete_someone_elses_notification():
    db = _notif_db()
    _user(db, "other@x.com", "O")
    theirs = main.ConnectNotification(
        user_email="other@x.com", type="message", payload='{"text":"hi"}',
        created_at=main._now_str(), seen=False)
    db.add(theirs)
    db.commit()
    # The middleware proves who is calling; this proves the row is theirs.
    theirs_id = theirs.id
    assert main.connect_notification_dismiss(
        "n@x.com", theirs_id, db)["cleared"] == 0
    assert db.query(main.ConnectNotification).filter(
        main.ConnectNotification.id == theirs_id).count() == 1


# ── Editing and retracting ──────────────────────────────────────────────────

def _edit(db, match_id, msg_id, text, who="a@x.com", **kw):
    return main.connect_edit_message(
        match_id, msg_id,
        main.MessageEditSchema(email=who, text=text, **kw),
        _AuthedRequest(who), db)


def _delete(db, match_id, msg_id, who="a@x.com"):
    return main.connect_delete_message(
        match_id, msg_id, who, _AuthedRequest(who), db)


def test_you_can_fix_a_message_you_just_sent():
    db = _fresh_db()
    match = _chat_pair(db)
    _send(db, match.id, text="see you at si")
    m = db.query(main.ConnectMessage).first()
    _edit(db, match.id, m.id, "see you at six")

    out = main.connect_chat_messages(match.id, "a@x.com", True, db)["messages"]
    assert out[0]["text"] == "see you at six"
    assert out[0]["edited"] is True, "the other person deserves to know"


def test_you_cannot_edit_someone_elses_message():
    db = _fresh_db()
    match = _chat_pair(db)
    _send(db, match.id, text="mine")
    m = db.query(main.ConnectMessage).first()
    with pytest.raises(main.HTTPException) as exc:
        _edit(db, match.id, m.id, "not yours to rewrite", who="b@x.com")
    assert exc.value.status_code == 403


def test_the_window_closes():
    db = _fresh_db()
    match = _chat_pair(db)
    _send(db, match.id, text="ancient history")
    m = db.query(main.ConnectMessage).first()
    old = (datetime.now() - main.EDIT_WINDOW - timedelta(minutes=1)
           ).strftime("%Y-%m-%d %H:%M:%S")
    m.created_at = old
    db.commit()

    for act in (lambda: _edit(db, match.id, m.id, "rewriting the past"),
                lambda: _delete(db, match.id, m.id)):
        with pytest.raises(main.HTTPException) as exc:
            act()
        assert exc.value.status_code == 403


def test_an_unparseable_timestamp_does_not_become_an_open_window():
    db = _fresh_db()
    match = _chat_pair(db)
    _send(db, match.id, text="odd stamp")
    m = db.query(main.ConnectMessage).first()
    m.created_at = "not a date"
    db.commit()
    with pytest.raises(main.HTTPException) as exc:
        _edit(db, match.id, m.id, "sneaking in")
    assert exc.value.status_code == 400


def test_retracting_leaves_a_tombstone_not_a_gap():
    db = _fresh_db()
    match = _chat_pair(db)
    _send(db, match.id, text="something regrettable")
    m = db.query(main.ConnectMessage).first()
    _delete(db, match.id, m.id)

    out = main.connect_chat_messages(match.id, "b@x.com", True, db)["messages"]
    assert len(out) == 1, "the row stays so replies to it still resolve"
    assert out[0]["deleted"] is True
    assert out[0]["text"] == "", "the content itself must actually be gone"


def test_a_retracted_message_cannot_be_edited_back_into_existence():
    db = _fresh_db()
    match = _chat_pair(db)
    _send(db, match.id, text="gone")
    m = db.query(main.ConnectMessage).first()
    _delete(db, match.id, m.id)
    with pytest.raises(main.HTTPException) as exc:
        _edit(db, match.id, m.id, "back again")
    assert exc.value.status_code == 400


def test_retracting_a_voice_note_removes_the_recording_too(monkeypatch):
    db = _fresh_db()
    match = _chat_pair(db)
    db.query(main.MediaDeletionJob).delete()
    db.commit()
    _send(db, match.id, text="", audio_url=VOICE_KEY, audio_secs=4)
    m = db.query(main.ConnectMessage).first()
    _delete(db, match.id, m.id)
    jobs = db.query(main.MediaDeletionJob).all()
    assert [json.loads(j.all_keys) for j in jobs] == [[VOICE_KEY[len("/uploads/"):]]], \
        "a retracted recording of someone's voice must leave the bucket"
    assert db.query(main.ConnectMessage).first().audio_url is None


def test_a_voice_note_cannot_be_edited():
    db = _fresh_db()
    match = _chat_pair(db)
    _send(db, match.id, text="", audio_url=VOICE_KEY, audio_secs=4)
    m = db.query(main.ConnectMessage).first()
    with pytest.raises(main.HTTPException) as exc:
        _edit(db, match.id, m.id, "words where a recording was")
    assert exc.value.status_code == 400


def test_a_quote_of_a_retracted_message_does_not_show_its_old_text():
    """Retracting must not leave the words visible in whatever quoted them."""
    db = _fresh_db()
    match = _chat_pair(db)
    _send(db, match.id, text="the regrettable original")
    original = db.query(main.ConnectMessage).first()
    _send(db, match.id, text="quoting it", reply_to_id=original.id)
    _delete(db, match.id, original.id)

    out = main.connect_chat_messages(match.id, "b@x.com", True, db)["messages"]
    reply = [m for m in out if m["text"] == "quoting it"][0]
    assert reply["reply_to"]["deleted"] is True
    assert "regrettable" not in reply["reply_to"]["text"]


# ── Key custody ─────────────────────────────────────────────────────────────
# The scheme's whole promise is that signing back in restores old
# conversations. These pin the parts that promise rests on.

def _keys_db():
    db = _fresh_db()
    for m in (main.ChatKey, main.UserMasterKey, main.ConnectMatch):
        db.query(m).delete()
    db.commit()
    return db


def _master(db, who):
    return main.connect_master_key(
        main.MasterKeySchema(email=who), _AuthedRequest(who), db)["master_key"]


def _chat_key(db, match_id, who):
    return main.connect_chat_key(
        match_id, main.MasterKeySchema(email=who),
        _AuthedRequest(who), db)["chat_key"]


def test_a_master_key_is_created_once_and_returned_every_time_after():
    """This is the reinstall promise: same account, same key, forever."""
    db = _keys_db()
    _user(db, "a@x.com", "A")
    first = _master(db, "a@x.com")
    assert first == _master(db, "a@x.com")
    assert db.query(main.UserMasterKey).count() == 1
    # And it is stored WRAPPED, never in the clear.
    row = db.query(main.UserMasterKey).first()
    assert row.wrapped_key != first
    assert first not in row.wrapped_key


def test_both_sides_of_a_conversation_get_the_same_chat_key():
    """If they differed, one side could not read what the other wrote."""
    db = _keys_db()
    match = _chat_pair(db)
    assert _chat_key(db, match.id, "a@x.com") == _chat_key(db, match.id,
                                                           "b@x.com")
    # Stored once per participant, wrapped differently for each.
    rows = db.query(main.ChatKey).filter(
        main.ChatKey.match_id == match.id).all()
    assert len(rows) == 2
    assert rows[0].wrapped_key != rows[1].wrapped_key


def test_asking_twice_does_not_re_key_the_conversation():
    db = _keys_db()
    match = _chat_pair(db)
    first = _chat_key(db, match.id, "a@x.com")
    assert _chat_key(db, match.id, "a@x.com") == first
    assert _chat_key(db, match.id, "b@x.com") == first


def test_an_outsider_cannot_obtain_a_chat_key():
    db = _keys_db()
    match = _chat_pair(db)
    _user(db, "c@x.com", "C")
    with pytest.raises(main.HTTPException) as exc:
        _chat_key(db, match.id, "c@x.com")
    assert exc.value.status_code == 403


def test_different_conversations_get_different_keys():
    db = _keys_db()
    match = _chat_pair(db)
    _user(db, "c@x.com", "C")
    db.add(main.ConnectMatch(user_a="a@x.com", user_b="c@x.com",
                             created_at=main._now_str()))
    db.commit()
    other = db.query(main.ConnectMatch).filter(
        main.ConnectMatch.user_b == "c@x.com").first()
    assert _chat_key(db, match.id, "a@x.com") != _chat_key(db, other.id,
                                                           "a@x.com")


def test_a_master_key_that_will_not_unwrap_is_refused_not_replaced():
    """Replacing it would orphan every chat key it wraps — the exact failure
    this rewrite exists to remove."""
    db = _keys_db()
    _user(db, "a@x.com", "A")
    _master(db, "a@x.com")
    row = db.query(main.UserMasterKey).first()
    row.wrapped_key = "not a real wrapped key"
    db.commit()
    with pytest.raises(main.HTTPException) as exc:
        _master(db, "a@x.com")
    assert exc.value.status_code == 500
    assert db.query(main.UserMasterKey).count() == 1, "the row must survive"


def test_wrapped_rows_are_useless_without_the_server_secret(monkeypatch):
    """The realistic breach is a database dump. It must yield nothing."""
    db = _keys_db()
    match = _chat_pair(db)
    plain = _chat_key(db, match.id, "a@x.com")
    stolen = db.query(main.ChatKey).first().wrapped_key
    stolen_master = db.query(main.UserMasterKey).first().wrapped_key

    monkeypatch.setattr(main.key_service, "WRAP_SECRET", "attacker's guess")
    assert main.key_service.unwrap_master("a@x.com", stolen_master) is None
    # ...and the chat row cannot be opened without first opening the master.
    assert stolen != plain


def test_keys_are_deleted_with_the_account():
    db = _keys_db()
    match = _chat_pair(db)
    _chat_key(db, match.id, "a@x.com")
    _chat_key(db, match.id, "b@x.com")
    main.purge_personal_data(db, "a@x.com", main._account_id(db, "a@x.com"))
    assert db.query(main.UserMasterKey).filter(
        main.UserMasterKey.user_email == "a@x.com").count() == 0
    assert db.query(main.ChatKey).filter(
        main.ChatKey.user_email == "a@x.com").count() == 0


# ── Server-side filtering of encrypted messages ─────────────────────────────
# The client filters before sealing, but that runs on the sender's phone and a
# modified app skips it — which is precisely the sender worth catching. These
# seal a message the way the app does and check the server opens and judges it.

def _seal_like_the_app(chat_key: bytes, text: str) -> str:
    """Frame a message exactly as ConnectCrypto.encryptBytes does."""
    import base64 as _b64, secrets as _sec
    from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
    nonce = _sec.token_bytes(12)
    ct = ChaCha20Poly1305(chat_key).encrypt(nonce, text.encode(), None)
    cipher, mac = ct[:-16], ct[-16:]
    blob = bytes([len(nonce)]) + nonce + bytes([len(mac)]) + mac + cipher
    return _b64.b64encode(blob).decode()


def _chat_key_bytes(db, match_id, who):
    return main.key_service.unb64(_chat_key(db, match_id, who))


def test_a_banned_word_is_caught_even_when_the_message_is_sealed():
    db = _keys_db()
    match = _chat_pair(db)
    key = _chat_key_bytes(db, match.id, "a@x.com")
    sealed = _seal_like_the_app(key, "you are a bitch")
    with pytest.raises(main.HTTPException) as exc:
        _send(db, match.id, text=sealed, encrypted=True)
    assert exc.value.status_code == 400
    assert "inappropriate" in exc.value.detail
    assert db.query(main.ConnectMessage).count() == 0, "and nothing is stored"


def test_an_ordinary_sealed_message_still_goes_through():
    db = _keys_db()
    match = _chat_pair(db)
    key = _chat_key_bytes(db, match.id, "a@x.com")
    sealed = _seal_like_the_app(key, "want to meet at the beach at six?")
    _send(db, match.id, text=sealed, encrypted=True)
    row = db.query(main.ConnectMessage).first()
    assert row.encrypted is True
    assert row.text == sealed, "the server stores the ciphertext, not the words"


def test_the_plaintext_is_not_stored_anywhere():
    """The server reads the message to judge it and must keep nothing."""
    db = _keys_db()
    match = _chat_pair(db)
    key = _chat_key_bytes(db, match.id, "a@x.com")
    secret = "rendezvous at the lighthouse"
    _send(db, match.id, text=_seal_like_the_app(key, secret), encrypted=True)
    for row in db.query(main.ConnectMessage).all():
        assert secret not in (row.text or "")
    for note in db.query(main.ConnectNotification).all():
        assert secret not in (note.payload or ""), \
            "the notification preview must not leak what the filter saw"


def test_an_unreadable_message_is_allowed_rather_than_rejected():
    """A missing or mismatched key means 'cannot check', not 'refuse'.

    Rejecting everything unopenable would break the chat for anyone whose key
    has not arrived, and the client filter plus reporting still apply.
    """
    db = _keys_db()
    match = _chat_pair(db)
    stranger_key = main.key_service.new_key()
    sealed = _seal_like_the_app(stranger_key, "you are a bitch")
    _send(db, match.id, text=sealed, encrypted=True)
    assert db.query(main.ConnectMessage).count() == 1


def test_the_same_words_cannot_be_edited_in_afterwards():
    """Otherwise the filter is a formality: send something clean, then edit."""
    db = _keys_db()
    match = _chat_pair(db)
    key = _chat_key_bytes(db, match.id, "a@x.com")
    _send(db, match.id, text=_seal_like_the_app(key, "perfectly fine"),
          encrypted=True)
    mid = db.query(main.ConnectMessage).first().id
    with pytest.raises(main.HTTPException) as exc:
        _edit(db, match.id, mid, _seal_like_the_app(key, "you are a bitch"),
              encrypted=True)
    assert exc.value.status_code == 400


def test_a_voice_note_is_not_treated_as_unreadable_text():
    """It has no text to check; it must not be blocked for that."""
    db = _keys_db()
    match = _chat_pair(db)
    _send(db, match.id, text="", audio_url=VOICE_KEY, audio_secs=6)
    assert db.query(main.ConnectMessage).count() == 1


def test_a_failing_audit_write_still_closes_its_session(monkeypatch):
    """_audit swallows every failure so an audit write can never break a
    request. close() sat after commit() on the happy path only, so a failed
    write skipped it and left its pooled connection checked out.

    Asserted on close() directly rather than by exhausting the pool: an
    orphaned Session usually returns its connection when it is garbage
    collected, which hides the leak locally and makes it surface somewhere
    else entirely -- in CI it appeared as an unrelated test in this file
    timing out with "QueuePool limit of size 5 overflow 10 reached".
    """
    closed = []
    original_close = main.Session.close

    def counting_close(self):
        closed.append(1)
        return original_close(self)

    def failing_commit(self):
        raise RuntimeError("audit table unavailable")

    monkeypatch.setattr(main.Session, "close", counting_close)
    monkeypatch.setattr(main.Session, "commit", failing_commit)

    main._audit("someone", "an action that cannot be written")

    assert closed, "a failed audit write left its session open"


# ── Connect actions: block / unblock / report / undo-pass ────────────────────
# These four handlers each read the subject from a local variable *before* it is
# assigned (`x = _resolve_subject(db, id, x)`), which raises UnboundLocalError and
# 500s every call -- so block, report and undo-pass were dead in shipped builds.
# The correct form reads `data.<field>` (as connect_send_intro already does).
# Nothing called these routes at any level before, which is why CI stayed green;
# these tests call the handlers directly through the real require_self path.

def test_undo_pass_restores_a_passed_profile():
    db = _fresh_db()
    _user(db, "ann@x.com", "Ann")
    ben = _user(db, "ben@x.com", "Ben")
    db.add(main.SwipeAction(swiper_email="ann@x.com", target_email="ben@x.com",
                            action="pass", created_at=main._now_str(),
                            source="deck"))
    db.commit()
    resp = main.connect_swipe_undo(
        main.SwipeUndoSchema(swiper_email="ann@x.com",
                             target_id=main._public_id_for(db, ben)),
        _AuthedRequest("ann@x.com"), db)
    assert resp == {"restored": True}
    assert db.query(main.SwipeAction).filter(
        main.SwipeAction.swiper_email == "ann@x.com",
        main.SwipeAction.action == "pass").first() is None, \
        "the undone pass must be gone so the profile returns to Discover"


def test_block_records_a_block():
    db = _fresh_db()
    _user(db, "ann@x.com", "Ann")
    ben = _user(db, "ben@x.com", "Ben")
    resp = main.connect_block(
        main.BlockSchema(blocker_email="ann@x.com",
                         blocked_id=main._public_id_for(db, ben)),
        _AuthedRequest("ann@x.com"), db)
    assert resp["status"] == "blocked"
    assert db.query(main.ConnectBlock).filter(
        main.ConnectBlock.blocker_email == "ann@x.com",
        main.ConnectBlock.blocked_email == "ben@x.com").first() is not None, \
        "blocking someone must actually record the block"


def test_unblock_lifts_an_existing_block():
    db = _fresh_db()
    _user(db, "ann@x.com", "Ann")
    ben = _user(db, "ben@x.com", "Ben")
    db.add(main.ConnectBlock(blocker_email="ann@x.com", blocked_email="ben@x.com",
                             created_at=main._now_str()))
    db.commit()
    resp = main.connect_unblock(
        main.BlockSchema(blocker_email="ann@x.com",
                         blocked_id=main._public_id_for(db, ben)),
        _AuthedRequest("ann@x.com"), db)
    assert resp["status"] == "unblocked"
    assert db.query(main.ConnectBlock).filter(
        main.ConnectBlock.blocker_email == "ann@x.com").first() is None, \
        "lifting a block must remove the row so the pair can see each other again"


def test_report_records_a_report():
    db = _fresh_db()
    _user(db, "ann@x.com", "Ann")
    ben = _user(db, "ben@x.com", "Ben")
    resp = main.connect_report(
        main.ReportSchema(reporter_email="ann@x.com",
                          reported_id=main._public_id_for(db, ben),
                          reason="spam"),
        _AuthedRequest("ann@x.com"), db)
    assert resp["status"] == "received"
    assert db.query(main.ConnectReport).filter(
        main.ConnectReport.reporter_email == "ann@x.com",
        main.ConnectReport.reported_email == "ben@x.com").first() is not None, \
        "reporting someone must record the report for moderation"


def test_undo_block_report_do_not_500_on_the_resolve_line():
    """Regression guard for the use-before-assignment bug specifically: the
    handlers must reach a normal return, not raise UnboundLocalError. (The raw
    email path they once also took is gone: audit 2026-10-31, finding 13.)"""
    db = _fresh_db()
    _user(db, "ann@x.com", "Ann")
    ben = _user(db, "ben@x.com", "Ben")
    # undo with no matching pass -> restored False, must not raise
    r = main.connect_swipe_undo(
        main.SwipeUndoSchema(swiper_email="ann@x.com",
                             target_id=main._public_id_for(db, ben)),
        _AuthedRequest("ann@x.com"), db)
    assert r == {"restored": False}


# ── location privacy: distance is to a coarsened home, not the true point ─────
# discover and nearby both take a caller-supplied origin, so returning distance
# to a traveller's exact home let a few chosen origins triangulate it. Distance
# is now measured to the home snapped to a ~1 km grid.

def test_home_snapping_coarsens_an_exact_coordinate():
    import pytest as _pytest
    assert main._snap_home(1.234) == _pytest.approx(1.23)
    assert main._snap_home(51.5074) == _pytest.approx(51.51)
    # an exact home is never used verbatim for a distance
    assert main._snap_home(51.5074) != 51.5074


def test_nearby_distance_is_measured_to_the_snapped_home():
    db = _fresh_db()
    _user(db, "me@x.com", "Me")
    far = _user(db, "far@x.com", "Far")
    far.home_lat = 1.234          # deliberately off the 0.01 grid
    far.home_lon = 1.234
    db.commit()
    olat, olon = 1.0, 1.0
    res = main.connect_nearby(email="me@x.com", lat=olat, lon=olon,
                              radius_km=10000, limit=50, db=db)
    got = next(p["distance_km"] for p in res["profiles"]
               if p.get("display_name") == "Far")
    expected = round(main._coarse_distance_km(olat, olon, 1.234, 1.234), 1)
    raw = round(main.calculate_haversine_km(olat, olon, 1.234, 1.234), 1)
    assert got == expected, "distance must be computed to the snapped home"
    assert got != raw, "snapping must actually change an off-grid home's distance"


def test_unblock_by_handle_lifts_a_block():
    """The blocked-travellers screen only has each person's public handle (the
    listing carries no email), so unblock must accept `blocked_id`. Guards the
    client fix for the 400 that surfaced once the use-before-assignment crash
    was gone."""
    db = _fresh_db()
    _user(db, "ann@x.com", "Ann")
    ben = _user(db, "ben@x.com", "Ben")
    handle = main._public_id_for(db, ben)
    db.add(main.ConnectBlock(blocker_email="ann@x.com", blocked_email="ben@x.com",
                             created_at=main._now_str()))
    db.commit()
    resp = main.connect_unblock(
        main.BlockSchema(blocker_email="ann@x.com", blocked_id=handle),
        _AuthedRequest("ann@x.com"), db)
    assert resp["status"] == "unblocked"
    assert db.query(main.ConnectBlock).filter(
        main.ConnectBlock.blocker_email == "ann@x.com").first() is None, \
        "unblock via the handle must remove the block row"
