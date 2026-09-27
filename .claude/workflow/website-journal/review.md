# Website "Daylight journal" redesign: review

Phase 6 artifact · branch `feat/website-journal` · reviewed at `3ad0bb7`

## 1. Build review (stage A: subagent diff-vs-spec)

A fresh reviewer read `main...HEAD` against `design.md` and `plan.md`.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Major | The lazy `TravellerBot` had no error boundary. A failed chunk load would unmount the whole home page. | Fixed: `AvatarBoundary` falls back to the mark. |
| 2 | Major | `viewport-fit=cover` had no side safe-area insets, so text sat under the notch in landscape. | Fixed: `--inset-l` / `--inset-r` on `.wrap`, the footer, the rail and the hero device. |
| 3 | Minor | The bot's resting and parked insets diverged from `edgeMargin()`. Parked positions ignored the safe area. A bot parked at the top sat under the nav. | Fixed. |
| 4 | Minor | Tabbing out of the phone menu left it open over the page. | Fixed: it closes on focus-out without stealing focus (keyboard-tested in Chrome). |
| 5 | Minor | The focus ring over the hero scrim was about 2.9:1. | Fixed: `.hero :focus-visible` uses `--accent-fill`. |
| 6 | Minor | Screens were upscaled (680px sources written at 700 and 1000). | Fixed: `widthsFor()` (tested) plus the `lib/screens.json` manifest. |
| 7 | Minor | The route fill animates `clip-path`, not `scaleY`. | **Kept.** Scaling a dashed line stretches its dashes. The element is 2px wide, so the repaint cost is negligible. |
| Nits | Nit | Several, including stops refilling from above, the legal date order, a 1-row footer, 44px chips and bot copy. | Fixed. The rest are recorded as intentional (see §4). |

## 2. `/code-review` (medium)

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Minor | `ChatBot.jsx:183`: a saved top-parked position restored beneath the nav. | Fixed, verified: it restores at 88px, below the nav's 68px edge. |
| 2 | Low | `ChatBot.jsx:69`: three.js evaluated during the first swipe. | Fixed, verified: the first interaction arms the load and `requestIdleCallback` mounts it. |

**Zero critical findings, and no open majors.**

## 3. Verification

| Check | Result |
|---|---|
| `npm run lint` | clean |
| `npm test` | 3 files, **20 passed** (media 9, faq 5, botSnap 6) |
| `npm run build` | OK, 7 entries |
| `npx wrangler deploy --dry-run` | OK, reads 143 assets. `vite.config.js`, `wrangler.jsonc` and `legalContent.js` are unchanged vs `main`. |
| **Layout audit (headless Chrome with touch emulation):** 7 pages × 360×780, 390×844, 430×932, 844×390, 768×1024, 1024×768, 1440×900 | **No problems.** No horizontal overflow. Every tap target is at least 44px (inline text links exempt). The hero headline is 2 lines at every size, and its CTAs sit above the fold (844×390: 370/390px). No console errors. |
| Phone menu (real keyboard in Chrome) | Enter opens it and focuses the first link. Tab past the last link closes it, and focus stays where it went. Shift+Tab stays inside. Escape closes it and returns focus to the button. Outside tap closes it. |
| Reduced motion and reduced transparency (CDP-emulated) | No content stuck invisible. The marquee stops, the hero photo parallax is off, and the nav glass turns solid. |
| Chat bot | Placeholder, then avatar on interaction and idle. Open, ask, answer, and Escape all work. The input is 16px. |

**Lighthouse, mobile preset (`vite preview` build):**

| Page | Perf | A11y | BP | SEO | LCP | TBT | CLS |
|---|---|---|---|---|---|---|---|
| Home | 84 | 100 | 100 | 100 | 3.8 s | 130 ms | 0.001 |
| How it works | 86 | 100 | 100 | 100 | 3.8 s | 70 ms | 0 |
| FAQ | 93 | 100 | 100 | 100 | 2.8 s | 80 ms | 0 |
| *Live site today, home* | *36* | *96* | *100* | *100* | *5.9 s* | *2,540 ms* | *0* |

**Home initial JS:** 274 kB gzip on `main`, now 118 kB. three.js is only in the lazy avatar chunk.

### Not met, stated plainly
- **LCP < 2.5 s (mobile simulation): missed** (2.8–3.8 s). What remains is client-side rendering: nothing paints until React runs. The fix is build-time prerendering of the seven pages, which is out of this change's scope and flagged as a follow-up.
- **Initial JS ≤ 90 kB: missed**, at 118 kB. React DOM (about 58 kB) and Motion are shared by every page, and async-loading Motion's features didn't shrink the shared chunk.
- **The `>500 kB` build warning remains.** It comes from the lazy three.js avatar chunk, not the initial load. Silencing it needs `vite.config.js`, which is off limits.
- **Real-device check not done.** The Nord was asleep, so its screenshot came back black. It was not woken. The emulator wasn't booted either: the host had about 1 GB of free RAM. Everything above is Chrome emulation.

## 4. Taste §14 pre-flight

Passed:
- design read declared, dials explicit, redesign audit done
- **zero em-dashes in visible copy** outside the legal documents
- one light theme; the night-mode card is an image, not a section flip
- one accent (teal)
- a documented radius rule
- CTAs don't wrap, and there is no duplicate CTA intent
- hero ≤ 2 lines and 18 words, with no eyebrow, tagline or scroll cue
- **0 eyebrows**
- no split headers
- 4 layout families: full-bleed hero, story scroll, rail/bento, centred object
- the bento has exactly 6 cells, 4 of them with visuals
- **one marquee**
- the nav is one line, 56px
- real photos and real screens, **no fake screenshots**
- no locale strips, version labels or decorative dots (route stops show real progress)
- motion is motivated in code comments
- no `window` scroll listeners
- reduced motion honoured
- `100svh` for the hero
- effects clean up
- a mobile collapse declared for every multi-column layout

Intentional exceptions:
- `<title>` and OG strings keep their em-dashes. The SEO baseline is unchanged by design.
- Legal wording keeps its em-dashes, to stay in sync with `legal_pages.dart`.
- Icons are `lucide-react`, an existing dependency the skill allows. Stroke width is 1.75 on detail icons and the default elsewhere.
- Dark mode was not built: the user chose light only.
- The route fill uses `clip-path` (see §1 #7).
- Two counter-scrolling rows make up the one marquee.

## 5. Known risks for the merge decision
- **Wordmark:** the teal wordmark reads faint on the light glass capsule. It is unchanged, because logo changes need the user's approval.
- **Copy accuracy:** feature copy is kept from the old site ("Google and Apple sign-in", "Five days, planned in five taps"). The user confirms it is still accurate.
- **Deploying:** merging to `main` deploys goyonders.com (Cloudflare Workers Builds).
