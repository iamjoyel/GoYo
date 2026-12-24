"""Share links for a spot: the token, the public page, and the .well-known files.
And the one page for every link to a trip, which says nothing of the trip.

A shared spot's link is https://goyonders.com/p/<token>. The token is derived
from the place id with a keyed HMAC, so nothing new is stored, every share of
a spot is the same link, and without the key nobody can guess one or read the
place id out of it (the owner's "make the link secure", 2026-11-22). main.py
resolves a token by hashing the ids it already holds in the approved-places
cache, so only an approved spot ever resolves.

Pure on purpose: no FastAPI, no SQLAlchemy, no environment reads. main.py owns
the configuration and the routes; this module owns the bytes they serve.
"""
import base64
import hashlib
import hmac
import html
import re
from typing import Optional
from urllib.parse import quote

_TOKEN_CONTEXT = "goyo-share-place:v1:"
_KEY_CONTEXT = b"goyo-share-link-key"

TOKEN_RE = re.compile(r"^[A-Za-z0-9_-]{16}$")
# A link to a trip has a random one, for fullmatch: secrets.token_urlsafe(16).
TRIP_TOKEN_RE = re.compile(r"[A-Za-z0-9_-]{22}")
_FINGERPRINT_RE = re.compile(r"^([0-9A-F]{2}:){31}[0-9A-F]{2}$")
_TEAM_ID_RE = re.compile(r"^[A-Z0-9]{10}$")


def share_key(share_secret: str, jwt_secret: str) -> bytes:
    """The HMAC key for share tokens.

    GOYO_SHARE_LINK_SECRET when it is set. Otherwise one derived from the JWT
    secret, so a deploy needs no new variable; it is derived rather than the
    JWT secret itself so a token can never double as anything session-shaped.
    Changing whichever one is in use breaks every link already sent.
    """
    secret = (share_secret or "").strip()
    if secret:
        return secret.encode("utf-8")
    return hmac.new((jwt_secret or "").encode("utf-8"), _KEY_CONTEXT,
                    hashlib.sha256).digest()


def share_token(key: bytes, place_id: int) -> str:
    """16 url-safe characters: the first 96 bits of HMAC-SHA256 over the id."""
    mac = hmac.new(key, f"{_TOKEN_CONTEXT}{int(place_id)}".encode("ascii"),
                   hashlib.sha256).digest()[:12]
    return base64.urlsafe_b64encode(mac).decode("ascii").rstrip("=")


def absolute_media_url(image_url: Optional[str], public_base: str) -> Optional[str]:
    """The place photo as an absolute https URL a crawler can fetch.

    The app's own rule (ApiConfig.mediaUrl): a stored /uploads/<key> lives at
    the public media base; an absolute URL is used as it is. Only https is
    returned, since the page's CSP allows https images only. The request's
    Host header is never used: the page is publicly cacheable, so a forged
    Host must not be able to choose the image.
    """
    url = (image_url or "").strip()
    if url.startswith("https://"):
        return url
    base = (public_base or "").strip().rstrip("/")
    if url.startswith("/uploads/") and base.startswith("https://"):
        key = url[len("/uploads/"):]
        return f"{base}/{key}" if key else None
    return None


def _cut(text: Optional[str], limit: int) -> str:
    """Whitespace collapsed, then cut on a word boundary with an ellipsis."""
    flat = " ".join((text or "").split())
    if len(flat) <= limit:
        return flat
    cut = flat[:limit]
    if " " in cut:
        cut = cut.rsplit(" ", 1)[0]
    return cut.rstrip(" ,.;:-") + "…"


def _e(value: str) -> str:
    return html.escape(value or "", quote=True)


# The inline style and script are constants so one CSP hash fits every page;
# per-page values reach the script through data- attributes on <main>.
PAGE_CSS = (
    ":root{color-scheme:light dark;--page:#f6f8fb;--surface:#fcfdfe;--ink:#0f1b3b;"
    "--muted:#5c6678;--line:#e3e8f0;--accent:#0c7268;--on-accent:#fcfdfe}"
    "@media (prefers-color-scheme:dark){:root{--page:#0b1220;--surface:#141c2e;"
    "--ink:#eef2f8;--muted:#a3adbf;--line:#24304a;--accent:#4ee2d6;--on-accent:#0b1220}}"
    "*{box-sizing:border-box}"
    "body{margin:0;min-height:100vh;display:flex;flex-direction:column;align-items:center;"
    "justify-content:center;gap:20px;padding:24px 16px;background:var(--page);color:var(--ink);"
    "font:16px/1.5 -apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif}"
    ".card{width:100%;max-width:440px;background:var(--surface);border:1px solid var(--line);"
    "border-radius:24px;overflow:hidden;box-shadow:0 12px 40px rgba(15,27,59,.10)}"
    ".photo{display:block;width:100%;aspect-ratio:16/10;object-fit:cover;background:var(--line)}"
    ".body{padding:20px 22px 24px}"
    ".eyebrow{margin:0 0 4px;font-size:13px;font-weight:600;letter-spacing:.02em;color:var(--accent)}"
    "h1{margin:0 0 8px;font-size:26px;line-height:1.15;letter-spacing:-.01em}"
    ".text{margin:0 0 20px;color:var(--muted)}"
    ".open{display:block;text-align:center;text-decoration:none;font-weight:600;"
    "padding:14px 18px;border-radius:14px;background:var(--accent);color:var(--on-accent)}"
    ".stores{display:flex;flex-wrap:wrap;justify-content:center;gap:10px;margin-top:16px}"
    ".stores img{display:block;height:46px;width:auto}"
    "footer{font-size:13px;color:var(--muted);text-align:center}"
    "footer a{color:inherit}"
)

