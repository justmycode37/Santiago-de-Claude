use super::{Reader, Writer};

const BEAM: usize = 0;
const ARCH: usize = 1;
const TRUSS: usize = 2;
const SUSPENSION: usize = 3;
const STAYED: usize = 4;
const CABLE_LOW: f64 = 1.5;
const DECK: f64 = 1.5;
const SINK: f64 = 6.;
type Pair = [f64; 2];
type Vertex = [f64; 4];

fn nodes(fixed: &[f64], every: f64, min: usize) -> Option<Vec<f64>> {
    if fixed.is_empty() {
        return Some(Vec::new());
    }
    let mut result = vec![fixed[0]];
    for span in fixed.windows(2) {
        let (a, b) = (span[0], span[1]);
        let count = (((b - a) / every).round() as usize).max(min);
        if count > 50000 - result.len() {
            return None;
        }
        for j in 1..=count {
            result.push(if j == count { b } else { a + (b - a) * j as f64 / count as f64 });
        }
    }
    Some(result)
}

fn arch_rise(span: f64, room: f64) -> Option<f64> {
    let r = (span / 2.).min(room);
    (span > 0. && r >= 2. && r >= span / 5.).then_some(r)
}
fn curve(c: f64, r: f64, k: usize) -> Vec<Pair> {
    let radius = (c * c / 4. + r * r) / (2. * r);
    let a = (c / 2.).atan2(radius - r);
    (0..=k)
        .map(|i| {
            if i == 0 {
                return [0., 0.];
            }
            if i == k {
                return [c, 0.];
            }
            let (s, b) = (-a + 2. * a * i as f64 / k as f64).sin_cos();
            [c / 2. + radius * s, r - radius + radius * b]
        })
        .collect()
}
fn towers(kind: usize, len: f64) -> Vec<f64> {
    match kind {
        SUSPENSION => vec![len / 5., 4. * len / 5.],
        STAYED if len < 150. => vec![len / 2.],
        STAYED => vec![len / 4., 3. * len / 4.],
        _ => vec![],
    }
}
fn tower_height(kind: usize, len: f64, places: &[f64]) -> f64 {
    let first = places[0];
    let last = places[places.len() - 1];
    if kind == SUSPENSION {
        return (last - first) / 8. + CABLE_LOW;
    }
    let reach = places.windows(2).map(|p| (p[1] - p[0]) / 2.).fold(first.max(len - last), f64::max);
    6_f64.max(0.4 * reach)
}
fn cable_z(s: f64, len: f64, a: f64, b: f64, top: f64) -> f64 {
    if s <= a {
        if a > 0. {
            top * (s.max(0.) / a).powi(2)
        } else {
            top
        }
    } else if s >= b {
        if len > b {
            top * ((len - s).max(0.) / (len - b)).powi(2)
        } else {
            top
        }
    } else {
        CABLE_LOW + (top - CABLE_LOW) * (2. * (s - a) / (b - a) - 1.).powi(2)
    }
}

