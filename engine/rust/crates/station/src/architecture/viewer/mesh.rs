//! Geometry is built in metres (east, north, height). Convert once at the GPU
//! boundary to (east, height, south). RGB bytes are sRGB. A compact vertex is
//! the 14-float GLES layout, the other adds UV, cut height and solid flag.
use super::*;
use std::collections::BTreeMap;

pub(super) fn p([x, y]: Point, z: f64) -> V {
    [x, y, z]
}
pub(super) fn xy(v: V) -> Point {
    [v[0], v[1]]
}
pub(super) fn up(mut v: V, z: f64) -> V {
    v[2] += z;
    v
}
pub(super) fn unit(a: Point) -> Point {
    add([0.; 2], a, 1. / len(a).max(1e-9))
}
pub(super) fn left([x, y]: Point) -> Point {
    [-y, x]
}
pub(super) fn tint(a: u32, b: u32, k: f64) -> u32 {
    [0, 8, 16]
        .into_iter()
        .map(|s| {
            let channel = |c: u32| ((c >> s) & 255u32) as f64;
            (mix(channel(a), channel(b), k).round().clamp(0., 255.) as u32) << s
        })
        .sum()
}
#[derive(Default)]
pub struct Mesh {
    pub compact: bool,
    pub pass: &'static str,
    pub centre: Point,
    pub group: String,
    pub levels: Point,
    pub mat: f64,
    pub aux: f64,
    pub alpha: Option<f64>,
    pub foot: Option<f64>,
    pub cut: Option<f64>,
    pub solid: bool,
    groups: BTreeMap<String, Vec<u8>>,
}
impl Mesh {
    pub fn new(compact: bool, centre: Point) -> Self {
        Self { compact, centre, ..Default::default() }
    }
    pub fn use_group(&mut self, name: &str) {
        let name = if self.compact && !self.pass.is_empty() && !matches!(name, "lines" | "shell" | "fill" | "main") {
            self.pass
        } else {
            name
        };
        self.group.clear();
        self.group.push_str(name);
        self.mat = 0.;
        self.aux = 0.;
        self.alpha = None;
        self.foot = None;
        self.cut = None;
        self.solid = false;
    }
    pub fn level(&mut self, l: f64) {
        self.levels = [l, l]
    }
    fn vertex(&mut self, [x, y, h]: V, [nx, ny, nz]: V, c: u32, uv: Point) {
        let alpha = self.alpha.unwrap_or(1.);
        let aux = self.foot.map_or(self.aux, |f| h - f);
        let rgb = |s: u32| ((c >> s) & 255) as f64 / 255.;
        let values = [
            x - self.centre[0],
            h,
            self.centre[1] - y,
            nx,
            nz,
            -ny,
            rgb(16),
            rgb(8),
            rgb(0),
            alpha,
            self.levels[0],
            self.levels[1],
            self.mat,
            aux,
            uv[0],
            uv[1],
            self.cut.unwrap_or(h),
            u8::from(self.solid) as f64,
        ];
        if !self.groups.contains_key(&self.group) {
            self.groups.insert(self.group.clone(), vec![]);
        }
        let data = self.groups.get_mut(&self.group).unwrap();
        for &v in &values[..if self.compact { 14 } else { 18 }] {
            data.extend_from_slice(&(v as f32).to_le_bytes())
        }
    }
    pub fn line(&mut self, a: V, b: V, c: u32) {
        self.wide_line(a, b, c, 0.)
    }
    /// - `wide`: metres
    pub fn wide_line(&mut self, a: V, b: V, c: u32, wide: f64) {
        self.vertex(a, [0., 0., 1.], c, [wide, 0.]);
        self.vertex(b, [0., 0., 1.], c, [0.; 2])
    }
    /// The upper edge of an upright face. Where that gets thinner than a line, this stands for both.
    /// - `high`: of the face, metres; below 0: it is seen from the right of the line only
    pub fn rim(&mut self, a: V, b: V, c: u32, high: f64, face: u32) {
        self.vertex(a, [0., 0., 1.], c, [0.; 2]);
        self.vertex(b, [0., 0., 1.], face, [high, 0.])
    }
    fn face(&mut self, [a, b, c]: [V; 3], col: u32, uv: [Point; 3]) {
        let n = normal(diff(b, a), diff(c, a));
        let l = norm(n);
        if l < 1e-7 {
            return;
        }
        let n = n.map(|v| v / l);
        for (v, u) in [a, b, c].into_iter().zip(uv) {
            self.vertex(v, n, col, u)
        }
    }
    pub fn tri(&mut self, a: V, b: V, c: V, col: u32) {
        self.face([a, b, c], col, [[-1.; 2]; 3])
    }
    pub fn panel(&mut self, [a, b, c, d]: [V; 4], col: u32, [u, v, w, t]: [Point; 4]) {
        self.face([a, b, c], col, [u, v, w]);
        self.face([a, c, d], col, [u, w, t]);
    }
    pub fn quad(&mut self, a: V, b: V, c: V, d: V, col: u32) {
        self.panel([a, b, c, d], col, [[0., 0.], [1., 0.], [1., 1.], [0., 1.]])
    }
    pub fn beam(&mut self, a: V, b: V, width: f64, height: f64, col: u32) {
        let side = p(left(unit(sub(xy(b), xy(a)))), 0.);
        let r = width / 2.;
        self.block([plus(a, side, -r), plus(b, side, -r), plus(b, side, r), plus(a, side, r)], height, col);
    }
    pub fn block(&mut self, q: [V; 4], height: f64, col: u32) {
        let t = q.map(|v| up(v, height));
        self.quad(t[0], t[1], t[2], t[3], col);
        if height == 0. {
            return;
        }
        self.quad(q[3], q[2], q[1], q[0], col);
        for i in 0..4 {
            let j = (i + 1) % 4;
            self.quad(q[i], q[j], t[j], t[i], col)
        }
    }
    /// A box that stands on `at`, by its sizes to the east, to the north and up.
    pub fn crate_at(&mut self, at: V, [w, d, h]: V, col: u32) {
        let q = [[-1., -1.], [1., -1.], [1., 1.], [-1., 1.]];
        self.block(q.map(|[x, y]| plus(at, [x * w, y * d, 0.], 0.5)), h, col)
    }
    pub fn cylinder(&mut self, at: V, r: f64, h: f64, col: u32) {
        let q = |i: usize, z| {
            let (s, c) = (i as f64 * TAU / 20.).sin_cos();
            plus(at, [c * r, s * r, z], 1.)
        };
        for i in 0..20 {
            self.quad(q(i, 0.), q(i + 1, 0.), q(i + 1, h), q(i, h), col);
            self.tri(up(at, h), q(i, h), q(i + 1, h), col)
        }
    }
    /// A face with a normal at each corner. `round` is the height in the scene of one metre that looks round.
    fn smooth(&mut self, q: [(V, V); 4], round: f64, col: u32) {
        for i in [0, 1, 2, 0, 2, 3] {
            let ([x, y, z], n) = q[i];
            self.vertex([x, y, z * round], n, col, [0.; 2])
        }
    }
    pub fn ball(&mut self, at: V, r: f64, round: f64, col: u32) {
        let at = [at[0], at[1], at[2] / round];
        let q = |i: usize, j: usize| {
            let ((sa, ca), (sb, cb)) = ((i as f64 * TAU / 12.).sin_cos(), (j as f64 * PI / 8.).sin_cos());
            let n = [ca * sb, sa * sb, cb];
            (plus(at, n, r), n)
        };
        for i in 0..12 {
            for j in 0..8 {
                self.smooth([q(i, j), q(i, j + 1), q(i + 1, j + 1), q(i + 1, j)], round, col)
            }
        }
    }
    /// A round tube along a line. Two pieces share the ring at their joint, which lies in the plane between them.
    pub fn tube(&mut self, line: &[V], r: f64, round: f64, col: u32) {
        // Points closer together than the tube is thick would fold it.
        let far = |a: V, b: V| norm(diff(a, b)) > r * 1.5;
        let mut all = line.iter().map(|&[x, y, z]| [x, y, z / round]);
        let Some(mut line) = all.next().map(|a| vec![a]) else { return };
        let last = all.clone().next_back().unwrap_or(line[0]);
        for q in all {
            if far(q, line[line.len() - 1]) && far(q, last) {
                line.push(q)
            }
        }
        if norm(diff(last, line[line.len() - 1])) > 0.01 {
            line.push(last)
        }
        let dir: Vec<V> = line
            .windows(2)
            .map(|v| {
                let d = diff(v[1], v[0]);
                d.map(|x| x / norm(d))
            })
            .collect();
        let Some(&first) = dir.first() else { return };
        let side = if first[0].hypot(first[1]) > 1e-3 { p(left(unit(xy(first))), 0.) } else { [1., 0., 0.] };
        let over = normal(first, side);
        let mut spokes: [V; 8] = std::array::from_fn(|i| {
            let (s, c) = (i as f64 * TAU / 8.).sin_cos();
            std::array::from_fn(|k| side[k] * c + over[k] * s)
        });
        let mut ring = spokes.map(|n| (plus(line[0], n, r), n));
        for (i, &d) in dir.iter().enumerate() {
            let at = line[i + 1];
            let next = dir.get(i + 1).copied().unwrap_or(d);
            let plane = plus(d, next, 1.);
            let into = scalar(d, plane);
            // On the inside of a tight bend the rings must not pass each other.
            let reach = |j: usize| line.get(j + 1).map_or(f64::INFINITY, |&b| norm(diff(b, line[j])) * 0.45);
            let most = (reach(i).min(reach(i + 1)) / r).min(2.);
            let end = spokes.map(|n| {
                // A hairpin has no such plane. Its ring stays square to the first piece.
                let k = if into > 0.3 { (-scalar(n, plane) / into).clamp(-most, most) } else { 0. };
                plus(plus(at, n, r), d, k * r)
            });
            let turned = end.map(|q| {
                let v = diff(q, at);
                let v = plus(v, next, -scalar(v, next));
                v.map(|x| x / norm(v).max(1e-9))
            });
            for a in 0..8 {
                let b = (a + 1) % 8;
                self.smooth([ring[a], ring[b], (end[b], spokes[b]), (end[a], spokes[a])], round, col)
            }
            spokes = turned;
            ring = std::array::from_fn(|a| (end[a], spokes[a]))
        }
    }
    /// A flat band along a line, joined at its corners.
    pub fn ribbon(&mut self, line: &[V], width: f64, lift: f64, col: u32) {
        let mut line = line.to_vec();
        line.dedup_by(|a, b| len(sub(xy(*a), xy(*b))) < 1e-4);
        let n = line.len();
        if n < 2 {
            return;
        }
        let side = |i: usize| left(unit(sub(xy(line[i + 1]), xy(line[i]))));
        let edge = |i: usize| {
            let (a, b) = (side(i.saturating_sub(1).min(n - 2)), side(i.min(n - 2)));
            let half = add(a, b, 1.);
            let out = add([0.; 2], half, (width / dot(half, half).max(0.5)).min(width));
            [-1., 1.].map(|s| up(p(add(xy(line[i]), out, s), line[i][2]), lift))
        };
        for i in 0..n - 1 {
            let ([a, b], [c, d]) = (edge(i), edge(i + 1));
            self.quad(a, c, d, b, col)
        }
    }
    pub fn count(&self, name: &str) -> usize {
        self.groups.get(name).map_or(0, |b| b.len() / if self.compact { 56 } else { 72 })
    }
    pub(super) fn surface(&mut self, face: &Face, h: f64, down: bool, col: u32) {
        for t in face.triangles.as_chunks::<6>().0 {
            let pt = |i| [t[i], t[i + 1], h];
            let q = if down { [pt(0), pt(4), pt(2)] } else { [pt(0), pt(2), pt(4)] };
            self.face(q, col, q.map(|v| [(v[0] - self.centre[0]) / 2.4, (self.centre[1] - v[1]) / 2.4]));
        }
    }
    /// What there is by its names: whole corners of 18 numbers (`vertex`).
    pub fn parts(self) -> impl Iterator<Item = (String, Vec<u8>)> {
        self.groups.into_iter()
    }
    pub fn finish(self, mut info: Value) -> Vec<u8> {
        let stride = if self.compact { 56 } else { 72 };
        info["groups"] = json!(self
            .groups
            .iter()
            .map(|(name, bytes)| json!({"name":name,"count":bytes.len()/stride}))
            .collect::<Vec<_>>());
        let mut out = packet(info, &[]);
        out.reserve(self.groups.values().map(Vec::len).sum());
        for data in self.groups.into_values() {
            out.extend(data)
        }
        out
    }
}
