import { StrictMode } from 'react'
import { LazyMotion, MotionConfig, domAnimation } from 'motion/react'
import SmoothScroll from './SmoothScroll.jsx'
import '@fontsource-variable/bricolage-grotesque/opsz.css'
import '@fontsource-variable/inter/index.css'
import '../styles/tokens.css'
import '../styles/index.css'

/**
 * Shell shared by every page entry: fonts, tokens, base styles and Motion.
 * `strict` makes a stray full `motion.*` component throw, so only the lean
 * `m.*` components (and the domAnimation feature set) ever ship. With
 * reducedMotion="user", transforms are dropped for visitors who ask for less
 * motion and only opacity still animates.
 */
export default function Root({ children }) {
  return (
    <StrictMode>
      <LazyMotion features={domAnimation} strict>
        <MotionConfig reducedMotion="user">
          <SmoothScroll />
          {children}
        </MotionConfig>
      </LazyMotion>
    </StrictMode>
  )
}
