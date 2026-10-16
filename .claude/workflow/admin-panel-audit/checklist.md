# GoYo admin panel — full audit checklist

Branch `fix/admin-panel-audit`. Local backend on SQLite (`dev_sqlite.py`), seeded
with 18 users, 25 places, 10 categories, 9 highlights, 8 destinations, 4 deletion
requests, 6 connect reports, 9 feedback items, 19 place visits, 58 recent login
events, 160 audit rows.

Viewports: **mobile 375×812**, **tablet 768×1024**, **desktop 1440×900**.

## Pages

| # | Route | Page | Walked | Issues |
|---|-------|------|--------|--------|
| 1 | `/` | Dashboard | | |
| 2 | `/analytics` | Analytics | | |
| 3 | `/users` | Users | | |
| 4 | `/coins` | Coins | | |
| 5 | `/deletion-requests` | Deletion Requests | | |
| 6 | `/content` | Content Manager | | |
| 7 | `/locations` | Locations | | |
| 8 | `/support` | Support | | |
| 9 | `/feedback` | Feedback | | |
| 10 | `/settings` | Settings | | |
| 11 | — | Login (signed out) | | |
| 12 | — | Shell: Sidebar / Topbar / Layout | | |
| 13 | — | Unknown route (404 behaviour) | | |

## Findings

Status: `OPEN` → `FIXED` → `VERIFIED`.

| ID | Sev | Page | Finding | Status |
|----|-----|------|---------|--------|
