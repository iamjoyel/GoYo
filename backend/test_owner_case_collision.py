"""Owner-scoped requests follow the token's account, never the URL's spelling.

Owner report, 2026-11-25: private reads could land on the wrong account when
two legacy addresses differ only by case. OwnershipGuardMiddleware compared
lower-cased addresses, so a token for "Case@pair.test" passed with
"case@pair.test" in the path; the handler then resolved the account from that
spelling (_account_id deliberately keeps a case pair apart) and returned the
OTHER account's itineraries. Several handlers also lower-cased the caller's own
spelling first, which picks the lower-case account of a pair even when the
URL was right.

The rule these tests pin (design: .claude/workflow/owner-id-reads/design.md):

  * every owner-scoped read and write uses the account id the bearer token is
    bound to (bearer_account);
  * an address still carried in a URL, query or body must resolve to that
    same id, or the request gets the 401 the guard has always given;
  * the request's spelling never chooses between two accounts.

The pair is built directly in the database: production may hold such legacy
pairs (backend/case_collision_check.py lists them), and the code has to be
right while they exist.
"""
import ast
import json
import os
import random
import uuid
from datetime import datetime, timedelta
from pathlib import Path

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_owner_case_collision.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

import pytest
from fastapi.testclient import TestClient
from starlette.websockets import WebSocketDisconnect

import account_ownership as ao
import main

client = TestClient(main.app)


@pytest.fixture(autouse=True)
def _idle_maintenance(monkeypatch):
    """main starts its maintenance thread at import; within a minute it would
    sweep this test database mid-test."""
    monkeypatch.setattr(main, "run_scheduled_maintenance", lambda *a, **k: {})


@pytest.fixture
def db():
    s = main.SessionLocal()
    yield s
    s.close()


def _place(db):
    # places are unique on (latitude, longitude): never reuse a coordinate.
    p = main.Place(place_name=f"Spot {uuid.uuid4().hex[:6]}",
                   latitude=random.uniform(-60, 60),
                   longitude=random.uniform(-170, 170),
                   status="approved")
    db.add(p)
    db.commit()
    return p


def _account(db, email, tag):
    """An account holding `email`, with one of every private row, each marked
    with `tag` so a leak is visible in any response."""
    u = main.User(user_name=f"u{uuid.uuid4().hex[:12]}", email=email,
                  role="User", status="Active", joined="Nov 10, 2026",
                  first_name=tag, phone_no=None,
                  pref_interests=f'["{tag}"]')
    db.add(u)
    db.commit()
    own = {"user_id": u.id, "owner_state": ao.OWNED}
    place = _place(db)
    db.add(main.SavedItinerary(user_email=email, name=f"trip-{tag}",
                               created_at="2026-11-20 10:00",
                               payload_json="{}", plan_json="{}",
                               completed_days="", **own))
    db.add(main.SavedPlace(user_email=email, place_id=place.id, **own))
    db.add(main.PlaceVisit(user_email=email, place_id=place.id,
                           # a month ago, so a test's own claim is not
                           # "impossible travel" from this one
                           visited_at=(datetime.utcnow() - timedelta(days=30)).isoformat(),
                           lat=place.latitude, lon=place.longitude,
                           points_awarded=10, **own))
    db.add(main.PlaceRating(user_email=email, place_id=place.id, rating=4.0,
                            **own))
    db.add(main.LoginEvent(user_email=email, device_name=f"phone-{tag}",
                           location="Here", ip_address="127.0.0.1",
                           created_at=datetime.utcnow().isoformat(), **own))
    db.commit()
    return {"user": u, "email": email, "id": u.id, "tag": tag,
            "place": place.id,
            "headers": {"Authorization": "Bearer " + main.create_session_token(
                email, 0, uid=u.id, es=u.email_since)}}


@pytest.fixture
def pair(db, legacy_case_twins):
    """Two accounts whose addresses differ only by case: A mixed, B lower."""
    local = f"case-{uuid.uuid4().hex[:8]}"
    a = _account(db, f"{local.capitalize()}@Pair.test", f"A{local}")
    b = _account(db, f"{local}@pair.test", f"B{local}")
    assert a["email"].lower() == b["email"] and a["id"] != b["id"]
    main._TOKEN_VERSIONS.clear()
    return a, b


