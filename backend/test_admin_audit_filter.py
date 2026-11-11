"""Filtering on the admin audit log (/api/admin/audit and .../audit/actions).

The point of filtering server-side is the `test_finds_a_match_older_than_the_row_limit`
case below. The panel only ever holds the newest page, so a browser-side filter
would answer "no events" for someone whose activity has simply scrolled off --
which, in an audit log, reads as "this person did nothing". That is the wrong
answer to give about a security record, so the property is pinned here.

Same database hazard as the other API test modules: a full-suite run must set
GOYO_DATABASE_URL in the shell before pytest starts.
"""
import os
import sys
from datetime import datetime, timedelta

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_admin_audit_filter.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

# The highlight tests below edit images, which releases the old upload. Force
# local disk storage so that can never reach the real bucket: main.py calls
# load_dotenv(), and backend/.env holds production R2 credentials.
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

_ADMIN_EMAIL = "audit_admin@test.com"


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


# ── Fixtures/helpers ─────────────────────────────────────────────────────────

def _ensure_admin() -> str:
    db = main.SessionLocal()
    try:
        if not db.query(main.User).filter(main.User.email == _ADMIN_EMAIL).first():
            db.add(main.User(user_name="audit_admin", email=_ADMIN_EMAIL,
                             role="Admin", status="Active"))
            db.commit()
    finally:
        db.close()
    return _ADMIN_EMAIL


def _headers():
    return {"Authorization": f"Bearer {main.create_session_token(_ensure_admin(), amr='otp')}"}


def _entry(actor, action, target=None, detail=None, hours_ago=0, severity="info"):
    db = main.SessionLocal()
    try:
        db.add(main.AuditLog(
            created_at=(datetime.now() - timedelta(hours=hours_ago)).isoformat(),
            actor=actor, action=action, target=target, detail=detail,
            ip_address="127.0.0.1", severity=severity))
        db.commit()
    finally:
        db.close()


def _audit(**params):
    res = client.get("/api/admin/audit", params=params, headers=_headers())
    assert res.status_code == 200, res.text
    return res.json()


# ── Tests ────────────────────────────────────────────────────────────────────

def test_action_filter_is_an_exact_match():
    """The dropdown sends an exact action; a prefix must not leak in."""
    _entry("a@test.com", "admin_login")
    _entry("a@test.com", "admin_login_failed")

    rows = _audit(action="admin_login")
    assert rows, "expected at least the seeded row"
    assert {r["action"] for r in rows} == {"admin_login"}


def test_q_matches_actor_target_and_detail():
    _entry("searchable_actor@test.com", "user_role_change")
    _entry("someone@test.com", "user_deleted", target="searchable_target@test.com")
    _entry("someone@test.com", "place_reviewed", detail="searchable detail text")

    for term in ("searchable_actor", "searchable_target", "searchable detail"):
        rows = _audit(q=term)
        assert len(rows) >= 1, f"no match for {term!r}"
        assert all(term.lower() in
                   f"{r['actor']}{r['action']}{r['target'] or ''}{r['detail'] or ''}".lower()
                   for r in rows)


def test_q_is_case_insensitive():
    _entry("MixedCase@Test.com", "admin_login")
    assert _audit(q="mixedcase"), "lowercase search should find a mixed-case actor"
    assert _audit(q="MIXEDCASE"), "uppercase search should find a mixed-case actor"


def test_finds_a_match_older_than_the_row_limit():
    """The whole reason this filter lives on the server.

    One needle is buried under far more rows than the page size. Filtering a
    already-fetched page would miss it and report nothing.
    """
    _entry("needle@test.com", "user_deleted", target="buried", hours_ago=500)
    for i in range(80):
        _entry("noise@test.com", "admin_login", detail=f"noise {i}", hours_ago=i)

    # Confirm the needle really is off the first page.
    page = _audit(limit=20)
    assert all(r["actor"] != "needle@test.com" for r in page)

    found = _audit(limit=20, q="needle@test.com")
    assert len(found) == 1
    assert found[0]["target"] == "buried"


def test_filters_combine():
    _entry("combo@test.com", "admin_login", detail="combo one")
    _entry("combo@test.com", "user_deleted", detail="combo two")

    rows = _audit(q="combo@test.com", action="user_deleted")
    assert len(rows) == 1
    assert rows[0]["detail"] == "combo two"


