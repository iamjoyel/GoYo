import { Component, useEffect, useRef, useState, useSyncExternalStore } from 'react'
import { Canvas, useFrame, useThree } from '@react-three/fiber'
import { RoundedBox, useTexture } from '@react-three/drei'
import { MathUtils, SRGBColorSpace } from 'three'
import TravellerBackpack from './TravellerBackpack.jsx'
import logoMark from './assets/goyonder-mark.png'
import YondrStaticAvatar from './YondrStaticAvatar.jsx'

// A separate, procedural character. No downloaded model, texture or animation rig.
const C = {
  shell: '#e9eee8', shellShade: '#c5d3cf', navy: '#0f1b3b', joint: '#425970',
  visor: '#0b1827', teal: '#4ee2d6', eye: '#a5fff0', hat: '#b0a484',
  hatBand: '#665d49', orange: '#c87243', sole: '#263a4c', silver: '#bacbc7',
}

const DURATIONS = { hello: 2.7, listen: 3.0, think: 3.1, nod: 2.5 }
const STILL = { name: 'idle', id: 0 }
const { damp, clamp, smoothstep } = MathUtils

function subscribeMotion(callback) {
  const query = window.matchMedia('(prefers-reduced-motion: reduce)')
  query.addEventListener('change', callback)
  return () => query.removeEventListener('change', callback)
}
function subscribeVisibility(callback) {
  document.addEventListener('visibilitychange', callback)
  return () => document.removeEventListener('visibilitychange', callback)
}
const getReducedMotion = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches
const getVisible = () => document.visibilityState !== 'hidden'
const getFalse = () => false
const getTrue = () => true

function Shell({ size, position, color = C.shell, radius = 0.08, rotation, children }) {
  // Drei extrudes the middle by depth - 2 * radius. Build thin plates at a
  // valid depth first, then flatten z so broad face corners stay rounded.
  const safeRadius = Math.max(0.001, Math.min(radius, size[0] / 2 - 0.001, size[1] / 2 - 0.001))
  const geometryDepth = Math.max(size[2], safeRadius * 2 + 0.002)
  return (
    <RoundedBox
      args={[size[0], size[1], geometryDepth]}
      radius={safeRadius}
      smoothness={4}
      scale={[1, 1, size[2] / geometryDepth]}
      position={position}
      rotation={rotation}
    >
      <meshStandardMaterial color={color} roughness={0.48} metalness={0.08} />
      {children}
    </RoundedBox>
  )
}

function Joint({ position, radius = 0.105, color = C.joint }) {
  return (
    <mesh position={position}>
      <sphereGeometry args={[radius, 20, 16]} />
      <meshStandardMaterial color={color} roughness={0.42} metalness={0.28} />
    </mesh>
  )
}

function Arm({ side, shoulder, elbow }) {
  return (
    <group ref={shoulder} position={[side * 0.48, 1.31, 0]} rotation={[0, 0, side * 0.18]}>
      <Joint radius={0.125} />
      <Shell size={[0.19, 0.31, 0.21]} position={[0, -0.2, 0]} radius={0.075} />
      <group ref={elbow} position={[0, -0.36, 0]}>
        <Joint radius={0.095} />
        <Shell size={[0.18, 0.23, 0.2]} position={[0, -0.15, 0]} radius={0.07} />
        <Shell size={[0.21, 0.16, 0.19]} position={[0, -0.32, 0.02]} color={C.joint} radius={0.07} />
        <Joint position={[-side * 0.1, -0.29, 0.065]} radius={0.045} color={C.joint} />
        <Shell size={[0.105, 0.045, 0.025]} position={[0, -0.17, 0.105]} color={C.teal} radius={0.018} />
      </group>
    </group>
  )
}

function Boot({ x }) {
  return (
    <group position={[x, 0, 0]}>
      <Joint position={[0, 0.49, 0]} radius={0.1} />
      <Shell size={[0.2, 0.29, 0.23]} position={[0, 0.32, 0]} radius={0.075} />
      <Shell size={[0.28, 0.22, 0.42]} position={[0, 0.12, 0.075]} color={C.joint} radius={0.085} />
      <Shell size={[0.29, 0.055, 0.43]} position={[0, 0.035, 0.075]} color={C.sole} radius={0.022} />
      <Shell size={[0.15, 0.034, 0.045]} position={[0, 0.17, 0.275]} color={C.shellShade} radius={0.014} />
    </group>
  )
}

