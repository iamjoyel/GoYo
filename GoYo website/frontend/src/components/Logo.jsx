import { useId } from 'react'

// The GoYo brand mark: a teal map-pin with a white 4-point sparkle — matching
// the app icon and favicons. (Replaces the earlier off-brand navy-square mark.)
export function LogoMark({ size = 30 }) {
  const gid = useId()
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 64 64"
      aria-hidden="true"
      focusable="false"
    >
      <defs>
        <linearGradient id={gid} x1="32" y1="12" x2="32" y2="52" gradientUnits="userSpaceOnUse">
          <stop offset="0" stopColor="#4EE2D6" />
          <stop offset="1" stopColor="#17BBAE" />
        </linearGradient>
      </defs>
      <path
        d="M32 12c-8.6 0-15.5 6.9-15.5 15.4 0 10.9 12.5 21.9 14.6 23.6a1.4 1.4 0 0 0 1.8 0c2.1-1.7 14.6-12.7 14.6-23.6C47.5 18.9 40.6 12 32 12z"
        fill={`url(#${gid})`}
      />
      <path
        d="M32 19c.7 5.6 2.9 7.8 8.5 8.5-5.6.7-7.8 2.9-8.5 8.5-.7-5.6-2.9-7.8-8.5-8.5 5.6-.7 7.8-2.9 8.5-8.5z"
        fill="#fff"
      />
    </svg>
  )
}

// The primary lockup used in the nav and footer: the real GoYo wordmark
// artwork (teal "GoYo" whose final letter is the pin+sparkle). `size` is the
// rendered height in px. On the light site it uses the deep-teal cut of the
// same artwork (#0C7268, the site's --accent, 5.4:1 on the page); the pale
// original (/goyo-wordmark.png, 1.8:1) all but vanished on the light nav.
export default function Logo({ size = 26 }) {
  return (
    <span className="logo">
      <img
        src="/goyo-wordmark-deep.png"
        alt="GoYo"
        className="logo-wordmark"
        style={{ height: size }}
      />
    </span>
  )
}
