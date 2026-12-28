import { jsonKey, textKey } from './store.ts';
import { LANGUAGE } from './storage-names.ts';
import { mk } from './dom.ts';
import { NUM, phrases, unitsOnly } from './phrases.ts';

const KEY = textKey(LANGUAGE),
  CACHE_MAX = 4000,
  ENDPOINT = 'https://translate.googleapis.com/translate_a/t?client=gtx&sl=en&tl=';
const CACHE_KEY = jsonKey<{ lang: string; items: [string, string][] } | null>('app-translations', {
  clean: (v) =>
    v && typeof v === 'object' && Array.isArray((v as { items?: unknown }).items)
      ? (v as { lang: string; items: [string, string][] })
      : null,
  default: () => null,
});

const LANGS: Record<string, string> = Object.fromEntries(
  (
    'ab:Abkhaz|ace:Acehnese|ach:Acholi|aa:Afar|af:Afrikaans|sq:Albanian|alz:Alur|am:Amharic|ar:Arabic|hy:Armenian|as:Assamese|av:Avar|awa:Awadhi|ay:Aymara|' +
    'az:Azerbaijani|ban:Balinese|bal:Baluchi|bm:Bambara|bci:Baoulé|ba:Bashkir|eu:Basque|btx:Batak Karo|bts:Batak Simalungun|bbc:Batak Toba|be:Belarusian|bem:Bemba|' +
    'bn:Bengali|bew:Betawi|bho:Bhojpuri|bik:Bikol|bs:Bosnian|br:Breton|bg:Bulgarian|bua:Buryat|yue:Cantonese|ca:Catalan|ceb:Cebuano|ch:Chamorro|ce:Chechen|' +
    'ny:Chichewa|zh-CN:Chinese (Simplified)|zh-TW:Chinese (Traditional)|chk:Chuukese|cv:Chuvash|co:Corsican|crh:Crimean Tatar (Cyrillic)|crh-Latn:Crimean Tatar (Latin)|' +
    'hr:Croatian|cs:Czech|da:Danish|fa-AF:Dari|dv:Dhivehi|din:Dinka|doi:Dogri|dov:Dombe|nl:Dutch|dyu:Dyula|dz:Dzongkha|en:English|eo:Esperanto|et:Estonian|ee:Ewe|' +
    'fo:Faroese|fj:Fijian|tl:Filipino|fi:Finnish|fon:Fon|fr:French|fr-CA:French (Canada)|fy:Frisian|fur:Friulian|ff:Fulani|gaa:Ga|gl:Galician|ka:Georgian|de:German|' +
    'el:Greek|gn:Guarani|gu:Gujarati|ht:Haitian Creole|cnh:Hakha Chin|ha:Hausa|haw:Hawaiian|iw:Hebrew|hil:Hiligaynon|hi:Hindi|hmn:Hmong|hu:Hungarian|hrx:Hunsrik|' +
    'iba:Iban|is:Icelandic|ig:Igbo|ilo:Ilocano|id:Indonesian|iu-Latn:Inuktut (Latin)|iu:Inuktut (Syllabics)|ga:Irish|it:Italian|jam:Jamaican Patois|ja:Japanese|' +
    'jw:Javanese|kac:Jingpo|kl:Kalaallisut|kn:Kannada|kr:Kanuri|pam:Kapampangan|kk:Kazakh|kha:Khasi|km:Khmer|cgg:Kiga|kg:Kikongo|rw:Kinyarwanda|ktu:Kituba|' +
    'trp:Kokborok|kv:Komi|gom:Konkani|ko:Korean|kri:Krio|ku:Kurdish (Kurmanji)|ckb:Kurdish (Sorani)|ky:Kyrgyz|lo:Lao|ltg:Latgalian|la:Latin|lv:Latvian|lij:Ligurian|' +
    'li:Limburgish|ln:Lingala|lt:Lithuanian|lmo:Lombard|lg:Luganda|luo:Luo|lb:Luxembourgish|mk:Macedonian|mad:Madurese|mai:Maithili|mak:Makassar|mg:Malagasy|ms:Malay|' +
    'ms-Arab:Malay (Jawi)|ml:Malayalam|mt:Maltese|mam:Mam|gv:Manx|mi:Maori|mr:Marathi|mh:Marshallese|mwr:Marwadi|mfe:Mauritian Creole|chm:Meadow Mari|' +
    'mni-Mtei:Meiteilon (Manipuri)|min:Minang|lus:Mizo|mn:Mongolian|my:Myanmar (Burmese)|nhe:Nahuatl (Eastern Huasteca)|ndc-ZW:Ndau|nr:Ndebele (South)|' +
    'new:Nepalbhasa (Newari)|ne:Nepali|bm-Nkoo:NKo|no:Norwegian|nus:Nuer|oc:Occitan|or:Odia (Oriya)|om:Oromo|os:Ossetian|pag:Pangasinan|pap:Papiamento|ps:Pashto|' +
    'fa:Persian|pl:Polish|pt:Portuguese (Brazil)|pt-PT:Portuguese (Portugal)|pa:Punjabi (Gurmukhi)|pa-Arab:Punjabi (Shahmukhi)|qu:Quechua|kek:Qʼeqchiʼ|rom:Romani|' +
    'ro:Romanian|rn:Rundi|ru:Russian|se:Sami (North)|sm:Samoan|sg:Sango|sa:Sanskrit|sat-Latn:Santali (Latin)|sat:Santali (Ol Chiki)|gd:Scots Gaelic|nso:Sepedi|' +
    'sr:Serbian|st:Sesotho|crs:Seychellois Creole|shn:Shan|sn:Shona|scn:Sicilian|szl:Silesian|sd:Sindhi|si:Sinhala|sk:Slovak|sl:Slovenian|so:Somali|es:Spanish|' +
    'su:Sundanese|sus:Susu|sw:Swahili|ss:Swati|sv:Swedish|ty:Tahitian|tg:Tajik|ber-Latn:Tamazight|ber:Tamazight (Tifinagh)|ta:Tamil|tt:Tatar|te:Telugu|tet:Tetum|' +
    'th:Thai|bo:Tibetan|ti:Tigrinya|tiv:Tiv|tpi:Tok Pisin|to:Tongan|lua:Tshiluba|ts:Tsonga|tn:Tswana|tcy:Tulu|tum:Tumbuka|tr:Turkish|tk:Turkmen|tyv:Tuvan|ak:Twi|' +
    'udm:Udmurt|uk:Ukrainian|ur:Urdu|ug:Uyghur|uz:Uzbek|ve:Venda|vec:Venetian|vi:Vietnamese|war:Waray|cy:Welsh|wo:Wolof|xh:Xhosa|sah:Yakut|yi:Yiddish|yo:Yoruba|' +
    'yua:Yucatec Maya|zap:Zapotec|zu:Zulu'
  )
    .split('|')
    .map((s) => s.split(':')),
);
const TAGS: Record<string, string> = {
  iw: 'he',
  jw: 'jv',
  'zh-CN': 'zh-Hans',
  'zh-TW': 'zh-Hant',
  pt: 'pt-BR',
  'ndc-ZW': 'ndc',
};
const ALIAS: Record<string, string> = { he: 'iw', jv: 'jw', nb: 'no', nn: 'no', fil: 'tl', mni: 'mni-Mtei' };
const RTL = new Set('ar iw fa fa-AF ur ps sd ug yi dv ckb pa-Arab ms-Arab bal bm-Nkoo'.split(' ')),
  OWN = new Set(['de', 'fr', 'it']);
