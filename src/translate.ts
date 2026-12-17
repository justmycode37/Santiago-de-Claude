// Live DOM translator (bundled Swiss DE/FR/IT tables + Google Translate fallback) and language picker.
import { jsonKey, textKey } from './store.ts';
import { LANGUAGE } from './storage-names.ts';

const KEY = textKey(LANGUAGE);
const CACHE_KEY = jsonKey<{ lang: string; items: [string, string][] } | null>('app-translations', {
  clean: (v) => (v && typeof v === 'object' && Array.isArray((v as { items?: unknown }).items) ? (v as { lang: string; items: [string, string][] }) : null),
  default: () => null,
});
const CACHE_MAX = 4000;
const ENDPOINT = 'https://translate.googleapis.com/translate_a/t?client=gtx&sl=en&tl=';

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
  fur: 'Friulian', ff: 'Fulani', gaa: 'Ga', gl: 'Galician', ka: 'Georgian', de: 'German', el: 'Greek',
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
  yua: 'Yucatec Maya', zap: 'Zapotec', zu: 'Zulu',
};

const TAGS: Record<string, string> = { iw: 'he', jw: 'jv', 'zh-CN': 'zh-Hans', 'zh-TW': 'zh-Hant', pt: 'pt-BR', 'ndc-ZW': 'ndc' };
const ALIAS: Record<string, string> = { he: 'iw', jv: 'jw', nb: 'no', nn: 'no', fil: 'tl', mni: 'mni-Mtei' };
const RTL = new Set(['ar', 'iw', 'fa', 'fa-AF', 'ur', 'ps', 'sd', 'ug', 'yi', 'dv', 'ckb', 'pa-Arab', 'ms-Arab', 'bal', 'bm-Nkoo']);
const OWN = new Set(['de', 'fr', 'it']);
const SKIP = 'script, style, noscript, template, svg, canvas, textarea, code, [translate="no"], .notranslate';
const NAMES = '.results .title, .results .subtitle, .place-pin > span, .pf-name > b, .pf-to, .pf-dot, .tl-name, .tl-name > strong, .sheet-title h1, .badge, .j-badge, .plat > b, .route-veh, .ps-name, .ps-card-title, .ps-mapcard .ev-caption > strong, .stand-dir b, .ride-head, .stop-name, .coach-cell > small';
const NAME_LABELS = '.place-pin';
const ATTRS = ['placeholder', 'aria-label', 'aria-valuetext', 'title', 'alt'];
const NUM = /(?<![\p{L}\d])\d+(?:[.,:'’]\d+)*(?![\p{L}\d])/gu;
const UNITS = /(?<![\p{L}])(?:m|km|min|h|s|CHF|kg|kWh|km\/h)(?![\p{L}])/gu;
const ENTITIES: Record<string, string> = { amp: '&', lt: '<', gt: '>', quot: '"', '#39': "'" };
const FIXES: Record<string, [RegExp, string][]> = {
  de: [[/ß/g, 'ss'], [/\bBucht\b/g, 'Kante'], [/\bBuchten\b/g, 'Kanten'], [/\bFahrkarte(n?)\b/g, 'Billett$1'],
    [/\bWanderung\b/g, 'Fussweg'], [/\bFahrrad\b/g, 'Velo'], [/\bFahrräder\b/g, 'Velos'], [/\bBahnsteig\b/g, 'Gleis']],
  fr: [[/\bBaie\b/g, 'Quai'], [/\bbaie\b/g, 'quai'], [/\bplate-forme\b/g, 'voie'], [/\bPlate-forme\b/g, 'Voie']],
  it: [[/\bBaia\b/g, 'Corsia'], [/\bbaia\b/g, 'corsia'], [/\bpiattaforma\b/g, 'binario'], [/\bPiattaforma\b/g, 'Binario']],
};

const tagOf = (code: string) => TAGS[code] || code;
const worth = (s: string) => s.length < 4500 && /\p{L}/u.test(s);
const skipped = (el: Element | null) => !el || !!el.closest(SKIP);
const unitsOnly = (masked: string) => !/\p{L}/u.test(masked.replace(/\{\d+\}/g, '').replace(UNITS, '')) || /^[\p{Lu}\d{}\s·/-]{1,8}$/u.test(masked);
const fold = (s: string) => s.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase();

function fromTag(t: string | null) {
  if (!t) return null;
  if (LANGS[t]) return t;
  const base = t.split('-')[0].toLowerCase();
  if (base === 'zh') return /hant|-tw|-hk|-mo/i.test(t) ? 'zh-TW' : 'zh-CN';
  return ALIAS[base] || (LANGS[base] ? base : null);
}

interface Shown { src: string; shown: string; gen: number }
declare const __I18N__: string | undefined;
const ownBase = (document.currentScript as HTMLScriptElement | null)?.src || location.href;

let lang = fromTag(KEY.get()) || 'en';
let gen = 0;
let observer: MutationObserver | null = null;
let own = new Map<string, string>();
let ownLoading: Promise<void> | null = null;
let cache = new Map<string, string>();
let waiting = new Map<string, ((t: string) => void)[]>();
let queue: string[] = [];
let flushTimer = 0;
let saveTimer = 0;
let retryTimer = 0;
let failed = false;

const texts = new WeakMap<Text, Shown>();
const attrs = new WeakMap<Element, Record<string, Shown>>();
const fixed = (t: string) => (FIXES[lang] || []).reduce((s, [re, to]) => s.replace(re, to), t);

function visitText(node: Text) {
  const rec = texts.get(node);
  let src = node.data;
  if (rec && src === rec.shown) {
    if (rec.gen === gen) return;
    src = rec.src;
  }
  if (lang === 'en' || !worth(src)) {
    texts.delete(node);
    if (node.data !== src) node.data = src;
    return;
  }
  const r = { src, shown: node.data, gen };
  texts.set(node, r);
  translate(src, (t) => {
    if (texts.get(node) !== r || node.data !== r.shown) return;
    r.shown = t;
    if (node.data !== t) node.data = t;
  });
}

function visitAttr(el: Element, name: string) {
  const v = el.getAttribute(name);
  let recs = attrs.get(el);
  const rec = recs?.[name];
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
  });
}

