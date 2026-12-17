// ---- The place sheet: a list of places with their pins on the map, and a place's card ----
// Loaded the first time it is needed (search-pins.ts loadPlaceSheet()): a search for a kind of place or a name with
// several results ("pizza", "pharmacy open now", "Migros", a category chip), or a place picked in the search bar.
//
// List: photo, name, kind, open or closed until when · distance · address, in the order given; each row has its pin
// on the map (the same .place-pin markers as before), and the two move together: a row or a pin picked opens its card
// and lifts its pin, shown as the category card (photo, name, kind).
// Card: a photo, open state and the week's hours, address, phone, website, wheelchair access, Directions (the
// journey planner), Start here and Save. Every part the data does not have is left out.
//
// It is one panel: a bottom sheet on phones (a peek, half the screen, or up to the search card), a panel on the left
// on wide screens; never at the same time as the journey sheet (Directions closes it, opening it ends the trip on
// show). What the rest of the page needs to know of it is in state.ts (placeView), so nothing imports this file but
// through load().
import { mk, nameEl } from '../dom.ts';
import { named } from '../names.ts';
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { KIND, inputs, type SearchIcon, type SearchResult } from './search.ts';
import { areaChip, clearPlacePins, drawPlacePins } from './search-pins.ts';
import { choose, setField, topUiBottom, tripLabel } from './trip-ends.ts';
import { fitCoords, mapPadding } from './pill.ts';
import { mapBarSpace } from './map-bar.ts';
import { SETTINGS } from '../settings.ts';
import { endJourney } from './routing.ts';
import { rememberPlace } from './search-history-ui.ts';
import { cardSaveButton } from './saved-places-ui.ts';
import { journey, placeView, searchState } from './state.ts';
import { todayLine } from '../opening-hours.ts';
import { PlaceSearch, openFirst, type PlaceDetails, type PlacePhoto, type PlaceRef } from '../places.ts';
import { LAYERS } from '../layers.ts';
import { SLOTS } from '../extensions/slots.ts';
import { focusOn } from '../announce.ts';

/** A name or an address as written on the signs: never sent to the page's translation (translate.ts skips
 *  translate="no"), which would also make "Bahnhofplatz" a "Station Square". */
const asWritten = (text: string) => { const e = mk('span', null, text); e.translate = false; return e; };

/** A list for the sheet: its title ('Restaurants', '“pizza”'), what was searched, and the places, best first. */
export interface PlaceList {
  title: string;
  text: string;
  places: SearchResult[];
  /** "open now" was asked: OpenStreetMap's places are kept open first, then those of unknown hours. */
  openNow?: boolean;
  /** What the destination field says meanwhile: what was typed, or the category's name (left out: as it is). */
  field?: string;
}

// ---------------------------------------------------------------- the panel
const svg = (inner: string) => `<svg viewBox="0 0 24 24" aria-hidden="true">${inner}</svg>`;
const ICON = {
  back: svg('<path d="M15 5l-7 7 7 7"/>'),
  close: svg('<path d="M6 6l12 12M18 6L6 18"/>'),
  go: svg('<path d="M12 3l8 8-8 8M20 11H4"/>'),
  start: svg('<circle cx="12" cy="12" r="3.5"/><path d="M12 2.5v3M12 18.5v3M2.5 12h3M18.5 12h3"/>'),
  phone: svg('<path d="M5 4h4l2 5-2.5 1.5a11 11 0 0 0 5 5L15 13l5 2v4a2 2 0 0 1-2 2A16 16 0 0 1 3 6a2 2 0 0 1 2-2z"/>'),
  web: svg('<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c2.5 2.6 3.8 5.6 3.8 9s-1.3 6.4-3.8 9c-2.5-2.6-3.8-5.6-3.8-9S9.5 5.6 12 3z"/>'),
  clock: svg('<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>'),
  pin: svg('<path d="M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11z"/><circle cx="12" cy="10" r="2.3"/>'),
  wheel: svg('<circle cx="11" cy="4.5" r="1.6"/><path d="M11 7.5v6h5l2.5 5M11 10.5h5M8 11.5a5 5 0 1 0 6.5 6.3"/>'),
};