const SKIP = 'script, style, noscript, template, svg, canvas, textarea, code, [translate="no"], .notranslate',
  NAME_LABELS = '.place-pin';
const NAMES =
  '.results .title, .results .subtitle, .place-pin > span, .pf-name > b, .pf-to, .pf-dot, .tl-name, ' +
  '.tl-name > strong, .sheet-title h1, .badge, .j-badge, .plat > b, .route-veh, .ps-name, .ps-card-title, ' +
  '.ps-mapcard .ev-caption > strong, .stand-dir b, .ride-head, .stop-name, .coach-cell > small';
const ATTRS = ['placeholder', 'aria-label', 'aria-valuetext', 'title', 'alt'];
const ENTITIES: Record<string, string> = { amp: '&', lt: '<', gt: '>', quot: '"', '#39': "'" };
const FIXES: Record<string, [RegExp, string][]> = {
  de: [
    [/ß/g, 'ss'],
    [/\bBucht\b/g, 'Kante'],
    [/\bBuchten\b/g, 'Kanten'],
    [/\bFahrkarte(n?)\b/g, 'Billett$1'],
    [/\bWanderung\b/g, 'Fussweg'],
    [/\bFahrrad\b/g, 'Velo'],
    [/\bFahrräder\b/g, 'Velos'],
    [/\bBahnsteig\b/g, 'Gleis'],
  ],
  fr: [
    [/\bBaie\b/g, 'Quai'],
    [/\bbaie\b/g, 'quai'],
    [/\bplate-forme\b/g, 'voie'],
    [/\bPlate-forme\b/g, 'Voie'],
  ],
  it: [
    [/\bBaia\b/g, 'Corsia'],
    [/\bbaia\b/g, 'corsia'],
    [/\bpiattaforma\b/g, 'binario'],
    [/\bPiattaforma\b/g, 'Binario'],
  ],
};
const tagOf = (c: string) => TAGS[c] || c,
  worth = (s: string) => s.length < 4500 && /\p{L}/u.test(s),
  skipped = (el: Element | null) => !el || !!el.closest(SKIP);
