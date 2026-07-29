import Logo from './Logo.jsx'

export default function Footer({ onOpenLegal }) {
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
          <button
            type="button"
            className="footer-linkbtn"
            onClick={() => onOpenLegal('privacy')}
          >
            Privacy Policy
          </button>
          <button
            type="button"
            className="footer-linkbtn"
            onClick={() => onOpenLegal('terms')}
          >
            Terms of Service
          </button>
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
