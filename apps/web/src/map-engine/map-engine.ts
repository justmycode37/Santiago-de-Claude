// The map's engine on a canvas (docs/map-engine.md). All that is decided about the map is decided in Rust; here it gets what only the page has:
// the canvas, fingers, files from the network, a worker, and the time of the next frame.
import type { Fingers, Program, TileJob, View, WebMap, WorkerAnswer, WorkerAsk } from './program.ts';

export interface EngineOptions {
  /** The program's script and its WebAssembly (engine/client/build-map.sh), and the worker's script. */
  script: string;
  wasm: string;
  worker: string;
  /** A style as MapLibre has them, as text. */
  style: string;
  view: View;
  /** What fingers, the mouse and the wheel are listened to on; false: nothing. Without it, the map's own canvas. */
  input?: HTMLElement | false;
  /** What the page draws on the ground: the signs get a canvas of their own over it. */
  between?: HTMLElement;
  /** Whether a pointer or the wheel is the map's. */
  takes?(event: Event): boolean;
  /** What the map is about to do is for this. */
  onInput?(event: Event): void;
  onFingers?(event: Fingers): void;
  /** A frame is drawn. - `goesOn`: another one follows by itself */
  onFrame?(view: View, goesOn: boolean): void;
  /** The graphics chip cannot draw the map. */
  onFail?(reason: unknown): void;
}

const WORKERS = 2;
/** The sharpest picture a frame is drawn for: more pixels are not seen, and warm the phone. */
const SHARPEST = 3;

export class MapEngine {
  private readonly box: HTMLElement;
  private readonly how: EngineOptions;
  private canvas!: HTMLCanvasElement;
  private upper: HTMLCanvasElement | undefined;
  private map: WebMap | undefined;
  private program: Program | undefined;
  private readonly streams = new Map<string, string>();
  private style: string;
  private stamp = 0;
  private listeners = new AbortController();
  private view: View;
  private readonly workers: { it: Worker; busy: boolean; target?: WebMap }[] = [];
  private readonly loads = new Map<number, AbortController>();
  private readonly down = new Map<number, HTMLElement | null>();
  private tilted: boolean | undefined;
  private frame = 0;
  private readonly seen: ResizeObserver;
  private ended = false;

