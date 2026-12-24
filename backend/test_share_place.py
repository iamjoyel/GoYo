"""Share Place routes: minting a spot's link, resolving it, the public share
page, and the two .well-known files that let the link open GoYo.

Only someone with a recorded visit to an approved spot gets its link, and
only an approved spot resolves. The page is what WhatsApp, iMessage and the
other link-preview crawlers read, so its tags are checked with their user
agents, and a spot that is no longer public must leak nothing about itself.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import itertools
import os
import re
import sys

import pytest

_SCRATCH_DB = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "_test_share_place.db")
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
import share_page  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

client = TestClient(main.app)

VISITOR = "share_visitor@example.com"
OTHER = "share_other@example.com"
WHATSAPP = {"User-Agent": "WhatsApp/2.23.20.0 A"}
FACEBOOK = {"User-Agent": "facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)"}
LINK_RE = re.compile(r"^https://goyonders\.com/p/([A-Za-z0-9_-]{16})$")
FP = ":".join(["AB"] * 32)
_seq = itertools.count(1)


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _wipe():
    db = main.SessionLocal()
    for model in (main.PlaceVisit, main.Place):
        db.query(model).delete()
    db.query(main.User).filter(main.User.email.in_([VISITOR, OTHER])).delete(
        synchronize_session=False)
    db.commit()
    db.close()
    main._invalidate_places_cache()
    # Users are recreated with new ids each test; the session check caches
    # address -> account id, so a stale entry would refuse the new account.
    main._TOKEN_VERSIONS.clear()


@pytest.fixture(autouse=True)
def _clean():
    _wipe()
    yield
    _wipe()   # CI runs every file against one database: leave no rows behind


def _user_id(email):
    db = main.SessionLocal()
    try:
        user = db.query(main.User).filter(main.User.email == email).first()
        if not user:
            user = main.User(user_name=email.split("@")[0], email=email,
                             password="x", role="User", status="Active",
                             joined="2026-01-01")
            db.add(user)
            db.commit()
        return user.id
    finally:
        db.close()


def _headers(email):
    _user_id(email)
    return {"Authorization": f"Bearer {main.create_session_token(email)}"}


def _make_place(**fields) -> int:
    n = next(_seq)
    db = main.SessionLocal()
    try:
        place = main.Place(
            latitude=fields.pop("latitude", 55.0 + n * 0.05),
            longitude=fields.pop("longitude", -3.0 + n * 0.05),
            place_name=fields.pop("place_name", f"Castle {n}"),
            status=fields.pop("status", "approved"),
            **fields)
        db.add(place)
        db.commit()
        return place.id
    finally:
        db.close()


def _visit(email, place_id):
    uid = _user_id(email)
    db = main.SessionLocal()
    try:
        db.add(main.PlaceVisit(user_id=uid, owner_state="owned", user_email=email,
                               place_id=place_id, visited_at="2026-11-22T10:00:00",
                               lat=0.0, lon=0.0, points_awarded=10))
        db.commit()
    finally:
        db.close()


def _set_status(place_id, status):
    db = main.SessionLocal()
    try:
        db.query(main.Place).filter(main.Place.id == place_id).update({"status": status})
        db.commit()
    finally:
        db.close()
    main._invalidate_places_cache()


def _link(place_id, email=VISITOR):
    r = client.get(f"/api/app/places/{place_id}/share-link", headers=_headers(email))
    assert r.status_code == 200, r.text
    return r.json()["url"]


def _meta(html, prop):
    m = re.search(r'<meta (?:property|name)="%s" content="([^"]*)"' % re.escape(prop), html)
    return m.group(1) if m else None


# ── minting ────────────────────────────────────────────────────────────────

def test_share_link_needs_a_session():
    pid = _make_place()
    assert client.get(f"/api/app/places/{pid}/share-link").status_code == 401
    r = client.get(f"/api/app/places/{pid}/share-link",
                   headers={"Authorization": "Bearer not-a-token"})
    assert r.status_code == 401


def test_share_link_needs_a_visit():
    pid = _make_place()
    r = client.get(f"/api/app/places/{pid}/share-link", headers=_headers(VISITOR))
    assert r.status_code == 403
    assert r.json()["detail"] == "Complete this spot to share it"


def test_another_accounts_visit_does_not_count():
    pid = _make_place()
    _visit(OTHER, pid)
    r = client.get(f"/api/app/places/{pid}/share-link", headers=_headers(VISITOR))
    assert r.status_code == 403


def test_share_link_is_only_for_approved_spots():
    pending = _make_place(status="pending", created_by=VISITOR)
    rejected = _make_place(status="rejected")
    for pid in (pending, rejected):
        _visit(VISITOR, pid)
        r = client.get(f"/api/app/places/{pid}/share-link", headers=_headers(VISITOR))
        assert r.status_code == 404, pid
    r = client.get("/api/app/places/999999/share-link", headers=_headers(VISITOR))
    assert r.status_code == 404


def test_visitor_gets_a_stable_opaque_link():
    pid = _make_place()
    _visit(VISITOR, pid)
    r = client.get(f"/api/app/places/{pid}/share-link", headers=_headers(VISITOR))
    assert r.status_code == 200
    assert r.headers["cache-control"] == "private, no-store"
    url = r.json()["url"]
    token = LINK_RE.match(url).group(1)
    assert str(pid) != token
    assert f"/{pid}" not in url
    assert _link(pid) == url


# ── resolving ──────────────────────────────────────────────────────────────

def test_token_resolves_to_its_spot():
    pid = _make_place()
    _make_place()  # a neighbour, so the lookup has something to miss
    _visit(VISITOR, pid)
    token = LINK_RE.match(_link(pid)).group(1)
    r = client.get(f"/api/app/places/shared/{token}")
    assert r.status_code == 200
    assert r.json() == {"id": pid}
    assert r.headers["cache-control"] == "public, max-age=300"


def test_token_stops_resolving_once_the_spot_is_not_public():
    pid = _make_place()
    _visit(VISITOR, pid)
    token = LINK_RE.match(_link(pid)).group(1)
    _set_status(pid, "rejected")
    assert client.get(f"/api/app/places/shared/{token}").status_code == 404


def test_unknown_and_malformed_tokens_are_404():
    _make_place()
    for token in ("AAAAAAAAAAAAAAAA", "A" * 17, "short"):
        assert client.get(f"/api/app/places/shared/{token}").status_code == 404, token


# ── the share page ─────────────────────────────────────────────────────────

def test_page_for_crawlers(monkeypatch):
    monkeypatch.setattr(main, "R2_PUBLIC_BASE", "https://media.test")
    pid = _make_place(place_name="Edinburgh Castle",
                      description="A fortress on Castle Rock.",
                      image_url="/uploads/castle.jpg")
    _visit(VISITOR, pid)
    url = _link(pid)
    path = url[len("https://goyonders.com"):]
    for ua in (WHATSAPP, FACEBOOK):
        r = client.get(path, headers=ua)
        assert r.status_code == 200
        assert r.headers["content-type"] == "text/html; charset=utf-8"
        html = r.text
        assert _meta(html, "og:title") == "Edinburgh Castle"
        assert _meta(html, "og:description") == "A fortress on Castle Rock."
        # The ~100 KB 800 px variant, not the original: WhatsApp skips big images.
        assert _meta(html, "og:image") == "https://media.test/castle_md.webp"
        assert _meta(html, "og:url") == url
        assert _meta(html, "twitter:card") == "summary_large_image"
        assert r.headers["content-security-policy"] == share_page.CSP
        assert r.headers["cache-control"] == "public, max-age=300"
        assert r.headers["x-frame-options"] == "DENY"


def test_page_keeps_an_absolute_photo_as_it_is(monkeypatch):
    monkeypatch.setattr(main, "R2_PUBLIC_BASE", "https://media.test")
    pid = _make_place(image_url="https://images.example/castle.jpg")
    _visit(VISITOR, pid)
    path = _link(pid)[len("https://goyonders.com"):]
    html = client.get(path, headers=WHATSAPP).text
    assert _meta(html, "og:image") == "https://images.example/castle.jpg"


def test_page_without_a_media_base_falls_back_to_the_site_card(monkeypatch):
    monkeypatch.setattr(main, "R2_PUBLIC_BASE", "")
    pid = _make_place(image_url="/uploads/castle.jpg")
    _visit(VISITOR, pid)
    path = _link(pid)[len("https://goyonders.com"):]
    html = client.get(path, headers=WHATSAPP).text
    assert _meta(html, "og:image") == "https://goyonders.com/og/goyo-card.jpg"


def test_page_escapes_the_place():
    pid = _make_place(place_name='<img src=x onerror="alert(1)">',
                      description="<script>alert(2)</script>")
    _visit(VISITOR, pid)
    path = _link(pid)[len("https://goyonders.com"):]
    html = client.get(path).text
    assert "<img src=x" not in html
    assert "<script>alert(2)" not in html
    assert "&lt;img src=x onerror=&quot;alert(1)&quot;&gt;" in html


def test_page_for_a_spot_that_is_no_longer_public_says_nothing_about_it():
    pid = _make_place(place_name="Secret Hut", description="Hidden away.",
                      image_url="https://images.example/hut.jpg")
    _visit(VISITOR, pid)
    path = _link(pid)[len("https://goyonders.com"):]
    _set_status(pid, "pending")
    r = client.get(path, headers=WHATSAPP)
    assert r.status_code == 404
    assert r.headers["content-type"] == "text/html; charset=utf-8"
    assert r.headers["cache-control"] == "public, max-age=60"
    assert r.headers["content-security-policy"] == share_page.CSP
    for leak in ("Secret Hut", "Hidden away", "hut.jpg"):
        assert leak not in r.text
    assert "apps.apple.com/app/id6825384223" in r.text


def test_page_for_a_malformed_token_is_the_generic_404():
    r = client.get("/p/not-a-token")
    assert r.status_code == 404
    assert "text/html" in r.headers["content-type"]


def test_page_answers_head():
    pid = _make_place()
    _visit(VISITOR, pid)
    path = _link(pid)[len("https://goyonders.com"):]
    r = client.head(path)
    assert r.status_code == 200
    assert r.headers["content-security-policy"] == share_page.CSP


# ── .well-known ────────────────────────────────────────────────────────────

def test_assetlinks_unset_is_an_empty_list(monkeypatch):
    monkeypatch.setattr(main, "ANDROID_APP_LINKS", "")
    r = client.get("/.well-known/assetlinks.json", follow_redirects=False)
    assert r.status_code == 200
    assert r.headers["content-type"].startswith("application/json")
    assert r.json() == []


def test_assetlinks_lists_the_app(monkeypatch):
    monkeypatch.setattr(main, "ANDROID_APP_LINKS", f"com.goyonders.goyo={FP}")
    r = client.get("/.well-known/assetlinks.json", follow_redirects=False)
    assert r.status_code == 200
    assert r.headers["cache-control"] == "public, max-age=3600"
    [statement] = r.json()
    assert statement["relation"] == ["delegate_permission/common.handle_all_urls"]
    assert statement["target"]["package_name"] == "com.goyonders.goyo"
    assert statement["target"]["sha256_cert_fingerprints"] == [FP]


def test_aasa_is_404_until_the_team_id_is_set(monkeypatch):
    monkeypatch.setattr(main, "IOS_TEAM_ID", "")
    r = client.get("/.well-known/apple-app-site-association", follow_redirects=False)
    assert r.status_code == 404


def test_aasa_names_the_app(monkeypatch):
    monkeypatch.setattr(main, "IOS_TEAM_ID", "ABCDE12345")
    r = client.get("/.well-known/apple-app-site-association", follow_redirects=False)
    assert r.status_code == 200
    assert r.headers["content-type"].startswith("application/json")
    body = r.json()
    assert body["applinks"]["details"][0]["appIDs"] == ["ABCDE12345.com.goyonders.goyo"]
    assert body["applinks"]["details"][0]["components"] == [
        {"/": "/p/*"}, {"/": "/t/*"}]
