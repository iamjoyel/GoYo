import cx from 'classnames'
import { srcSet } from '../lib/media.js'
import SCREENS from '../lib/screens.json'

/**
 * A real app screen from public/screens/, sized to fill its frame. Each
 * capture has its own set of widths (written by optimize-images.mjs), since
 * none is ever enlarged past its source.
 */
export function Screen({ name, alt, sizes = '(min-width: 1024px) 300px, 78vw', priority = false }) {
  const base = `/screens/${name}`
  const widths = SCREENS[name]
  const fallback = widths.filter((w) => w <= 720).pop() ?? widths[0]
  return (
    <picture>
      <source type="image/avif" srcSet={srcSet(base, widths, 'avif')} sizes={sizes} />
      <img
        src={`${base}-${fallback}.webp`}
        srcSet={srcSet(base, widths, 'webp')}
        sizes={sizes}
        width={1080}
        height={2280}
        alt={alt}
        loading={priority ? 'eager' : 'lazy'}
        decoding="async"
      />
    </picture>
  )
}

/**
 * A plain phone bezel around real screenshots. Never a mocked-up UI: the
 * only thing inside the frame is a captured screen (or a stack of them).
 */
export default function DeviceFrame({ className, children }) {
  return (
    <div className={cx('device', className)}>
      <div className="device-screen">{children}</div>
    </div>
  )
}
