"""share_page.py: the share-link token, the share page's HTML, and the two
.well-known files. Pure functions, so no database and no app import.

The token is the link: it must be stable (every share of a spot is the same
link), unguessable without the key, and must not carry the place id. The page
is read by link-preview crawlers and by people, so every value is escaped and
the CSP hashes must match the exact inline style and script it ships.
"""
import base64
import hashlib
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import share_page  # noqa: E402

KEY = share_page.share_key("a-dedicated-share-secret", "jwt")
PLAY = "https://play.google.com/store/apps/details?id=com.goyonders.goyo&pcampaignid=web_share"
APP_STORE = "https://apps.apple.com/app/id6825384223"
DEFAULT_IMAGE = "https://goyonders.com/og/goyo-card.jpg"
FP1 = ":".join(["AB"] * 32)
FP2 = ":".join(["0f"] * 32)


def _page(**over):
    args = dict(name="Edinburgh Castle", description="A fortress on a rock.",
                image_url="https://media.test/castle.jpg",
                canonical_url="https://goyonders.com/p/AAAAAAAAAAAAAAAA",
                play_url=PLAY, app_store_url=APP_STORE, app_store_id="6825384223",
                android_package="com.goyonders.goyo", default_image=DEFAULT_IMAGE)
    args.update(over)
    return share_page.render_place_page(**args)


def _meta(html, prop):
    m = re.search(r'<meta (?:property|name)="%s" content="([^"]*)"' % re.escape(prop), html)
    return m.group(1) if m else None


# ── the token ──────────────────────────────────────────────────────────────

def test_token_is_16_url_safe_characters_and_stable():
    t = share_page.share_token(KEY, 42)
    assert len(t) == 16
    assert share_page.TOKEN_RE.match(t)
    assert share_page.share_token(KEY, 42) == t


def test_token_differs_per_place_and_per_key():
    assert share_page.share_token(KEY, 42) != share_page.share_token(KEY, 43)
    other = share_page.share_key("another-secret", "jwt")
    assert share_page.share_token(other, 42) != share_page.share_token(KEY, 42)


def test_token_does_not_carry_the_id():
    t = share_page.share_token(KEY, 42)
    assert "42" not in t
    raw = base64.urlsafe_b64decode(t + "==")
    assert b"42" not in raw


def test_blank_share_secret_derives_a_key_from_the_jwt_secret():
    derived = share_page.share_key("", "the-jwt-secret")
    assert derived != b"the-jwt-secret"
    assert derived == share_page.share_key("   ", "the-jwt-secret")
    assert derived != share_page.share_key("", "another-jwt-secret")
    assert share_page.share_key("dedicated", "the-jwt-secret") != derived


def test_token_pattern_rejects_other_shapes():
    for bad in ("", "short", "A" * 15, "A" * 17, "AAAAAAAAAAAAAAA=", "../AAAAAAAAAAAAA",
                "AAAAAAAAAAAAAAA/", "AAAAAAAAAAAAAAA."):
        assert not share_page.TOKEN_RE.match(bad), bad


# ── media ──────────────────────────────────────────────────────────────────

def test_media_rules():
    f = share_page.absolute_media_url
    assert f("https://images.example/x.jpg", "https://media.test") == "https://images.example/x.jpg"
    assert f("/uploads/abc.jpg", "https://media.test") == "https://media.test/abc.jpg"
    assert f("/uploads/abc.jpg", "https://media.test/") == "https://media.test/abc.jpg"
    assert f("/uploads/abc.jpg", "") is None
    assert f("http://images.example/x.jpg", "https://media.test") is None
    assert f("javascript:alert(1)", "https://media.test") is None
    assert f("", "https://media.test") is None
    assert f(None, "https://media.test") is None


# ── the page ───────────────────────────────────────────────────────────────

def test_page_carries_the_open_graph_and_twitter_tags():
    html = _page()
    assert _meta(html, "og:title") == "Edinburgh Castle"
    assert _meta(html, "og:description") == "A fortress on a rock."
    assert _meta(html, "og:image") == "https://media.test/castle.jpg"
    assert _meta(html, "og:url") == "https://goyonders.com/p/AAAAAAAAAAAAAAAA"
    assert _meta(html, "og:site_name") == "GoYo"
    assert _meta(html, "og:type") == "website"
    assert _meta(html, "twitter:card") == "summary_large_image"
    assert _meta(html, "apple-itunes-app") == "app-id=6825384223"
    assert '<link rel="canonical" href="https://goyonders.com/p/AAAAAAAAAAAAAAAA">' in html
    assert 'href="%s"' % APP_STORE in html
    assert 'href="%s"' % PLAY.replace("&", "&amp;") in html


def test_page_without_an_image_uses_the_site_card():
    html = _page(image_url=None)
    assert _meta(html, "og:image") == DEFAULT_IMAGE


def test_page_without_a_description_uses_a_generic_line():
    html = _page(description=None)
    assert _meta(html, "og:description")
    assert "GoYo" in _meta(html, "og:description")


def test_every_value_is_escaped():
    evil = '<script>alert("x")</script>"\'&'
    html = _page(name=evil, description=evil)
    assert "<script>alert" not in html
    assert '"\'&' not in html
    assert "&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt;" in html


def test_long_description_is_cut_on_a_word_for_the_preview():
    words = ("word " * 120).strip()
    html = _page(description=words)
    og = _meta(html, "og:description")
    assert og.endswith("…")
    assert len(og) <= 201
    assert not og[:-1].endswith(" ")
    assert og[:-1].split(" ")[-1] == "word"


