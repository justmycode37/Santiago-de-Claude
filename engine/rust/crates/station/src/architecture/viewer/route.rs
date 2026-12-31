//! The way as drawn. From above it is a round line in a dark case with arrowheads,
//! at eye height a line on the floor.
use super::{mesh::*, way::*, *};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Line {
    pub route: Route,
    pub way: Option<Way>,
    #[serde(default)]
    pub doors: Vec<Door>,
    /// The step at hand.
    pub step: Option<usize>,
    /// Only that step, to lie over the whole way. Otherwise it is marked in the whole.
    #[serde(default)]
    pub only: bool,
    /// Metres that are behind one.
    #[serde(default)]
    pub done: f64,
    pub centre: Point,
    pub pov: bool,
    pub stretch: Option<f64>,
    #[serde(default)]
    pub compact: bool,
    pub colors: Colors,
}
#[derive(Deserialize)]
pub struct Colors {
    pub line: i64,
    pub case: i64,
    pub mark: i64,
    pub start: i64,
    pub end: i64,
    pub active: i64,
    pub rim: i64,
    #[serde(default)]
    pub done: i64,
}
/// The open door of a coach, and which end of the way it belongs to.
#[derive(Deserialize)]
pub struct Door {
    pub board: bool,
    pub spot: Point,
    pub inside: Point,
    pub z: f64,
}
const THICK: f64 = 0.5;
const THIN: f64 = 0.24;
const LIFT: f64 = 0.55;

struct Pen {
    m: Mesh,
    /// Heights in the scene for one metre, and the metres of a thing that must look round in it.
    stretch: f64,
    round: f64,
}
impl Pen {
    fn kind(&mut self, name: &str, mat: f64) {
        if !self.m.compact {
            self.m.use_group(name)
        }
        self.m.mat = mat
    }
    fn at(&self, r: &Row, up: f64) -> V {
        [r[0], r[1], r[3] * self.stretch + up * self.round]
    }
    fn case(&mut self, line: &[V], r: f64, c: u32) {
        self.kind("case", 8.);
        self.m.tube(line, r, self.round, c)
    }
    fn core(&mut self, name: &str, line: &[V], r: f64, c: u32) {
        self.kind(name, 9.);
        self.m.tube(line, r, self.round, c)
    }
    fn arrow(&mut self, at: V, u: Point, grade: f64, [tip, back, notch, half]: [f64; 4], c: u32) {
        self.kind("marks", 7.);
        let q = |x: f64, y: f64| {
            let xy = add(add(xy(at), u, x), left(u), y);
            p(xy, at[2] + grade * x)
        };
        self.m.tri(q(tip, 0.), q(back, half), q(notch, 0.), c);
        self.m.tri(q(tip, 0.), q(notch, 0.), q(back, -half), c)
    }
}

impl Line {
    pub fn build(self) -> Option<Vec<u8>> {
        Some(self.mesh()?.finish(json!({})))
    }
    pub fn mesh(self) -> Option<Mesh> {
        let mut m = Mesh::new(self.compact, self.centre);
        m.levels = [-10000., 10000.];
        if self.compact {
            m.use_group("way")
        }
        let stretch = if self.pov || self.compact { 1. } else { self.stretch.unwrap_or(STRETCH) };
        let round = if self.compact && !self.pov { 1. / STRETCH } else { 1. };
        let mut pen = Pen { m, stretch, round };
        if self.pov {
            self.floor(&mut pen)?
        } else {
            self.tubes(&mut pen)?
        }
        Some(pen.m)
    }

    fn doors<'a>(&'a self, pen: &'a Pen, up: f64) -> impl Iterator<Item = Vec<V>> + 'a {
        self.doors.iter().map(move |d| {
            let on = |[x, y]: Point, up| pen.at(&[x, y, 0., d.z, 0.], up);
            let end = if d.board { self.route.points.last() } else { self.route.points.first() };
            let mut line = vec![on(d.spot, up), on(d.inside, if self.pov { up } else { 1.3 })];
            if let Some(e) = end.map(|e| pen.at(e, up)).filter(|&e| norm(diff(e, line[0])) < 12.) {
                line.insert(0, e)
            }
            line
        })
    }

