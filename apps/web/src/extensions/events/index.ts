import * as maplibregl from 'maplibre-gl';
import { h } from '../../app/sheet.ts';
import { onPosition, onPositionError, requestPosition } from '../../app/location.ts';
import { blurSearch, showDestinationJourney } from '../../app/trip-ends.ts';
import { hashId, mapOn, section, switchRow, type ExtensionContext } from '../host.ts';
import type { Layer } from '../../layers.ts';
import { map } from '../../app/map.ts';
import { overlayGroups, OVERLAY_MIN_ZOOM, setMenu } from '../../app/overlays.ts';
import { journey, searchState } from '../../app/state.ts';
import { SETTINGS } from '../../settings.ts';
import { exitCategory, type SearchCategory } from '../../app/categories.ts';
import { closeBoard } from '../../app/platforms.ts';
import { inWords } from '../../app/journey-steps.ts';
import { keepNamesClear, speakPins, transit, transitTaps } from '../../app/transit.ts';
import { searchOrigin } from '../../app/search-places.ts';
import { distKm } from '../../geo.ts';
import { nowMs } from '../../now.ts';
import { fromSwiss, nextDay } from '../../swiss-time.ts';
import { showToast } from '../../toast.ts';
type EventKind = EventListing['cat'];
export interface EventProperties extends Omit<EventListing, 'coordinates'> {
  cost: string;
  attendance: string;
  color: string;
  ink: string;
  category: string;
  start?: { date: string; time: string };
}
export interface EventFeature {
  type: 'Feature';
  geometry: { type: 'Point'; coordinates: LngLat };
  properties: EventProperties;
}
const CAT_LIST: [EventKind, string, string, string, string?][] = [
  [
    'language',
    '#344D77',
    'Language',
    'M5 5h14a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-8l-4 3.5V17H5a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2z',
  ],
  ['food', '#FF7241', 'Community meal', 'M7 3v7a2 2 0 0 0 4 0V3M9 10v11M16 21V3c-2 1.5-3 4-3 7h3'],
  [
    'legal',
    '#344D77',
    'Advice',
    'M12 4v16M7 20h10M5 7h14M5 7l-2.5 6a2.5 2.5 0 0 0 5 0zM19 7l-2.5 6a2.5 2.5 0 0 0 5 0z',
  ],
  ['jobs', '#344D77', 'Work & training', 'M4 8h16v11H4zM9 8V5.5h6V8M4 13h16'],
  ['workshop', '#C55A82', 'Creative workshop', 'M4 16l-1 5 5-1L20 8l-4-4zM13 7l4 4'],
  [
    'community',
    '#C55A82',
    'Meetup',
    'M12 20s-7.5-4.6-7.5-10.2A4.2 4.2 0 0 1 12 7.3a4.2 4.2 0 0 1 7.5 2.5C19.5 15.4 12 20 12 20z',
  ],
  ['sport', '#FFD34B', 'Sport', 'M12 3a9 9 0 1 0 0 18a9 9 0 1 0 0-18zM12 8l3.8 2.8-1.5 4.5H9.7L8.2 10.8z', '#344D77'],
  [
    'kids',
    '#FFD34B',
    'Kids & learning',
    'M3 6h6a3 3 0 0 1 3 3v11a2.5 2.5 0 0 0-2.5-2.5H3zM21 6h-6a3 3 0 0 0-3 3v11a2.5 2.5 0 0 1 2.5-2.5H21z',
    '#344D77',
  ],
  ['health', '#FF7241', 'Health', 'M12 5v14M5 12h14'],
];
const CATEGORIES = Object.fromEntries(
  CAT_LIST.map(([k, color, label, glyph, ink]) => [k, { color, label, glyph, ink }]),
) as Record<EventKind, { color: string; ink?: string; label: string; glyph: string }>;
const GLYPHS = Object.fromEntries(CAT_LIST.map(([k, , , g]) => [k, g])) as Record<EventKind, string>;
const ev = (
  id: string,
  cat: EventKind,
  title: string,
  coordinates: LngLat,
  city: string,
  venue: string,
  when: string,
  cost: string,
  attendance: string,
  about: string,
  audience: string,
  tags: string[],
  url: string,
  through?: string,
): EventListing => ({
  id,
  cat,
  title,
  coordinates,
  city,
  venue,
  when,
  cost,
  attendance,
  about,
  audience,
  tags,
  url,
  ...(through ? { through } : {}),
});
const listings: EventListing[] = [
  ev(
    'speak-out-dinner',
    'food',
    'Free dinner at Speak-Out',
    [8.544008, 47.374928],
    'Zürich',
    'Gassenküche Speak-Out, Häringstrasse 3',
    'Weekdays from 20:00',
    'Free meal',
    'Drop in',
    'A warm meal is served from 20:00. Check the visitor page for seasonal Wednesday closures.',
    'Open to everyone',
    ['free-food'],
    'https://www.speakout-zueri.ch/besuchen',
  ),
  ev(
    'aoz-german-oerlikon',
    'language',
    'Beginner German at PBZ Oerlikon',
    [8.545239, 47.411751],
    'Zürich',
    'PBZ Oerlikon, Hofwiesenstrasse 379',
    'Tuesdays, 09:30–11:30',
    'Free',
    'No registration needed',
    'Practise German for everyday situations. See AOZ’s course page for holiday closures.',
    'Adults in the city of Zürich who speak little or no German',
    ['language', 'newcomers'],
    'https://aoz.ch/de/kurse-und-angebote/deutsch-der-bibliothek',
  ),
  ev(
    'witikon-language-cafe',
    'language',
    'German conversation café in Witikon',
    [8.594219, 47.360008],
    'Zürich',
    'GZ Witikon, Witikonerstrasse 405',
    'Tuesdays in even-numbered weeks, 11:30–12:30',
    'Free',
    'No registration needed',
    'Practise speaking German in an informal group. The café takes a break during city school holidays.',
    'Anyone who wants to practise German',
    ['language'],
    'https://gz-zh.ch/gz-witikon/programm/',
  ),
  ev(
    'bbz-advent-2026',
    'community',
    'Advent gathering at BBZ Zürich',
    [8.395218, 47.418839],
    'Dietikon',
    'BBZ Zürich, Moosmattstrasse 30',
    '10 December 2026 from 14:30',
    'Ask the organizer about cost',
    'Advance registration required',
    'An Advent afternoon gathering at the Swiss Federation of the Blind and Visually Impaired’s community centre. Contact the centre to register.',
    'Blind and low-vision people',
    ['blind-low-vision'],
    'https://sbv-fsa.ch/bbz/zuerich/',
    '2026-12-10T23:59:59+01:00',
  ),
  ev(
    'bbz-ceramics',
    'community',
    'Clay workshop at BBZ Zürich',
    [8.395218, 47.418839],
    'Dietikon',
    'BBZ Zürich, Moosmattstrasse 30',
    'Usually Tuesdays',
    'Ask about course and materials fees',
    'Contact the organizer',
    'Work with clay at the BBZ. Contact the centre for the next workshop time and availability.',
    'Blind and low-vision people',
    ['blind-low-vision'],
    'https://sbv-fsa.ch/bbz/zuerich/',
  ),
];
const year = new Date().getFullYear(),
  thisYear = new RegExp(String.raw`(\d{1,2}\.? [^\s\d·–-]+) ${year}\b`, 'g');
