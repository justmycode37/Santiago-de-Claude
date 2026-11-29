// ---------- Event page (URL: #event/<id>, so the back gesture/button works) ----------
// The events add-on's: it makes the page when it starts and takes it away when it is switched off. A shared
// #event/… link opens straight on it; while the add-on is not on, the Add-ons page offers it instead (manifest links).
import { setMenu } from '../../app/menu.ts';
import { inSwitzerland, onPosition } from '../../app/location.ts';
import { blurSearch, showDestinationJourney } from '../../app/trip-ends.ts';
import { EVENTS } from './events.ts';
import type { EventFeature } from './events.ts';
import type { ExtensionContext } from '../api.ts';

const PAGE = `
<article class="ev-page" id="evPage" aria-hidden="true">
  <div class="ev-hero" id="evHero">
    <button class="fab ev-back" id="evBack" type="button" aria-label="Back">
      <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M15 5l-7 7 7 7" /></svg>
    </button>
  </div>
  <div class="ev-content" id="evContent">
    <div class="ev-cat" id="evCat"></div>
    <h1 id="evTitle"></h1>
    <div class="ev-rows">
      <div class="ev-row">
        <svg viewBox="0 0 24 24" aria-hidden="true"><rect x="3.5" y="5" width="17" height="15.5" rx="3" /><path d="M3.5 10h17M8 3v4M16 3v4" /></svg>
        <div><span id="evWhen"></span></div>
      </div>
      <div class="ev-row">
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11z" /><circle cx="12" cy="10" r="2.3" /></svg>
        <div><span id="evVenue"></span><small id="evCity"></small></div>
      </div>
      <div class="ev-row">
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 7a2 2 0 0 1 2-2h12a2 2 0 0 1 2 2v2.5a2.5 2.5 0 0 0 0 5V17a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2v-2.5a2.5 2.5 0 0 0 0-5zM14 6.5v1.5M14 11.25v1.5M14 16v1.5" /></svg>
        <div><span id="evCost"></span><small id="evAttendance"></small></div>
      </div>
    </div>
    <p id="evAbout"></p>
    <h2>Who it’s for</h2>
    <p id="evAudience"></p>
    <label class="ev-related" hidden>Events at this map pin
      <select id="evRelated"></select>
    </label>
    <a id="evOrganizer" target="_blank" rel="noopener noreferrer">Organiser details</a>
    <button class="ev-map-btn" id="evShowJourney" type="button">Show journey</button>
    <p id="evJourneyStatus" role="status"></p>
  </div>
</article>`;
let evPage: HTMLElement, evHero: HTMLElement, evContent: HTMLElement, related: HTMLSelectElement;
let eventJourneyButton: HTMLButtonElement, eventJourneyStatus: HTMLElement;
const byId = <T extends HTMLElement = HTMLElement>(id: string) => evPage.querySelector<T>('#' + id)!;
let pageEvent: EventFeature | null = null;
let pushedHash = false;
/** The events of the pin whose card was opened last (the page lists them). */
let eventsAtPin: EventFeature[] = [];
export const setEventsAtPin = (features: EventFeature[]): void => { eventsAtPin = features; };

const findEvent = (id: string) => EVENTS.features.find((f) => f.properties.id === id);

export function openEvent(id: string) {
  pushedHash = true;
  location.hash = 'event/' + encodeURIComponent(id);
}


