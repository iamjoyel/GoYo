import PageLayout from './PageLayout.jsx'

export default function AboutPage() {
  return (
    <PageLayout>
      <article className="prose">
        <p className="eyebrow mono">About</p>
        <h1>Explore. Plan. Connect.</h1>
        <p className="prose-lead">
          GoYo is a travel app that helps you discover spots worth the detour,
          plan day-by-day road-trip itineraries, and meet fellow travellers
          along the way.
        </p>

        <h2>What GoYo does</h2>
        <p>
          Great trips usually start as a vague idea. GoYo turns that idea into a
          real plan in minutes: explore a map of curated places, filter for the
          ones worth your time, and let GoYo draft a day-by-day route with real
          driving times. Then it rewards you for actually showing up — you earn
          experience, levels, and coins by checking in when you arrive, not by
          browsing from the couch.
        </p>

        <h2>Who it’s for</h2>
        <p>
          Weekend road-trippers, slow travellers, and anyone who’d rather find
          the spot down the side road than the tourist trap. If you like
          planning your own route — and meeting people heading the same way —
          GoYo is built for you.
        </p>

        <h2>Privacy and safety, built in</h2>
        <p>
          GoYo only collects what it needs to run the service, stores passwords
          securely, and never sells your personal data. The Connect community
          uses automated photo checks and reporting to stay safe. You can read
          the full Privacy Policy and Terms of Service from the footer of any
          page.
        </p>

        <div className="prose-cta">
          <p>Built for iOS and Android — coming soon.</p>
          <a className="btn-primary" href="/how-it-works">
            See how it works
          </a>
          <a className="btn-ghost" href="/">
            Back to home
          </a>
        </div>
      </article>
    </PageLayout>
  )
}