# GET routes under an owner path. {e} is the address in the URL.
_OWNER_READS = [
    "/api/app/users/{e}/itineraries",
    "/api/app/users/{e}/saved-places",
    "/api/app/users/{e}/ratings",
    "/api/app/users/{e}/progress",
    "/api/app/users/{e}/login-events",
    "/api/app/users/{e}/referral",
    "/api/app/user/{e}",
    "/api/app/user/{e}/travel-prefs",
    "/api/app/user/{e}/notification-prefs",
    "/api/app/user/{e}/username-status",
    "/api/app/user/{e}/preference-profile",
]


def _leaks(resp, other) -> bool:
    body = resp.text
    return (other["tag"] in body
            or f'"place_id":{other["place"]}' in body.replace(" ", "")
            or (resp.status_code == 200 and resp.json() == [other["place"]]))


@pytest.mark.parametrize("route", _OWNER_READS)
def test_a_token_with_the_other_spelling_is_refused_both_ways(pair, route):
    a, b = pair
    for me, other in ((a, b), (b, a)):
        r = client.get(route.format(e=other["email"]), headers=me["headers"])
        assert r.status_code in (401, 403, 404), (route, me["email"], r.text)
        assert not _leaks(r, other), (route, r.text)


def test_each_account_reads_only_its_own_rows(pair):
    for me, other in (pair, pair[::-1]):
        e, h = me["email"], me["headers"]
        trips = client.get(f"/api/app/users/{e}/itineraries", headers=h)
        assert trips.status_code == 200, trips.text
        assert [t["name"] for t in trips.json()["itineraries"]] == [f"trip-{me['tag']}"]
        saved = client.get(f"/api/app/users/{e}/saved-places", headers=h).json()
        assert saved == [me["place"]]
        ratings = client.get(f"/api/app/users/{e}/ratings", headers=h).json()
        assert [r["place_id"] for r in ratings] == [me["place"]]
        prog = client.get(f"/api/app/users/{e}/progress", headers=h)
        assert prog.status_code == 200, prog.text
        assert prog.json()["completed_place_ids"] == [me["place"]]
        logins = client.get(f"/api/app/users/{e}/login-events", headers=h).json()
        assert [x["device_name"] for x in logins["events"]] == [f"phone-{me['tag']}"]
        prof = client.get(f"/api/app/user/{e}", headers=h)
        assert prof.status_code == 200, prof.text
        assert prof.json()["email"] == e and prof.json()["first_name"] == me["tag"]
        prefs = client.get(f"/api/app/user/{e}/travel-prefs", headers=h).json()
        assert prefs["interests"] == [me["tag"]]
        ref = client.get(f"/api/app/users/{e}/referral", headers=h)
        assert ref.status_code == 200, ref.text
        for resp in (trips, prog, prof, ref):
            assert other["tag"] not in resp.text


def test_writes_with_the_other_spelling_change_nothing(db, pair):
    a, b = pair
    for me, other in ((a, b), (b, a)):
        h, e = me["headers"], other["email"]
        before = db.query(main.SavedItinerary).filter(
            main.SavedItinerary.user_id == other["id"]).count()
        attempts = [
            client.post(f"/api/app/users/{e}/itineraries",
                        json={"name": "x", "payload": {}, "plan": {}}, headers=h),
            client.delete(f"/api/app/users/{e}/itineraries", headers=h),
            client.delete(f"/api/app/users/{e}/saved-places/clear", headers=h),
            client.delete(f"/api/app/users/{e}/saved-places/{other['place']}",
                          headers=h),
            client.put(f"/api/app/user/{e}/travel-prefs",
                       json={"interests": ["hijacked"]}, headers=h),
            client.put(f"/api/app/user/{e}", json={"first_name": "hijacked"},
                       headers=h),
            client.post("/api/app/login-events",
                        json={"email": e, "device_name": "hijacked"}, headers=h),
            client.post(f"/api/app/places/{other['place']}/rate",
                        params={"rating": 1, "user_email": e}, headers=h),
        ]
        for r in attempts:
            assert r.status_code in (401, 403, 404), (r.request.url, r.text)
        db.expire_all()
        assert db.query(main.SavedItinerary).filter(
            main.SavedItinerary.user_id == other["id"]).count() == before
        assert db.query(main.SavedPlace).filter(
            main.SavedPlace.user_id == other["id"]).count() == 1
        assert db.query(main.LoginEvent).filter(
            main.LoginEvent.user_id == other["id"],
            main.LoginEvent.device_name == "hijacked").count() == 0
        o = db.get(main.User, other["id"])
        assert o.first_name == other["tag"] and "hijacked" not in (o.pref_interests or "")
        assert db.query(main.PlaceRating).filter(
            main.PlaceRating.user_id == other["id"]).one().rating == 4.0


