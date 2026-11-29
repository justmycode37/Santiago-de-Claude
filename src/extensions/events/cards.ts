// ---------- The events' cards on the map (the events add-on's MapOverlay, app/overlays.ts) ----------
// Which events show is set on the Settings page ("Events for you", index.ts). Language courses and other events for
// newcomers only show for those who said they are new to Switzerland; anyone can still pick them as a category in the
// search (the "Language courses" category is this add-on's: its cards show then, whatever the menu's button says).
import * as maplibregl from 'maplibre-gl';
import { map } from '../../app/map.ts';
import { overlayGroups, OVERLAY_MIN_ZOOM } from '../../app/overlays.ts';
import { openEvent, setEventsAtPin } from './event-page.ts';
import { journey, searchState } from '../../app/state.ts';
import { SETTINGS } from '../../settings.ts';
import { EVENTS } from './events.ts';
import type { EventFeature, EventProperties } from './events.ts';
import type { SearchCategory } from '../../app/categories.ts';

/** A search category of this add-on: the events it shows. */
export type EventCategory = SearchCategory & { events: (event: EventProperties) => boolean };
const eventCategories = new WeakSet<SearchCategory>();
/** Marks a category as this add-on's (its cards show while it is picked). */
export function eventCategory(c: EventCategory): EventCategory { eventCategories.add(c); return c; }
/** At most this many cards for a category at once: the map stays readable. */
const CATEGORY_CARDS = 6;
const NEWCOMER_TAGS = ['newcomers', 'language'];
export function visibleEvents() {
  const preferences = SETTINGS.eventTags();
  const newcomer = SETTINGS.prefs().newcomer;
  return EVENTS.features.filter((event) => EVENTS.matches(event, preferences)
    && (newcomer || !event.properties.tags.some((tag) => NEWCOMER_TAGS.includes(tag))));
}

export const EVENT_MIN_ZOOM = OVERLAY_MIN_ZOOM;
// Cards on the map, by venue + events shown. Cards that stay on screen after a move are kept as they are
// (no rebuild, no reloaded photo, no pop-in animation); only cards that change are added or removed.
export const eventMarkers = new Map<string, maplibregl.Marker>();
/** A place with events, where its card goes on the screen. */
interface EventVenue { point: maplibregl.Point; coordinates: LngLat; features: EventFeature[] }

export function clearCards() {
  for (const marker of eventMarkers.values()) marker.remove();
  eventMarkers.clear();
}

export function updateCards() {
  // during a journey the map shows only the trip and the destination
  const picked = searchState.category;
  const categoryEvents = picked && eventCategories.has(picked) ? (picked as EventCategory).events : null;
  if (picked && !categoryEvents) { clearCards(); return; } // a kind of place: only its cards
  // during a journey the map shows only the trip and the destination (overlayGroups() is empty then)
  if ((!categoryEvents && !overlayGroups().includes('events')) || (categoryEvents && journey.dest)
    || map.getZoom() < EVENT_MIN_ZOOM) { clearCards(); return; }

  const { clientWidth, clientHeight } = map.getContainer();
  const venues = new Map<string, EventVenue>();
  const features = categoryEvents ? EVENTS.features.filter((f) => EVENTS.matches(f, []) && categoryEvents(f.properties)) : visibleEvents();
  for (const feature of features) {
    const coordinates = feature.geometry.coordinates;
    const key = coordinates.join(',');
    let venue = venues.get(key);
    if (!venue) {
      const point = map.project(coordinates);
      // the card's middle on screen (no half-cards at the sides); a card above an off-screen point still shows
      if (point.x < 0 || point.x > clientWidth || point.y < 0 || point.y > clientHeight + 186) continue;
      venue = { point, coordinates, features: [] };
      venues.set(key, venue);
    }
    venue.features.push(feature);
  }

  // Give local support programmes first pick of the available map space.
  const supportTags = ['newcomers', 'language', 'free-food', 'blind-low-vision', 'deaf', 'wheelchair', 'adaptive-sport'];
  function compareEvents(a: EventFeature, b: EventFeature) {
    const first = a.properties;
    const second = b.properties;
    const support = (event: EventProperties) => event.tags.some(tag => supportTags.includes(tag));
    const deadline = (event: EventProperties) => event.through ? Date.parse(event.through) : Infinity;
    return Number(support(second)) - Number(support(first))
      || Number(Boolean(first.areaOnly)) - Number(Boolean(second.areaOnly))
      || deadline(first) - deadline(second)
      || first.id.localeCompare(second.id);
  }
  const candidates = Array.from(venues.values());
  for (const venue of candidates) venue.features.sort(compareEvents);
  candidates.sort((a, b) => compareEvents(a.features[0], b.features[0]));

  const shown: EventVenue[] = [];
  for (const venue of candidates) {
    const overlap = shown.find(other => Math.abs(other.point.x - venue.point.x) < 158
      && Math.abs(other.point.y - venue.point.y) < 202);
    if (!overlap) { if (!categoryEvents || shown.length < CATEGORY_CARDS) shown.push(venue); }
    // At maximum zoom, keep even adjacent doors accessible from the event details.
    else if (map.getZoom() >= map.getMaxZoom() - 0.01) overlap.features.push(...venue.features);
  }
  const next = new Map<string, maplibregl.Marker>();
  for (const venue of shown) {
    const key = venue.coordinates.join(',') + '|' + venue.features.map((f) => f.properties.id).join(',');
    let marker = eventMarkers.get(key);
    if (marker) eventMarkers.delete(key);
    else marker = new maplibregl.Marker({ element: makeVenueCard(venue.features), anchor: 'bottom' })
      .setLngLat(venue.coordinates).addTo(map);
    next.set(key, marker);
  }
  clearCards(); // the cards no longer shown
  for (const [key, marker] of next) eventMarkers.set(key, marker);
}

function makeVenueCard(features: EventFeature[]) {
  const event = features[0].properties;
  const card = document.createElement('div');
  card.className = 'ev-card';
  const inner = document.createElement('div');
  inner.className = 'ev-inner';
  const button = document.createElement('button');
  button.type = 'button';
  button.className = 'ev-body';
  const photo = document.createElement('img');
  photo.loading = 'lazy';
  photo.alt = '';
  photo.addEventListener('error', () => {
    const original = event.imageSource;
    if (original && photo.src !== original) photo.src = original;
    else button.classList.add('no-photo');
  });
  const caption = document.createElement('span');
  caption.className = 'ev-caption';
  const title = document.createElement('strong');
  const time = document.createElement('small');
  caption.append(title, time);
  button.append(photo, caption);
  inner.append(button);
  card.append(inner);
  button.classList.toggle('no-photo', !event.image);
  if (event.image) photo.src = event.image;
  title.textContent = event.title;
  time.textContent = (event.areaOnly ? 'Town area · ' : '') + event.when;
  button.addEventListener('click', (e) => {
    e.stopPropagation();
    setEventsAtPin(features);
    openEvent(event.id);
  });
  return card;
}

