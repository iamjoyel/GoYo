import { Component } from 'react'
import YondrStaticAvatar from './YondrStaticAvatar.jsx'

/** Also catch lazy chunk failures before the 3D model can mount. */
export default class AvatarFallback extends Component {
  state = { failed: false }
  static getDerivedStateFromError() { return { failed: true } }
  render() {
    return this.state.failed ? <YondrStaticAvatar /> : this.props.children
  }
}
