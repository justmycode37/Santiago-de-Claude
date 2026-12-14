// App language: the app in any of the languages Google Translate offers (Settings → Language).
// The app is written in English. For another language, this script translates the text on the screen as it
// appears (a MutationObserver sees every change) through Google Translate, and keeps the answers on this device
// so each piece of text is fetched only once. Numbers stay out of the text it sends ("{1} min"), so a countdown
// is one translation, not one per second. Names of stops, lines, platforms and places stay as they are written
// on the signs. The choice is saved on this device only; "Reset all settings" leaves it alone.
// German, French and Italian first come from the app's own translations (src/i18n/<lang>.json, in the words the Swiss
// transport companies use: "Gleis", "Kante", "Umstieg", "Billett"); only what they lack goes to Google Translate, and
// its answers get the same words (FIXES). Distances and times ("{1} m", "{1} h {2} min") stay as they are.
// German comes in three: Switzerland's (de.json as written), Germany's and Austria's (the same file with a table of
// differences applied: src/i18n/de-variants.ts). A stop's own words (its platform, its bay) follow the country the
// stop is in, where the page marks it (data-cc="at": src/platform-word.ts markStopCountry()).
import { jsonKey, textKey } from './store.ts';
import { LANGUAGE } from './storage-names.ts';
import { germanFor, germanOfTag, GOOGLE_FIXES, stopWord, stopWordsIn, type GermanVariant } from './i18n/de-variants.ts';

