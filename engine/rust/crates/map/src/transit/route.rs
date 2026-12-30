//! Route construction runs when the itinerary changes. Advancing a follower
//! only moves a cut along measured geometry. It never rebuilds the journey.
use super::*;
use crate::layers::Frame;
use paint::{disc, rgba, stroke};

#[derive(Default, Deserialize)]
#[serde(default)]
pub(super) struct Progress {
    step: Option<usize>,
    km: f64,
    fraction: Option<f64>,
    focus: Option<usize>,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Call {
    at: Point,
    name: String,
    id: String,
    platform: String,
    noun: String,
}
#[derive(Deserialize)]
struct Change {
    at: Point,
    from: f64,
    to: f64,
    way: String,
}

#[derive(Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
pub(super) struct Leg {
    step: usize,
    kind: String,
    path: Vec<Point>,
    color: Option<u32>,
    calls: Vec<Call>,
    approx: bool,
    approx_start: Option<usize>,
    approx_end: Option<usize>,
    levels: Vec<Option<f64>>,
    covered: Vec<(usize, usize, bool)>,
    changes: Vec<Change>,
    door: Option<Point>,
    // Intervals in fractions of the measured route, in travel order.
    tunnels: Vec<[f64; 2]>,
    done: bool,
    waiting: bool,
    detached: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Style {
    Friend,
    Ride,
    Tunnel,
    Walk,
    Guess,
    Covered,
    Under,
}
struct Line {
    leg: Leg,
    points: Vec<DVec2>,
    km: Vec<f64>,
    style: Vec<Style>,
    stops: Vec<(f64, f64)>,
    transfer: Option<usize>,
    levels: Vec<(String, f64)>,
}
#[derive(Default)]
pub(super) struct Route(Vec<Line>);

fn distances(path: &[Point], start: f64) -> Vec<f64> {
    let mut km = vec![start];
    for p in path.windows(2) {
        km.push(km.last().unwrap() + metres(p[0], p[1]) / 1000.);
    }
    km
}
fn position(at: Point, path: &[DVec2], km: &[f64], from: f64) -> f64 {
    let p = world(at);
    let mut best = f64::INFINITY;
    let mut result = from;
    for (i, pair) in path.windows(2).enumerate() {
        if km[i + 1] < from {
            continue;
        }
        let d = pair[1] - pair[0];
        let t = ((p - pair[0]).dot(d) / d.length_squared().max(1e-24)).clamp(0., 1.);
        let dist = (pair[0] + t * d).distance_squared(p);
        let along = km[i] + (km[i + 1] - km[i]) * t;
        if dist < best && along >= from {
            result = along;
            best = dist;
        }
    }
    result
}
fn show_at(calls: &[Call], i: usize) -> f64 {
    let last = calls.len() - 1;
    let p = calls[i].at;
    let end = i == 0 || i == last;
    let d = if end {
        metres(calls[0].at, calls[last].at)
    } else {
        metres(calls[i - 1].at, p).min(metres(calls[i + 1].at, p))
    };
    if end && d < 1. {
        return 0.;
    }
    ((if end { 16. } else { 24. }) * 78_271.52 * p[1].to_radians().cos() / d.max(1.)).log2().ceil().min(16.)
}
fn styles(l: &Leg, km: &[f64]) -> Vec<Style> {
    let last = km.len() - 1;
    if l.kind == "friend" {
        return vec![Style::Friend; last];
    }
    if l.kind == "ride" {
        return km
            .windows(2)
            .map(|p| {
                let t = ((p[0] + p[1]) * 0.5 - km[0]) / (km[last] - km[0]).max(1e-9);
                if l.tunnels.iter().any(|&[a, b]| t >= a && t < b) {
                    Style::Tunnel
                } else {
                    Style::Ride
                }
            })
            .collect();
    }
    let start = l.approx_start.filter(|&i| i < last).unwrap_or(0);
    let end = l.approx_end.filter(|&i| i >= start && i <= last).unwrap_or(last);
    let level = |i| l.levels.get(i).copied().flatten().unwrap_or(0.);
    (0..last)
        .map(|i| {
            let cover = l.covered.iter().find(|&&(a, b, _)| a <= i && i < b);
            if l.approx || i < start || i >= end {
                Style::Guess
            } else if level(i) < 0. || level(i + 1) < 0. || cover.is_some_and(|c| c.2) {
                Style::Under
            } else if cover.is_some() {
                Style::Covered
            } else {
                Style::Walk
            }
        })
        .collect()
}
impl Route {
    pub(super) fn is_empty(&self) -> bool {
        self.0.is_empty()
    }
    pub(super) fn build(legs: Vec<Leg>) -> Self {
        let mut lines = vec![];
        let mut previous: Option<(usize, String)> = None;
        let mut starts = FxHashMap::default();
        for mut leg in legs {
            leg.calls.retain(|c| valid(c.at));
            if leg.path.len() < 2 || !leg.path.iter().copied().all(valid) {
                leg.path = leg.calls.iter().map(|c| c.at).collect();
                leg.approx = true;
            }
            if leg.path.len() < 2 {
                continue;
            }
            let start = starts.entry(leg.step).or_insert(0.);
            let km = distances(&leg.path, *start);
            if leg.kind != "friend" {
                *start = *km.last().unwrap();
            }
            let points = leg.path.iter().map(|p| world(*p)).collect::<Vec<_>>();
            let style = styles(&leg, &km);
            let mut stops = vec![];
            let mut transfer = None;
            if let (Some(first), Some(last)) = (leg.calls.first(), leg.calls.last()) {
                if let Some((i, id)) = previous {
                    if !id.is_empty() && id == first.id {
                        transfer = Some(i);
                    }
                }
                previous = Some((leg.step, last.id.clone()));
                let mut from = km[0];
                for (i, c) in leg.calls.iter().enumerate() {
                    from = position(c.at, &points, &km, from);
                    stops.push((from, show_at(&leg.calls, i)));
                }
            }
            let levels = leg
                .changes
                .iter()
                .map(|c| (c.to.to_string().replace('-', "−"), position(c.at, &points, &km, km[0])))
                .collect();
            lines.push(Line { leg, points, km, style, stops, transfer, levels });
        }
        // A short step from the rail to the platform edge. Longer gaps can
        // cross other tracks, so never invent a connecting walk there.
        for i in 1..lines.len() {
            let (before, after) = lines.split_at_mut(i);
            let (a, b) = (&mut before[i - 1], &mut after[0]);
            if a.leg.kind == "friend" || b.leg.kind == "friend" || a.leg.kind == b.leg.kind {
                continue;
            }
            let d = metres(*a.leg.path.last().unwrap(), b.leg.path[0]);
            if !(0.3..=9.).contains(&d) {
                continue;
            }
            if a.leg.kind == "ride" && !b.leg.detached {
                b.points.insert(0, *a.points.last().unwrap());
                b.style.insert(0, b.style[0]);
                b.km.insert(0, b.km[0]);
            } else if b.leg.kind == "ride" {
                a.points.push(b.points[0]);
                a.style.push(*a.style.last().unwrap());
                a.km.push(*a.km.last().unwrap());
            }
        }
        Self(lines)
    }