def test_no_match_returns_an_empty_list_not_an_error():
    """The UI distinguishes "no match" from "nothing logged", so this has to
    come back as a clean empty list rather than a 404."""
    assert _audit(q="definitely-not-in-the-log-anywhere") == []


def test_actions_endpoint_lists_distinct_actions_sorted():
    _entry("x@test.com", "zzz_last_action")
    _entry("x@test.com", "aaa_first_action")
    _entry("x@test.com", "aaa_first_action")   # duplicate

    res = client.get("/api/admin/audit/actions", headers=_headers())
    assert res.status_code == 200, res.text
    actions = res.json()

    assert actions == sorted(actions)
    assert len(actions) == len(set(actions)), "actions must be distinct"
    assert "aaa_first_action" in actions and "zzz_last_action" in actions
    assert all(a for a in actions), "no blank actions"


def test_results_stay_newest_first_when_filtered():
    _entry("order@test.com", "admin_login", detail="older", hours_ago=48)
    _entry("order@test.com", "admin_login", detail="newer", hours_ago=1)

    rows = _audit(q="order@test.com")
    details = [r["detail"] for r in rows]
    assert details.index("newer") < details.index("older")


# ── Highlight changes leave a trail ──────────────────────────────────────────
#
# Home highlights were created, edited, hidden and deleted with no record. When
# National Museum of Scotland's photo vanished (iamjoyel/GoYo#16), production
# could show only that highlight 1 had been deleted -- not who, when, or which
# spot and image it held -- so the cause could never be proven. Every change
# now names the admin and the facts a later investigation needs.

_spot_n = iter(range(1, 1000))


def _spot(image_url):
    n = next(_spot_n)
    res = client.post("/api/admin/places", headers=_headers(), json={
        "latitude": 51.5 + n / 1000, "longitude": -0.12 - n / 1000,
        "place_name": f"Audit spot {n}", "image_url": image_url})
    assert res.status_code == 200, res.text
    return res.json()


def _new_highlight(title, place_id=None, image_url=None):
    res = client.post("/api/admin/content/highlights", headers=_headers(),
                      json={"title": title, "place_id": place_id,
                            "image_url": image_url})
    assert res.status_code == 200, res.text
    return res.json()


def _trail(action, title):
    return [r for r in _audit(action=action, q=title) if r["target"] == title]


def test_creating_a_highlight_records_who_and_its_spot_and_image():
    spot = _spot("/uploads/hl-audit-create.jpg")
    hl = _new_highlight("Audit create", place_id=spot["id"])

    rows = _trail("highlight_create", "Audit create")
    assert len(rows) == 1
    assert rows[0]["actor"] == _ADMIN_EMAIL
    assert rows[0]["detail"] == \
        f"#{hl['id']} · spot {spot['id']} · /uploads/hl-audit-create.jpg"


def test_an_edit_records_only_what_changed():
    spot = _spot("/uploads/hl-audit-edit-a.jpg")
    hl = _new_highlight("Audit before", place_id=spot["id"])

    res = client.put(f"/api/admin/content/highlights/{hl['id']}",
                     headers=_headers(),
                     json={"title": "Audit after", "place_id": spot["id"],
                           "image_url": "/uploads/hl-audit-edit-b.jpg"})
    assert res.status_code == 200, res.text

    rows = _trail("highlight_update", "Audit after")
    assert len(rows) == 1
    assert rows[0]["actor"] == _ADMIN_EMAIL
    assert rows[0]["detail"] == (
        f"#{hl['id']} · title Audit before -> Audit after"
        " · image /uploads/hl-audit-edit-a.jpg -> /uploads/hl-audit-edit-b.jpg")


def test_an_edit_that_changes_nothing_says_so():
    hl = _new_highlight("Audit same", image_url="https://picsum.photos/1")
    res = client.put(f"/api/admin/content/highlights/{hl['id']}",
                     headers=_headers(),
                     json={"title": "Audit same",
                           "image_url": "https://picsum.photos/1"})
    assert res.status_code == 200, res.text
    rows = _trail("highlight_update", "Audit same")
    assert [r["detail"] for r in rows] == [f"#{hl['id']} · no changes"]