struct Plan {
    kind: usize,
    flags: u32,
    half: f64,
    frame: [f64; 3],
    points: Vec<[f64; 3]>,
    supports: Vec<f64>,
    nodes: Vec<f64>,
    towers: Vec<f64>,
    marks: Vec<f64>,
    samples: Vec<f64>,
    truss: f64,
}
fn unit(x: f64, y: f64) -> Pair {
    let len = x.hypot(y);
    if len > 0. {
        [x / len, y / len]
    } else {
        [0.; 2]
    }
}
fn interval(xs: &[f64], s: f64) -> (usize, f64) {
    let i = xs.partition_point(|&v| v < s).clamp(1, xs.len() - 1) - 1;
    (i, ratio(xs[i], xs[i + 1], s))
}
fn ratio(a: f64, b: f64, s: f64) -> f64 {
    if b > a {
        ((s - a) / (b - a)).clamp(0., 1.)
    } else {
        0.
    }
}
fn sorted(values: &mut Vec<f64>) {
    values.sort_by(f64::total_cmp);
    values.dedup();
}
impl Plan {
    fn read(input: &mut Reader) -> Option<Self> {
        let kind = input.count(4)?;
        let flags = input.u32()?;
        let n = input.count(50000)?;
        let half = input.finite()? / 2.;
        let frame = input.doubles()?;
        let points: Vec<[f64; 3]> = (0..n).map(|_| input.doubles()).collect::<Option<_>>()?;
        let len = points.last()?[0];
        if n < 2 || len <= 0. || points[0][0] != 0. || points.windows(2).any(|p| p[0][0] > p[1][0]) {
            return None;
        }
        let truss = if flags & 1 != 0 { 5. } else { 4. };
        let towers = towers(kind, len);
        let supports = match kind {
            SUSPENSION | STAYED => vec![0., len],
            BEAM if len < 12. => vec![],
            _ => nodes(&[0., len], if kind == TRUSS { 40. } else { 20. }, if kind == BEAM { 2 } else { 1 })?,
        };
        let ns = match kind {
            SUSPENSION | STAYED => {
                let mut fixed = vec![0.];
                fixed.extend(&towers);
                fixed.push(len);
                nodes(&fixed, 10., 1)?
            }
            TRUSS => nodes(&supports, truss, 1)?,
            _ => supports.clone(),
        };
        let mut marks: Vec<_> = points.iter().map(|p| p[0]).collect();
        let mut samples = marks.clone();
        for p in ns.windows(2) {
            let s = (p[0] + p[1]) / 2.;
            let (i, _) = interval(&samples, s);
            if (samples[i] - s).abs() >= 0.5 && (samples[i + 1] - s).abs() >= 0.5 {
                marks.push(s);
            }
        }
        marks.sort_by(f64::total_cmp);
        samples.extend(&marks);
        samples.extend(&ns);
        if kind == ARCH {
            for p in supports.windows(2) {
                samples.push((p[0] + p[1]) / 2.);
            }
        }
        sorted(&mut samples);
        Some(Self { kind, flags, half, frame, points, supports, nodes: ns, towers, marks, samples, truss })
    }
    fn length(&self) -> f64 {
        self.points[self.points.len() - 1][0]
    }
    fn at(&self, s: f64) -> (usize, Pair) {
        let i = self.points.partition_point(|p| p[0] < s).clamp(1, self.points.len() - 1) - 1;
        let ([a, x, y], [b, u, v]) = (self.points[i], self.points[i + 1]);
        let t = ratio(a, b, s);
        (i, [x + (u - x) * t, y + (v - y) * t])
    }
    fn dir(&self, i: usize) -> Pair {
        let [_, x, y] = self.points[i];
        let [_, u, v] = self.points[i + 1];
        unit(u - x, v - y)
    }
    fn end(&self, k: usize) -> Pair {
        let last = self.points.len() - 1;
        let [_, x, y] = self.points[if k == 0 { 0 } else { last }];
        let [u, v] = self.dir(if k == 0 { 0 } else { last - 1 });
        let d = if k == 0 { -8. } else { 8. };
        [x + d * u, y + d * v]
    }
    fn offset(&self, i: usize, s: f64) -> Pair {
        let [u, v] = self.dir(i);
        let k = if self.points[i][0] == s {
            i
        } else if self.points[i + 1][0] == s {
            i + 1
        } else {
            0
        };
        if k > 0 && k + 1 < self.points.len() {
            let [a, b] = self.dir(k - 1);
            let [c, d] = self.dir(k);
            let (x, y) = (-b - d, a + c);
            let l = x.hypot(y);
            if l > 1e-9 {
                let t = self.half / (l * 0.5).max(-x * b + y * a);
                return [x * t, y * t];
            }
        }
        [-v * self.half, u * self.half]
    }
}

// Heights live in the renderers' current DEM caches. Send all the points
// needed for one bridge together, including the two possible landings.
pub(super) fn samples(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let plan = Plan::read(input)?;
    for &s in &plan.samples {
        let [x, y] = plan.at(s).1;
        for v in [s, x, y] {
            out.f64(v);
        }
    }
    for k in 0..2 {
        for v in plan.end(k) {
            out.f64(v);
        }
    }
    Some(())
}