const fold = (s: string) => s.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase();
function fromTag(t: string | null) {
  if (!t) return null;
  if (LANGS[t]) return t;
  const base = t.split('-')[0].toLowerCase();
  return base === 'zh' ? (/hant|-tw|-hk|-mo/i.test(t) ? 'zh-TW' : 'zh-CN') : ALIAS[base] || (LANGS[base] ? base : null);
}

interface Shown {
  src: string;
  shown: string;
  gen: number;
}
/** With ?look=13 (docs/look-13.md) what has no words of its own is put together from those there are. */
const isNew = document.documentElement.dataset?.look !== undefined;
declare const __I18N__: string | undefined;
const ownBase = (document.currentScript as HTMLScriptElement | null)?.src || location.href;
let lang = fromTag(KEY.get()) || 'en',
  gen = 0,
  flushTimer = 0,
  saveTimer = 0,
  retryTimer = 0,
  failed = false,
  listIn: string | null = null,
  pickerOpen = false,
  closeTimer = 0;
let observer: MutationObserver | null = null,
  ownLoading: Promise<void> | null = null,
  ownFailed = false,
  kept: (() => void)[] = [];
let own = new Map<string, string>(),
  composed: ReturnType<typeof phrases> | null = null,
  ownSaid: Set<string> | null = null,
  cache = new Map<string, string>(),
  waiting = new Map<string, ((t: string) => void)[]>(),
  queue: string[] = [];
const texts = new WeakMap<Text, Shown>(),
  attrs = new WeakMap<Element, Record<string, Shown>>(),
  namers = new Map<string, Intl.DisplayNames | null>();
const fixed = (t: string) => (FIXES[lang] || []).reduce((s, [re, to]) => s.replace(re, to), t);