function Head({ neck, eyes, eyebrows, mouth }) {
  return (
    // Rotate about the neck, not the center of the skull: the head has weight.
    <group ref={neck} position={[0, 1.57, 0]}>
      <Joint position={[0, 0, 0]} radius={0.15} color={C.joint} />
      <group position={[0, 0.4, 0]}>
        <Shell size={[1.03, 0.78, 0.76]} radius={0.22} />
        <Shell size={[0.89, 0.57, 0.09]} position={[0, -0.01, 0.369]} color={C.visor} radius={0.17} />
        <group ref={eyes} position={[0, 0.03, 0.423]}>
          {[-1, 1].map((side) => (
            <group key={side} position={[side * 0.205, 0, 0]}>
              <mesh scale={[0.79, 1.1, 0.26]}>
                <sphereGeometry args={[0.102, 24, 20]} />
                <meshStandardMaterial color={C.eye} emissive={C.teal} emissiveIntensity={1.2} roughness={0.25} />
              </mesh>
              <mesh position={[-0.023, 0.033, 0.022]} scale={[1, 1.1, 0.4]}>
                <sphereGeometry args={[0.022, 12, 10]} />
                <meshBasicMaterial color="#ffffff" />
              </mesh>
            </group>
          ))}
        </group>
        <group ref={eyebrows} position={[0, 0.19, 0.42]}>
          {[-1, 1].map((side) => (
            <mesh key={side} position={[side * 0.205, 0, 0]} rotation={[0, 0, Math.PI / 2 - side * 0.1]}>
              <capsuleGeometry args={[0.012, 0.065, 4, 8]} />
              <meshBasicMaterial color={C.teal} transparent opacity={0.38} />
            </mesh>
          ))}
        </group>
        <group ref={mouth} position={[0, -0.095, 0.426]}>
          <mesh rotation={[0, 0, Math.PI]} scale={[1, 0.65, 1]}>
            <torusGeometry args={[0.088, 0.012, 8, 24, Math.PI]} />
            <meshStandardMaterial color={C.eye} emissive={C.teal} emissiveIntensity={0.9} />
          </mesh>
        </group>
        {[-1, 1].map((side) => (
          <group key={side} position={[side * 0.515, 0, -0.005]} rotation={[0, 0, Math.PI / 2]}>
            <mesh>
              <cylinderGeometry args={[0.135, 0.135, 0.09, 32]} />
              <meshStandardMaterial color={C.joint} roughness={0.4} metalness={0.35} />
            </mesh>
            <mesh>
              <cylinderGeometry args={[0.075, 0.075, 0.105, 24]} />
              <meshStandardMaterial color={C.teal} roughness={0.35} metalness={0.2} />
            </mesh>
          </group>
        ))}
        <group position={[-0.45, 0.32, -0.04]} rotation={[0, 0, 0.25]}>
          <mesh position={[0, 0.18, 0]}>
            <cylinderGeometry args={[0.014, 0.018, 0.36, 10]} />
            <meshStandardMaterial color={C.silver} roughness={0.3} metalness={0.65} />
          </mesh>
          <Joint position={[0, 0.37, 0]} radius={0.043} color={C.teal} />
        </group>
        <group position={[0.035, 0.405, -0.025]} rotation={[0.02, 0, -0.055]}>
          <mesh scale={[1, 1, 0.86]}>
            <cylinderGeometry args={[0.68, 0.7, 0.065, 48]} />
            <meshStandardMaterial color={C.hat} roughness={0.95} />
          </mesh>
          <mesh position={[0, 0.13, -0.015]} scale={[1, 0.65, 0.9]}>
            <sphereGeometry args={[0.44, 40, 24, 0, Math.PI * 2, 0, Math.PI / 2]} />
            <meshStandardMaterial color={C.hat} roughness={0.95} />
          </mesh>
          <mesh position={[0, 0.085, -0.015]} scale={[1, 1, 0.9]}>
            <cylinderGeometry args={[0.44, 0.445, 0.12, 40]} />
            <meshStandardMaterial color={C.hatBand} roughness={0.85} />
          </mesh>
          <group position={[0.13, 0.09, 0.375]} rotation={[Math.PI / 2, 0, 0.2]}>
            <mesh>
              <cylinderGeometry args={[0.069, 0.069, 0.025, 24]} />
              <meshStandardMaterial color={C.silver} roughness={0.36} metalness={0.6} />
            </mesh>
            <mesh position={[0, -0.017, 0]}>
              <cylinderGeometry args={[0.048, 0.048, 0.014, 24]} />
              <meshStandardMaterial color={C.navy} roughness={0.5} />
            </mesh>
            <mesh position={[0, -0.028, 0]} rotation={[0, 0.2, 0]}>
              <coneGeometry args={[0.019, 0.065, 3]} />
              <meshBasicMaterial color={C.teal} />
            </mesh>
          </group>
        </group>
      </group>
    </group>
  )
}

