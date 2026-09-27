import Nav from '../components/Nav.jsx'
import Footer from '../components/Footer.jsx'

/** Shared shell for content pages: the site nav, the page, and the footer. */
export default function PageLayout({ children }) {
  return (
    <>
      <a className="skip-link" href="#main">
        Skip to content
      </a>
      <Nav variant="page" />
      <main className="page-main" id="main">
        {children}
      </main>
      <Footer />
    </>
  )
}