function visitSlot(
  cur: string,
  rec: Shown | undefined,
  save: (r: Shown | null) => void,
  check: (r: Shown) => boolean,
  applyVal: (v: string) => void,
) {
  let src = cur;
  if (rec && cur === rec.shown) {
    if (rec.gen === gen) return;
    src = rec.src;
  }
  if (lang === 'en' || !worth(src)) {
    save(null);
    if (cur !== src) applyVal(src);
    return;
  }
  const r: Shown = { src, shown: cur, gen };
  save(r);
  translate(src, (t) => {
    if (!check(r)) return;
    r.shown = t;
    applyVal(t);
  });
}
const visitText = (node: Text) =>
  visitSlot(
    node.data,
    texts.get(node),
    (r) => (r ? texts.set(node, r) : texts.delete(node)),
    (r) => texts.get(node) === r && node.data === r.shown,
    (v) => {
      if (node.data !== v) node.data = v;
    },
  );
function visitAttr(el: Element, name: string) {
  const v = el.getAttribute(name);
  let recs = attrs.get(el);
  if (v == null) return void (recs?.[name] && delete recs[name]);
  visitSlot(
    v,
    recs?.[name],
    (r) => {
      if (!r) return void (recs?.[name] && delete recs[name]);
      (recs ||= attrs.set(el, {}).get(el)!)[name] = r;
    },
    (r) => recs?.[name] === r && el.getAttribute(name) === r.shown,
    (t) => {
      if (el.getAttribute(name) !== t) el.setAttribute(name, t);
    },
  );
}
const visitEl = (el: Element) => {
  if (!el.matches(NAME_LABELS)) for (const a of ATTRS) if (el.hasAttribute(a)) visitAttr(el, a);
};
function scan(root: Node) {
  if (root.nodeType === Node.TEXT_NODE) {
    if (!skipped(root.parentElement) && !root.parentElement!.matches(NAMES)) visitText(root as Text);
    return;
  }
  if (root.nodeType !== Node.ELEMENT_NODE || skipped(root as Element)) return;
  visitEl(root as Element);
  const walk = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
    acceptNode: (n) =>
      n.nodeType === Node.ELEMENT_NODE && (n as Element).matches(SKIP)
        ? NodeFilter.FILTER_REJECT
        : NodeFilter.FILTER_ACCEPT,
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
    } else {
      const recs = attrs.get(n as Element);
      for (const a in recs)
        if ((n as Element).getAttribute(a) === recs[a].shown && recs[a].shown !== recs[a].src)
          (n as Element).setAttribute(a, recs[a].src);
    }
  }
}
function observe() {
  if (observer) return;
  observer = new MutationObserver((list) => {
    for (const m of list) {
      if (m.type === 'childList') m.addedNodes.forEach(scan);
      else if (m.type === 'characterData') scan(m.target);
      else if (!skipped(m.target as Element) && !(m.target as Element).matches(NAME_LABELS))
        visitAttr(m.target as Element, m.attributeName!);
    }
  });
  observer.observe(document.body, {
    subtree: true,
    childList: true,
    characterData: true,
    attributes: true,
    attributeFilter: ATTRS,
  });
}
function translate(src: string, cb: (t: string) => void, keep = false) {
  const [, lead, core, trail] = /^(\s*)([\s\S]*?)(\s*)$/.exec(src)!,
    nums: string[] = [],
    masked = core.replace(NUM, (n) => `{${nums.push(n)}}`);
  if (unitsOnly(masked)) return;
  const done = (t: string) => cb(lead + t + trail);
  if (isNew && ownLoading) return void ownLoading.then(() => translate(src, cb, keep));
  const whole = isNew && own.size ? (composed ??= phrases(own, lang))(core) : null;
  if (whole !== null) return done(whole);
  // (a text the app read back from its own page, as the names of the map's layers are, is said already)
  if (isNew && own.size && (ownSaid ??= new Set(own.values())).has(core)) return done(core);
  ask(
    masked,
    (t) => {
      const out = !nums.length
        ? t
        : nums.every((_, i) => t.split(`{${i + 1}}`).length === 2)
          ? t.replace(/\{(\d+)\}/g, (m, i) => nums[i - 1] ?? m)
          : null;
      if (out != null) done(out);
      else ask(core, done, keep);
    },
    keep,
  );
}
function loadOwn() {
  [own, composed, ownSaid, ownLoading, ownFailed] = [new Map(), null, null, null, false];
  if (!OWN.has(lang)) return;
  const want = lang,
    dir = typeof __I18N__ === 'string' ? __I18N__ : 'src/i18n';
  // (gone, after a deploy: asking again does not bring it, so Google translates; any other failure is tried again in retry())
  const p = fetch(new URL(`${dir}/${want}.json`, ownBase))
    .then((r) => {
      if (r.status === 404 || r.status === 410) return {};
      if (!r.ok) throw new Error(`HTTP ${r.status}`);
      return r.json();
    })
    .catch(() => null)
    .then((o: Record<string, string> | null) => {
      if (lang !== want || ownLoading !== p) return;
      // (a word the new look has as the iPhone app says it, with "look:" before its key; the old look keeps its own)
      const all = Object.entries(o || {}),
        isLook = ([k]: [string, string]) => k.startsWith('look:');
      [own, composed, ownSaid, ownLoading, ownFailed] = [
        new Map([
          ...all.filter((e) => !isLook(e)),
          ...(isNew ? all.filter(isLook).map(([k, t]): [string, string] => [k.slice(5), t]) : []),
        ]),
        null,
        null,
        null,
        !o,
      ];
      if (ownFailed) setFailed(true);
      else kept.splice(0).forEach((again) => again());
    });
  ownLoading = p;
}
/** A "{1}" in a text say() is given is the caller's own (a name to put in), left as it is.
 * `keep`: asked by APP_LANG.say(), which retry()'s scan of the page does not ask again: answered once `own` is in. */