struct Mesh {
    web: bool,
    frame: [f64; 3],
    faces: Vec<f32>,
    lines: Vec<f32>,
}
impl Mesh {
    fn quad(&mut self, a: Vertex, b: Vertex, c: Vertex, d: Vertex) {
        if self.faces.len() + self.lines.len() > self.limit() {
            return;
        }
        let [ox, oy, k] = self.frame;
        let [x, y, z] = std::array::from_fn(|i| c[i] - a[i]);
        let [u, v, w] = std::array::from_fn(|i| d[i] - b[i]);
        let n = [y * w - z * v, z * u - x * w, x * v - y * u];
        let len = n.iter().map(|v| v * v).sum::<f64>().sqrt();
        let normal = if len > 1e-12 { n.map(|v| (v / len) as f32) } else { [0., 0., 1.] };
        for p @ [x, y, z, _] in [a, b, c, a, c, d] {
            if self.web {
                self.faces.extend(p.map(|v| v as f32));
            } else {
                self.faces.extend([(ox + x * k) as f32, (oy + y * k) as f32, (z * k) as f32]);
                self.faces.extend(normal);
            }
        }
    }
    fn limit(&self) -> usize {
        if self.web {
            4_000_000
        } else {
            300_000
        }
    }
    fn line(&mut self, a: Vertex, b: Vertex) {
        if self.faces.len() + self.lines.len() > self.limit() {
            return;
        }
        let [ox, oy, k] = self.frame;
        for p @ [x, y, z, _] in [a, b] {
            if self.web {
                self.lines.extend(p.map(|v| v as f32));
            } else {
                self.lines.extend([(ox + x * k) as f32, (oy + y * k) as f32, (z * k) as f32]);
            }
        }
    }
    fn column(&mut self, [x, y]: Pair, [u, v]: Pair, [a, c]: Pair, top: f64, foot: f64, g: f64) {
        let p = |i: f64, j: f64, z| [x + u * a * i - v * c * j, y + v * a * i + u * c * j, z, g];
        for [i, j, l, m] in [[-1., -1., 1., -1.], [1., -1., 1., 1.], [1., 1., -1., 1.], [-1., 1., -1., -1.]] {
            self.quad(p(i, j, foot), p(l, m, foot), p(l, m, top), p(i, j, top));
        }
        self.quad(p(-1., -1., top), p(1., -1., top), p(1., 1., top), p(-1., 1., top));
    }
}
#[derive(Clone, Copy)]
struct Ring {
    at: Pair,
    offset: Pair,
    top: f64,
    bottom: f64,
    ground: f64,
}
impl Ring {
    fn corner(self, side: f64, top: bool) -> Vertex {
        [
            self.at[0] + self.offset[0] * side,
            self.at[1] + self.offset[1] * side,
            if top { self.top } else { self.bottom },
            self.ground,
        ]
    }
}

