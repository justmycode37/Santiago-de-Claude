import * as maplibregl from 'maplibre-gl';
import { h } from '../../app/sheet.ts';
import { setMenu } from '../../app/menu.ts';
import { inSwitzerland, onPosition } from '../../app/location.ts';
import { blurSearch, showDestinationJourney } from '../../app/trip-ends.ts';
import { section, switchRow, type ExtensionContext } from '../host.ts';
import type { Layer } from '../../layers.ts';
import { map } from '../../app/map.ts';
import { overlayGroups, OVERLAY_MIN_ZOOM } from '../../app/overlays.ts';
import { journey, searchState } from '../../app/state.ts';
import { SETTINGS } from '../../settings.ts';
import { exitCategory, type SearchCategory } from '../../app/categories.ts';
import { searchOrigin } from '../../app/search-places.ts';
import { distKm } from '../../geo.ts';
import { showToast } from '../../toast.ts';

type EventKind = EventListing['cat'];
export interface EventProperties extends Omit<EventListing, 'coordinates'> {
  cost: string; attendance: string; color: string; ink: string; category: string;
}
export interface EventFeature { type: 'Feature'; geometry: { type: 'Point'; coordinates: LngLat }; properties: EventProperties }

const CATEGORIES: Record<EventKind, { color: string; ink?: string; label: string }> = {
  language: { color: '#344D77', label: 'Language' }, food: { color: '#FF7241', label: 'Community meal' },
  legal: { color: '#344D77', label: 'Advice' }, jobs: { color: '#344D77', label: 'Work & training' },
  workshop: { color: '#C55A82', label: 'Creative workshop' }, community: { color: '#C55A82', label: 'Meetup' },
  sport: { color: '#FFD34B', ink: '#344D77', label: 'Sport' }, kids: { color: '#FFD34B', ink: '#344D77', label: 'Kids & learning' },
  health: { color: '#FF7241', label: 'Health' },
};
const GLYPHS = {
  workshop: 'M4 16l-1 5 5-1L20 8l-4-4zM13 7l4 4',
  language: 'M5 5h14a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-8l-4 3.5V17H5a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2z',
  food: 'M7 3v7a2 2 0 0 0 4 0V3M9 10v11M16 21V3c-2 1.5-3 4-3 7h3',
  legal: 'M12 4v16M7 20h10M5 7h14M5 7l-2.5 6a2.5 2.5 0 0 0 5 0zM19 7l-2.5 6a2.5 2.5 0 0 0 5 0z',
  jobs: 'M4 8h16v11H4zM9 8V5.5h6V8M4 13h16',
  community: 'M12 20s-7.5-4.6-7.5-10.2A4.2 4.2 0 0 1 12 7.3a4.2 4.2 0 0 1 7.5 2.5C19.5 15.4 12 20 12 20z',
  sport: 'M12 3a9 9 0 1 0 0 18a9 9 0 1 0 0-18zM12 8l3.8 2.8-1.5 4.5H9.7L8.2 10.8z',
  kids: 'M3 6h6a3 3 0 0 1 3 3v11a2.5 2.5 0 0 0-2.5-2.5H3zM21 6h-6a3 3 0 0 0-3 3v11a2.5 2.5 0 0 1 2.5-2.5H21z',
  health: 'M12 5v14M5 12h14',
};