function ask(text: string, cb: (t: string) => void, keep = false) {
  if (ownLoading) return void ownLoading.then(() => ask(text, cb, keep));
  if (ownFailed) return void (keep && kept.push(() => ask(text, cb, keep))); // English until the app's own words are in: Google's are not the Swiss ones
  const hit = own.get(text) ?? cache.get(text);
  if (hit !== undefined) return cb(hit);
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
  let batch: string[] = [],
    chars = 0;
  for (const text of all) {
    if (batch.length && (batch.length >= 100 || chars + text.length > 4500)) {
      void send(batch);
      [batch, chars] = [[], 0];
    }
    batch.push(text);
    chars += text.length;
  }
  if (batch.length) void send(batch);
}
async function send(batch: string[]) {
  const g = gen,
    w = waiting,
    body = new URLSearchParams();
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
    cbs?.forEach((cb) => {
      try {
        cb(t);
      } catch (e) {
        console.error(e);
      }
    });
  });
  if (!saveTimer)
    saveTimer = setTimeout(() => {
      saveTimer = 0;
      if (lang !== 'en') CACHE_KEY.set({ lang, items: [...cache].slice(-CACHE_MAX) });
    }, 1500);
  setFailed(false);
}
function setFailed(v: boolean) {
  if (failed === v) return;
  failed = v;
  status.textContent = v
    ? 'Translations can’t be loaded right now, so some text is still in English. The app tries again by itself.'
    : '';
  if (v && !retryTimer) retryTimer = setTimeout(retry, 20000);
}
function retry() {
  clearTimeout(retryTimer);
  retryTimer = 0;
  if (!failed || lang === 'en') return;
  setFailed(false);
  [gen, waiting] = [gen + 1, new Map()];
  if (ownFailed) loadOwn();
  scan(document.body);
  observer!.takeRecords();
}
window.addEventListener('online', retry);
function apply() {
  [gen, waiting, queue, kept] = [gen + 1, new Map(), [], []];
  setFailed(false);
  document.documentElement.lang = tagOf(lang);
  document.documentElement.classList.toggle('tr-rtl', RTL.has(lang));
  if (observer) restore();
  if (lang === 'en') return void observer?.takeRecords();
  cache = new Map();
  try {
    const saved = CACHE_KEY.get();
    if (saved?.lang === lang) cache = new Map(saved.items.map(([en, t]) => [en, fixed(t)]));
  } catch {}
  loadOwn();
  observe();
  scan(document.body);
  observer!.takeRecords();
}