const sheetEl = mk('section', 'kj psheet');
sheetEl.id = 'placeSheet';
sheetEl.setAttribute('aria-label', 'Places');
const top = mk('div', 'ps-top');
const handle = mk('button', 'sheet-handle') as HTMLButtonElement;
handle.type = 'button';
handle.setAttribute('aria-label', 'Show more of the list');
handle.append(mk('span'));
const headRow = mk('div', 'ps-head');
const backBtn = mk('button', 'ps-btn') as HTMLButtonElement;
backBtn.type = 'button';
backBtn.innerHTML = ICON.back;
backBtn.setAttribute('aria-label', 'Back to the list');
const headTitle = mk('div', 'ps-title');
const closeBtn = mk('button', 'ps-btn') as HTMLButtonElement;
closeBtn.type = 'button';
closeBtn.innerHTML = ICON.close;
closeBtn.setAttribute('aria-label', 'Close');
headRow.append(backBtn, headTitle, closeBtn);
top.append(handle, headRow);
const body = mk('div', 'ps-body');
sheetEl.append(top, body);
// the map's attribution and the simulated clock's chip (map-controls.ts), on the map just above the sheet
const mapFoot = document.querySelector('body > .map-foot');
if (mapFoot) sheetEl.prepend(mapFoot.cloneNode(true));
document.body.append(sheetEl);

type Detent = 'peek' | 'mid' | 'full';
let detent: Detent = 'mid';
const wide = () => window.innerWidth >= 700;
function heights() {
  const h = window.innerHeight;
  const full = Math.max(260, h - topUiBottom() - 10);
  const peek = Math.min(full, 168 + mapBarSpace());
  return { peek, mid: Math.max(peek, Math.min(full, Math.round(h * 0.46))), full };
}
function handleLabel() {
  const what = sheetEl.classList.contains('card') ? 'place' : 'list';
  handle.setAttribute('aria-label', detent === 'full' ? 'Show more of the map' : `Show more of the ${what}`);
}
function setDetent(d: Detent, animate = true) {
  detent = d;
  document.body.classList.remove('sheet-high');
  sheetEl.dataset.detent = d;
  placeView.side = wide();
  // pulled up to the search card, the sheet's top is where the map's buttons are (locate, north): they give way
  document.body.classList.toggle('places-full', isOpen && d === 'full' && !placeView.side);
  if (placeView.side) {
    sheetEl.style.height = '';
    placeView.covered = 0;
    return;
  }
  const px = heights()[d];
  sheetEl.style.transition = animate ? '' : 'none';
  sheetEl.style.height = `${px}px`;
  placeView.covered = px;
  handleLabel();
}
let resetDrag = () => { document.body.classList.remove('sheet-high'); };
let isOpen = false;
function openPanel(fieldText?: string) {
  // one sheet at a time: a trip on show gives way (the destination field is being searched again); ending it
  // clears the search's state, which this list is
  if (journey.dest) {
    const category = searchState.category, text = fieldText ?? inputs.to.value;
    endJourney(true);
    searchState.category = category;
    setField('to', text);
  } else if (fieldText != null) setField('to', fieldText);
  if (!isOpen) {
    isOpen = true;
    placesLayer.open();
    document.body.classList.add('places-open');
    sheetEl.classList.add('open');
    setDetent('mid', false);
  }
}
function hidePanel() {
  if (!isOpen) return;
  isOpen = false;
  placesLayer.closed();
  req++;
  resetDrag();
  document.body.classList.remove('places-open', 'places-full', 'sheet-high');
  sheetEl.classList.remove('open');
  placeView.covered = 0;
  placeView.side = false;
  current = null;
  cardExtra = null;
  placeView.directions = null;
  tripLabel();
  listState = null;
  setSelected(null);
}
// Closing it (the button, a pick, a new search): the places leave the map with it (clearPlacePins calls back here)
placeView.close = hidePanel;
// The sheet is a layer of the Back stack (src/layers.ts), and a card opened from its list one above it: Back goes
// from the card to the list, and from the list to the map, as its two buttons do
const placesLayer = LAYERS.kind('places', { close: () => { clearPlacePins(); if (!journey.dest) setField('to', ''); } });
const placeLayer = LAYERS.kind('place', {
  within: ['places'],
  close: () => renderList(true),
  // (Forward: the card again, while its list is the one on show: the same place at the same row)
  reopen: (p) => {
    const [i, title, lng, lat] = Array.isArray(p.d) ? p.d : [];
    const r = listState && typeof i === 'number' ? listState.list.places[i] : null;
    if (!r || r.title !== title || r.lngLat[0] !== lng || r.lngLat[1] !== lat) return false;
    showPlace(r, true);
    return true;
  },
});
closeBtn.addEventListener('click', () => placesLayer.close());
backBtn.addEventListener('click', () => { if (listState) renderList(true); });
handle.addEventListener('click', () => setDetent(detent === 'full' ? 'peek' : detent === 'peek' ? 'mid' : 'full'));

