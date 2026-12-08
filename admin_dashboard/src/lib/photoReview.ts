import type { PhotoReport, PhotoReviewItem } from '../api';

/** The longest reply the server takes (PHOTO_REPORT_REPLY_MAX in main.py). */
export const REPLY_MAX = 600;

export const reporterFor = (r: PhotoReport): string => r.reporter_name ?? `account ${r.reporter_id}`;

/** What became of the photo a report was about. */
export const outcomeFor = (r: PhotoReport): string => {
  if (r.outcome === 'kept') return r.photo_id === null ? 'photo kept, since deleted' : 'photo kept';
  if (r.outcome === 'removed') return 'photo removed';
  if (r.outcome === 'replaced') return 'photo since replaced';
  return 'not decided yet';
};

/** `/uploads/<uuid>.<ext>` -> its 800 px `_md.webp` variant; a GIF, or
 *  anything that is not one of our uploads, is shown as it is. */
export const mediumPath = (path: string): string => {
  const m = /^(\/uploads\/[^/\\]+)\.(jpe?g|png|webp)$/i.exec(path);
  return m ? `${m[1]}_md.webp` : path;
};

/** Why the photo is here, in a few words. */
export const reasonFor = (p: PhotoReviewItem): string => {
  const why: string[] = [];
  const flags = p.flags ?? [];
  if (p.pending) {
    if (flags.includes('violence')) why.push('Possible violence');
    if (flags.includes('nudity')) why.push('Possible nudity');
    if (flags.includes('sexual')) why.push('Possible sexual content');
    if (p.verdict === 'uncertain' && flags.length === 0) why.push('Check was unsure');
    else if (p.verdict === 'unchecked') why.push('Server check unavailable');
    if (p.client === 'uncertain' || p.client === 'rejected') why.push('App check was unsure');
  }
  if (p.reports > 0) {
    const said = (p.report_reasons ?? []).map(r => r.reason).join(', ');
    why.push(`Reported ×${p.reports}${said ? `: ${said}` : ''}`);
  }
  if (p.pending && p.reports === 0 && why.length === 0) why.push('Held for review');
  return why.join(' · ');
};
