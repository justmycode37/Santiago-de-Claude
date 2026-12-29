// Loads translate.ts immediately only when a non-English language is saved; for English, installs a lightweight APP_LANG stub and loads translate.ts on demand.
import { LANGUAGE } from '../storage-names.ts';

declare const __TRANSLATE__: string;

let saved: string | null = null;
try {
  saved = localStorage.getItem(LANGUAGE);
} catch {}

let loading = false;
const loadFull = (openPicker = false) => {
  if (openPicker) (window as unknown as { __openLangPicker?: boolean }).__openLangPicker = true;
  if (loading) return;
  loading = true;
  const s = document.createElement('script');
  s.src = __TRANSLATE__;
  s.defer = true;
  s.onerror = () => {
    loading = false;
    s.remove();
  };
  document.body.append(s);
};

if (saved && saved !== 'en') {
  if (document.readyState === 'loading') {
    document.write(`<script defer src="${__TRANSLATE__}"><\/script>`);
  } else {
    loadFull(false);
  }
} else {
  const picker = {
    show: () => loadFull(true),
    hide: () => {
      (window as unknown as { __openLangPicker?: boolean }).__openLangPicker = false;
    },
    onOpen: null as (() => void) | null,
    onClose: null as (() => void) | null,
  };
  window.APP_LANG = {
    picker,
    get code() {
      return 'en';
    },
    say: (text: string, cb: (t: string) => void) => cb(text),
    source: (el: Element, name: string) => el.getAttribute(name) ?? '',
    pick: (offered: readonly string[], fallback = 'en') => (offered.includes('en') ? 'en' : fallback),
  };
  document.getElementById('setLangBtn')?.addEventListener('click', () => {
    if (window.APP_LANG?.picker === picker) loadFull(true);
  });
}
