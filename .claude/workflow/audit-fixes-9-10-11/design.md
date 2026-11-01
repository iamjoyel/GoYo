# Security audit fixes (findings 9, 10, 11) - design

Written alongside the build. Production security fixes, so the workflow's hotfix path
applies (phases 2, 5, 6, 7). Source: the read-only audit of 2026-10-31 (memory
`goyo-security-audit-2026-10-31`). The owner approved **9, 10 and 11** and nothing else.
One branch (`claude/audit-fixes-9-10-11`, cut from main at `3fcba1b`, after PR #38), one
commit per finding plus one review follow-up. Findings 1-5 and 8 are already in main.

## Problem

9. **Anyone can flood the audit log.** `AccessGuardMiddleware` wrote an
   `admin_auth_denied` row for every refused `/api/admin` request and the path has no
   limit; `request-code` wrote `admin_code_throttled` on every call for a locked
   address. A request loop grew the table without bound, buried the real security
   events, and cost a synchronous database round trip on the event loop per request.
10. **Image upload handling.** `upload_connect_image` read the whole body with no limit
    and gave the unvalidated bytes to OpenCV, which decodes BMP, TIFF and more at any
    size, before the magic-byte check in `save_upload_image` ever ran. Pillow's bomb
    guard only *warns* between 89 and 179 million pixels (so a 144 MP picture was
    decoded in full) and above that raises an error `save_upload_image` swallowed,
    storing the bomb as sent. A GIF is never decoded here, so a 4-gigapixel canvas was
    stored and served to phones.
11. **No limits on expensive or abusable endpoints.** Trip planning (open to anyone,
    fans out to Nominatim, OSRM and Overpass), the three place-search routes
    (Nominatim, Photon), support messages, and feedback and telemetry (per address only,
    which changing address steps round). Risks: a ban from the free map services, a
    saturated thread pool, a database that fills. A single address could write about
    30 MB a minute of telemetry into a 21 MB database.

## Approach

- **#9.** `_audit_limited(source, ...)`: one row per source per minute, and at most 20 rows
  of one action a minute across all sources; what was held back is counted and said on
  the next row that is written ("+39 more from this source since its last row"), so a
  flood still reads as one. The audit's own fix ("rate-limit by IP before writing, and
  collapse repeats to one row per IP per minute"). Source is the address for the admin
  gate (`_ip_bucket`, IPv6 as its /64) and the attacked address for `request-code`.
  *Rejected:* a 429 on `/api/admin` for a noisy address. It would also lock out a real
  admin behind the same NAT, and the collapse already removes the write that cost.
  *Not touched:* `admin_code_failed` and `admin_password_login_refused`, already bounded
  by the per-address lockouts, and the Analytics tile counts their rows.
- **#10.** `_check_image_bytes` runs first in both routes, on bytes read with a cap:
  size, type from the magic bytes, then the dimensions from the header (opening a file
  in Pillow reads no pixels). More than `MAX_UPLOAD_PIXELS` (25 MP, the audit's own
  figure) is refused, and so is a header Pillow cannot read: a size nobody read must not
  reach OpenCV, and such a file used to be stored as sent. It is an explicit check, not
  `Image.MAX_IMAGE_PIXELS`, which still only warns below twice its value.
  *Measured on this Windows machine (peak working set, JPEG):* decoding 25 MP peaks near
  160 MB in Pillow and 180 MB in OpenCV; 90 MP near 440 and 550. The app's cropper
  never sends more than 1200 x 1600.
  *Rejected:* a lower `Image.MAX_IMAGE_PIXELS` alone (above); downscaling for the
  detector (behaviour change to a tuned gate, and EXIF handling differs between Pillow
  and OpenCV).
- **#11.** One scheme: `_spend(name, key, limit, window)` over named stores in
  `_RATE_STORES`, built on the existing `_ip_rate_limited`; `_ration` counts a signed-in
  caller by account and anyone else by address; `_spend_budget` is a fixed-window budget
  for the whole service. `_ip_bucket` counts an IPv6 address as its /64.

  | Route | Limit |
  |---|---|
  | plan | 20 / 10 min per account; 30 / 10 min per address when no token (the wizard sends none); 30 a minute across everybody |
  | geocode, areas/search, places/search (one shared allowance) | 60 / min per account; 120 / min per address |
  | support messages | 15 / 10 min and 60 / day per account, counted after the token is proven |
  | feedback | existing 5 / 10 min per /64, plus 60 an hour across everybody (counted only for a message that would become a row) |
  | telemetry | existing 30 batches / min per /64, plus 2 MB of stored text an hour across everybody; a batch that does not fit is refused whole and takes nothing |

  Production volumes read on 2026-10-31 (counts and sizes only): busiest hour ever = 2
  feedback messages and about 70 KB of telemetry (246 rows, 22 KB of text); 1 support
  message ever; 13 slow or failed plans in all; database 21 MB. Every limit is far above
  that and is one constant. The app already drops a telemetry batch the server refuses.

## Scope

In: the three findings, their tests, `conftest.py` (clears the in-memory limiter and
audit state around each test), the CI list, the codebase map.

Out (not approved, or deliberately left): Discover and Nearby limits and their unbounded
`limit` (not in the finding), the `/api/auth` limiter (still counts raw addresses),
concurrent decodes and the person detector's CPU on adversarial input, a global outbound
throttle for Nominatim, everything else in the audit.

## Touched surfaces

- backend: `main.py` (`_audit_limited`, `_ip_bucket`, `_check_image_bytes`,
  `MAX_UPLOAD_PIXELS`, `_spend` / `_ration` / `_spend_budget`, eight call sites; the
  three place-search routes gain a `request` parameter), `conftest.py`, three new test
  files, `.github/workflows/ci-backend.yml` (test list).
- docs: `CODEBASE_MAP.md`. No frontend, schema or infra change.

## Data & API changes

No schema or migration changes.

- New 429s, with `Retry-After`: plan, the three place searches, support messages. Feedback
  and telemetry keep their plain `Slow down` 429, now also across all addresses.
- Uploads: `Image too large (25 megapixels max)` and `That file is not a valid image`
  (400) join the existing messages. A header Pillow cannot read used to be stored.
- `admin_auth_denied` and `admin_code_throttled` rows are one per source a minute, with
  the held-back count in `detail`.

## Risks & unknowns

- **Per worker, in memory.** Like every limiter here; a restart forgives a window and a
  second worker would double every limit. Production runs one worker.
- **Carrier NAT.** Per-address limits are generous for it, and signed-in callers are
  counted by account. The wizard's plan call sends no token, so for now guests plan by
  address.
- **Analytics "Blocked admin calls"** counts `admin_auth_denied` rows, so during a flood
  it reads the collapsed number, not the request count.
- **Two addresses can use up the global feedback cap** (5 per 10 minutes each), which
  blocks genuine testers until the hour turns. The alternative was an unbounded table.
- **Invalid plan requests spend the planning budget**, since it is charged before
  validation; it takes about ten addresses to use it up.
- **25 MP also applies to the admin upload.** A panorama of 36 MP under 8 MB that used to
  be stored is refused, with a message that says why.
- **Memory numbers are from a Windows dev machine**, not the 956 MB VM.
- **Not deployed.** Backend fixes go live on push + VM pull; nothing here needs a
  setting, a restart of Caddy, or an admin-panel change.
