// Partition the live progress bar into minimum-width touch targets (pure, tested offline).
export const TARGET = 44;
export interface BarSpan { kind: 'ride' | 'gap'; x0: number; x1: number }
export interface BarTarget { lo: number; hi: number; kind: 'ride' | 'gap'; parts: number[] }

export function barTargets(spans: readonly BarSpan[], W: number, min = TARGET): BarTarget[] {
  if (!spans.length) return [];
  const t: BarTarget[] = spans.map((s, i) => ({ lo: s.x0, hi: s.x1, kind: s.kind, parts: [i] }));
  t[0].lo = 0;
  t[t.length - 1].hi = W;
  const w = (x: BarTarget) => x.hi - x.lo;
  const dissolve = (i: number) => {
    const g = t[i], a = t[i - 1], b = t[i + 1];
    if (a && b) a.hi = b.lo = (g.lo + g.hi) / 2;
    else if (a) a.hi = g.hi;
    else if (b) b.lo = g.lo;
    t.splice(i, 1);
  };
  for (;;) {
    const gi = t.length > 1 ? t.findIndex((x) => x.kind === 'gap' && w(x) < min) : -1;
    if (gi >= 0) {
      dissolve(gi);
      continue;
    }
    let ri = -1;
    t.forEach((x, i) => { if (x.kind === 'ride' && w(x) < min && (ri < 0 || w(x) < w(t[ri]))) ri = i; });
    if (ri < 0) break;
    const r = t[ri], before = t[ri - 1], after = t[ri + 1];
    const gap = [before, after].filter((x): x is BarTarget => !!x && x.kind === 'gap').sort((p, q) => w(q) - w(p))[0];
    if (gap) {
      const need = min - w(r);
      if (w(gap) - need < min) dissolve(t.indexOf(gap));
      else if (gap === before) {
        gap.hi -= need;
        r.lo -= need;
      } else {
        gap.lo += need;
        r.hi += need;
      }
      continue;
    }
    const other = [before, after].filter((x): x is BarTarget => !!x && x.kind === 'ride').sort((p, q) => w(p) - w(q))[0];
    if (!other) break;
    const [p, q] = other === before ? [before, r] : [r, after];
    p.hi = q.hi;
    p.parts.push(...q.parts);
    t.splice(t.indexOf(q), 1);
  }
  return t;
}