PAGE_JS = (
    "(function(){var m=document.querySelector('main');"
    "if(!m||new URLSearchParams(location.search).has('stay'))return;"
    "var ua=navigator.userAgent||'',intent=m.getAttribute('data-intent'),"
    "ios=m.getAttribute('data-ios'),open=document.querySelector('.open');"
    "if(intent&&/Android/i.test(ua)){if(open)open.setAttribute('href',intent);"
    "location.replace(intent);return}"
    "if(ios&&(/iPhone|iPad|iPod/.test(ua)||(/Macintosh/.test(ua)&&navigator.maxTouchPoints>1))){"
    "setTimeout(function(){location.replace(ios)},1500)}})();"
)


# For a link to a trip: where the button leads, and nothing by itself, because
# the page has something to read first. A browser does not hand a tap on its own
# site to an app, so the button names it.
TRIP_CSS = PAGE_CSS + ".after{margin:16px 0 0;text-align:center;font-size:14px}"
TRIP_JS = (
    "(function(){var m=document.querySelector('main'),"
    "open=document.querySelector('.open');if(!m||!open)return;"
    "var ua=navigator.userAgent||'',intent=m.getAttribute('data-intent'),"
    "ios=m.getAttribute('data-ios');"
    "if(intent&&/Android/i.test(ua))open.setAttribute('href',intent);"
    "else if(ios&&(/iPhone|iPad|iPod/.test(ua)||"
    "(/Macintosh/.test(ua)&&navigator.maxTouchPoints>1)))"
    "open.setAttribute('href',ios)})();"
)


def _sha256_source(text: str) -> str:
    digest = hashlib.sha256(text.encode("utf-8")).digest()
    return "'sha256-%s'" % base64.b64encode(digest).decode("ascii")


def _csp(style: str, script: str) -> str:
    return ("default-src 'none'; img-src https: data:; "
            f"style-src {_sha256_source(style)}; script-src {_sha256_source(script)}; "
            "base-uri 'none'; form-action 'none'; frame-ancestors 'none'")


CSP = _csp(PAGE_CSS, PAGE_JS)
TRIP_CSP = _csp(TRIP_CSS, TRIP_JS)

_GENERIC_DESCRIPTION = "Plan it. Go see it. Find spots worth the trip on GoYo."


def _stores(play_url: str, app_store_url: str) -> str:
    return (
        '<div class="stores">'
        f'<a href="{_e(app_store_url)}"><img src="https://goyonders.com/badges/app-store.svg" '
        'alt="Download on the App Store" width="138" height="46"></a>'
        f'<a href="{_e(play_url)}"><img src="https://goyonders.com/badges/google-play.png" '
        'alt="Get it on Google Play" width="154" height="46"></a>'
        '</div>'
    )


def _document(*, title: str, description: str, image: str, url: Optional[str],
              app_store_id: str, main: str, robots: bool,
              style: str = PAGE_CSS, script: str = PAGE_JS) -> str:
    head = [
        '<!doctype html><html lang="en"><head><meta charset="utf-8">',
        '<meta name="viewport" content="width=device-width,initial-scale=1">',
        f"<title>{_e(title)}</title>",
        f'<meta name="description" content="{_e(description)}">',
    ]
    if robots:
        head.append('<meta name="robots" content="noindex">')
    if url:
        head.append(f'<link rel="canonical" href="{_e(url)}">')
    head += [
        f'<meta property="og:title" content="{_e(title)}">',
        f'<meta property="og:description" content="{_e(description)}">',
        f'<meta property="og:image" content="{_e(image)}">',
    ]
    if url:
        head.append(f'<meta property="og:url" content="{_e(url)}">')
    head += [
        '<meta property="og:site_name" content="GoYo">',
        '<meta property="og:type" content="website">',
        '<meta name="twitter:card" content="summary_large_image">',
        f'<meta name="apple-itunes-app" content="app-id={_e(app_store_id)}">',
        f"<style>{style}</style></head><body>",
        main,
        '<footer>GoYo · plan it, go see it · '
        '<a href="https://goyonders.com">goyonders.com</a></footer>',
        f"<script>{script}</script></body></html>",
    ]
    return "".join(head)