// Dragging the top of the sheet between its three heights (phones)
(function drag() {
  // (its heights are measured once a drag begins, not on every move: they read the layout, and each move changes it)
  let startY = 0, startH = 0, touchActive = false, dragging = false, hs = { peek: 0, mid: 0, full: 0 }, hideAt = 176;
  resetDrag = () => { touchActive = false; dragging = false; document.body.classList.remove('sheet-high'); };
  top.addEventListener('touchstart', (e) => {
    if (!isOpen || wide() || e.touches.length !== 1) return;
    touchActive = true;
    startY = e.touches[0].clientY;
    startH = sheetEl.getBoundingClientRect().height;
    dragging = false;
  }, { passive: true });
  top.addEventListener('touchmove', (e) => {
    if (!touchActive || !isOpen || wide() || e.touches.length !== 1) return;
    const dy = e.touches[0].clientY - startY;
    if (!dragging && Math.abs(dy) < 6) return;
    if (!dragging) {
      hs = heights();
      const chipB = areaChip.hidden ? 0 : Math.ceil(areaChip.getBoundingClientRect().bottom) + 24;
      hideAt = Math.max(176, topUiBottom() + 56, chipB);
      sheetEl.style.transition = 'none';
    }
    dragging = true;
    if (e.cancelable) e.preventDefault();
    const h = Math.max(hs.peek - 40, Math.min(hs.full, startH - dy));
    sheetEl.style.height = `${h}px`;
    document.body.classList.toggle('sheet-high', window.innerHeight - h < hideAt);
  }, { passive: false });
  const end = () => {
    touchActive = false;
    if (!dragging || !isOpen) { resetDrag(); return; }
    dragging = false;
    document.body.classList.remove('sheet-high');
    const h = sheetEl.getBoundingClientRect().height;
    hs = heights();
    const best = (['peek', 'mid', 'full'] as Detent[]).reduce((a, b) => (Math.abs(hs[b] - h) < Math.abs(hs[a] - h) ? b : a));
    setDetent(best);
  };
  top.addEventListener('touchend', end);
  top.addEventListener('touchcancel', end); // (the system took the touch: the nearest height, not one in between)
  // A new size of the window (Android's address bar going away) during a drag: new heights for the drag, which places
  // the sheet as it ends; otherwise the sheet keeps its height
  addEventListener('resize', () => {
    if (!isOpen) { resetDrag(); return; }
    if (wide()) resetDrag();
    if (dragging) hs = heights();
    else setDetent(detent, false);
  });
  SETTINGS.onChange((patch) => {
    if ('alternativeSettings' in patch && isOpen && !wide()) setDetent(detent, false);
  });
})();

// ---------------------------------------------------------------- what the rows and the card show
const fmtDist = (m: number) => PlaceSearch.formatDistance(m);
const iconOf = (r: SearchResult): SearchIcon => r.icon || KIND[r.kind] || KIND.other;
function iconEl(r: SearchResult, cls: string) {
  const k = iconOf(r);
  const i = mk('span', cls);
  i.style.background = k.color;
  if (k.fg) i.style.color = k.fg;
  i.innerHTML = svg(k.svg);
  return i;
}
/** Its open state, as far as the row knows it (OpenStreetMap's hours). */
const openOf = (r: SearchResult) => (r.openText ? { open: !!r.openNow, text: r.openText } : null);
function openLine(o: { open: boolean; text: string }) {
  const s = mk('span', o.open ? 'ps-open' : 'ps-closed');
  const [state, ...rest] = o.text.split(' · ');
  s.append(mk('b', null, state));
  if (rest.length) s.append(` · ${rest.join(' · ')}`);
  return s;
}

