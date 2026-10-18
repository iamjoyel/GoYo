import { useCallback, useState } from 'react'
import cx from 'classnames'
import InstallQr from './InstallQr.jsx'
import useMediaQuery from '../hooks/useMediaQuery.js'

// GoYo is live on Google Play. There is no App Store listing yet, so iPhone
// visitors get a plain note (IosNote) instead of a badge that leads nowhere.
// This is the owner's own share link for the listing; the site has no other
// copy of it. The nav, the footer and the JSON-LD (seo.test.js) read it, and
// public/badges/google-play-qr.svg encodes it (regenerate that if it changes).
export const PLAY_STORE_URL = 'https://play.google.com/store/apps/details?id=com.goyonders.goyo&pcampaignid=web_share'

// A mouse or trackpad as the main pointer: a computer, where an Android app
// cannot be installed. Phones and tablets, touch first, go to the store.
const COMPUTER = '(hover: hover) and (pointer: fine)'

/**
 * Every Google Play link on the site. It is a real link to the listing, which
 * is all a phone, a tablet or a visitor without JavaScript gets. On a
 * computer it raises the QR card instead, so the app lands on the phone that
 * can run it.
 */
export function PlayLink({ className, children }) {
  const computer = useMediaQuery(COMPUTER)
  const [anchor, setAnchor] = useState(null)
  const close = useCallback(
    (restoreFocus) => {
      setAnchor(null)
      if (restoreFocus) anchor?.focus()
    },
    [anchor],
  )
  const onClick = (e) => {
    // Read at the moment of the click, not from the last render.
    if (!window.matchMedia(COMPUTER).matches) return
    e.preventDefault()
    const button = e.currentTarget
    setAnchor((open) => (open ? null : button))
  }
  return (
    <>
      <a
        className={className}
        href={PLAY_STORE_URL}
        target="_blank"
        rel="noopener"
        onClick={onClick}
        aria-haspopup={computer ? 'dialog' : undefined}
        aria-expanded={computer ? anchor !== null : undefined}
      >
        {children}
      </a>
      <InstallQr anchor={anchor} url={PLAY_STORE_URL} onClose={close}>
        <IosNote />
      </InstallQr>
    </>
  )
}

/**
 * Google's own "Get it on Google Play" badge. Google's brand rules ask for the
 * official artwork, unaltered, wherever a live listing is linked, so it is
 * their file with only its transparent padding trimmed (the clear space is
 * CSS margin instead). 564×168 is 3x the 56px it is drawn at.
 */
export function PlayBadge({ className }) {
  return (
    <PlayLink className={cx('play-badge', className)}>
      <img src="/badges/google-play.png" alt="Get it on Google Play" width={188} height={56} />
    </PlayLink>
  )
}

/** Where an iPhone visitor stands, said where they would look for a badge. */
export function IosNote({ className }) {
  return <p className={cx('ios-note', className)}>On iPhone? The iOS version is on its way.</p>
}

export default function StoreBadges({ variant = 'plain' }) {
  return (
    <div className={`store-badges store-badges--${variant}`}>
      <PlayBadge />
    </div>
  )
}
