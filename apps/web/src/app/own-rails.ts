// The tracks for the vehicle they sit in (own.ts), from the lines worker (rail-desk.ts). It takes them for the whole country at once, and only once they are found to be in a train, tram or funicular:
// the tiles of the map are for places that somebody looks at, and would tell the server where they are. Without them its way is as the server sent it.
import type { Hop, Trip } from '../own-wire.ts';
import { rulesUrl } from '../rules.ts';
import { modeWord } from '../kante-api.ts';
import { RAIL_MODES } from '../track-net.ts';
import { askedOnceMore, isDue, tried, type Try } from './rail-lay.ts';
import type { RailAnswer, RailAsk } from './rail-desk.ts';

export type OwnRailsHost = {
  post(m: RailAsk): void;
  /** Whether there is a worker, and so much may be loaded now. */
  mayLoad(): boolean;
  dirUrl(): string;
  now(): number;
  later(ms: number, fn: () => void): void;
  /** There are tracks now, or others than before. */
  came(ver: number): void;
};
/** So long (ms) an answer is waited for before the way counts as it was sent. */
const MOST_MS = 3000;
const RAILS = new Set<string>([...RAIL_MODES].map(modeWord));

export class OwnRails {
  private readonly host: OwnRailsHost;
  private all: Try | null = null;
  private ver = 0;
  private n = 0;
  private readonly waits = new Map<number, (hops: Hop[] | null) => void>();
  constructor(host: OwnRailsHost) {
    this.host = host;
  }

  /** The hops with their tracks, or null for as they are; no promise: nobody knows of any. `mine`: the vehicle they are found to sit in. Only for one on rails are the tracks loaded, and not for whoever drives beside a railway. */
  lay(rides: Trip[], linked: boolean, mine: string | null): Promise<Hop[] | null> | null {
    const { host } = this;
    const onRails = rides.filter(({ hop }) => RAILS.has(hop.mode));
    if (!onRails.length) return null;
    if (this.all?.state !== 'there') {
      if (onRails.some(({ id }) => id === mine) && isDue(this.all, host.now()) && host.mayLoad()) {
        this.all = askedOnceMore(this.all);
        host.post({ type: 'railAll', dirUrl: host.dirUrl(), rules: rulesUrl() });
      }
      return null;
    }
    const n = ++this.n;
    return new Promise((done) => {
      this.waits.set(n, done);
      host.later(MOST_MS, () => this.done(n, null));
      host.post({ type: 'ownRail', n, rides, linked });
    });
  }
  answer(m: RailAnswer) {
    if (m.type === 'ownRail') return this.done(m.n, m.hops);
    if (m.type === 'railAll') this.all = tried(this.all, m.ok, this.host.now());
    if (this.all?.state !== 'there' || m.ver === this.ver) return;
    this.ver = m.ver;
    this.host.came(m.ver);
  }
  /** The worker is gone, and all it knew. */
  reset() {
    [this.all, this.ver] = [null, 0];
    for (const n of [...this.waits.keys()]) this.done(n, null);
  }
  private done(n: number, hops: Hop[] | null) {
    this.waits.get(n)?.(hops);
    this.waits.delete(n);
  }
}