const shortWhen = (w: string) =>
  (w.match(/\b(?:19|20)\d\d\b/g) || []).some((y) => +y !== year) ? w : w.replace(thisYear, '$1');
const MONTHS = 'Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec'.split(' ');
/** The Swiss date and time a listing starts with ("23 Nov 2026 · 14:00–16:00"), if it does. */
const startOf = (when: string): EventProperties['start'] =>
  ((m) =>
    m && MONTHS.includes(m[2])
      ? {
          date: `${m[3]}-${String(MONTHS.indexOf(m[2]) + 1).padStart(2, '0')}-${m[1].padStart(2, '0')}`,
          time: m[4].padStart(5, '0'),
        }
      : undefined)(/^(\d{1,2}) ([A-Z][a-z]{2}) (\d{4}) · (\d{1,2}:\d{2})/.exec(when));
/** When a listing of one date only is over: at its end time, else as that day ends. */
const endOf = (when: string): string | undefined => {
  const start = startOf(when),
    m = /^[^·]+ · \d{1,2}:\d{2}(?:\s*[–-]\s*(\d{1,2}:\d{2}))?(?: Uhr)?$/.exec(when);
  if (!start || !m) return;
  const end = m[1]?.padStart(5, '0'),
    ms = end ? fromSwiss(end > start.time ? start.date : nextDay(start.date, 1), end) : NaN;
  const at = Number.isFinite(ms) ? ms : fromSwiss(nextDay(start.date, 1), '00:00');
  return Number.isFinite(fromSwiss(start.date, start.time)) ? new Date(at).toISOString() : undefined;
};
const build = (): EventFeature[] =>
  [
    ...listings,
    ...(window.SWISS_WORKSHOPS || []),
    ...(window.COMMUNITY_PROGRAMMES || []),
    ...(window.BERN_EVENTS || []),
    ...(window.SWISS_EVENT_SERIES || []).flatMap(({ sessions, ...series }) =>
      sessions.map((s) => ({ ...series, ...s })),
    ),
  ].map(({ coordinates, ...listing }) => ({
    type: 'Feature',
    geometry: { type: 'Point', coordinates },
    properties: {
      cost: 'Check fees with the organizer',
      attendance: 'Contact the organizer for registration details',
      ...listing,
      when: shortWhen(listing.when),
      start: startOf(listing.when),
      through: listing.through || endOf(listing.when),
      color: CATEGORIES[listing.cat].color,
      ink: CATEGORIES[listing.cat].ink || '#FFFFFF',
      category: CATEGORIES[listing.cat].label,
    },
  }));
