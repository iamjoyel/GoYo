export function LogoMark({ size = 30 }) {
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 64 64"
      aria-hidden="true"
      focusable="false"
    >
      <rect width="64" height="64" rx="15" fill="#0F1B3B" />
      <path
        d="M32 12c-8.6 0-15.5 6.9-15.5 15.4 0 10.9 12.5 21.9 14.6 23.6a1.4 1.4 0 0 0 1.8 0c2.1-1.7 14.6-12.7 14.6-23.6C47.5 18.9 40.6 12 32 12z"
        fill="#4EE2D6"
      />
      <circle cx="32" cy="27.5" r="6.2" fill="#0F1B3B" />
      <circle cx="32" cy="27.5" r="2.6" fill="#FFB020" />
    </svg>
  )
}

export default function Logo({ size = 30 }) {
  return (
    <span className="logo">
      <LogoMark size={size} />
      <span className="logo-word">GoYo</span>
    </span>
  )
}
