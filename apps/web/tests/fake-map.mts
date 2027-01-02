// The map of the app for a test (src/app/map.ts): it goes where it is told at once, and draws nothing.
type LngLat = [lng: number, lat: number];
type Fn = (e?: unknown) => void;
export interface FakeMap {
  view: { center: LngLat; zoom: number; bearing: number; pitch: number };
  /** All it was told to do, by the name of the call. */
  told: [name: string, ...args: unknown[]][];
  /** An event of it. */
  tell(event: string, e?: unknown): void;
}
const nothing = () => {};

/** Those of src/map-engine/marks.ts, without a page. */
export class FakeMark {
  /** Those that are on the map. */
  static shown = new Set<FakeMark>();
  element: unknown;
  at: LngLat = [0, 0];
  isOn = false;
  constructor(element: unknown) {
    this.element = element;
  }
  show(_map: unknown, at = this.at): this {
    [this.at, this.isOn] = [at, true];
    FakeMark.shown.add(this);
    return this;
  }
  move(at: LngLat): this {
    this.at = at;
    return this;
  }
  remove(): void {
    this.isOn = false;
    FakeMark.shown.delete(this);
  }
}
export class FakeCard extends FakeMark {
  static last: FakeCard | null = null;
  content: unknown;
  private readonly ears = { open: new Set<Fn>(), close: new Set<Fn>() };
  hear(event: 'open' | 'close', fn: Fn): () => void {
    this.ears[event].add(fn);
    return () => void this.ears[event].delete(fn);
  }
  override show(map: unknown, at = this.at, content?: unknown): this {
    this.remove();
    [this.content, FakeCard.last] = [content, this];
    super.show(map, at);
    this.ears.open.forEach((fn) => fn());
    return this;
  }
  override remove(): void {
    const was = this.isOn;
    super.remove();
    if (was) this.ears.close.forEach((fn) => fn());
  }
}

/** What `own` lacks of a map, it gets. */
export function fakeMap<T extends object>(own: T): T & FakeMap {
  const view: FakeMap['view'] = { center: [7.44, 46.95], zoom: 15, bearing: 0, pitch: 0 },
    ears = new Map<string, Set<Fn>>(),
    told: FakeMap['told'] = [];
  const hear = (event: string, fn: Fn) => {
      if (!ears.has(event)) ears.set(event, new Set());
      ears.get(event)!.add(fn);
      return () => void ears.get(event)!.delete(fn);
    },
    goes =
      (name: string) =>
      (to: Partial<FakeMap['view']>, ...rest: unknown[]) => {
        told.push([name, to, ...rest]);
        for (const k of ['center', 'zoom', 'bearing', 'pitch'] as const)
          if (to[k] !== undefined) (view as Record<string, unknown>)[k] = to[k];
      },
    notes =
      (name: string, answer?: unknown) =>
      (...args: unknown[]) => {
        told.push([name, ...args]);
        return answer;
      };
  const all = {
    view,
    told,
    tell: (event: string, e?: unknown) => [...(ears.get(event) ?? [])].forEach((fn) => fn(e)),
    get center() {
      return [...view.center];
    },
    get zoom() {
      return view.zoom;
    },
    get bearing() {
      return view.bearing;
    },
    get pitch() {
      return view.pitch;
    },
    get bounds() {
      const [x, y] = this.center,
        half = 180 / 2 ** this.zoom;
      return [x - half, y - half, x + half, y + half];
    },
    face: { addEventListener: nothing, append: nothing, focus: nothing, style: {}, dataset: {} },
    room: { left: 0, top: 0, right: 0, bottom: 0 },
    width: 400,
    height: 800,
    elevation: 0,
    sharpness: 3,
    moves: false,
    held: false,
    isThere: true,
    failed: false,
    covered: true,
    isWhole: true,
    go: goes('go'),
    fly: goes('fly'),
    follows: 0,
    goAlong: notes('goAlong'),
    cover: notes('cover'),
    pan: notes('pan'),
    halt: notes('halt'),
    tilt: notes('tilt'),
    update: notes('update'),
    setStyle: notes('setStyle'),
    wake: nothing,
    tellLive: notes('tellLive'),
    beginAnew: notes('beginAnew'),
    carry: notes('carry', true),
    hit: () => undefined,
    copy: () => false,
    spot: () => ({ x: 200, y: 400 }),
    place: () => [...view.center],
    sees: () => true,
    lies: () => 0,
    reveal: goes('reveal'),
    show(places: LngLat[], how: { nearest?: number } = {}, ...rest: unknown[]) {
      told.push(['show', places, how, ...rest]);
      if (places.length) Object.assign(view, { center: places[0], zoom: Math.min(how.nearest ?? 18, 15) });
    },
    holds: () => false,
    misses: () => false,
    choose: notes('choose'),
    grip: notes('grip', false),
    hear,
    once: (event: string, fn: Fn) => {
      const off = hear(event, (e) => (off(), fn(e)));
      return off;
    },
    whenWhole: (fn: Fn) => (fn(), nothing),
    byHand: (hand: Event, _does: string, run: (who: object) => void) => run({ hand }),
  };
  for (const [k, d] of Object.entries(Object.getOwnPropertyDescriptors(all)))
    if (!(k in own)) Object.defineProperty(own, k, { ...d, enumerable: true, configurable: true });
  return own as T & FakeMap;
}
/** What src/app/map.ts gives, with a map that has all it needs. */
export function mapModule(own: Record<string, unknown>): Record<string, unknown> {
  const map = own.map ?? {};
  return {
    FOLLOWS: { nothing: 0, here: 1, facing: 2, vehicle: 3, trip: 4, start: 5, away: 6 },
    LIES: NaN,
    MOST_ZOOM: 20,
    LEAST_ZOOM: 6,
    NO_ROOM: { left: 0, top: 0, right: 0, bottom: 0 },
    CH_BOUNDS: [
      [5.9, 45.8],
      [10.5, 47.9],
    ],
    LAST_LOCATION_KEY: { get: nothing, set: nothing, remove: nothing },
    openedOnFallback: false,
    mapBox: {},
    setTwoFingerTurn: nothing,
    dropRoom: nothing,
    ...own,
    map: typeof map === 'object' ? fakeMap(map as object) : map,
  };
}