const $id = <T extends HTMLElement = HTMLElement>(id: string) => document.getElementById(id) as T;
const page = $id('settingsPage'),
  main = page.querySelector<HTMLElement>('.set-inner')!;
const row = $id('setLangBtn'),
  rowValue = $id('setLangVal'),
  picker = $id('langPage'),
  back = $id('langBack');
const search = $id<HTMLInputElement>('langSearch'),
  sugHead = $id('langSugHead'),
  sugGroup = $id('langSug');
const allHead = $id('langAllHead'),
  allGroup = $id('langAll'),
  none = $id('langNone'),
  status = $id('langStatus');

function nameOf(code: string, inCode: string) {
  const loc = tagOf(inCode);
  if (!namers.has(loc)) {
    let dn: Intl.DisplayNames | null = null;
    try {
      dn = new Intl.DisplayNames([loc], { type: 'language', fallback: 'none' });
      if (dn.resolvedOptions().locale.split('-')[0] !== loc.split('-')[0]) dn = null;
    } catch {
      dn = null;
    }
    namers.set(loc, dn);
  }
  try {
    const n = namers.get(loc)?.of(tagOf(code));
    return n ? n.charAt(0).toLocaleUpperCase(loc) + n.slice(1) : null;
  } catch {
    return null;
  }
}
const label = (code: string) => (lang === 'en' ? LANGS[code] : nameOf(code, lang) || LANGS[code]);
const ownName = (code: string) => (code === 'en' ? 'English' : nameOf(code, code));
const showValue = () => Object.assign(rowValue, { textContent: ownName(lang) || LANGS[lang], lang: tagOf(lang) });
const syncChecks = () => {
  for (const i of picker.querySelectorAll<HTMLInputElement>('.lang-check')) i.checked = i.value === lang;
};
function rowFor(code: string, group: string) {
  const lab = mk('label', 'set-row lang-row'),
    text = mk('span', 'set-text'),
    b = mk('b', null, label(code)),
    ownLabel = ownName(code);
  text.append(
    b,
    ...(ownLabel && fold(ownLabel) !== fold(b.textContent!)
      ? [Object.assign(mk('small', null, ownLabel), { lang: tagOf(code), dir: 'auto' })]
      : []),
  );
  lab.dataset.find = fold([code, LANGS[code], b.textContent, ownLabel || ''].join(' '));
  lab.append(
    text,
    Object.assign(mk('input', 'lang-check'), {
      type: 'radio',
      name: 'appLang-' + group,
      value: code,
      checked: code === lang,
    }),
  );
  return lab;
}
function renderList() {
  if (listIn === lang) return syncChecks();
  listIn = lang;
  let coll: Intl.Collator;
  try {
    coll = new Intl.Collator(tagOf(lang));
  } catch {
    coll = new Intl.Collator('en');
  }
  const sug = [
    ...new Set([
      'en',
      ...(navigator.languages || [navigator.language]).map(fromTag).filter((c): c is string => !!c),
      lang,
      'de',
      'fr',
      'it',
    ]),
  ];
  const rows = Object.keys(LANGS)
    .map((c) => rowFor(c, 'all'))
    .sort((a, b) => coll.compare(a.querySelector('b')!.textContent!, b.querySelector('b')!.textContent!));
  sugGroup.replaceChildren(...sug.map((c) => rowFor(c, 'sug')));
  allGroup.replaceChildren(...rows);
}
function filter() {
  const q = fold(search.value.trim());
  let found = 0;
  for (const r of allGroup.children as HTMLCollectionOf<HTMLElement>)
    if (!(r.hidden = !!q && !r.dataset.find!.includes(q))) found++;
  sugHead.hidden = sugGroup.hidden = !!q;
  allHead.hidden = allGroup.hidden = !found;
  none.hidden = !!found;
}
function setPicker(open: boolean) {
  pickerOpen = open;
  clearTimeout(closeTimer);
  if (open) {
    search.value = '';
    renderList();
    filter();
    picker.scrollTop = 0;
  }
  main.inert = open;
  picker.classList.toggle('open', open);
  picker.setAttribute('aria-hidden', String(!open));
  if (open) back.focus({ preventScroll: true });
  else if (page.classList.contains('open')) row.focus({ preventScroll: true });
}
const pickerLayer = {
  show: () => {
    if (!pickerOpen) setPicker(true);
  },
  hide: () => {
    if (pickerOpen) setPicker(false);
  },
  onOpen: null as (() => void) | null,
  onClose: null as (() => void) | null,
};
const togglePicker = (open: boolean) => {
  if (pickerOpen === open) return;
  setPicker(open);
  (open ? pickerLayer.onOpen : pickerLayer.onClose)?.();
};
row.addEventListener('click', () => togglePicker(true));
back.addEventListener('click', () => togglePicker(false));
search.addEventListener('input', filter);
// An arrow key checks the next radio with a click like any other (so does a screen reader, without a pointer): only the
// key held down tells them apart. Arrows move the selection; Enter, Space (a click) or a tap applies it.
let arrowDown = false;
function choose(t: HTMLInputElement) {
  if (!t.classList.contains('lang-check') || t.value === lang || !LANGS[t.value]) return;
  lang = t.value;
  KEY.set(lang);
  apply();
  showValue();
  syncChecks();
  clearTimeout(closeTimer);
  closeTimer = setTimeout(() => togglePicker(false), 350);
}
picker.addEventListener('click', (e) => {
  if (!arrowDown) choose(e.target as HTMLInputElement);
});
for (const type of ['keyup', 'pointerdown'])
  picker.addEventListener(type, () => {
    arrowDown = false;
  });