pub(super) fn mesh(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let plan = Plan::read(input)?;
    let mut mesh = Mesh { web: plan.flags & 8 != 0, frame: plan.frame, faces: vec![], lines: vec![] };
    let mut heights = Vec::with_capacity(plan.samples.len());
    for _ in &plan.samples {
        heights.push([input.finite()?, input.f64()?]);
    }
    let ends = [input.f64()?, input.f64()?];
    let at = |s: f64, k: usize| {
        let (i, t) = interval(&plan.samples, s);
        if t == 0. {
            heights[i][k]
        } else if t == 1. {
            heights[i + 1][k]
        } else {
            heights[i][k] + t * (heights[i + 1][k] - heights[i][k])
        }
    };
    let deck = |s| at(s, 0);
    let under = |s| deck(s) - DECK;
    let ground = |s| at(s, 1);
    let land = |s, z| {
        let g = ground(s);
        if g.is_finite() {
            g
        } else {
            z
        }
    };
    let mut rings = Vec::with_capacity(plan.marks.len() + 2);
    for &s in &plan.marks {
        let (i, p) = plan.at(s);
        let top = deck(s);
        rings.push(Ring { at: p, offset: plan.offset(i, s), top, bottom: top - DECK, ground: land(s, top) });
    }
    for (k, g) in ends.into_iter().enumerate() {
        if plan.flags & (2 << k) == 0 || !g.is_finite() {
            continue;
        }
        let end = rings[if k == 0 { 0 } else { rings.len() - 1 }];
        let next = Ring {
            at: plan.end(k),
            offset: end.offset,
            top: end.top.min(g) - 3.,
            bottom: end.bottom.min(g) - SINK,
            ground: g,
        };
        if k == 0 {
            rings.insert(0, next);
        } else {
            rings.push(next);
        }
    }
    for pair in rings.windows(2) {
        let (a, b) = (pair[0], pair[1]);
        let (l, r) = (1., -1.);
        mesh.quad(a.corner(l, true), a.corner(r, true), b.corner(r, true), b.corner(l, true));
        mesh.quad(a.corner(r, false), a.corner(l, false), b.corner(l, false), b.corner(r, false));
        mesh.quad(a.corner(l, false), a.corner(l, true), b.corner(l, true), b.corner(l, false));
        mesh.quad(a.corner(r, true), a.corner(r, false), b.corner(r, false), b.corner(r, true));
    }
    for (r, s) in [(*rings.first()?, -1.), (*rings.last()?, 1.)] {
        mesh.quad(r.corner(s, false), r.corner(s, true), r.corner(-s, true), r.corner(-s, false));
    }
    let supports = &plan.supports;
    let pier = |i| if i > 0 && i + 1 < supports.len() { 2. } else { 0. };
    let crown = |a, b| under(a).min(under(b)) - 1.5;
    let mut spring = vec![None; supports.len().saturating_sub(1)];
    if plan.kind == ARCH {
        for (i, span) in supports.windows(2).enumerate() {
            let (a, b) = (span[0], span[1]);
            let (ha, hb) = (pier(i), pier(i + 1));
            let (g, h, m) = (ground(a), ground(b), ground((a + b) / 2.));
            if !(g.is_finite() && h.is_finite() && m.is_finite()) {
                continue;
            }
            let floor = m.max(if ha > 0. { g } else { m }).max(if hb > 0. { h } else { m });
            if let Some(r) = arch_rise(b - a - ha - hb, crown(a, b) - floor) {
                let z = crown(a, b) - r;
                if (ha > 0. || g >= z - 1.) && (hb > 0. || h >= z - 1.) {
                    spring[i] = Some(z);
                }
            }
        }
    }
    let top = |i: usize| match (spring.get(i.wrapping_sub(1)), spring.get(i)) {
        (Some(Some(a)), Some(Some(b))) => a.max(*b),
        _ => under(supports[i]),
    };
    for i in 1..supports.len().saturating_sub(1) {
        let s = supports[i];
        let g = ground(s);
        let wall = spring[i - 1].is_some() || spring[i].is_some();
        if !g.is_finite() || !wall && deck(s) - g <= 4. {
            continue;
        }
        let (k, p) = plan.at(s);
        let dims = if wall { [2., plan.half] } else { [1.25, (plan.half - 0.5).max(0.5)] };
        mesh.column(p, plan.dir(k), dims, top(i), g - SINK, g);
    }
    for (j, &start) in spring.iter().enumerate() {
        let Some(z) = start else { continue };
        let (a, b) = (supports[j], supports[j + 1]);
        let (ha, hb) = (pier(j), pier(j + 1));
        let len = b - a;
        let [x, y] = plan.at(a).1;
        let [u, v] = plan.at(b).1;
        let [dx, dy] = unit(u - x, v - y);
        let mut low = vec![[0., top(j)], [ha, top(j)]];
        low.extend(curve(len - ha - hb, crown(a, b) - z, 8).into_iter().map(|[s, h]| [s + ha, h + z]));
        low.extend([[len - hb, top(j + 1)], [len, top(j + 1)]]);
        let vertex = |[s, h]: Pair, side: f64, high: bool| {
            [
                x + (u - x) * s / len - dy * plan.half * side,
                y + (v - y) * s / len + dx * plan.half * side,
                if high { under(a + s) } else { h },
                land(a + s, under(a + s)),
            ]
        };
        for (i, p) in low.windows(2).enumerate() {
            for side in [1., -1.] {
                let (l, r) = if side > 0. { (p[0], p[1]) } else { (p[1], p[0]) };
                mesh.quad(vertex(l, side, true), vertex(l, side, false), vertex(r, side, false), vertex(r, side, true));
            }
            if (2..10).contains(&i) {
                mesh.quad(
                    vertex(p[0], 1., false),
                    vertex(p[1], 1., false),
                    vertex(p[1], -1., false),
                    vertex(p[0], -1., false),
                );
            }
        }
    }
    let edge = |s, side: f64, h: f64| {
        let (i, [x, y]) = plan.at(s);
        let [u, v] = plan.dir(i);
        [x - v * plan.half * side, y + u * plan.half * side, deck(s) + h, land(s, deck(s))]
    };
    if !plan.towers.is_empty() {
        let len = plan.length();
        let high = tower_height(plan.kind, len, &plan.towers);
        for &s in &plan.towers {
            let (i, [x, y]) = plan.at(s);
            let [u, v] = plan.dir(i);
            let g = land(s, under(s));
            for side in [1., -1.] {
                let d = (plan.half + 0.75) * side;
                let foot = if g < under(s) { g - SINK } else { under(s) };
                mesh.column([x - v * d, y + u * d], [u, v], [0.75, 0.75], deck(s) + high + 0.5, foot, g);
            }
        }
        for side in [1., -1.] {
            for (i, &s) in plan.nodes.iter().enumerate() {
                if plan.kind == SUSPENSION {
                    let z = |s| cable_z(s, len, plan.towers[0], plan.towers[1], high);
                    let Some(&next) = plan.nodes.get(i + 1) else { break };
                    mesh.line(edge(s, side, z(s)), edge(next, side, z(next)));
                    if z(s) > 0.5 && !plan.towers.contains(&s) {
                        mesh.line(edge(s, side, 0.), edge(s, side, z(s)));
                    }
                } else if !plan.towers.contains(&s) {
                    let t = *plan.towers.iter().min_by(|a, b| (**a - s).abs().total_cmp(&(**b - s).abs()))?;
                    mesh.line(edge(t, side, high), edge(s, side, 0.));
                }
            }
        }
    }
    if plan.kind == TRUSS {
        let h = plan.truss;
        for span in supports.windows(2) {
            let (a, b) = (span[0], span[1]);
            let first = plan.nodes.partition_point(|&x| x < a);
            let end = plan.nodes.partition_point(|&x| x <= b);
            for side in [1., -1.] {
                for ns in plan.nodes[first..end].windows(2) {
                    let (s, t) = (ns[0], ns[1]);
                    let height = if s + t < a + b { h } else { 0. };
                    mesh.line(edge(s, side, 0.), edge(s, side, h));
                    mesh.line(edge(s, side, h), edge(t, side, h));
                    mesh.line(edge(s, side, height), edge(t, side, h - height));
                }
                mesh.line(edge(b, side, 0.), edge(b, side, h));
            }
        }
    }
    if mesh.faces.len() + mesh.lines.len() > mesh.limit() {
        return None;
    }
    out.u32(mesh.faces.len() as u32);
    out.u32(mesh.lines.len() as u32);
    for v in mesh.faces.into_iter().chain(mesh.lines) {
        if !v.is_finite() {
            return None;
        }
        out.f32(v);
    }
    Some(())
}