// ---- photos: a free one (OpenStreetMap, Wikimedia) ----
function img(src: string, cls: string) {
  const i = document.createElement('img');
  i.className = cls;
  i.alt = '';
  i.decoding = 'async';
  i.referrerPolicy = 'no-referrer';
  i.addEventListener('error', () => i.remove());
  i.src = src;
  return i;
}

// ---------------------------------------------------------------- the list
let req = 0; // bumped for every list or card: answers for an older one are dropped
let listState: { list: PlaceList; scroll: number } | null = null;
let current: SearchResult | null = null; // the place whose card is open
let pinEls: HTMLElement[] = [];
// the add-ons' buttons on the open card (renderCard): swapped for new ones when an add-on comes or goes
let cardExtra: { at: Text; nodes: HTMLElement[]; draw: () => HTMLElement[] } | null = null;
SLOTS.onChange('place.actions', () => {
  if (!cardExtra) return;
  if (!cardExtra.at.isConnected) { cardExtra = null; return; } // that card is gone
  const nodes = cardExtra.draw();
  cardExtra.nodes.forEach((n) => n.remove());
  cardExtra.at.after(...nodes);
  cardExtra.nodes = nodes;
});

// What a list shows of the places given: not a name found far away too ("Pizza" in Kloten) when there are enough
// near (within 30 km); for "open now", the open ones first, then those of unknown hours
function shown(places: SearchResult[], openNow?: boolean) {
  const near = places.filter((r) => r.distance == null || r.distance <= 30000);
  const all = near.length >= 5 ? near : places;
  return openNow ? openFirst(all) : all;
}
/** Opens the sheet with a list of places and puts them on the map; fit: show them all (unless some are in view).
 *  Returns the list, for updateResults(). */
export function showResults(list: PlaceList, fit = true): object {
  openPanel(list.field);
  const places = shown(list.places, list.openNow);
  listState = { list: { ...list, places }, scroll: 0 };
  const shownList = listState;
  pinEls = drawPlacePins(places, list.text, 'to', (r) => showPlace(r, true));
  renderList(false);
  if (fit && places.length) {
    const view = map.getBounds();
    if (!places.slice(0, 5).some((r) => view.contains(r.lngLat))) requestAnimationFrame(() => fitCoords(places.slice(0, 8).map((r) => r.lngLat), 16));
  }
  return shownList;
}
/** The same list (as showResults() returned it) with more known of its places (photos, hours after enrich()): the
 *  rows again, where they were, and the card that is open stays open. A list no longer shown is left alone. */
export function updateResults(list: object | null, places: SearchResult[]) {
  if (!listState || (list && list !== listState)) return;
  const before = listState.list.places;
  const kept = shown(places, listState.list.openNow);
  listState.list.places = kept;
  // the place whose card is open, in the new rows (a category ranks new objects for the same places)
  if (current && !kept.includes(current)) current = kept.find((x) => x.title === current!.title && x.lngLat[0] === current!.lngLat[0] && x.lngLat[1] === current!.lngLat[1]) || current;
  // the pins follow the rows (now known to be closed: gone from both)
  if (kept.length !== before.length || kept.some((r, i) => r !== before[i])) pinEls = drawPlacePins(kept, listState.list.text, 'to', (r) => showPlace(r, true));
  if (!current) { const s = body.scrollTop; renderList(false, 'keep'); body.scrollTop = s; }
  else setSelected(current);
}

