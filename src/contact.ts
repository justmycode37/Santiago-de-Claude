// A place's phone number and website as OpenStreetMap has them: several values in one tag are separated by ";"
// ("+41 21 803 24 41;+41 78 632 13 89"). The page uses the first one, as a single link or number.

/** The first of the ";"-separated values of a tag, trimmed ('' when there is none). */
export const firstValue = (s: string | null | undefined): string => (s ? s.split(';')[0].trim() : '');

/** The tel: link of a phone tag's first number, or '' when no digit is left. */
export const telHref = (phone: string | null | undefined): string => {
  const n = firstValue(phone).replace(/[^\d+]/g, '');
  return /\d/.test(n) ? 'tel:' + n : '';
};