/// The surveyed Metal scene also knows individual supports, ramp lanes and
/// structural depth. Keep the measured posts and their order intact, filling
/// in missing surveys with the iOS span and depth rules.
pub(super) fn stand(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let kind = input.count(4)?;
    let flags = input.u32()?;
    let rail = flags & 1 != 0;
    let path = flags & 2 != 0;
    let measured = flags & 4 != 0;
    let mut above = flags & 8 != 0;
    let [len, wide, clearance, known, free_a, free_b] = input.doubles()?;
    let n = input.count(100000)?;
    let mut posts: Vec<_> = (0..n).map(|_| input.finite()).collect::<Option<_>>()?;
    if !measured && clearance > 3. {
        let count = if kind == ARCH && len >= 9. {
            let span = if rail {
                20.
            } else if wide > 9. && clearance > 20. && len > 90. {
                42.
            } else {
                (8. + clearance * 0.6).clamp(10., 24.)
            };
            if len < 34. {
                1
            } else {
                ((len / span).round() as usize).max(2)
            }
        } else if len >= 22. {
            let span = (14. + 0.7 * clearance).clamp(16., 45.);
            let span = match kind {
                SUSPENSION if path => f64::INFINITY,
                SUSPENSION => 140.,
                STAYED => 120.,
                TRUSS => 50.,
                _ if path => (span * 0.7).max(18.),
                _ => span,
            };
            (len / span).round() as usize
        } else {
            0
        };
        if count > 100000 {
            return None;
        }
        for i in 1..count {
            let at = if kind == ARCH { len / count as f64 * i as f64 } else { len * i as f64 / count as f64 };
            posts.push(at);
        }
    }
    let mut held = vec![0.];
    let mut keep = Vec::new();
    for (i, &p) in posts.iter().enumerate() {
        if flags & 16 != 0 && (p < free_a || p > free_b) {
            continue;
        }
        keep.push((i, p));
        if p > *held.last()? + 0.5 && p < len - 0.5 {
            held.push(p);
        }
    }
    held.push(len);
    let span = held.windows(2).map(|p| p[1] - p[0]).fold(0., f64::max);
    let (mut deep, mut middle, mut root) = (false, 0., 0.);
    if matches!(kind, BEAM | STAYED) && len >= 45. && wide >= 4.5 && clearance > 4. && span > 18. {
        let room = clearance * 0.4;
        middle = room.min(1.3_f64.max((if known > 0. { known } else { 3.2 }).min(span / 24.)));
        deep = middle >= 0.9;
        root = if kind != STAYED && span > 65. && clearance > 14. {
            room.min(middle.max(if known > 0. { known } else { 8_f64.min(span / 17.) }))
        } else {
            middle
        };
    } else if kind == TRUSS {
        middle = if known > 0. { known } else { (span.min(90.) / 9.).clamp(1.4, 7.) };
        above |= clearance < middle + 2.5;
    }
    out.u32(u32::from(deep) + 2 * u32::from(above));
    out.f64(middle);
    out.f64(root);
    out.u32(keep.len() as u32);
    for (i, p) in keep {
        out.u32(i as u32);
        out.f64(p);
    }
    out.u32(held.len() as u32);
    for v in held {
        out.f64(v);
    }
    Some(())
}

