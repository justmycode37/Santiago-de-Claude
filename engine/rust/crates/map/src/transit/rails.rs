//! Where rides go through a tunnel, from the rail tunnels of Switzerland (OpenStreetMap) and the tracks in the open
//! right over one (swisstopo). Trains and trams apart: a street's trams run for hundreds of metres above a railway's
//! tunnel (Bahnhofplatz in Zürich). apps/ios/Santiago/Map/Model/RailTunnels.swift does the same for the vehicles there.
use super::*;
use kante_line::LineMode;
use std::hash::{Hash, Hasher};
use std::sync::LazyLock;

/// Degrees; about 40 by 55 m.
const CELL: f64 = 0.0005;
/// How far off its line a train is drawn at most, and a track in the open from the tunnel under it. Metres.
const SNAP: f64 = 4.;
const OVER: f64 = 8.;
/// A tunnel is longer than a bridge over the tracks is wide, and so is a gap in one.
const SHORTEST: f64 = 40.;

/// Lines, to be asked whether something lies along one of them.
#[derive(Default)]
struct Lines {
    parts: Vec<[Point; 2]>,
    cells: FxHashMap<(i32, i32), Vec<u32>>,
}
fn cell([x, y]: Point) -> (i32, i32) {
    ((x / CELL).floor() as i32, (y / CELL).floor() as i32)
}
fn lerp(a: Point, b: Point, t: f64) -> Point {
    DVec2::from(a).lerp(b.into(), t).to_array()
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
        let scale = DVec2::new(p[1].to_radians().cos(), 1.) * 111_195.;
        let way = (DVec2::from(b) - DVec2::from(a)) * scale;
        let long = way.length();
        let along = 35f64.to_radians().cos();
        let mut best = None;
        // (as far again as a line may cut the corner of a cell without being in it)
        let (low, high) = (cell(p.map(|v| v - CELL * 0.4)), cell(p.map(|v| v + CELL * 0.4)));
        for i in (low.0..=high.0).flat_map(|x| (low.1..=high.1).map(move |y| (x, y))) {
            for &n in self.cells.get(&i).into_iter().flatten() {
                let [from, to] = self.parts[n as usize].map(|q| (DVec2::from(q) - DVec2::from(p)) * scale);
                let d = to - from;
                let l2 = d.length_squared();
                if l2 <= 0. || (long > 0. && d.dot(way).abs() < along * l2.sqrt() * long) {
                    continue;
                }
                let far = (from + d * (-from.dot(d) / l2).clamp(0., 1.)).length();
                if far <= best.unwrap_or(within) {
                    best = Some(far);
                }
            }
        }
        best
    }
}

pub(super) struct Rails {
    trains: Lines,
    trams: Lines,
    open: Lines,
}
static ALL: LazyLock<Rails> = LazyLock::new(|| {
    let read = |text: &str, unit| -> Vec<_> { text.lines().map(|l| trip::decode(l, unit)).collect() };
    let file = include_str!("../../../../../../shared/rail-tunnels.txt");
    let (trains, trams) = file.split_once("\n\n").unwrap_or((file, ""));
    let open = include_str!("../../../../../../shared/open-tracks.txt");
    Rails::new(&read(trains, 1e5), &read(trams, 1e5), &read(open, 1e6))
});

