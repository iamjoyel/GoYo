# GoYo Website — Project Documentation

The GoYo website is the marketing site for the GoYo travel app. It is a single-page,
frontend-only application (no backend, no database) that showcases what the app does —
exploring curated spots, building day-by-day itineraries, and connecting with fellow
travellers — through an interactive 3D experience, and links visitors to the App Store
and Google Play.

Rebuilt: July 2026. The previous site (FastAPI backend with auth/chatbot, React frontend
with robot 3D) has been removed.

---

## 1. Languages and Frameworks

- **JavaScript (ES6+) / JSX** — application logic and components.
- **React 19** — component-based UI.
- **Vite 8** — dev server and build tool.
- **Three.js + @react-three/fiber + @react-three/drei** — the two WebGL scenes
  (hero globe, scroll-driven 3D phone).
- **lucide-react** — icon set (also used to mock the app's UI on the phone screens).
- **classnames** — conditional class helper.
- **CSS** — hand-written stylesheets, no framework.

There is **no server-side code**. The site is fully static after `npm run build`.

## 2. Running and Building

```
cd "GoYo website/frontend"
npm install          # once
npm run dev          # dev server on http://localhost:5174 (strictPort)
npm run build        # production build to dist/
npm run preview      # serve the production build locally
```

The repo root `.claude/launch.json` defines a `goyo-website` preview configuration
(port 5174). Port and strictPort are set in `vite.config.js`.

Deployment: serve the `dist/` folder from any static host (Netlify, Vercel, GitHub
Pages, nginx, …). No environment variables required. The only external requests are
Google Fonts (Bricolage Grotesque, Inter, IBM Plex Mono).

## 3. Project Structure

```
frontend/
├── index.html                  # meta/OG tags, Google Fonts, title
├── vite.config.js              # react plugin, port 5174
├── public/
│   └── favicon.svg             # GoYo mark (navy tile, teal pin, amber dot)
└── src/
    ├── main.jsx                # entry, mounts <App/>
    ├── App.jsx                 # section order: Nav → Hero → Showcase → Features → Download → Footer
    ├── hooks/
    │   └── usePrefersReducedMotion.js
    ├── styles/
    │   ├── index.css           # design tokens + all site sections
    │   └── phone.css           # phone-screen UI + stage animations
    ├── lib/
    │   └── botBrain.js         # rule-based FAQ brain for the chat bot + contact-mail constant
    └── components/
        ├── Logo.jsx            # LogoMark (SVG) + wordmark
        ├── StoreBadges.jsx     # App Store / Google Play badges (inline SVG glyphs)
        ├── Nav.jsx             # fixed nav, glassy after scroll
        ├── Hero.jsx            # headline + badges over the globe scene
        ├── Showcase.jsx        # pinned 3D phone section (the core experience)
        ├── Features.jsx        # 6-card grid (light section)
        ├── Download.jsx        # boarding-pass CTA with store badges
        ├── Footer.jsx
        ├── three/
        │   ├── HeroGlobe.jsx   # dot globe + flight arcs + pins + stars
        │   └── PhoneRig.jsx    # 3D phone model + <Html transform> screen
        ├── phone/
        │   ├── PhoneChrome.jsx     # status bar, punch-hole, 5-tab bar (Home/Explore/Connect/Saved/Profile)
        │   ├── ExploreScreen.jsx   # map, category chips, pulsing pins, spot sheet, add-spot FAB
        │   ├── ItineraryScreen.jsx # day chips, timeline items, slide-to-complete
        │   └── ConnectScreen.jsx   # swipe card stack, match toast, like/skip actions
        └── bot/
            ├── TravellerBot.jsx    # the 3D traveller bot (mouse tracking + gestures)
            └── ChatBot.jsx         # floating chat widget (messages, chips, mail fallback)
```

Chat styles live in `styles/chatbot.css`.

## 4. Page Sections

1. **Nav** — logo, anchor links (Experience / Features / Download), "Get the app" CTA.
   Gains a blurred background once scrolled (`.nav--scrolled`).
2. **Hero** — headline "Find the spot. Plan the days. Meet your people." over a
   rotating 3D dot-globe rising like a planet horizon, with dashed teal flight arcs,
   amber pins, and drifting route dots. Store badges + "Free · iOS & Android".
3. **Showcase** (`#experience`) — the signature element. A 430vh section whose inner
   viewport is sticky; scrolling drives three stages, each a "waypoint" with real
   coordinates:
   - **Waypoint 01 · Explore** (Bali) — curated, reviewed spots on a map.
   - **Waypoint 02 · Plan** (Rome) — the auto-drafting itinerary builder.
   - **Waypoint 03 · Connect** (Lisbon) — match and chat with travellers.
   A 3D phone glides left/right opposite the caption and its screen crossfades between
   the three app screens. A waypoint rail on the right tracks progress.
4. **Features** (`#features`) — light "daybreak" section, six cards grounded in real
   app behaviour: explorer levels from check-ins, live notification centre,
   traveller-submitted spots with admin review, synced saved trips, Google/Apple
   sign-in + device history, dark theme.
5. **Download** (`#download`) — CTA styled as a boarding pass (Passenger: You ·
   Gate: Anywhere · Departs: Now) containing both store badges and a decorative barcode.
6. **Footer** — logo, tagline, anchors, copyright.
7. **Yondr, the chat bot** — a small 3D traveller robot fixed to the bottom-right
   corner. Clicking it opens a chat panel that answers basic questions about the app;
   anything it can't answer gets a "contact us" reply with a mail link.

## 5. How the 3D Works

**Hero globe** (`HeroGlobe.jsx`): ~1700 points on a Fibonacci sphere (radius 2.6)
render the dotted globe; a slightly smaller opaque sphere dims back-side dots. Pins are
placed with a lat/lon → vector helper (Bali, Rome, Lisbon, Kyoto, Machu Picchu,
Reykjavík); arcs are quadratic Béziers between pin pairs drawn as dashed drei `Line`s
with animated `dashOffset`, each with a moving dot via `curve.getPointAt(t)`. The globe
spins slowly and tilts subtly toward the pointer (window listener — the canvas itself is
`pointer-events: none`).

**Phone rig** (`PhoneRig.jsx`): the phone is modelled at DOM scale — roughly
1 world unit ≈ 1 CSS px (body 378×794×16, extruded rounded-rect with bevel), with the
camera at `z=1900, fov=28`. The screen is a drei `<Html transform>` whose content is the
real DOM (`.screen-stack`, 360×776). **`distanceFactor={400}`** maps it 1:1 onto the
body — drei's transform mode scales by roughly `distanceFactor / 10`; this value was
tuned empirically, so re-tune it if the camera or body dimensions change.

**Scroll → stage** (`Showcase.jsx`): a scroll listener computes progress
`p = -rect.top / (rect.height − innerHeight)` over the 430vh section;
`stage = min(2, floor(p·3))` is stored in React state (captions, screen crossfade,
rail) and in a mutable ref read by `useFrame`, which damps the phone's position/rotation
toward per-stage targets (`STAGE_X`, `STAGE_ROT_Y`) plus an idle float.

**Screen animations** (`phone.css`): every in-screen animation is scoped under
`.sc-screen.active …` so it restarts each time its stage activates (pin pulses, trail
dash, sheet slide-in, staggered itinerary items, slide-to-complete loop, card swipe +
match toast + heartbeat).

**Traveller bot** (`TravellerBot.jsx`): a cute multi-colour explorer figure modelled on
the reference artwork — boxy cream helmet head with a dark screen face, big oval
glowing eyes and a pixel smile, blue ear discs, a silver side antenna, and a brown
fedora with a gold compass on the band; a two-tone orange/blue braided scarf, chest
harness with buckles and a glowing CHAT screen, wrist screen on the free arm, blue
glove hands, segmented legs with blue knee joints and brown hiking boots, a belt with
retro camera, pouch and canister, a denim backpack with EXPLORE patch and tan bedrolls
behind, and a gnarled wooden walking pole with a compass top planted vertically in one
hand. It stands in a slight three-quarter pose (`BASE_YAW`) so the pack and pole read,
over a soft contact shadow that grounds it on dark and light sections alike. The head
tracks the mouse via a window `pointermove` listener (the canvas is
`pointer-events: none`, so the whole widget stays clickable). Gestures animate the free
arm only (outward, away from the body) while the pole arm stays planted; a dev-only
`window.__yondrGesture(name)` hook allows triggering each gesture from the console.
A tiny state machine in `useFrame` plays gestures — **wave** (chat opens / greeting),
**nod** (normal answers), **hop** (upbeat answers), **spin**, and **shrug** (fallback) —
plus random ambient gestures every 6–12 s, eye blinks, and an idle breathing bob.
Gestures use the free left arm; the right arm keeps the walking pole planted. The chat
widget triggers gestures through a shared mutable ref (`gestureRef`), so chatting never
re-renders the 3D scene.

**Chat brain** (`lib/botBrain.js`): pure client-side keyword matching — topics score
by whole-word/phrase hits (weak keys count half), the best topic above threshold
answers, and anything unmatched returns the fallback: a "deeper than my map covers"
reply with an **email link** (`CONTACT_MAIL_URL`, currently the placeholder
`mailto:hello@goyo.app` — set the real inbox later). Quick-question chips cover the
most common asks. No network requests are made.

## 6. Design System

Tokens live in `:root` in `styles/index.css`, lifted from the app's own theme
(`flutter_app/lib/app_theme.dart`):

| Token | Value | Use |
| --- | --- | --- |
| `--navy` | `#0F1B3B` | brand surface, light-section ink |
| `--teal` | `#4EE2D6` | primary accent, interactive glow |
| `--teal-dark` | `#17BBAE` | darker accent (light section) |
| `--amber` | `#FFB020` | pins, ratings, highlights |
| `--midnight` | `#0B0E14` | page background |
| `--card` / `--line` | `#161B28` / `#272E41` | dark surfaces / hairlines |
| `--ink` / `--muted` | `#E8ECF5` / `#97A0B5` | dark-section text |
| `--cloud` | `#F6F8FB` | light-section background |

Type: **Bricolage Grotesque** (display), **Inter** (body — same as the app),
**IBM Plex Mono** (eyebrows, coordinates, boarding-pass labels), loaded from Google
Fonts in `index.html`.

## 7. Accessibility & Quality Floor

- `prefers-reduced-motion` honoured everywhere: globe/phone stop animating
  (`usePrefersReducedMotion` gates `useFrame` work), CSS theatrics are switched off,
  smooth scrolling disabled.
- Skip link, `:focus-visible` outlines, aria-labels on store links, decorative
  elements marked `aria-hidden`.
- Responsive: ≥900px shows side captions with the phone gliding left/right; below
  900px the phone centres (scaled 0.72) with the caption as a bottom glass card;
  below 640px the nav links and waypoint rail hide and the boarding pass stacks.
- Canvases are `pointer-events: none`, so page scroll is never hijacked.

## 8. Constraints and Notes

- **Store links are placeholders** in `StoreBadges.jsx`
  (`https://apps.apple.com/app/goyo`, `https://play.google.com/store/apps/details?id=com.goyonders.goyo`).
  Replace with the real listing URLs when the app is published.
- The production JS bundle is ~1.1 MB minified (mostly three.js). Vite warns about
  chunk size; acceptable for this site, code-split if it ever grows.
- Vite requires port **5174** (strictPort) to avoid clashing with the admin dashboard
  dev server on 5173.
- The screens shown on the 3D phone are hand-built mockups of the real app UI —
  update them if the app's Explore/Itinerary/Connect designs change materially.
