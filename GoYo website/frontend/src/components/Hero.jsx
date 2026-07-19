import HeroGlobe from './three/HeroGlobe.jsx'
import StoreBadges from './StoreBadges.jsx'

export default function Hero() {
  return (
    <section className="hero" id="top">
      <div className="hero-glow" aria-hidden="true" />
      <HeroGlobe />
      <div className="hero-inner">
        <p className="eyebrow mono">Explore — Plan — Connect</p>
        <h1 className="hero-title">
          Find the <em className="tint-teal">spot</em>.
          <br />
          Plan the <em className="tint-amber">days</em>.
          <br />
          Meet your <em className="tint-teal">people</em>.
        </h1>
        <p className="hero-sub">
          GoYo turns a rough idea into a real trip — spots checked by real
          reviewers, an itinerary that drafts itself, and travellers heading
          the same way as you.
        </p>
        <StoreBadges />
        <p className="hero-note mono">Free · iOS &amp; Android</p>
      </div>
      <a className="scroll-cue mono" href="#experience">
        <span aria-hidden="true">↓</span> 03 waypoints ahead
      </a>
    </section>
  )
}
