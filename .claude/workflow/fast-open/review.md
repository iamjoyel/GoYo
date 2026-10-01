# Fast open PR 1 — review

## Per-task two-stage review (phase 4)
Every task had a fresh implementer, a separate read-only stage-A reviewer, and a stage-B
fit check. Findings fixed inside their task (follow-up commits, never amends):

| Task | Stage-A verdict | Fixed in-task |
|---|---|---|
| T1 mediaPath | PASS | — (doc nits only) |
| T2 AvatarCache | PASS | `warm('/uploads/')` threw; framework ephemeral error listener; key/doc caveats (f5f1144) |
| T3 shell + puck wiring | PASS | migration write unawaited (sign-out race); accurate puck comment (182c920) |
| T4 ProfileCache | PASS | best-effort writes; write only for the signed-in account; negative tests made falsifiable; 10 s deadline test (4b6c7e5) |
| T5 Profile page | **FAIL → fixed** | progress skeleton was 0 px wide (invisible); bad payload types / failed write-through no longer escape as crashes (b5e3281) |
| T6 ApiCache | PASS | peek no longer keeps a copy it rejected (0c710e5) |
| T8 Home cold start | PASS | — (carousel-leak note carried into T9) |
| T9 carousel | PASS | memo keyed on `GoYo.dark` instead of a theme dependency (per-frame rebuild during the 200 ms theme fade); new-feed test (0c7af8e) |
| T10 telemetry | PASS | device wait bounded to 5 s in feedback and flush (3977af5) |
| T11 login events | PASS | a sign-in never joins another account's recording; stamp only for the signed-in account (de42a61) |
| T12 push memo | PASS | a registration landing after sign-out records nothing (89b5979) |
| T13 launch colour | PASS | — |

## Branch review (phase 6, /code-review high)

| Severity | Finding | Outcome |
|---|---|---|
| Critical | none | — |
| Major | none | — |
| Minor | Avatar disk cache (`goyo_avatar`) survives sign-out — previous account's photo stays in the app cache dir up to 60 days on a shared phone | **Deferred to PR 2** — needs a call in `_logOut`, which PR 1 promised not to touch |
| Minor | `recordLoginEvent` registers its in-flight future after `await _email()`; two same-account calls in one microtask window could both post | Skipped — latent; real call sites are several awaits apart and the same-account test yields one request |
| Minor | Pre-existing race: a refresh started before a photo upload can land after it and revert the avatar until the next open | Skipped — pre-existing, needs an upload inside the refresh window; noted for PR 2 |
| Nit | CODEBASE_MAP said `lib/services/` has 33 files (43) | **Fixed** |
| Nit | Offline, each tab switch re-warms an evicted avatar (fails fast) | Skipped — negligible cost |
| Nit | Progress written to disk twice per refresh (refresh + listener write-through) | Skipped — harmless, identical JSON |

Not in this PR (doc-only follow-up): `backend/main.py` `register_push_device` docstring and
`backend/retention.py` still say the app registers "on every launch" — a backend change would
trigger a production deploy for comments only.
