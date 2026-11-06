import { useEffect, useRef, useState } from 'react'
import cx from 'classnames'
import { m } from 'motion/react'
import { Menu, X } from 'lucide-react'
import Logo from './Logo.jsx'
import { StoreLink } from './StoreBadges.jsx'
import { SPRING } from '../lib/motion.js'

// Inline links (≥768px). The home page links to its own sections; content
// pages link to each other.
const INLINE = {
  home: [
    ['#experience', 'Experience'],
    ['#features', 'Features'],
    ['#download', 'Download'],
  ],
  page: [
    ['/how-it-works', 'How it works'],
    ['/faq', 'FAQ'],
    ['/about', 'About'],
  ],
}

const menuLinks = (home) => [
  [home ? '#experience' : '/#experience', 'Experience'],
  [home ? '#features' : '/#features', 'Features'],
  [home ? '#download' : '/#download', 'Download'],
  ['/how-it-works', 'How it works'],
  [home ? '#faq' : '/faq', 'FAQ'],
  ['/about', 'About'],
]

// The card unfolds out of the button that raised it and folds back into it.
const MENU_VARIANTS = {
  open: { opacity: 1, scale: 1, y: 0 },
  closed: { opacity: 0, scale: 0.92, y: -8 },
}

export default function Nav({ variant = 'home' }) {
  const home = variant === 'home'
  // Unscrolled on the server, and so for the hydrating render that has to
  // match it.
  const [scrolled, setScrolled] = useState(false)
  const [menuOpen, setMenuOpen] = useState(false)
  const headerRef = useRef(null)
  const menuBtnRef = useRef(null)
  const menuPanelRef = useRef(null)
  // False when the menu closed because focus already moved elsewhere: then
  // pulling it back to the button would undo the visitor's own Tab.
  const restoreFocusRef = useRef(true)

  // The capsule firms up once content passes beneath it: once a 24px strip
  // at the very top of the page has scrolled out of view. An observer reports
  // only that crossing, so scrolling itself costs nothing; Motion's useScroll
  // re-measured the whole page on every frame (2026-11-05). The first report
  // comes as observing starts, so a page restored mid-scroll, or opened at a
  // #section, still firms up on its first frame.
  useEffect(() => {
    const strip = document.createElement('div')
    strip.className = 'nav-sentinel'
    strip.setAttribute('aria-hidden', 'true')
    document.body.prepend(strip)
    // Entries come oldest first; the last is where the page is now.
    const io = new IntersectionObserver((entries) => setScrolled(!entries.at(-1).isIntersecting))
    io.observe(strip)
    return () => {
      io.disconnect()
      strip.remove()
    }
  }, [])

  // Above the breakpoint the inline links reappear — the menu has nothing left to do
  useEffect(() => {
    const mq = window.matchMedia('(min-width: 768px)')
    const closeIfWide = () => {
      if (mq.matches) setMenuOpen(false)
    }
    closeIfWide()
    mq.addEventListener('change', closeIfWide)
    return () => mq.removeEventListener('change', closeIfWide)
  }, [])

  // Only listen for dismiss gestures while the menu is actually open
  useEffect(() => {
    if (!menuOpen) return
    const onKeyDown = (e) => {
      if (e.key === 'Escape') setMenuOpen(false)
    }
    const onPointerDown = (e) => {
      if (menuPanelRef.current?.contains(e.target) || menuBtnRef.current?.contains(e.target)) return
      setMenuOpen(false)
    }
    // Tabbing past the last link leaves the menu, so the menu goes too rather
    // than staying open over a page the keyboard is now working in.
    const header = headerRef.current
    const onFocusOut = (e) => {
      // No relatedTarget: focus left the window, or a tap landed on nothing
      // focusable (outside pointer-down already handles that case).
      if (!e.relatedTarget || header?.contains(e.relatedTarget)) return
      restoreFocusRef.current = false
      setMenuOpen(false)
    }
    document.addEventListener('keydown', onKeyDown)
    document.addEventListener('pointerdown', onPointerDown)
    header?.addEventListener('focusout', onFocusOut)
    return () => {
      document.removeEventListener('keydown', onKeyDown)
      document.removeEventListener('pointerdown', onPointerDown)
      header?.removeEventListener('focusout', onFocusOut)
    }
  }, [menuOpen])

  // Move focus into the menu on open, and back to the trigger on every close
  // path. The closed menu is `inert`, so it is focusable the moment React
  // commits the open state.
  useEffect(() => {
    if (menuOpen) {
      restoreFocusRef.current = true
      menuPanelRef.current?.querySelector('a')?.focus()
    }
    const btn = menuBtnRef.current
    return () => {
      // offsetParent is null once the breakpoint hides the button: focusing it
      // then drops focus to the body instead of restoring it
      if (menuOpen && restoreFocusRef.current && btn?.offsetParent) btn.focus()
    }
  }, [menuOpen])

  const closeMenu = () => setMenuOpen(false)

  return (
    <header ref={headerRef} className={cx('nav', { 'nav--scrolled': scrolled, 'nav--open': menuOpen })}>
      <m.div
        className="nav-backdrop"
        aria-hidden="true"
        initial={false}
        animate={{ opacity: menuOpen ? 1 : 0 }}
        transition={{ duration: 0.2 }}
      />
      <div className="nav-bar">
        <a className="nav-logo" href={home ? '#top' : '/'} aria-label={home ? 'GoYo, back to top' : 'GoYo home'}>
          <Logo size={24} />
        </a>
        <nav className="nav-links" aria-label="Site">
          {INLINE[variant].map(([href, label]) => (
            <a key={href} href={href}>
              {label}
            </a>
          ))}
        </nav>
        {/* The one thing every visitor can do here: their own store on a phone
            or tablet, both QR codes on a computer. */}
        <StoreLink className="btn btn--primary nav-cta">Get the app</StoreLink>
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
      </div>
      <m.nav
        id="nav-menu"
        className="nav-menu"
        aria-label="Menu"
        ref={menuPanelRef}
        inert={!menuOpen}
        initial={false}
        animate={menuOpen ? 'open' : 'closed'}
        variants={MENU_VARIANTS}
        transition={SPRING}
      >
        {menuLinks(home).map(([href, label]) => (
          <a key={href} href={href} onClick={closeMenu}>
            {label}
          </a>
        ))}
      </m.nav>
    </header>
  )
}
