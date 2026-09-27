import cx from 'classnames'
import { SCREEN_WIDTHS, srcSet } from '../lib/media.js'

/** A real app screen from public/screens/, sized to fill its frame. */
export function Screen({ name, alt, sizes = '(min-width: 1024px) 300px, 78vw', priority = false }) {
  const base = `/screens/${name}`
  return (
    <picture>
      <source type="image/avif" srcSet={srcSet(base, SCREEN_WIDTHS, 'avif')} sizes={sizes} />
      <img
        src={`${base}-700.webp`}
        srcSet={srcSet(base, SCREEN_WIDTHS, 'webp')}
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
