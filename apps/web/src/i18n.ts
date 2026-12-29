// Lightweight i18n translator backed by shared/i18n/{de,fr,it}.json.

export type Locale = 'en' | 'de' | 'fr' | 'it';

export const SUPPORTED_LOCALES: readonly Locale[] = ['en', 'de', 'fr', 'it'];

export const LOCALE_LABELS: Record<Locale, string> = {
  en: 'English',
  de: 'Deutsch',
  fr: 'Français',
  it: 'Italiano',
};

type FetchLike = (url: string) => Promise<{ ok: boolean; json(): Promise<unknown> }>;

const catalogs = new Map<Locale, Record<string, string>>();
const listeners = new Set<(locale: Locale) => void>();

let currentLocale: Locale = 'en';

export function isLocale(value: unknown): value is Locale {
  return value === 'en' || value === 'de' || value === 'fr' || value === 'it';
}

export function detectLocale(languages?: readonly string[]): Locale {
  const list =
    languages ??
    (typeof navigator !== 'undefined'
      ? navigator.languages && navigator.languages.length > 0
        ? navigator.languages
        : [navigator.language]
      : ['en']);

  for (const tag of list) {
    if (!tag) continue;
    const base = tag.toLowerCase().split(/[-_]/)[0];
    if (isLocale(base)) return base;
  }
  return 'en';
}

export function getLocale(): Locale {
  return currentLocale;
}

export function setCatalog(locale: Locale, dict: Record<string, string>): void {
  catalogs.set(locale, dict);
}

export function setLocaleSync(locale: Locale): void {
  currentLocale = locale;
  if (typeof document !== 'undefined' && document.documentElement) {
    document.documentElement.lang = locale;
  }
  for (const listener of listeners) listener(locale);
}

export function onLocaleChange(listener: (locale: Locale) => void): () => void {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

export async function loadLocale(
  locale: Locale,
  fetcher: FetchLike = (url) => fetch(url),
  basePath = 'i18n',
): Promise<Locale> {
  if (locale === 'en') {
    setLocaleSync('en');
    return 'en';
  }

  if (!catalogs.has(locale)) {
    try {
      const cleanBase = basePath.replace(/\/+$/, '');
      const res = await fetcher(`${cleanBase}/${locale}.json`);
      if (res.ok) {
        const data = await res.json();
        if (data && typeof data === 'object' && !Array.isArray(data)) {
          catalogs.set(locale, data as Record<string, string>);
        }
      }
    } catch {
      // Keep English fallback if the translation file cannot be fetched offline.
    }
  }

  setLocaleSync(locale);
  return locale;
}

export function t(key: string, ...args: (string | number)[]): string {
  const dict = currentLocale === 'en' ? undefined : catalogs.get(currentLocale);
  const template = (dict && dict[key]) || key;
  if (args.length === 0) return template;

  return template.replace(/\{(\d+|[a-z])\}/g, (match, token: string) => {
    const idx = /^\d+$/.test(token) ? Number(token) - 1 : token.charCodeAt(0) - 97;
    return idx >= 0 && idx < args.length ? String(args[idx]) : match;
  });
}

export function resetI18nForTest(): void {
  catalogs.clear();
  listeners.clear();
  currentLocale = 'en';
}