const KEY = textKey(LANGUAGE);
/** The translations kept, of one language: [English, translation], oldest first. */
const CACHE_KEY = jsonKey<{ lang: string; items: [string, string][] } | null>('app-translations', {
  clean: (v) => (v && typeof v === 'object' && Array.isArray((v as { items?: unknown }).items) ? v as { lang: string; items: [string, string][] } : null),
  default: () => null,
});
const CACHE_MAX = 4000; // translations kept on the device, newest first
const ENDPOINT = 'https://translate.googleapis.com/translate_a/t?client=gtx&sl=en&tl=';
// Google Translate's target languages (translate.googleapis.com/translate_a/l), code → English name
const LANGS: Record<string, string> = {
  ab: 'Abkhaz', ace: 'Acehnese', ach: 'Acholi', aa: 'Afar', af: 'Afrikaans', sq: 'Albanian', alz: 'Alur',
  am: 'Amharic', ar: 'Arabic', hy: 'Armenian', as: 'Assamese', av: 'Avar', awa: 'Awadhi', ay: 'Aymara',
  az: 'Azerbaijani', ban: 'Balinese', bal: 'Baluchi', bm: 'Bambara', bci: 'Baoulé', ba: 'Bashkir', eu: 'Basque',
  btx: 'Batak Karo', bts: 'Batak Simalungun', bbc: 'Batak Toba', be: 'Belarusian', bem: 'Bemba', bn: 'Bengali',
  bew: 'Betawi', bho: 'Bhojpuri', bik: 'Bikol', bs: 'Bosnian', br: 'Breton', bg: 'Bulgarian', bua: 'Buryat',
  yue: 'Cantonese', ca: 'Catalan', ceb: 'Cebuano', ch: 'Chamorro', ce: 'Chechen', ny: 'Chichewa',
  'zh-CN': 'Chinese (Simplified)', 'zh-TW': 'Chinese (Traditional)', chk: 'Chuukese', cv: 'Chuvash', co: 'Corsican',
  crh: 'Crimean Tatar (Cyrillic)', 'crh-Latn': 'Crimean Tatar (Latin)', hr: 'Croatian', cs: 'Czech', da: 'Danish',
  'fa-AF': 'Dari', dv: 'Dhivehi', din: 'Dinka', doi: 'Dogri', dov: 'Dombe', nl: 'Dutch', dyu: 'Dyula',
  dz: 'Dzongkha', en: 'English', eo: 'Esperanto', et: 'Estonian', ee: 'Ewe', fo: 'Faroese', fj: 'Fijian',
  tl: 'Filipino', fi: 'Finnish', fon: 'Fon', fr: 'French', 'fr-CA': 'French (Canada)', fy: 'Frisian',
  fur: 'Friulian', ff: 'Fulani', gaa: 'Ga', gl: 'Galician', ka: 'Georgian', 'de-CH': 'German (Switzerland)',
  'de-DE': 'German (Germany)', 'de-AT': 'German (Austria)', el: 'Greek',
  gn: 'Guarani', gu: 'Gujarati', ht: 'Haitian Creole', cnh: 'Hakha Chin', ha: 'Hausa', haw: 'Hawaiian',
  iw: 'Hebrew', hil: 'Hiligaynon', hi: 'Hindi', hmn: 'Hmong', hu: 'Hungarian', hrx: 'Hunsrik', iba: 'Iban',
  is: 'Icelandic', ig: 'Igbo', ilo: 'Ilocano', id: 'Indonesian', 'iu-Latn': 'Inuktut (Latin)',
  iu: 'Inuktut (Syllabics)', ga: 'Irish', it: 'Italian', jam: 'Jamaican Patois', ja: 'Japanese', jw: 'Javanese',
  kac: 'Jingpo', kl: 'Kalaallisut', kn: 'Kannada', kr: 'Kanuri', pam: 'Kapampangan', kk: 'Kazakh', kha: 'Khasi',
  km: 'Khmer', cgg: 'Kiga', kg: 'Kikongo', rw: 'Kinyarwanda', ktu: 'Kituba', trp: 'Kokborok', kv: 'Komi',
  gom: 'Konkani', ko: 'Korean', kri: 'Krio', ku: 'Kurdish (Kurmanji)', ckb: 'Kurdish (Sorani)', ky: 'Kyrgyz',
  lo: 'Lao', ltg: 'Latgalian', la: 'Latin', lv: 'Latvian', lij: 'Ligurian', li: 'Limburgish', ln: 'Lingala',
  lt: 'Lithuanian', lmo: 'Lombard', lg: 'Luganda', luo: 'Luo', lb: 'Luxembourgish', mk: 'Macedonian',
  mad: 'Madurese', mai: 'Maithili', mak: 'Makassar', mg: 'Malagasy', ms: 'Malay', 'ms-Arab': 'Malay (Jawi)',
  ml: 'Malayalam', mt: 'Maltese', mam: 'Mam', gv: 'Manx', mi: 'Maori', mr: 'Marathi', mh: 'Marshallese',
  mwr: 'Marwadi', mfe: 'Mauritian Creole', chm: 'Meadow Mari', 'mni-Mtei': 'Meiteilon (Manipuri)', min: 'Minang',
  lus: 'Mizo', mn: 'Mongolian', my: 'Myanmar (Burmese)', nhe: 'Nahuatl (Eastern Huasteca)', 'ndc-ZW': 'Ndau',
  nr: 'Ndebele (South)', new: 'Nepalbhasa (Newari)', ne: 'Nepali', 'bm-Nkoo': 'NKo', no: 'Norwegian', nus: 'Nuer',
  oc: 'Occitan', or: 'Odia (Oriya)', om: 'Oromo', os: 'Ossetian', pag: 'Pangasinan', pap: 'Papiamento',
  ps: 'Pashto', fa: 'Persian', pl: 'Polish', pt: 'Portuguese (Brazil)', 'pt-PT': 'Portuguese (Portugal)',
  pa: 'Punjabi (Gurmukhi)', 'pa-Arab': 'Punjabi (Shahmukhi)', qu: 'Quechua', kek: 'Qʼeqchiʼ', rom: 'Romani',
  ro: 'Romanian', rn: 'Rundi', ru: 'Russian', se: 'Sami (North)', sm: 'Samoan', sg: 'Sango', sa: 'Sanskrit',
  'sat-Latn': 'Santali (Latin)', sat: 'Santali (Ol Chiki)', gd: 'Scots Gaelic', nso: 'Sepedi', sr: 'Serbian',
  st: 'Sesotho', crs: 'Seychellois Creole', shn: 'Shan', sn: 'Shona', scn: 'Sicilian', szl: 'Silesian',
  sd: 'Sindhi', si: 'Sinhala', sk: 'Slovak', sl: 'Slovenian', so: 'Somali', es: 'Spanish', su: 'Sundanese',
  sus: 'Susu', sw: 'Swahili', ss: 'Swati', sv: 'Swedish', ty: 'Tahitian', tg: 'Tajik', 'ber-Latn': 'Tamazight',
  ber: 'Tamazight (Tifinagh)', ta: 'Tamil', tt: 'Tatar', te: 'Telugu', tet: 'Tetum', th: 'Thai', bo: 'Tibetan',
  ti: 'Tigrinya', tiv: 'Tiv', tpi: 'Tok Pisin', to: 'Tongan', lua: 'Tshiluba', ts: 'Tsonga', tn: 'Tswana',
  tcy: 'Tulu', tum: 'Tumbuka', tr: 'Turkish', tk: 'Turkmen', tyv: 'Tuvan', ak: 'Twi', udm: 'Udmurt',
  uk: 'Ukrainian', ur: 'Urdu', ug: 'Uyghur', uz: 'Uzbek', ve: 'Venda', vec: 'Venetian', vi: 'Vietnamese',
  war: 'Waray', cy: 'Welsh', wo: 'Wolof', xh: 'Xhosa', sah: 'Yakut', yi: 'Yiddish', yo: 'Yoruba',
  yua: 'Yucatec Maya', zap: 'Zapotec', zu: 'Zulu',  };