def render_place_page(*, name: str, description: Optional[str], image_url: Optional[str],
                      canonical_url: str, play_url: str, app_store_url: str,
                      app_store_id: str, android_package: str, default_image: str) -> str:
    """The share page for one approved spot."""
    name = " ".join((name or "").split()) or "A spot on GoYo"
    preview = _cut(description, 200) or _GENERIC_DESCRIPTION
    text = _cut(description, 300)
    intent = _intent(canonical_url, android_package, play_url)
    photo = (f'<img class="photo" src="{_e(image_url)}" alt="{_e(name)}">'
             if image_url else "")
    main = (
        f'<main class="card" data-intent="{_e(intent)}" data-ios="{_e(app_store_url)}">'
        f"{photo}"
        '<div class="body"><p class="eyebrow">Shared from GoYo</p>'
        f"<h1>{_e(name)}</h1>"
        + (f'<p class="text">{_e(text)}</p>' if text else "")
        + f'<a class="open" href="{_e(canonical_url)}">Open in GoYo</a>'
        + _stores(play_url, app_store_url)
        + "</div></main>"
    )
    return _document(title=name, description=preview, image=image_url or default_image,
                     url=canonical_url, app_store_id=app_store_id, main=main, robots=False)


def render_missing_page(*, play_url: str, app_store_url: str, app_store_id: str,
                        default_image: str) -> str:
    """The page for a token that names no public spot: no place data at all."""
    main = (
        '<main class="card"><div class="body"><p class="eyebrow">GoYo</p>'
        "<h1>This spot isn't on GoYo any more</h1>"
        '<p class="text">It may have been removed, or the link is incomplete. '
        "GoYo has plenty more to see.</p>"
        '<a class="open" href="https://goyonders.com">Explore GoYo</a>'
        + _stores(play_url, app_store_url)
        + "</div></main>"
    )
    return _document(title="GoYo", description=_GENERIC_DESCRIPTION, image=default_image,
                     url=None, app_store_id=app_store_id, main=main, robots=True)


def render_trip_page(*, url: Optional[str], play_url: str, app_store_url: str,
                     app_store_id: str, android_package: str, default_image: str) -> str:
    """The page for a link to a trip: the same whatever trip it is and whether
    the link still works, so it takes nothing but the link. `url` is None for one
    that was cut short on the way."""
    title = "Someone shared a trip with you on GoYo"
    text = "Open it in the GoYo app to see the trip. It opens for people who are connected on GoYo."
    if url:
        intent = _intent(url, android_package, play_url)
        main = (
            f'<main class="card" data-intent="{_e(intent)}" data-ios="{_e(app_store_url)}">'
            '<div class="body"><p class="eyebrow">Shared from GoYo</p>'
            f'<h1>{title}</h1><p class="text">{text}</p>'
            f'<a class="open" href="{_e(url)}">Open in GoYo</a>'
            + _stores(play_url, app_store_url)
            + '<p class="text after">Installed GoYo? Come back and tap the link again.</p>'
            "</div></main>"
        )
    else:
        main = (
            '<main class="card"><div class="body"><p class="eyebrow">GoYo</p>'
            "<h1>This link is incomplete</h1>"
            '<p class="text">Part of it was lost on the way. Ask for it to be sent again.</p>'
            '<a class="open" href="https://goyonders.com">Explore GoYo</a>'
            + _stores(play_url, app_store_url)
            + "</div></main>"
        )
    return _document(title=title if url else "GoYo", description=text if url else _GENERIC_DESCRIPTION,
                     image=default_image, url=url, app_store_id=app_store_id, main=main,
                     robots=True, style=TRIP_CSS, script=TRIP_JS)


def _intent(url: str, android_package: str, play_url: str) -> str:
    """The address by which Android opens `url` in the app, or else Play."""
    path = url.split("://", 1)[-1]
    return (f"intent://{path}#Intent;scheme=https;package={android_package};"
            f"S.browser_fallback_url={_url_component(play_url)};end")


def _url_component(value: str) -> str:
    """Percent-encode a URL for an intent extra (';' and '#' end the field)."""
    return quote(value, safe="")


def assetlinks_json(spec: str) -> list:
    """Digital Asset Links statements from GOYO_ANDROID_APP_LINKS.

    The spec is `package=FP[|FP...][;package=FP...]`, each FP a colon-separated
    SHA-256 certificate fingerprint. A malformed fingerprint or package is
    skipped rather than served, so a typo leaves links opening in the browser
    instead of publishing a file Android rejects as a whole.
    """
    out = []
    for entry in (spec or "").split(";"):
        package, _, fps = entry.strip().partition("=")
        package = package.strip()
        if not package or not re.match(r"^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$", package):
            continue
        good = [fp.strip().upper() for fp in fps.split("|")
                if _FINGERPRINT_RE.match(fp.strip().upper())]
        if not good:
            continue
        out.append({
            "relation": ["delegate_permission/common.handle_all_urls"],
            "target": {"namespace": "android_app", "package_name": package,
                       "sha256_cert_fingerprints": good},
        })
    return out


def aasa_json(team_id: str, bundle_id: str) -> Optional[dict]:
    """The apple-app-site-association body, or None until a real Team ID is set."""
    team = (team_id or "").strip()
    if not _TEAM_ID_RE.match(team):
        return None
    return {"applinks": {"details": [{
        "appIDs": [f"{team}.{bundle_id}"],
        "components": [{"/": "/p/*"}, {"/": "/t/*"}],
    }]}}