    pub(super) fn draw<'a>(
        &'a self,
        v: &View<'_>,
        f: &mut Frame<'_>,
        scene: &mut Scene<'a>,
        progress: &Progress,
        pins: &[Pin],
    ) {
        for line in &self.0 {
            let l = &line.leg;
            let focus = progress.focus.is_none_or(|i| i == l.step);
            let alpha = if focus { 1. } else { 0.4 };
            let past = l.done || progress.step.is_some_and(|i| i > l.step);
            let cut = if past {
                f64::INFINITY
            } else if progress.step == Some(l.step) {
                progress.fraction.map_or(progress.km, |value| value * line.km.last().unwrap())
            } else {
                -1.
            };
            if !l.waiting {
                line.paint(v, f, alpha, cut);
            }
            let next = (cut > 0.).then(|| line.stops.iter().position(|p| p.0 > cut + 0.03)).flatten();
            let color = l.color.unwrap_or_else(|| v.accent());
            for (i, (c, &(km, z))) in l.calls.iter().zip(&line.stops).enumerate() {
                let Some(p) = v.point(c.at) else { continue };
                let done = past || (i + 1 < l.calls.len() && cut > 0. && km <= cut + 0.03);
                let end = i == 0 || i + 1 == l.calls.len();
                let change = i == 0 && line.transfer.is_some_and(|s| progress.step.is_none_or(|k| s >= k));
                let hit = || {
                    let mut h = Hit::new("call", &c.id, c.at, &c.name);
                    h.platform = c.platform.clone();
                    h
                };
                if i == 0 && !done && v.zoom >= 13. && !c.platform.is_empty() {
                    let mut m = Mark::new(p, Icon::Board(&c.noun, &c.platform), 3);
                    m.alpha = alpha;
                    m.hit = Some(hit());
                    scene.marks.push(m);
                }
                let is_next = next == Some(i);
                if v.zoom < z && !is_next {
                    continue;
                }
                let mut m = Mark::new(p, Icon::Ride(color, end, change && !done), if end || is_next { 4 } else { 5 });
                m.alpha = alpha * if done { 0.27 } else { 1. };
                m.hit = Some(hit());
                if !done
                    && !change
                    && (end || is_next || (next.is_none() && v.zoom >= 14.))
                    && !pins.iter().any(|pin| !pin.name.is_empty() && metres(pin.at, c.at) < 80.)
                {
                    let prefix = l.calls[0]
                        .name
                        .split_once(", ")
                        .map(|(town, _)| format!("{town}, "))
                        .filter(|town| l.calls.last().unwrap().name.starts_with(town));
                    m.label(
                        c.name.strip_prefix(prefix.as_deref().unwrap_or("")).unwrap_or(&c.name),
                        if end {
                            14.
                        } else if is_next {
                            13.
                        } else {
                            12.
                        },
                    );
                }
                scene.marks.push(m);
            }
            if v.zoom >= 15. {
                if let Some(p) = l.door.and_then(|at| v.point(at)) {
                    scene.marks.push(Mark::new(p, Icon::Door, 5));
                }
            }
            if v.zoom >= 16. {
                for (c, (label, km)) in l.changes.iter().zip(&line.levels) {
                    if let Some(p) = v.point(c.at) {
                        let mut m = Mark::new(p, Icon::Level(c.to > c.from, label, &c.way), 4);
                        m.alpha = alpha * if *km <= cut { 0.27 } else { 1. };
                        scene.marks.push(m);
                    }
                }
            }
        }
    }
}

// Clip before enumerating dots. A country-wide line at street zoom can span
// millions of pixels even when only its final metre is on screen.
fn clip(p: DVec2, d: DVec2, size: DVec2) -> Option<(f64, f64)> {
    let (mut a, mut b) = (0f64, 1f64);
    for (x, v, h) in [(p.x, d.x, size.x), (p.y, d.y, size.y)] {
        if v.abs() < 1e-9 {
            if x < -16. || x > h + 16. {
                return None;
            }
        } else {
            let (l, r) = ((-16. - x) / v, (h + 16. - x) / v);
            a = a.max(l.min(r));
            b = b.min(l.max(r));
        }
    }
    (a < b).then_some((a, b))
}
impl Line {
    fn paint(&self, v: &View<'_>, f: &mut Frame<'_>, alpha: f64, cut: f64) {
        let z = ((v.zoom - 10.) / 7.).clamp(0., 1.);
        let color = self.leg.color.unwrap_or_else(|| v.accent());
        let edge = kante_line::route(color, true);
        let edge = if v.dark { edge.dark } else { edge.light };
        let mut phase = 0.;
        let mut arrows = vec![];
        for (i, pair) in self.points.windows(2).enumerate() {
            // A long segment may cross the near plane, with one endpoint
            // behind the eye. Clip it to the visible ground before projecting.
            let (a, b, from, to) = match (v.see(pair[0]), v.see(pair[1])) {
                (Some(a), Some(b)) => (a, b, self.km[i], self.km[i + 1]),
                (None, None) => continue,
                _ => {
                    let extent = v.camera.far() * 6.;
                    let start = (pair[0] - v.camera.middle) * v.camera.world() + extent;
                    let delta = (pair[1] - pair[0]) * v.camera.world();
                    let Some((lo, hi)) = clip(start, delta, DVec2::splat(2. * extent)) else { continue };
                    let mut low = lo;
                    let mut high = hi;
                    let point = |t| v.see(pair[0].lerp(pair[1], t));
                    let front = point(lo).is_some();
                    if front != point(hi).is_some() {
                        for _ in 0..24 {
                            let mid = (low + high) * 0.5;
                            if point(mid).is_some() == front {
                                low = mid;
                            } else {
                                high = mid;
                            }
                        }
                        if front {
                            high = low;
                            low = lo;
                        } else {
                            low = high;
                            high = hi;
                        }
                    }
                    let (Some(a), Some(b)) = (point(low), point(high)) else { continue };
                    let km = |t| self.km[i] + t * (self.km[i + 1] - self.km[i]);
                    (a, b, km(low), km(high))
                }
            };
            let d = b - a;
            let len = d.length();
            if len < 0.001 {
                continue;
            }
            let start = phase;
            phase += len;
            let Some((lo, hi)) = clip(a, d, v.camera.size) else { continue };
            let style = self.style[i];
            let at = ((cut - from) / (to - from).max(1e-12)).clamp(lo, hi);
            for (u, w, opacity) in [(lo, at, 0.27), (at, hi, 1.)] {
                if w <= u {
                    continue;
                }
                let (p, q) = (a + d * u, a + d * w);
                let strength = alpha * opacity;
                let each = |period: f64, draw: &mut dyn FnMut(DVec2, f64)| {
                    let mut pos = ((start + len * u) / period - 0.5).ceil().mul_add(period, period / 2.) - start;
                    while pos < len * w {
                        draw(a + d * (pos / len), ((len * w - pos) / len).min(period / len));
                        pos += period;
                    }
                };
                match style {
                    Style::Friend => {
                        let width = 4. + 2. * z;
                        each(3. * width, &mut |p, t| {
                            stroke(
                                f,
                                p,
                                p + d * t.min(1.6 * width / len),
                                width,
                                rgba(if v.dark { 0x8e8e8e } else { 0x767676 }, 1.),
                            )
                        });
                    }
                    Style::Ride | Style::Tunnel => {
                        let opacity = strength * if style == Style::Tunnel { 0.36 } else { 1. };
                        for (paint, width) in [(edge, 9. + 1.5 * z), (Some(color), 6.5 + 1.5 * z)] {
                            if let Some(rgb) = paint {
                                let c = rgba(rgb, opacity);
                                stroke(f, p, q, width, c);
                                disc(f, p, width / 2., c);
                                disc(f, q, width / 2., c);
                            }
                        }
                    }
                    _ => {
                        let width = 3.5 + 2.5 * z;
                        let c = rgba(
                            v.ink(),
                            strength
                                * match style {
                                    Style::Guess => 0.6,
                                    Style::Under => 0.5,
                                    _ => 1.,
                                },
                        );
                        if style == Style::Covered && v.zoom >= 15. {
                            stroke(f, p, q, 1. + 0.5 * z, rgba(v.ink(), strength * 0.6));
                        }
                        each(width * 1.75, &mut |p, _| disc(f, p, width / 2., c));
                        if v.zoom >= 15.5 && style != Style::Guess {
                            each(70., &mut |p, _| arrows.push((p, d / len, c, strength)));
                        }
                    }
                }
            }
        }
        for (p, d, c, alpha) in arrows {
            disc(f, p, 6.5, rgba(v.paper(), alpha));
            for sign in [-1., 1.] {
                stroke(f, p - d * 1.5 + d.perp() * sign * 3.5, p + d * 2.5, 2., c);
            }
        }
    }
}
