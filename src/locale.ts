// Locale-aware currency formatting from APP_LANG.locale (default de-CH; en-CH for English fare suggestions).
export const appLocale = (): string => (globalThis as { APP_LANG?: { locale?: string } }).APP_LANG?.locale || 'de-CH';
export function moneyLocale(): string {
  const code = (globalThis as { APP_LANG?: { code?: string } }).APP_LANG?.code || 'en';
  return /^(de|fr|it)\b/.test(code) ? appLocale() : 'en-CH';
}
const moneyFormats = new Map<string, Intl.NumberFormat>();
export function money(amount: number, currency: 'CHF' | 'EUR', whole = false, locale = appLocale()): string {
  const cents = !(whole && Number.isInteger(amount)), key = `${locale}|${currency}|${cents}`;
  let f = moneyFormats.get(key);
  if (!f) {
    try { f = new Intl.NumberFormat(locale, { style: 'currency', currency, minimumFractionDigits: cents ? 2 : 0, maximumFractionDigits: cents ? 2 : 0 }); }
    catch { f = new Intl.NumberFormat('de-CH', { style: 'currency', currency }); }
    moneyFormats.set(key, f);
  }
  return f.format(amount);
}
