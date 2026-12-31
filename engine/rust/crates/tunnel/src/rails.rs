//! Which part of a way is in a tunnel.
use crate::{decode, lerp, Point, Track, METRES};
use std::collections::HashMap;
use std::sync::LazyLock;

/// Degrees; about 40 by 55 m.
const CELL: f64 = 0.0005;
/// How far off its line a train is drawn at most, and a track in the open from the tunnel under it. Metres.
const SNAP: f64 = 4.;
const OVER: f64 = 8.;
/// A tunnel is longer than a bridge over the tracks is wide, and so is a gap in one.
const SHORTEST: f64 = 40.;

/// The parts of a way in tunnels, where whoever laid it knows them: `levels` tells for each of its points whether what
/// leads to it is in a tunnel (1), and `along` how far along it the point is, metres. As `Rails::tunnels` has them.
pub fn known(levels: &[u8], along: &[f64]) -> Vec<[f64; 2]> {
    let mut out: Vec<[f64; 2]> = vec![];
    for (pair, _) in along.windows(2).zip(levels.iter().skip(1)).filter(|(_, &level)| level == 1) {
        match out.last_mut() {
            Some(o) if pair[0] - o[1] < SHORTEST => o[1] = pair[1],
            _ => out.push([pair[0], pair[1]]),
        }
    }
    out.retain(|o| o[1] - o[0] >= SHORTEST);
    out
}

/// Lines, to be asked whether something lies along one of them.
#[derive(Default)]
struct Lines {
    parts: Vec<[Point; 2]>,
    cells: HashMap<(i32, i32), Vec<u32>>,
}
fn cell([x, y]: Point) -> (i32, i32) {
    ((x / CELL).floor() as i32, (y / CELL).floor() as i32)
}
impl Lines {
    fn new(lines: &[Vec<Point>]) -> Self {
        let mut out = Self::default();
        for pair in lines.iter().flat_map(|l| l.windows(2)) {
            let (a, b) = (pair[0], pair[1]);
            let i = out.parts.len() as u32;
            out.parts.push([a, b]);
            let steps = ((b[0] - a[0]).abs().max((b[1] - a[1]).abs()) / CELL * 2.).ceil().max(1.) as u32;
            let mut last = None;
            for s in 0..=steps {
                let at = cell(lerp(a, b, f64::from(s) / f64::from(steps)));
                if last != Some(at) {
                    out.cells.entry(at).or_default().push(i);
                    last = Some(at);
                }
            }
        }
        out
    }
    /// Metres from the middle between two places to the nearest line that goes their way.
    fn nearest(&self, a: Point, b: Point, within: f64) -> Option<f64> {
        let p = lerp(a, b, 0.5);
        let kx = METRES * p[1].to_radians().cos();
        let metres = |q: Point, from: Point| ((q[0] - from[0]) * kx, (q[1] - from[1]) * METRES);
        let way = metres(b, a);
        let long = way.0.hypot(way.1);
        let along = 35f64.to_radians().cos();
        let mut best = None;
        // (as far again as a line may cut the corner of a cell without being in it)
        let (low, high) = (cell(p.map(|v| v - CELL * 0.4)), cell(p.map(|v| v + CELL * 0.4)));
        for i in (low.0..=high.0).flat_map(|x| (low.1..=high.1).map(move |y| (x, y))) {
            for &n in self.cells.get(&i).into_iter().flatten() {
                let [from, to] = self.parts[n as usize];
                let (from, d) = (metres(from, p), metres(to, from));
                let l2 = d.0 * d.0 + d.1 * d.1;
                if l2 <= 0. || (long > 0. && (d.0 * way.0 + d.1 * way.1).abs() < along * l2.sqrt() * long) {
                    continue;
                }
                let t = (-(from.0 * d.0 + from.1 * d.1) / l2).clamp(0., 1.);
                let far = (from.0 + d.0 * t).hypot(from.1 + d.1 * t);
                if far <= best.unwrap_or(within) {
                    best = Some(far);
                }
            }
        }
        best
    }
}