def test_showing_and_hiding_a_highlight_is_recorded():
    hl = _new_highlight("Audit toggle", image_url="https://picsum.photos/2")
    for _ in range(2):
        res = client.post(f"/api/admin/content/highlights/{hl['id']}/toggle",
                          headers=_headers())
        assert res.status_code == 200, res.text

    rows = _trail("highlight_toggle", "Audit toggle")
    assert [r["detail"] for r in rows] == [      # newest first
        f"#{hl['id']} · hidden -> shown",
        f"#{hl['id']} · shown -> hidden",
    ]
    assert all(r["actor"] == _ADMIN_EMAIL for r in rows)


def test_deleting_a_highlight_records_what_it_held():
    spot = _spot("/uploads/hl-audit-delete.jpg")
    hl = _new_highlight("Audit delete", place_id=spot["id"])

    res = client.delete(f"/api/admin/content/highlights/{hl['id']}",
                        headers=_headers())
    assert res.status_code == 200, res.text

    rows = _trail("highlight_delete", "Audit delete")
    assert len(rows) == 1
    assert rows[0]["actor"] == _ADMIN_EMAIL
    assert rows[0]["severity"] == "warning"
    assert rows[0]["detail"] == \
        f"#{hl['id']} · spot {spot['id']} · /uploads/hl-audit-delete.jpg"


def test_linking_a_bare_highlight_to_a_spot_reads_from_none():
    hl = _new_highlight("Audit bare")
    rows = _trail("highlight_create", "Audit bare")
    assert [r["detail"] for r in rows] == [f"#{hl['id']} · no spot · no image"]

    spot = _spot("/uploads/hl-audit-bare.jpg")
    res = client.put(f"/api/admin/content/highlights/{hl['id']}",
                     headers=_headers(),
                     json={"title": "Audit bare", "place_id": spot["id"],
                           "active": False})
    assert res.status_code == 200, res.text
    rows = _trail("highlight_update", "Audit bare")
    assert [r["detail"] for r in rows] == [
        f"#{hl['id']} · spot none -> {spot['id']}"
        " · image none -> /uploads/hl-audit-bare.jpg · shown -> hidden"]


def test_a_change_to_a_missing_highlight_is_refused_and_writes_nothing():
    # The toggle used to answer "success" for an id that no longer exists, so
    # a stale dashboard reported a change that never happened.
    missing = 987654
    assert client.delete(f"/api/admin/content/highlights/{missing}",
                         headers=_headers()).status_code == 404
    assert client.post(f"/api/admin/content/highlights/{missing}/toggle",
                       headers=_headers()).status_code == 404
    assert not _audit(q=f"#{missing}")


# ── Spot and Top Destination changes leave a trail too ───────────────────────
#
# They release images as well -- the path that cost the museum its photo -- so
# they get the same record as highlights.

def _dashboard_spot(name, image_url="", **over):
    """The exact body the dashboard's Locations form sends: '' for empty text,
    never created_by. An untouched save must therefore read 'no changes'."""
    n = next(_spot_n)
    body = {"place_name": name, "latitude": 52.5 + n / 1000,
            "longitude": -1.5 - n / 1000, "description": "",
            "image_url": image_url, "is_paid": False, "is_24_hours": False,
            "opening_time": None, "closing_time": None, "seed_rating": None,
            "seed_count": None, "category_ids": []}
    body.update(over)
    return body


def _post_spot(body):
    res = client.post("/api/admin/places", headers=_headers(), json=body)
    assert res.status_code == 200, res.text
    return res.json()


def test_creating_a_spot_records_who_where_and_its_image():
    p = _post_spot(_dashboard_spot("Audit spot create",
                                   "/uploads/spot-audit-create.jpg"))
    rows = _trail("place_create", "Audit spot create")
    assert len(rows) == 1
    assert rows[0]["actor"] == _ADMIN_EMAIL
    assert rows[0]["detail"] == (f"#{p['id']} · {p['latitude']}, {p['longitude']}"
                                 " · /uploads/spot-audit-create.jpg")


