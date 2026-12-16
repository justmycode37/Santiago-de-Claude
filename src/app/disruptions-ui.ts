// The operators' service alerts on the page (docs/disruptions.md): a banner on a stop's departure board and on a
// journey's rides (a tap opens the whole text), a line on a journey's row, and the list "Disruptions" from the menu,
// of the map's area or around you. What is shown and when is in src/disruptions.ts; this draws it.
//
// Nothing is drawn while the engine has no alerts: an old engine (no "situations" feature, no `situations` in its
// answers) or one without the feed. The menu's button is there only while the feed answers (sxAvailable()).
//
// The alerts' texts come from the engine in the app's language when the feed has it (German, French, Italian,
// English): those are marked translate="no", so the page's translation leaves them as the operator wrote them. In
// another language the engine sends English, which the translation turns into the app's.
import { KANTE } from '../engine.ts';
import { LAYERS } from '../layers.ts';
import { mk } from '../dom.ts';
import { nowMs } from '../now.ts';
import { swissDayLabel } from '../swiss-time.ts';
import { focusOn } from '../announce.ts';
import { fmtTime } from './journey-steps.ts';
import { map } from './map.ts';
import { userLngLat, gpsOn } from './location.ts';
import { layoutMenu, setMenu } from './menu.ts';
import { boxAround, sxAvailable, sxLevel, sxLines, sxWhen } from '../disruptions.ts';
import { coord, SituationSeverity, type Meta, type Situation, type SituationRef } from '../kante-api.ts';

const ALERT_SVG = '<svg class="sx-ic" width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 4l9.3 16H2.7L12 4zM12 10v4.5"/><path d="M12 17.3h.01" stroke-width="2.6"/></svg>';
const CHEVRON_SVG = '<svg class="sx-chev" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 9l6 6 6-6"/></svg>';
const svg = (html: string) => { const t = document.createElement('template'); t.innerHTML = html; return t.content.firstChild as SVGSVGElement; };

/** The texts are in the app's own language (the feed has it): not to be translated again. */
const inOwnLanguage = () => {
  const app = (window.APP_LANG?.code || 'en').split('-')[0];
  return KANTE.sxLang() === app;
};
const feedText = <E extends HTMLElement>(e: E): E => { if (inOwnLanguage()) e.setAttribute('translate', 'no'); return e; };

// ---- The whole alerts, asked when a banner is opened ----
/** Situations already asked for, by language, id and version (a new version has new texts), for a few minutes: the
 *  feed may change an alert without a new version, and one that ended goes. */
const whole = new Map<string, { s: Situation; at: number }>();
const WHOLE_MS = 5 * 60_000;
const wholeKey = (id: string, version: number) => `${KANTE.sxLang()}|${id}|${version}`;
function cached(r: Pick<SituationRef, 'id' | 'version'>): Situation | undefined {
  const got = whole.get(wholeKey(r.id, r.version));
  if (got && Date.now() - got.at < WHOLE_MS) return got.s;
  if (got) whole.delete(wholeKey(r.id, r.version));
  return undefined;
}
function keep(list: readonly Situation[]) {
  const at = Date.now();
  for (const s of list) whole.set(wholeKey(s.id, s.version), { s, at });
}
/** The whole text of `refs` not known yet, asked by their ids: whenever they hold (a board's alert can start within
 *  the hour, a ride's later today), so asking "now" would miss them. */
async function fetchWhole(refs: readonly SituationRef[]): Promise<void> {
  const ids = refs.filter((r) => !cached(r)).map((r) => r.id);
  if (!ids.length || !KANTE.has('situations')) return;
  keep((await KANTE.situations({ ids, limit: 200 })).situations);
}

/** When it holds, as words to translate and a time that stays as it is. */
function whenNode(s: Situation): HTMLElement | null {
  const w = sxWhen(s.periods, nowMs());
  if (!w) return null;
  const p = mk('p', 'sx-when');
  if (w.word === 'Until further notice') { p.append(mk('span', null, w.word)); return p; }
  // ("Valid until" and "Valid from" read before "Today", "Tomorrow" and a date alike; their own keys, as "From" is a
  // place's word elsewhere)
  // (the day its own words, as the app's other days are, for the translation: "Tomorrow", "Wed 16 Dec")
  const t = mk('time');
  t.append(mk('span', null, swissDayLabel(w.at, nowMs())), ' ', mk('span', null, fmtTime(w.at)));
  t.dateTime = new Date(w.at).toISOString();
  p.append(mk('span', null, w.word), ' ', t);
  return p;
}

/** One alert in an opened banner or the list: its summary, then what there is of its text and when it holds.
 *  `state`: its text being asked for, or asked and not had (the engine no longer has it). */