function visitEl(el: Element) {
  if (!el.matches(NAME_LABELS)) for (const a of ATTRS) if (el.hasAttribute(a)) visitAttr(el, a);
}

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

function restore() {
  const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
  for (let n: Node | null = walk.currentNode; n; n = walk.nextNode()) {
    if (n.nodeType === Node.TEXT_NODE) {
      const r = texts.get(n as Text);
      if (r && (n as Text).data === r.shown && (n as Text).data !== r.src) (n as Text).data = r.src;
      continue;
    }
    const recs = attrs.get(n as Element);
    if (recs) {
      for (const a in recs) {
        if ((n as Element).getAttribute(a) === recs[a].shown && recs[a].shown !== recs[a].src) (n as Element).setAttribute(a, recs[a].src);
      }
    }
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

function unmask(t: string, nums: string[]) {
  for (let i = 1; i <= nums.length; i++) if (t.split(`{${i}}`).length !== 2) return null;
  return t.replace(/\{(\d+)\}/g, (m, i) => nums[i - 1] ?? m);
}

function translate(src: string, cb: (t: string) => void) {
  const [, lead, core, trail] = /^(\s*)([\s\S]*?)(\s*)$/.exec(src)!;
  const nums: string[] = [];
  const masked = core.replace(NUM, (n) => `{${nums.push(n)}}`);
  if (unitsOnly(masked)) return;
  const done = (t: string) => cb(lead + t + trail);
  ask(masked, (t) => {
    const out = nums.length ? unmask(t, nums) : t;
    if (out != null) done(out);
    else ask(core, done);
  });
}

function loadOwn() {
  own = new Map();
  ownLoading = null;
  if (!OWN.has(lang)) return;
  const want = lang;
  const dir = typeof __I18N__ === 'string' ? __I18N__ : 'src/i18n';
  const p: Promise<void> = fetch(new URL(`${dir}/${want}.json`, ownBase))
    .then((r) => (r.ok ? r.json() : {}))
    .catch(() => ({}))
    .then((o: Record<string, string>) => {
      if (lang !== want || ownLoading !== p) return;
      own = new Map(Object.entries(o));
      ownLoading = null;
    });
  ownLoading = p;
}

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
  let batch: string[] = [];
  let chars = 0;
  for (const text of all) {
    if (batch.length && (batch.length >= 100 || chars + text.length > 4500)) { void send(batch); batch = []; chars = 0; }
    batch.push(text);
    chars += text.length;
  }
  if (batch.length) void send(batch);
}

async function send(batch: string[]) {
  const g = gen;
  const w = waiting;
  const body = new URLSearchParams();
  batch.forEach((t) => body.append('q', t));
  let out: unknown[];
  try {
    const res = await fetch(ENDPOINT + encodeURIComponent(lang), { method: 'POST', body });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    out = await res.json();
    if (!Array.isArray(out) || out.length !== batch.length) throw new Error('unexpected answer');
  } catch {
    batch.forEach((text) => w.delete(text));
    if (g === gen) setFailed(true);
    return;
  }
  if (g !== gen) return;
  batch.forEach((text, i) => {
    const cbs = w.get(text);
    w.delete(text);
    let t = Array.isArray(out[i]) ? out[i][0] : out[i];
    if (typeof t !== 'string') return;
    t = fixed(t.replace(/&(amp|lt|gt|quot|#39);/g, (_, e) => ENTITIES[e]));
    cache.set(text, t);
    cbs?.forEach((cb) => { try { cb(t); } catch (e) { console.error(e); } });
  });
  saveCache();
  setFailed(false);
}

function loadCache() {
  cache = new Map();
  try {
    const saved = CACHE_KEY.get();
    if (saved && saved.lang === lang) cache = new Map(saved.items.map(([en, t]) => [en, fixed(t)]));
  } catch { /* ignore */ }
}

function saveCache() {
  if (saveTimer) return;
  saveTimer = setTimeout(() => {
    saveTimer = 0;
    if (lang !== 'en') CACHE_KEY.set({ lang, items: [...cache].slice(-CACHE_MAX) });
  }, 1500);
}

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

function apply() {
  gen++;
  waiting = new Map();
  queue = [];
  setFailed(false);
  document.documentElement.lang = tagOf(lang);
  document.documentElement.classList.toggle('tr-rtl', RTL.has(lang));
  if (observer) restore();
  if (lang === 'en') {
    observer?.takeRecords();
    return;
  }
  loadCache();
  loadOwn();
  observe();
  scan(document.body);
  observer!.takeRecords();
}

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

const namers = new Map<string, Intl.DisplayNames | null>();
function nameOf(code: string, inCode: string) {
  const loc = tagOf(inCode);
  if (!namers.has(loc)) {
    let dn: Intl.DisplayNames | null = null;
    try {
      dn = new Intl.DisplayNames([loc], { type: 'language', fallback: 'none' });
      if (dn.resolvedOptions().locale.split('-')[0] !== loc.split('-')[0]) dn = null;
    } catch { dn = null; }
    namers.set(loc, dn);
  }
  try {
    const n = namers.get(loc)?.of(tagOf(code));
    return n ? n.charAt(0).toLocaleUpperCase(loc) + n.slice(1) : null;
  } catch { return null; }
}

const label = (code: string) => (lang === 'en' ? LANGS[code] : nameOf(code, lang) || LANGS[code]);
const ownName = (code: string) => (code === 'en' ? 'English' : nameOf(code, code));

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
  const ownLabel = ownName(code);
  if (ownLabel && fold(ownLabel) !== fold(b.textContent)) {
    const small = document.createElement('small');
    small.lang = tagOf(code);
    small.dir = 'auto';
    small.textContent = ownLabel;
    text.append(small);
  }
  const input = document.createElement('input');
  input.type = 'radio';
  input.className = 'lang-check';
  input.name = 'appLang-' + group;
  input.value = code;
  input.checked = code === lang;
  lab.dataset.find = fold([code, LANGS[code], b.textContent, ownLabel || ''].join(' '));
  lab.append(text, input);
  return lab;
}

function suggestions() {
  const out = ['en'];
  for (const t of navigator.languages || [navigator.language]) {
    const c = fromTag(t);
    if (c && !out.includes(c)) out.push(c);
  }
  for (const c of [lang, 'de', 'fr', 'it']) if (!out.includes(c)) out.push(c);
  return out;
}

let listIn: string | null = null;
function renderList() {
  if (listIn === lang) {
    for (const i of picker.querySelectorAll<HTMLInputElement>('.lang-check')) i.checked = i.value === lang;
    return;
  }
  listIn = lang;
  let coll: Intl.Collator;
  try { coll = new Intl.Collator(tagOf(lang)); } catch { coll = new Intl.Collator('en'); }
  const rows = Object.keys(LANGS).map((c) => rowFor(c, 'all'));
  rows.sort((a, b) => coll.compare(a.querySelector('b')!.textContent!, b.querySelector('b')!.textContent!));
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

const pickerLayer = {
  show: () => { if (!pickerOpen) showPicker(); },
  hide: () => { if (pickerOpen) hidePicker(); },
  onOpen: null as (() => void) | null,
  onClose: null as (() => void) | null,
};

function openPicker() { if (!pickerOpen) { showPicker(); pickerLayer.onOpen?.(); } }
function closePicker() { if (pickerOpen) { hidePicker(); pickerLayer.onClose?.(); } }

function choose(code: string) {
  if (code === lang || !LANGS[code]) return;
  lang = code;
  KEY.set(code);
  apply();
  showValue();
  for (const i of picker.querySelectorAll<HTMLInputElement>('.lang-check')) i.checked = i.value === lang;
  clearTimeout(closeTimer);
  closeTimer = setTimeout(() => { if (pickerOpen) closePicker(); }, 350);
}

row.addEventListener('click', openPicker);
back.addEventListener('click', closePicker);
search.addEventListener('input', filter);
picker.addEventListener('change', (e) => {
  const t = e.target as HTMLInputElement;
  if (t.classList.contains('lang-check')) choose(t.value);
});
picker.addEventListener('keydown', (e) => {
  if (e.key !== 'Escape' || (e.target === search && search.value)) return;
  e.stopPropagation();
  closePicker();
});

const appLang = {
  picker: pickerLayer,
  get code(): string { return lang; },
  say: (text: string, cb: (t: string) => void) => { if (lang === 'en' || !worth(text)) cb(text); else translate(text, cb); },
  pick: (offered: readonly string[], fallback = 'en'): string => {
    const base = tagOf(lang).split('-')[0];
    return offered.includes(base) ? base : fallback;
  },
};
window.APP_LANG = appLang;
declare global {
  var APP_LANG: typeof appLang | undefined;
}
export {};

showValue();
if (lang !== 'en') apply();
