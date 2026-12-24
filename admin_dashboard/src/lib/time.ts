/**
 * Times from the server, which writes most of them in UTC without saying so.
 *
 * A browser reads a timestamp with no zone as local, so in India a message
 * sent a minute ago read "5h ago". A bare one is therefore taken as UTC here,
 * which is the clock the server runs on. One that names its zone is believed.
 */
const ZONED = /(z|[+-]\d{2}:?\d{2})$/i;

export const serverTime = (iso: string): Date =>
  new Date(iso.includes('T') && !ZONED.test(iso) ? `${iso}Z` : iso);

const minutesSince = (iso: string) =>
  Math.floor((Date.now() - serverTime(iso).getTime()) / 60000);

const span = (mins: number) => {
  if (mins < 60) return `${mins}m`;
  const hrs = Math.floor(mins / 60);
  return hrs < 24 ? `${hrs}h` : `${Math.floor(hrs / 24)}d`;
};

export const timeAgo = (iso: string | null | undefined): string => {
  if (!iso) return '\u2014';
  const mins = minutesSince(iso);
  if (Number.isNaN(mins)) return iso;
  return mins < 1 ? 'just now' : `${span(mins)} ago`;
};

/** How long something has waited: "now", "40m", "5h", "2d". */
export const waited = (iso: string | null): string => {
  if (!iso) return '';
  const mins = minutesSince(iso);
  return Number.isNaN(mins) ? '' : mins < 1 ? 'now' : span(mins);
};

/** A whole day or more, which the inbox marks. */
export const waitedADay = (iso: string | null): boolean =>
  !!iso && minutesSince(iso) >= 24 * 60;

/** "Today", "Yesterday" or a date, for the line between two days of a chat. */
export const dayOf = (iso: string): string => {
  const when = serverTime(iso);
  if (Number.isNaN(when.getTime())) return '';
  const midnight = (d: Date) => new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
  const days = Math.round((midnight(new Date()) - midnight(when)) / 86400000);
  if (days === 0) return 'Today';
  if (days === 1) return 'Yesterday';
  return when.toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' });
};

export const clockOf = (iso: string): string =>
  serverTime(iso).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' });