let built: EventFeature[] | null = null;
const matches = ({ properties: { through, tags } }: EventFeature, preferences: string[], now = Date.now()) =>
  (!through || Date.parse(through) >= now) && (!preferences.length || preferences.some((p) => tags.includes(p)));
export const EVENTS = {
  GLYPHS,
  get features(): EventFeature[] {
    return (built ||= build());
  },
  matches,
  reset: (): void => {
    built = null;
  },
};
const BACK_SVG =
  '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.8" ' +
  'stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M15 5l-7 7 7 7"/></svg>';
const evRow = (svg: string, inner: string) =>
  `<div class="ev-row"><svg viewBox="0 0 24 24" aria-hidden="true">${svg}</svg><div>${inner}</div></div>`;
const PAGE = `<article class="ev-page" id="evPage" aria-hidden="true">
  <div class="ev-hero" id="evHero"><button class="fab ev-back" id="evBack" type="button" aria-label="Back">${BACK_SVG}</button></div>
  <div class="ev-content" id="evContent">
    <div class="ev-cat" id="evCat"></div><h1 id="evTitle"></h1>
    <div class="ev-rows">
      ${evRow('<rect x="3.5" y="5" width="17" height="15.5" rx="3"/><path d="M3.5 10h17M8 3v4M16 3v4"/>', '<span id="evWhen"></span><small id="evOver" hidden>This event is over</small>')}
      ${evRow(
        '<path d="M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11z"/><circle cx="12" cy="10" r="2.3"/>',
        '<span id="evVenue" translate="no"></span><small id="evCity" translate="no"></small>',
      )}
      ${evRow(
        '<path d="M4 7a2 2 0 0 1 2-2h12a2 2 0 0 1 2 2v2.5a2.5 2.5 0 0 0 0 5V17a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2v-2.5a2.5 2.5 0 0 0 0-5zM14 6.5v1.5M14 11.25v1.5M14 16v1.5"/>',
        '<span id="evCost"></span><small id="evAttendance"></small>',
      )}
    </div>
    <p id="evAbout"></p><h2>Who it’s for</h2><p id="evAudience"></p>
    <label class="ev-related" hidden>Events at this map pin<select id="evRelated"></select></label>
    <a id="evOrganizer" target="_blank" rel="noopener noreferrer">Organiser details</a>
    <button class="ev-map-btn" id="evShowJourney" type="button">Show journey</button>
    <p id="evJourneyStatus" role="status"></p>
  </div>
</article>`;
let evPage: HTMLElement,
  evHero: HTMLElement,
  evContent: HTMLElement,
  related: HTMLSelectElement,
  eventJourneyButton: HTMLButtonElement,
  eventJourneyStatus: HTMLElement;
