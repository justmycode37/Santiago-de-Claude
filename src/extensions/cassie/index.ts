// ---- The Santi add-on: Santi, Santiago's voice assistant: Cassie from the team's Hack Apertus project, tuned for public transport.
//      A round button on the map (and one in a journey's action bar) opens her page (panel.ts); the microphone, the
//      server and her voice are session.ts; her server is cassie/ at the repository's root (docs/cassie.md). ----
import type { ExtensionContext } from '../api.ts';
import type { Layer } from '../../layers.ts';
import { kBtn } from '../../app/sheet.ts';
import { map } from '../../app/map.ts';
import { userLngLat } from '../../app/location.ts';
import { journey } from '../../app/state.ts';
import { endJourney } from '../../app/routing.ts';
import { pointOf, setStart, showDestinationJourney } from '../../app/trip-ends.ts';
import { SAVED_PLACES } from '../../saved-places.ts';
import { swissParts } from '../../swiss-time.ts';
import { showToast } from '../../toast.ts';
import type { Fix } from '../../gps-filter.ts';
import { CassiePanel } from './panel.ts';
import { cassieAddress, type CassieContext } from './protocol.ts';

const WAVE = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 10v4M8 6.5v11M12 4v16M16 7.5v9M20 10.5v3"/></svg>';

let panel: CassiePanel | null = null;
let layer: Layer | null = null;
let lastFix: Fix | null = null;

/** What Santi is told of the app: where you are, the journey open, Home and Work, the language. */
function context(): CassieContext {
  const ctx: CassieContext = { lang: document.documentElement.lang || navigator.language };
  const ll = lastFix && Date.now() - lastFix.t < 5 * 60_000 ? lastFix.ll : userLngLat;
  if (ll) ctx.position = { lat: ll[1], lon: ll[0], ...(lastFix ? { acc: lastFix.acc } : {}) };
  if (journey.dest) {
    const o = journey.origin;
    ctx.journey = {
      from: o ? { title: o.label, lat: o.ll[1], lon: o.ll[0] } : null,
      to: { title: journey.dest.title, lat: journey.dest.lngLat[1], lon: journey.dest.lngLat[0] },
    };
  }
  const places: NonNullable<CassieContext['places']> = {};
  for (const role of ['home', 'work'] as const) {
    const p = SAVED_PLACES.get(role);
    if (p) places[role] = { title: SAVED_PLACES.label(p), lat: p.p.ll[1], lon: p.p.ll[0] };
  }
  if (places.home || places.work) ctx.places = places;
  return ctx;
}

function closePanel(): void {
  panel?.destroy();
  panel = null;
}

function openPanel(): void {
  const url = cassieAddress(location.search, window.APP_CONFIG);
  if (!url) { showToast('Santi is switched off on this page.'); return; }
  if (!panel) {
    panel = new CassiePanel(url, {
      context,
      close: () => layer?.close(),
      openTrip: (card, item) => {
        const to = card.to;
        if (!to || to.lat == null || to.lon == null) return;
        layer?.close();
        // (the trip open goes first: else a return trip's start is refused as that trip's destination, and the old
        //  destination is planned from the new start for nothing)
        if (journey.dest) endJourney(true);
        const from = card.from;
        if (from && !from.here && from.lat != null && from.lon != null) setStart({ title: from.name, lngLat: [from.lon, from.lat] });
        else if (pointOf('from')) setStart(null); // from where you are, not a start picked before
        const { date, time } = swissParts(item.dep_ts * 1000);
        showDestinationJourney({ title: to.name, lngLat: [to.lon, to.lat] }, false, undefined, { query: { mode: 'dep', date, time } });
      },
      showStop: (lat, lon) => {
        layer?.close();
        map.flyTo({ center: [lon, lat], zoom: Math.max(map.getZoom(), 17), speed: 1.4 });
      },
    });
  }
  layer?.open();
  void panel.listen(); // (in the tap that opened it: the browser asks for the microphone only then)
}

export function activate(ctx: ExtensionContext): void {
  layer = ctx.layer('cassie', { close: closePanel });
  ctx.onDispose(() => { closePanel(); layer = null; });
  ctx.contribute('position', (fix) => { lastFix = fix; });
  ctx.contribute('map.buttons', () => {
    const b = kBtn('fab cassie-fab', 'Ask Santi, the voice assistant', openPanel);
    b.innerHTML = WAVE;
    return b;
  });
  ctx.contribute('journey.actions', () => {
    const b = kBtn('round-btn cassie-trip', 'Ask Santi about this trip', openPanel);
    b.innerHTML = WAVE;
    return b;
  });
}
