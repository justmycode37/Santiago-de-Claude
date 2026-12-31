// The map of the pages: the engine draws the ground, has the fingers and moves the camera. Until the app's last layers are in Rust too,
// MapLibre draws those on a clear surface over it, from the engine's camera. That surface has no ground and no camera of its own: what the
// app asks of it is asked of the engine.
import { LngLat, LngLatBounds } from 'maplibre-gl';
import type {
  CameraForBoundsOptions,
  EaseToOptions,
  FlyToOptions,
  LngLatBoundsLike,
  Map as Overlay,
  PaddingOptions,
} from 'maplibre-gl';
import { MapEngine } from './map-engine.ts';
import { HOW, type Edges, type View } from './program.ts';

declare const __MAP_SCRIPT__: string, __MAP_WASM__: string, __TILES_WORKER__: string;
const url = (path: string) => new URL(path, document.baseURI).href;
const differs = (a: number[], b: number[]) => a.some((v, i) => Math.abs(v - b[i]) > 1e-7);
type To = EaseToOptions & FlyToOptions;
type Said = Record<string, unknown>;
/** All its ways to move, the keyboard's and those of its padding too, end in these. */
interface Camera {
  easeTo(to: To, said?: Said): Camera;
  flyTo(to: To, said?: Said): Camera;
  jumpTo(to: To, said?: Said): Camera;
  stop(): Camera;
  cameraForBounds(bounds: LngLatBoundsLike, options?: CameraForBoundsOptions): To | undefined;
}

