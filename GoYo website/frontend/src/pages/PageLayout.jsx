import { useState } from 'react'
import Logo from '../components/Logo.jsx'
import Footer from '../components/Footer.jsx'
import LegalModal from '../components/LegalModal.jsx'

// Header for content sub-pages. Links use absolute hrefs (e.g. "/#features")
// so they work from any page. Kept separate from the home Nav (which has the
// scroll-over-hero behaviour) so the home page is untouched.
function PageNav() {
  return (
    <header className="nav nav--solid">
      <a className="nav-logo" href="/" aria-label="GoYo — home">
        <Logo />
      </a>
      <nav className="nav-links" aria-label="Site">
        <a href="/how-it-works">How it works</a>
        <a href="/faq">FAQ</a>
        <a href="/about">About</a>
      </nav>
      <a className="nav-cta" href="/#download">
        Get the app
      </a>
    </header>
  )
}

/** Shared shell for content pages: solid nav + centred prose column + footer. */
export default function PageLayout({ children }) {
  const [legalDoc, setLegalDoc] = useState(null)
  return (
    <>
      <PageNav />
      <main className="page-main">{children}</main>
      <Footer onOpenLegal={setLegalDoc} />
      <LegalModal doc={legalDoc} onClose={() => setLegalDoc(null)} />
    </>
  )
}
