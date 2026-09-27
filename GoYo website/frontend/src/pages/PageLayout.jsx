import Nav from '../components/Nav.jsx'
import Footer from '../components/Footer.jsx'
import SkipLink from '../components/SkipLink.jsx'

/** Shared shell for content pages: the site nav, the page, and the footer. */
export default function PageLayout({ children }) {
  return (
    <>
      <SkipLink target="main" />
      <Nav variant="page" />
      <main className="page-main" id="main">
        {children}
      </main>
      <Footer />
    </>
  )
}