export function mountGround(map: Overlay, style: string, interactive = true, ready?: () => void) {
  const box = map.getCanvasContainer(),
    camera = (map as unknown as { _camera: Camera })._camera,
    own = {
      easeTo: camera.easeTo.bind(camera),
      flyTo: camera.flyTo.bind(camera),
      jumpTo: camera.jumpTo.bind(camera),
      stop: camera.stop.bind(camera),
      cameraForBounds: camera.cameraForBounds.bind(camera),
    },
    view = (): View => {
      const c = map.getCenter();
      return [c.lng, c.lat, map.getZoom(), map.getBearing(), map.getPitch()];
    },
    edges = (p: Partial<PaddingOptions> = map.getPadding()): Edges => [
      p.left ?? 0,
      p.top ?? 0,
      p.right ?? 0,
      p.bottom ?? 0,
    ];
  const tilted: ((on: boolean) => void)[] = [],
    failed: (() => void)[] = [];
  let mirrors = false, // (the overlay is being given the engine's camera)
    leads = false, // (the engine moves the map, and the overlay has not been told of the end)
    byHand = false,
    said: Said | undefined, // (what the app said with the movement)
    kept: Edges | undefined, // (what covered the edges before the camera went along with something)
    moved = false, // (the overlay has moved by itself since the last picture)
    drawn = false,
    input: Event | undefined;
  const engine = new MapEngine(box, {
    script: url(__MAP_SCRIPT__),
    wasm: url(__MAP_WASM__),
    worker: url(__TILES_WORKER__),
    view: view(),
    style,
    between: map.getCanvas(),
    input: interactive ? box : false,
    // (a box drawn with Shift is the overlay's, and a finger's TouchEvent says how many there are)
    takes: (e) => !(e instanceof MouseEvent && e.shiftKey && !(e instanceof WheelEvent)),
    onInput: (e) => void (input = e),
    onFingers([event, on]) {
      if (event === 'tilted') tilted.forEach((fn) => fn(!!on));
      if (event !== 'taken') return;
      if (!byHand) {
        end();
        // (the map moves before anybody hears of the hand: who asks then whether it does, leaves it to the hand)
        const { view: to, covered } = engine.look!;
        byHand = leads = true;
        mirror(to, covered);
      }
      if (!(input instanceof WheelEvent)) map.fire('dragstart', { originalEvent: input });
    },
    onFrame(goesOn) {
      const { view: to, covered } = engine.look!;
      if (interactive) {
        const rises = Math.abs(map.getCenterElevation() - engine.elevation) > 0.05;
        if (rises || differs(to, view()) || differs(covered, edges())) {
          leads = true;
          mirror(to, covered);
          map.redraw(); // (now: in its own next frame it would trail the ground)
        }
        // (at rest it may still settle on the land: that is one movement, too)
        if (!engine.moves && !(rises && goesOn)) {
          end();
          byHand = false;
        }
      }
      if (drawn !== engine.covered && (drawn = !drawn)) {
        ready?.();
        map.triggerRepaint();
      }
    },
    onFail(e) {
      console.error('The map engine cannot draw', e);
      end();
      failed.forEach((fn) => fn());
    },
  });
  /** One movement from the first finger to the last glide, at its end in every picture: the app hears one start and one end. */
  function mirror([lng, lat, zoom, bearing, pitch]: View, [left, top, right, bottom]: Edges, ends = false) {
    const to = { center: [lng, lat] as [number, number], zoom, bearing, pitch, padding: { left, top, right, bottom } },
      data = byHand ? { originalEvent: input } : said;
    mirrors = true;
    try {
      if (ends) own.jumpTo(to, data);
      else own.easeTo({ ...to, duration: 1e7, easing: () => 1, easeId: 'engine', essential: true }, data);
    } finally {
      mirrors = false;
    }
  }
  function end() {
    if (!leads) return;
    leads = false;
    own.stop();
    if (!kept) said = undefined; // (what comes next by itself is not that movement)
  }

  /** The engine goes there, and the overlay with it. - Returns: false while there is no engine */
  function go(to: To, how: number, seconds: number, data?: Said): boolean {
    const now = engine.look;
    if (!now) return false;
    leads ? end() : own.stop();
    [byHand, said, input] = [false, data, undefined];
    let { center } = to,
      [x, y] = to.offset ? (Array.isArray(to.offset) ? to.offset : [to.offset.x, to.offset.y]) : [0, 0];
    const [left, top, right, bottom] = kept ?? now.covered,
      covered = edges({ left, top, right, bottom, ...(to.padding as Partial<PaddingOptions>) });
    kept = undefined;
    if (to.around) {
      const { clientWidth: w, clientHeight: h } = map.getContainer(),
        [l, t, r, b] = covered,
        at = map.project(to.around);
      [center, x, y] = [to.around, at.x - (w + l - r) / 2, at.y - (h + t - b) / 2];
    }
    const at = center ? LngLat.convert(center) : undefined,
      { zoom = NaN, bearing = NaN, pitch = now.view[4] } = to;
    const takes = engine.travel(
      [at?.lng ?? NaN, at?.lat ?? NaN, zoom ?? NaN, bearing, pitch],
      covered,
      how,
      seconds,
      // (without a place it is the one in the middle)
      at ? [x, y] : [0, 0],
    );
    const there = engine.look!;
    leads = takes > 0;
    mirror(there.view, there.covered, !leads);
    moved = !leads;
    return true;
  }
  const sound = (to: To): To => (Number.isNaN(to.pitch) ? { ...to, pitch: 0 } : to);
  if (interactive) {
    camera.jumpTo = (to, data) => (go(to, HOW.atOnce, 0, data) || own.jumpTo(sound(to), data), camera);
    camera.easeTo = (to, data) => {
      const { duration = 500, animate = true } = to;
      go(to, HOW.glides, animate ? duration / 1000 : 0, data) || own.easeTo(sound(to), data);
      return camera;
    };
    camera.flyTo = (to, data) => {
      const most = to.duration ?? to.maxDuration,
        how = to.animate === false || most === 0 ? HOW.atOnce : most ? HOW.flies : HOW.suits;
      go(to, how, (most ?? 0) / 1000, data) || own.flyTo(sound(to), data);
      return camera;
    };
    camera.stop = () => {
      if (leads) engine.travel([NaN, NaN, NaN, NaN, engine.look?.view[4] ?? 0]);
      leads = false;
      own.stop();
      return camera;
    };
    camera.cameraForBounds = (bounds, options = {}) => {
      const now = engine.look;
      if (!now) return own.cameraForBounds(bounds, options);
      const b = LngLatBounds.convert(bounds),
        n = options.padding ?? 0,
        p: Partial<PaddingOptions> = typeof n === 'number' ? { left: n, top: n, right: n, bottom: n } : n,
        room = edges(p),
        covered = options.absolutePadding ? room : now.covered,
        free = (options.absolutePadding ? room : room.map((v, i) => v + covered[i])) as Edges,
        corners = [b.getNorthWest(), b.getNorthEast(), b.getSouthEast(), b.getSouthWest()].flatMap((c) => c.toArray()),
        to = engine.fit(corners, free, covered, options.maxZoom ?? map.getMaxZoom(), options.bearing ?? 0);
      if (!to) return undefined;
      const [left, top, right, bottom] = room;
      return {
        center: new LngLat(to[0], to[1]),
        zoom: to[2],
        bearing: to[3],
        ...(options.absolutePadding && { padding: { left, top, right, bottom } }),
      };
    };
  }
  // (both have the camera turn about the same height, or what stands on the land would swim over it)
  map.setCenterClampedToGround(false);
  map.setTransformCameraUpdate(() => ({ elevation: engine.elevation }));
  for (const type of ['touchstart', 'touchmove'] as const)
    box.addEventListener(type, (e) => void (input = e), { capture: true, passive: true });
  // It moves by itself while there is no engine, and where nobody can touch it.
  map.on('move', () => {
    if (mirrors) return;
    const now = engine.look,
      [to, covered] = [view(), edges()];
    if (now && !differs(to, now.view) && !differs(covered, now.covered)) return;
    if (interactive && now) return; // (the engine's own next frame puts it right)
    moved = true;
    engine.travel(to, covered);
  });
  map.on('render', () => {
    if (mirrors || !moved) return;
    moved = false;
    engine.draw(); // (in the same picture as what lies over it)
  });
  map.once('remove', () => engine.remove());
  return {
    engine,
    setTwoFingerTurn: (on: boolean) => engine.update('viewport', JSON.stringify([null, on])),
    /** Fingers laid the map flat, or tilted it. */
    onTilted: (fn: (on: boolean) => void) => void tilted.push(fn),
    /** The ground cannot be drawn, for now or on this device. */
    onFailed(fn: () => void) {
      failed.push(fn);
      if (engine.failed) fn();
    },
    /** The camera goes along with a place, seen in the middle of what `padding` leaves free. `data`: said with its movements. */
    follow(
      to: { center: [number, number]; zoom?: number; bearing?: number; padding: PaddingOptions; seconds: number },
      data?: Said,
    ) {
      const { center, zoom, bearing, padding, seconds } = to;
      if (!engine.look)
        return void own.easeTo({ center, zoom, padding, ...(bearing !== undefined && { bearing }) }, data);
      if (!byHand && said !== data) end();
      if (!byHand) said = data;
      kept ??= engine.look.covered;
      engine.follow({ at: center, zoom, bearing, covered: edges(padding), seconds });
    },
    /** No more. The picture stays where it is. */
    letGo() {
      if (!kept) return;
      engine.follow(null);
      engine.recentre(kept);
      kept = undefined;
    },
  };
}