// Google's codes that differ from the standard language tags (for lang="…" and the browser's language names)
const TAGS: Record<string, string> = { iw: 'he', jw: 'jv', 'zh-CN': 'zh-Hans', 'zh-TW': 'zh-Hant', pt: 'pt-BR', 'ndc-ZW': 'ndc' };
const tagOf = (code: string) => TAGS[code] || code;
// Written right to left. The layout stays as it is; each paragraph takes its own direction (CSS: .tr-rtl).
const RTL = ['ar', 'iw', 'fa', 'fa-AF', 'ur', 'ps', 'sd', 'ug', 'yi', 'dv', 'ckb', 'pa-Arab', 'ms-Arab', 'bal', 'bm-Nkoo'];
/** The app's German variants are one language to Google Translate. */
const googleOf = (code: string) => (germanOfTag(code) ? 'de' : code);
/** German without a region (a choice kept from before the three variants, or a browser's bare "de"): the region of
 *  the browser's first German with one ("de-AT" → Austria's), else Switzerland's, the app's own. */
function germanDefault(): GermanVariant {
  const tags = (typeof navigator !== 'undefined' && (navigator.languages || [navigator.language])) || [];
  for (const t of tags) if (/^de-[a-z]{2}\b/i.test(t || '')) return germanOfTag(t)!;
  return 'de-CH';
}
// A browser language ("de-CH", "zh-Hant-TW", "he") → Google's code (or the app's German variant), or null
function fromTag(t: string | null) {
  if (!t) return null;
  if (LANGS[t]) return t;
  const german = germanOfTag(t);
  if (german) return /^de$/i.test(t) ? germanDefault() : german;
  const base = t.split('-')[0].toLowerCase();
  if (base === 'zh') return /hant|-tw|-hk|-mo/i.test(t) ? 'zh-TW' : 'zh-CN';
  const alias = ({ he: 'iw', jv: 'jw', nb: 'no', nn: 'no', fil: 'tl', mni: 'mni-Mtei' } as Record<string, string | undefined>)[base];
  return alias || (LANGS[base] ? base : null);
}

let lang = fromTag(KEY.get()) || 'en'; // (blocked: English for this visit)

// ---- Translating the page ----
// Never translated: code, drawings, what you type, and anything marked translate="no"
const SKIP = 'script, style, noscript, template, svg, canvas, textarea, code, [translate="no"], .notranslate';
// Names as written on the signs: search results, stops on the timeline and in departures, lines, platforms, where a
// ride goes, the next stop, and the sectors of the coach order (Google made "Brigg" "Brick", "Bern" "Berne", sector A "UN")
const NAMES = '.results .title, .results .subtitle, .place-pin > span, .pf-name > b, .pf-to, .pf-dot, .tl-name, '
  + '.tl-name > strong, .sheet-title h1, .badge, .j-badge, .plat > b, .route-veh, .ps-name, .ps-card-title, '
  + '.ps-mapcard .ev-caption > strong, .stand-dir b, .ride-head, .stop-name, .coach-cell > small';
