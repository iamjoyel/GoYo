import Logo from './Logo.jsx'

export default function Footer() {
  return (
    <footer className="footer">
      <div className="footer-inner">
        <div className="footer-brand">
          <Logo size={26} />
          <p>Explore. Plan. Connect.</p>
        </div>
        <nav className="footer-links" aria-label="Footer">
          <a href="/#experience">Experience</a>
          <a href="/#features">Features</a>
          <a href="/how-it-works">How it works</a>
          <a href="/faq">FAQ</a>
          <a href="/about">About</a>
          <a href="/privacy">Privacy Policy</a>
          <a href="/terms">Terms of Service</a>
        </nav>
        <div className="footer-meta">
          <p className="footer-note">© 2026 GoYo · Made for the road.</p>
          <p className="footer-attribution">
            Map data ©{' '}
            <a
              href="https://www.openstreetmap.org/copyright"
              target="_blank"
              rel="noreferrer"
            >
              OpenStreetMap
            </a>{' '}
            contributors
          </p>
        </div>
      </div>
    </footer>
  )
}