const listings: EventListing[] = [
  {
    id: 'speak-out-dinner', cat: 'food', title: 'Free dinner at Speak-Out', coordinates: [8.544008, 47.374928], city: 'Zürich',
    venue: 'Gassenküche Speak-Out, Häringstrasse 3', when: 'Weekdays from 20:00', cost: 'Free meal', attendance: 'Drop in',
    about: 'A warm meal is served from 20:00. Check the visitor page for seasonal Wednesday closures.',
    audience: 'Open to everyone', tags: ['free-food'], url: 'https://www.speakout-zueri.ch/besuchen',
  },
  {
    id: 'aoz-german-oerlikon', cat: 'language', title: 'Beginner German at PBZ Oerlikon', coordinates: [8.545239, 47.411751], city: 'Zürich',
    venue: 'PBZ Oerlikon, Hofwiesenstrasse 379', when: 'Tuesdays, 09:30–11:30', cost: 'Free', attendance: 'No registration needed',
    about: 'Practise German for everyday situations. See AOZ’s course page for holiday closures.',
    audience: 'Adults in the city of Zürich who speak little or no German', tags: ['language', 'newcomers'],
    url: 'https://aoz.ch/de/kurse-und-angebote/deutsch-der-bibliothek',
  },
  {
    id: 'witikon-language-cafe', cat: 'language', title: 'German conversation café in Witikon', coordinates: [8.594219, 47.360008], city: 'Zürich',
    venue: 'GZ Witikon, Witikonerstrasse 405', when: 'Tuesdays in even-numbered weeks, 11:30–12:30', cost: 'Free', attendance: 'No registration needed',
    about: 'Practise speaking German in an informal group. The café takes a break during city school holidays.',
    audience: 'Anyone who wants to practise German', tags: ['language'], url: 'https://gz-zh.ch/gz-witikon/programm/',
  },
  {
    id: 'bbz-advent-2026', cat: 'community', title: 'Advent gathering at BBZ Zürich', coordinates: [8.395218, 47.418839], city: 'Dietikon',
    venue: 'BBZ Zürich, Moosmattstrasse 30', when: '10 December 2026 from 14:30', through: '2026-12-10T23:59:59+01:00',
    cost: 'Ask the organizer about cost', attendance: 'Advance registration required',
    about: 'An Advent afternoon gathering at the Swiss Federation of the Blind and Visually Impaired’s community centre. Contact the centre to register.',
    audience: 'Blind and low-vision people', tags: ['blind-low-vision'], url: 'https://sbv-fsa.ch/bbz/zuerich/',
  },
  {
    id: 'bbz-ceramics', cat: 'community', title: 'Clay workshop at BBZ Zürich', coordinates: [8.395218, 47.418839], city: 'Dietikon',
    venue: 'BBZ Zürich, Moosmattstrasse 30', when: 'Usually Tuesdays', cost: 'Ask about course and materials fees', attendance: 'Contact the organizer',
    about: 'Work with clay at the BBZ. Contact the centre for the next workshop time and availability.',
    audience: 'Blind and low-vision people', tags: ['blind-low-vision'], url: 'https://sbv-fsa.ch/bbz/zuerich/',
  },
];

const year = new Date().getFullYear();
const thisYear = new RegExp(String.raw`(\d{1,2}\.? [^\s\d·–-]+) ${year}\b`, 'g');
const shortWhen = (w: string) => ((w.match(/\b(?:19|20)\d\d\b/g) || []).some((y) => +y !== year) ? w : w.replace(thisYear, '$1'));
function build(): EventFeature[] {
  const scheduled = (window.SWISS_EVENT_SERIES || []).flatMap(({ sessions, ...series }) => sessions.map((s) => ({ ...series, ...s })));
  const all = [...listings, ...(window.SWISS_WORKSHOPS || []), ...scheduled, ...(window.COMMUNITY_PROGRAMMES || []), ...(window.BERN_EVENTS || [])];
  return all.map(({ coordinates, ...listing }) => ({
    type: 'Feature', geometry: { type: 'Point', coordinates },
    properties: {
      cost: 'Check fees with the organizer', attendance: 'Contact the organizer for registration details', ...listing,
      when: shortWhen(listing.when), color: CATEGORIES[listing.cat].color,
      ink: CATEGORIES[listing.cat].ink || '#FFFFFF', category: CATEGORIES[listing.cat].label,
    },
  }));
}
let built: EventFeature[] | null = null;
function matches(event: EventFeature, preferences: string[], now = Date.now()) {
  const { through, tags } = event.properties;
  return (!through || Date.parse(through) >= now) && (!preferences.length || preferences.some((p) => tags.includes(p)));
}
export const EVENTS = {
  GLYPHS,
  get features(): EventFeature[] { return (built ||= build()); },
  matches,
  reset: (): void => { built = null; },
};

