import { MapPinCheck, Route, ShieldCheck, WifiOff } from 'lucide-react'
import Reveal from './Reveal.jsx'

// Four reasons, each one a fact from the Play listing a visitor can hold the
// app to. They sit right under the hero, where the case for downloading is
// made, and they are not cards: nothing here is a thing to press.
const REASONS = [
  {
    Icon: Route,
    title: 'Real roads, real times',
    body: 'Each day is planned on actual roads, with the travel time between stops worked out.',
  },
  {
    Icon: WifiOff,
    title: 'Made for patchy signal',
    body: 'Maps you’ve already seen and trips you’ve saved open offline, and check-ins sync when you’re back.',
  },
  {
    Icon: MapPinCheck,
    title: 'Visits you really made',
    body: 'Check-ins are confirmed by GPS within 150 metres, so your XP means you were there.',
  },
  {
    Icon: ShieldCheck,
    title: 'Free, with no ads',
    body: 'Nothing to subscribe to, and no third-party trackers or analytics.',
  },
]

export default function WhyGoyo() {
  return (
    <section className="why" id="why" aria-labelledby="why-title">
      <div className="wrap">
        <Reveal as="h2" id="why-title" className="why-title">
          Why GoYo
        </Reveal>
        <ul className="why-list">
          {REASONS.map(({ Icon, title, body }, i) => (
            <Reveal as="li" key={title} index={i} className="why-item">
              <span className="why-icon">
                <Icon aria-hidden="true" />
              </span>
              <h3>{title}</h3>
              <p>{body}</p>
            </Reveal>
          ))}
        </ul>
      </div>
    </section>
  )
}