function renderEventPage(f: EventFeature) {
  const p = f.properties;
  pageEvent = f;
  // every event at this pin, soonest end first: the list is the only way to reach the others
  const end = (e: EventFeature) => (e.properties.through ? Date.parse(e.properties.through) : Infinity);
  const choices = eventsAtPin.includes(f) ? eventsAtPin.slice().sort((a, b) => (end(a) - end(b)) || 0) : [];
  related.replaceChildren();
  related.parentElement!.hidden = choices.length < 2;
  if (choices.length > 1) {
    for (const { properties } of choices) {
      related.add(new Option(properties.title + ' · ' + properties.when, properties.id));
    }
    related.value = p.id;
  }
  evHero.style.setProperty('--c', p.color);
  evHero.style.setProperty('--cf', p.ink || '');
  evContent.style.setProperty('--c', p.color);
  [...evHero.children].forEach((n) => { if (n.id !== 'evBack') n.remove(); });
  evHero.insertAdjacentHTML('beforeend', `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="${EVENTS.GLYPHS[p.cat]}"/></svg>`);
  if (p.image) {
    const img = document.createElement('img');
    img.src = p.image;
    img.alt = '';
    img.onerror = () => img.remove();
    evHero.appendChild(img);
  }
  byId('evCat').textContent = p.category;
  byId('evTitle').textContent = p.title;
  byId('evWhen').textContent = p.when;
  byId('evCost').textContent = p.cost;
  byId('evAttendance').textContent = p.attendance;
  byId<HTMLAnchorElement>('evOrganizer').href = p.url;
  byId('evVenue').textContent = p.venue;
  byId('evCity').textContent = p.venue.toLowerCase().includes(p.city.toLowerCase()) ? '' : p.city;
  byId('evAbout').textContent = p.about;
  byId('evAudience').textContent = p.audience;
  evPage.scrollTop = 0;
}

let eventLocationRequest = 0;

function routeFromHash() {
  eventLocationRequest++;
  eventJourneyButton.disabled = false;
  eventJourneyStatus.textContent = '';
  const m = location.hash.match(/^#event\/(.+)$/);
  const f = m && findEvent(decodeURIComponent(m[1]));
  if (f) {
    renderEventPage(f);
    blurSearch();
    setMenu(false);
    evPage.classList.add('open');
    evPage.setAttribute('aria-hidden', 'false');
    byId('evBack').focus();
  } else {
    evPage.classList.remove('open');
    evPage.setAttribute('aria-hidden', 'true');
  }
}

function closeEvent() {
  if (pushedHash) { pushedHash = false; history.back(); }
  else history.replaceState(null, '', location.pathname + location.search);
  routeFromHash();
}

/** Makes the page and starts answering #event/… (until the add-on is switched off: then the page goes). */
export function mountEventPage(ctx: ExtensionContext): void {
  const box = document.createElement('div');
  box.innerHTML = PAGE;
  evPage = box.firstElementChild as HTMLElement;
  document.getElementById('searchWrap')!.before(evPage);
  ctx.onDispose(() => { evPage.remove(); pageEvent = null; });
  evHero = byId('evHero');
  evContent = byId('evContent');
  related = byId<HTMLSelectElement>('evRelated');
  eventJourneyButton = byId<HTMLButtonElement>('evShowJourney');
  eventJourneyStatus = byId('evJourneyStatus');
  related.addEventListener('change', () => {
    history.replaceState(null, '', '#event/' + encodeURIComponent(related.value));
    routeFromHash();
  });
  ctx.listen(window, 'hashchange', () => { if (!location.hash) pushedHash = false; routeFromHash(); });
  byId('evBack').addEventListener('click', closeEvent);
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
    navigator.geolocation.getCurrentPosition(position => {
      if (request !== eventLocationRequest) return;
      eventJourneyButton.disabled = false;
      if (!inSwitzerland([position.coords.longitude, position.coords.latitude])) {
        eventJourneyStatus.textContent = 'Journeys are available from locations in Switzerland.';
        return;
      }
      onPosition(position);
      const destination = event.properties.areaOnly
        ? event.properties.title + ' (' + event.properties.city + ' area)'
        : event.properties.title;
      pushedHash = false;
      history.replaceState(null, '', location.pathname + location.search);
      routeFromHash();
      showDestinationJourney({ title: destination, lngLat: event.geometry.coordinates });
    }, error => {
      if (request !== eventLocationRequest) return;
      eventJourneyButton.disabled = false;
      eventJourneyStatus.textContent = error.code === 1
        ? 'Allow location access in your browser, then tap Show journey again.'
        : 'Your location could not be found. Tap Show journey to try again.';
    }, { enableHighAccuracy: true, maximumAge: 30000, timeout: 15000 });
  });
  routeFromHash(); // a shared #event/… link opens straight on the page
}
