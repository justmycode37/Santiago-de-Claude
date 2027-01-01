// A search field, or a list of places on the map: what is typed goes in, what Rust wants looked up is looked up here, and its rows come out
// (engine/rust/crates/rules/src/search.rs). Nothing is ordered, merged or held back here.
import { KANTE } from '../engine.ts';
import { PlaceKind, coord, ll, placeInfo, type Place, type Vehicle } from '../kante-api.ts';
import { KANTE_LIVE } from '../live.ts';
import { PLACES, loadBox, rowsIn, type Box } from './map-places.ts';
import { MAP_LAYERS } from '../map-layers.ts';
import { loadRules, rulesNow, type Rules } from '../rules.ts';
import * as Wire from '../search-wire.ts';
import { SAVED_PLACES } from '../saved-places.ts';
import { SEARCH_HISTORY, entryTitle, type HistoryEntry, type HistoryPlace } from '../search-history.ts';
import { SETTINGS } from '../settings.ts';
import { SLOTS } from '../extensions/slots.ts';
import { gpsOn, userLngLat } from './location.ts';
import { map } from './map.ts';
import { PLATFORMS, platformKey } from './platforms.ts';
import { KIND, type SearchKind, type SearchResult } from './search-dom.ts';
import { engineIcon, groupIcon } from './search-icons.ts';
import { settingRole } from './saved-places-ui.ts';
import { journey, searchState } from './state.ts';

const at = (p: LngLat | null | undefined) => (p ? [p[1], p[0]] : null);
/** The places of the answers that rows may still be of, and the vehicles with the part of the map they were looked for in. */
const places = new Map<number, Place[]>(),
  vehicles = new Map<number, { box: KanteBbox; list: Vehicle[] }>(),
  told = new Set<number>();

const found = (p: Place): Wire.Found => ({
  id: p.id,
  name: p.name,
  kind: p.kind === PlaceKind.STATION ? 'station' : p.kind === PlaceKind.ADDRESS ? 'address' : 'place',
  at: at(ll(p.pos)),
  detail: p.detail,
  category: p.category,
  icon: p.icon,
  tag: p.tag,
  cuisine: p.info?.cuisine,
  diet: p.info?.diet,
  stars: p.info?.stars,
  hours: p.info?.openingHours,
  prominence: p.prominence,
  modes: p.modes,
});
const vehicle = (v: Vehicle): Wire.Vehicle =>
  v.line
    ? {
        mode: v.line.mode,
        category: v.line.category,
        name: v.line.name,
        operator: v.line.operator,
        at: at(ll(v.point || v.from)),
        trip: v.tripId,
        date: v.serviceDate,
        sign: v.headsign,
      }
    : {};

/** The map's places around there, for the rules. True: some are new to them. */
async function tell(ask: Rules, box: Box): Promise<boolean> {
  const fresh = (await loadBox(box)).map(rowsIn).filter(([first, end]) => end > first && !told.has(first));
  for (const [first, end] of fresh) {
    const kinds = PLACES!.cats.map(([group, , rank, label]) => ({
      group,
      label,
      rank,
      groupLabel: MAP_LAYERS.GROUPS.find((g) => g.key === group)!.label,
    }));
    Wire.map(ask, {
      file: first,
      ...(!told.size && { kinds }),
      rows: PLACES!.items.slice(first, end).map(([lon, lat, kind, name, x]) => ({
        at: [lat, lon],
        kind,
        ...(name && { name }),
        ...(x?.k && { access: x.k }),
        ...(x?.a && { address: x.a }),
        ...(x?.h && { hours: x.h }),
      })),
    });
    told.add(first);
  }
  return fresh.length > 0;
}

const MODE: Record<string, number> = { train: 1, tram: 2, bus: 3, boat: 5, cable: 7 };
function platform({ stations, sign }: Wire.Platform): Wire.Found[] {
  const key = platformKey(sign);
  for (const id of stations) {
    const st = PLATFORMS.get(KANTE.uicOf(id) || ''),
      e = st?.edges.find((x) => x.key === key);
    if (st && e)
      return [{ name: `${st.name}, platform ${e.ref}`, kind: 'station', at: at(e.ll), modes: [MODE[st.mode] ?? 0] }];
  }
  return [];
}
const bbox = (b: number[]) => KANTE_LIVE.bboxOf(b as KanteBbox);

function resultOf(r: Wire.Row): SearchResult {
  const base = {
    title: r.title,
    subtitle: r.subtitle,
    kind: r.kind as SearchKind,
    lngLat: [r.at![1], r.at![0]] as LngLat,
    distance: r.metres,
    destinationPlace: r.place,
    category: r.category,
    address: r.address,
    openNow: r.open,
    openText: r.hours,
  };
  if (r.file != null) {
    const [, , cat, , x = {}] = PLACES!.items[r.file + r.i],
      [group, glyph] = PLACES!.cats[cat];
    return {
      ...base,
      origin: 'place',
      icon: groupIcon(group, glyph),
      info: { openingHours: x.h, phone: x.p, website: x.u },
    };
  }
  const p = r.ask == null ? null : places.get(r.ask)?.[r.i],
    info = placeInfo(p?.info);
  return {
    ...base,
    origin: r.ask == null ? 'pin' : 'kante',
    ...(p && {
      kanteId: p.id,
      icon: engineIcon(p.icon, base.kind) ?? KIND[base.kind],
      info,
      prominence: p.prominence,
      photo: info?.image || info?.logo,
      photoIsLogo: !info?.image && !!info?.logo,
      ...(r.place && { source: 'osm' as const }),
    }),
  };
}