const PAGE = `<article class="ev-page" id="evPage" aria-hidden="true">
  <div class="ev-hero" id="evHero">
    <button class="fab ev-back" id="evBack" type="button" aria-label="Back"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M15 5l-7 7 7 7"/></svg></button>
  </div>
  <div class="ev-content" id="evContent">
    <div class="ev-cat" id="evCat"></div><h1 id="evTitle"></h1>
    <div class="ev-rows">
      <div class="ev-row"><svg viewBox="0 0 24 24" aria-hidden="true"><rect x="3.5" y="5" width="17" height="15.5" rx="3"/><path d="M3.5 10h17M8 3v4M16 3v4"/></svg><div><span id="evWhen"></span></div></div>
      <div class="ev-row"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11z"/><circle cx="12" cy="10" r="2.3"/></svg><div><span id="evVenue"></span><small id="evCity"></small></div></div>
      <div class="ev-row"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 7a2 2 0 0 1 2-2h12a2 2 0 0 1 2 2v2.5a2.5 2.5 0 0 0 0 5V17a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2v-2.5a2.5 2.5 0 0 0 0-5zM14 6.5v1.5M14 11.25v1.5M14 16v1.5"/></svg><div><span id="evCost"></span><small id="evAttendance"></small></div></div>
    </div>
    <p id="evAbout"></p><h2>Who it’s for</h2><p id="evAudience"></p>
    <label class="ev-related" hidden>Events at this map pin<select id="evRelated"></select></label>
    <a id="evOrganizer" target="_blank" rel="noopener noreferrer">Organiser details</a>
    <button class="ev-map-btn" id="evShowJourney" type="button">Show journey</button>
    <p id="evJourneyStatus" role="status"></p>
  </div>
</article>`;

let evPage: HTMLElement, evHero: HTMLElement, evContent: HTMLElement, related: HTMLSelectElement;
let eventJourneyButton: HTMLButtonElement, eventJourneyStatus: HTMLElement;
const byId = <T extends HTMLElement = HTMLElement>(id: string) => evPage.querySelector<T>('#' + id)!;
let pageEvent: EventFeature | null = null, layer: Layer | null = null, eventsAtPin: EventFeature[] = [], eventLocationRequest = 0;
const partOf = (id: string) => ({ d: id, h: 'event/' + encodeURIComponent(id) });
export const setEventsAtPin = (features: EventFeature[]): void => { eventsAtPin = features; };
export function openEvent(id: string) { if (layer && showEvent(id)) layer.open(partOf(id)); }

function renderEventPage(f: EventFeature) {
  const p = f.properties;
  pageEvent = f;
  const end = (e: EventFeature) => (e.properties.through ? Date.parse(e.properties.through) : Infinity);
  const choices = eventsAtPin.includes(f) ? eventsAtPin.slice().sort((a, b) => (end(a) - end(b)) || 0) : [];
  related.replaceChildren();
  related.parentElement!.hidden = choices.length < 2;
  if (choices.length > 1) {
    for (const { properties: q } of choices) related.add(new Option(`${q.title} · ${q.when}`, q.id));
    related.value = p.id;
  }
  evHero.style.setProperty('--c', p.color);
  evHero.style.setProperty('--cf', p.ink || '');
  evContent.style.setProperty('--c', p.color);
  [...evHero.children].forEach((n) => { if (n.id !== 'evBack') n.remove(); });
  evHero.insertAdjacentHTML('beforeend', `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="${EVENTS.GLYPHS[p.cat]}"/></svg>`);
  if (p.image) {
    const img = Object.assign(document.createElement('img'), { src: p.image, alt: '', onerror: () => img.remove() });
    evHero.appendChild(img);
  }
  const fields: [string, string][] = [
    ['evCat', p.category], ['evTitle', p.title], ['evWhen', p.when], ['evCost', p.cost], ['evAttendance', p.attendance],
    ['evVenue', p.venue], ['evCity', p.venue.toLowerCase().includes(p.city.toLowerCase()) ? '' : p.city], ['evAbout', p.about], ['evAudience', p.audience],
  ];
  for (const [id, val] of fields) byId(id).textContent = val;
  byId<HTMLAnchorElement>('evOrganizer').href = p.url;
  evPage.scrollTop = 0;
}