def test_writes_with_your_own_spelling_land_on_your_account(db, pair):
    for me, other in (pair, pair[::-1]):
        h, e = me["headers"], me["email"]
        r = client.post(f"/api/app/users/{e}/itineraries",
                        json={"name": f"new-{me['tag']}", "payload": {}, "plan": {}},
                        headers=h)
        assert r.status_code == 200, r.text
        row = db.get(main.SavedItinerary, r.json()["id"])
        assert row.user_id == me["id"]
        r = client.post("/api/app/login-events",
                        json={"email": e, "device_name": f"tablet-{me['tag']}"},
                        headers=h)
        assert r.status_code == 200, r.text
        db.expire_all()
        assert db.query(main.LoginEvent).filter(
            main.LoginEvent.device_name == f"tablet-{me['tag']}").one().user_id == me["id"]
        stars = 2 if me is pair[0] else 3
        r = client.post(f"/api/app/places/{me['place']}/rate",
                        params={"rating": stars, "user_email": e}, headers=h)
        assert r.status_code == 200, r.text
        db.expire_all()
        mine = db.query(main.PlaceRating).filter(
            main.PlaceRating.user_id == me["id"]).one()
        assert mine.rating == float(stars)
        theirs = db.query(main.PlaceRating).filter(
            main.PlaceRating.user_id == other["id"]).one()
        # B's untouched 4 in pass one; A's own 2 (not B's 3) in pass two.
        assert theirs.rating == (4.0 if me is pair[0] else 2.0)
        cleared = client.delete(f"/api/app/users/{e}/saved-places/clear", headers=h)
        assert cleared.status_code == 200
        db.expire_all()
        assert db.query(main.SavedPlace).filter(
            main.SavedPlace.user_id == me["id"]).count() == 0
    # Both cleared their own; neither cleared the other's before its turn --
    # checked by the per-account reads in the previous test.


def test_a_visit_claimed_in_the_other_spelling_is_refused(db, pair):
    a, b = pair
    spot = _place(db)
    for me, other in ((a, b), (b, a)):
        r = client.post(f"/api/app/places/{spot.id}/visit",
                        json={"user_email": other["email"], "lat": spot.latitude,
                              "lon": spot.longitude},
                        headers=me["headers"])
        assert r.status_code == 401, r.text
    db.expire_all()
    assert db.query(main.PlaceVisit).filter(
        main.PlaceVisit.place_id == spot.id).count() == 0


def test_a_visit_in_your_own_spelling_is_yours(db, pair):
    a, b = pair
    for me in (a, b):
        spot = _place(db)
        r = client.post(f"/api/app/places/{spot.id}/visit",
                        json={"user_email": me["email"], "lat": spot.latitude,
                              "lon": spot.longitude},
                        headers=me["headers"])
        assert r.status_code == 200, r.text
        assert spot.id in r.json()["completed_place_ids"]
        db.expire_all()
        assert db.query(main.PlaceVisit).filter(
            main.PlaceVisit.place_id == spot.id).one().user_id == me["id"]


class _Stop(Exception):
    pass


def test_a_plan_is_personalised_from_the_tokens_account(pair, monkeypatch):
    """The planner lower-cased the token's address, so A's plans were ranked by
    B's learned tastes (and recorded against B). It must ask for the token's
    own account's address, which resolves to that account and no other."""
    seen = []

    def spy(_db, email):
        seen.append(email)
        raise _Stop()
    monkeypatch.setattr(main, "_effective_preferences", spy)
    payload = {"area": {"name": "Kyoto, Japan", "osm_type": "relation",
                        "osm_id": 123456, "bbox": (34.9, 35.1, 135.6, 135.9)},
               "start_date": "2026-09-01", "end_date": "2026-09-02"}
    a, b = pair
    for me in (a, b):
        with pytest.raises(_Stop):
            client.post("/api/app/itinerary/plan", json=payload, headers=me["headers"])
    assert seen == [a["email"], b["email"]]
    with pytest.raises(_Stop):
        client.post("/api/app/itinerary/plan", json=payload)
    assert seen[-1] is None            # a guest is still planned for, unpersonalised


