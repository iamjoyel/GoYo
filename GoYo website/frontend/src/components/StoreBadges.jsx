// The apps are not on the stores yet. Flip LAUNCHED to true (and confirm the
// URLs below are the real listing links) once they are live — the badges then
// become clickable download links automatically.
const LAUNCHED = false
const APP_STORE_URL = 'https://apps.apple.com/app/goyo'
const PLAY_STORE_URL = 'https://play.google.com/store/apps/details?id=com.goyonders.goyo'

function AppleGlyph() {
  return (
    <svg viewBox="0 0 384 512" width="26" height="26" aria-hidden="true" focusable="false">
      <path
        fill="currentColor"
        d="M318.7 268.7c-.2-36.7 16.4-64.4 50-84.8-18.8-26.9-47.2-41.7-84.7-44.6-35.5-2.7-74.3 20.7-88.5 20.7-15 0-49.4-19.7-76.4-19.7C63.3 141.2 4 184.8 4 273.5q0 39.3 14.4 81.2c12.8 36.7 59 126.7 107.2 125.2 25.2-.6 43-17.9 75.8-17.9 31.8 0 48.3 17.9 76.4 17.9 48.6-.7 90.4-82.5 102.6-119.3-65.2-30.7-61.7-90-61.7-91.9zm-56.6-164.2c27.3-32.4 24.8-61.9 24-72.5-24.1 1.4-52 16.4-67.9 34.9-17.5 19.8-27.8 44.3-25.6 71.9 26.1 2 49.9-11.4 69.5-34.3z"
      />
    </svg>
  )
}

function PlayGlyph() {
  return (
    <svg viewBox="0 0 40 44" width="24" height="24" aria-hidden="true" focusable="false">
      <path
        d="M4.5 1.6 25.7 22 4.5 42.4c-.9-.5-1.5-1.5-1.5-2.7V4.3c0-1.2.6-2.2 1.5-2.7z"
        fill="#00C8FF"
      />
      <path
        d="M25.7 22 4.5 1.6c.5-.3 1.5-.4 2.3 0l24.9 14.4-6 6z"
        fill="#00E675"
      />
      <path
        d="M31.7 16l-6 6 6 6 5.7-3.3c1.8-1 1.8-3.4 0-4.4L31.7 16z"
        fill="#FFB020"
      />
      <path
        d="M4.5 42.4 25.7 22l6 6-24.9 14.4c-.8.5-1.8.3-2.3 0z"
        fill="#FF3A55"
      />
    </svg>
  )
}

function Badge({ href, label, name, glyph }) {
  const content = (
    <>
      {glyph}
      <span className="store-badge-text">
        <small>{LAUNCHED ? label : 'Coming soon to'}</small>
        <strong>{name}</strong>
      </span>
    </>
  )
  if (LAUNCHED) {
    return (
      <a
        className="store-badge"
        href={href}
        target="_blank"
        rel="noreferrer"
        aria-label={`${label} ${name}`}
      >
        {content}
      </a>
    )
  }
  return (
    <div
      className="store-badge store-badge--soon"
      role="img"
      aria-label={`${name} — coming soon`}
    >
      {content}
    </div>
  )
}

export default function StoreBadges({ variant = 'dark' }) {
  return (
    <div className={`store-badges store-badges--${variant}`}>
      <Badge
        href={APP_STORE_URL}
        label="Download on the"
        name="App Store"
        glyph={<AppleGlyph />}
      />
      <Badge
        href={PLAY_STORE_URL}
        label="Get it on"
        name="Google Play"
        glyph={<PlayGlyph />}
      />
    </div>
  )
}