    fn tubes(&self, pen: &mut Pen) -> Option<()> {
        let c = &self.colors;
        let mut next = 4.5;
        let mut run = 0.;
        let mut before: Option<f64> = None;
        for (i, s) in self.route.steps.iter().enumerate().filter(|(_, s)| s.to > s.from) {
            let at = self.step == Some(i);
            if self.only && !at {
                continue;
            }
            let rows = self.route.piece(self.way.as_ref(), s)?;
            let line: Vec<V> = rows.iter().map(|r| pen.at(r, LIFT)).collect();
            let thin = !s.walk() && s.kind != "elevator";
            let r = if thin { THIN } else { THICK } * if at { 1.25 } else { 1. };
            let around = if at { 1.6 } else { 1.55 };
            let behind = self.done > 0. && rows.last()?[4] <= self.done + 1e-6;
            let color = if at {
                c.active
            } else if behind {
                c.done
            } else {
                c.line
            } as u32;
            let rim = if at { c.rim } else { c.case } as u32;
            pen.case(&line, r * around, rim);
            pen.core("core", &line, r, color);
            if self.only {
                continue;
            }
            // A ball closes the joint of two pieces.
            let ball = before.map_or(r, |b| r.max(b));
            pen.kind("case", 8.);
            pen.m.ball(line[0], ball * 1.55, pen.round, rim);
            pen.kind("joints", 9.);
            pen.m.ball(line[0], ball * 1.02, pen.round, color);
            before = Some(r);
            for ab in line.windows(2) {
                let d = diff(ab[1], ab[0]);
                let flat = d[0].hypot(d[1]);
                if flat < 0.3 && !s.walk() || s.kind != "walk" {
                    run += flat;
                    next = f64::max(next, run + 3.);
                    continue;
                }
                while flat > 1e-6 && next <= run + flat {
                    let q = up(plus(ab[0], d, (next - run) / flat), r * 1.12 * pen.round);
                    pen.arrow(q, unit(xy(d)), d[2] / flat, [0.75, -0.45, -0.2, 0.45], c.mark as u32);
                    next += 9.
                }
                run += flat
            }
        }
        if self.only {
            return Some(());
        }
        let paths: Vec<_> = self.doors(pen, LIFT).collect();
        for line in paths {
            pen.case(&line, 0.78, c.case as u32);
            pen.core("joints", &line, THICK, c.line as u32)
        }
        let ends = [(self.route.points.first()?, c.start), (self.route.points.last()?, c.end)];
        for (r, color) in ends {
            pen.kind("marks", 7.);
            pen.m.cylinder(pen.at(r, LIFT - 0.25), 1.15, 0.5 * pen.round, c.case as u32);
            pen.m.cylinder(pen.at(r, LIFT - 0.2), 0.8, 0.6 * pen.round, color as u32)
        }
        if self.compact {
            // A pin over the end, as this view has no signs in the scene.
            pen.m.mat = 0.;
            let end = self.route.points.last()?;
            for (w, low, high) in [(0.35, 0., 3.2), (1.6, 3.2, 4.8)] {
                pen.m.crate_at([end[0], end[1], end[3] + low], [w, w, high - low], c.end as u32)
            }
        }
        Some(())
    }

    fn floor(&self, pen: &mut Pen) -> Option<()> {
        let c = &self.colors;
        let mut next = 1.8;
        let mut run = 0.;
        let mut last: Option<V> = None;
        for (i, s) in self.route.steps.iter().enumerate().filter(|(_, s)| s.to > s.from) {
            let color = if self.step == Some(i) { c.active } else { c.line } as u32;
            // Over the treads of stairs and escalators and over the plates of a ramp.
            let above = match s.kind.as_str() {
                "stairs" | "escalator" => 0.26,
                "ramp" => 0.074,
                _ => 0.04,
            };
            let line: Vec<V> = self.route.piece(self.way.as_ref(), s)?.iter().map(|r| pen.at(r, above)).collect();
            if let Some(a) = last.filter(|&a| norm(diff(a, line[0])) > 1e-3) {
                pen.core("line", &[a, line[0]], 0.06, color)
            }
            last = line.last().copied();
            let shaft = |ab: &[V]| len(sub(xy(ab[1]), xy(ab[0]))) < 0.05;
            for ab in line.windows(2).filter(|ab| shaft(ab)) {
                pen.core("line", ab, 0.06, color);
                next = f64::max(next, run + 1.8)
            }
            for part in line.chunk_by(|a, b| !shaft(&[*a, *b])).filter(|l| l.len() > 1) {
                pen.kind("line", 7.);
                pen.m.ribbon(part, 0.56, -0.004, c.case as u32);
                pen.m.ribbon(part, 0.46, 0., color);
                for (k, ab) in part.windows(2).enumerate() {
                    let d = diff(ab[1], ab[0]);
                    let flat = d[0].hypot(d[1]);
                    // A whole arrow lies on one slope, or its tip would float over the next landing.
                    let slope = d[2].abs() > 0.01;
                    if slope && k == 0 {
                        next = next.max(run + 0.2)
                    }
                    while next <= run + flat {
                        if slope && k + 2 == part.len() && next + 0.36 > run + flat {
                            next = run + flat + 1.8;
                            break;
                        }
                        let q = up(plus(ab[0], d, (next - run) / flat), 0.008);
                        pen.arrow(q, unit(xy(d)), d[2] / flat, [0.36, -0.2, -0.08, 0.2], c.mark as u32);
                        next += 3.5
                    }
                    run += flat
                }
            }
        }
        let paths: Vec<_> = self.doors(pen, 0.04).collect();
        for line in paths {
            pen.kind("line", 7.);
            pen.m.ribbon(&line, 0.46, 0., c.line as u32)
        }
        // Flat, as the eye comes to rest exactly here.
        let end = self.route.at(self.way.as_ref(), self.route.points.last()?[4])?;
        pen.kind("marks", 7.);
        pen.m.cylinder(pen.at(&end, 0.04), 0.56, 0.012, c.case as u32);
        pen.m.cylinder(pen.at(&end, 0.052), 0.48, 0.006, c.end as u32);
        Some(())
    }
}