const kept = (p: HistoryPlace) => ({ at: at(p.ll), id: p.kanteId, kind: p.kind, origin: p.origin });
/** Counts the changes of the saved places and the history. */
let changes = 0;
for (const { KEY } of [SAVED_PLACES, SEARCH_HISTORY]) KEY.onChange(() => changes++);

const NOTHING: Wire.Show = {
  busy: false,
  category: null,
  frequent: [],
  lines: [],
  offers: [],
  openNow: false,
  pins: 0,
  recent: [],
  rows: [],
  saved: [],
  say: null,
};
let ids = 0;

export class Search {
  readonly id = ++ids;
  show = NOTHING;
  rows: SearchResult[] = [];
  saved: ReturnType<typeof SAVED_PLACES.list> = [];
  recent: HistoryEntry[] = [];
  private version = '';
  private timer: ReturnType<typeof setTimeout> | undefined;
  private later: Partial<Wire.Did> | null = null;
  private readonly field: () => Wire.Field;
  private readonly lines: () => boolean;
  /** There is something to act on, or other rows. */
  heard: (go: Wire.Go | null) => void = () => {};
  constructor(field: () => Wire.Field, lines = () => false) {
    [this.field, this.lines] = [field, lines];
  }

  step(did: Partial<Wire.Did> = {}): Wire.Reply | null {
    const ask = rulesNow();
    if (!ask) {
      if (!this.later)
        loadRules().then(
          () => this.step(),
          () => ((this.show = { ...NOTHING, say: 'unavailable' }), (this.later = null), this.heard(null)),
        );
      this.later = { ...this.later, ...did };
      return null;
    }
    [did, this.later] = [{ ...this.later, ...did }, null];
    clearTimeout(this.timer);
    const library = this.library();
    const reply = Wire.step(ask, {
      id: this.id,
      now: Date.now(),
      field: this.field(),
      center: at(map.center),
      view: map.bounds,
      gps: gpsOn() ? at(userLngLat) : null,
      start: at(searchState.tripStart?.lngLat),
      online: navigator.onLine !== false,
      engine: KANTE.available(),
      lines: this.lines(),
      offers: [
        ...SLOTS.list('search.categories').map((c) => c.key),
        ...(SETTINGS.prefs().newcomer ? ['newcomer'] : []),
      ],
      library,
      did,
    });
    if (reply.wake != null) this.timer = setTimeout(() => this.step(), reply.wake);
    for (const held of [places, vehicles]) for (const id of held.keys()) if (id < reply.since) held.delete(id);
    if (reply.show) [this.show, this.rows] = [reply.show, reply.show.rows.map(resultOf)];
    for (const a of reply.asks) void this.run(ask, a).then((answer) => this.step({ answers: [{ id: a.id, ...answer }] }));
    if (reply.show || reply.go || library) this.heard(reply.go);
    return reply;
  }

  /** (only where it is another one than last time) */
  private library(): Wire.Library | null {
    const version = `${changes} ${SEARCH_HISTORY.isOn()}`;
    if (version === this.version) return null;
    [this.version, this.saved] = [version, SAVED_PLACES.list()];
    this.recent = SEARCH_HISTORY.isOn() ? SEARCH_HISTORY.list() : [];
    return {
      saved: this.saved.map((e) => ({ title: e.p.title, ...kept(e.p), name: e.name, role: e.role })),
      recent: this.recent.map((e) => ({
        title: entryTitle(e),
        t: e.t,
        s: e.s,
        ...(e.k === 'p' ? kept(e.p) : e.k === 'c' ? { key: e.key } : {}),
      })),
    };
  }

  private async run(ask: Rules, { id, find, map: boxes, vehicles: box, platform: sign }: Wire.Ask): Promise<Partial<Wire.Answer>> {
    try {
      if (find) {
        const { q, limit, tags, named, near, radius, within } = find;
        const { results } = await KANTE.search({
          q,
          limit,
          ...(tags.length && { tags, named: named ?? 0, near: coord([near![1], near![0]]) }),
          ...(radius != null && { radiusM: radius }),
          ...(within && { within: bbox(within) }),
        });
        places.set(id, results);
        return { rows: results.map(found) };
      }
      if (boxes) for (const b of boxes.boxes) if (await tell(ask, b as Box)) this.step();
      if (sign) return { rows: platform(sign) };
      if (!box) return {};
      const { vehicles: list } = await KANTE.vehicles(bbox(box));
      vehicles.set(id, { box: box as KanteBbox, list });
      return { vehicles: list.map(vehicle) };
    } catch {
      return { failed: true };
    }
  }

  /** The vehicles of a row with a line, the nearest first, and the part of the map they are in. */
  line(row: Wire.LineRow) {
    const { box, list } = vehicles.get(row.ask)!;
    return { box, vehicles: row.vehicles.map((i) => list[i]) };
  }
}

/** What is typed in the field in use, and what is listed on the map. */
export const typed = new Search(
    () => (settingRole() ? 'saved' : searchState.field),
    () => !journey.dest,
  ),
  listed = new Search(() => 'to');
