import { useRef } from 'react'
import cx from 'classnames'
import { m, useTransform } from 'motion/react'
import usePrefersReducedMotion from '../hooks/usePrefersReducedMotion.js'
import { Trophy, BellRing, MapPinPlus, BookmarkCheck, Fingerprint, MoonStar } from 'lucide-react'
import LivePhone from './LivePhone.jsx'
import ParallaxMedia from './ParallaxMedia.jsx'
import Photo from './Photo.jsx'
import Reveal from './Reveal.jsx'
import WordReveal from './WordReveal.jsx'
import useMediaQuery from '../hooks/useMediaQuery.js'
import useScrollProgress from '../hooks/useScrollProgress.js'

// The app's own category chips (labels and artwork from flutter_app). The
// widths come from the artwork's aspect ratios, as category_illustration.dart
// states them, so every pill is laid out at its final size before it loads.
const CATEGORIES = [
  ['beach', 'Beach', 1.1],
  ['waterfall', 'Waterfall', 1.08],
  ['castle', 'Castle', 0.93],
  ['mountain_peak', 'Mountain peak', 1.43],
  ['church', 'Church', 0.85],
  ['museum', 'Museum', 1.03],
  ['historical_landmark', 'Historical landmark', 1.18],
  ['park', 'Park', 1.21],
  ['tourist_attraction', 'Tourist attraction', 0.97],
  ['bed_and_food', 'Bed & Food', 1.94],
  ['photo_spot', 'Photo spot', 1.08],
  ['movie_spots', 'Movie spots', 1.0],
  ['river', 'River', 1.28],
  ['lake', 'Lake', 1.39],
  ['activities', 'Activities', 1.42],
  ['benches', 'Benches', 2.01],
]
const PILL_ROWS = [CATEGORIES.slice(0, 8), CATEGORIES.slice(8)]

function PillRow({ items, copy }) {
  return (
    <ul className="pill-row" aria-hidden={copy || undefined}>
      {items.map(([key, label, aspect]) => (
        <li className="pill" key={key}>
          <img src={`/categories/${key}.webp`} alt="" width={Math.round(28 * aspect)} height={28} loading="lazy" />
          {label}
        </li>
      ))}
    </ul>
  )
}

// The one marquee on the page: it shows how many kinds of place there are to
// add, which a static row of three chips can't. Each track holds its row
// twice so the loop joins invisibly.
function CategoryMarquee() {
  return (
    <div className="marquee">
      {PILL_ROWS.map((row, i) => (
        <div className={cx('marquee-track', { 'marquee-track--reverse': i === 1 })} key={i}>
          <PillRow items={row} />
          <PillRow items={row} copy />
        </div>
      ))}
    </div>
  )
}

const DETAILS = [
  {
    id: 'level',
    Icon: Trophy,
    title: 'Earn your explorer level',
    body: 'Check in when you actually arrive, add photos, and level up with every real visit. No armchair points.',
    visual: (
      <LivePhone
        screen="checkin"
        alt="A GoYo spot card for Salisbury Crags, showing +15 XP for checking in"
        sizes="(min-width: 1024px) 260px, 60vw"
        tilt={10}
        lift={30}
      />
    ),
  },
  {
    id: 'inbox',
    Icon: BellRing,
    title: 'One inbox for the road',
    body: 'Matches, messages and spot updates land live in a single notification centre, with toggles for each.',
  },
  {
    id: 'submit',
    Icon: MapPinPlus,
    title: 'Put your spot on the map',
    body: 'Found a hidden gem? Submit it. A review team checks every submission before it goes live for everyone.',
    visual: <CategoryMarquee />,
  },
  {
    id: 'saved',
    Icon: BookmarkCheck,
    title: 'Your trips, remembered',
    body: 'Saved places and itineraries stay in sync, and your next trip waits for you right on the home screen.',
    visual: (
      <ParallaxMedia>
        <Photo
          name="saved"
          alt="A traveller stepping into a motorhome parked on a coastal road in Scotland"
          sizes="(min-width: 1024px) 25vw, (min-width: 768px) 50vw, 84vw"
        />
      </ParallaxMedia>
    ),
  },
  {
    id: 'signin',
    Icon: Fingerprint,
    title: 'Sign in, skip passwords',
    body: 'Google and Apple sign-in, a device history you can audit, and control over exactly what pings you.',
  },
  {
    id: 'night',
    Icon: MoonStar,
    title: 'Night mode for night buses',
    body: 'A full dark theme that’s easy on the eyes during 2 a.m. layovers, and on your battery.',
    visual: (
      <LivePhone
        screen="explore-dark"
        alt="The GoYo Explore map of Edinburgh in dark mode"
        sizes="(min-width: 1024px) 220px, 60vw"
        tilt={10}
        lift={30}
      />
    ),
  },
]

// On the phone rail a card grows to full size as it swipes into place and
// eases back as it leaves, so the swipe itself has weight.
function RailCard({ rail, className, children }) {
  const ref = useRef(null)
  const still = usePrefersReducedMotion()
  const progress = useScrollProgress(ref, { container: rail, axis: 'x' })
  const scale = useTransform(progress, [0, 0.4, 0.6, 1], [0.9, 1, 1, 0.9])
  return (
    <m.article ref={ref} className={className} style={still ? undefined : { scale }}>
      {children}
    </m.article>
  )
}

export default function Features() {
  // Phones swipe a rail, so the rail reveals as one; wider grids stagger by card.
  const grid = useMediaQuery('(min-width: 768px)')
  const railRef = useRef(null)
  const Rail = grid ? 'div' : Reveal

  return (
    <section className="details" id="features">
      <div className="wrap">
        <WordReveal text="And the details that make it stick." className="section-heading" />
        <Rail className="details-grid" ref={railRef}>
          {DETAILS.map(({ id, Icon, title, body, visual }, i) => {
            const className = cx('detail', `detail--${id}`, { 'detail--visual': visual })
            const content = (
              <>
                {visual && <div className="detail-visual">{visual}</div>}
                <div className="detail-text">
                  <span className="detail-icon">
                    <Icon aria-hidden="true" />
                  </span>
                  <h3>{title}</h3>
                  <p>{body}</p>
                </div>
              </>
            )
            return grid ? (
              <Reveal key={id} as="article" index={i % 3} className={className}>
                {content}
              </Reveal>
            ) : (
              <RailCard key={id} rail={railRef} className={className}>
                {content}
              </RailCard>
            )
          })}
        </Rail>
      </div>
    </section>
  )
}
