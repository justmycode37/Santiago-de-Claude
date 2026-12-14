// The locale the app writes numbers, dates and money in: the one of the language chosen in Settings (src/translate.ts
// APP_LANG.locale: "de-DE", "de-AT", "de-CH", "fr-CH", "it-CH"), else Switzerland's German, as the app always wrote
// them (also in Node: the tests). Times stay on the clock of Switzerland, Germany and Austria (src/swiss-time.ts).

/** "de-CH", "de-DE", "de-AT", "fr-CH", "it-CH". */
export const appLocale = (): string =>
  (globalThis as { APP_LANG?: { locale?: string } }).APP_LANG?.locale || 'de-CH';

/** The locale money was written in where it was written in English ("CHF 3,860.00": the fare suggestions): the app's
 *  own languages' (German, French, Italian), else en-CH as before. */
export function moneyLocale(): string {
  const code = (globalThis as { APP_LANG?: { code?: string } }).APP_LANG?.code || 'en';
  return /^(de|fr|it)\b/.test(code) ? appLocale() : 'en-CH';
}

const moneyFormats = new Map<string, Intl.NumberFormat>();
/** An amount of `currency` as the locale writes it: "CHF 20.80", "63,00 €", "€ 1.400,00"; whole amounts without cents
 *  where `whole` ("€ 63" in a list of passes). */
export function money(amount: number, currency: 'CHF' | 'EUR', whole = false, locale = appLocale()): string {
  const cents = !(whole && Number.isInteger(amount));
  const key = `${locale}|${currency}|${cents}`;
  let f = moneyFormats.get(key);
  if (!f) {
    try { f = new Intl.NumberFormat(locale, { style: 'currency', currency, minimumFractionDigits: cents ? 2 : 0, maximumFractionDigits: cents ? 2 : 0 }); }
    catch { f = new Intl.NumberFormat('de-CH', { style: 'currency', currency }); }
    moneyFormats.set(key, f);
  }
  return f.format(amount);
}
