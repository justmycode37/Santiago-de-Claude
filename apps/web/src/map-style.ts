// Where the map opens, and how the photos come up over it.
import type { MapEngine } from './map-engine/map-engine.ts';
export const CH_BOUNDS: [LngLat, LngLat] = [
    [5.7, 45.6],
    [10.7, 48.0],
  ],
  FALLBACK: LngLat = [7.4474, 46.948],
  FALLBACK_ZOOM = 13,
  SAVED_ZOOM = 15;
const LOAD_MS = 20000,
  FADE_MS = 1300;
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
/** What was drawn stays over the map until all photos in sight are there, and then fades. `signal`: they are not wanted any more. */
export const revealPhotos = (map: MapEngine, draw: () => void, signal: AbortSignal) =>
  new Promise<void>((resolve, reject) => {
    const cover = Object.assign(document.createElement('canvas'), { className: 'satellite-cover' }),
      { width, height } = map.ground ?? cover;
    cover.setAttribute('aria-hidden', 'true');
    Object.assign(cover, { width, height });
    map.copy(cover.getContext('2d')!);
    map.ground?.after(cover);
    let fade: Animation | undefined;
    const end = (error?: Error) => {
      clearTimeout(timer);
      [offWhole, offStarts].forEach((off) => off());
      signal.removeEventListener('abort', cancel);
      if (fade) fade.oncancel = fade.onfinish = null;
      cover.remove();
      error ? reject(error) : resolve();
    };
    const cancel = () => end(),
      timer = setTimeout(() => end(new Error('The photos did not come in time')), LOAD_MS),
      offStarts = map.hear('starts', ({ hand }) => hand && fade?.finish());
    draw();
    const offWhole = map.once('whole', () => {
      clearTimeout(timer);
      if (map.failed) return end(new Error('The map cannot be drawn'));
      const isCalm = matchMedia('(prefers-reduced-motion: reduce)').matches;
      fade = cover.animate(
        { opacity: [1, 0] },
        { duration: isCalm ? 150 : FADE_MS, easing: 'cubic-bezier(.35,0,.35,1)', fill: 'forwards' },
      );
      fade.onfinish = fade.oncancel = cancel;
    });
    signal.addEventListener('abort', cancel, { once: true });
  });
