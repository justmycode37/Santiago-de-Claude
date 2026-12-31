//! One coach profile for solid and holographic station vehicles.
//! Detailed cars have recessed window bands, cabs and underframes. The
//! translucent pass uses the same shell with a drawing in texture space.
use super::{mesh::*, *};
const DD: &[Point] = &[
    [-1.28, 0.48],
    [-1.43, 0.84],
    [-1.45, 1.16],
    [-1.45, 1.92],
    [-1.45, 2.50],
    [-1.42, 3.26],
    [-1.39, 3.50],
    [-1.35, 3.73],
    [-1.14, 4.16],
    [-0.74, 4.47],
    [0.00, 4.58],
];
const SD: &[Point] = &[
    [-1.26, 0.48],
    [-1.41, 0.84],
    [-1.43, 1.20],
    [-1.43, 2.34],
    [-1.42, 2.54],
    [-1.40, 2.72],
    [-1.38, 2.86],
    [-1.34, 3.08],
    [-1.12, 3.56],
    [-0.70, 3.92],
    [0.00, 4.05],
];
const NARROW: &[Point] = &[
    [-1.16, 0.44],
    [-1.30, 0.78],
    [-1.33, 1.12],
    [-1.33, 2.22],
    [-1.32, 2.40],
    [-1.30, 2.54],
    [-1.28, 2.66],
    [-1.23, 2.88],
    [-1.02, 3.36],
    [-0.62, 3.69],
    [0.00, 3.80],
];
const LOCO: &[Point] = &[
    [-1.34, 0.52],
    [-1.47, 0.90],
    [-1.48, 1.35],
    [-1.48, 1.95],
    [-1.46, 2.12],
    [-1.42, 2.82],
    [-1.38, 3.02],
    [-1.32, 3.22],
    [-1.10, 3.64],
    [-0.68, 3.89],
    [0.00, 3.98],
];
const TRAM: &[Point] = &[[-1.15, 0.35], [-1.17, 2.95], [-1.02, 3.35], [-0.5, 3.5], [0., 3.52]];
const BUS: &[Point] = &[[-1.27, 0.3], [-1.28, 2.75], [-1.15, 3.05], [0., 3.12]];

