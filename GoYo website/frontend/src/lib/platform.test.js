import { describe, expect, it } from 'vitest'
import { devicePlatform } from './platform.js'

// Real user-agent strings, so the store links follow what browsers actually
// send. An iPad asking for the desktop site calls itself a Mac and is only
// told apart by its touch points.
const IPHONE_UA =
  'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1'
const MAC_UA =
  'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15'
const ANDROID_UA =
  'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Mobile Safari/537.36'
const WINDOWS_UA =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36'

describe('devicePlatform', () => {
  it.each([
    ['an iPhone', { userAgent: IPHONE_UA, maxTouchPoints: 5 }, 'ios'],
    ['an iPad asking for the desktop site', { userAgent: MAC_UA, maxTouchPoints: 5 }, 'ios'],
    ['a Mac', { userAgent: MAC_UA, maxTouchPoints: 0 }, 'other'],
    ['an Android phone', { userAgent: ANDROID_UA, maxTouchPoints: 5 }, 'android'],
    ['Windows Chrome', { userAgent: WINDOWS_UA, maxTouchPoints: 0 }, 'other'],
    ['a browser that says nothing', {}, 'other'],
  ])('%s', (label, nav, expected) => {
    expect(devicePlatform(nav)).toBe(expected)
  })
})
