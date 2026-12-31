import * as wire from './roads-wire.ts';
import { roadFile, type Rules } from './rules-door.ts';

// The map's tiles for the shared rules, which lay buses on the roads in them (engine/rust/crates/rules, vehicle_map/roads.rs). Which tiles, for how
// long, and what road a bus is on is decided there. The files are read by a worker, which has rules of its own; without one, by the page.

// (the types of the tests know no browser)
declare const caches: { match(address: string): Promise<Response | undefined> };
/** x, y */
type Tile = number[];
export type RoadsAsk =
  { type: 'roadTiles'; rules: string; tiles: wire.Change } | { type: 'layRoads'; rules: string; rows: wire.Open[] };
export type RoadsAnswer =
  { type: 'roadTile'; tile: Tile; there: boolean } | { type: 'laidRoads'; rows: wire.Match[] | null };
type Fetch = (address: string) => Promise<Response>;
/** Another who reads the tiles as well: the tracks that trains are in tunnels on. */
type AlsoReads = (tile: Tile, file: Uint8Array) => void;

/** One that may not be loaded, as it would tell where somebody is, is there if the map has it. */
const fetchTile = async ({ address, local }: wire.Wanted, get: Fetch) => {
  const file = local ? await caches.match(address) : await get(address);
  if (!file?.ok) throw new Error(`a tile: ${file?.status ?? 'not here'}`);
  return new Uint8Array(await file.arrayBuffer());
};

/** The part of the worker, or of a page without one. */
export class RoadDesk {
  private readonly post: (m: RoadsAnswer) => void;
  private readonly also: AlsoReads;
  private readonly get: Fetch;
  constructor(post: (m: RoadsAnswer) => void, also: AlsoReads = () => {}, get: Fetch = (address) => fetch(address)) {
    [this.post, this.also, this.get] = [post, also, get];
  }
  /** `ask`: none if the rules could not be loaded. */
  take(m: RoadsAsk, ask: Rules | null) {
    if (m.type === 'layRoads') {
      this.post({ type: 'laidRoads', rows: ask && wire.match(ask, m.rows) });
      return;
    }
    if (ask) wire.want(ask, { ask: m.tiles.ask.map((t) => t.tile), drop: m.tiles.drop });
    return Promise.all(m.tiles.ask.map((t) => this.bring(t, !!ask)));
  }
  private async bring(wanted: wire.Wanted, canRead: boolean) {
    const { tile } = wanted;
    let there = false;
    try {
      const file = await fetchTile(wanted, this.get);
      there = canRead && roadFile(tile, file);
      this.also(tile, file);
    } catch {}
    this.post({ type: 'roadTile', tile, there });
  }
}

export type RoadView = { zoom: number; tilted: boolean; box: KanteBbox; at: LngLat; public: boolean; dear: boolean };
type Host = {
  rules(): Rules | null | undefined;
  rulesUrl(): string;
  /** s */
  now(): number;
  later(ms: number, run: () => void): void;
  /** To the worker. False: there is none. */
  post(m: RoadsAsk): boolean;
  view(): RoadView | null;
  /** Some buses go on another line. */
  laid(): void;
  /** These are held no more. */
  dropped?(tiles: Tile[]): void;
};
/** The part of the page. */
export class RoadsAhead {
  private laying: number | null = null;
  readonly desk: RoadDesk;
  private readonly host: Host;
  constructor(host: Host, also?: AlsoReads, get?: Fetch) {
    this.host = host;
    this.desk = new RoadDesk((m) => this.answer(m), also, get);
  }
  private send(m: RoadsAsk) {
    // (a page without a worker does not lay all of them in one go)
    if (!this.host.post(m)) this.host.later(0, () => void this.desk.take(m, this.host.rules() ?? null));
  }
  /** Which tiles the view needs: whenever that has come to rest, and with every answer. */
  look() {
    const ask = this.host.rules(),
      v = ask && this.host.view();
    if (!v) return;
    const { box, at, ...rest } = v,
      // (the map loads them itself, and trains need all of them for their tunnels)
      view = {
        ...rest,
        loads: true,
        all: true,
        view: [box[1], box[0], box[3], box[2]],
        at: [at[1], at[0]],
        clock: this.host.now(),
      },
      tiles = wire.tiles(ask, view);
    if (tiles.drop.length) this.host.dropped?.(tiles.drop);
    if (tiles.ask.length || tiles.drop.length) this.send({ type: 'roadTiles', rules: this.host.rulesUrl(), tiles });
  }
  /** Ways wait to be laid (`lay` of a picture). */
  lay() {
    const ask = this.host.rules();
    // (after those there may be more)
    if (!ask || this.laying != null) return;
    const { version, rows } = wire.open(ask);
    if (!rows.length) return;
    this.laying = version;
    this.send({ type: 'layRoads', rules: this.host.rulesUrl(), rows });
  }
  answer(m: RoadsAnswer) {
    const ask = this.host.rules();
    if (!ask) return;
    if (m.type === 'roadTile') {
      if (m.there) wire.there(ask, m.tile);
      else {
        const s = wire.failed(ask, { tile: m.tile, clock: this.host.now() });
        if (s != null) this.host.later(s * 1000, () => this.look());
      }
      return this.lay();
    }
    const version = this.laying;
    this.laying = null;
    if (version == null || !m.rows) return;
    wire.take(ask, { version, rows: m.rows });
    this.host.laid();
    this.lay();
  }
  /** The worker has gone, and what it held: the page goes on by itself. */
  restart() {
    this.laying = null;
    const ask = this.host.rules();
    if (ask) wire.forget(ask);
    this.look();
    this.lay();
  }
}