function item(ref: Pick<SituationRef, 'id' | 'severity' | 'summary'>, full: Situation | undefined, headed = true, state: 'loading' | 'missing' | null = null): HTMLElement {
  const li = mk('li', 'sx-item ' + sxLevel(ref.severity));
  if (headed) li.append(feedText(mk('p', 'sx-title', ref.summary || full?.summary || 'Disruption')));
  if (!full && state) li.append(mk('p', 'sx-where', state === 'loading' ? 'Loading details…' : 'No more details for now.'));
  if (full) {
    const body = sxLines(full);
    for (const line of body) li.append(feedText(mk('p', 'sx-text', line)));
    const meta: string[] = [];
    if (full.lines.length) meta.push(full.lines.join(', '));
    if (full.stationNames.length) meta.push(full.stationNames.slice(0, 6).join(', ') + (full.stationNames.length > 6 ? ' …' : ''));
    if (meta.length) { const m = mk('p', 'sx-where', meta.join(' · ')); m.setAttribute('translate', 'no'); li.append(m); }
    const when = whenNode(full);
    if (when) li.append(when);
  }
  return li;
}

// ---- The banner ----
/** Banners open, by their key: they stay open as their board or journey is drawn again. */
const open = new Set<string>();
let ids = 0;

/** A banner of `refs` (null when there are none): the most severe one's summary, "+2" for the others; a tap opens
 *  the whole text of each (asked from the engine then, by id). `key`: which banner this is (a stop's board, a ride of
 *  the journey shown), so it stays open when drawn again. */
export function sxBanner(refs: readonly SituationRef[] | null | undefined, key: string): HTMLElement | null {
  if (!refs || !refs.length) return null;
  const first = refs[0];
  const box = mk('div', 'sx-banner ' + sxLevel(refs.reduce((m, r) => Math.max(m, r.severity), SituationSeverity.UNSPECIFIED)));
  const bodyId = `sx-body-${++ids}`;
  const btn = mk('button', 'sx-toggle');
  btn.type = 'button';
  btn.dataset.act = 'sx:' + key; // (the sheet gives the focus back to it when drawn again: sheet-content.ts, renderBody)
  btn.setAttribute('aria-controls', bodyId);
  const sum = feedText(mk('span', 'sx-sum', first.summary || 'Disruption'));
  btn.append(svg(ALERT_SVG), mk('span', 'sr-only', 'Disruption: '), sum);
  if (refs.length > 1) {
    const more = mk('span', 'sx-more');
    const seen = mk('span', null, `+${refs.length - 1}`);
    seen.setAttribute('aria-hidden', 'true');
    more.append(seen, mk('span', 'sr-only', `, and ${refs.length - 1} more`));
    btn.append(more);
  }
  btn.append(svg(CHEVRON_SVG));
  const body = mk('ul', 'sx-body');
  body.id = bodyId;
  const fill = (state: 'loading' | 'missing') => {
    // (the first's summary is the button's already)
    body.replaceChildren(...refs.map((r, i) => item(r, cached(r), i > 0, state)));
  };
  const show = (on: boolean) => {
    box.classList.toggle('open', on);
    btn.setAttribute('aria-expanded', String(on));
    body.hidden = !on;
    if (on) open.add(key); else open.delete(key);
    if (!on) return;
    fill('loading');
    const done = () => { if (box.isConnected && !body.hidden) fill('missing'); };
    fetchWhole(refs).then(done, done);
  };
  btn.addEventListener('click', (e) => { e.stopPropagation(); show(!box.classList.contains('open')); });
  box.append(btn, body);
  show(open.has(key));
  return box;
}

/** The one line a journey's row says about its alerts: the most severe one's summary. */
export function sxRowLine(refs: readonly SituationRef[]): HTMLElement | null {
  if (!refs.length) return null;
  const line = mk('span', 'jrow-sx ' + sxLevel(refs[0].severity));
  line.append(svg(ALERT_SVG), mk('span', 'sr-only', 'Disruption: '), feedText(mk('span', 'trunc', refs[0].summary || 'Disruption')));
  return line;
}

// ---- "Disruptions": the list of the alerts around you, or of the map's area ----
const page = mk('section', 'sx-page');
page.setAttribute('role', 'dialog');
page.setAttribute('aria-modal', 'true');
page.setAttribute('aria-labelledby', 'sxTitle');
page.inert = true;
const top = mk('div', 'sx-top');
const title = mk('h2', 'sx-h', 'Disruptions');
title.id = 'sxTitle';
title.tabIndex = -1;
const close = mk('button', 'sx-close');
close.type = 'button';
close.setAttribute('aria-label', 'Close');
close.append(svg('<svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18"/></svg>'));
top.append(title, close);
const scopeBar = mk('div', 'sx-scope');
scopeBar.setAttribute('role', 'group');
scopeBar.setAttribute('aria-label', 'Where');
const nearBtn = mk('button', 'sx-chip', 'Near you');
const areaBtn = mk('button', 'sx-chip', 'Map area');
for (const b of [nearBtn, areaBtn]) b.type = 'button';
scopeBar.append(nearBtn, areaBtn);
const status = mk('p', 'sx-status');
status.setAttribute('role', 'status');
const list = mk('ul', 'sx-list');
page.append(top, scopeBar, status, list);

