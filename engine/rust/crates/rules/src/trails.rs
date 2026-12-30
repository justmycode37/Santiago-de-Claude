//! Local decisions for a hike or a trip on skis or a bike. Indices refer to the caller's
//! original data. Outdoor networks are built and searched entirely on the device.
mod network;
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::VecDeque;

type Point = [f64; 2]; // longitude, latitude
type Bounds = [f64; 4]; // west, south, east, north

// Edge order in each adjacency list is significant. A missing cost means a disabled
// edge and still occupies its slot. Geometry and names remain in the owning app.
type Arc = (usize, Option<f64>, i32);
type Graph = Vec<Vec<Arc>>;
type Steps = Vec<[usize; 2]>;

/// Preserve the original heap's tie order on all platforms. Equal keys never swap
/// when pushed. On removal the last entry replaces the root and the left child wins ties.
#[derive(Default)]
struct Queue(Vec<(f64, usize)>);

impl Queue {
    fn push(&mut self, cost: f64, v: usize) {
        let mut i = self.0.len();
        self.0.push((cost, v));
        while i > 0 {
            let parent = (i - 1) / 2;
            if self.0[parent].0 <= cost {
                break;
            }
            self.0.swap(i, parent);
            i = parent;
        }
    }

    fn pop(&mut self) -> Option<(f64, usize)> {
        if self.0.is_empty() {
            return None;
        }
        let next = self.0.swap_remove(0);
        let mut i = 0;
        while 2 * i + 1 < self.0.len() {
            let left = 2 * i + 1;
            let right = left + 1;
            let child = if right < self.0.len() && self.0[right].0 < self.0[left].0 { right } else { left };
            if self.0[child].0 >= self.0[i].0 {
                break;
            }
            self.0.swap(child, i);
            i = child;
        }
        Some(next)
    }
}

fn shortest(out: &Graph, src: usize, stop: Option<usize>, max: i32) -> (Vec<f64>, Steps) {
    let mut best = vec![f64::INFINITY; out.len()];
    let mut via = vec![[0; 2]; if stop.is_some() { out.len() } else { 0 }];
    let mut queue = Queue::default();
    if src < out.len() {
        best[src] = 0.;
        queue.push(0., src);
    }
    while let Some((cost, v)) = queue.pop() {
        if cost > best[v] {
            continue;
        }
        if Some(v) == stop {
            let mut path = Vec::new();
            let mut at = v;
            while at != src {
                path.push(via[at]);
                at = via[at][0];
            }
            path.reverse();
            return (best, path);
        }
        for (slot, &(to, seconds, grade)) in out[v].iter().enumerate() {
            let Some(s) = seconds else { continue };
            if to >= out.len() || s < 0. || (grade >= 0 && grade > max) || cost + s >= best[to] {
                continue;
            }
            best[to] = cost + s;
            if stop.is_some() {
                via[to] = [v, slot];
            }
            queue.push(cost + s, to);
        }
    }
    (best, Vec::new())
}

#[cfg(test)]
fn paths(out: &Graph, src: usize, stop: usize, levels: Vec<i32>) -> Value {
    // The bike graph is the same at every difficulty. Send it once and return only
    // the selected edges, not a full predecessor matrix for each level.
    Value::Array(
        levels
            .into_iter()
            .map(|max| {
                let (best, steps) = shortest(out, src, Some(stop), max);
                match best.get(stop) {
                    Some(cost) if cost.is_finite() => json!({"seconds":cost, "steps":steps}),
                    _ => Value::Null,
                }
            })
            .collect(),
    )
}

fn travel_times(out: Graph, stop: usize) -> Vec<f64> {
    let mut reverse = vec![vec![]; out.len()];
    for (v, edges) in out.into_iter().enumerate() {
        for (to, seconds, grade) in edges {
            if let Some(incoming) = reverse.get_mut(to) {
                incoming.push((v, seconds, grade));
            }
        }
    }
    // JSON represents an unreachable point by null, including a disconnected foot copy.
    shortest(&reverse, stop, None, i32::MAX).0
}

// Reachability does not need costs. Use the same directed graph for all starts.
// Vertex i has a copy at foot+i after a walk. Count a run only once across both copies.
type ReachGraph = Vec<Vec<(usize, i32, f64)>>;