const byId = <T extends HTMLElement = HTMLElement>(id: string) => evPage.querySelector<T>('#' + id)!;
let pageEvent: EventFeature | null = null,
  layer: Layer | null = null,
  eventsAtPin: EventFeature[] = [],
  eventLocationRequest = 0;
const partOf = (id: string) => ({ d: id, h: 'event/' + encodeURIComponent(id) }),
  dueOf = (e: EventProperties) => (e.through ? Date.parse(e.through) : Infinity);
export const setEventsAtPin = (features: EventFeature[]): void => {
  eventsAtPin = features;
};
export function openEvent(id: string) {
  if (layer && showEvent(id)) layer.open(partOf(id));
}
function renderEventPage(f: EventFeature) {
  const p = f.properties;
  pageEvent = f;
  const choices = eventsAtPin.includes(f)
    ? eventsAtPin.slice().sort((a, b) => dueOf(a.properties) - dueOf(b.properties) || 0)
    : [];
  related.replaceChildren(
    ...(choices.length > 1 ? choices.map(({ properties: q }) => new Option(`${q.title} · ${q.when}`, q.id)) : []),
  );
  [related.parentElement!.hidden, related.value] = [choices.length < 2, p.id];
  evHero.style.setProperty('--c', p.color);
  evHero.style.setProperty('--cf', p.ink || '');
  evContent.style.setProperty('--c', p.color);
  [...evHero.children].forEach((n) => {
    if (n.id !== 'evBack') n.remove();
  });
  evHero.insertAdjacentHTML(
    'beforeend',
    `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="${EVENTS.GLYPHS[p.cat]}"/></svg>`,
  );
  if (p.image)
    evHero.appendChild(
      Object.assign(document.createElement('img'), {
        src: p.image,
        alt: '',
        onerror(this: HTMLImageElement) {
          this.remove();
        },
      }),
    );
  for (const [id, val] of [
    ['evCat', p.category],
    ['evTitle', p.title],
    ['evWhen', p.when],
    ['evCost', p.cost],
    ['evAttendance', p.attendance],
    ['evVenue', p.venue],
    ['evCity', p.venue.toLowerCase().includes(p.city.toLowerCase()) ? '' : p.city],
    ['evAbout', p.about],
    ['evAudience', p.audience],
  ])
    byId(id).textContent = val;
  const over = dueOf(p) < nowMs();
  [byId('evOver').hidden, eventJourneyButton.hidden] = [!over, over];
  [byId<HTMLAnchorElement>('evOrganizer').href, evPage.scrollTop] = [p.url, 0];
}
const togglePage = (open: boolean) => (
  evPage.classList.toggle('open', open), evPage.setAttribute('aria-hidden', String(!open))
);
function showEvent(id: string): boolean {
  [eventLocationRequest, eventJourneyButton.disabled, eventJourneyStatus.textContent] = [
    eventLocationRequest + 1,
    false,
    '',
  ];
  const f = EVENTS.features.find((x) => x.properties.id === id);
  if (!f) return false;
  renderEventPage(f);
  blurSearch();
  setMenu(false);
  togglePage(true);
  sendPins();
  byId('evBack').focus();
  return true;
}
const hideEvent = () => (eventLocationRequest++, togglePage(false), (pageEvent = null), sendPins());
export function mountEventPage(ctx: ExtensionContext): void {
  evPage = Object.assign(document.createElement('div'), { innerHTML: PAGE }).firstElementChild as HTMLElement;
  document.getElementById('searchWrap')!.before(evPage);
  ctx.onDispose(() => (evPage.remove(), delete transitTaps.event, ([pageEvent, layer] = [null, null])));
  transitTaps.event = ({ id }) => {
    const venue = pins.find((v) => v.features[0].properties.id === id);
    if (venue) setEventsAtPin(venue.features), openEvent(id);
  };
  [evHero, evContent, related, eventJourneyButton, eventJourneyStatus] = [
    byId('evHero'),
    byId('evContent'),
    byId<HTMLSelectElement>('evRelated'),
    byId<HTMLButtonElement>('evShowJourney'),
    byId('evJourneyStatus'),
  ];
  const L = (layer = ctx.layer('event', {
    close: hideEvent,
    reopen: (p) => typeof p.d === 'string' && showEvent(p.d),
  }));
  ctx.readAddress(30, (url) => ((id) => (id ? [{ k: 'event', part: partOf(id) }] : []))(hashId(url, '#event/')));
  related.addEventListener('change', () => {
    if (showEvent(related.value)) L.open(partOf(related.value));
  });
  byId('evBack').addEventListener('click', () => L.close());
  eventJourneyButton.addEventListener('click', () => {
    const event = pageEvent;
    if (!event) return;
    const plan = () => {
      const { title, city, areaOnly, start } = event.properties;
      hideEvent();
      L.closed();
      const ahead = start && fromSwiss(start.date, start.time) > nowMs();
      if (ahead) closeBoard(); // a plan with its own time leaves the board open
      showDestinationJourney(
        { title: areaOnly ? `${title} (${city} area)` : title, lngLat: event.geometry.coordinates },
        false,
        undefined,
        ahead ? { query: { mode: 'arr', ...start } } : undefined,
      );
    };
    // Without a position in Switzerland the planner asks for a start itself.
    if (searchState.tripStart || !window.isSecureContext || !navigator.geolocation) return plan();
    const request = ++eventLocationRequest,
      current = () => request === eventLocationRequest;
    [eventJourneyButton.disabled, eventJourneyStatus.textContent] = [true, 'Finding your current location…'];
    requestPosition(
      (pos) => {
        if (current()) onPosition(pos), plan();
      },
      (error) => {
        if (current()) onPositionError(error), plan();
      },
      { enableHighAccuracy: true, maximumAge: 30000, timeout: 15000 },
    );
  });
}
export type EventCategory = SearchCategory & { events: (event: EventProperties) => boolean };
const eventCategories = new WeakSet<SearchCategory>();
export const eventCategory = (c: EventCategory): EventCategory => (eventCategories.add(c), c);
const CATEGORY_CARDS = 6,
  // A card with its tail, above its place; the room around a pin of the map, as on the phones, and how many there are.
  CARD = { side: 75, up: 196 },
  PIN_ROOM = 44,
  PINS = 60,
  NEWCOMER_TAGS = ['newcomers', 'language'];