// Small shape queries used by parity tests. The renderer always builds
// whole bridges and never crosses the language boundary per span.
pub(super) fn shape(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let op = input.u32()?;
    let values = (0..input.0.len() / 8).map(|_| input.finite()).collect::<Option<Vec<f64>>>()?;
    match (op, &values[..]) {
        (0, [every, min, fixed @ ..]) => {
            for v in nodes(fixed, *every, *min as usize)? {
                out.f64(v);
            }
        }
        (1, [c, room]) => out.f64(arch_rise(*c, *room).unwrap_or(f64::NAN)),
        (2, [c, r, k]) if *k <= 50000. => {
            for [a, b] in curve(*c, *r, *k as usize) {
                out.f64(a);
                out.f64(b);
            }
        }
        (3, [kind, len]) => {
            for v in towers(*kind as usize, *len) {
                out.f64(v);
            }
        }
        (4, [kind, len, places @ ..]) if !places.is_empty() => out.f64(tower_height(*kind as usize, *len, places)),
        (5, [s, len, a, b, top]) => out.f64(cable_z(*s, *len, *a, *b, *top)),
        // How deep a way lies in a tunnel, so far along and under that ground (kante-tunnel). A height of 0 is not known.
        (6, [s, over, mouth_a, mouth_b, way_a, way_b, path @ ..]) if path.len() >= 2 && path.len() % 2 == 0 => {
            let known = |z: &f64| Some(*z).filter(|z| *z > 0.);
            let (along, ground) = path.split_at(path.len() / 2);
            let ends = kante_tunnel::Ends {
                mouths: [*mouth_a > 0., *mouth_b > 0.],
                ways: [known(way_a), known(way_b)],
                open: 0.,
            };
            let ground: Vec<_> = ground.iter().map(known).collect();
            let tunnel = kante_tunnel::Tunnel::new(along.to_vec(), &ground, ends);
            out.f64(tunnel.map_or(f64::NAN, |t| t.at(*s, known(over))));
        }
        _ => return None,
    }
    Some(())
}