def test_a_legacy_spelling_without_a_twin_still_resolves(db):
    """No pair: an older mixed-case account the app addresses in lower case is
    still its own account (the guard's case-insensitive match keeps working)."""
    local = f"solo-{uuid.uuid4().hex[:8]}"
    me = _account(db, f"{local.capitalize()}@Solo.test", "S" + local)
    main._TOKEN_VERSIONS.clear()
    r = client.get(f"/api/app/users/{me['email'].lower()}/itineraries",
                   headers=me["headers"])
    assert r.status_code == 200, r.text
    assert [t["name"] for t in r.json()["itineraries"]] == [f"trip-{me['tag']}"]


def test_the_middleware_refuses_the_twin_before_any_handler(pair):
    a, b = pair
    r = client.get(f"/api/connect/notifications/{b['email']}", headers=a["headers"])
    assert r.status_code == 401


# ── Address-keyed (MOVED) rows and the token paths ──────────────────────────
# Connect, support, push and the live socket key by the lower-cased address,
# which for this pair IS B's own spelling. A is refused there (403, so the app
# does not sign A out), B keeps working, and nothing of A's reaches B's key.

def _clear_auth_limiter():
    main.AccessGuardMiddleware._auth_hits.clear()


def test_logout_revokes_and_reissues_only_the_tokens_own_account(db, pair):
    """It locked `User.email == lower(sub)`: A's logout revoked B and could
    hand A a re-issued token for B's account."""
    a, b = pair
    try:
        r = client.post("/api/auth/logout", json={"reissue": True},
                        headers=a["headers"])
    finally:
        _clear_auth_limiter()
    assert r.status_code == 200, r.text
    db.expire_all()
    assert (db.get(main.User, b["id"]).token_version or 0) == 0
    assert (db.get(main.User, a["id"]).token_version or 0) == 1
    claims = main._token_claims(r.json()["token"])
    assert (claims["sub"], claims["uid"]) == (a["email"], a["id"])


def test_a_password_change_cannot_land_on_the_twin(db, pair):
    a, b = pair
    before = db.get(main.User, b["id"]).password
    try:
        for spelling in (a["email"], b["email"]):
            r = client.post("/api/auth/reset-password",
                            json={"email": spelling, "new_password": "Another-pass-123",
                                  "current_password": "x"},
                            headers=a["headers"])
            assert r.status_code in (401, 403), r.text
    finally:
        _clear_auth_limiter()
    db.expire_all()
    assert db.get(main.User, b["id"]).password == before


def test_push_registration_never_lands_on_the_twins_key(db, pair):
    a, b = pair
    tok_a, tok_b = f"fcm-a-{a['tag']}", f"fcm-b-{b['tag']}"
    r = client.post("/api/app/push/register", json={"token": tok_a},
                    headers=a["headers"])
    assert r.status_code == 403, r.text
    r = client.post("/api/app/push/register", json={"token": tok_b},
                    headers=b["headers"])
    assert r.status_code == 200, r.text
    db.expire_all()
    rows = {d.token: d.user_email for d in db.query(main.PushDevice).filter(
        main.PushDevice.token.in_([tok_a, tok_b]))}
    assert rows == {tok_b: b["email"]}


def test_support_and_connect_are_the_key_holders_alone(db, pair):
    a, b = pair
    db.add(main.SupportMessage(user_email=b["email"], sender="user",
                               text=f"help-{b['tag']}", created_at="2026-11-20"))
    db.commit()
    for path in (f"/api/app/support/messages/{a['email']}",
                 f"/api/app/support/unread/{a['email']}",
                 f"/api/connect/notifications/{a['email']}",
                 f"/api/connect/matches/{a['email']}"):
        r = client.get(path, headers=a["headers"])
        assert r.status_code == 403, (path, r.text)
        assert b["tag"] not in r.text
    r = client.get(f"/api/app/support/messages/{b['email']}", headers=b["headers"])
    assert r.status_code == 200 and f"help-{b['tag']}" in r.text
    assert client.get(f"/api/connect/notifications/{b['email']}",
                      headers=b["headers"]).status_code == 200


def test_the_referral_friends_list_is_the_key_holders_alone(db, pair):
    a, b = pair
    db.add(main.Referral(referrer_email=b["email"], referred_email="f@x.test",
                         code="GOYO-TWIN00", created_at="2026-11-20"))
    db.commit()
    mine = client.get(f"/api/app/users/{a['email']}/referral", headers=a["headers"])
    assert mine.status_code == 200 and mine.json()["friends_joined"] == 0
    theirs = client.get(f"/api/app/users/{b['email']}/referral", headers=b["headers"])
    assert theirs.json()["friends_joined"] == 1