const SUPPORT_TAGS = ['newcomers', 'language', 'free-food', 'blind-low-vision', 'deaf', 'wheelchair', 'adaptive-sport'];
export const EVENT_MIN_ZOOM = OVERLAY_MIN_ZOOM,
  eventMarkers = new Map<string, maplibregl.Marker>();
interface EventVenue {
  point: maplibregl.Point;
  coordinates: LngLat;
  features: EventFeature[];
  /** A card over it lies in the view. */
  card: boolean;
}
export function visibleEvents() {
  const preferences = SETTINGS.eventTags(),
    newcomer = SETTINGS.prefs().newcomer;
  return EVENTS.features.filter(
    (e) =>
      EVENTS.matches(e, preferences) &&
      (preferences.length || newcomer || !e.properties.tags.some((t) => NEWCOMER_TAGS.includes(t))),
  );
}
export const clearCards = () => {
  eventMarkers.forEach((m) => m.remove());
  eventMarkers.clear();
  keepNamesClear('events', null);
  pins = [];
  sendPins();
};
/** The venues whose card has no room: the map's engine draws them, as on the phones. */
let pins: EventVenue[] = [],
  sent = '[]';
const moreEvents = (n: number) => (n > 1 ? `+${n} more events` : n ? '+1 more event' : '');
function sendPins() {
  const told = pins.map(({ coordinates: at, features }) => {
      const { id, title, cat } = features[0].properties,
        name = inWords(title);
      return {
        id,
        at,
        name,
        spoken: [name, inWords(moreEvents(features.length - 1))].filter(Boolean).join(', '),
        glyph: `<path d="${GLYPHS[cat]}"/>`,
        count: features.length,
        selected: !!pageEvent && features.includes(pageEvent),
      };
    }),
    now = JSON.stringify(told);
  if (now === sent) return;
  sent = now;
  transit('events', told);
  speakPins();
}
const compareEvents = ({ properties: f }: EventFeature, { properties: s }: EventFeature) =>
  ((sup) => sup(s) - sup(f) || +!!f.areaOnly - +!!s.areaOnly || dueOf(f) - dueOf(s) || f.id.localeCompare(s.id))(
    (e: EventProperties) => +e.tags.some((t) => SUPPORT_TAGS.includes(t)),
  );
