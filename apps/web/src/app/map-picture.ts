// Keeps a picture of the map where the app opens, shown by src/inline/map-picture.ts at the next start, and takes that one away
// once the map is drawn (docs/map-performance.md)
import { engine, map } from './map.ts';
import { defineKey } from '../store.ts';
import { MAP_PICTURE } from '../storage-names.ts';
import { readPicture, type MapPicture } from '../map-picture-format.ts';
import { distM } from '../geo.ts';
import { placesForgotten } from '../place-kept.ts';

const SCALE = 1.5,
  MAX_PX = 1e6,
  MAX_CHARS = 5e5,
  QUALITY = 0.72,
  SAME_M = 40,
  FRESH_MS = 7 * 864e5,
  GIVE_UP_MS = 12000;
type Kept = MapPicture & { taken?: number };
const KEY = defineKey<Kept | null>(MAP_PICTURE, {
  parse: (raw) => readPicture(raw) ?? undefined,
  serialize: (p) => p && JSON.stringify(p),
  default: () => null,
});
/** (once the last place is forgotten, no picture tells of it: the map may still be there) */
const atStart = placesForgotten(),
  isForgotten = () => placesForgotten() !== atStart;
const plain = () => map.getPitch() === 0 && map.getBearing() === 0;
const groundDrawn = () => engine.covered;
/** The picture of the start, now in the map: it moves with it, under the markers, until the map, once `styled`, has drawn itself. */
export function followPicture(styled: () => boolean): void {
  const img = document.getElementById('mapPicture') as HTMLImageElement | null,
    pic = img && KEY.get();
  if (!img || !pic) return void img?.remove();
  const since = performance.now(),
    { centre, zoom, w, h } = pic;
  const end = (fade: boolean) => {
    map.off('render', place);
    clearTimeout(timer);
    if (!fade || !img.animate) return img.remove();
    img.animate({ opacity: [1, 0] }, { duration: 150, fill: 'forwards' }).onfinish = () => img.remove();
  };
  let now = '';
  const place = () => {
    const at = map.project(centre),
      scale = 2 ** (map.getZoom() - zoom);
    if (!plain() || Math.abs(map.getZoom() - zoom) > 1) return end(false);
    const to = `translate(${Math.round(at.x - w / 2)}px,${Math.round(at.y - h / 2)}px) scale(${scale})`;
    if (to !== now) img.style.transform = now = to;
    if (styled() && groundDrawn() && map.isStyleLoaded() && map.areTilesLoaded()) end(true);
  };
  const timer = setTimeout(() => end(true), GIVE_UP_MS - Math.min(since, GIVE_UP_MS / 2));
  map.getCanvas().after(img);
  map.on('render', place);
}
/** At the first map drawn, before the vehicles and places are: a picture of it, unless the one kept is as good. */
export async function keepPicture(theme: string, view: string): Promise<void> {
  const box = map.getContainer(),
    [w, h] = [box.clientWidth, box.clientHeight],
    zoom = map.getZoom();
  if (isForgotten() || !plain() || !w || !h || document.body.classList.contains('journey-mode') || !groundDrawn())
    return;
  if (w < 700 && document.querySelector<HTMLElement>('.search-wrap')?.dataset.detent !== 'mid') return; // the home sheet moved already: the map opens with it half up
  const centre = map.unproject([w / 2, h / 2]).toArray() as LngLat,
    open = map.project(map.getCenter()),
    old = KEY.get();
  if (
    old &&
    old.theme === theme &&
    old.view === view &&
    old.w === w &&
    old.h === h &&
    old.zoom === zoom &&
    distM(old.centre, centre) < SAME_M &&
    Date.now() - (old.taken ?? 0) < FRESH_MS
  )
    return;
  const scale = Math.min(SCALE, Math.sqrt(MAX_PX / (w * h))),
    out = Object.assign(document.createElement('canvas'), {
      width: Math.round(w * scale),
      height: Math.round(h * scale),
    });
  const ctx = out.getContext('2d')!;
  engine.copy(ctx, () => {
    map.redraw(); // (its canvas is empty again after each frame)
    ctx.drawImage(map.getCanvas(), 0, 0, out.width, out.height);
  });
  const as = (type: string) => new Promise<Blob | null>((done) => out.toBlob(done, type, QUALITY));
  let blob = await as('image/webp');
  if (blob?.type !== 'image/webp') blob = await as('image/jpeg'); // Safari writes no WebP
  if (!blob) return;
  const image = await new Promise<string>((done, no) => {
    const r = new FileReader();
    Object.assign(r, { onload: () => done(r.result as string), onerror: () => no(r.error) }).readAsDataURL(blob);
  });
  if (isForgotten() || image.length > MAX_CHARS) return; // the browser gives all the app keeps some 5 MB
  KEY.set({ centre, at: [open.x, open.y], zoom, w, h, theme, view, image, taken: Date.now() });
}
