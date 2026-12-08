import Logo from './Logo.jsx'
import { StoreLink } from './StoreBadges.jsx'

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
          <StoreLink>Get the app</StoreLink>
        </nav>
        <div className="footer-meta">
          <p className="footer-note">© 2026 GoYo · Made for the road.</p>
          <p className="footer-contact">
            <a href="mailto:contact@goyonders.com">contact@goyonders.com</a>
          </p>
          <p className="footer-attribution">
            Map data ©{' '}
            <a
              href="https://www.openstreetmap.org/copyright"
              target="_blank"
              rel="noreferrer"
            >
              OpenStreetMap
            </a>{' '}
            contributors · <a href="/credits">Photo and data credits</a>
          </p>
          <p className="footer-trademark">Apple, the Apple logo, iPhone and iPad are trademarks of Apple Inc., registered in the U.S. and other countries. App Store is a service mark of Apple Inc., registered in the U.S. and other countries.</p>
          <p className="footer-trademark">Google Play and the Google Play logo are trademarks of Google LLC.</p>
        </div>
      </div>
    </footer>
  )
}
