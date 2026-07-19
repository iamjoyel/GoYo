import { useEffect, useState } from 'react'
import cx from 'classnames'
import Logo from './Logo.jsx'

export default function Nav() {
  const [scrolled, setScrolled] = useState(false)

  useEffect(() => {
    const onScroll = () => setScrolled(window.scrollY > 32)
    onScroll()
    window.addEventListener('scroll', onScroll, { passive: true })
    return () => window.removeEventListener('scroll', onScroll)
  }, [])

  return (
    <header className={cx('nav', { 'nav--scrolled': scrolled })}>
      <a className="nav-logo" href="#top" aria-label="GoYo — back to top">
        <Logo />
      </a>
      <nav className="nav-links" aria-label="Site">
        <a href="#experience">Experience</a>
        <a href="#features">Features</a>
        <a href="#download">Download</a>
      </nav>
      <a className="nav-cta" href="#download">
        Get the app
      </a>
    </header>
  )
}
