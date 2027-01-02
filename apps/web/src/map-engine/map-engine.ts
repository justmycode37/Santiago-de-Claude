// The map's engine on a canvas (docs/map-engine.md). All that is decided about the map is decided in Rust; here it gets what only the page has:
// the canvas, fingers, files from the network, a worker, and the time of the next frame. The app moves it, asks it and hears of it here.
import { flatPlace, flatSpot } from './flat.ts';
import { HELD, HOW, MOVES, NOW, WHOLE } from './program.ts';
import type { Edges, Program, TileJob, View, WebMap, WorkerAnswer, WorkerAsk } from './program.ts';

export interface Point {
  x: number;
  y: number;
}
/** What lies over the map at its edges, px: a place in its middle is seen in the middle of what that leaves free. */
export interface Room {
  left: number;
  top: number;
  right: number;
  bottom: number;
}
/** Where the map goes; what is left out stays as it is. */
export interface To {
  center?: LngLat;
  zoom?: number;
  bearing?: number;
  /** `LIES`: as it was chosen to lie at that zoom. */
  pitch?: number;
  room?: Partial<Room>;
  /** The place is seen so many px from the middle. */
  aside?: readonly [x: number, y: number];
}
export const LIES = NaN;
/** From where all places are seen. */
export interface Showing {
  /** What they keep from what lies over the edges. */
  apart?: Partial<Room>;
  /** What lies over the edges there; without it, as now. */
  room?: Room;
  nearest?: number;
  /** North is up, if nothing else is said. */
  bearing?: number;
}
/** Who moves the map: a hand, or the app. */
export interface Said {
  hand?: Event;
}
/** What the camera goes along with (engine/rust/crates/map/src/along.rs). `start`: a trip before anybody knows where they are on it; `away`: a trip goes on, and a hand or something else has the map. */
export const FOLLOWS = { nothing: 0, here: 1, facing: 2, vehicle: 3, trip: 4, start: 5, away: 6 } as const;
const WHO = ['nobody', 'here', 'facing', '', 'trip', 'trip', 'nobody'];
type Place = [lat: number, lon: number];
/** South, west, north, east. */
export type Within = [number, number, number, number];
/** What the live vehicles are told of: each part when it is another one (`Live` in engine/rust/crates/rules/src/vehicle_map/live.rs). A vehicle goes by `trip|day`. */
export interface LiveTold {
  /** They are wanted on the map wherever it is near enough. */
  on: boolean;
  /** `away`: the map is under another page; `no`: nobody sees any of it. */
  seen: 'yes' | 'away' | 'no';
  /** Whose card is open; the one the traveller is on by their trip; they go in one. */
  open: string | null;
  mine: string | null;
  goes: boolean;
  /** The vehicles of the journey that is open, and where its rides go through, the one under way first. */
  trips: { ids: string[]; ways: Within[] } | null;
  /** The only line that is shown, and where it was found. */
  line: { key: string; box: Within } | null;
  /** More contrast; and data is to be saved. */
  strong: boolean;
  dear: boolean;
  /** What the engine says of trips whose vehicle is to be there though no answer has it (`Trip`, base64). */
  told: string[];
  /** The ride that is followed: it comes back on its tracks (`hit('vehicles.plan')`). */
  plan: { id: string; hops: unknown[] } | null;
}
/** What the engine is told of who it may go along with. What comes of it is its own. */
export type Told =
  /** The button that brings the map to the traveller was pressed. */
  | 'press'
  | { follow: { who: 'nobody' | 'here' | 'facing' } | { who: 'vehicle'; id: string; near?: boolean } }
  | { here: { at: Place; acc?: number; speed?: number | null } | null }
  | { compass: { deg: number; spread: number } | null }
  | { trip: null };
export type Does = 'drags' | 'zooms' | 'turns' | 'tilts';
interface Heard {
  /** One movement from the first finger to the last glide: it is heard of once at its start, in every frame, and once at its end. */
  starts: Said;
  moves: Said;
  rests: Said;
  /** A hand begins to do that with the map. */
  hand: { hand: Event; does: Does };
  tap: { at: Point; place: LngLat };
  /** A pointer has come down: what stands there may be taken hold of (`grip`). */
  down: { at: Point; byMouse: boolean };
  /** Where the foot of what is held is now, or was let go; none: it goes back to where it was. */
  carried: LngLat;
  dropped: LngLat | undefined;
  /** The camera goes along with something else now, or with nothing any more (`FOLLOWS`), whoever ended it. */
  follows: number;
  /** The hand laid it flat, or tilted it. */
  tilted: boolean;
  resized: undefined;
  /** A frame is about to be drawn: what it is to show has to be told now. */
  draws: undefined;
  /** …and is drawn. */
  drawn: undefined;
  /** Other vehicles are known, or something else of them. */
  vehicles: undefined;
  /** All in sight is drawn as it stays, and nothing moves. Also said when the map cannot be drawn: nothing more comes then. */
  whole: undefined;
  /** It cannot be drawn. What can be tried again is, and frames come when it is there after all. */
  failed: unknown;
}