function renderList(restore: boolean, focus: 'head' | 'keep' = restore ? 'keep' : 'head') {
  if (!listState) return;
  // a screen reader on a row: on the same row again once they are drawn anew (more is known of the places)
  const onRow = [...body.querySelectorAll('.ps-row-btn')].indexOf(document.activeElement as Element);
  const backFrom = current;
  req++;
  placeLayer.closed();
  current = null;
  cardExtra = null;
  placeView.directions = null;
  tripLabel();
  setSelected(null);
  sheetEl.classList.remove('card');
  handleLabel();
  backBtn.hidden = true;
  headRow.classList.remove('bare');
  const { list } = listState;
  headTitle.replaceChildren(mk('b', null, list.title), mk('small', null, list.places.length === 1 ? '1 place' : `${list.places.length} places`));
  headTitle.setAttribute('role', 'heading');
  headTitle.setAttribute('aria-level', '2');
  const ul = mk('ul', 'ps-list');
  ul.setAttribute('role', 'list');
  if (!list.places.length) ul.append(mk('li', 'ps-empty', list.openNow ? 'Nothing open found here right now.' : 'Nothing found here.'));
  list.places.forEach((r, i) => {
    const li = mk('li', 'ps-row');
    const btn = mk('button', 'ps-row-btn') as HTMLButtonElement;
    btn.type = 'button';
    const open = openOf(r);
    const text = mk('span', 'ps-row-text');
    text.append(nameEl('b', 'ps-name', r.title));
    const l2 = mk('span', 'ps-line');
    const kind = r.category || r.subtitle.split(' · ')[0];
    if (kind) l2.append(r.category ? kind : nameEl('span', null, kind)); // (no kind known: the line's first part may be an address)
    const l3 = mk('span', 'ps-line');
    if (open) l3.append(openLine(open));
    const dist = r.distance != null ? fmtDist(r.distance) : '';
    if (dist) l3.append(`${open ? ' · ' : ''}${dist}`);
    if (r.address) l3.append(open || dist ? ' · ' : '', asWritten(r.address));
    text.append(l2);
    if (l3.childNodes.length) text.append(l3);
    btn.append(text);
    const src = r.photo || '';
    if (src) btn.append(img(src, r.photoIsLogo ? 'ps-thumb logo' : 'ps-thumb'));
    else btn.append(iconEl(r, 'ps-thumb ps-thumb-icon'));
    btn.addEventListener('click', () => { listState!.scroll = body.scrollTop; showPlace(r, true); });
    btn.addEventListener('mouseenter', () => pinEls[i]?.classList.add('hover'));
    btn.addEventListener('mouseleave', () => pinEls[i]?.classList.remove('hover'));
    li.append(btn);
    ul.append(li);
  });
  body.replaceChildren(ul, attribution());
  body.scrollTop = restore ? listState.scroll : 0;
  // the focus: on the row it was on (the last, when there are fewer rows now); back from a card, on that place's row;
  // a new list, or a row or place that is gone, on its title
  const rows = body.querySelectorAll<HTMLElement>('.ps-row-btn');
  const back = backFrom ? list.places.indexOf(backFrom) : -1;
  if (onRow >= 0 && rows.length) rows[Math.min(onRow, rows.length - 1)].focus({ preventScroll: true });
  else if (restore && back >= 0 && rows[back]) focusOn(rows[back], sheetEl);
  else if (focus === 'head' || onRow >= 0 || restore) focusOn(headTitle, sheetEl);
}

function attribution(photoFromCommons = false) {
  const p = mk('p', 'ps-attr', PlaceSearch.attribution);
  if (photoFromCommons) p.append(' · Photo: Wikimedia Commons');
  return p;
}

// ---------------------------------------------------------------- the selected place on the map
let cardMarker: maplibregl.Marker | null = null;
function setSelected(r: SearchResult | null) {
  pinEls.forEach((p) => p.classList.remove('sel'));
  if (cardMarker) { cardMarker.remove(); cardMarker = null; }
  if (!r) return;
  const i = listState ? listState.list.places.indexOf(r) : -1;
  if (pinEls[i]) pinEls[i].classList.add('sel');
  cardMarker = new maplibregl.Marker({ element: mapCard(r), anchor: 'bottom', offset: [0, -16] }).setLngLat(r.lngLat).addTo(map);
}
// The category card (.ev-card.place-card) above the selected place: photo, name, kind, open state
function mapCard(r: SearchResult) {
  const open = openOf(r);
  const card = mk('div', 'ev-card place-card ps-mapcard');
  const inner = mk('div', 'ev-inner');
  const b = mk('button', 'ev-body') as HTMLButtonElement;
  b.type = 'button';
  // (named by what it shows: a label with the place's name in it would be sent to the page's translation)
  const src = r.photo || '';
  const photo = document.createElement('img');
  photo.alt = '';
  photo.referrerPolicy = 'no-referrer';
  if (r.photoIsLogo) photo.className = 'logo'; // a brand's logo whole, not cut to fill the card ("GR" of MIGROS)
  photo.addEventListener('error', () => b.classList.add('no-photo'));
  const caption = mk('span', 'ev-caption');
  caption.append(nameEl('strong', null, r.title));
  if (r.category) caption.append(mk('small', null, r.category));
  if (open) caption.append(mk('small', null, open.text.split(' · ')[0]));
  b.append(photo, iconEl(r, 'pc-icon'), caption);
  b.classList.toggle('no-photo', !src);
  if (src) photo.src = src;
  b.addEventListener('click', (e) => { e.stopPropagation(); if (!wide() && detent === 'peek') setDetent('mid'); });
  inner.append(b);
  card.append(inner);
  return card;
}
// The place in the part of the map the sheet leaves free
function reveal(ll: LngLat) {
  const pad = mapPadding();
  const p = map.project(ll), c = map.getContainer();
  if (p.x > pad.left && p.x < c.clientWidth - pad.right && p.y > pad.top + 170 && p.y < c.clientHeight - pad.bottom) return;
  map.easeTo({ center: ll, zoom: Math.max(map.getZoom(), 15.5), padding: { ...pad, top: pad.top + 170 }, duration: 600 });
}

