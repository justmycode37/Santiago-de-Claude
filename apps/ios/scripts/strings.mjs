// What the scripts for the app's texts share (build-string-catalog.mjs, check-strings.mjs).
export const LANGS = ['de', 'fr', 'it'];

export const FORMAT =
  /%%|%(\d+\$)?(@|[-+0#]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j)?[diouxXeEfgGaAcs])|(?<![\p{L}\d{])\d+(?:[.,:'’]\d+)*(?![\p{L}\d])/gu;

/** A text as the web app's files have it: what is filled in and the numbers as {1}, {2} … ("50% of" has a number only) */
export function mask(s) {
  const held = [];
  let n = 0;
  const text = s.replace(FORMAT, (m, at, kind) =>
    m === '%%' ? '%' : `{${held.push(kind ? `%${at ? parseInt(at) : ++n}$${kind}` : m)}}`,
  );
  return { text, held, format: held.some((h) => h.startsWith('%')) };
}
export function unmask(t, { held, format }) {
  for (let i = 1; i <= held.length; i++) if (t.split(`{${i}}`).length !== 2) return null;
  return (format ? t.replaceAll('%', '%%') : t).replace(/\{(\d+)\}/g, (m, i) => held[i - 1] ?? m);
}

/** The values a text is filled with, each with its place: "1$@", "2$lld" */
export const values = (s) =>
  mask(s)
    .held.filter((h) => h.startsWith('%'))
    .map((h) => h.slice(1))
    .sort();

/** Nothing in it to translate: a number with its unit, a sign, a code. */
export function same(s) {
  const t = mask(s).text;
  const words = t.replace(/\{\d+\}/g, '').replace(/\b(?:km\/h|km|kg|kWh|min|CHF|m|h|s)\b/g, '');
  return !/\p{L}/u.test(words) || /^[\p{Lu}\d{}\s·/-]{1,8}$/u.test(t);
}