export interface EngineOptions {
  /** The program's script and its WebAssembly (engine/client/build-map.sh), and the worker's script. */
  script: string;
  wasm: string;
  worker: string;
  /** `light`, `dark` or `satellite`. */
  style: string;
  view: View;
  /** Whether fingers, the mouse and the wheel move it. */
  input?: boolean;
  /** Where a file of the app's own is, by its name in the map; without it, under that name beside the page. */
  own?: (name: string) => string;
  /** What the engine on this device says to a question for vehicles. */
  vehicles?: (question: Uint8Array) => Promise<Uint8Array>;
}

declare const __MAP_SCRIPT__: string, __MAP_WASM__: string, __TILES_WORKER__: string;
const WORKERS = 2;
/** The sharpest picture a frame is drawn for: more pixels are not seen, and warm the phone. */
export const SHARPEST = 3;
/** So often in a minute the graphics chip may be taken away before that is no accident any more. */
const LOSSES = 3;
const CALM = '(prefers-reduced-motion: reduce)';
const NONE = new Float64Array();
export const MOST_ZOOM = 20,
  LEAST_ZOOM = 6;
export const NO_ROOM: Room = { left: 0, top: 0, right: 0, bottom: 0 };
/** Base64 as an address has it. */
const bytesOf = (text: string) =>
  Uint8Array.from(atob(text.replaceAll('-', '+').replaceAll('_', '/')), (c) => c.charCodeAt(0));
const room = ([left, top, right, bottom]: Edges): Room => ({ left, top, right, bottom }),
  edgesOf = ({ left, top, right, bottom }: Room): Edges => [left, top, right, bottom];

export class MapEngine {
  /** Holds the canvas, and what the app sets on the map. */
  readonly face: HTMLElement;
  private readonly how: EngineOptions;
  private canvas!: HTMLCanvasElement;
  private map: WebMap | undefined;
  private program: Program | undefined;
  private readonly streams = new Map<string, string>();
  private style: string;
  private stamp = 0;
  private most = SHARPEST;
  private listeners = new AbortController();
  private view: View;
  private edges: Edges = [0, 0, 0, 0];
  private at: Float64Array | undefined;
  private alarm = 0;
  private losses: number[] = [];
  private hasFailed = false;
  private readonly ends = new AbortController();
  private readonly workers: { it: Worker; busy: boolean; target?: WebMap }[] = [];
  private readonly loads = new Map<number, AbortController>();
  private readonly down = new Map<number, HTMLElement | null>();
  private tilted: boolean | undefined;
  private frame = 0;
  private readonly seen: ResizeObserver;
  private ended = false;
  private readonly ears = new Map<string, Set<(e: never) => void>>();
  /** (from the start of a movement to its end) */
  private leads = false;
  private said: Said = {};
  private input: Event | undefined;
  private hasTap = false;
  /** What it was told last of who it may go along with, by the word it begins with. */
  private readonly along = new Map<string, string>();
  /** …and of the live vehicles. */
  private readonly live = new Map<string, string>();
  /** What the camera goes along with: one of `FOLLOWS`. */
  follows: number = FOLLOWS.nothing;
  private told: number[] = [];
  /** To be shown once the program is there. */
  private wanted: (() => void) | undefined;
  private chosen: LngLat | undefined;

  constructor(face: HTMLElement, how: EngineOptions) {
    this.face = face;
    this.how = how;
    this.style = how.style;
    this.view = how.view;
    this.seen = new ResizeObserver(() => this.resize());
    void this.open();
    matchMedia(CALM).addEventListener?.('change', () => this.beCalm(), { signal: this.ends.signal });
  }

