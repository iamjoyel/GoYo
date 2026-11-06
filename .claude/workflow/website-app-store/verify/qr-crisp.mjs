// Render each QR SVG straight at the target size (no resample), as a browser
// would with crispEdges, and decode with jsQR.
import { createRequire } from 'node:module'
import path from 'node:path'
import jsQR from 'jsqr'
const [frontend, ...files] = process.argv.slice(2)
const sharp = createRequire(path.join(frontend, 'package.json'))('sharp')
for (const file of files) {
  const meta = await sharp(file).metadata()
  const out = []
  for (const size of [140, 144, 148, 152, 180, 216, 288]) {
    const { data, info } = await sharp(file, { density: (72 * size) / meta.width })
      .flatten({ background: '#ffffff' }).ensureAlpha().raw().toBuffer({ resolveWithObject: true })
    const code = jsQR(new Uint8ClampedArray(data), info.width, info.height)
    out.push(`${size}(${info.width}):${code ? 'ok' : 'FAIL'}`)
  }
  console.log(path.basename(file), meta.width, out.join(' '))
}