  constructor(box: HTMLElement, how: EngineOptions) {
    this.box = box;
    this.how = how;
    this.style = how.style;
    this.view = how.view;
    this.seen = new ResizeObserver(() => this.resize());
    this.begin().catch((e: unknown) => how.onFail?.(e));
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
      this.tell(w.it, { script: new URL(script, location.href).href, module });
      this.tell(w.it, { style: this.style, stamp: 0 });
      this.workers.push(w);
    }
    await this.start();
  }

  private tell(w: Worker, ask: WorkerAsk, move: Transferable[] = []): void {
    w.postMessage(ask, move);
  }

  /** (of the canvas, not of the box: MapLibre's has no height, its canvases lie on the element around it) */
  private get size(): [number, number, number] {
    const { clientWidth, clientHeight } = this.canvas;
    return [clientWidth || 1, clientHeight || 1, Math.min(devicePixelRatio || 1, SHARPEST)];
  }

  /** On a new canvas: at the beginning, and when the browser has taken the graphics chip away. */
  private async start(): Promise<void> {
    const canvas = document.createElement('canvas'),
      upper = this.how.between && document.createElement('canvas');
    this.canvas?.remove();
    this.upper?.remove();
    [this.canvas, this.upper] = [canvas, upper];
    for (const c of [canvas, upper])
      if (c) c.style.cssText = 'position:absolute;inset:0;width:100%;height:100%;touch-action:none';
    this.box.prepend(canvas);
    if (upper) {
      upper.style.pointerEvents = 'none';
      this.how.between?.after(upper);
    }
    const [w, h, ratio] = this.size;
    for (const c of [canvas, upper]) if (c) [c.width, c.height] = [Math.round(w * ratio), Math.round(h * ratio)];
    const style = this.style;
    const map = await this.program!.WebMap.start(canvas, upper, style, new Float64Array(this.view), w, h, ratio);
    if (this.ended || this.canvas !== canvas) return map.free();
    this.map = map;
    if (style !== this.style) map.style(this.style);
    for (const [channel, json] of this.streams) map.update(channel, json);
    if (this.tilted !== undefined) {
      map.tilt(this.tilted);
      this.view[4] = map.lies(this.view[2]);
    }
    map.go(new Float64Array(this.view), 0);
    if (this.how.input !== false) this.listen(this.how.input ?? canvas);
    if (this.how.input !== undefined) canvas.style.pointerEvents = 'none';
    for (const c of [canvas, upper])
      c?.addEventListener('webglcontextlost', (event) => {
        event.preventDefault();
        if (this.canvas !== canvas || this.ended) return;
        this.stop();
        this.start().catch((e: unknown) => this.how.onFail?.(e));
      });
    map.calm(matchMedia('(prefers-reduced-motion: reduce)').matches);
    this.seen.disconnect();
    this.seen.observe(canvas);
    this.wake();
  }

  private listen(on: HTMLElement): void {
    const { signal } = (this.listeners = new AbortController()),
      at = (e: MouseEvent): [number, number] => {
        const { left, top } = on.getBoundingClientRect();
        return [e.clientX - left, e.clientY - top];
      };
    on.style.touchAction = 'none';
    const point = (kind: 0 | 1 | 2 | 3) => (e: PointerEvent) => {
      if (kind === 0 ? !this.takes(e) : !this.down.has(e.pointerId)) return;
      if (kind === 0) this.down.set(e.pointerId, on);
      if (kind > 1) this.down.delete(e.pointerId);
      if (e.pointerType !== 'touch') this.how.onInput?.(e); // (a finger's TouchEvent has them all)
      const turns = e.pointerType === 'mouse' && (e.button === 2 || (e.button === 0 && e.ctrlKey));
      this.map?.pointer(kind, e.pointerId, ...at(e), e.timeStamp / 1000, turns);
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
        if (e.defaultPrevented || !this.takes(e)) return;
        e.preventDefault();
        this.how.onInput?.(e);
        // (two fingers on a trackpad that go apart come as a wheel with Ctrl, in much smaller steps)
        const unit = (e.deltaMode === 1 ? 40 : e.deltaMode === 2 ? 400 : 1) * (e.ctrlKey ? 5 : 1),
          swipes = e.deltaMode === 0 && !e.ctrlKey && !e.metaKey;
        this.map?.wheel(...at(e), e.deltaX * unit, e.deltaY * unit, e.timeStamp / 1000, swipes);
        this.wake();
      },
      { passive: false, signal },
    );
  }
  private takes(e: Event): boolean {
    return this.how.takes?.(e) ?? true;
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

  private resize(): void {
    if (!this.map) return;
    const [w, h, ratio] = this.size;
    this.map.resize(w, h, ratio);
    // (now, not in the next frame: a canvas of another size is empty)
    this.draw();
  }

  /** Something has changed: a frame has to be drawn. */
  wake(): void {
    if (!this.frame && this.map) this.frame = requestAnimationFrame((t) => this.draw(t));
  }

  /** Now, not in the next frame. */
  draw(at = performance.now()): void {
    cancelAnimationFrame(this.frame);
    this.frame = 0;
    const map = this.map;
    if (!map) return;
    const goesOn = map.frame(at / 1000);
    this.view = [...map.camera()] as View;
    for (const a of map.asks()) this.load(a.id, a.address);
    this.build();
    for (const e of map.events()) {
      if (e[0] === 'taken') this.capture();
      this.how.onFingers?.(e);
    }
    if (goesOn) this.wake();
    this.how.onFrame?.(this.view, goesOn);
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
      // (it is asked for again some seconds later, which a map at rest would not notice)
      if (failed) setTimeout(() => this.wake(), 2100);
    };
    fetch(address, { signal: stop.signal })
      .then(async (r) => {
        if (r.ok && r.status !== 204) answer(new Uint8Array(await r.arrayBuffer()), false);
        else answer(undefined, r.status >= 500 || r.status === 429);
      })
      .catch(() => answer(undefined, true));
  }

  private build(): void {
    for (const w of this.workers) {
      if (w.busy) continue;
      const job = this.map?.job();
      if (!job) return;
      w.busy = true;
      w.target = this.map;
      this.tell(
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
    for (const w of this.workers) this.tell(w.it, { style, stamp: this.stamp });
    this.map?.style(style);
    this.wake();
  }

  /** @param takes seconds; 0: at once */
  go(view: View, takes = 0): void {
    this.view = view;
    this.map?.go(new Float64Array(view), takes);
    this.wake();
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
    return !!this.map?.whole();
  }
  get isWhole(): boolean {
    return !!this.map?.whole() && !this.frame;
  }
  /** The uppermost canvas of the map. */
  get top(): HTMLElement {
    return this.upper ?? this.canvas;
  }
  /** Metres above the sea of the ground the camera turns about; 0 while the map is flat. */
  get elevation(): number {
    return this.map?.elevation() ?? 0;
  }
  /** For measuring: tiles, looks, signs, quads. */
  get numbers(): number[] {
    return [...(this.map?.numbers() ?? [])];
  }

  /** Capture during the draw, before WebGL releases its backbuffer. - `between`: draws what lies under the signs */
  copy(ctx: CanvasRenderingContext2D, between?: () => void): void {
    if (this.map) this.draw();
    const { width, height } = ctx.canvas;
    if (this.map) ctx.drawImage(this.canvas, 0, 0, width, height);
    between?.();
    if (this.map && this.upper) ctx.drawImage(this.upper, 0, 0, width, height);
  }

  private stop(): void {
    this.listeners.abort();
    this.down.clear();
    cancelAnimationFrame(this.frame);
    this.frame = 0;
    for (const l of this.loads.values()) l.abort();
    this.loads.clear();
    this.map?.free();
    this.map = undefined;
  }

  remove(): void {
    this.ended = true;
    this.stop();
    this.seen.disconnect();
    for (const w of this.workers) w.it.terminate();
    this.canvas?.remove();
    this.upper?.remove();
  }
}

export type { TileJob };