// Candidate lists are kept next to the renderer's immutable decks. A hit can
// then be resolved without resending a scene or retaining global Rust state.
const CELL: f64 = 0.002;
type Cell = (i32, i32);
fn cell([x, y]: Pair) -> Cell {
    ((x / CELL).floor() as i32, (y / CELL).floor() as i32)
}
fn cover(
    points: &[[f64; 3]],
    id: usize,
    metres: f64,
    limit: f64,
    cells: &mut std::collections::BTreeMap<Cell, Vec<usize>>,
    budget: &mut usize,
) -> Option<()> {
    for pair in points.windows(2) {
        let ([x, y, _], [u, v, _]) = (pair[0], pair[1]);
        let dx = limit / (metres * y.abs().max(v.abs()).to_radians().cos()).max(1.);
        let dy = limit / metres;
        let (x0, y0) = cell([x.min(u) - dx, y.min(v) - dy]);
        let (x1, y1) = cell([x.max(u) + dx, y.max(v) + dy]);
        let n = (x1.abs_diff(x0) as usize).checked_add(1)?.checked_mul((y1.abs_diff(y0) as usize).checked_add(1)?)?;
        *budget = budget.checked_sub(n)?;
        for i in x0..=x1 {
            for j in y0..=y1 {
                let ids = cells.entry((i, j)).or_default();
                if ids.last() != Some(&id) {
                    ids.push(id);
                }
            }
        }
    }
    Some(())
}

pub(super) fn deck_index(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let mut cells = std::collections::BTreeMap::new();
    let mut budget = 4_000_000;
    for id in 0..input.count(100_000)? {
        let count = input.count(100_000)?;
        let mut pts = vec![[0.; 3]; count];
        for p in &mut pts {
            p[0] = input.finite()?;
        }
        for p in &mut pts {
            p[1] = input.finite()?;
        }
        cover(&pts, id, 111320., 8., &mut cells, &mut budget)?;
    }
    out.f64(CELL);
    out.u32(cells.len() as u32);
    for ((x, y), ids) in cells {
        out.i32(x);
        out.i32(y);
        out.u32(ids.len() as u32);
        for id in ids {
            out.u32(id as u32);
        }
    }
    Some(())
}

