import { PHOTO_WIDTHS, srcSet } from '../lib/media.js'

/**
 * A photograph from public/photos/, AVIF first with a WebP fallback.
 * `portrait` swaps in the 4:5 art-directed crop below 768px, and `priority`
 * is for the one image that is the page's largest paint.
 */
export default function Photo({ name, alt, portrait = false, sizes = '100vw', priority = false, className }) {
  const base = `/photos/${name}`
  const phone = `${base}-p`
  return (
    <picture className={className}>
      {portrait && (
        <>
          <source
            media="(max-width: 767px)"
            type="image/avif"
            srcSet={srcSet(phone, PHOTO_WIDTHS.portrait, 'avif')}
            sizes={sizes}
            width={1200}
            height={1500}
          />
          <source
            media="(max-width: 767px)"
            type="image/webp"
            srcSet={srcSet(phone, PHOTO_WIDTHS.portrait, 'webp')}
            sizes={sizes}
            width={1200}
            height={1500}
          />
        </>
      )}
      <source type="image/avif" srcSet={srcSet(base, PHOTO_WIDTHS.landscape, 'avif')} sizes={sizes} />
      <img
        src={`${base}-1400.webp`}
        srcSet={srcSet(base, PHOTO_WIDTHS.landscape, 'webp')}
        sizes={sizes}
        width={2400}
        height={1600}
        alt={alt}
        loading={priority ? 'eager' : 'lazy'}
        fetchPriority={priority ? 'high' : 'auto'}
        decoding={priority ? 'sync' : 'async'}
      />
    </picture>
  )
}
