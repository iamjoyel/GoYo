/** Small, dependency-free avatar for headers, loading, and the closed launcher. */
export default function YondrMark({ className = '' }) {
  return (
    <svg className={className} viewBox="0 0 64 64" fill="none" aria-hidden="true">
      <rect x="8" y="15" width="48" height="39" rx="17" fill="#e6ede9" />
      <rect x="13" y="23" width="38" height="24" rx="10" fill="#0f1b3b" />
      <path d="M23 32v5m18-5v5" stroke="#4ee2d6" strokeWidth="5" strokeLinecap="round" />
      <path d="M28 41q4 3 8 0" stroke="#4ee2d6" strokeWidth="2" strokeLinecap="round" />
      <path d="M9 22h46M20 20l3-11h18l3 11" stroke="#a48e6e" strokeWidth="7" strokeLinecap="round" strokeLinejoin="round" />
      <path d="M22 16h20" stroke="#6b6956" strokeWidth="3" />
    </svg>
  )
}