impl Rails {
    pub(super) fn new(trains: &[Vec<Point>], trams: &[Vec<Point>], open: &[Vec<Point>]) -> Self {
        Self { trains: Lines::new(trains), trams: Lines::new(trams), open: Lines::new(open) }
    }
    pub(super) fn all() -> &'static Self {
        &ALL
    }
    /// The parts of a ride in tunnels, in shares of its length on the map.
    pub(super) fn tunnels(&self, path: &[Point], mode: LineMode) -> Vec<(f64, f64)> {
        let lines = match mode {
            // (a funicular's too)
            LineMode::Train | LineMode::Cable => &self.trains,
            LineMode::Tram => &self.trams,
            _ => return vec![],
        };
        let points: Vec<_> = path.iter().map(|p| world(*p)).collect();
        let lengths: Vec<_> = points.windows(2).map(|p| p[0].distance(p[1])).collect();
        let all: f64 = lengths.iter().sum();
        if all <= 0. {
            return vec![];
        }
        let metre = 1. / (40_075_016.7 * path[0][1].to_radians().cos());
        let km = route::distances(path, 0.);
        let mut last: Option<(f64, f64, bool)> = None;
        let mut out: Vec<(f64, f64)> = vec![];
        let mut done = 0.;
        for (i, &l) in lengths.iter().enumerate().filter(|(_, l)| **l > 0.) {
            // (a long straight piece may go in and out of one)
            let n = (l / (30. * metre)).ceil().max(1.);
            for k in 0..n as usize {
                let (from, to) = (k as f64 / n, (k + 1) as f64 / n);
                let at = |t| lerp(path[i], path[i + 1], t);
                if lines.nearest(at(from), at(to), SNAP).is_none() {
                    continue;
                }
                let m = (km[i] + (km[i + 1] - km[i]) * (from + to) / 2.) * 1000.;
                let known = last.filter(|&(a, b, _)| a <= m && m <= b);
                last = known.or_else(|| self.shared(lines, path, &km, m));
                if last.is_some_and(|s| s.2) {
                    continue;
                }
                let (from, to) = (done + l * from, done + l * to);
                match out.last_mut() {
                    Some(o) if from - o.1 < SHORTEST * metre => o.1 = to,
                    _ => out.push((from, to)),
                }
            }
            done += l;
        }
        out.retain(|o| o.1 - o.0 >= SHORTEST * metre);
        out.into_iter().map(|(a, b)| ((a / all).min(1.), (b / all).min(1.))).collect()
    }
    /// Metres of a way along which there is a tunnel and a track in the open right over it, and whether it is that
    /// track's. That shows over all of it, not at each place: where the two cross, the other one is the nearer for a
    /// train's length.
    fn shared(&self, lines: &Lines, path: &[Point], km: &[f64], at: f64) -> Option<(f64, f64, bool)> {
        const STEP: f64 = 10.;
        let length = km[km.len() - 1] * 1000.;
        let point = |m: f64| {
            let k = m.clamp(0., length) / 1000.;
            let i = km.partition_point(|&v| v < k).clamp(1, km.len() - 1);
            lerp(path[i - 1], path[i], ((k - km[i - 1]) / (km[i] - km[i - 1]).max(1e-12)).clamp(0., 1.))
        };
        let near = |m: f64| {
            if m < 0. || m > length {
                return None;
            }
            let (a, b) = (point(m - STEP / 2.), point(m + STEP / 2.));
            let tunnel = lines.nearest(a, b, SNAP)?;
            Some(DVec2::new(tunnel, self.open.nearest(a, b, OVER)?))
        };
        let mut sum = near(at)?;
        let mut end = |sign: f64| {
            let (mut last, mut m) = (at, at + sign * STEP);
            while (m - last).abs() <= SHORTEST && (m - at).abs() <= 2000. {
                if let Some(d) = near(m) {
                    sum += d;
                    last = m;
                }
                m += sign * STEP;
            }
            last
        };
        let (from, to) = (end(-1.), end(1.));
        Some((from - STEP / 2., to + STEP / 2., sum.y <= sum.x))
    }
}

/// The tunnels of the rides shown, kept while their ways are the same: a journey is told anew with each live time.
#[derive(Default)]
pub(super) struct Known(FxHashMap<u64, Vec<(f64, f64)>>);
impl Known {
    pub(super) fn of(&mut self, rails: &Rails, rides: &mut [Leg]) {
        let mut now = FxHashMap::default();
        for ride in rides {
            let Some(mode) = ride.mode.filter(|m| !matches!(m, LineMode::Bus | LineMode::Boat)) else { continue };
            if ride.path.len() < 2 || !ride.path.iter().copied().all(valid) {
                continue;
            }
            let mut h = rustc_hash::FxHasher::default();
            (mode == LineMode::Tram).hash(&mut h);
            ride.path.iter().flatten().for_each(|v| v.to_bits().hash(&mut h));
            let key = h.finish();
            let found = self.0.remove(&key).unwrap_or_else(|| rails.tunnels(&ride.path, mode));
            ride.tunnels.clone_from(&found);
            now.insert(key, found);
        }
        self.0 = now;
    }
}