// ---------------------------------------------------------------- a place's card
/** A place's card in the sheet. fromList: opened from the list (Back returns to it). */
export async function showPlace(r: SearchResult, fromList = false) {
  openPanel(fromList ? undefined : r.title);
  if (!fromList) { listState = null; placeLayer.closed(); pinEls = drawPlacePins([r], r.title, 'to', () => {}); }
  else if (listState) placeLayer.open({ d: [listState.list.places.indexOf(r), r.title, r.lngLat[0], r.lngLat[1]] });
  current = r;
  placeView.directions = { to: r.title, go: () => choose(r, 'to') };
  tripLabel();
  rememberPlace(r); // in Recent and Frequent (search-history-ui.ts)
  const id = ++req;
  sheetEl.classList.add('card');
  handleLabel();
  backBtn.hidden = !fromList || !listState;
  // (a card by itself, with no list's name over it: its × floats over the card's top instead of a row of its own)
  headRow.classList.toggle('bare', backBtn.hidden);
  // the card has the name; the header says what list it belongs to
  headTitle.replaceChildren(mk('b', null, fromList && listState ? listState.list.title : ''));
  headTitle.removeAttribute('role'); // (the card's name is its heading)
  headTitle.removeAttribute('aria-level');
  setSelected(r);
  reveal(r.lngLat);
  if (!wide() && detent === 'peek') setDetent('mid');
  const loading = mk('p', 'ps-loading');
  loading.append('Loading ', asWritten(r.title), '…');
  body.replaceChildren(loading);
  body.scrollTop = 0;
  const d = await PlaceSearch.details(refOf(r)).catch(() => null);
  if (id !== req) return;
  renderCard(r, d);
}
const refOf = (r: SearchResult): PlaceRef => ({
  title: r.title, category: r.category || r.subtitle.split(' · ')[0] || '', address: r.address || '', lngLat: r.lngLat,
  id: r.id,
  info: r.info ? { ...r.info } : undefined,
  photo: r.photo, photoIsLogo: r.photoIsLogo,
});

