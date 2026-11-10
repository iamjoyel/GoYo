import logoMark from './assets/goyonder-mark.png'

// Full-body lightweight launcher before Three.js loads, and a graphics fallback.
export default function YondrStaticAvatar() {
  return (
    <svg viewBox="0 0 260 300" width="100%" height="100%" aria-hidden="true" style={{ display: 'block' }}>
      <ellipse cx="130" cy="277" rx="57" ry="8" fill="#0f1b3b" opacity=".08" />
      <rect x="74" y="163" width="112" height="86" rx="18" fill="#27766f" />
      <rect x="65" y="184" width="23" height="49" rx="8" fill="#0f1b3b" />
      <rect x="174" y="180" width="25" height="54" rx="8" fill="#0f1b3b" />
      <rect x="179" y="165" width="15" height="35" rx="6" fill="#bacbc7" />
      <rect x="182" y="161" width="9" height="7" rx="2" fill="#425970" />
      <rect x="61" y="157" width="139" height="21" rx="10" fill="#b0a484" />
      <path d="M91 158v19m78-19v19" stroke="#665d49" strokeWidth="5" />
      <rect x="85" y="172" width="90" height="85" rx="28" fill="#e9eee8" />
      <rect x="100" y="183" width="60" height="48" rx="14" fill="#0f1b3b" />
      <image href={logoMark} x="113" y="188" width="34" height="34" />
      <rect x="83" y="245" width="37" height="29" rx="10" fill="#425970" />
      <rect x="140" y="245" width="37" height="29" rx="10" fill="#425970" />
      <rect x="61" y="181" width="22" height="64" rx="11" fill="#c5d3cf" transform="rotate(12 72 185)" />
      <rect x="177" y="181" width="22" height="64" rx="11" fill="#c5d3cf" transform="rotate(-12 188 185)" />
      <path d="M99 172q30 13 60 0" fill="none" stroke="#c87243" strokeWidth="14" strokeLinecap="round" />
      <rect x="63" y="83" width="134" height="93" rx="29" fill="#e9eee8" />
      <rect x="73" y="101" width="114" height="63" rx="22" fill="#0b1827" />
      <ellipse cx="105" cy="129" rx="10" ry="14" fill="#a5fff0" />
      <ellipse cx="155" cy="129" rx="10" ry="14" fill="#a5fff0" />
      <path d="M119 146q11 10 22 0" fill="none" stroke="#4ee2d6" strokeWidth="3" strokeLinecap="round" />
      <path d="M75 72V47" stroke="#bacbc7" strokeWidth="4" />
      <circle cx="75" cy="44" r="5" fill="#4ee2d6" />
      <path d="M83 83V70q0-32 47-32t47 32v13" fill="#b0a484" />
      <path d="M84 72h92v12H84z" fill="#665d49" />
      <rect x="44" y="82" width="172" height="11" rx="5.5" fill="#b0a484" />
    </svg>
  )
}
