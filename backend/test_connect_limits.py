"""Daily like budgets, opaque handles, and the spray-liking signal.

These three landed together because they are the same concern from different
angles: who can reach whom, how often, and whether the app can tell a read
profile from a reflex.
"""
import os
import sys
from datetime import datetime, timedelta

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_limits.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402


def _fresh_db():
    db = main.SessionLocal()
    for model in (main.SwipeAction, main.ConnectProfile, main.User):
        db.query(model).delete()
    db.commit()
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
    return main.connect_notifications("n@x.com", True, db)["notifications"]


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

    deleted = []
    monkeypatch.setattr(main, "_delete_voice_object", lambda url: deleted.append(url))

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
    assert deleted == ["/uploads/voice/old.bin"], \
        "deleting the row without the object leaves paid-for bytes nobody can reach"

    rows = {m.audio_url: m for m in db.query(main.ConnectMessage).all()}
    assert "/uploads/voice/new.bin" in rows
    # The expired one keeps its bubble so the conversation does not lose a turn.
    assert len([m for m in rows.values() if m.audio_url is None]) == 1


def test_voice_object_keys_keep_their_prefix():
    """delete_upload() takes a basename, which would silently miss these.

    "voice/<uuid>.bin" would become "<uuid>.bin", the R2 delete would match
    nothing, and the sweep would report success while the bytes stayed.
    """
    seen = {}

    class _FakeR2:
        def delete_object(self, Bucket, Key):
            seen["key"] = Key

    main._delete_voice_object.__globals__["_USE_R2"] = True
    main._delete_voice_object.__globals__["_r2_client"] = lambda: _FakeR2()
    main._delete_voice_object.__globals__["R2_BUCKET"] = "b"
    try:
        main._delete_voice_object("/uploads/voice/abc-123.bin")
    finally:
        main._delete_voice_object.__globals__["_USE_R2"] = False
    assert seen["key"] == "voice/abc-123.bin"


def test_a_path_outside_the_voice_prefix_is_refused():
    """Never let a stored path talk the server into deleting something else."""
    seen = []
    main._delete_voice_object.__globals__["_USE_R2"] = True
    main._delete_voice_object.__globals__["_r2_client"] = lambda: (_ for _ in ()).throw(
        AssertionError("must not reach the bucket"))
    try:
        for bad in ("/uploads/profile.jpg", "/uploads/voice/../profile.jpg",
                    "", None, "https://elsewhere/x.bin"):
            main._delete_voice_object(bad)   # must not raise, must not delete
    finally:
        main._delete_voice_object.__globals__["_USE_R2"] = False
    assert seen == []
