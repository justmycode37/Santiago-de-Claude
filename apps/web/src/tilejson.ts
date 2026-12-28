import { mercX, mercY } from './geo.ts';
import { steadyFetch } from './steady-fetch.ts';
type Style = maplibregl.StyleSpecification;
type TileJson = Pick<
  maplibregl.VectorSourceSpecification,
  'tiles' | 'minzoom' | 'maxzoom' | 'bounds' | 'scheme' | 'attribution'
>;
const json = <T>(u: string): Promise<T> =>
  steadyFetch((signal) => fetch(u, { signal })).then((b) => JSON.parse(new TextDecoder().decode(b)) as T);
export const fetchStyleWithTiles = async (url: string): Promise<Style> => {
  const style = await json<Style>(url);
  await Promise.all(
    Object.values(style.sources).map(
      (src) =>
        src.type === 'vector' &&
        src.url &&
        json<TileJson>(src.url)
          .then((tj) => {
            if (!tj.tiles?.length) return;
            src.tiles = [tj.tiles[0].replace(/^https:\/\/vectortiles\d+\./, 'https://vectortiles.')];
            for (const k of ['minzoom', 'maxzoom', 'bounds', 'scheme', 'attribution'] as const)
              if (tj[k] != null) (src as Record<typeof k, unknown>)[k] = tj[k];
            delete src.url;
          })
          .catch(() => {}),
    ),
  );
  return style;
};
export function firstTiles(
  style: Style,
  center: LngLat,
  zoom: number,
  width: number,
  height: number,
  hidden: (id: string) => boolean = () => false,
): string[] {
  const urls: string[] = [],
    world = 512 * 2 ** zoom,
    cx = mercX(center[0]) * world,
    cy = mercY(center[1]) * world;
  const shown = new Set(
    style.layers
      .filter(
        (l) =>
          'source' in l &&
          l.layout?.visibility !== 'none' &&
          !hidden(l.id) &&
          zoom >= (l.minzoom ?? 0) &&
          zoom < (l.maxzoom ?? 24),
      )
      .map((l) => (l as { source: string }).source),
  );
  for (const [id, src] of Object.entries(style.sources)) {
    if (src.type !== 'vector' || !src.tiles?.length || !shown.has(id)) continue;
    const z = Math.max(src.minzoom ?? 0, Math.min(src.maxzoom ?? 22, Math.round(zoom))),
      n = 2 ** z,
      size = world / n;
    const col = (px: number) => Math.min(n - 1, Math.max(0, Math.floor(px / size)));
    for (let x = col(cx - width / 2); x <= col(cx + width / 2); x++)
      for (let y = col(cy - height / 2); y <= col(cy + height / 2); y++)
        urls.push(
          src.tiles[0]
            .replace('{z}', String(z))
            .replace('{x}', String(x))
            .replace('{y}', String(src.scheme === 'tms' ? n - 1 - y : y)),
        );
  }
  return urls;
}
export function styleFiles(
  style: Style,
  { from, to, pixelRatio, sprite }: { from: number; to: number; pixelRatio: number; sprite: boolean },
): string[] {
  const urls: string[] = [],
    stacks = new Set<string>();
  if (sprite && style.sprite)
    for (const s of [style.sprite].flat()) {
      const base = (typeof s === 'string' ? s : s.url) + (pixelRatio > 1 ? '@2x' : '');
      urls.push(`${base}.json`, `${base}.png`);
    }
  if (style.glyphs)
    for (const l of style.layers)
      if (l.type === 'symbol' && (l.minzoom ?? 0) <= to && (l.maxzoom ?? 24) > from)
        fontStacks(l.layout?.['text-font'], stacks);
  for (const stack of stacks) urls.push(style.glyphs!.replace('{fontstack}', stack).replace('{range}', '0-255'));
  return urls;
}
export const prefetch = (urls: string[]): Promise<unknown> =>
  Promise.all(
    urls.map((u) =>
      fetch(u)
        .then((r) => r.arrayBuffer())
        .catch(() => {}),
    ),
  );
function fontStacks(v: unknown, into: Set<string>): void {
  if (!Array.isArray(v)) return;
  if (v[0] === 'literal' && Array.isArray(v[1])) return fontStacks(v[1], into);
  if (v.length && v.every((x) => typeof x === 'string'))
    (!/^[a-z-]+$/.test(v[0] as string) || v.length === 1) && into.add(v.join(','));
  else for (const x of v) fontStacks(x, into);
}