function showEvent(id: string): boolean {
  eventLocationRequest++; eventJourneyButton.disabled = false; eventJourneyStatus.textContent = '';
  const f = EVENTS.features.find((x) => x.properties.id === id);
  if (!f) return false;
  renderEventPage(f); blurSearch(); setMenu(false);
  evPage.classList.add('open'); evPage.setAttribute('aria-hidden', 'false');
  byId('evBack').focus();
  return true;
}
function hideEvent() { eventLocationRequest++; evPage.classList.remove('open'); evPage.setAttribute('aria-hidden', 'true'); }

export function mountEventPage(ctx: ExtensionContext): void {
  const box = document.createElement('div');
  box.innerHTML = PAGE;
  evPage = box.firstElementChild as HTMLElement;
  document.getElementById('searchWrap')!.before(evPage);
  ctx.onDispose(() => { evPage.remove(); pageEvent = null; layer = null; });
  evHero = byId('evHero'); evContent = byId('evContent'); related = byId<HTMLSelectElement>('evRelated');
  eventJourneyButton = byId<HTMLButtonElement>('evShowJourney'); eventJourneyStatus = byId('evJourneyStatus');
  const L = layer = ctx.layer('event', { close: hideEvent, reopen: (p) => typeof p.d === 'string' && showEvent(p.d) });
  ctx.readAddress(30, (url) => {
    const m = url.hash.match(/^#event\/(.+)$/);
    let id = '';
    try { id = m ? decodeURIComponent(m[1]) : ''; } catch { /* cut short */ }
    return id ? [{ k: 'event', part: partOf(id) }] : [];
  });
  related.addEventListener('change', () => { if (showEvent(related.value)) L.open(partOf(related.value)); });
  byId('evBack').addEventListener('click', () => L.close());
  eventJourneyButton.addEventListener('click', () => {
    const event = pageEvent;
    if (!event) return;
    if (!window.isSecureContext || !navigator.geolocation) {
      eventJourneyStatus.textContent = !window.isSecureContext ? 'Open this page over HTTPS to use your location.' : 'This browser can’t share your location.';
      return;
    }
    const request = ++eventLocationRequest;
    eventJourneyButton.disabled = true;
    eventJourneyStatus.textContent = 'Finding your current location…';
    navigator.geolocation.getCurrentPosition((pos) => {
      if (request !== eventLocationRequest) return;
      eventJourneyButton.disabled = false;
      if (!inSwitzerland([pos.coords.longitude, pos.coords.latitude])) { eventJourneyStatus.textContent = 'Journeys are available from locations in Switzerland.'; return; }
      onPosition(pos);
      const destination = event.properties.areaOnly ? `${event.properties.title} (${event.properties.city} area)` : event.properties.title;
      hideEvent(); L.closed();
      showDestinationJourney({ title: destination, lngLat: event.geometry.coordinates });
    }, (error) => {
      if (request !== eventLocationRequest) return;
      eventJourneyButton.disabled = false;
      const native = (window as unknown as { Capacitor?: { isNativePlatform?(): boolean } }).Capacitor?.isNativePlatform?.();
      eventJourneyStatus.textContent = error.code === 1
        ? (native ? 'Allow the app to use your location in Android’s settings, then tap Show journey again.' : 'Allow location access in your browser, then tap Show journey again.')
        : 'Your location could not be found. Tap Show journey to try again.';
    }, { enableHighAccuracy: true, maximumAge: 30000, timeout: 15000 });
  });
}

export type EventCategory = SearchCategory & { events: (event: EventProperties) => boolean };
const eventCategories = new WeakSet<SearchCategory>();
export function eventCategory(c: EventCategory): EventCategory { eventCategories.add(c); return c; }
const CATEGORY_CARDS = 6, NEWCOMER_TAGS = ['newcomers', 'language'];
const SUPPORT_TAGS = ['newcomers', 'language', 'free-food', 'blind-low-vision', 'deaf', 'wheelchair', 'adaptive-sport'];
export const EVENT_MIN_ZOOM = OVERLAY_MIN_ZOOM;
export const eventMarkers = new Map<string, maplibregl.Marker>();
interface EventVenue { point: maplibregl.Point; coordinates: LngLat; features: EventFeature[] }

export function visibleEvents() {
  const preferences = SETTINGS.eventTags(), newcomer = SETTINGS.prefs().newcomer;
  return EVENTS.features.filter((e) => EVENTS.matches(e, preferences) && (newcomer || !e.properties.tags.some((t) => NEWCOMER_TAGS.includes(t))));
}
export function clearCards() { for (const m of eventMarkers.values()) m.remove(); eventMarkers.clear(); }

function compareEvents(a: EventFeature, b: EventFeature) {
  const f = a.properties, s = b.properties;
  const sup = (e: EventProperties) => Number(e.tags.some((t) => SUPPORT_TAGS.includes(t)));
  const due = (e: EventProperties) => (e.through ? Date.parse(e.through) : Infinity);
  return sup(s) - sup(f) || Number(Boolean(f.areaOnly)) - Number(Boolean(s.areaOnly)) || due(f) - due(s) || f.id.localeCompare(s.id);
}

export function updateCards() {
  const picked = searchState.category, catEvents = picked && eventCategories.has(picked) ? (picked as EventCategory).events : null;
  if ((picked && !catEvents) || (!catEvents && !overlayGroups().includes('events')) || (catEvents && journey.dest) || map.getZoom() < EVENT_MIN_ZOOM) { clearCards(); return; }
  const { clientWidth, clientHeight } = map.getContainer();
  const topUi = parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--top-ui')) || 0;
  const venues = new Map<string, EventVenue>();
  const features = catEvents ? EVENTS.features.filter((f) => EVENTS.matches(f, []) && catEvents(f.properties)) : visibleEvents();
  for (const f of features) {
    const coords = f.geometry.coordinates, key = coords.join(',');
    let venue = venues.get(key);
    if (!venue) {
      const point = map.project(coords);
      if (point.x < 75 || point.x > clientWidth - 75 || point.y < topUi + 70 || point.y > clientHeight + 186) continue;
      venues.set(key, (venue = { point, coordinates: coords, features: [] }));
    }
    venue.features.push(f);
  }
  const candidates = [...venues.values()];
  for (const v of candidates) v.features.sort(compareEvents);
  candidates.sort((a, b) => compareEvents(a.features[0], b.features[0]));
  const shown: EventVenue[] = [];
  for (const v of candidates) {
    const overlap = shown.find((o) => Math.abs(o.point.x - v.point.x) < 158 && Math.abs(o.point.y - v.point.y) < 202);
    if (!overlap) { if (!catEvents || shown.length < CATEGORY_CARDS) shown.push(v); }
    else if (map.getZoom() >= map.getMaxZoom() - 0.01) overlap.features.push(...v.features);
  }
  const next = new Map<string, maplibregl.Marker>();
  for (const v of shown) {
    const key = v.coordinates.join(',') + '|' + v.features.map((f) => f.properties.id).join(',');
    const marker = eventMarkers.get(key)
      ?? new maplibregl.Marker({ element: makeVenueCard(v.features), anchor: 'bottom' }).setLngLat(v.coordinates).addTo(map);
    eventMarkers.delete(key);
    next.set(key, marker);
  }
  clearCards();
  for (const [k, m] of next) eventMarkers.set(k, m);
}

function makeVenueCard(features: EventFeature[]) {
  const ev = features[0].properties;
  const photo = Object.assign(h('img'), { loading: 'lazy', alt: '' });
  const button = Object.assign(h('button', ev.image ? 'ev-body' : 'ev-body no-photo', photo,
    h('span', 'ev-caption', h('strong', null, ev.title), h('small', null, (ev.areaOnly ? 'Town area · ' : '') + ev.when))), { type: 'button' });
  photo.addEventListener('error', () => button.classList.add('no-photo'));
  if (ev.image) photo.src = ev.image;
  button.addEventListener('click', (e) => { e.stopPropagation(); setEventsAtPin(features); openEvent(ev.id); });
  return h('div', 'ev-card', h('div', 'ev-inner', button));
}

const languageCourses: EventCategory = eventCategory({
  key: 'language', label: 'Language courses', newcomer: true, subtitle: 'Show them on the map',
  icon: { color: 'var(--navy)', svg: `<path d="${EVENTS.GLYPHS.language}"/>` },
  events: (e) => e.tags.includes('language'),
  enter() {
    updateCards();
    if (eventMarkers.size) return;
    const from = searchOrigin();
    const near = EVENTS.features.filter((f) => EVENTS.matches(f, []) && languageCourses.events(f.properties))
      .map((f): [EventFeature, number] => [f, distKm(from, f.geometry.coordinates)]).sort((a, b) => a[1] - b[1]);
    if (!near.length) { showToast(`No ${languageCourses.label.toLowerCase()} found.`); return; }
    map.flyTo({ center: near[0][0].geometry.coordinates, zoom: Math.max(map.getZoom(), 14), speed: 1.4 });
  },
  words: ['language course', 'language courses', 'language cafe', 'german course', 'german courses', 'learn german', 'learn french',
    'deutschkurs', 'deutschkurse', 'sprachkurs', 'sprachkurse', 'cours de francais', 'corso di italiano', 'integration course'],
});

const ROWS = [
  { setting: 'lowVision', title: 'Blind or low vision', note: 'Events and groups for blind and low-vision people.', icon: { path: 'M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12zM12 9a3 3 0 1 0 0 6 3 3 0 1 0 0-6z', color: 'var(--rose)' } },
  { setting: 'freeFood', title: 'Free food', icon: { path: 'M7 3v7a2 2 0 0 0 4 0V3M9 10v11M16 21V3c-2 1.5-3 4-3 7h3', color: 'var(--tang)' } },
  { setting: 'women', title: 'Women’s groups', icon: { path: 'M12 4a3.5 3.5 0 1 0 0 7 3.5 3.5 0 1 0 0-7zM5 20.5a7 7 0 0 1 14 0', color: 'var(--rose)' } },
  { setting: 'adaptiveSport', title: 'Adaptive sport', note: 'Sport for disabled people.', icon: { path: 'M12 3a9 9 0 1 0 0 18a9 9 0 1 0 0-18zM12 8l3.8 2.8-1.5 4.5H9.7L8.2 10.8z', color: 'var(--sun)', ink: '#344D77' } },
];

export function activate(ctx: ExtensionContext): void {
  EVENTS.reset();
  mountEventPage(ctx);
  ctx.contribute('map.overlays', { id: 'events', label: 'Events', groups: ['events'], update: updateCards });
  const onZoom = () => { if (eventMarkers.size && map.getZoom() < EVENT_MIN_ZOOM) updateCards(); };
  map.on('moveend', updateCards); map.on('zoom', onZoom); map.on('resize', updateCards);
  ctx.onDispose(() => {
    map.off('moveend', updateCards); map.off('zoom', onZoom); map.off('resize', updateCards);
    clearCards();
    if (searchState.category === languageCourses) exitCategory();
  });
  ctx.contribute('search.categories', languageCourses);
  ctx.contribute('settings.parts', {
    where: 'sections',
    element: section({
      title: 'Events for you', rows: ROWS.map((r) => switchRow(r)),
      notes: ['You see events matching any option you turn on, and language courses with “New to Switzerland”. With all off, you see every event.'],
    }),
  });
}
