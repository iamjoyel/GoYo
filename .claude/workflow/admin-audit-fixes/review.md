# Admin audit fixes — code review

`/code-review` at **high** (auth and moderation are both touched), over
`git diff main...HEAD` at `7f4fc4d`.

**0 critical, 1 major, 1 minor. Both fixed.**

| # | Where | Finding | Severity | Outcome |
|---|---|---|---|---|
| 1 | `api.ts:618` | A hanging revoke blocked sign-out indefinitely | **Major** | **Fixed** |
| 2 | `Settings.tsx:109` | "Log out of admin panel" now ends every session | Minor | **Fixed** |

## 1 · The fix for A1 had a hang of its own — fixed

`signOut` awaited the revoke, and **axios waits forever by default** (no
global timeout is configured anywhere in `api.ts`). A backend that accepts
the connection and then never answers — a stalled worker, a captive portal
that blackholes the request — meant the `await` never settled, so the
`finally` holding the local teardown never ran. The admin clicks Log out,
nothing happens, and clicking again queues another hung request.

This was a regression introduced by the fix: sign-out used to be synchronous
and instant. It also exposed the limit of the `finally` I had reasoned about
— it guarantees teardown for a request that **settles**, not for one that
hangs, and the offline case I tested first (connection *refused*) settles
immediately, so it never showed the problem.

Fixed with an explicit `timeout: 5000`.

**Verified against a real hang**, not by inspection: a socket server that
accepts on 8000 and sends nothing, then a Log out click timed from the page.

```
signedOutAfterMs: 5044   session cleared: yes
```

Before the fix that click never completed.

## 2 · The label promised less than the button does — fixed

`/api/auth/logout` calls `_bump_token_version` (`main.py:3315`), and its own
docstring says it "signs the account out everywhere rather than on this
handset alone", because a token carries no device identity. So the Settings
button captioned **"Log out of admin panel"** now also ends a second
dashboard session and the GoYo app, if that address is signed in there.

That breadth is what makes A1's fix work and cannot be narrowed server-side.
The label was the wrong half to leave alone, so it now reads **"Log out
everywhere"**, with the reason in a comment. Sidebar and Topbar say only
"Log out" and claim no scope, so they are unchanged.

## Checked and found sound

- **A5 ordering.** The assignee whitelist raises *before* `resolution` or
  `_close_report` are applied and before any commit, so a rejected assignee
  cannot leave half a patch behind.
- **A3 ordering.** The vocabulary check precedes the row fetch, so a refused
  status changes nothing — asserted by a test.
- **A4 ordering.** `dest_mode` validation moved above the writes, so a bad
  value can no longer leave the hero updated and the mode not.
- **A7 breadth.** "messages OR a thread row", matching the sibling PATCH, so
  a conversation whose messages were purged is still answerable — tested.
- **Double-click on Log out** is harmless: the second revoke presents a token
  whose version has already moved, and the route answers 200 without
  re-bumping; `auth.logout()` is idempotent.
- **The 401 interceptor still calls `auth.logout()`**, not `signOut`, so a
  refused token cannot trigger a revoke whose own 401 re-enters the
  interceptor.
- `{}` satisfies `LogoutSchema` (`reissue: bool = False`).
- `max_length` on `List[str]` constrains item count in pydantic v2 — the same
  idiom already used at `main.py:5959`.

## Noted, not changed

- **Safety.tsx has no unassign control** — only "Assign to me". The API path
  that clears an assignee (`""`) is covered by a test but unreachable from the
  UI. Pre-existing, outside these five findings.
- **`changes.append("assignee")` fires even when the value is unchanged**, so
  a no-op patch still writes an audit row. Pre-existing.

## After the fixes

| Check | Result |
|---|---|
| pytest, 65 entries read from `ci-backend.yml` | **1648 passed, 9 skipped** (baseline 1631) |
| `npx tsc -b --noEmit` | clean |
| `npm run lint` | clean |
| `npm run build` | clean |
