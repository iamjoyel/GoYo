import { Component } from 'react'
import YondrStaticAvatar from './YondrStaticAvatar.jsx'

/** Surround the lazy import too: a chunk can fail before the model mounts. */
export default class AvatarFallback extends Component {
  state = { failed: false }
  static getDerivedStateFromError() { return { failed: true } }
  render() {
    return this.state.failed
      ? <div className="ynd-avatar-fallback" role="img" aria-label="Yondr, your GoYo guide"><YondrStaticAvatar /></div>
      : this.props.children
  }
}
