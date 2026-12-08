/**
 * The small WebP the backend stores beside every still upload:
 * `/uploads/<uuid>.<ext>` -> `/uploads/<uuid>_th.webp` (variant_key in
 * main.py). A GIF has no variants, and anything that is not one of our
 * uploads is shown as it is.
 */
export const thumbPath = (path: string): string => {
  const m = /^(\/uploads\/[^/\\]+)\.(jpe?g|png|webp)$/i.exec(path);
  return m ? `${m[1]}_th.webp` : path;
};