function renderCard(r: SearchResult, d: PlaceDetails | null) {
  const parts: HTMLElement[] = [];
  const photos = d ? d.photos : r.photo ? [{ url: r.photo, logo: r.photoIsLogo }] : [];
  if (photos.length) parts.push(photoStrip(photos));

  // name, kind, open state
  const head = mk('div', 'ps-card-head');
  const title = mk('h2', 'ps-card-title', (d && d.title) || r.title);
  head.append(title);
  const what = [d && d.category || r.category || '', r.distance != null ? fmtDist(r.distance) : ''].filter(Boolean);
  if (what.length) head.append(mk('div', 'ps-line', what.join(' · ')));
  const open = d ? d.open : openOf(r);
  if (open) { const l = mk('div', 'ps-line'); l.append(openLine(open)); head.append(l); }
  if (d && d.summary) head.append(mk('p', 'ps-summary', d.summary));
  parts.push(head);

  // what you can do: get there, start here, call, the website
  const actions = mk('div', 'ps-actions');
  const action = (label: string, icon: string, primary: boolean, fn: (() => void) | string) => {
    const a = mk(typeof fn === 'string' ? 'a' : 'button', primary ? 'ps-action primary' : 'ps-action');
    a.innerHTML = icon;
    a.append(mk('span', null, label));
    if (typeof fn === 'string') {
      (a as HTMLAnchorElement).href = fn;
      if (/^https?:/.test(fn)) { (a as HTMLAnchorElement).target = '_blank'; (a as HTMLAnchorElement).rel = 'noopener noreferrer'; }
    } else { (a as HTMLButtonElement).type = 'button'; a.addEventListener('click', fn); }
    actions.append(a);
  };
  const dest: SearchResult = { ...r, title: (d && d.title) || r.title }; // its own point: the row's
  action('Directions', ICON.go, true, () => choose(dest, 'to'));
  if (current === r) { placeView.directions = { to: dest.title, go: () => choose(dest, 'to') }; tripLabel(); }
  action('Start here', ICON.start, false, () => choose(dest, 'from'));
  const save = cardSaveButton(dest); // star it: among your saved places (saved-places-ui.ts)
  if (save) actions.append(save);
  const at = document.createTextNode(''); // where the add-ons' buttons go: drawn again when an add-on comes or goes
  const draw = () => SLOTS.render('place.actions', (fn) => fn({ title: dest.title, lngLat: dest.lngLat, where: 'card' }));
  cardExtra = { at, nodes: draw(), draw };
  actions.append(at, ...cardExtra.nodes);
  if (d && d.phone) action('Call', ICON.phone, false, 'tel:' + d.phone.replace(/[^\d+]/g, ''));
  if (d && d.website) action('Website', ICON.web, false, d.website);
  parts.push(actions);

  // the details: address, hours, phone, website, wheelchair
  const rows = mk('ul', 'ps-info');
  const row = (icon: string, content: Node | string) => { const li = mk('li'); li.innerHTML = icon; const s = mk('div'); s.append(content); li.append(s); rows.append(li); return s; };
  const address = (d && d.address) || r.address;
  if (address) row(ICON.pin, asWritten(address));
  if (d && d.weekHours.length) {
    const det = mk('details', 'ps-hours') as HTMLDetailsElement;
    const sum = mk('summary');
    sum.append(open ? openLine(open) : 'Opening hours');
    const ul = mk('ul');
    const today = todayLine(d.weekHours);
    d.weekHours.forEach((line, i) => { const li = mk('li', i === today ? 'today' : null, line); ul.append(li); });
    det.append(sum, ul);
    row(ICON.clock, det);
  } else if (d && d.hoursText) row(ICON.clock, d.hoursText);
  if (d && d.phone) { const a = mk('a', null, d.phone) as HTMLAnchorElement; a.href = 'tel:' + d.phone.replace(/[^\d+]/g, ''); row(ICON.phone, a); }
  if (d && d.website) {
    const a = nameEl('a', null, hostOf(d.website));
    a.href = d.website; a.target = '_blank'; a.rel = 'noopener noreferrer';
    row(ICON.web, a);
  }
  if (d && d.wheelchair) row(ICON.wheel, d.wheelchair);
  if (rows.children.length) parts.push(rows);

  parts.push(attribution(photos.some((p) => p.url.includes('wikimedia'))));
  body.replaceChildren(...parts);
  // a screen reader goes on at the place's name (the row or the result picked is gone), also from the pin on the map
  // that was pressed for it
  const pin = document.activeElement instanceof HTMLElement ? document.activeElement.closest('.place-pin') : null;
  focusOn(title, [sheetEl, pin]);
}
const hostOf = (u: string) => { try { return new URL(u).hostname.replace(/^www\./, ''); } catch { return u; } };

function photoStrip(photos: PlacePhoto[]) {
  const strip = mk('div', 'ps-photos');
  strip.setAttribute('aria-hidden', 'true'); // (photos with nothing to say: no descriptions are known)
  photos.forEach((p) => {
    const fig = mk('figure', 'ps-photo');
    fig.append(img(p.url, p.logo ? 'logo' : ''));
    strip.append(fig);
  });
  return strip;
}