const NAME_LABELS = '.place-pin'; // its aria-label is a place name and address
const ATTRS = ['placeholder', 'aria-label', 'aria-valuetext', 'title', 'alt'];
const NUM = /(?<![\p{L}\d])\d+(?:[.,:'’]\d+)*(?![\p{L}\d])/gu; // "4", "12:40", "4.7", "1'000"; not the 1 of "S1"
const worth = (s: string) => s.length < 4500 && /\p{L}/u.test(s);
const skipped = (el: Element | null) => !el || !!el.closest(SKIP);

/** What a text node or an attribute says in English, what it shows now, and for which language change. */
interface Shown { src: string; shown: string; gen: number }
let gen = 0;                 // goes up when the language changes: work for the old one is dropped
const texts = new WeakMap<Text, Shown>(); // text node → { src: its English, shown: what it shows, gen }
const attrs = new WeakMap<Element, Record<string, Shown>>(); // element → { attribute: { src, shown, gen } }
let observer: MutationObserver | null = null;

function visitText(node: Text) {
  const rec = texts.get(node);
  let src = node.data;
  if (rec && src === rec.shown) {
    if (rec.gen === gen) return; // translated, or on its way
    src = rec.src;               // still in an earlier language: start again from the English
  }
  if (lang === 'en' || !worth(src)) {
    texts.delete(node);
    if (node.data !== src) node.data = src;
    return;
  }
  const r = { src, shown: node.data, gen };
  texts.set(node, r);
  translate(src, (t) => {
    if (texts.get(node) !== r || node.data !== r.shown) return; // the app has changed it since
    r.shown = t;
    if (node.data !== t) node.data = t;
  }, stopCountry(node.parentElement));
}
/** The country of the stop an element names, where the page marks it (data-cc="de"): its words follow it. */
const stopCountry = (el: Element | null) => el?.closest('[data-cc]')?.getAttribute('data-cc') || null;

function visitAttr(el: Element, name: string) {
  const v = el.getAttribute(name);
  let recs = attrs.get(el);
  const rec = recs && recs[name];
  if (v == null) { if (rec) delete recs![name]; return; }
  let src = v;
  if (rec && v === rec.shown) {
    if (rec.gen === gen) return;
    src = rec.src;
  }
  if (lang === 'en' || !worth(src)) {
    if (rec) delete recs![name];
    if (v !== src) el.setAttribute(name, src);
    return;
  }
  if (!recs) attrs.set(el, (recs = {}));
  const r = (recs[name] = { src, shown: v, gen });
  translate(src, (t) => {
    if (recs[name] !== r || el.getAttribute(name) !== r.shown) return;
    r.shown = t;
    if (el.getAttribute(name) !== t) el.setAttribute(name, t);
  }, stopCountry(el));
}

function visitEl(el: Element) {
  if (!el.matches(NAME_LABELS)) for (const a of ATTRS) if (el.hasAttribute(a)) visitAttr(el, a);
}

// Every text and label in `root` (a node the app has just added or changed)
function scan(root: Node) {
  if (root.nodeType === Node.TEXT_NODE) {
    const p = root.parentElement;
    if (!skipped(p) && !p!.matches(NAMES)) visitText(root as Text);
    return;
  }
  if (root.nodeType !== Node.ELEMENT_NODE || skipped(root as Element)) return;
  visitEl(root as Element);
  const walk = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
    acceptNode: (n) => (n.nodeType === Node.ELEMENT_NODE && (n as Element).matches(SKIP) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT),
  });
  for (let n = walk.nextNode(); n; n = walk.nextNode()) {
    if (n.nodeType === Node.ELEMENT_NODE) visitEl(n as Element);
    else if (!n.parentElement!.matches(NAMES)) visitText(n as Text);
  }
}

// Put the English back everywhere on the page
function restore() {
  const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
  for (let n: Node | null = walk.currentNode; n; n = walk.nextNode()) {
    if (n.nodeType === Node.TEXT_NODE) {
      const r = texts.get(n as Text);
      if (r && (n as Text).data === r.shown && (n as Text).data !== r.src) (n as Text).data = r.src;
      continue;
    }
    const recs = attrs.get(n as Element);
    if (recs) for (const a in recs) if ((n as Element).getAttribute(a) === recs[a].shown && recs[a].shown !== recs[a].src) (n as Element).setAttribute(a, recs[a].src);
  }
}

function observe() {
  if (observer) return;
  observer = new MutationObserver((list) => {
    for (const m of list) {
      if (m.type === 'childList') m.addedNodes.forEach(scan);
      else if (m.type === 'characterData') scan(m.target);
      else if (!skipped(m.target as Element) && !(m.target as Element).matches(NAME_LABELS)) visitAttr(m.target as Element, m.attributeName!);
    }
  });
  observer.observe(document.body, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ATTRS });
}