function BrandBadge() {
  // Use the actual GoYonder pin-and-sparkle artwork, not a substitute symbol.
  const texture = useTexture(logoMark, loaded => { loaded.colorSpace = SRGBColorSpace })
  return <mesh position={[0, 1.1, 0.325]}>
    <planeGeometry args={[0.34, 0.34]} />
    <meshBasicMaterial map={texture} transparent toneMapped={false} depthWrite={false} />
  </mesh>
}

function Robot({ motion, still, pointer, view }) {
  const turn = useRef()
  const body = useRef()
  const neck = useRef()
  const left = useRef()
  const right = useRef()
  const leftElbow = useRef()
  const rightElbow = useRef()
  const eyes = useRef()
  const eyebrows = useRef()
  const mouth = useRef()
  const animation = useRef({ key: '', age: 0, idle: 0 })
  const invalidate = useThree((state) => state.invalidate)

  useEffect(() => { invalidate() }, [motion.name, motion.id, still, view, invalidate])

  useFrame((_, frameDelta) => {
    const dt = Math.min(frameDelta, 0.05)
    const s = animation.current
    const key = `${motion.name}:${motion.id}`
    if (key !== s.key) {
      s.key = key
      s.age = 0
    }
    if (!still) {
      s.age += dt
      s.idle += dt
    }
    const duration = DURATIONS[motion.name] || 0
    const elapsed = still ? duration * 0.4 : s.age
    const progress = duration ? clamp(elapsed / duration, 0, 1) : 1
    // Soft attack and release avoid a snap when the gesture ends or is replaced.
    const envelope = duration ? smoothstep(progress, 0, 0.16) * (1 - smoothstep(progress, 0.72, 1)) : 0
    const t = s.idle
    const gazeX = still ? 0 : pointer.current.y * 0.18
    const gazeY = still ? 0 : pointer.current.x * 0.36
    // Keep the resting guide alive even when nobody is moving the pointer.
    // The small look-around fades out while a conversation gesture plays.
    const idleWeight = still ? 0 : 1 - envelope
    let hx = gazeX + Math.sin(t * 0.7) * 0.025 * idleWeight
    let hy = gazeY + Math.sin(t * 0.5) * 0.065 * idleWeight
    let hz = Math.sin(t * 0.6) * 0.025 * idleWeight
    let lz = -0.17, rz = 0.17, lx = 0, rx = 0, le = -0.08, re = -0.08
    let lean = 0, lift = 0, eyeY = 1, mouthScale = 1

    if (motion.name === 'hello') {
      hz += 0.12 * envelope
      hy += -0.12 * envelope
      lz -= (2.02 + (still ? 0.05 : Math.sin(elapsed * 11) * 0.2)) * envelope
      lx = -0.18 * envelope
      le = -0.18 - envelope * 0.2
      mouthScale = 1 + envelope * 0.12
    } else if (motion.name === 'listen') {
      hx += 0.1 * envelope
      hy += (still ? 0.12 : Math.sin(elapsed * 2.0) * 0.19) * envelope
      hz -= 0.2 * envelope
      lean = 0.055 * envelope
      eyeY = 1 + 0.12 * envelope
      rz += 0.13 * envelope
    } else if (motion.name === 'think') {
      hx -= 0.18 * envelope
      hy -= 0.23 * envelope
      hz += 0.15 * envelope
      // Lift forward, then fold the forearm upward in front of the chest.
      // Keeping shoulder roll small avoids sweeping the hand through the body.
      rz -= 0.47 * envelope
      rx = -1.4 * envelope
      re = -0.08 - 1.62 * envelope
      eyeY = 1 - 0.18 * envelope
      mouthScale = 1 - 0.32 * envelope
    } else if (motion.name === 'nod') {
      // Exactly two broad head nods during the middle of the gesture.
      const nodPhase = clamp((progress - 0.12) / 0.7, 0, 1)
      hx += (still ? 0.19 : Math.sin(nodPhase * Math.PI * 4) * 0.23) * envelope
      hz -= 0.055 * envelope
      lift = (still ? 0 : Math.sin(nodPhase * Math.PI * 2) ** 2 * 0.035) * envelope
      eyeY = 1 - 0.4 * envelope
      mouthScale = 1 + 0.25 * envelope
      lz -= 0.13 * envelope
      rz += 0.13 * envelope
    }
    // Deterministic, sparse blinking. Paused/reduced-motion remains eyes open.
    const blinkPhase = t % 4.8
    const blink = !still && blinkPhase > 4.6 ? 1 - Math.sin(((blinkPhase - 4.6) / 0.2) * Math.PI) * 0.91 : 1
    const ease = (from, to, speed = 9) => still ? to : damp(from, to, speed, dt)
    turn.current.rotation.y = ease(turn.current.rotation.y, view === 'back' ? -2.5 : -0.34, 7)
    neck.current.rotation.set(ease(neck.current.rotation.x, hx), ease(neck.current.rotation.y, hy), ease(neck.current.rotation.z, hz))
    left.current.rotation.set(ease(left.current.rotation.x, lx), 0, ease(left.current.rotation.z, lz))
    right.current.rotation.set(ease(right.current.rotation.x, rx), 0, ease(right.current.rotation.z, rz))
    leftElbow.current.rotation.x = ease(leftElbow.current.rotation.x, le)
    rightElbow.current.rotation.x = ease(rightElbow.current.rotation.x, re)
    body.current.position.y = ease(body.current.position.y, (still ? 0 : Math.sin(t * 1.65) * 0.013) + lift, 5)
    body.current.rotation.x = ease(body.current.rotation.x, lean)
    eyes.current.scale.y = eyeY * blink
    eyebrows.current.rotation.z = hz * -0.4
    mouth.current.scale.set(mouthScale, mouthScale, 1)
  })

  return (
    <group ref={turn} position={[0, -1.38, 0]} rotation={[0, -0.34, 0]}>
      {[0.66, 0.53, 0.38].map((radius, index) => (
        <mesh key={radius} position={[0, 0.006 + index * 0.001, 0.015]} rotation={[-Math.PI / 2, 0, 0]} scale={[1, 0.7, 1]}>
          <circleGeometry args={[radius, 48]} />
          <meshBasicMaterial color={C.navy} transparent opacity={0.025 + index * 0.014} depthWrite={false} />
        </mesh>
      ))}
      <Boot x={-0.22} />
      <Boot x={0.22} />
      <group ref={body}>
        <TravellerBackpack />
        <Shell size={[0.77, 0.93, 0.54]} position={[0, 1.0, 0]} radius={0.23} />
        <Shell size={[0.59, 0.53, 0.085]} position={[0, 1.08, 0.273]} color={C.navy} radius={0.14} />
        {[-1, 1].map((side) => (
          <Shell key={side} size={[0.073, 0.6, 0.065]} position={[side * 0.285, 1.13, 0.25]} rotation={[0, 0, side * 0.12]} color={C.joint} radius={0.028} />
        ))}
        <BrandBadge />
        <Shell size={[0.13, 0.022, 0.022]} position={[0, 0.9, 0.329]} color={C.shellShade} radius={0.009} />
        <mesh position={[0, 1.5, 0.018]} rotation={[Math.PI / 2, 0, 0]}>
          <torusGeometry args={[0.23, 0.085, 14, 32]} />
          <meshStandardMaterial color={C.orange} roughness={0.9} />
        </mesh>
        <Shell size={[0.16, 0.3, 0.085]} position={[0.22, 1.33, 0.292]} rotation={[0, 0, -0.25]} color={C.orange} radius={0.035} />
        <Joint position={[0.18, 1.48, 0.28]} radius={0.085} color={C.orange} />
        <Arm side={-1} shoulder={left} elbow={leftElbow} />
        <Arm side={1} shoulder={right} elbow={rightElbow} />
        <Head neck={neck} eyes={eyes} eyebrows={eyebrows} mouth={mouth} />
      </group>
    </group>
  )
}

