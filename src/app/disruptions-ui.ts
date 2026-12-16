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
/** Situations already asked for, by id (an alert's text does not change often; the list is asked afresh). */
const whole = new Map<string, Situation>();
/** What a banner's alerts are about, to ask the engine for their whole text (`Situations` by these). */
export interface SxScope { stations?: string[]; lines?: string[] }
async function fetchWhole(refs: readonly SituationRef[], scope: SxScope): Promise<void> {
  if (refs.every((r) => whole.has(r.id)) || !KANTE.has('situations')) return;
  const res = await KANTE.situations({ stations: scope.stations || [], lines: scope.lines || [], limit: 100 });
  for (const s of res.situations) whole.set(s.id, s);
}

/** When it holds, as words to translate and a time that stays as it is. */
function whenNode(s: Situation): HTMLElement | null {
  const w = sxWhen(s.periods, nowMs());
  if (!w) return null;
  const p = mk('p', 'sx-when');
  if (w.word === 'Until further notice') { p.append(mk('span', null, w.word)); return p; }
  // (the day its own words, as the app's other days are, for the translation: "Tomorrow", "Wed 16 Dec")
  const t = mk('time');
  t.append(mk('span', null, swissDayLabel(w.at, nowMs())), ' ', mk('span', null, fmtTime(w.at)));
  t.dateTime = new Date(w.at).toISOString();
  p.append(mk('span', null, w.word), ' ', t);
  return p;
}

/** One alert in an opened banner or the list: its summary, then what there is of its text and when it holds. */
function item(ref: Pick<SituationRef, 'id' | 'severity' | 'summary'>, full: Situation | undefined, headed = true): HTMLElement {
  const li = mk('li', 'sx-item ' + sxLevel(ref.severity));
  if (headed) li.append(feedText(mk('p', 'sx-title', ref.summary || full?.summary || '')));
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
 *  the whole text of each (asked from the engine then). `key`: which banner this is (a stop's board, a ride of the
 *  journey shown), so it stays open when drawn again. */
export function sxBanner(refs: readonly SituationRef[] | null | undefined, scope: SxScope, key: string): HTMLElement | null {
  if (!refs || !refs.length) return null;
  const first = refs[0];
  const box = mk('div', 'sx-banner ' + sxLevel(refs.reduce((m, r) => Math.max(m, r.severity), SituationSeverity.UNSPECIFIED)));
  const bodyId = `sx-body-${++ids}`;
  const btn = mk('button', 'sx-toggle');
  btn.type = 'button';
  btn.dataset.act = 'sx:' + key; // (the sheet gives the focus back to it when drawn again: sheet-content.ts)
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
  const fill = () => {
    // (the first's summary is the button's already)
    body.replaceChildren(...refs.map((r, i) => item(r, whole.get(r.id), i > 0)));
  };
  const show = (on: boolean) => {
    box.classList.toggle('open', on);
    btn.setAttribute('aria-expanded', String(on));
    body.hidden = !on;
    if (on) open.add(key); else open.delete(key);
    if (!on) return;
    fill();
    fetchWhole(refs, scope).then(() => { if (box.isConnected && !body.hidden) fill(); }).catch(() => {});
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
  line.append(svg(ALERT_SVG), mk('span', 'sr-only', 'Disruption: '), feedText(mk('span', 'trunc', refs[0].summary)));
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

async function fillPage() {
  const req = ++asked;
  const near = scope === 'near' && gpsOn() && !!userLngLat;
  nearBtn.setAttribute('aria-pressed', String(scope === 'near'));
  areaBtn.setAttribute('aria-pressed', String(scope === 'area'));
  nearBtn.disabled = !userLngLat;
  let box: [number, number, number, number];
  if (near) box = boxAround(userLngLat!, NEAR_KM);
  else { const b = map.getBounds(); box = [b.getWest(), b.getSouth(), b.getEast(), b.getNorth()]; }
  if (scope === 'near' && !near) scope = 'area';
  status.textContent = 'Loading disruptions…';
  list.replaceChildren();
  try {
    const res = await KANTE.situations({ bbox: { southWest: coord([box[0], box[1]]), northEast: coord([box[2], box[3]]) }, limit: 100 });
    if (req !== asked) return;
    for (const s of res.situations) whole.set(s.id, s);
    if (!res.available) { status.textContent = 'Disruptions are not available right now.'; return; }
    status.textContent = !res.situations.length ? (near ? 'No disruptions near you.' : 'No disruptions in this area.') : '';
    list.replaceChildren(...res.situations.map((s) => item(s, s)));
  } catch {
    if (req !== asked) return;
    status.textContent = 'Disruptions could not be loaded.';
  }
}

function showPage(on: boolean) {
  // (closed with the focus in it: to the menu's button, where it was opened from)
  if (!on && page.contains(document.activeElement)) document.getElementById('menuBtn')?.focus({ preventScroll: true });
  page.classList.toggle('open', on);
  page.inert = !on;
  page.setAttribute('aria-hidden', String(!on));
}
const layer = LAYERS.kind('disruptions', { close: () => showPage(false) });
/** Opens the list (from the menu): around you when the location is known, else of the map's area. */
export function openDisruptions() {
  setMenu(false);
  scope = gpsOn() && userLngLat ? 'near' : 'area';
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
  // (an engine just started has the feature before the feed's first answer: its meta asked again a few times, every
  // 3 minutes, until the feed answers; an engine without the feature is not asked again)
  let tries = 0;
  const apply = (m: Meta | null) => {
    const on = sxAvailable(m);
    if (!on && m?.features.includes('situations') && tries++ < 5) setTimeout(() => void KANTE.ready(true), 180_000);
    if (btns.every((b) => b.hidden === !on)) return;
    for (const b of btns) b.hidden = !on;
    layoutMenu();
  };
  KANTE.onMeta(apply);
  void KANTE.ready().then(apply);
}
