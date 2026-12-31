//! A layout without a graph displays the relevant part of the planned walk.
//! Coordinates are local metres. Keep existing directions, even across a clip.
use super::*;
use std::collections::HashMap;

type XY = [f64; 2];

/// The walks to or from one train, as they lie in a layout.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Journey {
    #[cfg_attr(feature = "bindings", schemars(with = "Vec<f64>"))]
    bbox: [f64; 4],
    /// Pairs of a level and its height.
    #[cfg_attr(feature = "bindings", schemars(with = "Vec<Vec<f64>>"))]
    heights: Vec<(f64, f64)>,
    walks: Vec<Part>,
    /// The walk leads to a train here, so its last stretch is shown. Else its first is.
    boarding: bool,
    /// Where the walk has no level.
    fallback_level: f64,
    /// Whole metres and seconds.
    #[serde(default)]
    rounded: bool,
    follow: Option<String>,
    arrive: Option<String>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Part {
    #[cfg_attr(feature = "bindings", schemars(with = "Vec<Vec<f64>>"))]
    coords: Vec<XY>,
    #[serde(default)]
    levels: Vec<Option<f64>>,
    #[serde(default)]
    dirs: Vec<Direction>,
    /// Drawn as a straight line, so not a way.
    #[serde(default)]
    approx: bool,
    /// The straight line at its end starts at this point, the one at its start ends at the other.
    approx_from: Option<usize>,
    approx_to: Option<usize>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
struct Direction {
    #[cfg_attr(feature = "bindings", schemars(with = "Vec<Vec<f64>>"))]
    coords: Vec<XY>,
    text: String,
    /// "stairs", "escalator", "ramp" or "lift".
    connector: Option<String>,
}

// Match an instruction by its full directed edge first. A truncated edge may
// share only the start, except at a lift where the same XY also starts the
// following walk. Keep instruction identities even if their text is equal.
fn key(xy: XY) -> [u64; 2] {
    xy.map(|x| if x == 0. { 0 } else { x.to_bits() })
}

struct Piece {
    start: Point,
    end: Point,
    direction: Option<(usize, usize)>,
}

fn clip(a: Point, b: Point, bounds: [f64; 4]) -> Option<(Point, Point, bool)> {
    let (mut lo, mut hi) = (0_f64, 1_f64);
    for i in 0..2 {
        let (min, max) = (bounds[i] - 12., bounds[i + 2] + 12.);
        let d = b[i] - a[i];
        if d == 0. {
            if a[i] < min || a[i] > max {
                return None;
            }
        } else {
            let (t, u) = ((min - a[i]) / d, (max - a[i]) / d);
            lo = lo.max(t.min(u));
            hi = hi.min(t.max(u));
        }
    }
    let at = |t| std::array::from_fn(|i| a[i] + t * (b[i] - a[i]));
    (hi > lo).then(|| (if lo == 0. { a } else { at(lo) }, if hi == 1. { b } else { at(hi) }, hi < 1.))
}

impl Journey {
    fn path(&self) -> Vec<Piece> {
        let mut path: Vec<Piece> = Vec::new();
        let mut gap = false;
        for (part_id, part) in self.walks.iter().enumerate() {
            let first = part.approx_to.unwrap_or_default();
            let last = part.approx_from.unwrap_or_else(|| part.coords.len().saturating_sub(1));
            if part.approx || last <= first || last >= part.coords.len() {
                gap = true;
                continue;
            }
            gap |= first > 0;
            let mut edges = HashMap::new();
            let mut starts = HashMap::new();
            for (i, d) in part.dirs.iter().enumerate() {
                for edge in d.coords.windows(2) {
                    let (a, b) = (key(edge[0]), key(edge[1]));
                    edges.insert((a, b), (part_id, i));
                    if a != b {
                        starts.insert(a, (part_id, i));
                    }
                }
            }
            let mut level = part
                .levels
                .iter()
                .take(last + 1)
                .skip(first)
                .flatten()
                .copied()
                .next()
                .or_else(|| (!gap).then(|| path.last().map(|p| p.end[2])).flatten())
                .unwrap_or(self.fallback_level);
            let mut point = |i: usize| {
                if let Some(Some(l)) = part.levels.get(i) {
                    level = *l
                }
                let [x, y] = part.coords[i];
                [x, y, level]
            };
            let mut a = point(first);
            for i in first..last {
                let b = point(i + 1);
                let clipped = clip(a, b, self.bbox);
                a = b;
                let Some((start, end, exits)) = clipped else {
                    gap = true;
                    continue;
                };
                gap |= path.last().is_some_and(|p| dist_xy(p.end, start) > 0.05 || (p.end[2] - start[2]).abs() > 0.001);
                if dist_xy(start, end) > 0.01 || start[2] != end[2] {
                    if gap && !path.is_empty() {
                        if !self.boarding {
                            return path;
                        }
                        path.clear();
                    }
                    let a = key(part.coords[i]);
                    let b = key(part.coords[i + 1]);
                    let direction = edges.get(&(a, b)).or_else(|| starts.get(&a)).copied();
                    path.push(Piece { start, end, direction });
                    gap = false;
                }
                gap |= exits;
            }
            gap |= last + 1 < part.coords.len();
        }
        path
    }

    pub(crate) fn route(mut self) -> Value {
        self.heights.sort_by(|a, b| a.0.total_cmp(&b.0));
        self.heights.dedup_by(|a, b| a.0 == b.0);
        let path = self.path();
        let Some(first) = path.first() else { return Value::Null };
        // What is left between two straight lines, on one level, is no way to show.
        let flat = path.iter().all(|p| p.end[2] == first.start[2]);
        if flat && path.iter().map(|p| dist_xy(p.start, p.end)).sum::<f64>() < 0.5 {
            return Value::Null;
        }
        let z = |l| kante_ways::level_height(&self.heights, l);
        let amount = |x: f64| if self.rounded { json!(round(x) as i64) } else { json!(x) };
        let mut points = vec![first.start];
        let mut dists = vec![0.];
        let mut steps = Vec::new();
        let (mut sum, mut seconds) = (0., 0.);
        for group in path.chunk_by(|a, b| a.direction == b.direction) {
            let direction = group[0].direction.map(|(part, i)| &self.walks[part].dirs[i]);
            let kind = match direction.and_then(|d| d.connector.as_deref()) {
                Some("lift" | "elevator") => Elevator,
                Some("stairs") => Stairs,
                Some("ramp") => Ramp,
                Some("escalator") => Escalator,
                _ => Walk,
            };
            let from = points.len() - 1;
            let before = sum;
            for p in group {
                if kind != Elevator {
                    sum += dist_xy(p.start, p.end).hypot(z(p.end[2]) - z(p.start[2]))
                }
                points.push(p.end);
                dists.push(sum);
            }
            let to = points.len() - 1;
            let len = sum - before;
            let time = if kind == Elevator { 15. } else { len / 1.3 };
            seconds += time;
            let (level, end) = (points[from][2], points[to][2]);
            let dir = if level == end {
                None
            } else if end > level {
                Some("up")
            } else {
                Some("down")
            };
            let text = direction
                .map(|d| d.text.as_str())
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| self.follow.as_deref().unwrap_or("Follow the walking route"));
            steps.push(json!({"kind":kind,"from":from,"to":to,"level":level,"toLevel":end,
                "dir":dir,"len":amount(len),"seconds":amount(time),"text":text}));
        }
        let end = points.len() - 1;
        let level = points[end][2];
        steps.push(json!({"kind":"arrive","from":end,"to":end,"level":level,"toLevel":level,"dir":null,
            "len":0,"seconds":0,"text":self.arrive.as_deref().unwrap_or("Arrive at the end of the station walk")}));
        json!({"points":points,"steps":steps,"dists":dists,"length":amount(sum),"seconds":amount(seconds),
            "nodes":[],"edges":vec![-1;end],"fromDist":0,"toDist":0})
    }
}