  /** Where the build has put its program. */
  static files(): Pick<EngineOptions, 'script' | 'wasm' | 'worker'> {
    const at = (path: string) => new URL(path, document.baseURI).href;
    return { script: at(__MAP_SCRIPT__), wasm: at(__MAP_WASM__), worker: at(__TILES_WORKER__) };
  }
  /** The program is a file like others: it may not come now. */
  private async open(wait = 2000): Promise<void> {
    try {
      await this.begin();
    } catch (e) {
      if (this.ended) return;
      this.fail(e);
      if (this.program) return; // (it is there, and this device cannot run it)
      const again = () => {
        clearTimeout(timer);
        removeEventListener('online', again);
        if (!this.ended) void this.open(Math.min(wait * 2, 60000));
      };
      const timer = setTimeout(again, wait);
      addEventListener('online', again, { signal: this.ends.signal });
    }
  }
  private fail(e: unknown): void {
    const isNew = !this.hasFailed;
    this.hasFailed = true;
    if (!isNew) return;
    console.error('The map engine cannot draw', e);
    this.end();
    this.tell('failed', e);
    this.tell('whole', undefined);
  }
  private beCalm(): void {
    this.map?.calm(matchMedia(CALM).matches);
    this.wake();
  }

  private async begin(): Promise<void> {
    const { script, wasm, worker } = this.how;
    const [program, module] = await Promise.all([
      import(script) as Promise<Program>,
      WebAssembly.compileStreaming(fetch(wasm)),
    ]);
    await program.default({ module_or_path: module });
    if (this.ended) return;
    this.program = program;
    for (let i = 0; i < WORKERS; i++) {
      const w = { it: new Worker(worker, { type: 'module' }), busy: false };
      w.it.onmessage = ({ data }: { data: WorkerAnswer }) => this.built(w, data);
      this.ask(w.it, { script: new URL(script, location.href).href, module });
      this.ask(w.it, { style: this.style, stamp: 0 });
      this.workers.push(w);
    }
    await this.start();
  }

  private ask(w: Worker, ask: WorkerAsk, move: Transferable[] = []): void {
    w.postMessage(ask, move);
  }

  private get size(): [number, number, number] {
    const { clientWidth, clientHeight } = this.face;
    return [clientWidth || 1, clientHeight || 1, Math.min(devicePixelRatio || 1, this.most)];
  }

  /** On a new canvas: at the beginning, and when the browser has taken the graphics chip away. */
  private async start(): Promise<void> {
    const canvas = document.createElement('canvas');
    this.canvas?.remove();
    this.canvas = canvas;
    canvas.style.cssText = 'position:absolute;inset:0;width:100%;height:100%;touch-action:none';
    this.face.prepend(canvas);
    const [w, h, ratio] = this.size;
    [canvas.width, canvas.height] = [Math.round(w * ratio), Math.round(h * ratio)];
    const style = this.style;
    const map = await this.program!.WebMap.start(canvas, style, new Float64Array(this.view), w, h, ratio);
    if (this.ended || this.canvas !== canvas) return map.free();
    this.map = map;
    if (style !== this.style) map.style(this.style);
    for (const [channel, json] of this.streams) map.update(channel, json);
    if (this.tilted !== undefined) {
      map.tilt(this.tilted);
      this.view[4] = NaN;
    }
    map.travel(new Float64Array(this.view), new Float64Array(this.edges), HOW.atOnce, 0, 0, 0);
    this.choose(this.chosen);
    this.wanted?.();
    this.wanted = undefined;
    const { follows } = this;
    for (const [what, json] of this.along)
      if (what !== 'follow' || !follows || follows === FOLLOWS.vehicle) map.update('along', json);
    if (follows && WHO[follows]) map.update('along', JSON.stringify({ follow: { who: WHO[follows] } }));
    if (this.live.size) map.update('live', `{${[...this.live].map(([what, json]) => `"${what}":${json}`).join()}}`);
    this.see();
    if (this.how.input) this.listen(this.face);
    canvas.addEventListener('webglcontextlost', (event) => {
      event.preventDefault();
      if (this.canvas === canvas) this.lost(event);
    });
    this.beCalm();
    this.seen.disconnect();
    this.seen.observe(this.face);
    this.wake();
  }

  /** Begins again on a new canvas, with all it was told. */
  private lost(why: unknown): void {
    if (this.ended || !this.map) return;
    this.stop();
    const now = performance.now();
    this.losses = [...this.losses.filter((t) => now - t < 60000), now];
    if (this.losses.length > LOSSES) return this.fail(why);
    this.start().catch((e: unknown) => this.fail(e));
  }

