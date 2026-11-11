import { RoundedBox } from '@react-three/drei'

const PACK = {
  fabric: '#3f7772',
  pocket: '#315e60',
  flap: '#294653',
  webbing: '#182e3e',
  hardware: '#b6c6bc',
  mat: '#b5a780',
  matEdge: '#d0c39e',
  bottle: '#7bb7aa',
  paper: '#e6dfc9',
}

// Thin straps and flaps retain rounded corners without a negative extrusion.
function PackPiece({ size, position, radius = 0.06, color = PACK.fabric, rotation, roughness = 0.93 }) {
  const safeRadius = Math.max(0.001, Math.min(radius, size[0] / 2 - 0.001, size[1] / 2 - 0.001))
  const depth = Math.max(size[2], safeRadius * 2 + 0.002)
  return (
    <RoundedBox
      args={[size[0], size[1], depth]}
      radius={safeRadius}
      smoothness={4}
      scale={[1, 1, size[2] / depth]}
      position={position}
      rotation={rotation}
    >
      <meshStandardMaterial color={color} roughness={roughness} metalness={roughness < 0.6 ? 0.38 : 0.02} />
    </RoundedBox>
  )
}

function SleepingMat() {
  return (
    <group position={[0, 0.65, -0.025]}>
      <mesh rotation={[0, 0, Math.PI / 2]}>
        <cylinderGeometry args={[0.14, 0.14, 1.16, 32]} />
        <meshStandardMaterial color={PACK.mat} roughness={1} />
      </mesh>
      {[-1, 1].map((side) => (
        <group key={side} position={[side * 0.583, 0, 0]} rotation={[0, Math.PI / 2, 0]}>
          {[0.105, 0.06].map((radius) => (
            <mesh key={radius}>
              <torusGeometry args={[radius, 0.01, 8, 28]} />
              <meshStandardMaterial color={PACK.matEdge} roughness={1} />
            </mesh>
          ))}
          <mesh>
            <circleGeometry args={[0.022, 16]} />
            <meshStandardMaterial color={PACK.flap} roughness={1} side={2} />
          </mesh>
        </group>
      ))}
      {[-0.28, 0.28].map((x) => (
        <group key={x}>
          <mesh position={[x, 0, 0]} rotation={[0, 0, Math.PI / 2]}>
            <cylinderGeometry args={[0.146, 0.146, 0.047, 28]} />
            <meshStandardMaterial color={PACK.webbing} roughness={0.95} />
          </mesh>
          <PackPiece size={[0.071, 0.061, 0.025]} position={[x, 0.02, 0.145]} radius={0.01} color={PACK.hardware} roughness={0.4} />
        </group>
      ))}
    </group>
  )
}

function WaterBottle() {
  return (
    <group position={[0.55, 0.08, -0.015]}>
      <mesh>
        <cylinderGeometry args={[0.064, 0.067, 0.31, 24]} />
        <meshStandardMaterial color={PACK.bottle} roughness={0.48} metalness={0.22} />
      </mesh>
      <mesh position={[0, 0.17, 0]}>
        <cylinderGeometry args={[0.038, 0.062, 0.045, 20]} />
        <meshStandardMaterial color={PACK.bottle} roughness={0.48} metalness={0.22} />
      </mesh>
      <mesh position={[0, 0.206, 0]}>
        <cylinderGeometry args={[0.043, 0.043, 0.037, 20]} />
        <meshStandardMaterial color={PACK.webbing} roughness={0.8} />
      </mesh>
      <mesh position={[0, 0.247, 0]} rotation={[0, Math.PI / 2, 0]}>
        <torusGeometry args={[0.025, 0.009, 8, 16, Math.PI]} />
        <meshStandardMaterial color={PACK.webbing} roughness={0.8} />
      </mesh>
    </group>
  )
}

function RolledMap() {
  return (
    <group position={[-0.545, 0.115, -0.025]} rotation={[0, 0, -0.05]}>
      <mesh>
        <cylinderGeometry args={[0.052, 0.052, 0.41, 24]} />
        <meshStandardMaterial color={PACK.paper} roughness={1} />
      </mesh>
      <mesh position={[0, 0.207, 0]} rotation={[Math.PI / 2, 0, 0]}>
        <torusGeometry args={[0.034, 0.008, 8, 20]} />
        <meshStandardMaterial color={PACK.mat} roughness={1} />
      </mesh>
      <mesh position={[0, 0.09, 0]}>
        <cylinderGeometry args={[0.055, 0.055, 0.037, 24]} />
        <meshStandardMaterial color={PACK.webbing} roughness={0.95} />
      </mesh>
    </group>
  )
}

/**
 * Drop directly into Yondr's moving torso group. Position is built in;
 * replace the old backpack meshes with <TravellerBackpack />.
 * All accessories stay behind the shoulder joints and within ~1.24 units wide.
 */
export default function TravellerBackpack() {
  return (
    <group position={[0, 1.08, -0.49]}>
      <PackPiece size={[0.91, 1.02, 0.46]} position={[0, 0, 0]} radius={0.15} />
      {/* Reinforced bottom and a proper overhanging top flap. */}
      <PackPiece size={[0.93, 0.19, 0.48]} position={[0, -0.43, -0.003]} radius={0.075} color={PACK.flap} />
      <PackPiece size={[0.98, 0.27, 0.53]} position={[0, 0.41, -0.015]} radius={0.105} color={PACK.flap} />
      {/* Rear zipped pocket, restrained seam and two vertical webbing straps. */}
      <PackPiece size={[0.66, 0.47, 0.12]} position={[0, -0.11, -0.265]} radius={0.1} color={PACK.pocket} />
      <PackPiece size={[0.47, 0.016, 0.015]} position={[0, 0.05, -0.331]} radius={0.006} color={PACK.hardware} />
      <PackPiece size={[0.022, 0.075, 0.018]} position={[0.2, 0.02, -0.341]} radius={0.008} color={PACK.hardware} roughness={0.4} />
      {[-0.28, 0.28].map((x) => (
        <group key={x}>
          <PackPiece size={[0.053, 0.8, 0.027]} position={[x, -0.015, -0.31]} radius={0.016} color={PACK.webbing} />
          <PackPiece size={[0.085, 0.10, 0.035]} position={[x, 0.17, -0.329]} radius={0.015} color={PACK.hardware} roughness={0.4} />
          <PackPiece size={[0.043, 0.048, 0.014]} position={[x, 0.17, -0.353]} radius={0.008} color={PACK.webbing} />
        </group>
      ))}
      {/* Side pockets stay behind the arm swing rather than covering the arms. */}
      {[-1, 1].map((side) => (
        <group key={side}>
          <PackPiece size={[0.2, 0.39, 0.31]} position={[side * 0.465, -0.23, -0.015]} radius={0.065} color={PACK.pocket} />
          <PackPiece size={[0.205, 0.043, 0.315]} position={[side * 0.465, -0.075, -0.015]} radius={0.015} color={PACK.webbing} />
          <PackPiece size={[0.035, 0.075, 0.061]} position={[side * 0.573, -0.075, -0.015]} radius={0.01} color={PACK.hardware} roughness={0.4} />
        </group>
      ))}
      <WaterBottle />
      <RolledMap />
      <SleepingMat />
    </group>
  )
}
