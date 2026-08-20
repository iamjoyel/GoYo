import { useMemo, useRef } from 'react'
import { Canvas, useFrame, useThree } from '@react-three/fiber'
import { Html } from '@react-three/drei'
import * as THREE from 'three'

// The phone is modelled at DOM scale: 1 world unit == 1 CSS pixel, so the
// drei <Html transform> screen maps 1:1 with no scale tuning.
const BODY_W = 378
const BODY_H = 794
const BODY_D = 16
const BODY_R = 58

// Per-stage targets: phone slides opposite the caption column.
const STAGE_X = [235, -235, 235]
const STAGE_ROT_Y = [-0.34, 0.34, -0.3]

function roundedRectShape(w, h, r) {
  const s = new THREE.Shape()
  const x = -w / 2
  const y = -h / 2
  s.moveTo(x + r, y)
  s.lineTo(x + w - r, y)
  s.absarc(x + w - r, y + r, r, -Math.PI / 2, 0, false)
  s.lineTo(x + w, y + h - r)
  s.absarc(x + w - r, y + h - r, r, 0, Math.PI / 2, false)
  s.lineTo(x + r, y + h)
  s.absarc(x + r, y + h - r, r, Math.PI / 2, Math.PI, false)
  s.lineTo(x, y + r)
  s.absarc(x + r, y + r, r, Math.PI, Math.PI * 1.5, false)
  return s
}

function PhoneBody() {
  const geometry = useMemo(() => {
    const geo = new THREE.ExtrudeGeometry(roundedRectShape(BODY_W, BODY_H, BODY_R), {
      depth: BODY_D,
      bevelEnabled: true,
      bevelThickness: 3,
      bevelSize: 3,
      bevelSegments: 4,
      curveSegments: 28,
    })
    geo.translate(0, 0, -BODY_D / 2)
    return geo
  }, [])

  return (
    <group>
      <mesh geometry={geometry}>
        <meshStandardMaterial color="#131a2c" metalness={0.65} roughness={0.38} />
      </mesh>
      {/* Side buttons */}
      <mesh position={[BODY_W / 2 + 3, 150, 0]}>
        <boxGeometry args={[5, 74, 7]} />
        <meshStandardMaterial color="#1c2438" metalness={0.7} roughness={0.4} />
      </mesh>
      <mesh position={[-BODY_W / 2 - 3, 170, 0]}>
        <boxGeometry args={[5, 46, 7]} />
        <meshStandardMaterial color="#1c2438" metalness={0.7} roughness={0.4} />
      </mesh>
      <mesh position={[-BODY_W / 2 - 3, 110, 0]}>
        <boxGeometry args={[5, 46, 7]} />
        <meshStandardMaterial color="#1c2438" metalness={0.7} roughness={0.4} />
      </mesh>
    </group>
  )
}

function PhoneModel({ stageRef, reduced, narrow, children }) {
  const group = useRef()
  const { viewport } = useThree()
  // The camera never moves, so the world height it sees is a constant and the
  // phone already keeps its share of whatever box the canvas occupies — height
  // needs no correction. Only a box narrower than the phone does, which is why
  // this guards on width alone rather than on a breakpoint.
  const fit = Math.min(1, (viewport.width * 0.82) / BODY_W)

  useFrame((state, dt) => {
    const g = group.current
    if (!g) return
    const { stage } = stageRef.current
    const t = state.clock.elapsedTime

    const targetX = narrow ? 0 : STAGE_X[stage]
    const targetRotY = (narrow ? 0 : STAGE_ROT_Y[stage]) + (reduced ? 0 : Math.sin(t * 0.7) * 0.045)
    const targetY = reduced ? 0 : Math.sin(t * 0.9) * 9

    g.position.x = THREE.MathUtils.damp(g.position.x, targetX, 3, dt)
    g.position.y = THREE.MathUtils.damp(g.position.y, targetY, 2.4, dt)
    g.rotation.y = THREE.MathUtils.damp(g.rotation.y, targetRotY, 3, dt)
    g.rotation.z = THREE.MathUtils.damp(
      g.rotation.z,
      reduced ? 0 : Math.sin(t * 0.55) * 0.012,
      3,
      dt,
    )
  })

  return (
    <group ref={group} scale={fit}>
      <PhoneBody />
      <Html
        transform
        position={[0, 0, BODY_D / 2 + 3.6]}
        distanceFactor={400}
        zIndexRange={[10, 0]}
        wrapperClass="phone-html"
        style={{ pointerEvents: 'none' }}
      >
        {children}
      </Html>
    </group>
  )
}

export default function PhoneCanvas({ stageRef, reduced, narrow, children }) {
  return (
    <div className="sc-canvas" aria-hidden="false">
      <Canvas
        dpr={[1, 2]}
        camera={{ position: [0, 0, 1900], fov: 28, near: 10, far: 5000 }}
        gl={{ antialias: true, alpha: true }}
      >
        <ambientLight intensity={0.85} />
        <directionalLight position={[600, 900, 1200]} intensity={1.4} />
        <pointLight position={[-800, -200, 600]} intensity={0.7} color="#4EE2D6" />
        <PhoneModel stageRef={stageRef} reduced={reduced} narrow={narrow}>
          {children}
        </PhoneModel>
      </Canvas>
    </div>
  )
}
