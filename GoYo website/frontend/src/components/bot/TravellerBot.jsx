import { useEffect, useRef, useState } from 'react'
import { Canvas, useFrame } from '@react-three/fiber'
import { RoundedBox } from '@react-three/drei'
import * as THREE from 'three'
import usePrefersReducedMotion from '../../hooks/usePrefersReducedMotion.js'

// Palette matched to the reference figure: cream shell, steel-blue joints,
// leather browns, denim pack, orange/blue scarf, silver hardware.
const CREAM = '#e7e0cf'
const CREAM_DARK = '#d6cdb8'
const BLUE = '#4e6fa3'
const BLUE_DARK = '#3c5480'
const BOOT = '#7b4f2e'
const HAT = '#8a7351'
const LEATHER = '#5e3a20'
const DENIM = '#3d4e6e'
const DENIM_DARK = '#31405c'
const BEDROLL = '#c9bc97'
const SCARF = '#e0762f'
const SCARF_BLUE = '#3f6096'
const WOOD = '#8a5a33'
const VISOR = '#0e1520'
const GLOW = '#5bd8f0'
const GOLD = '#d9a441'
const SILVER = '#aab2bd'
const DARKMETAL = '#3a3f49'

const DURATION = { wave: 1.6, nod: 0.9, hop: 0.7, spin: 0.9, shrug: 1.4 }
const AMBIENT = ['hop', 'wave', 'spin']
// Slight three-quarter stance so the backpack, bedroll and pole all read.
const BASE_YAW = -0.3
// Arms hang slightly OUTWARD: negative z-rotation for the -x arm, positive for +x.
const ARM_REST = 0.26

const { damp, clamp } = THREE.MathUtils

function Leg({ x }) {
  return (
    <group position={[x, 0, 0]}>
      {/* boot */}
      <RoundedBox args={[0.22, 0.16, 0.36]} radius={0.055} position={[0, 0.08, 0.05]}>
        <meshStandardMaterial color={BOOT} roughness={0.7} />
      </RoundedBox>
      <mesh position={[0, 0.18, 0]}>
        <cylinderGeometry args={[0.115, 0.12, 0.06, 12]} />
        <meshStandardMaterial color={LEATHER} roughness={0.75} />
      </mesh>
      {/* shin — knee — thigh */}
      <mesh position={[0, 0.24, 0]}>
        <cylinderGeometry args={[0.085, 0.09, 0.12, 12]} />
        <meshStandardMaterial color={CREAM} roughness={0.6} />
      </mesh>
      <mesh position={[0, 0.31, 0]}>
        <sphereGeometry args={[0.085, 12, 12]} />
        <meshStandardMaterial color={BLUE} roughness={0.5} metalness={0.25} />
      </mesh>
      <mesh position={[0, 0.38, 0]}>
        <cylinderGeometry args={[0.1, 0.09, 0.14, 12]} />
        <meshStandardMaterial color={CREAM} roughness={0.6} />
      </mesh>
    </group>
  )
}