let scope: 'near' | 'area' = 'near';
let asked = 0;
/** How far around you "Near you" looks. */
const NEAR_KM = 5;

/** Where you are, when the location is on and known. */
const here = () => (gpsOn() && userLngLat ? userLngLat : null);
async function fillPage() {
  const req = ++asked;
  const me = here();
  // (asked for "near you" with the location off: the map's area, and its chip pressed)
  if (scope === 'near' && !me) scope = 'area';
  const near = scope === 'near';
  nearBtn.setAttribute('aria-pressed', String(near));
  areaBtn.setAttribute('aria-pressed', String(!near));
  nearBtn.disabled = !me;
  let box: [number, number, number, number];
  if (near) box = boxAround(me!, NEAR_KM);
  else { const b = map.getBounds(); box = [b.getWest(), b.getSouth(), b.getEast(), b.getNorth()]; }
  status.textContent = 'Loading disruptions…';
  list.replaceChildren();
  try {
    const res = await KANTE.situations({ bbox: { southWest: coord([box[0], box[1]]), northEast: coord([box[2], box[3]]) }, limit: 100 });
    if (req !== asked) return;
    keep(res.situations);
    if (!res.available) { status.textContent = 'Disruptions are not available right now.'; return; }
    status.textContent = !res.situations.length ? (near ? 'No disruptions near you.' : 'No disruptions in this area.') : '';
    list.replaceChildren(...res.situations.map((s) => item(s, s)));
  } catch {
    if (req !== asked) return;
    status.textContent = 'Disruptions could not be loaded.';
  }
}

// While it is up, the rest of the page is inert, as under Settings (settings.ts): aria-modal alone lets TalkBack and
// the Tab key go on into the map behind. What a screen reader is told, #srSay and the toast, is still said.
let madeInert: HTMLElement[] = [];
function showPage(on: boolean) {
  const hadFocus = page.contains(document.activeElement);
  madeInert.forEach((el) => { el.inert = false; });
  madeInert = on
    ? ([...document.body.children] as HTMLElement[]).filter((el) => el !== page && el.id !== 'paceNote' && el.id !== 'srSay' && el.id !== 'toast' && el.tagName !== 'SCRIPT' && !el.inert)
    : [];
  madeInert.forEach((el) => { el.inert = true; });
  page.classList.toggle('open', on);
  page.inert = !on;
  page.setAttribute('aria-hidden', String(!on));
  // (closed with the focus in it: to the menu's button, where it was opened from, once it is no longer inert)
  if (!on && hadFocus) document.getElementById('menuBtn')?.focus({ preventScroll: true });
}
const layer = LAYERS.kind('disruptions', { close: () => showPage(false) });
/** Opens the list (from the menu): around you when the location is known, else of the map's area. */
export function openDisruptions() {
  setMenu(false);
  scope = here() ? 'near' : 'area';
  showPage(true);
  layer.open();
  // (from the menu, whose buttons go as it closes: to the list's heading)
  focusOn(title, [document.querySelector('.menu'), document.getElementById('mapTopics')]);
  void fillPage();
}

export function start() {
  document.body.append(page);
  showPage(false);
  close.addEventListener('click', () => layer.close());
  nearBtn.addEventListener('click', () => { scope = 'near'; void fillPage(); });
  areaBtn.addEventListener('click', () => { scope = 'area'; void fillPage(); });
  page.addEventListener('keydown', (e) => { if (e.key === 'Escape') { e.stopPropagation(); layer.close(); } });
  // the menu's button, and the one of the map bar's layers (Settings › the map bar): only while the engine has the alerts
  const btns = ['sxBtn', 'topicSx'].map((id) => document.getElementById(id)).filter((b): b is HTMLElement => !!b);
  for (const b of btns) b.addEventListener('click', openDisruptions);
  // (the map bar's button: the menu's icon, as Add-ons' is: menu.ts)
  const icon = document.querySelector('#sxBtn svg');
  const bar = document.getElementById('topicSx');
  if (icon && bar && !bar.querySelector('svg')) bar.append(icon.cloneNode(true));
  // (an engine just started has the feature before the feed's first answer: its meta asked again a few times, every
  // 3 minutes, until the feed answers; an engine without the feature is not asked again. One wait at a time: the
  // meta comes both to onMeta and to ready())
  let tries = 0, retry = 0;
  const apply = (m: Meta | null) => {
    const on = sxAvailable(m);
    if (!on && m?.features.includes('situations') && !retry && tries < 5) {
      tries++;
      retry = window.setTimeout(() => { retry = 0; void KANTE.ready(true); }, 180_000);
    }
    if (btns.every((b) => b.hidden === !on)) return;
    for (const b of btns) b.hidden = !on;
    layoutMenu();
  };
  KANTE.onMeta(apply);
  void KANTE.ready().then(apply);
}
