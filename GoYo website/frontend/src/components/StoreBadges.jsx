import cx from 'classnames'

// GoYo is live on Google Play. There is no App Store listing yet, so iPhone
// visitors get a plain note (IosNote) instead of a badge that leads nowhere.
// The site has no other copy of this URL: the nav, the JSON-LD test and the
// QR code (public/badges/google-play-qr.svg) all mean this one.
export const PLAY_STORE_URL = 'https://play.google.com/store/apps/details?id=com.goyonders.goyo'

/**
 * Google's own "Get it on Google Play" badge. Google's brand rules ask for the
 * official artwork, unaltered, wherever a live listing is linked, so it is
 * their file with only its transparent padding trimmed (the clear space is
 * CSS margin instead). 564×168 is 3x the 56px it is drawn at.
 */
export function PlayBadge({ className }) {
  return (
    <a className={cx('play-badge', className)} href={PLAY_STORE_URL} target="_blank" rel="noopener">
      <img src="/badges/google-play.png" alt="Get it on Google Play" width={188} height={56} />
    </a>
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