def _socket_refused(path, token):
    with client.websocket_connect(path) as ws:
        ws.send_text(json.dumps({"token": token}))
        with pytest.raises(WebSocketDisconnect) as closed:
            ws.receive_text()
    return closed.value.code


def test_the_live_socket_is_bound_to_the_account_and_its_key(pair):
    """Handshakes skip the middleware; the socket compared lower-cased
    addresses, so A's token listened on B's channel."""
    a, b = pair
    tok_a = a["headers"]["Authorization"][7:]
    assert _socket_refused(f"/ws/connect/{b['email']}", tok_a) == 1008
    # A's own spelling registers under the lower-cased key, which is B's.
    assert _socket_refused(f"/ws/connect/{a['email']}", tok_a) == 1008
    assert main._connect_ws.online_emails == []
    assert main._socket_session_live(b["headers"]["Authorization"][7:], b["email"]) is True


def test_the_connect_age_gate_reads_the_named_accounts_own_birthday(db, pair):
    a, b = pair
    ua, ub = db.get(main.User, a["id"]), db.get(main.User, b["id"])
    ua.dob, ub.dob = "1990-01-01", "2015-01-01"
    db.commit()
    assert main._too_young_for_connect(db, a["email"]) is False
    assert main._too_young_for_connect(db, b["email"]) is True


# ── The read-only collision check the owner runs before any unique index ────

import case_collision_check as ccc


def test_the_check_covers_every_owned_table_and_real_address_keys():
    assert set(ccc.OWNED_TABLES) == {m.__tablename__ for m in main.OWNED_MODELS}
    registry = {(m.__tablename__, c): k for m, c, k in main.ACCOUNT_EMAIL_COLUMNS}
    for key in ccc.MOVED_KEYS:
        assert registry.get(key) == "MOVED", key


def test_the_check_lists_a_pair_with_what_each_account_owns(pair):
    a, b = pair
    with main.engine.connect() as conn:
        found = {addr: (accts, shared) for addr, accts, shared in ccc.find_pairs(conn)}
    accts, _shared = found[b["email"]]
    assert [x["id"] for x in accts] == [a["id"], b["id"]]
    for x in accts:
        assert x["owned"]["saved_itineraries"] == 1
        assert x["owned"]["place_visits"] == 1


def test_the_check_reports_and_exits_1_and_changes_nothing(pair, db, capsys):
    a, b = pair
    before = (db.query(main.User).count(), db.query(main.SavedItinerary).count())
    assert ccc.main([]) == 1                   # same GOYO_DATABASE_URL as main
    out = capsys.readouterr().out
    assert f"== {b['email']}" in out and repr(a["email"]) in out
    db.expire_all()
    assert (db.query(main.User).count(),
            db.query(main.SavedItinerary).count()) == before


# ── Route inventory: a new owner-scoped route cannot take its owner from the
# URL. Modelled on test_schema_lock's source guard: parse main.py, find every
# /api/app and /api/connect route, and fail on the two shapes that let a
# request's spelling pick the account.

_SRC = Path(main.__file__).read_text(encoding="utf-8")
_TREE = ast.parse(_SRC)
_RESOLVERS = {"_account_id", "_require_account_id"}

# Helpers that resolve an account from an address the server itself holds (a
# users row's own email, a stored referral, a deletion record): never one a
# request supplied. A new entry needs the same justification.
#
# The address-keyed helpers below take an account's OWN users.email (routes
# pass `me.email` from _caller_account). That is safe because _account_id
# tries the exact spelling first and users.email is unique, so a users row's
# own address always resolves to that row. test_no_route_hands_a_helper_
# the_requests_address keeps routes from passing them anything else.
_ADDRESS_KEYED_HELPERS = {
    "_get_coin_row", "_user_level", "_sync_coins", "user_progress",
    "record_behaviour", "record_generated_itinerary", "learned_profile",
    "_effective_preferences",
}
_TRUSTED_RESOLVER_CALLERS = _ADDRESS_KEYED_HELPERS | {
    "_require_account_id",       # the resolver's own wrapper
    "_addresses_name_account",   # the binding check itself
    "_settle_referrals",         # Referral rows the server wrote
    "_deletion_hold",            # deletion records (was _erase_held)
    "_erase_deleted_account",
    "purge_personal_data",
    "_guard_address_writes",     # the flush listener: rows being written
    "connect_profile_details",   # a SUBJECT's stored ConnectProfile address
    "_connect_notify_request",   # the same, of the card that was liked
    # A spelling the guard or require_self has already bound to the caller,
    # resolved exact-first so it never guesses between case twins:
    "_too_young_for_connect",
    "_nearby_eligible",
}