#[derive(Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
pub struct Train {
    pub cars: Vec<Car>,
    pub side: Point,
    pub centre: Point,
    pub kind: String,
    pub narrow: bool,
    pub level: f64,
    pub floor: f64,
    pub depth: Option<f64>,
    pub stretch: Option<f64>,
    pub off_track: bool,
    pub compact: bool,
    pub dark: bool,
    pub targets: Vec<i32>,
    pub sectors: Vec<(Point, Point, bool)>,
    pub route: Option<i64>,
    pub heading: Option<f64>,
    /// All cars in one, with what is on their skins as faces of its own over them, in these colours: a vehicle's, and those of
    /// the cars that are the traveller's. The cut height is a metre over the foot of the vehicle.
    #[serde(skip)]
    pub drawn: Option<[u32; 2]>,
}
/// What is on a skin is light, and covers so much of what is under it.
const INK: u32 = 0xf5f5f7;
fn cover(kind: &str) -> f64 {
    match kind {
        "window" => 0.92,
        "faint" => 0.35,
        "door" => 0.18,
        "frame" | "yellow" | "red" => 0.75,
        _ => 1.,
    }
}
/// The frame of a door.
const FRAME: [[f64; 4]; 4] = [[0., 0., 0.04, 1.], [0.96, 0., 1., 1.], [0.04, 0., 0.96, 0.02], [0.04, 0.98, 0.96, 1.]];
/// The digit of a class as boxes in a square, from the left lower corner of each to its right upper one.
fn digit(n: &str) -> &'static [[f64; 4]] {
    match n {
        "1" => &[[0.42, 0., 0.62, 1.], [0.26, 0.72, 0.42, 0.88]],
        "2" => &[
            [0.2, 0., 0.8, 0.17],
            [0.2, 0.17, 0.4, 0.5],
            [0.2, 0.415, 0.8, 0.585],
            [0.6, 0.585, 0.8, 0.83],
            [0.2, 0.83, 0.8, 1.],
        ],
        _ => &[],
    }
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Car {
    pub a: Point,
    pub b: Point,
    pub nose_a: bool,
    pub nose_b: bool,
    pub idx: i32,
    pub coach: Option<Coach>,
}
#[derive(Deserialize)]
pub struct Coach {
    pub kind: String,
    #[serde(alias = "classes")]
    pub cls: Option<i32>,
    pub closed: bool,
    #[serde(default)]
    pub recommended: bool,
    #[serde(default)]
    pub declassed: bool,
}
#[derive(Serialize)]
pub struct Mark {
    pub kind: String,
    pub x0: f64,
    pub x1: f64,
    pub h0: f64,
    pub h1: f64,
}
fn marks(l: f64, half: &[Point], car: &Car, cls: i32) -> Vec<Mark> {
    let mut out = Vec::new();
    let per = half.windows(2).map(|v| len(sub(v[1], v[0]))).sum::<f64>() * 2.;
    let v = |h: f64| {
        let mut run = 0.;
        for ab in half.windows(2) {
            let d = len(sub(ab[1], ab[0]));
            if h <= ab[1][1] {
                return (run + d * ((h - ab[0][1]) / (ab[1][1] - ab[0][1])).clamp(0., 1.)) / per;
            }
            run += d;
        }
        0.5
    };
    let mut draw = |kind: &str, x0: f64, x1: f64, a: f64, b: f64| {
        if x1 > x0 && x0 >= 0. && x1 <= l {
            out.push(Mark { kind: kind.into(), x0: x0 / l, x1: x1 / l, h0: v(a), h1: v(b) })
        }
    };
    draw("frame", 0.3, l - 0.3, 0.62, 0.72);
    let doors = [if car.nose_a { 3.5 } else { 2. }, l - if car.nose_b { 4.9 } else { 3.4 }];
    if half == LOCO {
        for x in [0.4, l - 2.6] {
            draw("window", x, x + 2.2, 2.3, 3.2)
        }
        let mut x = 4.2;
        while x + 1.2 < l - 4.2 {
            draw("faint", x, x + 1.2, 2.2, 2.9);
            x += 2.2
        }
        draw("red", l / 2. - 1.6, l / 2. + 1.6, 1.4, 1.9);
    } else if half == TRAM || half == BUS || half == NARROW {
        let rail = half == NARROW;
        let top = if rail {
            2.45
        } else if half == TRAM {
            2.55
        } else {
            2.6
        };
        let doors = if rail {
            doors.to_vec()
        } else if half == BUS && l > 9. {
            vec![0.9, l / 2. - 0.6]
        } else {
            vec![l / 2. - 0.65]
        };
        let (mut x, w, step) = if rail { (0.6, 1.3, 1.75) } else { (0.5, 1.1, 1.55) };
        while x + w < l - 0.4 {
            if !doors.iter().any(|&d| x + w > d - 0.1 && x < d + 1.4) {
                draw("window", x, x + w, 1.15, top)
            }
            x += step;
        }
        for d in doors {
            draw("door", d, d + 1.3, if rail { 0.55 } else { 0.45 }, top)
        }
    } else {
        for x in doors {
            draw("door", x, x + 1.4, 0.75, 2.55)
        }
        let mut x = 4.4;
        while x + 1.5 < l - 4.2 {
            draw("window", x, x + 1.5, 1.3, 2.15);
            if half == DD {
                draw("window", x, x + 1.5, 2.65, 3.35)
            }
            x += 1.95;
        }
        if half == DD {
            draw("frame", 0.3, l - 0.3, 4.02, 4.1)
        }
        if cls == 1 || cls == 12 {
            draw("yellow", 0.3, if cls == 1 { l - 0.3 } else { l / 2. }, 3.5, 3.68)
        }
        if car.coach.as_ref().is_some_and(|c| c.kind == "restaurant") {
            draw("red", 0.3, l - 0.3, 2.86, 3.08)
        }
        if matches!(cls, 1 | 2 | 12) {
            for (x, n) in [(2.9, if cls == 2 { "2" } else { "1" }), (l - 2.9, if cls == 1 { "1" } else { "2" })] {
                draw(n, x - 0.6, x + 0.6, 2.72, 3.48)
            }
        }
    }
    out
}
impl Train {
    pub fn build(self) -> Option<Vec<u8>> {
        let (skins, foot, mesh) = self.mesh()?;
        Some(mesh.finish(json!({"skins": skins, "foot": foot})))
    }
    /// What is on the skins of its cars, the height of its foot, and its triangles.
    pub fn mesh(self) -> Option<(Vec<Value>, f64, Mesh)> {
        let mut m = Mesh::new(self.compact, self.centre);
        m.level(self.level);
        let stretch = self.stretch.unwrap_or(1.);
        let floor = self.floor * stretch;
        let rail = !matches!(self.kind.as_str(), "bus" | "tram");
        let z = if !rail {
            floor
        } else if self.off_track {
            floor - 0.38
        } else {
            floor - self.depth.unwrap_or(1.1).clamp(0.55, 1.5) * stretch + 0.18
        };
        let mut skins = vec![];
        let near = if self.off_track { 0.2 } else { 1.8 };
        let mut ends = vec![];
        m.use_group("train");
        m.mat = 7.;
        for &(a, b, focus) in &self.sectors {
            let u = unit(sub(b, a));
            let mut bar = |a, b, h, c| {
                let q = |p0, t| p(add(p0, self.side, t), floor + h);
                m.quad(q(a, near), q(b, near), q(b, near + 1.4), q(a, near + 1.4), c);
            };
            if focus {
                bar(a, b, 0.04, self.route.unwrap_or(0xd6293d) as u32)
            }
            for at in [a, b] {
                if !ends.iter().any(|&b| len(sub(at, b)) < 0.1) {
                    ends.push(at);
                    bar(add(at, u, -0.2), add(at, u, 0.2), 0.044, if self.dark { 0xe6e6e6 } else { 0x30343a })
                }
            }
        }
        for (i, car) in self.cars.iter().enumerate() {
            let d = sub(car.b, car.a);
            let l = len(d) - 0.4;
            if !(0.6..=500.).contains(&l) {
                continue;
            }
            let u = unit(d);
            let q = |x, y, h| p(add(add(car.a, u, x + 0.2), left(u), y), z + h);
            let c = car.coach.as_ref();
            let kind = c.map_or("", |c| c.kind.as_str());
            let half = match self.kind.as_str() {
                "tram" => TRAM,
                "bus" => BUS,
                _ if kind == "loco" => LOCO,
                _ if self.narrow => NARROW,
                _ if matches!(kind, "luggage" | "sleeper" | "restaurant") => SD,
                _ => DD,
            };
            let on = self.targets.contains(&car.idx);
            let cls = c.and_then(|c| c.cls).unwrap_or(0);
            let body = if on {
                0xffc566
            } else if c.is_some_and(|c| c.closed) {
                0x86858b
            } else if c.is_some_and(|c| c.recommended) {
                0x87cdb9
            } else if !self.targets.is_empty() {
                0xb6bcc4
            } else if half == LOCO {
                0xd53239
            } else {
                0xe2e5e9
            };
            let glass = if self.dark { 0x456888 } else { 0x284461 };
            let name = format!("car{i}");
            if self.compact {
                m.use_group("train")
            } else {
                m.use_group(if self.drawn.is_some() { "hull" } else { &name });
                m.cut = Some(z + 1.);
                if self.drawn.is_none() {
                    skins.push(json!({"name":name,"on":on,"marks":marks(l,half,car,cls)}));
                }
            }
            let profile: Vec<_> =
                half.iter().copied().chain(half.iter().rev().skip(1).map(|&[x, y]| [-x, y])).collect();
            let mut per = vec![0.];
            for ab in profile.windows(2) {
                per.push(per.last()? + len(sub(ab[1], ab[0])))
            }
            let total = *per.last()?;
            let n = profile.len();
            let nose = 3.4f64.min(l / 3.);
            let mut rings = vec![];
            let cab = |yes: bool| yes && (!self.compact || l >= 9.);
            if cab(car.nose_a) {
                rings.extend([(0., 0.84, 0.5), (nose * 0.32, 0.95, 0.8), (nose, 1., 1.)])
            } else {
                rings.push((0., 1., 1.))
            }
            if cab(car.nose_b) {
                rings.extend([(l - nose, 1., 1.), (l - nose * 0.32, 0.95, 0.8), (l, 0.84, 0.5)])
            } else {
                rings.push((l, 1., 1.))
            }
            let base = half[0][1];
            let at = |(x, w, h): (f64, f64, f64), k: usize| q(x, -profile[k][0] * w, base + (profile[k][1] - base) * h);
            let skin = self.drawn.map_or(0xffffff, |c| c[usize::from(on)]);
            let hull = m.group.clone();
            for pair in rings.windows(2) {
                let (a, b) = (pair[0], pair[1]);
                let main = a.1 == 1. && b.1 == 1.;
                for k in 0..n {
                    let j = (k + 1) % n;
                    let band = k.min((n - 1).saturating_sub(k + 1));
                    let (s, t, r, v) = (at(a, k), at(a, j), at(b, j), at(b, k));
                    if !self.compact {
                        let uv = |x, i: usize| if j == 0 { [-1.; 2] } else { [x / l, per[i] / total] };
                        m.panel([s, t, r, v], skin, [uv(a.0, k), uv(a.0, j), uv(b.0, j), uv(b.0, k)]);
                        if [0, 1, n - 2, n - 1, n / 2].contains(&k) {
                            m.group = "edges".into();
                            m.line(s, v, self.drawn.map_or(u32::from(on), |c| c[usize::from(on)]));
                            m.group.clone_from(&hull)
                        }
                        continue;
                    }
                    if main && j > 0 && (band == 2 && half != LOCO || band == 4 && half == DD) {
                        let inset = p(left(u), 0.);
                        let sign = if k < n / 2 { -1. } else { 1. };
                        // A continuous recessed bay behind the mullions. Shared
                        // jambs avoid four deep returns around every window.
                        let count = ((b.0 - a.0) / 2.6).floor().clamp(1., 9.) as usize;
                        let step = (b.0 - a.0) / count as f64;
                        let outer = [s, t, r, v];
                        let inner = outer.map(|v| plus(v, inset, 0.036 * sign));
                        for e in 0..4 {
                            let f = (e + 1) % 4;
                            m.quad(outer[e], outer[f], inner[f], inner[e], 0x505961)
                        }
                        let pane = |m: &mut Mesh, x0, x1, col| {
                            let axis = p(u, 0.);
                            m.quad(
                                plus(inner[0], axis, x0),
                                plus(inner[1], axis, x0),
                                plus(inner[1], axis, x1),
                                plus(inner[0], axis, x1),
                                col,
                            )
                        };
                        let edge = step * 0.11;
                        pane(&mut m, 0., edge, body);
                        for i in 0..count {
                            let x = i as f64 * step;
                            pane(&mut m, x + edge, x + step - edge, glass);
                            pane(&mut m, x + step - edge, (x + step + edge).min(b.0 - a.0), body);
                        }
                    } else if main && band == 6 && matches!(cls, 1 | 12) && !c.is_some_and(|c| c.declassed) {
                        let frac = if cls == 12 { 0.5 } else { 1. };
                        let end = plus(s, diff(v, s), frac);
                        let top = plus(t, diff(r, t), frac);
                        m.quad(s, t, top, end, 0xffd20e);
                        if frac < 1. {
                            m.quad(end, top, r, v, body)
                        }
                    } else {
                        let color = match band {
                            6 if kind == "restaurant" => 0xd92836,
                            0 => 0x475263,
                            7.. => 0x8a929d,
                            3 | 4 if !main || half == LOCO => glass,
                            _ => body,
                        };
                        m.quad(s, t, r, v, color)
                    }
                }
            }
            for (ring, dir, nose) in [(rings[0], -1., car.nose_a), (*rings.last()?, 1., car.nose_b)] {
                let mid = q(ring.0, 0., base + 1.2 * ring.2);
                for k in 0..n {
                    let (a, b) = (at(ring, k), at(ring, (k + 1) % n));
                    if dir < 0. {
                        m.tri(mid, b, a, body)
                    } else {
                        m.tri(mid, a, b, body)
                    }
                    if !self.compact {
                        m.group = "edges".into();
                        m.line(a, b, self.drawn.map_or(u32::from(on), |c| c[usize::from(on)]));
                        m.group.clone_from(&hull)
                    }
                }
                if self.compact && cab(nose) && c.is_some_and(|c| !c.closed) && matches!(kind, "coach" | "loco") {
                    let x = ring.0 + dir * 0.01;
                    m.mat = 7.;
                    for (y, h) in [(-0.78, 1.), (0.78, 1.), (0., 2.)] {
                        m.quad(
                            q(x, y - 0.13, h),
                            q(x, y + 0.13, h),
                            q(x, y + 0.13, h + 0.12),
                            q(x, y - 0.13, h + 0.12),
                            0xfff8e8,
                        )
                    }
                    m.mat = 0.;
                    m.quad(q(x, -0.88, 1.35), q(x, 0.88, 1.35), q(x, 0.84, 1.9), q(x, -0.84, 1.9), glass)
                }
            }
            if self.drawn.is_some() {
                // (each once on either side, cut where the car bends)
                m.group = "marks".into();
                m.solid = true;
                let height = |v: f64| {
                    let run = v * total;
                    let k = per.partition_point(|&p| p <= run).clamp(1, n - 1);
                    (k - 1, (run - per[k - 1]) / (per[k] - per[k - 1]).max(1e-9))
                };
                let spot = |x: f64, v: f64| {
                    let i = rings.partition_point(|r| r.0 <= x).clamp(1, rings.len() - 1);
                    let share = ((x - rings[i - 1].0) / (rings[i].0 - rings[i - 1].0).max(1e-9)).clamp(0., 1.);
                    let (k, up) = height(v);
                    let on = |r| {
                        let (a, b) = (at(rings[r], k), at(rings[r], k + 1));
                        plus(a, diff(b, a), up)
                    };
                    plus(on(i - 1), diff(on(i), on(i - 1)), share)
                };
                let lay = |m: &mut Mesh, [x0, x1]: Point, [v0, v1]: Point| {
                    let within = |cuts: &mut dyn Iterator<Item = f64>, a: f64, b: f64| {
                        let mut all = vec![a];
                        all.extend(cuts.filter(|c| *c > a + 1e-6 && *c < b - 1e-6));
                        all.push(b);
                        all
                    };
                    let xs = within(&mut rings.iter().map(|r| r.0), x0, x1);
                    let vs = within(&mut per.iter().map(|p| p / total), v0, v1);
                    for x in xs.windows(2) {
                        for v in vs.windows(2) {
                            let q = [spot(x[0], v[0]), spot(x[0], v[1]), spot(x[1], v[1]), spot(x[1], v[0])];
                            m.quad(q[0], q[1], q[2], q[3], INK)
                        }
                    }
                };
                for mark in marks(l, half, car, cls) {
                    m.alpha = Some(cover(&mark.kind));
                    let ([x0, x1], [a, b]) = ([mark.x0 * l, mark.x1 * l], [mark.h0, mark.h1]);
                    let boxes = digit(&mark.kind);
                    // (a digit is read from outside, so the one on the other side is turned round)
                    for box_ in boxes {
                        let up = |v: f64| a + (b - a) * v;
                        let side = |v: f64| x0 + (x1 - x0) * v;
                        lay(&mut m, [side(box_[0]), side(box_[2])], [up(box_[1]), up(box_[3])]);
                        lay(&mut m, [side(1. - box_[2]), side(1. - box_[0])], [1. - up(box_[3]), 1. - up(box_[1])]);
                    }
                    if boxes.is_empty() {
                        lay(&mut m, [x0, x1], [a, b]);
                        lay(&mut m, [x0, x1], [1. - b, 1. - a]);
                    }
                    if mark.kind == "door" {
                        m.alpha = Some(cover("frame"));
                        for box_ in FRAME {
                            let (x, v) = ([box_[0], box_[2]].map(|v| x0 + (x1 - x0) * v), [box_[1], box_[3]]);
                            let v = v.map(|v| a + (b - a) * v);
                            lay(&mut m, x, v);
                            lay(&mut m, x, [1. - v[1], 1. - v[0]]);
                        }
                    }
                }
                (m.alpha, m.solid) = (None, false);
            }
            if self.compact {
                if !self.off_track {
                    let gauge = if self.narrow { 0.5 } else { 0.72 };
                    m.beam(q(l * 0.25, 0., 0.12), q(l * 0.75, 0., 0.12), 1.65, 0.36, 0x434850);
                    for x in [l * 0.16, l * 0.84] {
                        m.beam(q(x - 1.5, 0., 0.2), q(x + 1.5, 0., 0.2), gauge * 2., 0.29, 0x292e37);
                        for y in [-gauge - 0.09, gauge + 0.09] {
                            for x in [x - 1., x + 1.] {
                                let wheel = |k: usize| {
                                    let a = k as f64 * TAU / 8.;
                                    q(x + a.cos() * 0.4, y, 0.4 + a.sin() * 0.4)
                                };
                                for k in 0..8 {
                                    m.tri(q(x, y, 0.4), wheel(k), wheel(k + 1), 0x59616a)
                                }
                            }
                        }
                    }
                }
                if half == LOCO {
                    m.beam(q(l * 0.35, 0., 3.85), q(l * 0.65, 0., 3.85), 1.1, 0.35, 0x454951)
                }
                if let Some(next) = self.cars.get(i + 1).filter(|n| !car.nose_b && !n.nose_a) {
                    m.beam(q(l, 0., 0.8), p(add(next.a, unit(sub(next.b, next.a)), 0.2), z + 0.8), 1.4, 2., 0x434950)
                }
            } else {
                m.use_group("ground");
                m.beam(q(-0.2, 0., 0.2), q(l + 0.2, 0., 0.2), 3.4, 0., 0xffffff);
            }
            if on {
                let (offset, width, h) = if self.compact {
                    (near + 0.12, 0.48, 0.048)
                } else {
                    m.use_group("zone");
                    (3., 1.7, 0.1)
                };
                let a = p(add(add(car.a, d, 0.08), self.side, offset), floor + h);
                let b = p(add(add(car.a, d, 0.92), self.side, offset), floor + h);
                let n = p(left(u), 0.);
                m.mat = 7.;
                let r = width / 2.;
                m.quad(plus(a, n, -r), plus(b, n, -r), plus(b, n, r), plus(a, n, r), 0xe8a317);
            }
        }
        if let (Some(h), Some(a), Some(b)) = (self.heading, self.cars.first(), self.cars.last()) {
            let k = dot(unit(sub(b.b, a.a)), [h.to_radians().sin(), h.to_radians().cos()]);
            if k.abs() >= 0.3 {
                let (end, d) = if k > 0. { (b.b, sub(b.b, b.a)) } else { (a.a, sub(a.a, a.b)) };
                let d = unit(d);
                m.use_group("arrows");
                for l in [2.5, 6.] {
                    let pt = |x, y| p(add(add(end, d, l + x * 2.5), left(d), y * 2.5), floor + 0.12);
                    m.quad(pt(0.75, 0.), pt(-0.45, 0.45), pt(-0.2, 0.), pt(-0.45, -0.45), 0xffffff)
                }
            }
        }
        Some((skins, z, m))
    }
}