fn reach(out: &ReachGraph, starts: Vec<Vec<usize>>, lifts: i32, foot: usize) -> Value {
    let n = foot.saturating_sub(2).min(out.len().saturating_sub(foot));
    let mut seen = vec![false; out.len()];
    let mut queue = VecDeque::new();
    let mut measure = |start: &[usize], board: bool| {
        seen.fill(false);
        for &v in start {
            if v < seen.len() && !seen[v] {
                seen[v] = true;
                queue.push_back(v);
            }
        }
        while let Some(v) = queue.pop_front() {
            for &(to, feature, _) in &out[v] {
                if to < seen.len() && !seen[to] && (board || !(0..lifts).contains(&feature)) {
                    seen[to] = true;
                    queue.push_back(to);
                }
            }
        }
        let mut metres = 0.;
        let mut reached = Vec::new();
        for i in 0..n {
            if seen[i] || seen[foot + i] {
                for &(_, feature, m) in &out[i] {
                    if feature >= lifts {
                        metres += m;
                    } else if board && feature >= 0 && !reached.contains(&feature) {
                        reached.push(feature);
                    }
                }
            }
        }
        (metres / 1000., reached)
    };
    Value::Array(
        starts
            .into_iter()
            .map(|start| {
                let (km, lifts) = measure(&start, true);
                let (down, _) = measure(&start, false);
                json!({"km":km, "downKm":down, "lifts":lifts})
            })
            .collect(),
    )
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Question {
    Network(network::Request),
    Title(String),
    Smooth(Vec<Vec<[f64; 3]>>),
    Bike { kmh: f64, climb: f64, segments: Vec<[f64; 3]> },
    Start { bounds: Vec<Bounds>, start: Option<Point>, trip: Option<Point>, you: Option<Point>, margin: f64 },
    Buffer { seconds: f64, ski: bool, down: bool },
    Season(u8),
    LiftHours(u16),
    Join(Vec<[Point; 2]>),
    Thin { count: usize, max: usize, present: Option<String> },
    Profile { heights: Vec<Option<f64>>, imported: bool },
    Climb { heights: Vec<Option<f64>>, noise: f64 },
    Minutes { km: f64, up: f64, down: f64 },
    Options { ski: bool, routes: Vec<(f64, f64)> },
    Rank { point: Point, areas: Vec<Area> },
    // Margin is in degrees of latitude, as on the map.
    Areas { near: Vec<Bounds>, lost: Vec<Bounds>, start: Option<Point>, you: Option<Point>, margin: f64 },
    First { at: f64, journeys: Vec<Journey> },
    Cable(Vec<Vec<Part>>),
    Tops(Vec<f64>),
}

#[derive(Deserialize)]
pub(super) struct Area {
    bounds: Bounds,
    distance: Option<f64>,
}

#[derive(Deserialize)]
pub(super) struct Journey {
    // All times in milliseconds. A walk can start whenever the traveller leaves.
    departure: f64,
    arrival: f64,
    walk: Option<f64>,
    eligible: bool,
}

#[derive(Deserialize)]
pub(super) struct Part {
    // None for a walk. Only matches with the requested via are needed.
    cable: Option<bool>,
    #[serde(default)]
    via: bool,
    #[serde(default)]
    stops: Vec<bool>,
}

impl Question {
    pub(super) fn answer(self) -> Value {
        match self {
            Self::Network(request) => request.answer(),
            Self::Smooth(lines) => json!(lines.iter().map(|line| smooth(line)).collect::<Vec<_>>()),
            Self::Bike { kmh, climb, segments } => {
                if kmh <= 0. || climb <= 0. {
                    return Value::Null;
                }
                json!(segments.into_iter().map(|s| bike_seconds(s, kmh, climb)).collect::<Vec<_>>())
            }
            Self::Start { bounds, start, trip, you, margin } => {
                let held = |p| bounds.iter().any(|&b| contains(b, p, margin));
                let outside = start.or(trip).or(you).is_some_and(|p| !held(p));
                json!({"outside":outside,"on":!outside && start.or(you).is_some_and(held)})
            }
            Self::Buffer { seconds, ski, down } => {
                let ready = if ski && down { 300. } else { 120. };
                json!(((seconds + ready) / 60.).ceil() * 60.)
            }
            Self::Season(month) => json!(matches!(month, 12 | 1..=4)),
            Self::LiftHours(minute) => json!((510..=990).contains(&minute)),
            Self::Title(label) => title(label.trim()),
            Self::Join(parts) => join(parts),
            Self::Thin { count, max, present } => thin(count, max, present.as_deref()),
            Self::Profile { heights, imported } => {
                let mut samples = heights.iter().flatten();
                let count = samples.clone().count();
                // Some files use a constant (often zero) for missing elevations.
                let usable = samples.next().is_some_and(|first| samples.any(|v| v != first));
                let enough = count as f64 > heights.len() as f64 * 0.8;
                json!({"usable": usable, "enough": enough, "measure": !imported && !(usable && enough)})
            }
            Self::Climb { heights, noise } => {
                let (up, down) = climb(heights.into_iter().flatten(), noise);
                json!({"up":up, "down":down})
            }
            Self::Minutes { km, up, down } => json!(minutes(km, up, down)),
            Self::Options { ski, routes } => {
                // Compare with the last option actually offered, not the last one solved.
                let mut chosen = Vec::new();
                let mut last = None;
                for (i, (seconds, grade)) in routes.into_iter().enumerate() {
                    if last.is_none_or(|(s, g)| seconds < s - 60. && if ski { grade != g } else { grade > g }) {
                        chosen.push(i);
                        last = Some((seconds, grade));
                    }
                }
                json!(chosen)
            }
            Self::Rank { point, areas } => {
                // Callers pass only areas in range, with the distance to a loaded network if available.
                let mut order: Vec<_> = (0..areas.len()).collect();
                let key = |i: usize| {
                    let Area { bounds: b, distance: d } = areas[i];
                    (d.unwrap_or(f64::INFINITY), !contains(b, point, 0.), (b[2] - b[0]) * (b[3] - b[1]))
                };
                order.sort_by(|&i, &j| key(i).partial_cmp(&key(j)).unwrap_or(std::cmp::Ordering::Equal));
                json!(order)
            }
            Self::Areas { near, lost, start, you, margin } => {
                let holds = |b| start.or(you).is_some_and(|p| contains(b, p, margin));
                let (mut order, other): (Vec<_>, Vec<_>) = (0..near.len()).partition(|&i| holds(near[i]));
                let attempts = order.len();
                if start.is_none() {
                    order.extend(other);
                }
                // A successful route wins even if another area failed to load. Only the
                // no-route result is inconclusive when that area contains the start.
                let fallback = if lost.into_iter().any(holds) {
                    None
                } else {
                    order.first().copied().or_else(|| (!near.is_empty()).then_some(0))
                };
                json!({"order":order,"attempts":attempts,"fallback":fallback,"from":start.is_some() || attempts > 0})
            }
            Self::First { at, journeys } => {
                let best = journeys
                    .into_iter()
                    .enumerate()
                    .filter_map(|(i, j)| {
                        if !j.eligible || (j.walk.is_none() && j.departure < at) {
                            return None;
                        }
                        Some((i, j.walk.map_or(j.arrival, |duration| at + duration)))
                    })
                    .min_by(|a, b| a.1.total_cmp(&b.1));
                best.map_or(Value::Null, |(index, arrival)| json!({"index":index,"arrival":arrival}))
            }
            Self::Cable(journeys) => {
                for (index, parts) in journeys.iter().enumerate() {
                    let end = parts
                        .iter()
                        .enumerate()
                        .take_while(|(_, p)| p.cable != Some(false))
                        .filter_map(|(i, p)| p.cable.is_some().then_some(i))
                        .last();
                    if let Some(end) = end {
                        // A via at the valley itself is still visited after skiing down.
                        let via = parts[..=end].iter().enumerate().any(|(i, p)| {
                            p.via
                                || p.stops.iter().take(p.stops.len().saturating_sub(usize::from(i == end))).any(|&v| v)
                        });
                        return json!({"index":index,"end":end,"via":via});
                    }
                }
                Value::Null
            }
            Self::Tops(seconds) => {
                let mut order: Vec<_> = (0..seconds.len()).collect();
                order.sort_by(|&a, &b| seconds[a].total_cmp(&seconds[b]));
                order.truncate(3);
                json!(order)
            }
        }
    }
}

// Average the piecewise linear profile over a symmetric window of at most
// 50 metres each way. A repeated vertex contributes no area.
fn smooth(line: &[[f64; 3]]) -> Vec<f64> {
    let mut at = vec![0.; line.len()];
    for (i, pair) in line.windows(2).enumerate() {
        let [x, y, _] = pair[0];
        let [u, v, _] = pair[1];
        at[i + 1] = at[i] + distance([x, y], [u, v]);
    }
    at.iter()
        .enumerate()
        .map(|(i, &a)| {
            let r = 50_f64.min(a).min(at[at.len() - 1] - a);
            if r <= 0. {
                return line[i][2];
            }
            let (lo, hi) = (a - r, a + r);
            let piece = |j: usize| {
                let (x, y) = (at[j - 1].max(lo), at[j].min(hi));
                if x >= y {
                    return 0.;
                }
                let z = |p| line[j - 1][2] + (line[j][2] - line[j - 1][2]) * (p - at[j - 1]) / (at[j] - at[j - 1]);
                (y - x) * (z(x) + z(y)) / 2.
            };
            let before = (1..=i).rev().take_while(|&j| at[j] > lo);
            let after = (i + 1..at.len()).take_while(|&j| at[j - 1] < hi);
            before.chain(after).map(piece).sum::<f64>() / (2. * r)
        })
        .collect()
}

// Segments are [metres, rise, difficulty]. A negative difficulty means
// pushing between trails. Unknown rises on those links are flat.
fn bike_seconds([m, dz, grade]: [f64; 3], kmh: f64, climb: f64) -> f64 {
    if m <= 0. {
        return 0.;
    }
    let g = (dz / m).clamp(-0.4, 0.4);
    let d = grade.clamp(0., 5.) as usize;
    let push = 0.9;
    if grade < 0. || g > [0.2, 0.15, 0.12, 0.05, 0., 0.][d] {
        return (m / push).hypot(dz.clamp(0., 0.4 * m) / (0.6 * climb / 3600.));
    }
    let flat = [1., 0.8, 0.6, 0.4, 0.25, 0.2][d];
    let v = kmh / 3.6;
    if g > 0. {
        let up = [1., 0.85, 0.7, 0.5, 0.5, 0.5][d];
        return (m / (v * flat * up)).hypot(g * m / (climb / 3600. * up));
    }
    let down = [1.8, 1.3, 0.9, 0.55, 0.3, 0.2][d];
    let a = -g;
    let pace = if a < 0.06 {
        flat + (down - flat) * a / 0.06
    } else if a <= 0.15 {
        down
    } else {
        down * (1. - 2.5 * (a - 0.15)).max(0.5)
    };
    m / (v * pace).clamp(push, 50. / 3.6)
}

fn station_indices(points: &[Point], max: usize) -> Vec<usize> {
    let mut chosen: Vec<usize> = Vec::new();
    for (i, &p) in points.iter().enumerate() {
        if chosen.len() >= max {
            break;
        }
        if chosen.iter().all(|&j| distance(points[j], p) >= 100.) {
            chosen.push(i);
        }
    }
    chosen
}

fn distance(a: Point, b: Point) -> f64 {
    let dx = (b[0] - a[0]) * ((a[1] + b[1]) / 2.).to_radians().cos();
    dx.hypot(b[1] - a[1]) * 111_195.
}

fn contains([w, s, e, n]: Bounds, [x, y]: Point, margin: f64) -> bool {
    let mx = margin / y.to_radians().cos();
    x >= w - mx && x <= e + mx && y >= s - margin && y <= n + margin
}

pub(super) fn climb(heights: impl IntoIterator<Item = f64>, noise: f64) -> (f64, f64) {
    let mut heights = heights.into_iter();
    let Some(mut last) = heights.next() else { return (0., 0.) };
    let (mut up, mut down) = (0., 0.);
    for h in heights {
        let diff = h - last;
        if diff.abs() >= noise {
            up += diff.max(0.);
            down += (-diff).max(0.);
            last = h;
        }
    }
    (up.round(), down.round())
}

pub(super) fn minutes(km: f64, up: f64, down: f64) -> f64 {
    let flat = km * 15.;
    let steep = (up / 300. + down / 500.) * 60.;
    (flat.max(steep) + flat.min(steep) / 2.).round()
}

// Scan backwards for the final balanced pair. Only a spaced hyphen denotes a stretch.
fn title(label: &str) -> Value {
    if let Some(body) = label.strip_suffix(')') {
        let mut depth = 0;
        for (i, c) in body.char_indices().rev() {
            match c {
                ')' => depth += 1,
                '(' if depth > 0 => depth -= 1,
                '(' => {
                    let name = body[..i].trim();
                    let mut start = i + 1;
                    let mut stretch = String::new();
                    for (offset, _) in body[start..].match_indices('-') {
                        let j = i + 1 + offset;
                        if !body[..j].ends_with(char::is_whitespace) || !body[j + 1..].starts_with(char::is_whitespace)
                        {
                            continue;
                        }
                        if j <= start {
                            continue;
                        }
                        stretch.push_str(body[start..j].trim_end());
                        stretch.push_str(" – ");
                        start = body.len() - body[j + 1..].trim_start().len();
                    }
                    if !name.is_empty() && !stretch.is_empty() {
                        stretch.push_str(&body[start..]);
                        return json!({"name":name,"stretch":stretch});
                    }
                    break;
                }
                _ => {}
            }
        }
    }
    json!({"name":label,"stretch":""})
}

// Endpoints suffice to order and orient all parts, including ties and repeated points.
fn join(parts: Vec<[Point; 2]>) -> Value {
    let Some(&[mut head, mut tail]) = parts.first() else { return json!([]) };
    let mut left: Vec<_> = (1..parts.len()).collect();
    let mut out = VecDeque::from([(0, false)]);
    let d = |a: Point, b: Point| (a[0] - b[0]).powi(2) + (a[1] - b[1]).powi(2);
    while !left.is_empty() {
        let mut best = (f64::INFINITY, 0, 0);
        for (j, &i) in left.iter().enumerate() {
            let [a, b] = parts[i];
            for (how, dist) in [d(tail, a), d(tail, b), d(head, b), d(head, a)].into_iter().enumerate() {
                if dist < best.0 {
                    best = (dist, j, how);
                }
            }
        }
        let i = left.remove(best.1);
        let reverse = best.2 % 2 == 1;
        if best.2 < 2 {
            tail = parts[i][usize::from(!reverse)];
            out.push_back((i, reverse));
        } else {
            head = parts[i][usize::from(reverse)];
            out.push_front((i, reverse));
        }
    }
    json!(out.into_iter().map(|(index, reverse)| json!({"index":index,"reverse":reverse})).collect::<Vec<_>>())
}

// Only a presence mask crosses the bridge for a large file. An omitted height
// may be borrowed within half a step, favouring the earlier point on a tie.
fn thin(count: usize, max: usize, present: Option<&str>) -> Value {
    let n = count.min(max);
    if n > 1_000_000 {
        return Value::Null;
    }
    let step = count.saturating_sub(1) as f64 / n.saturating_sub(1).max(1) as f64;
    let reach = (step / 2.).ceil() as usize;
    let indices: Vec<_> = (0..n)
        .map(|i| {
            let position = if present.is_some() {
                i as f64 * step
            } else {
                i as f64 * count.saturating_sub(1) as f64 / n.saturating_sub(1).max(1) as f64
            };
            let j = position.round() as usize;
            let height = present.filter(|mask| mask.len() == count && count > n && n > 1).and_then(|mask| {
                (0..=reach).find_map(|d| {
                    [j.checked_sub(d), j.checked_add(d)]
                        .into_iter()
                        .flatten()
                        .find(|&k| mask.as_bytes().get(k) == Some(&b'1'))
                })
            });
            (j, height.unwrap_or(j))
        })
        .collect();
    json!(indices)
}

#[cfg(test)]
mod tests {
    use super::*;
    fn ask(question: Value) -> Value {
        let reply: Value = serde_json::from_str(&crate::answer(&json!({"trails":question}).to_string())).unwrap();
        assert!(reply.get("wrong").is_none(), "{reply}");
        reply["is"].clone()
    }

    fn network(request: &Value) -> Value {
        ask(json!({"network": request}))
    }

    #[test]
    fn an_unroutable_network_still_answers_each_start() {
        let mut q = json!({
            "op":"times", "kmh":0, "starts":[[0,0],[1,1]], "to":[0,0],
            "levels":[0], "ways":[], "lifts":[]
        });
        assert_eq!(network(&q), json!([null, null]));
        q["op"] = json!("reach");
        let empty = json!({"km":0., "downKm":0., "lifts":[]});
        assert_eq!(network(&q), json!([empty, empty]));
    }

    #[test]
    fn bike_snaps_follow_direction_and_grade_even_on_one_long_segment() {
        let mut q = json!({
            "op":"routes", "kmh":16, "climb":600, "from":[0.005,0], "to":[0.015,0],
            "levels":[0,1,2], "lifts":[],
            "ways":[{"line":[[0,0,200],[0.02,0,100]],"grade":-1,"path":true,"two":false}]
        });
        let result = network(&q);
        assert_eq!(result.as_array().unwrap().len(), 2);
        assert_eq!(result[0], result[1]);
        let edge = &result[0]["edges"][1];
        assert_eq!(edge["f"], 0);
        assert!((edge["dz"].as_f64().unwrap() + 50.).abs() < 1e-8);
        q["from"] = json!([0.015, 0]);
        q["to"] = json!([0.005, 0]);
        assert_eq!(network(&q), json!([]));
        q["ways"][0]["two"] = json!(true);
        assert_eq!(network(&q)[0]["edges"][1]["f"], 0);
    }

    #[test]
    fn ski_links_do_not_chain_and_grade_exclusions_remove_transfer_vertices() {
        let mut q = json!({
            "op":"routes", "kmh":25, "from":[0,0], "to":[0.02,0], "levels":[1,2], "lifts":[],
            "ways":[
                {"line":[[0,0,0],[0.01,0,0]],"grade":1,"two":false},
                {"line":[[0.0103,0,0],[0.01031,0,0]],"grade":2,"two":false},
                {"line":[[0.0106,0,0],[0.02,0,0]],"grade":1,"two":false}
            ]
        });
        let result = network(&q);
        assert_eq!(result.as_array().unwrap().len(), 1);
        let features: Vec<_> =
            result[0]["edges"].as_array().unwrap().iter().map(|e| e["f"].as_i64().unwrap()).collect();
        assert_eq!(features, vec![-1, 0, -1, 1, -1, 2, -1]);
        // A third run goes away from the gap. Two consecutive walks would cross it.
        q["ways"][1]["line"] = json!([[0.0103, 0, 0], [0.0103, 0.01, 0]]);
        assert_eq!(network(&q), json!([]));
        q["op"] = json!("times");
        q["starts"] = json!([[0, 0], [0.0106, 0]]);
        let times = network(&q);
        assert_eq!(times[0], Value::Null);
        assert!(times[1].is_number());
    }

    #[test]
    fn only_a_through_bike_passenger_skips_the_second_boarding_wait() {
        let mut q = json!({
            "op":"routes","kmh":16,"climb":600,"from":[0,0],"to":[0.02,0],"levels":[1],"ways":[],
            "lifts":[
                {"kind":"gondola","name":"A","line":[[0,0],[0.01,0]],"joined":false,"seconds":100},
                {"kind":"gondola","name":"A","line":[[0.01,0],[0.02,0]],"joined":true,"seconds":100}
            ]
        });
        let both = network(&q);
        assert_eq!(both[0]["seconds"], 440.);
        assert_eq!(both[0]["edges"][2]["j"], true);
        q["from"] = json!([0.01, 0]);
        assert_eq!(network(&q)[0]["seconds"], 340.);
        q["from"] = json!([0.02, 0]);
        q["to"] = json!([0, 0]);
        let down = network(&q);
        assert_eq!(down[0]["seconds"], 440.);
        assert_eq!(down[0]["edges"][2]["rev"], true);
        q["noDown"] = json!(true);
        assert_eq!(network(&q), json!([]));
    }

    #[test]
    fn station_eligibility_and_reach_use_open_lifts_and_original_feature_numbers() {
        let lift = |name, top, unknown| {
            json!({
                "kind":"gondola","line":[[0,0],[top,0]],"name":name,"unconfirmed":unknown,"joined":false
            })
        };
        let mut q = json!({
            "op":"stations", "kmh":25, "levels":[1], "to":[0.01,0], "starts":[[0,0]], "max":2,
            "lifts":[lift("Außer Betrieb",0.01,false),lift("Closed",0.01,false),lift("A",0.0095,false),
                     lift("B",0.01,true),lift("C",0.012,false)], "waits":[0,null],
            "ways":[{"line":[[0.01,0,0],[0.02,0,0]],"grade":1,"two":false}]
        });
        let tops = network(&q);
        assert_eq!(tops[0], json!({"f":3,"seconds":0.}));
        assert_eq!(tops[1]["f"], 4);
        q["climb"] = json!(600);
        assert_eq!(network(&q), json!([{"f":2,"seconds":0.},{"f":4,"seconds":0.}]));
        q["climb"] = Value::Null;
        q["op"] = json!("reach");
        let reached = network(&q);
        assert_eq!(reached[0]["lifts"], json!([2, 3, 4]));
        assert_eq!(reached[0]["downKm"], 0.);
        assert!(reached[0]["km"].as_f64().unwrap() > 1.);
        q["waits"] = json!([0, null, null, null, null]);
        assert_eq!(network(&q)[0], json!({"km":0., "downKm":0., "lifts":[]}));
    }

    #[test]
    fn parallel_edges_keep_their_slots_at_each_grade() {
        let out = json!([
            [[1, null, -1], [1, 3, 3], [1, 8, 1], [1, 8, 1], [3, -1, -1]],
            [[2, 0, -1]],
            [[1, 0, -1], [3, 4, -1]],
            [],
            []
        ]);
        let out: Graph = serde_json::from_value(out).unwrap();
        let result = paths(&out, 0, 3, vec![0, 1, 2, 3]);
        assert_eq!(result[0], Value::Null);
        assert_eq!(result[1], json!({"seconds":12.,"steps":[[0,2],[1,0],[2,1]]}));
        assert_eq!(result[1], result[2]);
        assert_eq!(result[3], json!({"seconds":7.,"steps":[[0,1],[1,0],[2,1]]}));
        assert_eq!(json!(travel_times(out, 3)), json!([7., 4., 4., 0., null]));
    }

    #[test]
    fn tied_heap_entries_keep_the_legacy_choice_and_stop_at_the_source() {
        let out = json!([[[1, 1, -1], [2, 1, -1], [3, 1, -1]], [], [[4, 1, -1]], [[4, 1, -1]], []]);
        let out: Graph = serde_json::from_value(out).unwrap();
        let run = |src, stop| paths(&out, src, stop, vec![5]);
        assert_eq!(run(0, 4)[0]["steps"], json!([[0, 2], [3, 0]]));
        assert_eq!(run(0, 0)[0], json!({"seconds":0.,"steps":[]}));
        assert_eq!(run(0, 99), json!([null]));
        assert_eq!(run(10, 0), json!([null]));
    }

    #[test]
    fn all_starts_share_one_graph_and_only_boarded_lifts_unlock_more_runs() {
        let out = json!([[[1, 0, 50], [5, -1, 0], [0, 1, 200]], [[2, 2, 750]], [], [], [], [[0, -1, 0]], [], []]);
        let out: ReachGraph = serde_json::from_value(out).unwrap();
        let result = reach(&out, vec![vec![0, 0], vec![1], vec![], vec![99]], 1, 5);
        assert_eq!(result[0], json!({"km":0.95,"downKm":0.2,"lifts":[0]}));
        assert_eq!(result[1], json!({"km":0.75,"downKm":0.75,"lifts":[]}));
        assert_eq!(result[2], json!({"km":0.,"downKm":0.,"lifts":[]}));
        assert_eq!(result[2], result[3]);
    }

    #[test]
    fn riding_pushing_braking_and_smoothing() {
        let result = ask(
            json!({"bike":{"kmh":16,"climb":600,"segments":[[3000,-360,2],[1000,60,3],[1000,60,-1],[0,1,1],[1000,-100,5],[1000,40,3]]}}),
        );
        assert_eq!(result[0], 750.);
        assert_eq!(result[1], result[2]);
        assert_eq!(result[3], 0.);
        assert_eq!(result[4], 1000. / 0.9);
        assert!(result[5].as_f64().unwrap() < result[1].as_f64().unwrap());
        let z = ask(json!({"smooth":[[],[[8,46,1000],[8,46.001,1013],[8,46.001,1013],[8,46.002,1001]]]}));
        assert_eq!(z[1][0], 1000.);
        assert_eq!(z[1][1], z[1][2]);
        assert!((1010.0..1013.).contains(&z[1][1].as_f64().unwrap()));
        assert_eq!(z[1][3], 1001.);
    }

    #[test]
    fn trip_origin_beats_location_and_clock_boundaries_are_inclusive() {
        let start = json!({"bounds":[[0,0,1,1]],"you":[0,0],"trip":[2,1],"margin":0});
        assert_eq!(ask(json!({"start":start})), json!({"outside":true,"on":false}));
        assert_eq!(ask(json!({"buffer":{"seconds":601,"ski":true,"down":true}})), 960.);
        assert_eq!(ask(json!({"buffer":{"seconds":600,"ski":true,"down":false}})), 720.);
        assert_eq!(ask(json!({"liftHours":990})), true);
        assert_eq!(ask(json!({"liftHours":991})), false);
        assert_eq!(ask(json!({"season":4})), true);
        assert_eq!(ask(json!({"season":5})), false);
    }

    #[test]
    fn file_profiles_stay_local_even_with_missing_or_constant_heights() {
        for heights in [json!([]), json!([null, 0, 0]), json!([2, null, 8])] {
            assert_eq!(ask(json!({"profile":{"heights":heights,"imported":true}}))["measure"], false);
        }
        let public = |heights: Value| ask(json!({"profile":{"heights":heights,"imported":false}}));
        assert_eq!(public(json!([1, 1]))["usable"], false);
        assert_eq!(public(json!([1, 2, 3, 4, null]))["measure"], true);
        assert_eq!(public(json!([1, 2, 3, 4, null, 5]))["measure"], false);
        assert_eq!(
            ask(json!({"climb":{"heights":[500,502,null,503,501,492.5],"noise":3}})),
            json!({"up":3.0,"down":11.0})
        );
        assert_eq!(ask(json!({"minutes":{"km":4,"up":300,"down":500}})), 150.);
    }

    #[test]
    fn title_thinning_and_join_preserve_nested_names_heights_and_orientation() {
        assert_eq!(
            ask(json!({"title":" Tour (Alp (Ost)  -  Mitte - Tal) "})),
            json!({"name":"Tour","stretch":"Alp (Ost) – Mitte – Tal"})
        );
        assert_eq!(ask(json!({"title":"Säntis (2502 m)"}))["stretch"], "");
        assert_eq!(ask(json!({"thin":{"count":7,"max":3,"present":"0010100"}})), json!([[0, 2], [3, 2], [6, 4]]));
        assert_eq!(ask(json!({"thin":{"count":7,"max":1}})), json!([[0, 0]]));
        assert_eq!(
            ask(json!({"join":[[[2,0],[3,0]],[[4,0],[3,0]],[[2,0],[1,0]],[[0,0],[1,0]]]})),
            json!([{"index":3,"reverse":false},{"index":2,"reverse":true},{"index":0,"reverse":false},{"index":1,"reverse":true}])
        );
    }

    #[test]
    fn strict_minute_saving_and_station_distance() {
        let routes = json!([[500, 1.0], [440, 2], [439, 3], [340, 3], [320, 2], [300, 4]]);
        assert_eq!(ask(json!({"options":{"ski":true,"routes":routes}})), json!([0, 2, 4]));
        assert_eq!(ask(json!({"options":{"ski":false,"routes":routes}})), json!([0, 2, 5]));
        assert_eq!(station_indices(&[[0., 0.], [0., 0.0008], [0., 0.001], [0., 0.002]], 2), vec![0, 2]);
        assert_eq!(ask(json!({"tops":[63,62,62,64]})), json!([1, 2, 0]));
    }

    #[test]
    fn overlap_priority_explicit_start_and_load_failure() {
        let a = json!([0, 0, 5, 5]);
        let b = json!([3, 3, 4, 4]);
        assert_eq!(
            ask(
                json!({"rank":{"point":[3,3],"areas":[{"bounds":a},{"bounds":b},{"bounds":a,"distance":5},{"bounds":b,"distance":5},{"bounds":b,"distance":5}]}})
            ),
            json!([3, 4, 2, 1, 0])
        );
        let mut q = json!({"areas":{"near":[b,a],"lost":[],"you":[1,1],"margin":0}});
        assert_eq!(ask(q.clone()), json!({"order":[1,0],"attempts":1,"fallback":1,"from":true}));
        q["areas"]["start"] = json!([6, 6]);
        assert_eq!(ask(q.clone()), json!({"order":[],"attempts":0,"fallback":0,"from":true}));
        q["areas"]["start"] = json!([1, 1]);
        q["areas"]["lost"] = json!([a]);
        assert_eq!(ask(q), json!({"order":[1],"attempts":1,"fallback":null,"from":true}));
    }

    #[test]
    fn first_sound_arrival_and_a_via_before_the_valley() {
        let mut q = json!({"first":{"at":50,"journeys":[
            {"departure":49,"arrival":51,"eligible":true},{"departure":51,"arrival":53,"eligible":false},
            {"departure":50,"arrival":60,"eligible":true},{"departure":0,"arrival":10,"walk":10,"eligible":true}]}});
        assert_eq!(ask(q.clone())["index"], 2);
        q["first"]["at"] = json!(51);
        assert_eq!(ask(q), json!({"index":3,"arrival":61.0}));
        let mut c = json!({"cable":[[{"cable":false},{"cable":true}],[{},{"cable":true},{},{"cable":true,"stops":[false,true]},{"cable":false}]]});
        assert_eq!(ask(c.clone()), json!({"index":1,"end":3,"via":false}));
        c["cable"][1][2]["via"] = json!(true);
        assert_eq!(ask(c)["via"], true);
    }
}