class AvatarBoundary extends Component {
  state = { failed: false }
  static getDerivedStateFromError() { return { failed: true } }
  render() { return this.state.failed ? <YondrStaticAvatar /> : this.props.children }
}

function ContextGuard({ onLost }) {
  const canvas = useThree((state) => state.gl.domElement)
  useEffect(() => {
    const handleLoss = (event) => {
      event.preventDefault()
      onLost(true)
    }
    canvas.addEventListener('webglcontextlost', handleLoss)
    return () => canvas.removeEventListener('webglcontextlost', handleLoss)
  }, [canvas, onLost])
  return null
}

/**
 * `motion`: { name: 'hello' | 'listen' | 'think' | 'nod' | 'idle', id: number }
 * Increment id to replay a gesture. All four ease back to idle automatically.
 * Static rendering honors OS reduced motion, explicit pause and background tabs.
 */
export default function YondrAvatar({ motion = STILL, paused = false, className = '', view = 'front', trackPointer = 'stage' }) {
  const reduced = useSyncExternalStore(subscribeMotion, getReducedMotion, getFalse)
  const visible = useSyncExternalStore(subscribeVisibility, getVisible, getTrue)
  const [contextLost, setContextLost] = useState(false)
  const pointer = useRef({ x: 0, y: 0 })
  const still = paused || reduced || !visible

  useEffect(() => {
    if (trackPointer !== 'page' || still || contextLost) return
    const reset = () => { pointer.current = { x: 0, y: 0 } }
    const follow = (event) => {
      if (event.pointerType === 'touch') return
      pointer.current = {
        x: clamp((event.clientX / window.innerWidth) * 2 - 1, -1, 1),
        y: clamp((event.clientY / window.innerHeight) * 2 - 1, -1, 1),
      }
    }
    const leave = (event) => { if (!event.relatedTarget) reset() }
    // Listen on the page so the transparent launcher can keep its drag handling.
    window.addEventListener('pointermove', follow, { passive: true })
    window.addEventListener('pointerout', leave, { passive: true })
    window.addEventListener('blur', reset)
    return () => {
      window.removeEventListener('pointermove', follow)
      window.removeEventListener('pointerout', leave)
      window.removeEventListener('blur', reset)
      reset()
    }
  }, [trackPointer, still, contextLost])

  return (
    <div
      className={`yondr-avatar ${className}`.trim()}
      role="img"
      aria-label="Yondr, GoYo’s friendly explorer robot"
      style={{ width: '100%', height: '100%', minHeight: 0 }}
      onPointerMove={(event) => {
        if (trackPointer !== 'stage' || still || event.pointerType === 'touch') return
        const rect = event.currentTarget.getBoundingClientRect()
        pointer.current = {
          x: clamp(((event.clientX - rect.left) / rect.width) * 2 - 1, -1, 1),
          y: clamp(((event.clientY - rect.top) / rect.height) * 2 - 1, -1, 1),
        }
      }}
      onPointerLeave={() => { if (trackPointer === 'stage') pointer.current = { x: 0, y: 0 } }}
    >
      <AvatarBoundary>
        {contextLost ? <YondrStaticAvatar /> : <Canvas
          fallback={<YondrStaticAvatar />}
          frameloop={still ? 'demand' : 'always'}
          dpr={[1, 1.75]}
          camera={{ position: [0, 0.12, 6.6], fov: 31, near: 0.1, far: 30 }}
          gl={{ antialias: true, alpha: true, powerPreference: 'low-power' }}
          onCreated={({ gl }) => { gl.outputColorSpace = SRGBColorSpace }}
          style={{ width: '100%', height: '100%', pointerEvents: 'none' }}
        >
          <hemisphereLight args={['#effffa', '#bec9d4', 2.3]} />
          <directionalLight position={[-3, 5, 4]} intensity={3.0} color="#fff9e9" />
          <directionalLight position={[4, 1, -3]} intensity={2.1} color="#b1e9e2" />
          <directionalLight position={[0, -1, 5]} intensity={0.5} color="#c9dfff" />
          <Robot motion={motion} still={still} pointer={pointer} view={view} />
          <ContextGuard onLost={setContextLost} />
        </Canvas>}
      </AvatarBoundary>
    </div>
  )
}
