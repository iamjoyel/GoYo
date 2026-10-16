# GoYo admin panel — full audit

Branch `fix/admin-panel-audit`, 2026-10-16. Local backend on SQLite
(`backend/dev_sqlite.py`), never production. Seeded: 18 users, 25 places with
category links, 10 categories, 9 highlights, 8 destinations, 4 deletion
requests, 7 connect reports, 9 feedback items, 19 place visits, 58 recent
login events, 160 audit rows.

Viewports: **375×812**, **768×1024**, **~1440 desktop**.

## Pages walked

| # | Route | Page | Result |
|---|-------|------|--------|
| 1 | `/` | Dashboard | pass |
| 2 | `/analytics` | Analytics | 4 findings |
| 3 | `/users` | Users | 3 findings |
| 4 | `/coins` | Coins | 2 findings |
| 5 | `/deletion-requests` | Deletion Requests | 1 finding |
| 6 | `/content` | Content Manager | 1 finding |
| 7 | `/locations` | Locations | 2 findings |
| 8 | `/support` | Support | 3 findings |
| 9 | `/feedback` | Feedback | 3 findings |
| 10 | `/settings` | Settings | pass |
| 11 | — | Login (signed out), both flows | pass |
| 12 | — | Shell: Sidebar / Topbar / drawer | 1 finding |
| 13 | — | Unknown route | 1 finding (blank page) |

## Findings

All FIXED and VERIFIED unless noted.

| ID | Sev | Where | Finding |
|----|-----|-------|---------|
| F1 | High | router | Unknown path rendered a totally blank screen — no shell, no way back. No catch-all route existed. |
| F2 | High | Support | Thread list was black on near-black, **1.15:1**. `<button>` does not inherit `color`; it fell back to the UA default. |
| F3 | High | Analytics | 5th KPI tile wrapped and left a painted empty slab — the row showed border colour through its grid gap. |
| F4 | Med | shell | `/analytics`, `/coins`, `/support`, `/feedback` were all titled "Dashboard". Nav lived in 3 unlinked places. |
| F5 | Med | Analytics | "Open user reports" showed the **lifetime** Connect total; `ConnectReport` has no open state, so it could never fall. Sat among three 24h figures. |
| F6 | Med | Users, Locations, Coins, Feedback, Deletions | A failed load fell through to the ordinary empty state: "No users match your search.", "No locations yet. Add one…". Network failure stated as fact. Recurring shape #2. |
| F7 | Med | all | Toast showed axios's raw `"Network Error"`. |
| F8 | Med | Support | Chat bubble was 3.8:1 — the dark teal was picked for a `#14b8a6` fallback that never applies, since `--accent` is defined and blue. White on it is only 3.68:1; now `--bg` at **5.25:1**. |
| F9 | Med | Feedback | Table had no scroll cap, unlike every other long table. |
| F10 | Low | Charts, ContentManager, Support | `--panel-hover`, `--bg-elev`, `--accent-soft` are not tokens; all silently used their literals. |
| F11 | Low | Locations | `.form-group` is not a class in this stylesheet — the reject-reason field had no spacing. |
| F12 | Low | Analytics | Activity tabs read "Daily" and "Active" for two different series. |
| F13 | Low | Users | "Showing 1–1 of 1 users" / "0–0 of 0 users". |
| F14 | Low | Users | Pagination asserted "No users to show" under a load error, when the count is unknown. |

## Checked and found NOT to be bugs

Recorded so they are not re-investigated:

- **Blank mid-page regions on Analytics** — capture-before-paint in the
  screenshot tool. All panels measure 233–436 px; document is 3025 px.
- **Analytics "stuck spinner" with the API down** — it resolves to its error
  state; the first read was taken at 2.5 s, before the request failed. 8 s is
  enough.
- **Feedback status counts drifting** — arithmetic stayed consistent across
  status moves; the apparent drift was the test changing status to a third
  value.
- **"Every page empty with the API down"** — artifact of clearing
  `localStorage` without reloading, so React still held `session = null`.
- **Duplicate error toasts** — React `StrictMode` double-invokes effects in
  development only.
- **"Places by category: No data yet"** — the seed had no `place_categories`
  rows. Linked 37; the donut then renders.

## Verification

- `tsc -b --noEmit` clean, `eslint .` clean (one real error it caught in my own
  change — a synchronous setState in an effect — was fixed), `npm run build` ok.
- Backend 690 → **692** tests (2 added for the 24 h report window).
- All 10 routes re-walked signed in: correct titles, no stuck spinners, no
  error states, **0 console errors** in a fresh tab across 11 routes.
- 375 and 768: **0 horizontal overflow and 0 black-on-black text** on all 10.
- Contrast re-measured: thread list 1.15 → **15.29:1**, bubbles **5.25** and
  **12.97:1**.

## Not done

- `ContentManager` and `Support` still fall through to plain empty states on a
  failed load. Same fix as F6: hold the error in state and render `LoadError`.
- The Feedback table is 8 columns; on a phone it is horizontally scrollable but
  cramped. A card layout under ~700 px would suit it better.
- `AreaChart` uses a hard-coded SVG gradient id (`areaFill`). Fine with one
  chart per page; it would collide if a second were added.
