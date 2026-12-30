// The map of the pages: the engine draws the ground and has the fingers. Until the app's last layers are in Rust too, MapLibre draws
// those on a clear surface over it, from the engine's camera. That surface has no ground and takes no gestures.
import type { Map as Overlay } from 'maplibre-gl';
import { MapEngine } from './map-engine.ts';
import type { View } from './program.ts';

declare const __MAP_SCRIPT__: string, __MAP_WASM__: string, __TILES_WORKER__: string;
const url = (path: string) => new URL(path, document.baseURI).href;
/** Who listens to the overlay learns by it that the map's own rules moved it (map13-camera.ts). */
const LEADS = { lies: true, ground: true };
const differs = (a: View, b: View) => a.some((v, i) => Math.abs(v - b[i]) > 1e-7);

export function mountGround(map: Overlay, style: string, interactive = true, ready?: () => void) {
  const box = map.getCanvasContainer(),
    view = (): View => {
      const c = map.getCenter();
      return [c.lng, c.lat, map.getZoom(), map.getBearing(), map.getPitch()];
    };
  const tilted: ((on: boolean) => void)[] = [];
  let mirrors = false, // (the overlay is being given the engine's camera)
    leads = false, // (the engine moves the map, and the overlay has not been told of the end)
    moved = false, // (the app has moved the overlay since the last picture)
    rotate = true,
    covered = '',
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
      if (event === 'taken' && !(input instanceof WheelEvent)) map.fire('dragstart', { originalEvent: input });
    },
    onFrame(to, goesOn) {
      // (a flight of the app's takes the ground's height with it by itself, below, and would end here)
      const flies = !leads && map.isMoving(),
        rises = !flies && Math.abs(map.getCenterElevation() - engine.elevation) > 0.05;
      if (interactive && (differs(to, view()) || rises)) {
        const [lng, lat, zoom, bearing, pitch] = to;
        leads = mirrors = true;
        try {
          // One movement from the first finger to the last glide, at its end in every picture: the app hears one start and one end.
          map.easeTo(
            {
              center: [lng, lat],
              zoom,
              bearing,
              pitch,
              duration: 1e7,
              easing: () => 1,
              easeId: 'engine',
              essential: true,
            },
            { ...LEADS, originalEvent: input },
          );
          map.redraw(); // (now: in its own next frame it would trail the ground)
        } finally {
          mirrors = false;
        }
      }
      if (leads && !goesOn && !engine.held) {
        leads = false;
        map.stop();
      }
      if (drawn !== engine.covered && (drawn = !drawn)) {
        ready?.();
        map.triggerRepaint();
      }
    },
    onFail: (e) => console.error('The map engine failed to start', e),
  });
  function viewport() {
    const p = map.getPadding(),
      now = JSON.stringify([[p.left, p.top, p.right, p.bottom], rotate]);
    if (now !== covered) engine.update('viewport', (covered = now));
  }
  viewport();
  // (both have the camera turn about the same height, or what stands on the land would swim over it)
  map.setCenterClampedToGround(false);
  map.setTransformCameraUpdate(() => ({ elevation: engine.elevation }));
  for (const type of ['touchstart', 'touchmove'] as const)
    box.addEventListener(type, (e) => void (input = e), { capture: true, passive: true });
  map.on('move', (e: object) => {
    // (the overlay goes on with the movement it was given in frames of its own too)
    if (mirrors || (leads && 'ground' in e)) return;
    [leads, moved, input] = [false, true, undefined];
    viewport();
    engine.go(view());
  });
  map.on('render', () => {
    if (mirrors || !moved) return;
    moved = false;
    engine.draw(); // (in the same picture as what lies over it)
  });
  map.once('remove', () => engine.remove());
  return {
    engine,
    setTwoFingerTurn: (on: boolean) => ((rotate = on), viewport()),
    /** Fingers laid the map flat, or tilted it. */
    onTilted: (fn: (on: boolean) => void) => void tilted.push(fn),
  };
}
