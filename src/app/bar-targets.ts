// Where a tap on the progress bar under way lands (src/app/pill.ts): the bar is split into stretches a finger can hit
// on a moving tram, each at least TARGET px wide. A ride's stretch follows its vehicle. A walk, change or wait between
// rides is a stretch of its own (that step) only where it is that wide; a narrower one goes to the rides on either side,
// half each, so taps on the bar never alternate between two actions a few pixels apart. Rides still too narrow then
// (many rides on a narrow phone) share one stretch with the narrower ride beside them: a tap there is for the one of
// them that matters now (pill.ts). Pure, so it is tested by itself (tools/test_bar_targets.mts).

/** The least width of a stretch, CSS px. */
export const TARGET = 44;

/** A part of the bar as drawn: a ride, or what is between rides (and before the first, after the last). */
export interface BarSpan { kind: 'ride' | 'gap'; x0: number; x1: number }
/** A stretch of the bar, lo to hi px, and the parts it is for (indices of the spans): one gap, or one ride or more. */
export interface BarTarget { lo: number; hi: number; kind: 'ride' | 'gap'; parts: number[] }

/** The bar's stretches, left to right, from 0 to W (the bar's ends belong to its first and last parts). */
export function barTargets(spans: readonly BarSpan[], W: number, min = TARGET): BarTarget[] {
  if (!spans.length) return [];
  const t: BarTarget[] = spans.map((s, i) => ({ lo: s.x0, hi: s.x1, kind: s.kind, parts: [i] }));
  t[0].lo = 0;
  t[t.length - 1].hi = W;
  const w = (x: BarTarget) => x.hi - x.lo;
  // a gap's room to the parts beside it: half each, or all of it to the one at an end
  const dissolve = (i: number) => {
    const g = t[i], a = t[i - 1], b = t[i + 1];
    if (a && b) a.hi = b.lo = (g.lo + g.hi) / 2;
    else if (a) a.hi = g.hi;
    else if (b) b.lo = g.lo;
    t.splice(i, 1);
  };
  for (;;) {
    // (no rides at all: the one gap is the whole bar)
    const gi = t.length > 1 ? t.findIndex((x) => x.kind === 'gap' && w(x) < min) : -1;
    if (gi >= 0) { dissolve(gi); continue; }
    // the narrowest ride too narrow to hit
    let ri = -1;
    t.forEach((x, i) => { if (x.kind === 'ride' && w(x) < min && (ri < 0 || w(x) < w(t[ri]))) ri = i; });
    if (ri < 0) break;
    const r = t[ri], before = t[ri - 1], after = t[ri + 1];
    // room from a (wide) gap beside it, as long as the gap stays wide enough itself; else the gap goes
    const gap = [before, after].filter((x): x is BarTarget => !!x && x.kind === 'gap').sort((p, q) => w(q) - w(p))[0];
    if (gap) {
      const need = min - w(r);
      if (w(gap) - need < min) dissolve(t.indexOf(gap));
      else if (gap === before) { gap.hi -= need; r.lo -= need; }
      else { gap.lo += need; r.hi += need; }
      continue;
    }
    // only rides beside it: one stretch with the narrower of them (none: a single ride, the bar is all of it)
    const other = [before, after].filter((x): x is BarTarget => !!x && x.kind === 'ride').sort((p, q) => w(p) - w(q))[0];
    if (!other) break;
    const [p, q] = other === before ? [before, r] : [r, after];
    p.hi = q.hi;
    p.parts.push(...q.parts);
    t.splice(t.indexOf(q), 1);
  }
  return t;
}