// English → `lang`. Numbers become {1}, {2}… so "In 3 min" and "In 4 min" are one translation;
// when the translation loses one of them, the text is translated as it is.
function translate(src: string, cb: (t: string) => void, country: string | null = null) {
  const [, lead, core, trail] = /^(\s*)([\s\S]*?)(\s*)$/.exec(src)!;
  const nums: string[] = [];
  const masked = core.replace(NUM, (n) => `{${nums.push(n)}}`);
  if (unitsOnly(masked)) return; // "620 m", "1 h 04 min", "CHF 16": as written (Google made "620 m" "620 mois")
  const done = (t: string) => cb(lead + t + trail);
  // a stop's word in German: as the stop's country says it ("Bahnsteig 5" in Austria), whichever German is read;
  // alone, or in a sentence ("… leaves from platform 5.")
  const reader = germanOfTag(lang);
  const own = reader ? stopWord(masked, country) : undefined;
  if (own !== undefined) { const out = nums.length ? unmask(own, nums) : own; if (out != null) return done(out); }
  ask(masked, (said) => {
    const t = reader && country ? stopWordsIn(said, reader, country) : said;
    const out = nums.length ? unmask(t, nums) : t;
    if (out != null) done(out);
    else ask(core, done);
  });
}
/** Nothing but numbers and units: written the same in every language the app is translated into. */
const UNITS = /(?<![\p{L}])(?:m|km|min|h|s|CHF|kg|kWh|km\/h)(?![\p{L}])/gu;
const unitsOnly = (masked: string) => !/\p{L}/u.test(masked.replace(/\{\d+\}/g, '').replace(UNITS, ''))
  || /^[\p{Lu}\d{}\s·/-]{1,8}$/u.test(masked); // and codes: a sector "A", a line "IC {1}", "S26", "WC"

// ---- The app's own translations (German, French, Italian) ----
/** The folder of the translations as the build publishes it, named by their content (i18n-<hash>, scripts/build.mts). */
declare const __I18N__: string | undefined;
const OWN = ['de-CH', 'de-DE', 'de-AT', 'fr', 'it'];
/** The file of a language's own translations: German's three variants share de.json. */
const fileOf = (code: string) => googleOf(code);
// (relative to this script, not to the page: a page in a folder, demo/, loads it as ../translate-….js)
const ownBase = (document.currentScript as HTMLScriptElement | null)?.src || location.href;
let own = new Map<string, string>();        // English (numbers as {1}…) → the app's translation, in `lang`
let ownLoading: Promise<void> | null = null; // while they load: texts wait for them rather than go to Google
function loadOwn() {
  own = new Map();
  ownLoading = null;
  if (!OWN.includes(lang)) return;
  const want = lang;
  const dir = typeof __I18N__ === 'string' ? __I18N__ : 'src/i18n';
  const p: Promise<void> = fetch(new URL(`${dir}/${fileOf(want)}.json`, ownBase))
    .then((r) => (r.ok ? r.json() : {}))
    .catch(() => ({})) // (offline before it was ever loaded: Google's, as before)
    .then((o: Record<string, string>) => {
      if (lang !== want || ownLoading !== p) return;
      const variant = germanOfTag(want);
      own = new Map(Object.entries(o).map(([en, t]) => [en, variant ? germanFor(t, variant) : t]));
      ownLoading = null;
    });
  ownLoading = p;
}
/** Google's words made the ones the app uses, by language (Google's "Bucht" for a bus's bay is a stretch of coast). */
const FIXES: Record<string, [RegExp, string][]> = {
  ...GOOGLE_FIXES, // German: Swiss words and no ß for Switzerland, standard spelling for Germany and Austria
  fr: [[/\bBaie\b/g, 'Quai'], [/\bbaie\b/g, 'quai'], [/\bplate-forme\b/g, 'voie'], [/\bPlate-forme\b/g, 'Voie']],
  it: [[/\bBaia\b/g, 'Corsia'], [/\bbaia\b/g, 'corsia'], [/\bpiattaforma\b/g, 'binario'], [/\bPiattaforma\b/g, 'Binario']],
};
const fixed = (t: string) => (FIXES[lang] || []).reduce((s, [re, to]) => s.replace(re, to), t);

function unmask(t: string, nums: string[]) {
  for (let i = 1; i <= nums.length; i++) if (t.split(`{${i}}`).length !== 2) return null;
  return t.replace(/\{(\d+)\}/g, (m, i) => nums[i - 1] ?? m);
}