// MapLibre vector lines and measured survey lines have different vertices.
// Match a whole tile set in one pass, keeping file order for equal distances.
pub(super) fn survey(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let metres = input.finite()?;
    if metres <= 0. {
        return None;
    }
    let mut cells = std::collections::BTreeMap::new();
    let mut budget = 4_000_000;
    let mut survey = Vec::new();
    for id in 0..input.count(100_000)? {
        let rail = input.u32()?;
        let kind = input.count(5)?;
        let count = input.count(100_000)?;
        let pts: Vec<_> = (0..count).map(|_| input.doubles::<3>()).collect::<Option<_>>()?;
        cover(&pts, id, metres, 6., &mut cells, &mut budget)?;
        survey.push((rail, kind, pts));
    }
    for _ in 0..input.count(100_000)? {
        let rail = input.u32()?;
        let count = input.count(100_000)?;
        let path: Vec<_> = (0..count).map(|_| input.doubles::<3>()).collect::<Option<_>>()?;
        let mut hits = Vec::new();
        let mut kinds = Vec::new();
        let mut votes = [0usize; 6];
        for (i, &[x, y, s]) in path.iter().enumerate() {
            let Some(ids) = cells.get(&cell([x, y])) else { continue };
            let [x0, y0, _] = path[i.saturating_sub(1)];
            let [x1, y1, _] = path[(i + 1).min(count - 1)];
            let kx = metres * y.to_radians().cos();
            let (dx, dy) = ((x1 - x0) * kx, (y1 - y0) * metres);
            let len = dx.hypot(dy);
            let mut best = 6.;
            let mut hit = None;
            for &id in ids {
                let (is_rail, kind, line) = &survey[id];
                if rail != 2 && rail != *is_rail {
                    continue;
                }
                for p in line.windows(2) {
                    let ([a, b, h], [c, d, k]) = (p[0], p[1]);
                    let (ax, ay) = (a * kx - x * kx, b * metres - y * metres);
                    let (u, v) = (c * kx - a * kx, d * metres - b * metres);
                    let l2 = u * u + v * v;
                    if (u * dx + v * dy).abs() < 0.7 * l2.sqrt() * len {
                        continue;
                    }
                    let t = if l2 > 0. { (-(ax * u + ay * v) / l2).clamp(0., 1.) } else { 0. };
                    let distance = (ax + u * t).hypot(ay + v * t);
                    if distance < best {
                        best = distance;
                        hit = Some((h + (k - h) * t, *kind));
                    }
                }
            }
            if let Some((h, kind)) = hit {
                hits.push([s, h]);
                if kind != 0 {
                    if votes[kind] == 0 {
                        kinds.push(kind);
                    }
                    votes[kind] += 1;
                }
            }
        }
        if hits.is_empty() || hits.len() * 10 < count * 7 {
            out.i32(-1);
            continue;
        }
        let mut kind = 0;
        for k in kinds {
            if votes[k] * 2 >= count && votes[k] > votes[kind] {
                kind = k;
            }
        }
        out.i32(kind as i32);
        for [_, _, s] in path {
            out.f64(interpolate(&hits, s));
        }
    }
    Some(())
}
fn interpolate(points: &[Pair], s: f64) -> f64 {
    let k = points.partition_point(|p| p[0] < s);
    if k == 0 {
        return points[0][1];
    }
    if k == points.len() {
        return points[k - 1][1];
    }
    let ([a, h], [b, z]) = (points[k - 1], points[k]);
    h + (z - h) * ratio(a, b, s)
}

// Reconstruct the piecewise-linear upper envelope of the measured profile
// and ground clearance, retaining the crossing inside each interval.
pub(super) fn profile(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let n = input.count(100000)?;
    let m = input.count(401)?;
    if n < 2 || m < 2 {
        return None;
    }
    let mut deck = vec![[0.; 2]; n];
    for p in &mut deck {
        p[0] = input.finite()?;
    }
    for p in &mut deck {
        p[1] = input.finite()?;
    }
    let len = deck[n - 1][0];
    if len <= 0. || deck.windows(2).any(|p| p[0][0] > p[1][0]) {
        return None;
    }
    let mut floor = Vec::new();
    let mut shift = [0.; 2];
    let mut flags = 0;
    for i in 0..m {
        let g = input.f64()?;
        if !g.is_finite() {
            flags |= 4;
            continue;
        }
        floor.push([len * i as f64 / (m - 1) as f64, g + 0.5]);
        if i == 0 || i == m - 1 {
            let end = usize::from(i > 0);
            let gap = g - deck[end * (n - 1)][1];
            if gap.abs() <= 3. {
                shift[end] = gap;
                flags |= 1 << end;
            }
        }
    }
    for [s, h] in &mut deck {
        *h += shift[0] + (shift[1] - shift[0]) * (*s / len);
    }
    let mut all: Vec<_> = deck.iter().chain(&floor).map(|p| p[0]).collect();
    sorted(&mut all);
    let mut path = Vec::new();
    let mut prev: Option<[f64; 3]> = None;
    for s in all {
        let h = interpolate(&deck, s);
        let g = if floor.is_empty() { f64::NEG_INFINITY } else { interpolate(&floor, s) };
        if let Some([a, b, c]) = prev {
            if (b - c) * (h - g) < 0. {
                let t = (b - c) / (b - c + g - h);
                path.push([a + (s - a) * t, b + (h - b) * t]);
            }
        }
        path.push([s, h.max(g)]);
        prev = Some([s, h, g]);
    }
    out.u32(flags);
    out.u32(path.len() as u32);
    for p in &path {
        out.f64(p[0]);
    }
    for p in &path {
        out.f64(p[1]);
    }
    Some(())
}