function Arm({ side, armRef, holdingStick = false }) {
  // side: -1 = free arm (viewer's left), +1 = pole arm (viewer's right)
  return (
    <group ref={armRef} position={[side * 0.56, 1.24, 0]} rotation={[0, 0, side * ARM_REST]}>
      <mesh>
        <sphereGeometry args={[0.115, 12, 12]} />
        <meshStandardMaterial color={BLUE} roughness={0.5} metalness={0.25} />
      </mesh>
      <mesh position={[0, -0.26, 0]}>
        <capsuleGeometry args={[0.085, 0.3, 6, 12]} />
        <meshStandardMaterial color={CREAM} roughness={0.6} />
      </mesh>
      {/* blue glove */}
      <mesh position={[0, -0.52, 0]}>
        <sphereGeometry args={[0.105, 12, 12]} />
        <meshStandardMaterial color={BLUE_DARK} roughness={0.5} metalness={0.25} />
      </mesh>
      {!holdingStick && (
        <group position={[0, -0.36, 0.09]}>
          {/* wrist screen on the free arm */}
          <RoundedBox args={[0.12, 0.15, 0.05]} radius={0.02}>
            <meshStandardMaterial color={DARKMETAL} roughness={0.4} metalness={0.4} />
          </RoundedBox>
          <RoundedBox args={[0.07, 0.09, 0.02]} radius={0.01} position={[0, 0, 0.025]}>
            <meshStandardMaterial color={GLOW} emissive={GLOW} emissiveIntensity={1.2} />
          </RoundedBox>
        </group>
      )}
      {holdingStick && (
        // Counter-rotate so the pole stands vertical while the arm rests outward.
        <group position={[0, -0.52, 0.04]} rotation={[0, 0, -side * ARM_REST]}>
          <mesh position={[0, -0.22, 0]}>
            <cylinderGeometry args={[0.034, 0.046, 0.95, 10]} />
            <meshStandardMaterial color={WOOD} roughness={0.8} />
          </mesh>
          {/* branch nubs */}
          <mesh position={[0.035, -0.1, 0.01]}>
            <sphereGeometry args={[0.05, 10, 10]} />
            <meshStandardMaterial color={WOOD} roughness={0.85} />
          </mesh>
          <mesh position={[-0.03, -0.42, -0.01]}>
            <sphereGeometry args={[0.042, 10, 10]} />
            <meshStandardMaterial color={WOOD} roughness={0.85} />
          </mesh>
          {/* compass set into the top knob */}
          <mesh position={[0, 0.27, 0]}>
            <sphereGeometry args={[0.075, 12, 12]} />
            <meshStandardMaterial color={WOOD} roughness={0.8} />
          </mesh>
          <mesh position={[0, 0.31, 0.02]} rotation={[Math.PI / 2 - 0.3, 0, 0]}>
            <cylinderGeometry args={[0.06, 0.06, 0.035, 16]} />
            <meshStandardMaterial color={GOLD} roughness={0.35} metalness={0.5} />
          </mesh>
          <mesh position={[0, 0.32, 0.035]} rotation={[Math.PI / 2 - 0.3, 0, 0]}>
            <cylinderGeometry args={[0.04, 0.04, 0.02, 12]} />
            <meshStandardMaterial color={CREAM} roughness={0.4} />
          </mesh>
        </group>
      )}
    </group>
  )
}

function Backpack() {
  return (
    <group position={[0, 1.0, -0.54]}>
      <RoundedBox args={[0.84, 0.85, 0.34]} radius={0.1}>
        <meshStandardMaterial color={DENIM} roughness={0.8} />
      </RoundedBox>
      {/* top flap */}
      <RoundedBox args={[0.86, 0.28, 0.36]} radius={0.09} position={[0, 0.34, 0]}>
        <meshStandardMaterial color={DENIM_DARK} roughness={0.8} />
      </RoundedBox>
      {/* outer pocket */}
      <RoundedBox args={[0.42, 0.3, 0.1]} radius={0.05} position={[0, -0.2, -0.19]}>
        <meshStandardMaterial color={DENIM_DARK} roughness={0.8} />
      </RoundedBox>
      {/* EXPLORE earth patch */}
      <mesh position={[0, 0.1, -0.19]} rotation={[0, Math.PI, 0]}>
        <circleGeometry args={[0.11, 20]} />
        <meshStandardMaterial color="#2f7fd4" roughness={0.6} />
      </mesh>
      <mesh position={[-0.02, 0.12, -0.2]} rotation={[0, Math.PI, 0]} scale={[1, 0.7, 0.4]}>
        <sphereGeometry args={[0.06, 10, 10]} />
        <meshStandardMaterial color="#3fae5c" roughness={0.6} />
      </mesh>
      {/* bedrolls above and below — wide enough to peek past the shoulders */}
      <mesh position={[0, 0.64, 0]} rotation={[0, 0, Math.PI / 2]}>
        <capsuleGeometry args={[0.14, 0.85, 6, 12]} />
        <meshStandardMaterial color={BEDROLL} roughness={0.85} />
      </mesh>
      <mesh position={[0, -0.55, 0]} rotation={[0, 0, Math.PI / 2]}>
        <capsuleGeometry args={[0.12, 0.72, 6, 12]} />
        <meshStandardMaterial color={BEDROLL} roughness={0.85} />
      </mesh>
      {/* roll straps */}
      {[
        [-0.2, 0.64, 0.15],
        [0.22, 0.64, 0.15],
        [0.16, -0.55, 0.13],
      ].map(([x, y, r], i) => (
        <mesh key={i} position={[x, y, 0]} rotation={[0, 0, Math.PI / 2]}>
          <cylinderGeometry args={[r, r, 0.05, 12]} />
          <meshStandardMaterial color={LEATHER} roughness={0.75} />
        </mesh>
      ))}
    </group>
  )
}