def _routes():
    for node in ast.walk(_TREE):
        if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            continue
        for dec in node.decorator_list:
            if (isinstance(dec, ast.Call) and isinstance(dec.func, ast.Attribute)
                    and isinstance(dec.func.value, ast.Name)
                    and dec.func.value.id == "app" and dec.args
                    and isinstance(dec.args[0], ast.Constant)
                    and str(dec.args[0].value).startswith(
                        ("/api/app", "/api/connect", "/ws/connect"))):
                yield dec.args[0].value, node


def _calls(fn):
    for n in ast.walk(fn):
        if isinstance(n, ast.Call) and isinstance(n.func, ast.Name):
            yield n.func.id


def test_the_inventory_sees_the_routes_it_guards():
    paths = {p for p, _ in _routes()}
    assert "/api/app/users/{email}/itineraries" in paths
    assert "/ws/connect/{email}" in paths          # handshakes skip the guard
    assert len(paths) > 60


def test_no_owner_route_resolves_its_account_from_the_request():
    """A route takes the caller's account from _caller_account (the token),
    never from _account_id(<an address it was sent>)."""
    offenders = sorted(f"{path} ({fn.name})" for path, fn in _routes()
                       if _RESOLVERS & set(_calls(fn))
                       and fn.name not in _TRUSTED_RESOLVER_CALLERS)
    assert not offenders, (
        "these routes pick the account from an address in the request; use "
        "_caller_account(request, db, email) instead:\n" + "\n".join(offenders))


def test_resolvers_are_called_only_from_trusted_helpers():
    callers = set()
    for node in ast.walk(_TREE):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            if _RESOLVERS & set(_calls(node)):
                callers.add(node.name)
    unexpected = sorted(callers - _TRUSTED_RESOLVER_CALLERS)
    assert not unexpected, (
        "_account_id is called from functions that may pass it a request's "
        f"address: {unexpected}. Pass the token's account id instead, or add "
        "the function to _TRUSTED_RESOLVER_CALLERS with the reason.")


def _route_params(fn):
    return {a.arg for a in fn.args.args + fn.args.kwonlyargs}


def _names_a_param(expr, params) -> bool:
    """Whether `expr` is built from a route parameter -- not counting one
    handed to _caller_account, whose result is the token's own account."""
    if (isinstance(expr, ast.Call) and isinstance(expr.func, ast.Name)
            and expr.func.id == "_caller_account"):
        return False
    if isinstance(expr, ast.Name):
        return expr.id in params
    return any(_names_a_param(c, params) for c in ast.iter_child_nodes(expr))


def test_no_route_hands_a_helper_the_requests_address():
    offenders = []
    for path, fn in _routes():
        params = _route_params(fn) - {"db", "request"}
        for n in ast.walk(fn):
            # Each helper's address is its second positional argument,
            # after the session: (db, email, ...).
            if (isinstance(n, ast.Call) and isinstance(n.func, ast.Name)
                    and n.func.id in _ADDRESS_KEYED_HELPERS
                    and len(n.args) > 1 and _names_a_param(n.args[1], params)):
                offenders.append(f"{path} ({fn.name}) -> {n.func.id}")
    assert not offenders, (
        "pass the token's account address (me.email from _caller_account):\n"
        + "\n".join(sorted(offenders)))


def test_no_owner_route_loads_the_users_row_by_the_requests_spelling():
    """`User.email == email` with `email` from the path or query was the other
    half of the report: it is exact, so it picks whichever twin was named."""
    offenders = []
    for path, fn in _routes():
        params = _route_params(fn) - {"db", "request"}
        for n in ast.walk(fn):
            if (isinstance(n, ast.Compare) and isinstance(n.left, ast.Attribute)
                    and n.left.attr == "email" and isinstance(n.left.value, ast.Name)
                    and n.left.value.id == "User"
                    and any(isinstance(c, ast.Name) and c.id in params
                            for c in n.comparators)):
                offenders.append(f"{path} ({fn.name})")
    # A SUBJECT, not the caller: the profile being looked at, resolved from
    # its handle by _resolve_subject and gated by the match check.
    allowed = {"/api/connect/profile/{email}/details (connect_profile_details)"}
    left = sorted(set(offenders) - allowed)
    assert not left, "\n".join(left)