pub struct Rails {
    trains: Lines,
    trams: Lines,
    open: Lines,
}
static ALL: LazyLock<Rails> = LazyLock::new(|| {
    let [trains, trams] = crate::file();
    let open = include_str!("../../../../../shared/open-tracks.txt");
    Rails::new(&trains, &trams, &open.lines().map(|l| decode(l, 1e6)).collect::<Vec<_>>())
});

impl Rails {
    pub fn new(trains: &[Vec<Point>], trams: &[Vec<Point>], open: &[Vec<Point>]) -> Self {
        Self { trains: Lines::new(trains), trams: Lines::new(trams), open: Lines::new(open) }
    }
    pub fn all() -> &'static Self {
        &ALL
    }
    fn lines(&self, track: Track) -> &Lines {
        match track {
            Track::Train => &self.trains,
            Track::Tram => &self.trams,
        }
    }
    /// Whether what lies from `a` to `b` is on the line of a tunnel (its middle is). Of something whose way is known
    /// `tunnels` knows better: this one does not tell a track in the open over the tunnel from it.
    pub fn is_along(&self, a: Point, b: Point, track: Track) -> bool {
        self.lines(track).nearest(a, b, SNAP).is_some()
    }
    /// The parts of a way in tunnels, from where to where. `along`: how far along it each of its points is, metres.
    pub fn tunnels(&self, path: &[Point], along: &[f64], track: Track) -> Vec<[f64; 2]> {
        if path.len() < 2 || path.len() != along.len() {
            return vec![];
        }
        let lines = self.lines(track);
        let mut last: Option<(f64, f64, bool)> = None;
        let mut out: Vec<[f64; 2]> = vec![];
        for (i, pair) in along.windows(2).enumerate().filter(|(_, p)| p[1] > p[0]) {
            let l = pair[1] - pair[0];
            // (a long straight piece may go in and out of one)
            let n = (l / 30.).ceil().max(1.);
            for k in 0..n as usize {
                let (from, to) = (k as f64 / n, (k + 1) as f64 / n);
                let at = |t| lerp(path[i], path[i + 1], t);
                if lines.nearest(at(from), at(to), SNAP).is_none() {
                    continue;
                }
                let m = pair[0] + l * (from + to) / 2.;
                let known = last.filter(|&(a, b, _)| a <= m && m <= b);
                last = known.or_else(|| self.shared(lines, path, along, m));
                if last.is_some_and(|s| s.2) {
                    continue;
                }
                let to = if k + 1 == n as usize { pair[1] } else { pair[0] + l * to };
                match out.last_mut() {
                    Some(o) if pair[0] + l * from - o[1] < SHORTEST => o[1] = to,
                    _ => out.push([pair[0] + l * from, to]),
                }
            }
        }
        out.retain(|o| o[1] - o[0] >= SHORTEST);
        out
    }
    /// Metres of a way along which there is a tunnel and a track in the open right over it, and whether it is that
    /// track's. That shows over all of it, not at each place: where the two cross, the other one is the nearer for a
    /// train's length.
    fn shared(&self, lines: &Lines, path: &[Point], along: &[f64], at: f64) -> Option<(f64, f64, bool)> {
        const STEP: f64 = 10.;
        let (start, end) = (along[0], along[along.len() - 1]);
        let point = |m: f64| {
            let m = m.clamp(start, end);
            let i = along.partition_point(|&v| v < m).clamp(1, along.len() - 1);
            lerp(path[i - 1], path[i], ((m - along[i - 1]) / (along[i] - along[i - 1]).max(1e-9)).clamp(0., 1.))
        };
        let near = |m: f64| {
            if m < start || m > end {
                return None;
            }
            let (a, b) = (point(m - STEP / 2.), point(m + STEP / 2.));
            Some((lines.nearest(a, b, SNAP)?, self.open.nearest(a, b, OVER)?))
        };
        let mut sum = near(at)?;
        let mut end = |sign: f64| {
            let (mut last, mut m) = (at, at + sign * STEP);
            while (m - last).abs() <= SHORTEST && (m - at).abs() <= 2000. {
                if let Some(d) = near(m) {
                    sum = (sum.0 + d.0, sum.1 + d.1);
                    last = m;
                }
                m += sign * STEP;
            }
            last
        };
        let (from, to) = (end(-1.), end(1.));
        Some((from - STEP / 2., to + STEP / 2., sum.1 <= sum.0))
    }
}