function Head({ headRef, eyeL, eyeR }) {
  return (
    <group ref={headRef} position={[0, 1.98, 0]}>
      {/* boxy helmet head like the reference */}
      <RoundedBox args={[0.78, 0.6, 0.6]} radius={0.16}>
        <meshStandardMaterial color={CREAM} roughness={0.55} />
      </RoundedBox>
      {/* screen face */}
      <RoundedBox args={[0.6, 0.42, 0.08]} radius={0.09} position={[0, 0.0, 0.29]}>
        <meshStandardMaterial color={VISOR} roughness={0.3} metalness={0.4} />
      </RoundedBox>
      {/* big oval pixel eyes */}
      <mesh ref={eyeL} position={[-0.15, 0.05, 0.335]} scale={[1, 1.25, 0.45]}>
        <sphereGeometry args={[0.095, 14, 14]} />
        <meshStandardMaterial color={GLOW} emissive={GLOW} emissiveIntensity={2.4} />
      </mesh>
      <mesh ref={eyeR} position={[0.15, 0.05, 0.335]} scale={[1, 1.25, 0.45]}>
        <sphereGeometry args={[0.095, 14, 14]} />
        <meshStandardMaterial color={GLOW} emissive={GLOW} emissiveIntensity={2.4} />
      </mesh>
      {/* small pixel smile */}
      <mesh position={[0, -0.09, 0.335]} rotation={[0, 0, Math.PI * 1.5 - 1.0]}>
        <torusGeometry args={[0.1, 0.02, 8, 20, 2.0]} />
        <meshStandardMaterial color={GLOW} emissive={GLOW} emissiveIntensity={2} />
      </mesh>
      {/* ear discs with dark centres */}
      {[-1, 1].map((s) => (
        <group key={s} position={[s * 0.4, 0.0, 0]} rotation={[0, 0, Math.PI / 2]}>
          <mesh>
            <cylinderGeometry args={[0.135, 0.135, 0.09, 16]} />
            <meshStandardMaterial color={BLUE} roughness={0.5} metalness={0.25} />
          </mesh>
          <mesh>
            <cylinderGeometry args={[0.055, 0.055, 0.11, 12]} />
            <meshStandardMaterial color={BLUE_DARK} roughness={0.4} metalness={0.3} />
          </mesh>
        </group>
      ))}
      {/* silver antenna — viewer's left, like the reference */}
      <group position={[-0.42, 0.3, 0]} rotation={[0, 0, 0.55]}>
        <mesh position={[0, 0.17, 0]}>
          <cylinderGeometry args={[0.016, 0.016, 0.34, 8]} />
          <meshStandardMaterial color={SILVER} roughness={0.3} metalness={0.6} />
        </mesh>
        <mesh position={[0, 0.36, 0]}>
          <sphereGeometry args={[0.035, 10, 10]} />
          <meshStandardMaterial color={SILVER} roughness={0.3} metalness={0.6} />
        </mesh>
      </group>
      {/* explorer hat with compass on the band */}
      <group position={[0, 0.34, 0]} rotation={[-0.06, 0, 0.04]}>
        <mesh>
          <cylinderGeometry args={[0.66, 0.7, 0.05, 24]} />
          <meshStandardMaterial color={HAT} roughness={0.8} />
        </mesh>
        <mesh position={[0, 0.16, 0]} scale={[1, 0.78, 1]}>
          <sphereGeometry args={[0.42, 20, 16, 0, Math.PI * 2, 0, Math.PI / 2]} />
          <meshStandardMaterial color={HAT} roughness={0.8} />
        </mesh>
        <mesh position={[0, 0.08, 0]}>
          <cylinderGeometry args={[0.425, 0.435, 0.11, 24]} />
          <meshStandardMaterial color={LEATHER} roughness={0.7} />
        </mesh>
        <mesh position={[0, 0.1, 0.41]} rotation={[Math.PI / 2 - 0.25, 0, 0]}>
          <cylinderGeometry args={[0.08, 0.08, 0.035, 16]} />
          <meshStandardMaterial color={GOLD} roughness={0.35} metalness={0.5} />
        </mesh>
        <mesh position={[0, 0.11, 0.425]} rotation={[Math.PI / 2 - 0.25, 0, 0]}>
          <cylinderGeometry args={[0.055, 0.055, 0.025, 12]} />
          <meshStandardMaterial color={CREAM} roughness={0.4} />
        </mesh>
      </group>
    </group>
  )
}

