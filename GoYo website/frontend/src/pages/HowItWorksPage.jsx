import PageLayout from './PageLayout.jsx'

const STEPS = [
  {
    n: '01',
    title: 'Explore the map',
    body: 'Browse curated spots on a live map. Filter by category and minimum rating to surface the places actually worth the detour, and save the ones you like for later.',
  },
  {
    n: '02',
    title: 'Build your itinerary',
    body: 'Answer a few quick questions and GoYo drafts a day-by-day plan — the best-rated spots, real driving routes, and travel times between every stop. Reorder, add, or swap anything until it fits.',
  },
  {
    n: '03',
    title: 'Travel and check in',
    body: 'On the road, follow the route and check in when you actually arrive. Real visits earn XP, levels, and GoYo Coins — no armchair points. Hand off to your maps app for turn-by-turn navigation.',
  },
  {
    n: '04',
    title: 'Connect with travellers',
    body: 'Meet people heading the same way. Match, break the ice with an intro, and keep chatting live in-app — with reporting and photo checks built in to keep it safe.',
  },
]

export default function HowItWorksPage() {
  return (
    <PageLayout>
      <article className="prose">
        <p className="eyebrow mono">How it works</p>
        <h1>Plan a real trip in about a minute</h1>
        <p className="prose-lead">
          GoYo turns a rough idea into a day-by-day plan you can actually
          follow — then rewards you for getting out there. Here’s the whole
          flow, start to finish.
        </p>

        {STEPS.map(({ n, title, body }) => (
          <section className="step-item" key={n}>
            <span className="step-num mono">{n}</span>
            <div>
              <h2>{title}</h2>
              <p>{body}</p>
            </div>
          </section>
        ))}

        <div className="prose-cta">
          <p>GoYo is free on iOS and Android — coming soon.</p>
          <a className="btn-primary" href="/#download">
            Get the app
          </a>
          <a className="btn-ghost" href="/faq">
            Read the FAQ
          </a>
        </div>
      </article>
    </PageLayout>
  )
}