  private listen(on: HTMLElement): void {
    const { signal } = (this.listeners = new AbortController()),
      at = (e: MouseEvent): [number, number] => {
        const { left, top } = on.getBoundingClientRect();
        return [e.clientX - left, e.clientY - top];
      };
    on.style.touchAction = 'none';
    const point = (kind: 0 | 1 | 2 | 3) => (e: PointerEvent) => {
      // (a box drawn with Shift is not the engine's: hands.ts)
      if (kind === 0 ? e.shiftKey : !this.down.has(e.pointerId)) return;
      if (kind === 0) {
        this.down.set(e.pointerId, on);
        this.hasTap = !(e.target as Element).closest('button, a, input');
      }
      if (kind > 1) this.down.delete(e.pointerId);
      this.input = e;
      const byMouse = e.pointerType === 'mouse',
        turns = byMouse && (e.button === 2 || (e.button === 0 && e.ctrlKey)),
        [x, y] = at(e);
      this.map?.pointer(kind, e.pointerId, x, y, e.timeStamp / 1000, turns);
      if (kind === 0 && !e.button && !turns && e.target === this.canvas) this.tell('down', { at: { x, y }, byMouse });
      this.wake();
    };
    on.addEventListener('pointerdown', point(0), { signal });
    on.addEventListener('pointermove', point(1), { signal });
    on.addEventListener('pointerup', point(2), { signal });
    on.addEventListener('pointercancel', point(3), { signal });
    on.addEventListener('contextmenu', (e) => e.preventDefault(), { signal });
    on.addEventListener(
      'wheel',
      (e) => {
        if (e.defaultPrevented) return;
        e.preventDefault();
        this.input = e;
        // (two fingers on a trackpad that go apart come as a wheel with Ctrl, in much smaller steps)
        const unit = (e.deltaMode === 1 ? 40 : e.deltaMode === 2 ? 400 : 1) * (e.ctrlKey ? 5 : 1),
          swipes = e.deltaMode === 0 && !e.ctrlKey && !e.metaKey;
        this.map?.wheel(...at(e), e.deltaX * unit, e.deltaY * unit, e.timeStamp / 1000, swipes);
        this.wake();
      },
      { passive: false, signal },
    );
  }
  /** Fingers or a mouse's button are on the map. */
  get held(): boolean {
    return this.down.size > 0;
  }
  /** From here on the fingers' events come though they leave it; not before, or a tap on something that stands on the map would be the map's. */
  private capture(): void {
    for (const [id, on] of this.down)
      try {
        on?.setPointerCapture(id);
        this.down.set(id, null);
      } catch {} // (it is up already)
  }

  /** Pixels to a point at most: fewer where the device is slow. */
  get sharpness(): number {
    return this.most;
  }
  set sharpness(most: number) {
    if (most === this.most) return;
    const [, , was] = this.size;
    this.most = most;
    if (this.size[2] !== was) this.resize();
  }

  private resize(): void {
    if (!this.map) return;
    const [w, h, ratio] = this.size;
    this.map.resize(w, h, ratio);
    // (now, not in the next frame: a canvas of another size is empty)
    this.draw();
    this.tell('resized', undefined);
  }

  /** Something has changed: a frame has to be drawn. */
  wake(): void {
    if (!this.frame && this.map) this.frame = requestAnimationFrame((t) => this.draw(t));
  }