export function updateCards() {
  const picked = searchState.category,
    catEvents = picked && eventCategories.has(picked) ? (picked as EventCategory).events : null;
  if (
    (picked && !catEvents) ||
    (!catEvents && !overlayGroups().includes('events')) ||
    (catEvents && journey.dest) ||
    map.getZoom() < EVENT_MIN_ZOOM
  )
    return clearCards();
  const { clientWidth, clientHeight } = map.getContainer(),
    topUi = parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--top-ui')) || 0;
  const venues = new Map<string, EventVenue>(),
    features = catEvents
      ? EVENTS.features.filter((f) => EVENTS.matches(f, []) && catEvents(f.properties))
      : visibleEvents();
  for (const f of features) {
    const coords = f.geometry.coordinates,
      key = coords.join(',');
    let venue = venues.get(key);
    if (!venue) {
      const point = map.project(coords),
        { x, y } = point;
      if (x < 0 || x > clientWidth || y < 0 || y > clientHeight + 186) continue;
      const card = x >= CARD.side && x <= clientWidth - CARD.side && y >= topUi + 70;
      venues.set(key, (venue = { point, coordinates: coords, features: [], card }));
    }
    venue.features.push(f);
  }
  const candidates = [...venues.values()],
    shown: EventVenue[] = [],
    next = new Map<string, maplibregl.Marker>();
  candidates.forEach((v) => v.features.sort(compareEvents));
  candidates.sort((a, b) => compareEvents(a.features[0], b.features[0]));
  const without: EventVenue[] = [];
  for (const v of candidates) {
    const overlap = shown.find((o) => Math.abs(o.point.x - v.point.x) < 158 && Math.abs(o.point.y - v.point.y) < 202);
    if (v.card && !overlap && (!catEvents || shown.length < CATEGORY_CARDS)) shown.push(v);
    else if (v.card && overlap && map.getZoom() >= map.getMaxZoom() - 0.01) overlap.features.push(...v.features);
    else without.push(v);
  }
  for (const v of shown) {
    const key = v.coordinates.join(',') + '|' + v.features.map((f) => f.properties.id).join(',');
    next.set(
      key,
      eventMarkers.get(key) ??
        new maplibregl.Marker({ element: makeVenueCard(v.features), anchor: 'bottom' })
          .setLngLat(v.coordinates)
          .addTo(map),
    );
    eventMarkers.delete(key);
  }
  eventMarkers.forEach((m) => m.remove());
  eventMarkers.clear();
  next.forEach((m, k) => eventMarkers.set(k, m));
  const cards = [...next.values()].map((m) => ({ at: m.getLngLat(), up: m.getElement().offsetHeight }));
  keepNamesClear(
    'events',
    cards.length
      ? () =>
          cards.map(({ at, up }) => {
            const { x, y } = map.project(at);
            return [x - CARD.side, y - up, x + CARD.side, y];
          })
      : null,
  );
  pins = [];
  for (const v of without) {
    const { x, y } = v.point;
    if (
      pins.length < PINS &&
      !shown.some(({ point: c }) => Math.abs(c.x - x) < CARD.side && y <= c.y && y > c.y - CARD.up) &&
      !pins.some(({ point: c }) => Math.abs(c.x - x) < PIN_ROOM && Math.abs(c.y - y) < PIN_ROOM)
    )
      pins.push(v);
  }
  sendPins();
}
function makeVenueCard(features: EventFeature[]) {
  const ev = features[0].properties,
    photo = Object.assign(h('img'), { loading: 'lazy', alt: '', ...(ev.image ? { src: ev.image } : {}) });
  const button = Object.assign(
    h(
      'button',
      ev.image ? 'ev-body' : 'ev-body no-photo',
      photo,
      h(
        'span',
        'ev-caption',
        h('strong', null, ev.title),
        h('small', null, (ev.areaOnly ? 'Town area · ' : '') + ev.when),
        features.length > 1 && h('small', null, moreEvents(features.length - 1)),
      ),
    ),
    { type: 'button' },
  );
  photo.addEventListener('error', () => button.classList.add('no-photo'));
  button.addEventListener('click', (e) => (e.stopPropagation(), setEventsAtPin(features), openEvent(ev.id)));
  return h('div', 'ev-card', h('div', 'ev-inner', button));
}
const languageCourses: EventCategory = eventCategory({
  key: 'language',
  label: 'Language courses',
  newcomer: true,
  subtitle: 'Show them on the map',
  icon: { color: 'var(--navy)', svg: `<path d="${GLYPHS.language}"/>` },
  events: (e) => e.tags.includes('language'),
  enter() {
    updateCards();
    if (eventMarkers.size) return;
    const from = searchOrigin();
    const near = EVENTS.features
      .filter((f) => EVENTS.matches(f, []) && languageCourses.events(f.properties))
      .map((f): [EventFeature, number] => [f, distKm(from, f.geometry.coordinates)])
      .sort((a, b) => a[1] - b[1]);
    if (!near.length) return void showToast(`No ${languageCourses.label.toLowerCase()} found.`);
    map.flyTo({ center: near[0][0].geometry.coordinates, zoom: Math.max(map.getZoom(), 14), speed: 1.4 });
  },
});
const ROWS = [
  {
    setting: 'lowVision',
    title: 'Blind or low vision',
    note: 'Events and groups for blind and low-vision people.',
    icon: {
      path: 'M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12zM12 9a3 3 0 1 0 0 6 3 3 0 1 0 0-6z',
      color: 'var(--rose)',
    },
  },
  { setting: 'freeFood', title: 'Free food', icon: { path: GLYPHS.food, color: 'var(--tang)' } },
  {
    setting: 'women',
    title: 'Women’s groups',
    icon: { path: 'M12 4a3.5 3.5 0 1 0 0 7 3.5 3.5 0 1 0 0-7zM5 20.5a7 7 0 0 1 14 0', color: 'var(--rose)' },
  },
  {
    setting: 'adaptiveSport',
    title: 'Adaptive sport',
    note: 'Sport for disabled people.',
    icon: { path: GLYPHS.sport, color: 'var(--sun)', ink: '#344D77' },
  },
];
export function activate(ctx: ExtensionContext): void {
  EVENTS.reset();
  mountEventPage(ctx);
  ctx.contribute('map.overlays', { id: 'events', label: 'Events', groups: ['events'], update: updateCards });
  mapOn(ctx, map, [
    ['moveend', updateCards],
    [
      'zoom',
      () => {
        if (eventMarkers.size && map.getZoom() < EVENT_MIN_ZOOM) updateCards();
      },
    ],
    ['resize', updateCards],
  ]);
  ctx.onDispose(() => (clearCards(), searchState.category === languageCourses && exitCategory()));
  ctx.contribute('search.categories', languageCourses);
  ctx.contribute('settings.parts', {
    where: 'sections',
    element: section({
      title: 'Events for you',
      rows: ROWS.map(switchRow),
      notes: [
        'You see events matching any option you turn on, and language courses with “New to Switzerland”. With all off, you see every event.',
      ],
    }),
  });
}