picker.addEventListener('keydown', (e) => {
  arrowDown = e.key.startsWith('Arrow');
  if (e.key === 'Enter') choose(e.target as HTMLInputElement);
  if (e.key !== 'Escape') return;
  e.stopPropagation(); // (Settings closes on it)
  if (e.target === search && search.value) return ((search.value = ''), filter());
  togglePicker(false);
});

const appLang = {
  picker: pickerLayer,
  get code(): string {
    return lang;
  },
  say: (text: string, cb: (t: string) => void) =>
    lang === 'en' || !worth(text) ? cb(text) : translate(text, cb, true),
  /** The English of an attribute that shows its translation (else the attribute as it is). */
  source: (el: Element, name: string): string =>
    ((v, r) => (r && r.shown === v ? r.src : v))(el.getAttribute(name) ?? '', attrs.get(el)?.[name]),
  pick: (offered: readonly string[], fallback = 'en'): string =>
    ((b) => (offered.includes(b) ? b : fallback))(tagOf(lang).split('-')[0]),
};
const prevPicker = window.APP_LANG?.picker;
if (prevPicker) {
  if (prevPicker.onOpen) pickerLayer.onOpen = prevPicker.onOpen;
  if (prevPicker.onClose) pickerLayer.onClose = prevPicker.onClose;
}
window.APP_LANG = appLang;
declare global {
  var APP_LANG: typeof appLang | undefined;
}
export {};
showValue();
if (lang !== 'en') apply();
if ((window as unknown as { __openLangPicker?: boolean }).__openLangPicker) {
  delete (window as unknown as { __openLangPicker?: boolean }).__openLangPicker;
  togglePicker(true);
}
