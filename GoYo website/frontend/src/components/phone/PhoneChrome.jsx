import cx from 'classnames'
import {
  House,
  Map,
  HeartHandshake,
  Bookmark,
  CircleUserRound,
  Signal,
  Wifi,
} from 'lucide-react'

const TABS = [
  { id: 'home', label: 'Home', Icon: House },
  { id: 'explore', label: 'Explore', Icon: Map },
  { id: 'connect', label: 'Connect', Icon: HeartHandshake },
  { id: 'saved', label: 'Saved', Icon: Bookmark },
  { id: 'profile', label: 'Profile', Icon: CircleUserRound },
]

export default function PhoneChrome({ activeTab, hideTabs = false, children }) {
  return (
    <div className="ph-screen">
      <div className="ph-punch" aria-hidden="true" />
      <div className="ph-status" aria-hidden="true">
        <span className="ph-time">9:41</span>
        <span className="ph-status-icons">
          <Signal size={11} strokeWidth={2.4} />
          <Wifi size={11} strokeWidth={2.4} />
          <span className="ph-battery">
            <i />
          </span>
        </span>
      </div>
      <div className="ph-body">{children}</div>
      {!hideTabs && (
        <nav className="ph-tabs" aria-hidden="true">
          {TABS.map(({ id, label, Icon }) => (
            <span key={id} className={cx('ph-tab', { active: id === activeTab })}>
              <Icon size={17} strokeWidth={2.2} />
              <small>{label}</small>
            </span>
          ))}
        </nav>
      )}
      <div className="ph-home-bar" aria-hidden="true" />
    </div>
  )
}
