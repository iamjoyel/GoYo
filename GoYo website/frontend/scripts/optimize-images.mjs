// Turns source images into the responsive AVIF + WebP sets the site serves.
//
//   node scripts/optimize-images.mjs
//
// Inputs (assets-src/ is gitignored; see PHOTO_CREDITS.md for where each
// photo came from, so the set can be rebuilt):
//   assets-src/photos/<name>.jpg   → public/photos/<name>-<w>.{avif,webp}    3:2
//                                    public/photos/<name>-p-<w>.{avif,webp}  4:5 (phones)
//   assets-src/screens/<name>.png  → public/screens/<name>-<w>.{avif,webp}, at the
//                                    widths recorded in src/lib/screens.json
//   ../../flutter_app/assets/categories/3.0x/*.png → public/categories/<name>.webp
//
// Widths come from src/lib/media.js, the same table the markup reads.

import { mkdir, readdir, rm, writeFile } from 'node:fs/promises'
import { existsSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import sharp from 'sharp'
import { PHOTO_WIDTHS, SCREEN_WIDTHS, widthsFor } from '../src/lib/media.js'

const FRONTEND = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const SRC = path.join(FRONTEND, 'assets-src')
const PUBLIC = path.join(FRONTEND, 'public')
const APP_CATEGORIES = path.resolve(FRONTEND, '../../flutter_app/assets/categories/3.0x')

// Where each photo's crops centre, 0..1 across the frame. Portrait crops take
// a narrow slice of a landscape original, so the subject must be named here.
const FOCUS = {
  hero: { px: 0.42 }, // the hiker on the ridge, left of centre
  saved: { px: 0.62 }, // traveller and motorhome, right of centre
  about: { px: 0.4 }, // the traveller in the foreground and the old town
  howto: { px: 0.36 }, // the car at the bend, far left
}

const AVIF = { quality: 50, effort: 6 }
const WEBP = { quality: 74, effort: 5 }

const clamp = (v, lo, hi) => Math.min(Math.max(v, lo), hi)

/** The largest `aspect` (w/h) window inside the image, centred on (fx, fy). */
function cropBox({ width: W, height: H }, aspect, fx, fy) {
  if (W / H > aspect) {
    const width = Math.round(H * aspect)
    return { left: clamp(Math.round(fx * W - width / 2), 0, W - width), top: 0, width, height: H }
  }
  const height = Math.round(W / aspect)
  return { left: 0, top: clamp(Math.round(fy * H - height / 2), 0, H - height), width: W, height }
}

async function writeSet(input, box, widths, outBase) {
  for (const w of widths) {
    if (w > box.width) console.warn(`  ! ${path.basename(outBase)} upscales ${box.width} → ${w}px`)
    const resized = () => sharp(input).extract(box).resize({ width: w })
    await resized().avif(AVIF).toFile(`${outBase}-${w}.avif`)
    await resized().webp(WEBP).toFile(`${outBase}-${w}.webp`)
  }
}

async function photos() {
  const dir = path.join(SRC, 'photos')
  if (!existsSync(dir)) return
  const out = path.join(PUBLIC, 'photos')
  await mkdir(out, { recursive: true })
  for (const file of await readdir(dir)) {
    if (!/\.(jpe?g|png|webp)$/i.test(file)) continue
    const name = path.parse(file).name
    const input = path.join(dir, file)
    const meta = await sharp(input).metadata()
    const { x = 0.5, y = 0.5, px = x } = FOCUS[name] ?? {}
    await writeSet(input, cropBox(meta, 3 / 2, x, y), PHOTO_WIDTHS.landscape, path.join(out, name))
    await writeSet(input, cropBox(meta, 4 / 5, px, y), PHOTO_WIDTHS.portrait, path.join(out, `${name}-p`))
    console.log(`photo  ${name}`)
  }
}

// Screens are captures of differing widths, so each gets only the widths its
// pixels support; the list goes to src/lib/screens.json for the markup.
async function screens() {
  const dir = path.join(SRC, 'screens')
  if (!existsSync(dir)) return
  const out = path.join(PUBLIC, 'screens')
  await rm(out, { recursive: true, force: true })
  await mkdir(out, { recursive: true })
  const manifest = {}
  for (const file of (await readdir(dir)).sort()) {
    if (!/\.png$/i.test(file)) continue
    const name = path.parse(file).name
    const input = path.join(dir, file)
    const { width, height } = await sharp(input).metadata()
    manifest[name] = widthsFor(width, SCREEN_WIDTHS)
    await writeSet(input, { left: 0, top: 0, width, height }, manifest[name], path.join(out, name))
    console.log(`screen ${name} (${width}×${height}) → ${manifest[name].join(', ')}`)
  }
  await writeFile(path.join(FRONTEND, 'src/lib/screens.json'), `${JSON.stringify(manifest, null, 2)}\n`)
}

// The app's category artwork, for the "put your spot on the map" marquee.
// Rendered at 28px tall, so 56px covers 2x screens.
async function categories() {
  if (!existsSync(APP_CATEGORIES)) return
  const out = path.join(PUBLIC, 'categories')
  await mkdir(out, { recursive: true })
  for (const file of await readdir(APP_CATEGORIES)) {
    const name = path.parse(file).name
    if (!file.endsWith('.png') || name === 'all') continue
    await sharp(path.join(APP_CATEGORIES, file))
      .resize({ height: 56 })
      .webp({ quality: 88, alphaQuality: 100 })
      .toFile(path.join(out, `${name}.webp`))
  }
  console.log('categories done')
}

// `node scripts/optimize-images.mjs screens` rebuilds one group only.
const only = process.argv[2]
if (!only || only === 'photos') await photos()
if (!only || only === 'screens') await screens()
if (!only || only === 'categories') await categories()
