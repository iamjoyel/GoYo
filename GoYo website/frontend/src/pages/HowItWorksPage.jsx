import PageLayout from './PageLayout.jsx'
import PageHeader from '../components/PageHeader.jsx'
import Reveal from '../components/Reveal.jsx'
import StoryScroll from '../components/StoryScroll.jsx'
import { IosNote, PlayBadge } from '../components/StoreBadges.jsx'

const STEPS = [
  {
    id: 'explore',
    title: 'Explore the map',
    body: 'Browse curated spots on a live map. Filter by category and minimum rating to surface the places actually worth the detour, and save the ones you like for later.',
    screen: 'explore',
    demo: 'explore',
    demoProps: { browse: true },
    alt: 'The GoYo Explore map of Scotland, with category filters and top places to visit',
  },
  {
    id: 'build',
    title: 'Build your itinerary',
    body: 'Answer a few quick questions and GoYo drafts a day-by-day plan: the best-rated spots, real driving routes, and travel times between every stop. Reorder, add, or swap anything until it fits.',
    screen: 'itinerary',
    demo: 'itinerary',
    alt: 'A GoYo itinerary for Edinburgh, with walking times between Scott Monument, the Royal Mile and the National Museum',
  },
  {
    id: 'check-in',
    title: 'Travel and check in',
    body: 'On the road, follow the route and check in when you actually arrive. Real visits earn XP, levels, and GoYo Coins. No armchair points. Hand off to your maps app for turn-by-turn navigation.',
    screen: 'checkin',
    demo: 'checkin',
    alt: 'A GoYo spot card for Salisbury Crags, with +15 XP for checking in when you get there',
  },
  {
    id: 'offline',
    title: 'Keep going without signal',
    body: 'Download an area before you set off, and the map, its spots and route-finding keep working offline. Check-ins made out of range sync when you’re back, and you can message nearby GoYo users over Bluetooth.',
    screen: 'offline',
    alt: 'GoYo’s Offline maps screen, with an area around Edinburgh and Dundee framed to save for offline use',
  },
  {
    id: 'connect',
    title: 'Connect with travellers',
    body: 'Meet people heading the same way. Match, break the ice with an intro, and keep chatting live in-app, with reporting and photo checks built in to keep it safe.',
    screen: 'connect',
    demo: 'connect',
    alt: 'A traveller card in GoYo Connect, with interests, languages and distance',
  },
]

export default function HowItWorksPage() {
  return (
    <PageLayout>
      <PageHeader
        title="Plan a real trip in about a minute"
        lead="GoYo turns a rough idea into a day-by-day plan you can actually follow, then rewards you for getting out there. Here’s the whole flow, start to finish."
        photo="howto"
        photoAlt="A car on a curving road through the Scottish Highlands under a blue sky"
      />

      <StoryScroll id="steps" chapters={STEPS} />

      <div className="wrap">
        <Reveal className="cta-row">
          <p>GoYo is free on Android.</p>
          <PlayBadge />
          <a className="btn btn--ghost" href="/faq">
            Read the FAQ
          </a>
          <IosNote />
        </Reveal>
      </div>
    </PageLayout>
  )
}
