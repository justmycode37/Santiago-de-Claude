// ---- The events add-on: community events (events.ts) as cards on the map, their page, the "Language courses"
//      search category and Settings › "Events for you". Its data (three generated scripts, about 600 kB) is
//      downloaded with it and runs before it starts (manifest assets). ----
import { map } from '../../app/map.ts';
import { exitCategory } from '../../app/categories.ts';
import { searchOrigin } from '../../app/search-places.ts';
import { distKm } from '../../app/routing.ts';
import { searchState } from '../../app/state.ts';
import { showToast } from '../../toast.ts';
import { EVENTS } from './events.ts';
import { EVENT_MIN_ZOOM, clearCards, eventCategory, eventMarkers, updateCards } from './cards.ts';
import { mountEventPage } from './event-page.ts';
import { section, switchRow } from '../settings-ui.ts';
import type { EventCategory } from './cards.ts';
import type { EventFeature } from './events.ts';
import type { ExtensionContext } from '../api.ts';

// No such event in view: go to the nearest ones
function showNearestEvents(c: EventCategory) {
  const from = searchOrigin();
  const near = EVENTS.features.filter((f) => EVENTS.matches(f, []) && c.events(f.properties))
    .map((f): [EventFeature, number] => [f, distKm(from, f.geometry.coordinates)]).sort((a, b) => a[1] - b[1]);
  if (!near.length) { showToast(`No ${c.label.toLowerCase()} found.`); return; }
  map.flyTo({ center: near[0][0].geometry.coordinates, zoom: Math.max(map.getZoom(), 14), speed: 1.4 });
}

const languageCourses: EventCategory = eventCategory({
  key: 'language', label: 'Language courses', newcomer: true, subtitle: 'Show them on the map',
  icon: { color: 'var(--navy)', svg: `<path d="${EVENTS.GLYPHS.language}"/>` },
  events: (e) => e.tags.includes('language'),
  enter: () => {
    updateCards();
    if (!eventMarkers.size) showNearestEvents(languageCourses);
  },
  words: ['language course', 'language courses', 'language cafe', 'german course', 'german courses', 'learn german', 'learn french',
    'deutschkurs', 'deutschkurse', 'sprachkurs', 'sprachkurse', 'cours de francais', 'corso di italiano', 'integration course'],
});

const ROWS: { setting: string; title: string; note?: string; icon: { path: string; color: string; ink?: string } }[] = [
  { setting: 'lowVision', title: 'Blind or low vision', note: 'Events and groups for blind and low-vision people.',
    icon: { path: 'M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12zM12 9a3 3 0 1 0 0 6 3 3 0 1 0 0-6z', color: 'var(--rose)' } },
  { setting: 'freeFood', title: 'Free food', icon: { path: 'M7 3v7a2 2 0 0 0 4 0V3M9 10v11M16 21V3c-2 1.5-3 4-3 7h3', color: 'var(--tang)' } },
  { setting: 'women', title: 'Women’s groups', icon: { path: 'M12 4a3.5 3.5 0 1 0 0 7 3.5 3.5 0 1 0 0-7zM5 20.5a7 7 0 0 1 14 0', color: 'var(--rose)' } },
  { setting: 'adaptiveSport', title: 'Adaptive sport', note: 'Sport for disabled people.',
    icon: { path: 'M12 3a9 9 0 1 0 0 18a9 9 0 1 0 0-18zM12 8l3.8 2.8-1.5 4.5H9.7L8.2 10.8z', color: 'var(--sun)', ink: '#344D77' } },
];

export function activate(ctx: ExtensionContext): void {
  EVENTS.reset(); // its data files have run now (one that failed before may have come this time)
  mountEventPage(ctx);

  ctx.contribute('map.overlays', { id: 'events', label: 'Events', groups: ['events'], update: updateCards });
  // the cards follow the map (kept as they are where they stay on screen)
  const onZoom = () => { if (eventMarkers.size && map.getZoom() < EVENT_MIN_ZOOM) updateCards(); };
  map.on('moveend', updateCards);
  map.on('zoom', onZoom);
  map.on('resize', updateCards);
  ctx.onDispose(() => {
    map.off('moveend', updateCards);
    map.off('zoom', onZoom);
    map.off('resize', updateCards);
    clearCards();
  });

  ctx.contribute('search.categories', languageCourses);
  // switched off while its category is picked: leave it (its cards are gone)
  ctx.onDispose(() => { if (searchState.category === languageCourses) exitCategory(); });

  ctx.contribute('settings.parts', {
    where: 'sections',
    element: section({
      title: 'Events for you',
      rows: ROWS.map((r) => switchRow(r)),
      notes: ['You see events matching any option you turn on, and language courses with “New to Switzerland”. With all off, you see every event.'],
    }),
  });
}
