import { useCallback, useState, useSyncExternalStore } from 'react'
import cx from 'classnames'
import InstallQr from './InstallQr.jsx'
import useMediaQuery from '../hooks/useMediaQuery.js'
import { devicePlatform } from '../lib/platform.js'

// GoYo is live on the App Store and on Google Play. The badges, the nav and
// footer "Get the app" and the QR cards (through STORES) all read the URLs
// below. The one other copy is the JSON-LD in index.html, which seo.test.js
// holds to these. Each QR code in public/badges encodes its store's URL, so
// regenerate that SVG if the URL changes.

// The owner's own share link for the listing.
export const PLAY_STORE_URL = 'https://play.google.com/store/apps/details?id=com.goyonders.goyo&pcampaignid=web_share'

// No storefront (/us/, /in/) in the path, so each visitor lands in their own
// country's store.
export const APP_STORE_URL = 'https://apps.apple.com/app/id6825384223'

/** Both stores, App Store first, as Apple's guidelines ask. */
// eslint-disable-next-line react-refresh/only-export-components -- data that sits with the URLs; in dev, an edit here reloads the page instead of hot-swapping it
export const STORES = [
  { id: 'app-store', url: APP_STORE_URL, name: 'the App Store', devices: 'iPhone and iPad', qr: '/badges/app-store-qr.svg' },
  { id: 'play', url: PLAY_STORE_URL, name: 'Google Play', devices: 'Android', qr: '/badges/google-play-qr.svg' },
]

// Where "Get the app" goes on each phone. Anywhere else it goes to both badges.
const OWN_STORE = { ios: APP_STORE_URL, android: PLAY_STORE_URL }
const DOWNLOAD = '/#download'

// A mouse or trackpad as the main pointer: a computer, which neither app is
// made for. An iPad with a trackpad matches it too, so StoreLink also asks
// devicePlatform, which keeps the iPad on its way to the App Store.
const COMPUTER = '(hover: hover) and (pointer: fine)'

const noSubscribe = () => () => {}

// The device never changes under a page. The prerender cannot know it, so the
// server and the hydrating render get null.
function usePlatform() {
  return useSyncExternalStore(noSubscribe, () => devicePlatform(navigator), () => null)
}

/**
 * Every store link on the site. `store` ('app-store' or 'play') makes it that
 * store's link; without one ("Get the app") it goes to the visitor's own
 * store, or to the download section when it has none, or before the device
 * is known. That real link is all a phone, a tablet or a visitor without
 * JavaScript gets. On a computer it raises the QR card instead, so the app
 * lands on the phone that can run it.
 */
export function StoreLink({ store, className, children }) {
  const platform = usePlatform()
  const computer = useMediaQuery(COMPUTER) && platform === 'other'
  const [anchor, setAnchor] = useState(null)
  const close = useCallback(
    (restoreFocus) => {
      setAnchor(null)
      if (restoreFocus) anchor?.focus()
    },
    [anchor],
  )
  const onClick = (e) => {
    // Read at the moment of the click, not from the last render. A Ctrl, Cmd,
    // Shift or middle click still opens the link as asked.
    if (e.button !== 0 || e.ctrlKey || e.metaKey || e.shiftKey) return
    if (devicePlatform(navigator) !== 'other' || !window.matchMedia(COMPUTER).matches) return
    e.preventDefault()
    // Lenis glides to a same-page anchor on any click that reaches window,
    // even a prevented one. On a computer the card is the answer, so the
    // click goes no further.
    e.stopPropagation()
    const button = e.currentTarget
    setAnchor((open) => (open ? null : button))
  }
  const href = store ? STORES.find((s) => s.id === store).url : (OWN_STORE[platform] ?? DOWNLOAD)
  const toStore = href !== DOWNLOAD
  return (
    <>
      <a
        className={className}
        href={href}
        target={toStore ? '_blank' : undefined}
        rel={toStore ? 'noopener' : undefined}
        onClick={onClick}
        aria-haspopup={computer ? 'dialog' : undefined}
        aria-expanded={computer ? anchor !== null : undefined}
      >
        {children}
      </a>
      <InstallQr anchor={anchor} stores={STORES} onClose={close} />
    </>
  )
}

/**
 * Apple's own "Download on the App Store" badge, unaltered. It is the black
 * one because another store's badge sits beside it, and Apple's marketing
 * guidelines say it is never tilted, animated or pressed, so it takes no
 * transform (index.css).
 */
export function AppStoreBadge({ className }) {
  return (
    <StoreLink store="app-store" className={cx('store-badge app-store-badge', className)}>
      <img src="/badges/app-store.svg" alt="Download on the App Store" width={168} height={56} />
    </StoreLink>
  )
}

/**
 * Google's own "Get it on Google Play" badge. Google's brand rules ask for the
 * official artwork, unaltered, wherever a live listing is linked, so it is
 * their file with only its transparent padding trimmed (the clear space is
 * CSS margin instead). 564×168 is 3x its tallest, 56px.
 */
export function PlayBadge({ className }) {
  return (
    <StoreLink store="play" className={cx('store-badge play-badge', className)}>
      <img src="/badges/google-play.png" alt="Get it on Google Play" width={188} height={56} />
    </StoreLink>
  )
}

export default function StoreBadges({ variant = 'plain' }) {
  return (
    <div className={`store-badges store-badges--${variant}`}>
      <AppStoreBadge />
      <PlayBadge />
    </div>
  )
}
