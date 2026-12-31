import type { Map as MapLibreMap, StyleSpecification } from 'maplibre-gl';
import type { Theme } from './theme.ts';
export const CH_BOUNDS: [LngLat, LngLat] = [
    [5.7, 45.6],
    [10.7, 48.0],
  ],
  FALLBACK: LngLat = [7.4474, 46.948],
  FALLBACK_ZOOM = 13,
  SAVED_ZOOM = 15;
declare const __MAP_OVERLAYS__: string;
// The overlay host gets only source metadata needed by custom layers.
export const STYLE_URL = typeof __MAP_OVERLAYS__ === 'string' ? __MAP_OVERLAYS__ : 'map-overlays.json';
export const SATELLITE_STYLE_URL = STYLE_URL;
export const STYLES: Record<Theme, maplibregl.StyleSpecification | null> = { light: null, dark: null };
export const cleanLocation = (v: unknown): LngLat | null =>
  Array.isArray(v) &&
  v.length === 2 &&
  v.every(Number.isFinite) &&
  v[0] >= CH_BOUNDS[0][0] &&
  v[0] <= CH_BOUNDS[1][0] &&
  v[1] >= CH_BOUNDS[0][1] &&
  v[1] <= CH_BOUNDS[1][1]
    ? (v as LngLat)
    : null;
export const renderSatellite = (
  map: MapLibreMap,
  load: () => Promise<StyleSpecification>,
  draw: () => void,
  signal: AbortSignal,
  ground?: {
    readonly covered: boolean;
    readonly top: HTMLElement;
    copy(ctx: CanvasRenderingContext2D, between: () => void): void;
  },
) =>
  new Promise<void>((resolve, reject) => {
    const cls = map.getContainer().classList,
      cover = Object.assign(document.createElement('canvas'), { className: 'satellite-cover' });
    cover.setAttribute('aria-hidden', 'true');
    let sources: string[] = [],
      done = false,
      resizing = false,
      fade: Animation | undefined;
    const timeout = setTimeout(() => finish(new Error('Satellite tiles timed out')), 20000),
      cancel = () => finish();
    const evs = [
      [
        'error',
        (e: { error: unknown; sourceId?: string }) =>
          e.sourceId && sources.includes(e.sourceId) && queueMicrotask(() => finish(e.error)),
      ],
      ['idle', ready],
      ['render', () => map.isMoving() && ready()],
      ['movestart', (e: { originalEvent?: unknown }) => e.originalEvent && fade?.finish()],
    ] as const;
    const bind = (on: boolean, list = evs.slice(0, 3)) =>
      list.forEach(([ev, fn]) => map[on ? 'on' : 'off'](ev, fn as never));
    const resize = (on: boolean) => (
      cls.toggle('satellite-margin', on), map.resize(undefined, false), (resizing = false)
    );
    function finish(error?: unknown) {
      if (done) return;
      done = true;
      clearTimeout(timeout);
      signal.removeEventListener('abort', cancel);
      bind(false, [...evs]);
      fade?.cancel();
      if (cls.contains('satellite-margin')) resize(false);
      cover.remove();
      (error ? reject : resolve)(error as never);
    }
    function ready() {
      if (
        done ||
        resizing ||
        (ground && !ground.covered) ||
        !map.loaded() ||
        !map.areTilesLoaded() ||
        !sources.every((id) => map.getSource(id) && map.isSourceLoaded(id))
      )
        return;
      if (cls.contains('satellite-margin'))
        return void ((resizing = true), queueMicrotask(() => !done && resize(false)));
      clearTimeout(timeout);
      bind(false);
      cls.remove('satellite-loading');
      cover.style.pointerEvents = 'none';
      const opts = {
        duration: matchMedia('(prefers-reduced-motion: reduce)').matches ? 150 : 1300,
        easing: 'cubic-bezier(.35,0,.35,1)',
        fill: 'forwards' as const,
      };
      fade = Object.assign(cover.animate({ opacity: [1, 0] }, opts), { onfinish: cancel, oncancel: cancel });
    }
    signal.addEventListener('abort', cancel, { once: true });
    load()
      .then((style) => {
        if (done) return;
        sources = Object.keys(style.sources).filter((id) => style.sources[id].type === 'raster');
        const canvas = map.getCanvas();
        Object.assign(cover, { width: canvas.width, height: canvas.height });
        map.redraw();
        const ctx = cover.getContext('2d')!,
          own = () => ctx.drawImage(canvas, 0, 0);
        ground ? ground.copy(ctx, own) : own();
        (ground?.top ?? canvas).after(cover);
        resize(true);
        bind(true, [...evs]);
        draw();
      })
      .catch(finish);
  });
