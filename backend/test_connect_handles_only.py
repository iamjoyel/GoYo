"""Connect acts on a profile handle, never on an address, and never on someone who is hidden.

Security audit 2026-10-31, finding 13. Swipe, undo, intro, block, unblock and report still
accepted a raw email for the person acted on, for builds that pre-date opaque handles:

  * 404 against success told anyone whether an arbitrary address had a Connect profile;
  * a like or a message could be aimed at an address that was only guessed; and
  * nothing checked that the person was still discoverable, so a handle kept from earlier
    still reached someone who had since switched themselves off, or been restricted.

Every build in use sends handles: they have since build +5 (14 August), the oldest build seen
in the last 45 days is +24, and unblock (the last to be fixed) has sent one since +30. So the
email path goes, and like, star and intro now answer a hidden or restricted target exactly as
they answer a handle nobody has ("No such traveller"). A pass, a block, an unblock and a
report still work on anyone, since none of them reaches the person.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import os
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_connect_handles_only.db")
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

ME = "me@example.com"
THEM = "them@example.com"
NO_ONE = "nobody@example.com"

_TABLES = ("ConnectNotification", "ConnectMatch", "SwipeAction", "IntroMessage",
           "ConnectBlock", "ConnectReport", "ModerationAction", "ConnectProfile",
           "User")


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _wipe():
    db = main.SessionLocal()
    for name in _TABLES:
        db.query(getattr(main, name)).delete()
    db.commit()
    db.close()
    main._TOKEN_VERSIONS.clear()
    main._report_hits.clear()


@pytest.fixture(autouse=True)
def _clean():
    _wipe()
    yield
    _wipe()          # the CI run shares one database across files: leave no rows behind


def _traveller(email, *, discoverable=True, shadowbanned=False):
    """An account with a Connect profile. Returns its opaque handle."""
    db = main.SessionLocal()
    try:
        user = main.User(user_name=email.split("@")[0], email=email, password="x",
                         role="User", status="Active", joined="2026-01-01")
        db.add(user)
        db.commit()
        profile = main.ConnectProfile(
            user_id=user.id, user_email=email, display_name=email.split("@")[0],
            age=30, gender="other", home_lat=1, home_lon=1,
            discoverable=discoverable, shadowbanned=shadowbanned,
            created_at=main._now_str())
        db.add(profile)
        db.commit()
        return main._public_id_for(db, profile)
    finally:
        db.close()


def _auth(email):
    return {"Authorization": f"Bearer {main.create_session_token(email)}"}


def _count(model):
    db = main.SessionLocal()
    try:
        return db.query(model).count()
    finally:
        db.close()


def _set(email, **fields):
    db = main.SessionLocal()
    try:
        (db.query(main.ConnectProfile)
           .filter(main.ConnectProfile.user_email == email).update(fields))
        db.commit()
    finally:
        db.close()


def _restrict(email, revoked=False):
    db = main.SessionLocal()
    try:
        db.add(main.ModerationAction(
            subject_email=email, kind="connect_restricted", category="spam",
            reason="x", actor="admin", created_at=main._iso_now(),
            revoked_at=main._iso_now() if revoked else None))
        db.commit()
    finally:
        db.close()


# One entry per route: its path, the table a successful call writes to, and a body
# builder taking who is acting and how the other person is named.
ROUTES = {
    "swipe": ("/api/connect/swipe", "SwipeAction",
              lambda who, key, val: {"swiper_email": who, key: val, "action": "like"}),
    "undo": ("/api/connect/swipe/undo", None,
             lambda who, key, val: {"swiper_email": who, key: val}),
    "intro": ("/api/connect/intro", "IntroMessage",
              lambda who, key, val: {"sender_email": who, key: val,
                                     "text": "hello there"}),
    "block": ("/api/connect/block", "ConnectBlock",
              lambda who, key, val: {"blocker_email": who, key: val}),
    "unblock": ("/api/connect/unblock", None,
                lambda who, key, val: {"blocker_email": who, key: val}),
    "report": ("/api/connect/report", "ConnectReport",
               lambda who, key, val: {"reporter_email": who, key: val,
                                      "reason": "spam"}),
}
LEGACY_KEY = {"swipe": "target_email", "undo": "target_email", "intro": "target_email",
              "block": "blocked_email", "unblock": "blocked_email",
              "report": "reported_email"}
HANDLE_KEY = {"swipe": "target_id", "undo": "target_id", "intro": "target_id",
              "block": "blocked_id", "unblock": "blocked_id", "report": "reported_id"}


def _post(route, who, key, value):
    path, _, body = ROUTES[route]
    return client.post(path, json=body(who, key, value), headers=_auth(who))


# -- the raw email is gone ------------------------------------------------------

@pytest.mark.parametrize("route", list(ROUTES))
def test_a_raw_email_is_refused_and_says_nothing_about_the_address(route):
    _traveller(ME)
    _traveller(THEM)
    known = _post(route, ME, LEGACY_KEY[route], THEM)          # has a profile
    unknown = _post(route, ME, LEGACY_KEY[route], NO_ONE)      # has none
    assert known.status_code == unknown.status_code == 400, (known.text, unknown.text)
    assert known.json() == unknown.json(), "the two answers must not differ"


@pytest.mark.parametrize("route", [r for r in ROUTES if ROUTES[r][1]])
def test_a_refused_raw_email_changes_nothing(route):
    _traveller(ME)
    _traveller(THEM)
    model = getattr(main, ROUTES[route][1])
    before = _count(model)
    _post(route, ME, LEGACY_KEY[route], THEM)
    assert _count(model) == before


# -- the handle still works, on every route --------------------------------------

def test_a_like_by_handle_is_recorded_and_a_reciprocal_one_matches():
    _traveller(ME)
    them = _traveller(THEM)
    me = main.SessionLocal().query(main.ConnectProfile).filter(
        main.ConnectProfile.user_email == ME).one().public_id
    first = _post("swipe", THEM, "target_id", me)
    assert first.status_code == 200 and first.json()["matched"] is False
    second = _post("swipe", ME, "target_id", them)
    assert second.status_code == 200, second.text
    assert second.json()["matched"] is True


def test_undo_block_unblock_report_and_intro_all_work_by_handle():
    _traveller(ME)
    them = _traveller(THEM)
    # undo: nothing to restore yet, then a pass to take back
    assert _post("undo", ME, "target_id", them).json() == {"restored": False}
    assert _post("swipe", ME, "target_id", them).status_code == 200
    db = main.SessionLocal()
    (db.query(main.SwipeAction).update({"action": "pass"}))
    db.commit()
    db.close()
    assert _post("undo", ME, "target_id", them).json() == {"restored": True}
    assert _post("intro", ME, "target_id", them).json() == {"status": "sent"}
    assert _post("report", ME, "reported_id", them).json() == {"status": "received"}
    assert _post("block", ME, "blocked_id", them).json() == {"status": "blocked"}
    assert _count(main.ConnectBlock) == 1
    assert _post("unblock", ME, "blocked_id", them).json() == {"status": "unblocked"}
    assert _count(main.ConnectBlock) == 0


def test_no_handle_at_all_is_still_a_400_and_an_unknown_one_a_404():
    _traveller(ME)
    assert client.post("/api/connect/swipe", headers=_auth(ME), json={
        "swiper_email": ME, "action": "like"}).status_code == 400
    r = _post("swipe", ME, "target_id", "not-a-handle")
    assert r.status_code == 404 and r.json()["detail"] == "No such traveller"


# -- somebody who has switched themselves off cannot be reached ------------------

HIDDEN_AS_UNKNOWN = {"detail": "No such traveller"}


@pytest.mark.parametrize("action", ["like", "star"])
def test_a_hidden_traveller_cannot_be_liked_or_starred(action):
    _traveller(ME)
    them = _traveller(THEM, discoverable=False)
    r = client.post("/api/connect/swipe", headers=_auth(ME), json={
        "swiper_email": ME, "target_id": them, "action": action})
    assert r.status_code == 404 and r.json() == HIDDEN_AS_UNKNOWN, r.text
    assert _count(main.SwipeAction) == 0, "a refused like must leave no trace"


def test_a_hidden_traveller_cannot_be_sent_an_intro():
    _traveller(ME)
    them = _traveller(THEM, discoverable=False)
    r = _post("intro", ME, "target_id", them)
    assert r.status_code == 404 and r.json() == HIDDEN_AS_UNKNOWN, r.text
    assert _count(main.IntroMessage) == 0


def test_the_answer_for_a_hidden_traveller_is_the_answer_for_a_handle_nobody_has():
    _traveller(ME)
    hidden = _traveller(THEM, discoverable=False)
    a = _post("intro", ME, "target_id", hidden)
    b = _post("intro", ME, "target_id", "a-handle-nobody-has")
    assert (a.status_code, a.json()) == (b.status_code, b.json())


def test_a_pass_a_block_an_unblock_and_a_report_still_work_on_a_hidden_traveller():
    # None of these reaches the person, and a blocked or reported traveller who then
    # hides is exactly who somebody still needs to be able to block or report.
    _traveller(ME)
    them = _traveller(THEM, discoverable=False)
    assert client.post("/api/connect/swipe", headers=_auth(ME), json={
        "swiper_email": ME, "target_id": them, "action": "pass"}).status_code == 200
    assert _post("report", ME, "reported_id", them).status_code == 200
    assert _post("block", ME, "blocked_id", them).status_code == 200
    assert _post("unblock", ME, "blocked_id", them).status_code == 200


def test_switching_back_on_makes_them_reachable_again():
    _traveller(ME)
    them = _traveller(THEM, discoverable=False)
    assert _post("swipe", ME, "target_id", them).status_code == 404
    _set(THEM, discoverable=True)
    assert _post("swipe", ME, "target_id", them).status_code == 200


def test_somebody_who_liked_you_and_then_hid_cannot_be_liked_back():
    # They are no longer in "liked you" either (that list already leaves out the hidden),
    # so no screen offers the like; the server now agrees with the screen.
    me = _traveller(ME)
    them = _traveller(THEM)
    assert _post("swipe", THEM, "target_id", me).status_code == 200
    _set(THEM, discoverable=False)
    assert _post("swipe", ME, "target_id", them).status_code == 404
    assert _count(main.ConnectMatch) == 0


# -- somebody under a live Connect restriction cannot be reached either ----------

def test_a_restricted_traveller_cannot_be_liked_or_sent_an_intro():
    _traveller(ME)
    them = _traveller(THEM)
    _restrict(THEM)
    assert _post("swipe", ME, "target_id", them).status_code == 404
    assert _post("intro", ME, "target_id", them).status_code == 404
    assert _count(main.SwipeAction) == 0 and _count(main.IntroMessage) == 0


def test_a_lifted_restriction_makes_them_reachable_again():
    _traveller(ME)
    them = _traveller(THEM)
    _restrict(THEM, revoked=True)
    assert _post("swipe", ME, "target_id", them).status_code == 200


# -- a shadowbanned traveller is NOT refused: moderation stays silent -------------

def test_a_shadowbanned_traveller_gets_the_ordinary_answers():
    _traveller(ME)
    them = _traveller(THEM, shadowbanned=True)
    like = _post("swipe", ME, "target_id", them)
    assert like.status_code == 200 and like.json()["matched"] is False
    assert _post("intro", ME, "target_id", them).json() == {"status": "sent"}


# -- the profile details route is the same door -----------------------------------
# GET /api/connect/profile/{x}/details took a handle OR an address, and looked the profile
# up (404) before it checked for a match (403): any signed-in traveller could tell who was
# on Connect by trying addresses. The app only ever sends a handle there.

def _details(viewer, subject):
    return client.get(f"/api/connect/profile/{subject}/details",
                      params={"viewer": viewer}, headers=_auth(viewer))


def _match(a, b):
    low, high = sorted([a, b])
    db = main.SessionLocal()
    db.add(main.ConnectMatch(user_a=low, user_b=high, created_at=main._now_str()))
    db.commit()
    db.close()


def test_the_details_route_says_nothing_about_an_address():
    _traveller(ME)
    _traveller(THEM)
    on_connect = _details(ME, THEM)             # an address with a profile
    not_on_connect = _details(ME, NO_ONE)       # one without
    assert on_connect.status_code == not_on_connect.status_code == 404
    assert on_connect.json() == not_on_connect.json()


def test_the_details_route_still_serves_a_matched_traveller_by_handle():
    _traveller(ME)
    them = _traveller(THEM)
    _match(ME, THEM)
    r = _details(ME, them)
    assert r.status_code == 200, r.text
    assert r.json()["display_name"] == "them"
    assert "email" not in r.json() and "them@example.com" not in r.text


def test_a_traveller_you_have_not_matched_is_refused_by_handle():
    _traveller(ME)
    them = _traveller(THEM)
    r = _details(ME, them)
    assert r.status_code == 403 and "matched" in r.json()["detail"]


def test_you_can_open_your_own_details_by_handle():
    me = _traveller(ME)
    assert _details(ME, me).status_code == 200


def test_a_blocked_traveller_is_unavailable_by_handle():
    _traveller(ME)
    them = _traveller(THEM)
    _match(ME, THEM)
    assert _post("block", ME, "blocked_id", them).status_code == 200
    assert _details(ME, them).status_code == 403
