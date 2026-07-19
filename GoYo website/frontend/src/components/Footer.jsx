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
          <a href="#experience">Experience</a>
          <a href="#features">Features</a>
          <a href="#download">Download</a>
        </nav>
        <p className="footer-note">© 2026 GoYo · Made for the road.</p>
      </div>
    </footer>
  )
}
