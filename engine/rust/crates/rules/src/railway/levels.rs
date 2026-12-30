//! Local station models on Android use metres and floor IDs instead of geographic survey IDs.
use super::geometry::Point;
use serde::Deserialize;
use std::{
    collections::{HashMap, VecDeque},
    sync::{Arc, LazyLock, Mutex},
};

#[derive(Deserialize)]
pub(super) struct Model {
    bounds: [f64; 4],
    offered: Vec<f64>,
    tracks: Vec<(f64, f64, Vec<Point>)>,
    fallback: Vec<(f64, f64, Vec<Point>)>,
    platforms: Vec<(String, f64)>,
    surface: Vec<f64>,
}
struct Span {
    floor: f64,
    underground: bool,
    pts: Vec<Point>,
    low: Point,
    high: Point,
}
const REACH: f64 = 6.5;
fn norm(x: f64) -> f64 {
    if x.abs() < 1e-9 {
        0.
    } else {
        x
    }
}
impl Span {
    fn new((floor, z, mut pts): (f64, f64, Vec<Point>)) -> Option<Self> {
        if pts.len() < 2 {
            return None;
        }
        let n = pts.len();
        let end = pts[n - 1] - pts[n - 2];
        let start = pts[0] - pts[1];
        if end.norm() > 0.5 {
            pts.push(pts[n - 1] + end.unit() * 35.)
        }
        if start.norm() > 0.5 {
            pts.insert(0, pts[0] + start.unit() * 35.)
        }
        let (mut low, mut high) = (pts[0], pts[0]);
        for &p in &pts {
            low = Point(low.0.min(p.0), low.1.min(p.1));
            high = Point(high.0.max(p.0), high.1.max(p.1));
        }
        Some(Self { floor: norm(floor), underground: z < -0.5 || floor < -0.05, pts, low, high })
    }
    fn score(&self, points: &[Point], tunnel: bool) -> Option<f64> {
        let (mut sum, mut count) = (0., 0);
        for &p in points {
            if p.0 < self.low.0 - REACH
                || p.1 < self.low.1 - REACH
                || p.0 > self.high.0 + REACH
                || p.1 > self.high.1 + REACH
            {
                continue;
            }
            let d = self.pts.windows(2).map(|s| p.gap(s[0], s[1])).fold(f64::INFINITY, f64::min);
            if d <= REACH {
                sum += d;
                count += 1
            }
        }
        (count > 0).then(|| sum / count as f64 + if tunnel == self.underground { 0. } else { 3.2 })
    }
}
struct Station {
    bounds: [f64; 4],
    tracks: Vec<Span>,
    platforms: HashMap<String, Option<f64>>,
    surface: Vec<f64>,
}
impl From<Model> for Station {
    fn from(m: Model) -> Self {
        let mut tracks: Vec<_> = m.tracks.into_iter().filter_map(Span::new).collect();
        if tracks.is_empty() {
            tracks.extend(m.fallback.into_iter().filter_map(Span::new))
        }
        let offered: Vec<_> = m.offered.into_iter().map(norm).collect();
        let mut platforms = HashMap::<_, Option<f64>>::new();
        for (name, floor) in m.platforms {
            let floor = norm(floor);
            if !name.is_empty() && offered.contains(&floor) {
                let known = platforms.entry(name).or_insert(Some(floor));
                if *known != Some(floor) {
                    *known = None
                }
            }
        }
        let mut surface: Vec<_> = m.surface.into_iter().map(norm).filter(|f| offered.contains(f)).collect();
        if surface.is_empty() && offered.contains(&0.) {
            surface.push(0.)
        }
        Self { bounds: m.bounds, tracks, platforms, surface }
    }
}
#[derive(Deserialize)]
pub(super) struct Sight(pub u32, f64, f64, i32, bool, bool, String, Vec<Point>);
impl Station {
    /// -1 outside the open station, 0 hidden, 1 visible at the rendered floor height.
    fn classify(&self, Sight(_, floor, z, mode, tunnel, inside, platform, points): Sight) -> i32 {
        let [x0, y0, x1, y1] = self.bounds;
        if points.is_empty()
            || !inside
                && !points.iter().any(|p| p.0 >= x0 - 18. && p.0 <= x1 + 18. && p.1 >= y0 - 18. && p.1 <= y1 + 18.)
        {
            return -1;
        }
        let floor = norm(floor);
        let deep = z < -0.5 || floor < -0.05;
        if !matches!(mode, 1 | 4 | 6 | 7 | 8) {
            return i32::from(if self.surface.is_empty() {
                !deep && floor.abs() < 0.05
            } else {
                self.surface.contains(&floor)
            });
        }
        if let Some(Some(at)) = self.platforms.get(&platform) {
            return i32::from((at - floor).abs() < 0.05);
        }
        let mut active = f64::INFINITY;
        let mut best = f64::INFINITY;
        let mut visible = false;
        for t in &self.tracks {
            if let Some(cost) = t.score(&points, tunnel) {
                let same = (t.floor - floor).abs() < 0.05;
                if same {
                    active = active.min(cost)
                }
                if cost < best {
                    best = cost;
                    visible = same;
                }
            }
        }
        if best.is_finite() {
            return i32::from(visible || active <= REACH && active <= best + 1.5);
        }
        if inside {
            i32::from(tunnel == deep)
        } else {
            -1
        }
    }
}
// A scene may be cancelled at any point during loading. Bound the station cache even
// when its Android owner never receives the finished scene. A miss reloads from the model.
type Stations = VecDeque<(u32, Arc<Station>)>;
static STATIONS: LazyLock<Mutex<Stations>> = LazyLock::new(Mutex::default);
pub(super) fn open(model: Model) -> Option<u32> {
    let station = Arc::new(Station::from(model));
    let mut stations = STATIONS.lock().ok()?;
    let id = stations.back().map_or(1, |s| s.0.wrapping_add(1));
    if stations.len() >= 8 {
        stations.pop_front();
    }
    stations.push_back((id, station));
    Some(id)
}
pub(super) fn classify(s: Sight) -> Option<i32> {
    let station = STATIONS.lock().ok()?.iter().find(|v| v.0 == s.0)?.1.clone();
    Some(station.classify(s))
}