def test_a_spot_edit_records_only_what_changed():
    body = _dashboard_spot("Audit spot before", "/uploads/spot-audit-a.jpg")
    p = _post_spot(body)
    body.update(place_name="Audit spot after", description="A long new text",
                image_url="/uploads/spot-audit-b.jpg", is_paid=True)
    res = client.put(f"/api/admin/places/{p['id']}", headers=_headers(), json=body)
    assert res.status_code == 200, res.text

    rows = _trail("place_update", "Audit spot after")
    assert len(rows) == 1
    assert rows[0]["actor"] == _ADMIN_EMAIL
    assert rows[0]["detail"] == (
        f"#{p['id']} · name Audit spot before -> Audit spot after"
        " · image /uploads/spot-audit-a.jpg -> /uploads/spot-audit-b.jpg"
        " · description edited · paid no -> yes")


def test_an_untouched_spot_save_says_no_changes():
    body = _dashboard_spot("Audit spot same")
    p = _post_spot(body)
    res = client.put(f"/api/admin/places/{p['id']}", headers=_headers(), json=body)
    assert res.status_code == 200, res.text
    rows = _trail("place_update", "Audit spot same")
    assert [r["detail"] for r in rows] == [f"#{p['id']} · no changes"]


def test_an_admin_edit_keeps_the_travellers_credit_for_a_spot():
    # The dashboard never sends created_by, and the schema default None used
    # to overwrite it on every admin edit: the traveller lost the spot from
    # their Connect contributions and would get no notice of a rejection.
    body = _dashboard_spot("Audit spot credited")
    db = main.SessionLocal()
    try:
        place = main.Place(place_name=body["place_name"],
                           latitude=round(body["latitude"], main.COORD_DP),
                           longitude=round(body["longitude"], main.COORD_DP),
                           status="pending", created_by="traveller@test.com")
        db.add(place)
        db.commit()
        place_id = place.id
    finally:
        db.close()

    body["description"] = "Tidied up by the admin"
    res = client.put(f"/api/admin/places/{place_id}", headers=_headers(), json=body)
    assert res.status_code == 200, res.text

    db = main.SessionLocal()
    try:
        kept = db.get(main.Place, place_id).created_by
    finally:
        db.close()
    assert kept == "traveller@test.com"
    rows = _trail("place_update", "Audit spot credited")
    assert [r["detail"] for r in rows] == [f"#{place_id} · description edited"]


def test_deleting_a_spot_records_what_went_with_it():
    p = _post_spot(_dashboard_spot("Audit spot delete",
                                   "/uploads/spot-audit-delete.jpg"))
    db = main.SessionLocal()
    try:
        db.add(main.VisitPhoto(user_email="t@test.com", place_id=p["id"],
                               image_url="/uploads/spot-audit-visit.jpg",
                               created_at="2026-10-05"))
        db.add(main.PlaceRating(user_email="t@test.com", place_id=p["id"],
                                rating=5))
        db.commit()
    finally:
        db.close()

    res = client.delete(f"/api/admin/places/{p['id']}", headers=_headers())
    assert res.status_code == 200, res.text

    rows = _trail("place_delete", "Audit spot delete")
    assert len(rows) == 1
    assert rows[0]["actor"] == _ADMIN_EMAIL
    assert rows[0]["severity"] == "warning"
    assert rows[0]["detail"] == (
        f"#{p['id']} · {p['latitude']}, {p['longitude']}"
        " · /uploads/spot-audit-delete.jpg · 1 visit photo(s) · 1 rating(s)")


def test_deleting_a_spot_unlinks_and_names_its_highlights():
    # A highlight losing its spot is a Home change this delete caused, and
    # the place <-> highlight link is what #16 turned on.
    p = _post_spot(_dashboard_spot("Audit spot linked",
                                   "/uploads/spot-audit-linked.jpg"))
    hl = _new_highlight("Audit linked highlight", place_id=p["id"])

    res = client.delete(f"/api/admin/places/{p['id']}", headers=_headers())
    assert res.status_code == 200, res.text

    rows = _trail("place_delete", "Audit spot linked")
    assert rows[0]["detail"].endswith(
        f"0 visit photo(s) · 0 rating(s) · unlinked highlight(s) #{hl['id']}")
    db = main.SessionLocal()
    try:
        assert db.get(main.Highlight, hl["id"]).place_id is None, \
            "SQLite must unlink it too, as Postgres's ON DELETE SET NULL does"
    finally:
        db.close()


