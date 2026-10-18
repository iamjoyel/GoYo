// Renders the sharing card, public/og/goyo-card.jpg (1200×630), from
// scripts/social-card.html with the Chrome already installed for testing.
//
//   node scripts/social-card.mjs              (CHROME=<path> to use another)
//
// Run it again after changing the hero photo, the wordmark or the headline.
// Chrome rather than sharp's SVG text, so the card is set in the site's own
// fonts; no new dependency, since sharp is already here for the images.
import { execFileSync } from 'node:child_process'
import { mkdirSync, rmSync, statSync } from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import sharp from 'sharp'

const here = path.dirname(fileURLToPath(import.meta.url))
const chrome = process.env.CHROME ?? 'C:/Program Files/Google/Chrome/Application/chrome.exe'
const png = path.join(os.tmpdir(), `goyo-card-${process.pid}.png`)
const out = path.join(here, '../public/og/goyo-card.jpg')

execFileSync(chrome, [
  '--headless=new',
  '--hide-scrollbars',
  '--force-device-scale-factor=1',
  '--window-size=1200,630',
  '--virtual-time-budget=3000', // let the photo and both fonts load first
  `--screenshot=${png}`,
  pathToFileURL(path.join(here, 'social-card.html')).href,
])

mkdirSync(path.dirname(out), { recursive: true })
await sharp(png).resize(1200, 630).jpeg({ quality: 82, mozjpeg: true }).toFile(out)
rmSync(png, { force: true })
console.log(`wrote ${path.relative(process.cwd(), out)} (${Math.round(statSync(out).size / 1024)} kB)`)