def test_csp_hashes_match_the_inline_style_and_script():
    def h(s):
        return "'sha256-%s'" % base64.b64encode(hashlib.sha256(s.encode()).digest()).decode()
    assert "style-src %s" % h(share_page.PAGE_CSS) in share_page.CSP
    assert "script-src %s" % h(share_page.PAGE_JS) in share_page.CSP
    assert "default-src 'none'" in share_page.CSP
    assert "frame-ancestors 'none'" in share_page.CSP
    html = _page()
    assert "<style>%s</style>" % share_page.PAGE_CSS in html
    assert "<script>%s</script>" % share_page.PAGE_JS in html
    # The missing page ships the very same inline blocks, so one CSP fits both.
    missing = share_page.render_missing_page(play_url=PLAY, app_store_url=APP_STORE,
                                             app_store_id="6825384223",
                                             default_image=DEFAULT_IMAGE)
    assert "<style>%s</style>" % share_page.PAGE_CSS in missing


def test_platform_routing_data_lives_in_attributes():
    html = _page()
    intent = ("intent://goyonders.com/p/AAAAAAAAAAAAAAAA#Intent;scheme=https;"
              "package=com.goyonders.goyo;S.browser_fallback_url=")
    assert 'data-intent="%s' % intent in html
    assert 'data-ios="%s"' % APP_STORE in html
    # The script itself holds no page values.
    assert "AAAAAAAAAAAAAAAA" not in share_page.PAGE_JS
    assert "stay" in share_page.PAGE_JS


def test_missing_page_has_no_place_data():
    html = share_page.render_missing_page(play_url=PLAY, app_store_url=APP_STORE,
                                          app_store_id="6825384223",
                                          default_image=DEFAULT_IMAGE)
    assert "isn&#x27;t on GoYo" in html or "isn't on GoYo" in html
    assert 'href="%s"' % APP_STORE in html
    assert "data-intent=" not in html
    assert '<meta name="robots" content="noindex">' in html


def _trip_page(url="https://goyonders.com/t/" + "B" * 22):
    return share_page.render_trip_page(
        url=url, play_url=PLAY, app_store_url=APP_STORE, app_store_id="6825384223",
        android_package="com.goyonders.goyo", default_image=DEFAULT_IMAGE)


def test_trip_page_ships_the_blocks_its_own_csp_allows():
    def h(s):
        return "'sha256-%s'" % base64.b64encode(hashlib.sha256(s.encode()).digest()).decode()
    for html in (_trip_page(), _trip_page(None)):
        assert "<style>%s</style>" % share_page.TRIP_CSS in html
        assert "<script>%s</script>" % share_page.TRIP_JS in html
        assert html.count("<style") == html.count("<script") == 1
        assert " style=" not in html and " onclick=" not in html
    assert h(share_page.TRIP_CSS) in share_page.TRIP_CSP
    assert h(share_page.TRIP_JS) in share_page.TRIP_CSP
    assert "default-src 'none'" in share_page.TRIP_CSP


def test_trip_page_says_what_to_do_and_leaves_by_itself_nowhere():
    html = _trip_page()
    assert "Someone shared a trip with you on GoYo" in html
    assert "Installed GoYo? Come back and tap the link again." in html
    assert ('data-intent="intent://goyonders.com/t/%s#Intent;scheme=https;'
            "package=com.goyonders.goyo;S.browser_fallback_url=" % ("B" * 22)) in html
    # Only the button leads anywhere: there is something to read first.
    assert "location." not in share_page.TRIP_JS
    assert "setTimeout" not in share_page.TRIP_JS


def test_trip_page_for_a_link_cut_short_names_no_link():
    html = _trip_page(None)
    assert "This link is incomplete" in html
    assert "data-intent=" not in html and "/t/" not in html.split("<main")[1]


# ── .well-known ────────────────────────────────────────────────────────────

def test_assetlinks_blank_is_an_empty_list():
    assert share_page.assetlinks_json("") == []
    assert share_page.assetlinks_json("   ") == []


def test_assetlinks_keeps_good_entries_and_drops_bad_ones():
    spec = "com.goyonders.goyo=%s|%s; com.bad=nothex ;=%s" % (FP1, FP2, FP1)
    out = share_page.assetlinks_json(spec)
    assert out == [{
        "relation": ["delegate_permission/common.handle_all_urls"],
        "target": {"namespace": "android_app", "package_name": "com.goyonders.goyo",
                   "sha256_cert_fingerprints": [FP1, FP2.upper()]},
    }]
    json.dumps(out)


def test_assetlinks_drops_a_package_whose_every_fingerprint_is_bad():
    assert share_page.assetlinks_json("com.goyonders.goyo=AB:CD") == []


def test_aasa_needs_a_real_team_id():
    assert share_page.aasa_json("", "com.goyonders.goyo") is None
    assert share_page.aasa_json("<APPLE_TEAM_ID>", "com.goyonders.goyo") is None
    assert share_page.aasa_json("abc", "com.goyonders.goyo") is None
    out = share_page.aasa_json("ABCDE12345", "com.goyonders.goyo")
    assert out == {"applinks": {"details": [{
        "appIDs": ["ABCDE12345.com.goyonders.goyo"],
        "components": [{"/": "/p/*"}, {"/": "/t/*"}],
    }]}}