// ---- Google Translate: texts asked for within 30 ms go in one request; answers are kept on the device ----
let cache = new Map<string, string>();   // English → translation, in `lang`
let waiting = new Map<string, ((t: string) => void)[]>(); // English → callbacks, for texts asked for and not answered yet
let queue: string[] = [];          // English texts not sent yet
let flushTimer = 0;
let saveTimer = 0;
let retryTimer = 0;
let failed = false;

function ask(text: string, cb: (t: string) => void) {
  if (ownLoading) return void ownLoading.then(() => ask(text, cb));
  const o = own.get(text);
  if (o !== undefined) return cb(o);
  const t = cache.get(text);
  if (t !== undefined) return cb(t);
  const cbs = waiting.get(text);
  if (cbs) return void cbs.push(cb);
  waiting.set(text, [cb]);
  queue.push(text);
  if (!flushTimer) flushTimer = setTimeout(flush, 30);
}

function flush() {
  flushTimer = 0;
  const all = queue;
  queue = [];
  let batch: string[] = [], chars = 0;
  for (const text of all) {
    if (batch.length && (batch.length >= 100 || chars + text.length > 4500)) { send(batch); batch = []; chars = 0; }
    batch.push(text);
    chars += text.length;
  }
  if (batch.length) send(batch);
}

