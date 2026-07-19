import { useEffect, useMemo, useRef } from 'react'
import { Canvas, useFrame } from '@react-three/fiber'
import { Line, Stars } from '@react-three/drei'
import * as THREE from 'three'
import usePrefersReducedMotion from '../../hooks/usePrefersReducedMotion.js'

const TEAL = '#4EE2D6'
const TEAL_DARK = '#17BBAE'
const AMBER = '#FFB020'
const RADIUS = 2.6

function latLonToVec3(lat, lon, r = RADIUS) {
  const phi = (90 - lat) * (Math.PI / 180)
  const theta = (lon + 180) * (Math.PI / 180)
  return new THREE.Vector3(
    -r * Math.sin(phi) * Math.cos(theta),
    r * Math.cos(phi),
    r * Math.sin(phi) * Math.sin(theta),
  )
}

// The waypoints the page visits: Bali, Rome, Lisbon — plus a couple extra stops.
const PINS = [
  latLonToVec3(-8.41, 115.19), // Bali
  latLonToVec3(41.9, 12.5), // Rome
  latLonToVec3(38.72, -9.14), // Lisbon
  latLonToVec3(35.01, 135.77), // Kyoto
  latLonToVec3(-13.16, -72.54), // Machu Picchu
  latLonToVec3(64.15, -21.94), // Reykjavik
]

const ROUTES = [
  [0, 3],
  [1, 2],
  [2, 5],
  [1, 0],
  [4, 2],
]

function makeArc(a, b) {
  const mid = a.clone().add(b).multiplyScalar(0.5)
  const lift = 1 + a.distanceTo(b) / (RADIUS * 2.2)
  mid.normalize().multiplyScalar(RADIUS * lift)
  return new THREE.QuadraticBezierCurve3(a, mid, b)
}

function DotSphere() {
  const geometry = useMemo(() => {
    const count = 1700
    const positions = new Float32Array(count * 3)
    // Fibonacci sphere: evenly distributed "landmass" dots.
    const golden = Math.PI * (3 - Math.sqrt(5))
    for (let i = 0; i < count; i++) {
      const y = 1 - (i / (count - 1)) * 2
      const rAt = Math.sqrt(1 - y * y)
      const theta = golden * i
      positions[i * 3] = Math.cos(theta) * rAt * RADIUS
      positions[i * 3 + 1] = y * RADIUS
      positions[i * 3 + 2] = Math.sin(theta) * rAt * RADIUS
    }
    const geo = new THREE.BufferGeometry()
    geo.setAttribute('position', new THREE.BufferAttribute(positions, 3))
    return geo
  }, [])

  return (
    <points geometry={geometry}>
      <pointsMaterial
        color={TEAL_DARK}
        size={0.024}
        sizeAttenuation
        transparent
        opacity={0.75}
        depthWrite={false}
      />
    </points>
  )
}

function Pins({ reduced }) {
  const ref = useRef()

  useFrame(({ clock }) => {
    if (reduced || !ref.current) return
    const t = clock.elapsedTime
    ref.current.children.forEach((pin, i) => {
      const s = 1 + Math.sin(t * 2 + i * 1.7) * 0.3
      pin.scale.setScalar(s)
    })
  })

  return (
    <group ref={ref}>
      {PINS.map((p, i) => (
        <mesh key={i} position={p}>
          <sphereGeometry args={[0.042, 12, 12]} />
          <meshBasicMaterial color={AMBER} />
        </mesh>
      ))}
    </group>
  )
}

function Routes({ reduced }) {
  const curves = useMemo(() => ROUTES.map(([a, b]) => makeArc(PINS[a], PINS[b])), [])
  const lineRefs = useRef([])
  const moverRefs = useRef([])

  useFrame(({ clock }) => {
    if (reduced) return
    const t = clock.elapsedTime
    lineRefs.current.forEach((line, i) => {
      if (line?.material) line.material.dashOffset = -t * 0.18 - i * 0.35
    })
    moverRefs.current.forEach((mover, i) => {
      if (!mover) return
      const u = (t * 0.07 + i * 0.23) % 1
      mover.position.copy(curves[i].getPointAt(u))
    })
  })

  return (
    <group>
      {curves.map((curve, i) => (
        <group key={i}>
          <Line
            ref={(el) => (lineRefs.current[i] = el)}
            points={curve.getPoints(72)}
            color={TEAL}
            lineWidth={1.1}
            dashed
            dashSize={0.09}
            gapSize={0.05}
            transparent
            opacity={0.65}
          />
          <mesh ref={(el) => (moverRefs.current[i] = el)}>
            <sphereGeometry args={[0.028, 10, 10]} />
            <meshBasicMaterial color={TEAL} />
          </mesh>
        </group>
      ))}
    </group>
  )
}

function GlobeScene({ reduced }) {
  const spin = useRef()
  const tilt = useRef()
  const pointer = useRef({ x: 0, y: 0 })

  useFrame((_, dt) => {
    if (reduced) return
    if (spin.current) spin.current.rotation.y += dt * 0.05
    if (tilt.current) {
      tilt.current.rotation.x = THREE.MathUtils.damp(
        tilt.current.rotation.x,
        pointer.current.y * 0.08,
        2,
        dt,
      )
      tilt.current.rotation.z = THREE.MathUtils.damp(
        tilt.current.rotation.z,
        pointer.current.x * -0.05,
        2,
        dt,
      )
    }
  })

  return (
    <group ref={tilt} position={[0, -3.15, 0]}>
      <group ref={spin} rotation={[0.35, -1.2, 0.12]}>
        <DotSphere />
        <Pins reduced={reduced} />
        <Routes reduced={reduced} />
        {/* Faint solid core so back-side dots dim naturally */}
        <mesh>
          <sphereGeometry args={[RADIUS - 0.03, 48, 48]} />
          <meshBasicMaterial color="#0B0E14" transparent opacity={0.92} />
        </mesh>
      </group>
      <PointerTracker pointer={pointer} />
    </group>
  )
}

// Tracks the pointer from the window so the canvas can stay pointer-events: none.
function PointerTracker({ pointer }) {
  useEffect(() => {
    const onMove = (e) => {
      pointer.current.x = (e.clientX / window.innerWidth) * 2 - 1
      pointer.current.y = (e.clientY / window.innerHeight) * 2 - 1
    }
    window.addEventListener('pointermove', onMove, { passive: true })
    return () => window.removeEventListener('pointermove', onMove)
  }, [pointer])
  return null
}

export default function HeroGlobe() {
  const reduced = usePrefersReducedMotion()

  return (
    <div className="hero-canvas" aria-hidden="true">
      <Canvas
        dpr={[1, 1.75]}
        camera={{ position: [0, 0, 6.5], fov: 45 }}
        gl={{ antialias: true, alpha: true }}
      >
        <Stars radius={30} depth={30} count={900} factor={2.4} saturation={0} fade speed={reduced ? 0 : 0.6} />
        <GlobeScene reduced={reduced} />
      </Canvas>
    </div>
  )
}
