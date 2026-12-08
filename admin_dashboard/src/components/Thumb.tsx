import { useState } from 'react';
import { imageUrl } from '../api';
import { thumbPath } from '../lib/visitPhotos';

/** A list row's picture: the small stored copy, fetched as the row scrolls into
 *  view. An upload without one falls back to the original. */
export function Thumb({ path, alt = '' }: { path: string; alt?: string }) {
  const [missing, setMissing] = useState('');
  return (
    <img
      src={imageUrl(missing === path ? path : thumbPath(path))}
      className="thumb"
      alt={alt}
      loading="lazy"
      onError={() => setMissing(path)}
    />
  );
}
