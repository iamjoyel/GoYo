/**
 * Which store can install GoYo on this device: 'ios', 'android' or 'other'.
 * iPadOS 13+ asks for the desktop site and calls itself a Mac; a Mac has no
 * touch points, so a "Mac" with them is an iPad.
 */
export function devicePlatform(nav) {
  const ua = nav?.userAgent ?? ''
  if (/iPhone|iPad|iPod/.test(ua)) return 'ios'
  if (/Macintosh/.test(ua) && nav.maxTouchPoints > 1) return 'ios'
  if (/Android/.test(ua)) return 'android'
  return 'other'
}