function BotModel({ gestureRef, reduced, active = true, onRest }) {
  const bob = useRef()
  const torso = useRef()
  const head = useRef()
  const armL = useRef()
  const armR = useRef()
  const eyeL = useRef()
  const eyeR = useRef()
  const shadow = useRef()
  const pointer = useRef({ x: 0, y: 0 })
  const anim = useRef({
    action: null,
    start: 0,
    lastId: 0,
    nextBlink: 2.5,
    blinkUntil: 0,
    nextAmbient: 5,
    lastT: 0,
    restSince: 0,
    resting: false,
  })

  useEffect(() => {
    const onMove = (e) => {
      pointer.current.x = (e.clientX / window.innerWidth) * 2 - 1
      pointer.current.y = (e.clientY / window.innerHeight) * 2 - 1
    }
    window.addEventListener('pointermove', onMove, { passive: true })
    return () => window.removeEventListener('pointermove', onMove)
  }, [])

  useFrame(({ clock }, dt) => {
    const t = clock.elapsedTime
    const s = anim.current
    if (!bob.current) return

    // r3f restarts its clock at 0 whenever the frame loop changes mode (the
    // chat opening or closing). Shift the stored timers with it, so blinks and
    // gestures carry on where they left off instead of waiting out the old time.
    if (t < s.lastT) {
      const shift = s.lastT - t
      s.start -= shift
      s.nextBlink -= shift
      s.blinkUntil -= shift
      s.nextAmbient -= shift
      if (s.restSince) s.restSince -= shift
    }
    s.lastT = t

    const req = gestureRef.current
    if (req && req.id !== s.lastId) {
      s.lastId = req.id
      s.action = req.name
      s.start = t
    }

    if (active && !reduced && !s.action && t > s.nextAmbient) {
      s.action = AMBIENT[Math.floor(Math.random() * AMBIENT.length)]
      s.start = t
    }

    let e = s.action ? t - s.start : 0
    if (s.action && e > (DURATION[s.action] || 1)) {
      s.action = null
      s.nextAmbient = t + 6 + Math.random() * 6
      e = 0
    }
    const a = s.action

    // Hop lifts the whole figure; idle is a gentle torso breath.
    let hopY = 0
    let squash = 1
    if (a === 'hop') {
      const p = Math.sin((Math.PI * e) / DURATION.hop)
      hopY = p * 0.42
      squash = 1 + p * 0.07
    }
    bob.current.position.y = hopY
    bob.current.scale.set(2 - squash, squash, 2 - squash)
    if (torso.current) {
      torso.current.position.y = reduced ? 0 : Math.sin(t * 2) * 0.025
    }

    if (a === 'spin') {
      const p = Math.min(1, e / DURATION.spin)
      const eased = 1 - Math.pow(1 - p, 3)
      bob.current.rotation.y = BASE_YAW + eased * Math.PI * 2
    } else {
      // Normalize into the turn nearest BASE_YAW so post-spin unwinding is short.
      const cur =
        bob.current.rotation.y -
        Math.round((bob.current.rotation.y - BASE_YAW) / (Math.PI * 2)) * Math.PI * 2
      bob.current.rotation.y = damp(cur, BASE_YAW, 8, dt)
    }

    // Head follows the mouse (paused mid-spin)
    if (head.current) {
      const px = reduced ? 0 : clamp(pointer.current.x, -1, 1)
      const py = reduced ? 0 : clamp(pointer.current.y, -1, 1)
      let hx = py * 0.3
      let hy = a === 'spin' ? 0 : px * 0.55
      let hz = 0
      if (a === 'nod') hx += Math.sin(e * 7) * 0.3
      if (a === 'shrug') hz = Math.sin(Math.min(e / 0.3, 1) * Math.PI * 0.5) * 0.18
      head.current.rotation.x = damp(head.current.rotation.x, hx, 10, dt)
      head.current.rotation.y = damp(head.current.rotation.y, hy, 10, dt)
      head.current.rotation.z = damp(head.current.rotation.z, hz, 8, dt)
    }

    // Free (-x) arm gestures OUTWARD (negative z-rotation); pole arm stays planted.
    let lTarget = -ARM_REST
    const rTarget = ARM_REST
    if (a === 'wave') lTarget = -2.4 + Math.sin(e * 11) * 0.35
    if (a === 'shrug') {
      const p = Math.sin(Math.min(e / 0.35, 1) * Math.PI * 0.5)
      lTarget = -ARM_REST - p * 1.55
    }
    if (armL.current) armL.current.rotation.z = damp(armL.current.rotation.z, lTarget, 10, dt)
    if (armR.current) armR.current.rotation.z = damp(armR.current.rotation.z, rTarget, 10, dt)

    // Blink (none start once the chat has closed, so it settles eyes open)
    if (active && t > s.nextBlink) {
      s.blinkUntil = t + 0.14
      s.nextBlink = t + 2.4 + Math.random() * 2.8
    }
    const eyeScale = t < s.blinkUntil ? 0.12 : 1
    if (eyeL.current) eyeL.current.scale.y = 1.25 * eyeScale
    if (eyeR.current) eyeR.current.scale.y = 1.25 * eyeScale

    // Ground shadow shrinks as the bot hops
    if (shadow.current) {
      const k = 1 - hopY * 0.45
      shadow.current.scale.set(k, k, 1)
      shadow.current.material.opacity = 0.22 - hopY * 0.25
    }

    // Closed, the bot finishes its gesture and blink and eases back to rest;
    // a moment after that it reports in, and the frame loop can stop on a
    // resting pose rather than freezing mid-wave.
    if (active) {
      s.restSince = 0
      if (s.resting) {
        s.resting = false
        onRest?.(false)
      }
    } else if (!s.action && t >= s.blinkUntil && !s.resting) {
      if (!s.restSince) s.restSince = t
      else if (t - s.restSince > 0.6) {
        s.resting = true
        onRest?.(true)
      }
    }
  })

  return (
    <group position={[0, -1.28, 0]}>
      {/* soft contact shadow — reads on dark and light sections alike */}
      <mesh ref={shadow} position={[0, 0.005, 0.05]} rotation={[-Math.PI / 2, 0, 0]}>
        <circleGeometry args={[0.62, 32]} />
        <meshBasicMaterial color="#0a0f18" transparent opacity={0.22} depthWrite={false} />
      </mesh>

      <group ref={bob}>
        <Leg x={-0.21} />
        <Leg x={0.21} />

        <group ref={torso}>
          {/* body */}
          <mesh position={[0, 0.88, 0]}>
            <capsuleGeometry args={[0.42, 0.5, 8, 20]} />
            <meshStandardMaterial color={CREAM} roughness={0.6} />
          </mesh>
          {/* belly plate */}
          <mesh position={[0, 0.76, 0.3]} scale={[1, 1.15, 0.5]}>
            <sphereGeometry args={[0.26, 16, 16]} />
            <meshStandardMaterial color={CREAM_DARK} roughness={0.65} />
          </mesh>
          {/* chest CHAT screen */}
          <RoundedBox args={[0.34, 0.28, 0.06]} radius={0.04} position={[0, 1.06, 0.38]} rotation={[-0.12, 0, 0]}>
            <meshStandardMaterial color={VISOR} roughness={0.3} metalness={0.4} />
          </RoundedBox>
          <RoundedBox args={[0.15, 0.1, 0.02]} radius={0.03} position={[-0.03, 1.09, 0.42]} rotation={[-0.12, 0, 0]}>
            <meshStandardMaterial color={GLOW} emissive={GLOW} emissiveIntensity={1.6} />
          </RoundedBox>
          <RoundedBox args={[0.09, 0.06, 0.02]} radius={0.02} position={[0.06, 1.02, 0.42]} rotation={[-0.12, 0, 0]}>
            <meshStandardMaterial color="#2f9fb8" emissive="#2f9fb8" emissiveIntensity={1.2} />
          </RoundedBox>
          {/* harness: shoulder straps + chest strap + buckle */}
          {[-1, 1].map((sSide) => (
            <mesh key={sSide} position={[sSide * 0.24, 1.1, 0.02]} rotation={[0.12, 0, sSide * -0.1]}>
              <boxGeometry args={[0.09, 0.66, 0.06]} />
              <meshStandardMaterial color={LEATHER} roughness={0.75} />
            </mesh>
          ))}
          <mesh position={[0, 0.94, 0.33]} rotation={[-0.1, 0, 0]}>
            <boxGeometry args={[0.62, 0.08, 0.05]} />
            <meshStandardMaterial color={LEATHER} roughness={0.75} />
          </mesh>
          <RoundedBox args={[0.09, 0.09, 0.03]} radius={0.015} position={[0.13, 0.94, 0.36]} rotation={[-0.1, 0, 0]}>
            <meshStandardMaterial color={SILVER} roughness={0.3} metalness={0.6} />
          </RoundedBox>
          {/* belt with silver buckle */}
          <mesh position={[0, 0.47, 0]}>
            <cylinderGeometry args={[0.43, 0.45, 0.09, 20]} />
            <meshStandardMaterial color={LEATHER} roughness={0.75} />
          </mesh>
          <RoundedBox args={[0.1, 0.07, 0.03]} radius={0.015} position={[0, 0.47, 0.43]}>
            <meshStandardMaterial color={SILVER} roughness={0.3} metalness={0.6} />
          </RoundedBox>
          {/* retro camera on the belt — viewer's left */}
          <group position={[-0.24, 0.47, 0.34]} rotation={[0, -0.35, 0]}>
            <RoundedBox args={[0.2, 0.12, 0.1]} radius={0.02}>
              <meshStandardMaterial color={DARKMETAL} roughness={0.5} metalness={0.35} />
            </RoundedBox>
            <RoundedBox args={[0.2, 0.05, 0.1]} radius={0.015} position={[0, 0.08, 0]}>
              <meshStandardMaterial color={SILVER} roughness={0.3} metalness={0.6} />
            </RoundedBox>
            <mesh position={[0, 0, 0.06]} rotation={[Math.PI / 2, 0, 0]}>
              <cylinderGeometry args={[0.045, 0.045, 0.05, 12]} />
              <meshStandardMaterial color={SILVER} roughness={0.3} metalness={0.6} />
            </mesh>
          </group>
          {/* pouch + canister — viewer's right */}
          <RoundedBox args={[0.16, 0.14, 0.1]} radius={0.03} position={[0.3, 0.45, 0.26]} rotation={[0, 0.5, 0]}>
            <meshStandardMaterial color="#8a6a3a" roughness={0.75} />
          </RoundedBox>
          <mesh position={[0.42, 0.5, 0.18]}>
            <cylinderGeometry args={[0.05, 0.05, 0.18, 10]} />
            <meshStandardMaterial color={SILVER} roughness={0.35} metalness={0.5} />
          </mesh>
          {/* braided two-tone scarf */}
          <mesh position={[0, 1.51, 0.02]} rotation={[0.22, 0, 0]}>
            <torusGeometry args={[0.34, 0.105, 10, 22]} />
            <meshStandardMaterial color={SCARF} roughness={0.8} />
          </mesh>
          <mesh position={[0, 1.57, 0.01]} rotation={[0.22, 0.4, 0]}>
            <torusGeometry args={[0.32, 0.07, 10, 22]} />
            <meshStandardMaterial color={SCARF_BLUE} roughness={0.8} />
          </mesh>
          <mesh position={[0.18, 1.34, 0.3]}>
            <sphereGeometry args={[0.09, 10, 10]} />
            <meshStandardMaterial color={SCARF} roughness={0.8} />
          </mesh>
          <mesh position={[0.22, 1.18, 0.3]} rotation={[0.25, 0, -0.25]}>
            <capsuleGeometry args={[0.05, 0.16, 6, 10]} />
            <meshStandardMaterial color="#c95f22" roughness={0.8} />
          </mesh>

          <Arm side={-1} armRef={armL} />
          <Arm side={1} armRef={armR} holdingStick />
          <Backpack />
          <Head headRef={head} eyeL={eyeL} eyeR={eyeR} />
        </group>
      </group>
    </group>
  )
}

/**
 * The avatar animates only while `active` (the chat is open): a render loop
 * running under a page that is being scrolled starves every scroll-linked
 * animation. Closed, it settles to rest and then draws only on demand, which
 * r3f asks for whenever the canvas is resized. A resize clears a WebGL
 * canvas, so with the loop fully stopped the launcher would go blank.
 */
export default function TravellerBot({ gestureRef, active = true }) {
  const reduced = usePrefersReducedMotion()
  const [resting, setResting] = useState(false)

  return (
    <Canvas
      className="cbot-canvas"
      frameloop={active || !resting ? 'always' : 'demand'}
      dpr={[1, 2]}
      camera={{ position: [0, 0.32, 6.2], fov: 30 }}
      gl={{ antialias: true, alpha: true }}
      style={{ pointerEvents: 'none' }}
    >
      <ambientLight intensity={1.05} />
      <directionalLight position={[2.5, 4, 3]} intensity={1.6} />
      <directionalLight position={[-3, 2, -2]} intensity={0.5} color="#bcd4ff" />
      <pointLight position={[0, 1, 3]} intensity={0.4} color="#ffe2b0" />
      <BotModel gestureRef={gestureRef} reduced={reduced} active={active} onRest={setResting} />
    </Canvas>
  )
}
