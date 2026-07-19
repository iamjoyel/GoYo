import {
  Trophy,
  BellRing,
  MapPinPlus,
  BookmarkCheck,
  Fingerprint,
  MoonStar,
} from 'lucide-react'

const FEATURES = [
  {
    Icon: Trophy,
    title: 'Earn your explorer level',
    body: 'Check in when you actually arrive, add photos, and level up with every real visit — no armchair points.',
  },
  {
    Icon: BellRing,
    title: 'One inbox for the road',
    body: 'Matches, messages and spot updates land live in a single notification centre, with toggles for each.',
  },
  {
    Icon: MapPinPlus,
    title: 'Put your spot on the map',
    body: 'Found a hidden gem? Submit it. A review team checks every submission before it goes live for everyone.',
  },
  {
    Icon: BookmarkCheck,
    title: 'Your trips, remembered',
    body: 'Saved places and itineraries stay in sync, and your next trip waits for you right on the home screen.',
  },
  {
    Icon: Fingerprint,
    title: 'Sign in, skip passwords',
    body: 'Google and Apple sign-in, a device history you can audit, and control over exactly what pings you.',
  },
  {
    Icon: MoonStar,
    title: 'Night mode for night buses',
    body: 'A full dark theme that’s easy on the eyes during 2 a.m. layovers — and on your battery.',
  },
]

export default function Features() {
  return (
    <section className="features" id="features">
      <div className="feat-inner">
        <p className="eyebrow mono">Field notes</p>
        <h2 className="feat-heading">And the details that make it stick.</h2>
        <div className="feat-grid">
          {FEATURES.map(({ Icon, title, body }) => (
            <article className="feat-card" key={title}>
              <span className="feat-icon">
                <Icon size={20} strokeWidth={2.1} />
              </span>
              <h3>{title}</h3>
              <p>{body}</p>
            </article>
          ))}
        </div>
      </div>
    </section>
  )
}
