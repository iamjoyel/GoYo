import PageLayout from './PageLayout.jsx'
import PageHeader from '../components/PageHeader.jsx'
import Reveal from '../components/Reveal.jsx'
import { IosNote, PlayBadge } from '../components/StoreBadges.jsx'

const SECTIONS = [
  {
    title: 'What GoYo does',
    body: 'Great trips usually start as a vague idea. GoYo turns that idea into a real plan in minutes: explore a map of curated places, filter for the ones worth your time, and let GoYo draft a day-by-day route with real driving times. Then it rewards you for actually showing up: you earn experience, levels, and coins by checking in when you arrive, not by browsing from the couch.',
  },
  {
    title: 'Who it’s for',
    body: 'Weekend road-trippers, slow travellers, and anyone who’d rather find the spot down the side road than the tourist trap. If you like planning your own route (and meeting people heading the same way), GoYo is built for you.',
  },
  {
    title: 'Privacy and safety, built in',
    body: 'GoYo only collects what it needs to run the service, never sells your personal data, and uses no adverts, third-party trackers or third-party analytics. Connect chats are encrypted with a key unique to each conversation, and the community uses automated photo checks and reporting to stay safe. You can read the full Privacy Policy and Terms of Service from the footer of any page.',
  },
]

export default function AboutPage() {
  return (
    <PageLayout>
      <PageHeader
        title="Explore. Plan. Connect."
        lead="GoYo is a travel app that helps you discover spots worth the detour, plan day-by-day road-trip itineraries, and meet fellow travellers along the way."
        photo="about"
        photoAlt="A traveller photographing Edinburgh’s old town from Calton Hill"
      />

      <div className="wrap split-list">
        {SECTIONS.map(({ title, body }) => (
          <Reveal as="section" className="split" key={title}>
            <h2>{title}</h2>
            <p>{body}</p>
          </Reveal>
        ))}
      </div>

      <div className="wrap">
        <Reveal className="cta-row">
          <p>Free on Android.</p>
          <PlayBadge />
          <a className="btn btn--ghost" href="/how-it-works">
            See how it works
          </a>
          <a className="btn btn--ghost" href="/">
            Back to home
          </a>
          <IosNote />
        </Reveal>
      </div>
    </PageLayout>
  )
}
