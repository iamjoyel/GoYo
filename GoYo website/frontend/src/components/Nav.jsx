import { useEffect, useRef, useState } from 'react'
import cx from 'classnames'
import { Menu, X } from 'lucide-react'
import Logo from './Logo.jsx'

export default function Nav() {
  const [scrolled, setScrolled] = useState(false)
  const [menuOpen, setMenuOpen] = useState(false)
  const menuBtnRef = useRef(null)
  const menuPanelRef = useRef(null)

  useEffect(() => {
    const onScroll = () => setScrolled(window.scrollY > 32)
    onScroll()
    window.addEventListener('scroll', onScroll, { passive: true })
    return () => window.removeEventListener('scroll', onScroll)
  }, [])

  // Above the breakpoint the inline nav-links reappear — the popover has nothing left to do
  useEffect(() => {
    const mq = window.matchMedia('(min-width: 641px)')
    const closeIfWide = () => {
      if (mq.matches) setMenuOpen(false)
    }
    closeIfWide()
    mq.addEventListener('change', closeIfWide)
    return () => mq.removeEventListener('change', closeIfWide)
  }, [])

  // Only listen for dismiss gestures while the popover is actually open
  useEffect(() => {
    if (!menuOpen) return
    const onKeyDown = (e) => {
      if (e.key === 'Escape') setMenuOpen(false)
    }
    const onPointerDown = (e) => {
      if (menuPanelRef.current?.contains(e.target) || menuBtnRef.current?.contains(e.target)) return
      setMenuOpen(false)
    }
    document.addEventListener('keydown', onKeyDown)
    document.addEventListener('pointerdown', onPointerDown)
    return () => {
      document.removeEventListener('keydown', onKeyDown)
      document.removeEventListener('pointerdown', onPointerDown)
    }
  }, [menuOpen])

  // Move focus into the panel on open, and back to the trigger on every close path
  useEffect(() => {
    // focus() is a no-op while the panel is still visibility:hidden, and a rAF
    // callback runs before the style recalc that applies the open class — so
    // the focus has to wait for the frame after that
    let raf = 0
    if (menuOpen) {
      raf = requestAnimationFrame(() => {
        raf = requestAnimationFrame(() => menuPanelRef.current?.querySelector('a')?.focus())
      })
    }
    const btn = menuBtnRef.current
    return () => {
      if (raf) cancelAnimationFrame(raf)
      // offsetParent is null once the breakpoint hides the button: focusing it
      // then drops focus to the body instead of restoring it
      if (menuOpen && btn?.offsetParent) btn.focus()
    }
  }, [menuOpen])

  const closeMenu = () => setMenuOpen(false)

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
      <button
        type="button"
        className="nav-menu-btn"
        aria-expanded={menuOpen}
        aria-controls="nav-menu"
        aria-label={menuOpen ? 'Close menu' : 'Open menu'}
        ref={menuBtnRef}
        onClick={() => setMenuOpen((open) => !open)}
      >
        {menuOpen ? <X aria-hidden="true" /> : <Menu aria-hidden="true" />}
      </button>
      <nav
        id="nav-menu"
        className={cx('nav-menu', { open: menuOpen })}
        aria-label="Menu"
        ref={menuPanelRef}
      >
        <a href="#experience" onClick={closeMenu}>
          Experience
        </a>
        <a href="#features" onClick={closeMenu}>
          Features
        </a>
        <a href="#download" onClick={closeMenu}>
          Download
        </a>
        <a href="/how-it-works" onClick={closeMenu}>
          How it works
        </a>
        <a href="/faq" onClick={closeMenu}>
          FAQ
        </a>
        <a href="/about" onClick={closeMenu}>
          About
        </a>
      </nav>
      <a className="nav-cta" href="#download">
        Get the app
      </a>
    </header>
  )
}
