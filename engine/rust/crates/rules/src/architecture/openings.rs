use super::*;

// Clip at the floor's height, not its level number: a stair may cross several storeys.
fn clip(a: [f64; 3], b: [f64; 3], low: f64, high: f64, width: f64) -> Option<Hole> {
    let [x, y, z] = a;
    let [dx, dy, dz] = [b[0] - x, b[1] - y, b[2] - z];
    let (s, t) = if dz.abs() > 1e-6 {
        let (s, t) = ((low - z) / dz, (high - z) / dz);
        (s.min(t).max(0.), s.max(t).min(1.))
    } else if (low..=high).contains(&z) {
        (0., 1.)
    } else {
        return None;
    };
    (t > s).then_some([x + s * dx, y + s * dy, x + t * dx, y + t * dy, width])
}

pub(super) fn openings(plan: &Plan, low: f64, high: f64, floor: bool) -> Vec<Hole> {
    let mut holes = vec![];
    if !floor {
        for &[x, y, a, b] in &plan.lifts {
            if a < high && b > low {
                holes.push([x, y, x, y, 1.6])
            }
        }
    }
    for c in &plan.connectors {
        if c.hidden {
            continue;
        }
        // A ramp needs its side kerbs, so trim its floor opening more closely.
        let radius = c.width * 0.5
            + if !floor {
                0.6
            } else if c.ramp {
                0.12
            } else {
                0.35
            };
        for span in c.pts.windows(2) {
            let mut a = span[0];
            let mut b = span[1];
            if b[2] < a[2] {
                std::mem::swap(&mut a, &mut b)
            }
            if b[2] - a[2] < 0.05 {
                continue;
            }
            let Some([x, y, mut u, mut v, r]) = clip(a, b, low, high, radius) else { continue };
            if floor && b[2] <= high + 0.3 {
                let length = (u - x).hypot(v - y);
                if length <= r {
                    continue;
                }
                u -= (u - x) * r / length;
                v -= (v - y) * r / length;
            }
            holes.push([x, y, u, v, r]);
        }
    }
    holes
}

pub(super) struct Crossings(Vec<Hole>);

impl Crossings {
    pub(super) fn new(cuts: Vec<Hole>) -> Self {
        Self(cuts)
    }
    pub(super) fn of(plan: &Plan, lv: &Level, height: f64) -> Self {
        let mut cuts = vec![];
        let low = lv.z - 0.5;
        let high = lv.z + height;
        let at = |[x, y, _, z]: Node| [x, y, z];
        for &[i, j] in &plan.links {
            let (Some(&a), Some(&b)) = (plan.nodes.get(i), plan.nodes.get(j)) else { continue };
            let (u, v) = (a[2] - lv.id, b[2] - lv.id);
            if u.abs() <= 1.2 || v.abs() <= 1.2 || u * v <= 0. {
                cuts.extend(clip(at(a), at(b), low, high, 1.8))
            }
        }
        for p in plan.route.windows(2) {
            cuts.extend(clip(at(p[0]), at(p[1]), low, high, 2.2))
        }
        for c in &plan.connectors {
            let gap = (c.width + 0.8).max(1.8);
            for pts in c.pts.windows(2) {
                cuts.extend(clip(pts[0], pts[1], low, high, gap))
            }
        }
        Self(cuts)
    }
    pub(super) fn cut(&self, lines: &[Line]) -> Vec<Segment> {
        let mut out = Vec::new();
        for line in lines {
            self.line(line, &mut out)
        }
        out
    }

    pub(super) fn line(&self, line: &[Point], out: &mut Vec<Segment>) {
        let mut cuts: Vec<(f64, f64)> = vec![];
        for (s, edge) in line.windows(2).enumerate() {
            let (a, b) = (edge[0], edge[1]);
            let d = sub(b, a);
            let l = len(d);
            if l < 0.05 {
                continue;
            }
            cuts.clear();
            let [left, bottom, right, top] = bounds(edge);
            for &[ax, ay, bx, by, width] in &self.0 {
                if ax.min(bx) > right + 0.5
                    || ax.max(bx) < left - 0.5
                    || ay.min(by) > top + 0.5
                    || ay.max(by) < bottom - 0.5
                {
                    continue;
                }
                let p = sub([ax, ay], a);
                let q = sub([bx, by], a);
                let e = [bx - ax, by - ay];
                let den = cross(d, e);
                let m = len(e);
                if m < 1e-6 {
                    continue;
                }
                let sin = den.abs() / (l * m);
                if sin < 0.17 {
                    if cross(p, d).abs().min(cross(q, d).abs()) / l > 0.4 {
                        continue;
                    }
                    let t = dot(p, d) / (l * l);
                    let u = dot(q, d) / (l * l);
                    if t.max(u) >= -0.02 && t.min(u) <= 1.02 {
                        cuts.push((t.min(u) - 0.5 / l, t.max(u) + 0.5 / l))
                    }
                } else {
                    let t = cross(p, e) / den;
                    let u = cross(p, d) / den;
                    if t < -0.5 / l || t > 1. + 0.5 / l || !(-0.05..=1.05).contains(&u) {
                        continue;
                    }
                    let half = (0.5 * width / sin.max(0.35)).min(4.) / l;
                    cuts.push((t - half, t + half));
                }
            }
            cuts.sort_by(|a, b| a.0.total_cmp(&b.0));
            let mut t = 0f64;
            let mut append = |start: f64, end: f64, minimum: f64| {
                let width = (end - start) * l;
                if width > 0.05 && width >= minimum {
                    out.push([add(a, d, start), add(a, d, end)])
                }
            };
            for (i, &(from, to)) in cuts.iter().enumerate() {
                if t >= 1. {
                    break;
                }
                // Merge adjacent openings, avoiding free-standing wall stubs.
                append(
                    t,
                    from.min(1.),
                    if i > 0 {
                        1.2
                    } else if s == 0 {
                        1.
                    } else {
                        0.
                    },
                );
                t = t.max(to);
            }
            append(t, 1., if s + 2 == line.len() && !cuts.is_empty() { 1. } else { 0. });
        }
    }
}
