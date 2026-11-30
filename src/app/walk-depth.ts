// ---------- The journey's walk at its floors' heights, on the tilted map (docs/map-terrain.md) ----------
// Flat, the map draws a walk through a station as it always has: dashed where it goes under ground, shaded by depth
// (journey-map.ts). Tilted, the stretches that leave the street (an underpass, the platforms of an underground
// station, a footbridge, a deck) are drawn in 3D at the height of their floors, as the station's model has them, with
// the stairs and lifts between as slopes of the walk going down or up (sloped()). It is drawn over everything (it is the way to go),
// under ground in a deeper amber. journey-map.ts puts its flat way of showing them away meanwhile.
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { journey } from './state.ts';
import { s3Plan } from './station-walk.ts';
import { setDrawable } from './ghost-layer.ts';
import { KIND, MeshBuilder, sloped } from '../ghost-geometry.ts';

/** A floor's height (m over the street) where no station model gives it: a storey. */
const STOREY = 4.5;
/** The walk is drawn this far (m) over the floor it is on, so that it is not lost in it. */
const LIFT = 0.4;
/** The height (m over the station's street level) of a level (fractional on stairs), by the model's table of floors. */
function levelZ(level: number, model: StationModel | undefined): number {
  const table = model?.levels;
  if (!table || table.length < 2) return level * STOREY;
  const lo = Math.floor(level), hi = Math.ceil(level);
  const z = (id: number) => {
    const exact = table.find((l) => l.id === id);
    if (exact) return exact.z;
    // past the table's ends: a storey further for each level
    const first = table[0], last = table[table.length - 1];
    return id < first.id ? first.z - (first.id - id) * STOREY : last.z + (id - last.id) * STOREY;
  };
  return lo === hi ? z(lo) : z(lo) + (z(hi) - z(lo)) * (level - lo);
}

let lastKey = '';
let drawn = 0; // how many stretches are drawn (one drawable each)

function build() {
  const steps = journey.steps;
  const key = JSON.stringify(steps.map((st) => (st.type === 'walk' || st.type === 'change' ? [st.lines, st.walks?.map((w) => w.levels)] : null)));
  if (key === lastKey) return;
  lastKey = key;
  // each stretch off the street, with the street point either side of it (where it goes down or comes up), in metres
  // from where it leaves the street, at its floors' heights over the street there (the ground as the map draws it)
  const stretches: { origin: LngLat; pts: number[][]; under: boolean[] }[] = [];
  for (const st of steps) {
    if ((st.type !== 'walk' && st.type !== 'change') || !st.lines) continue;
    const plan = s3Plan(st), model = plan ? window.STATION3D?.[plan.key] : undefined;
    st.lines.forEach((l, k) => {
      const raw = st.walks?.[k]?.levels;
      if (!raw || !raw.some((v) => v)) return;
      const levels = l.map((_, i) => raw[i] ?? 0);
      for (let i = 0; i < l.length; i++) {
        if (!levels[i]) continue;
        const from = Math.max(0, i - 1);
        let to = i;
        while (to + 1 < l.length && levels[to + 1]) to++;
        to = Math.min(l.length - 1, to + 1);
        const origin = levels[from] ? l[to] : l[from];
        const anchor = maplibregl.MercatorCoordinate.fromLngLat(origin), s = anchor.meterInMercatorCoordinateUnits();
        const xy: number[][] = [], zs: number[] = [];
        for (let j = from; j <= to; j++) {
          const m = maplibregl.MercatorCoordinate.fromLngLat(l[j]);
          xy.push([(m.x - anchor.x) / s, -(m.y - anchor.y) / s]);
          zs.push(levelZ(levels[j], model) + LIFT);
        }
        // a change of level as a slope; a piece is under ground where it is below the street (by more than the lift)
        const lifts = (st.floors ?? []).filter((f) => f.connector === 'lift').map((f) => f.at);
        const at = (q: LngLat) => lifts.some((p) => Math.abs(p[0] - q[0]) < 1e-6 && Math.abs(p[1] - q[1]) < 1e-6);
        const pts = sloped(xy, zs, (j) => at(l[from + j]) || at(l[from + j - 1]));
        const under = pts.slice(1).map((q, k) => Math.min(q[2], pts[k][2]) < LIFT - 0.5);
        stretches.push({ origin, pts, under });
        i = to;
      }
    });
  }
  for (let i = stretches.length; i < drawn; i++) setDrawable('walk-depth:' + i, null);
  drawn = stretches.length;
  stretches.forEach(({ origin, pts, under }, i) => {
    // drawn over everything, also under ground (it is the way to go), there in a deeper colour: one line for each run
    // of pieces above or under ground
    const b = new MeshBuilder();
    for (let a = 0; a < under.length;) {
      let e = a;
      while (e + 1 < under.length && under[e + 1] === under[a]) e++;
      b.path(pts.slice(a, e + 2), false, under[a] ? KIND.walkUnder : KIND.walk, () => false);
      a = e + 1;
    }
    setDrawable('walk-depth:' + i, { origin, base: () => map.queryTerrainElevation(origin) ?? 0, zoomFade: () => 1, mesh: b.build() });
  });
}

/** What this part does when it starts (xray.ts). */
export function start() {
  // a new or changed journey (its walks are routed bit by bit)
  map.on('sourcedata', (e) => { if (e.sourceId === 'route' && e.sourceDataType === 'content') build(); });
  map.on('idle', build);
  build();
}