def test_an_edit_only_writes_the_fields_it_sends():
    # Writing every schema field rebuilt the row from defaults: anything a
    # client left out was reset (the contributor, above, was one case).
    res = client.post("/api/admin/categories", headers=_headers(),
                      json={"name": "Audit Museum"})
    assert res.status_code == 200, res.text
    museum = res.json()["id"]
    body = _dashboard_spot("Audit spot partial", "/uploads/spot-audit-p.jpg",
                           description="Keep me", is_paid=True,
                           category_ids=[museum])
    p = _post_spot(body)

    lean = {k: body[k] for k in ("place_name", "latitude", "longitude")}
    res = client.put(f"/api/admin/places/{p['id']}", headers=_headers(), json=lean)
    assert res.status_code == 200, res.text
    kept = res.json()
    assert kept["image_url"] == "/uploads/spot-audit-p.jpg"
    assert kept["description"] == "Keep me"
    assert kept["is_paid"] is True
    assert [c["name"] for c in kept["categories"]] == ["Audit Museum"]
    rows = _trail("place_update", "Audit spot partial")
    assert [r["detail"] for r in rows] == [f"#{p['id']} · no changes"]


def test_categories_and_an_explicit_contributor_are_diffed():
    ids = []
    for name in ("Audit Castle", "Audit Garden"):
        res = client.post("/api/admin/categories", headers=_headers(),
                          json={"name": name})
        assert res.status_code == 200, res.text
        ids.append(res.json()["id"])
    body = _dashboard_spot("Audit spot cats", category_ids=list(ids))
    p = _post_spot(body)

    body["category_ids"] = list(reversed(ids))          # same set, new order
    res = client.put(f"/api/admin/places/{p['id']}", headers=_headers(), json=body)
    assert res.status_code == 200, res.text
    body.update(category_ids=[ids[0]], created_by="new_owner@test.com")
    res = client.put(f"/api/admin/places/{p['id']}", headers=_headers(), json=body)
    assert res.status_code == 200, res.text

    rows = _trail("place_update", "Audit spot cats")
    assert [r["detail"] for r in rows] == [       # newest first
        f"#{p['id']} · categories Audit Castle, Audit Garden -> Audit Castle"
        " · contributor none -> new_owner@test.com",
        f"#{p['id']} · no changes",
    ]


def test_top_destination_changes_are_recorded():
    res = client.post("/api/admin/content/destinations", headers=_headers(),
                      json={"title": "Audit dest", "price": "£40",
                            "image_url": "/uploads/dest-audit-a.jpg"})
    assert res.status_code == 200, res.text
    d = res.json()
    res = client.put(f"/api/admin/content/destinations/{d['id']}",
                     headers=_headers(),
                     json={"title": "Audit dest", "price": "£45",
                           "image_url": "/uploads/dest-audit-a.jpg"})
    assert res.status_code == 200, res.text
    res = client.delete(f"/api/admin/content/destinations/{d['id']}",
                        headers=_headers())
    assert res.status_code == 200, res.text

    made = _trail("destination_create", "Audit dest")
    edited = _trail("destination_update", "Audit dest")
    gone = _trail("destination_delete", "Audit dest")
    assert [r["detail"] for r in made] == \
        [f"#{d['id']} · £40 · /uploads/dest-audit-a.jpg"]
    assert [r["detail"] for r in edited] == [f"#{d['id']} · price £40 -> £45"]
    assert [r["detail"] for r in gone] == \
        [f"#{d['id']} · £45 · /uploads/dest-audit-a.jpg"]
    assert gone[0]["severity"] == "warning"
    assert all(r["actor"] == _ADMIN_EMAIL for r in made + edited + gone)


def test_deleting_a_missing_spot_or_destination_writes_nothing():
    missing = 876543
    assert client.delete(f"/api/admin/places/{missing}",
                         headers=_headers()).status_code == 404
    assert client.delete(f"/api/admin/content/destinations/{missing}",
                         headers=_headers()).status_code == 404
    assert not _audit(q=f"#{missing}")