  /** Now, not in the next frame. */
  draw(now = performance.now()): void {
    cancelAnimationFrame(this.frame);
    this.frame = 0;
    const map = this.map;
    if (!map) return;
    this.tell('draws', undefined);
    if (this.map !== map) return;
    clearTimeout(this.alarm);
    let goesOn: boolean;
    try {
      goesOn = map.frame(now / 1000);
    } catch (e) {
      return this.lost(e);
    }
    this.hasFailed = false;
    const at = this.see(),
      due = at[NOW.due];
    for (const a of map.asks()) this.load(a.id, a.address);
    this.build();
    this.listenTo(map);
    if (this.map !== map) return; // (whoever heard of it has taken it away)
    this.goesOn(at, goesOn);
    if (goesOn) this.wake();
    // (nothing moves, but a file is to be asked for again, or the camera goes back to what it follows)
    else if (due > 0) this.alarm = window.setTimeout(() => this.wake(), Math.max(0, due * 1000 - now) + 1);
    this.tell('drawn', undefined);
    if (this.covered && !this.frame && !this.leads) this.tell('whole', undefined);
  }
  private listenTo(map: WebMap): void {
    for (const [event, a, b] of map.events())
      if (event === 'taken') this.taken(a);
      else if (event === 'tilted') this.tell('tilted', a);
      else if (event === 'vehicles') this.tell('vehicles', undefined);
      else if (event === 'follows') this.tell('follows', (this.follows = a));
      else if (event === 'carried' || event === 'dropped') this.tell(event, [a, b]);
      else if (event === 'put back') this.tell('dropped', undefined);
      else if (event === 'tap' && this.hasTap)
        this.tell('tap', { at: { x: a, y: b }, place: this.place({ x: a, y: b }) });
  }
  private taken(does: Does): void {
    const hand = this.input ?? new Event('pointerdown');
    this.capture();
    if (!this.said.hand || !this.leads) {
      this.end();
      this.begins({ hand });
    }
    this.tell('hand', { hand, does });
  }
  /** Says what the engine has moved since the last frame. */
  private goesOn(at: Float64Array, goesOn: boolean): void {
    const now = [...at.subarray(0, NOW.state)],
      was = this.told,
      moved = !was.length || now.some((v, i) => Math.abs(v - was[i]) > (i === NOW.elevation ? 0.05 : 1e-7)),
      rises = moved && Math.abs(now[NOW.elevation] - was[NOW.elevation]) > 0.05;
    if (moved) {
      this.told = now;
      this.begins(this.said);
      this.tell('moves', this.said);
    }
    // (at rest it may still settle on the land: that is one movement, too)
    if (this.moves || (rises && goesOn)) return;
    this.end();
    this.said = {};
  }
  private begins(said: Said): void {
    if (this.leads) return;
    this.leads = true;
    this.said = said;
    this.tell('starts', said);
  }
  private end(): void {
    if (!this.leads) return;
    this.leads = false;
    const said = this.said;
    this.said = {}; // (what comes next by itself is not that movement)
    this.tell('rests', said);
  }

  /** - Returns: how to hear no more */
  hear<E extends keyof Heard>(event: E, fn: (e: Heard[E]) => void): () => void {
    const ears = this.ears.get(event) ?? new Set();
    this.ears.set(event, ears.add(fn));
    return () => void ears.delete(fn);
  }
  once<E extends keyof Heard>(event: E, fn: (e: Heard[E]) => void): () => void {
    const off = this.hear(event, (e) => (off(), fn(e)));
    return off;
  }
  /** Once all in sight is drawn, or it is known that it cannot be. */
  whenWhole(fn: () => void): void {
    if (this.isWhole || this.hasFailed) fn();
    else this.once('whole', fn);
  }
  /** What a hand does that the engine does not see: keys, a box drawn round what is wanted (hands.ts). */
  byHand(hand: Event, does: Does, run: (who: Said) => void): void {
    run({ hand });
    this.tell('hand', { hand, does });
  }
  private tell<E extends keyof Heard>(event: E, e: Heard[E]): void {
    for (const fn of [...(this.ears.get(event) ?? [])])
      try {
        (fn as (e: Heard[E]) => void)(e);
      } catch (error) {
        reportError(error); // (the next one hears of it all the same)
      }
  }
  private see(): Float64Array {
    const at = (this.at = this.map!.now());
    this.view = [...at.subarray(0, 5)] as View;
    return at;
  }