const ENTITIES: Record<string, string> = { amp: '&', lt: '<', gt: '>', quot: '"', '#39': "'" };
async function send(batch: string[]) {
  const g = gen, w = waiting;
  const body = new URLSearchParams();
  batch.forEach((t) => body.append('q', t));
  let out: unknown[];
  try {
    const res = await fetch(ENDPOINT + encodeURIComponent(googleOf(lang)), { method: 'POST', body });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    out = await res.json();
    if (!Array.isArray(out) || out.length !== batch.length) throw new Error('unexpected answer');
  } catch {
    batch.forEach((text) => w.delete(text));
    if (g === gen) setFailed(true);
    return;
  }
  if (g !== gen) return; // the language has changed meanwhile
  batch.forEach((text, i) => {
    const cbs = w.get(text);
    w.delete(text);
    let t = Array.isArray(out[i]) ? out[i][0] : out[i];
    if (typeof t !== 'string') return;
    t = fixed(t.replace(/&(amp|lt|gt|quot|#39);/g, (_, e) => ENTITIES[e]));
    cache.set(text, t);
    if (cbs) cbs.forEach((cb) => { try { cb(t); } catch (e) { console.error(e); } });
  });
  saveCache();
  setFailed(false);
}

function loadCache() {
  cache = new Map();
  try {
    const saved = CACHE_KEY.get();
    // (Google's answers kept for German before its three variants were Switzerland's: the same words)
    if (saved && (saved.lang === lang || (saved.lang === 'de' && lang === 'de-CH'))) cache = new Map(saved.items.map(([en, t]) => [en, fixed(t)]));
  } catch { /* not pairs: fetched again */ }
}
function saveCache() {
  if (saveTimer) return;
  saveTimer = setTimeout(() => {
    saveTimer = 0;
    if (lang === 'en') return;
    CACHE_KEY.set({ lang, items: [...cache].slice(-CACHE_MAX) }); // (storage full: kept for this visit)
  }, 1500);
}

// Offline or refused: the text stays in English and the page is tried again a little later
function setFailed(v: boolean) {
  if (failed === v) return;
  failed = v;
  status.textContent = v ? 'Google Translate can’t be reached right now, so some text is still in English. The app tries again by itself.' : '';
  if (v && !retryTimer) retryTimer = setTimeout(retry, 20000);
}
function retry() {
  clearTimeout(retryTimer);
  retryTimer = 0;
  if (!failed || lang === 'en') return;
  setFailed(false);
  gen++;
  waiting = new Map();
  scan(document.body);
  observer!.takeRecords();
}
window.addEventListener('online', retry);

// Show the page in `lang`
function apply() {
  gen++;
  waiting = new Map();
  queue = [];
  setFailed(false);
  document.documentElement.lang = tagOf(lang);
  document.documentElement.classList.toggle('tr-rtl', RTL.includes(lang));
  if (observer) restore(); // the English first, so nothing stays in the old language
  if (lang === 'en') {
    if (observer) observer.takeRecords(); // keeps watching, to put back the English in texts the app had set aside
    return;
  }
  loadCache();
  loadOwn();
  observe();
  scan(document.body);
  observer!.takeRecords(); // the changes it just made itself
}

// ---- Settings → Language: a list of every language, with a search ----
const page = document.getElementById('settingsPage')!;
const main = page.querySelector<HTMLElement>('.set-inner')!;
const row = document.getElementById('setLangBtn')!;
const rowValue = document.getElementById('setLangVal')!;
const picker = document.getElementById('langPage')!;
const back = document.getElementById('langBack')!;
const search = document.getElementById('langSearch') as HTMLInputElement;
const sugHead = document.getElementById('langSugHead')!;
const sugGroup = document.getElementById('langSug')!;
const allHead = document.getElementById('langAllHead')!;
const allGroup = document.getElementById('langAll')!;
const none = document.getElementById('langNone')!;
const status = document.getElementById('langStatus')!;

// The browser's name for language `code` in language `inCode`, or null when it doesn't know it
const namers = new Map<string, Intl.DisplayNames | null>();
function nameOf(code: string, inCode: string) {
  const loc = tagOf(inCode);
  // the German variants by the country ("Deutsch (Österreich)"), not as a dialect ("Österreichisches Deutsch")
  const standard = !!germanOfTag(code), key = loc + (standard ? '|standard' : '');
  if (!namers.has(key)) {
    let dn: Intl.DisplayNames | null = null;
    try {
      dn = new Intl.DisplayNames([loc], { type: 'language', fallback: 'none', ...(standard ? { languageDisplay: 'standard' as const } : {}) });
      if (dn.resolvedOptions().locale.split('-')[0] !== loc.split('-')[0]) dn = null; // it fell back to another language
    } catch { dn = null; }
    namers.set(key, dn);
  }
  try {
    const n = namers.get(key) && namers.get(key)!.of(tagOf(code));
    return n ? n.charAt(0).toLocaleUpperCase(loc) + n.slice(1) : null;
  } catch { return null; }
}
// A language's name in the app's language, and in its own
const label = (code: string) => (lang === 'en' ? LANGS[code] : nameOf(code, lang) || LANGS[code]);
const ownName = (code: string) => (code === 'en' ? 'English' : nameOf(code, code));
const fold = (s: string) => s.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase();

function showValue() {
  rowValue.textContent = ownName(lang) || LANGS[lang];
  rowValue.lang = tagOf(lang);
}

function rowFor(code: string, group: string) {
  const lab = document.createElement('label');
  lab.className = 'set-row lang-row';
  const text = document.createElement('span');
  text.className = 'set-text';
  const b = document.createElement('b');
  b.textContent = label(code);
  text.append(b);
  const own = ownName(code);
  if (own && fold(own) !== fold(b.textContent)) {
    const small = document.createElement('small');
    small.lang = tagOf(code);
    small.dir = 'auto';
    small.textContent = own;
    text.append(small);
  }
  const input = document.createElement('input');
  input.type = 'radio';
  input.className = 'lang-check';
  input.name = 'appLang-' + group;
  input.value = code;
  input.checked = code === lang;
  lab.dataset.find = fold([code, LANGS[code], b.textContent, own || ''].join(' '));
  lab.append(text, input);
  return lab;
}

// English, the phone's languages, the Swiss ones and the German of Germany and Austria first
function suggestions() {
  const out = ['en'];
  for (const t of navigator.languages || [navigator.language]) {
    const c = fromTag(t);
    if (c && !out.includes(c)) out.push(c);
  }
  for (const c of [lang, 'de-CH', 'fr', 'it', 'de-DE', 'de-AT']) if (!out.includes(c)) out.push(c);
  return out;
}

let listIn: string | null = null; // the language the list is written in
function renderList() {
  if (listIn === lang) {
    for (const i of picker.querySelectorAll<HTMLInputElement>('.lang-check')) i.checked = i.value === lang;
    return;
  }
  listIn = lang;
  let coll;
  try { coll = new Intl.Collator(tagOf(lang)); } catch { coll = new Intl.Collator('en'); }
  const rows = Object.keys(LANGS).map((c) => rowFor(c, 'all'));
  const name = (r: HTMLElement) => r.querySelector('b')!.textContent;
  rows.sort((a, b) => coll.compare(name(a), name(b)));
  sugGroup.replaceChildren(...suggestions().map((c) => rowFor(c, 'sug')));
  allGroup.replaceChildren(...rows);
}

function filter() {
  const q = fold(search.value.trim());
  let found = 0;
  for (const r of allGroup.children as HTMLCollectionOf<HTMLElement>) {
    r.hidden = !!q && !r.dataset.find!.includes(q);
    if (!r.hidden) found++;
  }
  sugHead.hidden = sugGroup.hidden = !!q;
  allHead.hidden = allGroup.hidden = !found;
  none.hidden = !!found;
}

let pickerOpen = false;
let closeTimer = 0;
function showPicker() {
  pickerOpen = true;
  search.value = '';
  renderList();
  filter();
  main.inert = true;
  picker.scrollTop = 0;
  picker.classList.add('open');
  picker.setAttribute('aria-hidden', 'false');
  back.focus({ preventScroll: true });
}
function hidePicker() {
  pickerOpen = false;
  clearTimeout(closeTimer);
  picker.classList.remove('open');
  picker.setAttribute('aria-hidden', 'true');
  main.inert = false;
  if (page.classList.contains('open')) row.focus({ preventScroll: true });
}
// The list is a layer of the app's Back stack at #settings/language (src/settings.ts sets onOpen and onClose once the
// app has loaded: Back closes it, and the address opens it)
const pickerLayer = {
  show: () => { if (!pickerOpen) showPicker(); },
  hide: () => { if (pickerOpen) hidePicker(); },
  onOpen: null as (() => void) | null,
  onClose: null as (() => void) | null,
};
function openPicker() {
  if (pickerOpen) return;
  showPicker();
  if (pickerLayer.onOpen) pickerLayer.onOpen();
}
function closePicker() {
  if (!pickerOpen) return;
  hidePicker();
  if (pickerLayer.onClose) pickerLayer.onClose();
}

function choose(code: string) {
  if (code === lang || !LANGS[code]) return;
  lang = code;
  KEY.set(code); // (blocked: this visit only)
  apply();
  showValue();
  for (const i of picker.querySelectorAll<HTMLInputElement>('.lang-check')) i.checked = i.value === lang;
  clearTimeout(closeTimer);
  closeTimer = setTimeout(() => { if (pickerOpen) closePicker(); }, 350); // a moment to see the tick move
}

row.addEventListener('click', openPicker);
back.addEventListener('click', closePicker);
search.addEventListener('input', filter);
picker.addEventListener('change', (e) => { if ((e.target as HTMLInputElement).classList.contains('lang-check')) choose((e.target as HTMLInputElement).value); });
picker.addEventListener('keydown', (e) => {
  if (e.key !== 'Escape' || (e.target === search && search.value)) return; // Escape first clears the search
  e.stopPropagation(); // not the settings page's Escape
  closePicker();
});

const appLang = {
  /** The list of languages in Settings, for the Back stack (src/settings.ts). */
  picker: pickerLayer,
  /** The app's language as Google Translate names it ('en', 'zh-CN', 'iw', …), German as its variant: 'de-CH',
   *  'de-DE', 'de-AT'. */
  get code(): string { return lang; },
  /** The locale numbers, dates and money are written in (src/locale.ts): the German variant's own, French and
   *  Italian as in Switzerland; any other language the app's Swiss default, as before. */
  get locale(): string { return germanOfTag(lang) ? lang : lang === 'fr' || lang === 'it' ? `${lang}-CH` : 'de-CH'; },
  /** `text` in the app's language, to `cb` (at once in English): for words that are only said, never shown, such as
   *  what a screen reader is told (src/announce.ts), which the page's translation does not see. country: of the stop
   *  whose boarding point the text names (src/platform-word.ts), whose word it is then said in. */
  say: (text: string, cb: (t: string) => void, country: string | null = null) => { if (lang === 'en' || !worth(text)) cb(text); else translate(text, cb, country); },
  /** The language to ask a service for: the app's language (without region: 'de', 'zh') when it is among the
   *  ones the service offers (['de', 'fr', 'it', 'en']), else `fallback` ('en' when left out). */
  pick: (offered: readonly string[], fallback = 'en'): string => {
    const base = tagOf(lang).split('-')[0];
    return offered.includes(base) ? base : fallback;
  },
};
window.APP_LANG = appLang;
declare global {
  /** The language the app is shown in: translate.js is a plain script beside the page's modules (index.html). */
  var APP_LANG: typeof appLang | undefined; // undefined when translate.js did not load: the app is then in English
}
export {}; // (a module for TypeScript, for the declaration above; the build makes it a plain script)

showValue();
if (lang !== 'en') apply();
