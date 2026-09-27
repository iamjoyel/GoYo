import { CheckinOverlays, DemoStage, Layer } from './DemoParts.jsx'
import { slideReset, slideSegments } from './slideSequence.js'
import useDemoLoop from './useDemoLoop.js'

const SEQUENCE = [
  ...slideSegments(1),
  // Fade the finished slider away to reveal the screenshot's own, then put
  // the (now invisible) overlay back at the start: the loop joins unseen.
  ['.demo-slide', { opacity: 0 }, { duration: 0.4, at: 4.2 }],
  ...slideReset(4.65),
  ['.demo-slide', { opacity: 1 }, { duration: 0.01, at: 4.65 }],
  ['.demo-clock', { opacity: 0 }, { duration: 0.01, at: 5.2 }],
]

/** Check-in screen: slide to complete, and the XP it earns. */
export default function CheckinDemo({ alt, playing, sizes }) {
  const scope = useDemoLoop(SEQUENCE, playing)
  return (
    <DemoStage w={680} h={1449} scope={scope}>
      <Layer screen="checkin" alt={alt} sizes={sizes} />
      <CheckinOverlays />
    </DemoStage>
  )
}