  private load(id: number, address?: string): void {
    if (!address) {
      this.loads.get(id)?.abort();
      this.loads.delete(id);
      return;
    }
    const map = this.map,
      stop = new AbortController();
    this.loads.set(id, stop);
    const answer = (file: Uint8Array | undefined, failed: boolean) => {
      if (stop.signal.aborted || this.map !== map) return;
      this.loads.delete(id);
      map?.answer(id, file, failed);
      this.build();
      this.wake();
    };
    const question = /^kante:vehicles\/(.*)$/.exec(address)?.[1];
    if (question !== undefined) {
      const { vehicles = () => Promise.reject(new Error('no engine')) } = this.how;
      vehicles(bytesOf(question)).then(
        (file) => answer(file, false),
        () => answer(undefined, true),
      );
      return;
    }
    // (`app:` is what comes with this site; of `#<from>-<to>` only those bytes)
    const [, own, from, to] = /^app:([^#]*)(?:#(\d+)-(\d+))?$/.exec(address) ?? [];
    const headers: HeadersInit = to ? { Range: `bytes=${from}-${Number(to) - 1}` } : {};
    fetch(own ? new URL(this.how.own?.(own) ?? own, document.baseURI) : address, { signal: stop.signal, headers })
      .then(async (r) => {
        if (r.ok && r.status !== 204) {
          const file = new Uint8Array(await r.arrayBuffer());
          // (a server may send all of it)
          answer(to && r.status === 200 ? file.slice(Number(from), Number(to)) : file, false);
        } else answer(undefined, r.status >= 500 || r.status === 429);
      })
      .catch(() => answer(undefined, true));
  }

  private build(): void {
    for (const [n, w] of this.workers.entries()) {
      if (w.busy) continue;
      const job = this.map?.job(!n);
      if (!job) continue;
      w.busy = true;
      w.target = this.map;
      this.ask(
        w.it,
        { job },
        job.files.flatMap((f) => (f ? [f.buffer] : [])),
      );
    }
  }

  private built(w: { busy: boolean; target?: WebMap }, { job, parts }: WorkerAnswer): void {
    w.busy = false;
    const [vertices, indices, rest] = parts ?? [];
    if (w.target === this.map && vertices && indices && rest)
      this.map?.built(job.stamp, job.z, job.x, job.y, vertices, indices, rest);
    this.build();
    this.wake();
  }

  update(channel: string, json: string): void {
    if (this.streams.get(channel) === json) return;
    // Replay on context restoration, including data received during startup.
    this.streams.set(channel, json);
    if (this.map?.update(channel, json)) this.wake();
  }

  hit(channel: string, x: number, y: number): string | undefined {
    return this.map?.hit(channel, x, y);
  }

  setStyle(style: string): void {
    if (style === this.style) return;
    this.style = style;
    this.stamp++;
    for (const w of this.workers) this.ask(w.it, { style, stamp: this.stamp });
    this.map?.style(style);
    this.wake();
  }

  /** @param ms 0: at once. */
  go(to: To, ms = 0, who?: Said): void {
    this.travel(to, ms ? HOW.glides : HOW.atOnce, ms, who);
  }
  /** @param most ms; without it as long as suits the way. */
  fly(to: To, most?: number, who?: Said): void {
    this.travel(to, most === undefined ? HOW.suits : most ? HOW.flies : HOW.atOnce, most ?? 0, who);
  }
  private travel(to: To, how: number, ms: number, who: Said = {}): void {
    const { center = [NaN, NaN], zoom = NaN, bearing = NaN, pitch = this.pitch, aside = [0, 0] } = to,
      covered = (this.edges = edgesOf({ ...this.room, ...to.room }));
    this.end();
    this.wanted = undefined;
    const view: View = [center[0], center[1], zoom, bearing, pitch];
    this.sent(this.lead(view, covered, how, ms / 1000, to.center ? aside : [0, 0]), who);
  }
  private sent(takes: number, who: Said): void {
    this.said = {};
    this.begins(who);
    if (this.map) this.listenTo(this.map);
    if (takes > 0) return;
    // (at once: whoever asked reads where it is now)
    this.told = this.at ? [...this.at.subarray(0, NOW.state)] : [];
    this.tell('moves', this.said);
    this.end();
  }
  /** To a place that was chosen, but only if it is not well in sight already. */
  reveal(to: To, who?: Said): void {
    this.travel(to, HOW.reveals, 0, who);
  }
  /** As `fly`, to where all places are seen. Before the program is there it only waits for that. */
  show(places: readonly LngLat[], how: Showing, most?: number, who: Said = {}): void {
    if (!places.length) return;
    this.end();
    const room = how.room ?? this.room,
      go = () => {
        const all = this.numbersOf(places, { ...how, room }),
          flies = most === undefined ? HOW.suits : most ? HOW.flies : HOW.atOnce;
        return this.map!.show(all.at, all.apart, all.nearest, how.bearing ?? 0, all.covered, flies, (most ?? 0) / 1000);
      };
    this.edges = edgesOf(room);
    if (!this.map) this.wanted = go;
    const takes = this.map ? go() : 0;
    if (this.map) this.see();
    this.wake();
    this.sent(takes, who);
  }
  /** `show` would change nothing worth a move: they are well in sight, here or where the map is on its way to. */
  holds(places: readonly LngLat[], how: Showing): boolean {
    const { at, apart, nearest, covered } = this.numbersOf(places, how);
    return !!this.map?.holds(at, apart, nearest, covered);
  }
  /** What a search has found, the best first, is not seen, or the first of it lies under something. */
  misses(places: readonly LngLat[], free: Room): boolean {
    return this.map?.misses(new Float64Array(places.flat()), new Float64Array(edgesOf(free))) ?? true;
  }
  private numbersOf(places: readonly LngLat[], { apart, room, nearest = MOST_ZOOM }: Showing) {
    return {
      at: new Float64Array(places.flatMap(([x, y]) => [x, y])),
      apart: new Float64Array(edgesOf({ ...NO_ROOM, ...apart })),
      covered: room ? new Float64Array(edgesOf(room)) : NONE,
      nearest,
    };
  }
  /** What is chosen on the map stays in sight when something comes over it. `isNew`: it was chosen this moment. */
  choose(place: LngLat | undefined, isNew = false): void {
    this.chosen = place;
    this.map?.choose(...(place ?? ([NaN, NaN] as const)), isNew);
    this.wake();
  }
  /**
   * The pointer that is down (`down`) moves what stands there and not the map, until `dropped`.
   * @param covered what lies over the map: let go under that it goes back
   */
  grip([lon, lat]: LngLat, byMouse: boolean, covered: Room): boolean {
    const has = !!this.map?.grip(lon, lat, byMouse ? 0 : 1, new Float64Array(edgesOf(covered)));
    if (has) this.capture();
    return has;
  }
  private lead(view: View, covered: Edges, how: number, seconds: number, aside: readonly [number, number]): number {
    if (!this.map) {
      this.view = view.map((v, i) => (Number.isNaN(v) ? (i === 4 ? 0 : this.view[i]) : v)) as View;
      this.edges = covered;
      if (aside[0] || aside[1]) {
        const { x, y } = this.spot(this.center);
        this.view.splice(0, 2, ...this.place({ x: x - aside[0], y: y - aside[1] }));
      }
      return 0;
    }
    const takes = this.map.travel(new Float64Array(view), new Float64Array(covered), how, seconds, ...aside);
    this.see();
    this.wake();
    return takes;
  }
  /** To that zoom, and what it goes along with it goes on with. */
  near(zoom: number, ms: number, who: Said): void {
    if (!this.map) return this.go({ zoom }, ms, who);
    this.end();
    this.map.zoom(zoom - this.zoom, ms / 1000, performance.now() / 1000);
    this.begins(who);
    this.wake();
  }
  /** What is there is seen so many px further left and up. */
  pan([x, y]: readonly [number, number], ms = 500, who: Said = {}): void {
    this.end();
    this.map?.pan(-x, -y, ms / 1000);
    this.begins(who);
    this.wake();
  }
  /** Where it is now it stays. */
  halt(): void {
    if (this.leads && this.map) this.go({ pitch: this.pitch });
  }
  /** Something has happened to who it may go along with. `trip`: in the words of the rules (`FollowWire.Show.lead`), as they are. */
  goAlong(told: Told | { trip: string }): void {
    const json = typeof told === 'object' && 'trip' in told && told.trip ? told.trip : JSON.stringify(told),
      what = told === 'press' ? 'follow' : Object.keys(told)[0];
    if (what !== 'follow' && this.along.get(what) === json) return;
    this.along.set(what, json);
    if (!this.map?.update('along', json)) return;
    this.listenTo(this.map);
    this.wake();
  }
  /** Something has changed for the live vehicles. What comes of it is the engine's. */
  tellLive(told: Partial<LiveTold>): void {
    const news = Object.entries(told).flatMap(([what, value]): [string, string][] => {
      const json = JSON.stringify(value);
      return this.live.get(what) === json ? [] : [[what, json]];
    });
    if (!news.length) return;
    for (const [what, json] of news) this.live.set(what, json);
    if (this.map?.update('live', `{${news.map(([what, json]) => `"${what}":${json}`).join()}}`)) this.wake();
  }
  /** The app has another time: no vehicle is where it was. */
  beginAnew(): void {
    if (this.map?.update('live', '{"anew":true}')) this.wake();
  }
  /** The vehicle the traveller is in, in the words of the rules (`OwnVehicle.draw`). - Returns: whether the map knows it; else it has to be told of all of it */
  carry(told: string): boolean {
    return !!this.map?.update('live', told);
  }
  /**
   * Something else lies over the edges: what the map was just sent to, or goes along with, comes to the middle of what that leaves free. Else the
   * picture stays, and only what is chosen comes out from under it.
   */
  cover(by: Room): void {
    if (this.map) this.map.cover(new Float64Array(edgesOf(by)));
    else {
      const { left, top, right, bottom } = by,
        [w, h] = this.size;
      this.view.splice(0, 2, ...this.place({ x: (w + left - right) / 2, y: (h + top - bottom) / 2 }));
    }
    this.edges = edgesOf(by);
    if (this.map) this.see();
    this.wake();
  }
  get center(): LngLat {
    return [this.view[0], this.view[1]];
  }
  get zoom(): number {
    return this.view[2];
  }
  get bearing(): number {
    return this.view[3];
  }
  get pitch(): number {
    return this.view[4];
  }
  get room(): Room {
    return room(this.edges);
  }
  get width(): number {
    return this.size[0];
  }
  get height(): number {
    return this.size[1];
  }
  /** What is in sight. */
  get bounds(): [west: number, south: number, east: number, north: number] {
    if (this.map) return [...this.map.bounds()] as [number, number, number, number];
    const [w, h] = this.size,
      at = [0, w].flatMap((x) => [0, h].map((y) => this.place({ x, y }))),
      [xs, ys] = [0, 1].map((i) => at.map((p) => p[i]));
    return [Math.min(...xs), Math.min(...ys), Math.max(...xs), Math.max(...ys)];
  }
  sees([x, y]: LngLat): boolean {
    const [w, s, e, n] = this.bounds;
    return x >= w && x <= e && y >= s && y <= n;
  }
  /** Where a place is on the screen, on the land; not a number behind the eye. */
  spot(place: LngLat): Point {
    if (!this.map) return flatSpot(place, this.view, this.edges, this.size);
    const [x, y] = this.map.spot(place[0], place[1]) ?? [NaN, NaN];
    return { x, y };
  }
  place(at: Point): LngLat {
    if (!this.map) return flatPlace(at, this.view, this.edges, this.size);
    const [x, y] = this.map.place(at.x, at.y) ?? this.center;
    return [x, y];
  }
  /** It is on its way, or a hand has it. */
  get moves(): boolean {
    return !!this.map && ((this.at?.[NOW.flags] ?? 0) & (MOVES | HELD)) !== 0;
  }
  get isThere(): boolean {
    return !!this.map;
  }
  /** It cannot be drawn, for now or on this device. */
  get failed(): boolean {
    return this.hasFailed;
  }

  /** Whether the map lies tilted from near. */
  tilt(on: boolean): void {
    this.tilted = on;
    this.map?.tilt(on);
    this.wake();
  }
  /** The pitch it was chosen to have at a zoom; none while the program is on its way. */
  lies(zoom: number): number {
    return this.map?.lies(zoom) ?? 0;
  }

  /** All that is in sight is drawn as it stays. */
  get covered(): boolean {
    return !!this.map && this.at?.[NOW.state] === WHOLE;
  }
  get isWhole(): boolean {
    return this.covered && !this.frame;
  }
  /** What it is drawn on. */
  get ground(): HTMLCanvasElement {
    return this.canvas;
  }
  /** Metres above the sea of the ground the camera turns about; 0 while the map is flat. */
  get elevation(): number {
    return this.map ? (this.at?.[NOW.elevation] ?? 0) : 0;
  }
  /** For measuring: tiles, looks, signs, quads. */
  get numbers(): number[] {
    return [...(this.map?.numbers() ?? [])];
  }

  /** Capture during the draw, before WebGL releases its backbuffer. */
  copy(ctx: CanvasRenderingContext2D): void {
    if (!this.map) return;
    this.draw();
    const { width, height } = ctx.canvas;
    if (width && height) ctx.drawImage(this.canvas, 0, 0, width, height);
  }

  private stop(): void {
    this.listeners.abort();
    this.down.clear();
    cancelAnimationFrame(this.frame);
    clearTimeout(this.alarm);
    this.frame = 0;
    for (const l of this.loads.values()) l.abort();
    this.loads.clear();
    this.map?.free();
    this.map = undefined;
  }

  remove(): void {
    this.ended = true;
    this.ends.abort();
    this.stop();
    this.seen.disconnect();
    for (const w of this.workers) w.it.terminate();
    this.canvas?.remove();
  }
}

export type { TileJob };
