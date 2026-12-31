//! Route construction runs when the itinerary changes. Advancing a follower
//! only moves a cut along measured geometry. It never rebuilds the journey.
use super::*;
use crate::camera::lon_lat;
use crate::layers::Frame;
use kante_line::LineMode;
use kante_tunnel::{Ends, Tunnel};
use kante_works::Goes;
use paint::{disc, rgba, ribbon, stroke};

#[derive(Default, Deserialize)]
#[serde(default)]
pub(super) struct Progress {
    step: Option<usize>,
    km: f64,
    fraction: Option<f64>,
    focus: Option<usize>,
}

impl Progress {
    fn strength(&self, step: usize) -> f64 {
        if self.focus.is_none_or(|i| i == step) {
            1.
        } else {
            0.4
        }
    }
}

#[derive(Default, Deserialize)]
#[serde(default)]
pub(super) struct Call {
    pub at: Point,
    pub name: String,
    pub id: String,
    pub platform: String,
    pub noun: Noun,
}
/// What the platforms of a line are called.
#[derive(Clone, Copy, Default, Deserialize, PartialEq, Debug)]
#[serde(rename_all = "lowercase")]
pub(super) enum Noun {
    #[default]
    Platform,
    Bay,
    Pier,
}
#[derive(Deserialize)]
pub(super) struct Change {
    pub at: Point,
    pub from: f64,
    pub to: f64,
    /// Stairs, escalator, lift or ramp.
    pub way: String,
    #[serde(skip)]
    pub art: paint::Art,
}
pub(super) fn level(number: f64) -> String {
    (number as f32).to_string().replace('-', "−")
}

/// A stretch of a ride between two changes of surface and tunnel. A portal is
/// one that was found; without it the tracks beside may just not be known.
struct Rail {
    path: Vec<Point>,
    under: bool,
    /// At its end.
    portal: bool,
}

#[derive(Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
pub(super) struct Leg {
    pub step: usize,
    /// ride, walk or friend.
    pub kind: String,
    /// The planner's record of it. What else is here is then taken from that, but for a path of the host's own.
    pub ride: Option<trip::Ride>,
    #[serde(deserialize_with = "trip::record")]
    pub walk: Option<trip::Walk>,
    pub path: Vec<Point>,
    pub color: Option<u32>,
    pub calls: Vec<Call>,
    pub approx: bool,
    pub approx_start: Option<usize>,
    pub approx_end: Option<usize>,
    pub levels: Vec<Option<f64>>,
    /// The levels of the station and their heights in metres, from the lowest, where floors are drawn at their heights.
    pub storeys: Option<Vec<(f64, f64)>>,
    pub covered: Vec<(usize, usize, bool)>,
    pub changes: Vec<Change>,
    pub door: Option<Point>,
    /// Stretches (first and last point) that a station model draws on their own floors.
    pub raised: Vec<(usize, usize)>,
    pub done: bool,
    pub waiting: bool,
    pub detached: bool,
    /// Metres over the street at each point.
    #[serde(skip)]
    pub heights: Vec<f64>,
    /// What drives there, on a way that is known.
    #[serde(skip)]
    pub mode: Option<LineMode>,
    /// It hangs on a rope.
    #[serde(skip)]
    pub roped: bool,
    #[serde(skip)]
    pub on_tracks: bool,
    /// Of a path of the host's own that it laid on surveyed tracks, for each point whether what leads to it is in a tunnel
    /// (1), on a bridge (2) or neither (0). Under a mountain those tracks lie up to 45 m beside the map's tunnels.
    pub bores: Vec<u8>,
    /// Where it is in a tunnel, as shares of the way's length on the map.
    #[serde(skip)]
    pub tunnels: Vec<(f64, f64)>,
    /// One is on board already, and stays on board.
    #[serde(skip)]
    pub through: bool,
    #[serde(skip)]
    pub goes_on: bool,
}

/// Whether the lines go into their tunnels, or are seen whole where a journey is looked at from far away.
#[derive(Clone, Copy, PartialEq)]
pub(super) enum Ground {
    Tunnels,
    Whole,
    /// The host lays them on a ground of its own. Which way a walk goes is still shown here.
    Laid,
}
#[derive(Clone, Copy, Debug, PartialEq)]
enum Style {
    Friend,
    /// How deep in a tunnel, 0 to 1.
    Ride(f64),
    Raised,
    Walk,
    Guess,
    Covered,
    Under,
}
struct Line {
    leg: Leg,
    /// Which of the told legs it is, and its looks from point to point of that one's way.
    told: usize,
    runs: Vec<(usize, usize, Style)>,
    /// The steps from the rail to the platform before it, and from the platform to the rail after it.
    joins: [Option<[Point; 2]>; 2],
    points: Vec<DVec2>,
    /// How high each lies, in the measure of the world.
    high: Vec<f64>,
    /// Dots keep their places on the ground when the camera moves or tilts.
    along: Vec<f64>,
    km: Vec<f64>,
    style: Vec<Style>,
    stops: Vec<(f64, f64)>,
    transfer: Option<usize>,
    levels: Vec<(String, f64)>,
    under: Vec<Under>,
    /// In the measure of the world.
    metre: f64,
}
#[derive(Default)]
pub(super) struct Route(Vec<Line>);

pub(super) fn distances(path: &[Point], start: f64) -> Vec<f64> {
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
/// Over the first metres behind a portal a ride turns from its full colour into the soft one of a tunnel.
const RAMP_KM: f64 = 0.04;
/// The first and last point of a stretch under the ground, and whether it comes out at either.
type Under = (usize, usize, [bool; 2]);
fn tunnels(rail: &[Rail]) -> (Vec<Point>, Vec<Style>, Vec<Under>) {
    let mut path: Vec<Point> = vec![];
    let mut style = vec![];
    let mut under = vec![];
    // (says where the point is)
    let mut add = |p, deep| {
        if path.last().is_some_and(|q| *q != p) {
            style.push(Style::Ride(deep));
        } else if !path.is_empty() {
            return path.len() - 1;
        }
        path.push(p);
        path.len() - 1
    };
    for (k, part) in rail.iter().enumerate() {
        if !part.under || part.path.len() < 2 {
            for &p in &part.path {
                add(p, 0.);
            }
            continue;
        }
        let (from, to) = (k > 0 && rail[k - 1].portal, part.portal);
        let km = distances(&part.path, 0.);
        let total = km[km.len() - 1];
        let mut cuts = km.clone();
        for d in (1..=8).map(|i| RAMP_KM * f64::from(i) / 8.).filter(|&d| d < total) {
            cuts.extend(from.then_some(d));
            cuts.extend(to.then_some(total - d));
        }
        cuts.sort_by(f64::total_cmp);
        let first = add(part.path[0], 0.);
        let mut last = first;
        let mut seg = 0;
        for pair in cuts.windows(2).filter(|p| p[1] - p[0] > 1e-7) {
            while seg + 2 < km.len() && km[seg + 1] < pair[1] - 1e-9 {
                seg += 1;
            }
            let t = ((pair[1] - km[seg]) / (km[seg + 1] - km[seg]).max(1e-12)).min(1.);
            let (a, b) = (DVec2::from(part.path[seg]), DVec2::from(part.path[seg + 1]));
            let middle = (pair[0] + pair[1]) / 2.;
            let near = if from { middle } else { f64::INFINITY }.min(if to { total - middle } else { f64::INFINITY });
            let near = (near / RAMP_KM).min(1.);
            last = add(a.lerp(b, t).to_array(), near * near * (3. - 2. * near));
        }
        under.push((first, last, [from, to]));
    }
    (path, style, under)
}
/// A way with its tunnels in shares of its length, cut at their mouths. Where it only starts or ends below there is no portal.
fn cut(path: &[Point], shares: &[(f64, f64)]) -> Vec<Rail> {
    let points = path.iter().map(|p| world(*p)).collect::<Vec<_>>();
    let mut along = vec![0.];
    for p in points.windows(2) {
        along.push(along.last().unwrap() + p[0].distance(p[1]));
    }
    let all = *along.last().unwrap();
    if all <= 0. || shares.is_empty() {
        return vec![];
    }
    let piece = |from: f64, to: f64| {
        let at = |share: f64| {
            let d = share * all;
            let i = along.partition_point(|&a| a < d).clamp(1, path.len() - 1);
            let t = ((d - along[i - 1]) / (along[i] - along[i - 1]).max(1e-15)).clamp(0., 1.);
            DVec2::from(path[i - 1]).lerp(DVec2::from(path[i]), t).to_array()
        };
        let inner = path.iter().zip(&along).filter(|&(_, &a)| a > from * all && a < to * all).map(|(p, _)| *p);
        std::iter::once(at(from)).chain(inner).chain([at(to)]).collect::<Vec<_>>()
    };
    let mut out: Vec<Rail> = vec![];
    let mut done = 0.;
    for &(from, to) in shares {
        let (from, to) = (from.clamp(done, 1.), to.min(1.));
        if to <= from {
            continue;
        }
        if from > done {
            out.push(Rail { path: piece(done, from), under: false, portal: true });
        }
        out.push(Rail { path: piece(from, to), under: true, portal: to < 1. });
        done = to;
    }
    if done < 1. {
        out.push(Rail { path: piece(done, 1.), under: false, portal: false });
    }
    out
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
/// `raised`: with the stretches that are left to a station model as they are, not as they would be drawn.
fn styles(l: &Leg, last: usize, raised: bool) -> Vec<Style> {
    if l.kind == "friend" {
        return vec![Style::Friend; last];
    }
    let start = l.approx_start.filter(|&i| i < last).unwrap_or(0);
    let end = l.approx_end.filter(|&i| i >= start && i <= last).unwrap_or(last);
    let level = |i| l.levels.get(i).copied().flatten().unwrap_or(0.);
    (0..last)
        .map(|i| {
            let cover = l.covered.iter().find(|&&(a, b, _)| a <= i && i < b);
            if raised && l.raised.iter().any(|&(a, b)| a <= i && i < b) {
                Style::Raised
            } else if l.approx || i < start || i >= end {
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
fn runs(l: &Leg) -> Vec<(usize, usize, Style)> {
    let last = l.path.len() - 1;
    let all = if l.kind == "ride" { vec![Style::Ride(0.); last] } else { styles(l, last, false) };
    let mut out: Vec<(usize, usize, Style)> = vec![];
    for (i, style) in all.into_iter().enumerate() {
        match out.last_mut() {
            Some(o) if o.2 == style => o.1 = i + 1,
            _ => out.push((i, i + 1, style)),
        }
    }
    out
}

/// The lines as a host draws them that lays them on a ground of its own, with bridges, tunnels and the levels of a
/// station: which there are and all that is chosen about how they look. Only where they lie is the host's.
#[derive(Serialize)]
pub(super) struct Laid<'a> {
    /// How strong they are behind the traveller.
    past: f64,
    lines: Vec<LaidLine<'a>>,
}
#[derive(Serialize)]
struct LaidLine<'a> {
    /// Which of the legs the host told.
    leg: usize,
    /// From which to which point of its way.
    from: usize,
    to: usize,
    /// Instead of that a short way of its own, before the leg or after it.
    #[serde(skip_serializing_if = "Option::is_none")]
    join: Option<[Point; 2]>,
    /// Where all of the leg is in a tunnel, as shares of its length on the map.
    tunnels: &'a [(f64, f64)],
    /// The lowest first.
    looks: Vec<Look>,
}
#[derive(Serialize)]
struct Look {
    part: &'static str,
    /// On the light map and on the dark one; none: it is not there.
    colors: [Option<u32>; 2],
    /// Points of the screen at some zooms, evenly between them.
    width: Vec<(f64, f64)>,
    /// A dash and the gap after it, in widths.
    #[serde(skip_serializing_if = "Option::is_none")]
    dash: Option<(f64, f64)>,
    round: bool,
    strength: f64,
    order: u32,
}
impl Look {
    fn new(
        part: &'static str,
        colors: [Option<u32>; 2],
        (width, wider): (f64, f64),
        strength: f64,
        order: u32,
    ) -> Self {
        Self { part, colors, width: vec![(10., width), (17., width + wider)], dash: None, round: true, strength, order }
    }
}
/// What a style looks like from near by, for a leg in its colour.
fn looks(style: Style, color: Option<u32>, focus: f64) -> Vec<Look> {
    let ink = INK.map(Some);
    match style {
        Style::Ride(_) => {
            let edge = kante_line::route(color.unwrap_or(ACCENT[0]), true);
            let colors = color.map_or(ACCENT, |c| [c; 2]).map(Some);
            let mut out = vec![Look::new("line", colors, (RIDE, WIDER), focus, 2)];
            if edge.light.or(edge.dark).is_some() {
                out.insert(0, Look::new("edge", [edge.light, edge.dark], (EDGE, WIDER), focus, 1));
            }
            out
        }
        Style::Friend => {
            let mut look = Look::new("line", FRIEND.map(Some), (4., 2.), 1., 0);
            (look.dash, look.round) = (Some((1.6, 1.4)), false);
            vec![look]
        }
        Style::Raised => vec![],
        Style::Walk | Style::Guess | Style::Covered | Style::Under => {
            let mut dots = Look::new("line", ink, (DOT, DOTTER), focus * fade(style), 4);
            dots.dash = Some((0.01, APART));
            let mut out = vec![dots];
            if style == Style::Covered {
                let mut roof = Look::new("roof", ink, (0., 0.), focus * ROOF, 3);
                (roof.width, roof.round) = (vec![(14.9, 0.), (15., 1.), (17., 1.5)], false);
                out.insert(0, roof);
            }
            out
        }
    }
}
impl Route {
    /// The step that is looked at is stronger than the others.
    pub(super) fn laid(&self, progress: &Progress) -> Laid<'_> {
        let mut lines = vec![];
        for line in self.0.iter().filter(|l| !l.leg.waiting) {
            let l = &line.leg;
            let focus = if l.kind == "friend" { 1. } else { progress.strength(l.step) };
            let mut add = |(from, to, style): (usize, usize, Style), join, tunnels| {
                let looks = looks(style, l.color, focus);
                lines.push(LaidLine { leg: line.told, from, to, join, tunnels, looks });
            };
            let (Some(first), Some(last)) = (line.runs.first(), line.runs.last()) else { continue };
            if let Some(join) = line.joins[0] {
                add((0, 0, first.2), Some(join), &[]);
            }
            line.runs.iter().for_each(|run| add(*run, None, &l.tunnels));
            if let Some(join) = line.joins[1] {
                add((last.1, last.1, last.2), Some(join), &[]);
            }
        }
        Laid { past: PAST, lines }
    }
    /// Whether it is looked at as a whole at a zoom, so that the map steps back: all of it or one of its rides, or a walk
    /// from far away. A line without its stops is no more than a hint of a way.
    pub(super) fn is_seen_whole(&self, progress: &Progress, zoom: f64) -> bool {
        let is_ride = |l: &Line| l.leg.kind == "ride" && !l.leg.calls.is_empty();
        let near = match progress.focus.or(progress.step) {
            Some(step) if !self.0.iter().any(|l| l.leg.step == step && is_ride(l)) => 12.,
            _ => 16.5,
        };
        zoom < near && self.0.iter().any(is_ride)
    }
    pub(super) fn is_empty(&self) -> bool {
        self.0.is_empty()
    }
    pub(super) fn build(legs: Vec<Leg>) -> Self {
        let mut lines = vec![];
        let mut previous: Option<(usize, String)> = None;
        let mut starts = FxHashMap::default();
        for (told, mut leg) in legs.into_iter().enumerate() {
            leg.calls.retain(|c| valid(c.at));
            let is_way = leg.path.len() > 1 && leg.path.iter().copied().all(valid);
            let rail = if is_way { cut(&leg.path, &leg.tunnels) } else { vec![] };
            let (bored, deep, mut under) = tunnels(&rail);
            let is_bored = bored.len() > 1;
            if !is_way {
                leg.path = leg.calls.iter().map(|c| c.at).collect();
                leg.approx = true;
            }
            if leg.path.len() < 2 {
                continue;
            }
            let runs = runs(&leg);
            if is_bored {
                leg.path = bored;
            } else {
                under.clear();
            }
            let start = starts.entry(leg.step).or_insert(0.);
            let km = distances(&leg.path, *start);
            if leg.kind != "friend" {
                *start = *km.last().unwrap();
            }
            let points = leg.path.iter().map(|p| world(*p)).collect::<Vec<_>>();
            let style = if leg.kind != "ride" {
                styles(&leg, km.len() - 1, true)
            } else if is_bored {
                deep
            } else {
                vec![Style::Ride(0.); km.len() - 1]
            };
            let mut stops = vec![];
            let mut transfer = None;
            if let (Some(first), Some(last)) = (leg.calls.first(), leg.calls.last()) {
                if let Some((i, id)) = previous {
                    if !id.is_empty() && id == first.id && !leg.through {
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
            leg.changes.iter_mut().for_each(|c| c.art = paint::art(&c.way));
            let levels = leg.changes.iter().map(|c| (level(c.to), position(c.at, &points, &km, km[0]))).collect();
            let metre = 1. / (40_075_016.7 * leg.path[0][1].to_radians().cos());
            lines.push(Line {
                leg,
                told,
                runs,
                joins: [None; 2],
                points,
                high: vec![],
                along: vec![],
                km,
                style,
                stops,
                transfer,
                levels,
                under,
                metre,
            });
        }
        // A short step from the rail to the platform edge. Longer gaps can
        // cross other tracks, so never invent a connecting walk there.
        for i in 1..lines.len() {
            let (before, after) = lines.split_at_mut(i);
            let (a, b) = (&mut before[i - 1], &mut after[0]);
            if a.leg.kind == "friend" || b.leg.kind == "friend" || a.leg.kind == b.leg.kind {
                continue;
            }
            let join = [*a.leg.path.last().unwrap(), b.leg.path[0]];
            let d = metres(join[0], join[1]);
            if !(0.3..=9.).contains(&d) {
                continue;
            }
            if a.leg.kind == "ride" && !b.leg.detached {
                b.joins[0] = Some(join);
                b.points.insert(0, *a.points.last().unwrap());
                b.style.insert(0, b.style[0]);
                b.km.insert(0, b.km[0]);
            } else if b.leg.kind == "ride" {
                a.joins[1] = Some(join);
                a.points.push(b.points[0]);
                a.style.push(*a.style.last().unwrap());
                a.km.push(*a.km.last().unwrap());
            }
        }
        lines.iter_mut().for_each(Line::measure);
        Self(lines)
    }

    #[cfg(test)]
    pub(super) fn lift(&self, line: usize, eye: &Eye<'_>) -> f64 {
        let l = &self.0[line];
        l.lift(eye, l.points[0].lerp(l.points[1], 0.5), l.points[1] - l.points[0]).1 / l.metre
    }
    #[cfg(test)]
    pub(super) fn deep(&self, line: usize) -> Vec<f64> {
        self.0[line].style.iter().filter_map(|s| if let Style::Ride(d) = s { Some(*d) } else { None }).collect()
    }

    /// The stretches of the journey that lie open on the ground, where a host that builds something over it lets them
    /// be seen: longitude, latitude, longitude… of each, and how many points of the screen the widest line takes.
    pub(super) fn open(&self, rides_only: bool) -> (f64, Vec<Vec<f64>>) {
        let mut out: Vec<Vec<f64>> = vec![];
        for line in self.0.iter().filter(|l| !l.leg.waiting) {
            let mut goes_on = false;
            for (pair, style) in line.points.windows(2).zip(&line.style) {
                let is_open = match style {
                    Style::Ride(deep) => *deep < 0.5,
                    Style::Walk | Style::Guess => !rides_only,
                    Style::Friend | Style::Raised | Style::Covered | Style::Under => false,
                };
                if is_open && pair[0] != pair[1] {
                    if !goes_on {
                        out.push(lon_lat(pair[0]).to_vec());
                    }
                    if let Some(last) = out.last_mut() {
                        last.extend(lon_lat(pair[1]));
                    }
                }
                goes_on = is_open && (goes_on || pair[0] != pair[1]);
            }
        }
        ((EDGE + WIDER) * NEAREST, out)
    }

    /// Where a walk begins the trip.
    pub(super) fn start(&self) -> Option<Point> {
        self.0.iter().map(|l| &l.leg).find(|l| l.kind != "friend").filter(|l| l.kind == "walk").map(|l| l.path[0])
    }
    /// The end of a ride that a pin of the trip stands for: a station's may be far from the platform.
    fn pinned(&self, l: &Leg, i: usize, pins: &[Pin]) -> bool {
        let (first, at) = (i == 0, l.calls[i].at);
        let last = i + 1 == l.calls.len() && self.0.iter().all(|o| o.leg.step <= l.step);
        pins.iter().any(|p| {
            let far = match p.id.as_str() {
                "start" => first && l.step == 0,
                "end" => last,
                id if id.starts_with("via") => true,
                _ => return false,
            };
            metres(p.at, at) < if far { 700. } else { 150. }
        })
    }

    #[cfg(test)]
    pub(super) fn line(&self, line: usize) -> Vec<(f64, f64)> {
        let l = &self.0[line];
        l.points.iter().map(|p| p.x).zip(l.high.iter().copied()).collect()
    }

    #[allow(clippy::too_many_arguments)]
    pub(super) fn draw<'a>(
        &'a self,
        v: &View<'_>,
        f: &mut Frame<'_>,
        scene: &mut Scene<'a>,
        progress: &Progress,
        pins: &[Pin],
        words: &'a Words,
        ground: Ground,
    ) {
        for line in &self.0 {
            let l = &line.leg;
            let alpha = progress.strength(l.step);
            let past = l.done || progress.step.is_some_and(|i| i > l.step);
            let cut = if past {
                f64::INFINITY
            } else if progress.step == Some(l.step) {
                progress.fraction.map_or(progress.km, |value| value * line.km.last().unwrap())
            } else {
                -1.
            };
            if !l.waiting {
                line.paint(v, f, alpha, cut, ground);
            }
            let next = (cut > 0.).then(|| line.stops.iter().position(|p| p.0 > cut + 0.03)).flatten();
            let color = l.color.unwrap_or_else(|| v.accent());
            for (i, (c, &(km, z))) in l.calls.iter().zip(&line.stops).enumerate() {
                let last = i + 1 == l.calls.len();
                // (the next leg has the stop where one stays on board)
                if last && l.goes_on {
                    continue;
                }
                let Some(p) = v.point(c.at) else { continue };
                let done = past || (i + 1 < l.calls.len() && cut > 0. && km <= cut + 0.03);
                let end = last || (i == 0 && !l.through);
                let change = i == 0 && line.transfer.is_some_and(|s| progress.step.is_none_or(|k| s >= k));
                let hit = || {
                    let mut h = Hit::new("call", &c.id, c.at, &c.name);
                    h.platform = c.platform.clone();
                    h
                };
                let noun = words.noun(c.noun);
                if i == 0 && !l.through && !done && v.zoom >= 13. && !c.platform.is_empty() {
                    let mut m = Mark::new(p, Icon::Board(noun, &c.platform), 3);
                    m.alpha = alpha;
                    let mut h = hit();
                    h.spoken = format!("{noun} {}", c.platform).trim().into();
                    m.hit = Some(h);
                    scene.marks.push(m);
                }
                let is_next = next == Some(i);
                if v.zoom < z && !is_next {
                    continue;
                }
                let icon = if end && self.pinned(l, i, pins) {
                    Icon::Name(0.)
                } else {
                    Icon::Ride(color, end, change && !done)
                };
                let mut m = Mark::new(p, icon, if end || is_next { 4 } else { 5 });
                m.alpha = alpha * if done { PAST } else { 1. };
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
                        let mut m = Mark::new(p, Icon::Level(c.to > c.from, label, &c.art), 4);
                        m.alpha = alpha * if *km <= cut { PAST } else { 1. };
                        let spoken = words.change(c);
                        if !spoken.is_empty() {
                            let mut h = Hit::new("change", &c.way, c.at, "");
                            h.spoken = spoken;
                            m.hit = Some(h);
                        }
                        scene.marks.push(m);
                    }
                }
            }
        }
    }
}

/// The part of a segment over the ground in sight and before the eye. A line
/// over the whole country spans millions of points at street level.
fn sighted(v: &View<'_>, a: DVec2, b: DVec2) -> Option<(f64, f64)> {
    let (mut lo, mut hi) = (0f64, 1f64);
    let d = b - a;
    for (x, v, l, h) in [(a.x, d.x, v.low.x, v.high.x), (a.y, d.y, v.low.y, v.high.y)] {
        if v == 0. {
            if x < l || x > h {
                return None;
            }
        } else {
            let (p, q) = ((l - x) / v, (h - x) / v);
            lo = lo.max(p.min(q));
            hi = hi.min(p.max(q));
        }
    }
    let before = |t| v.look(a.lerp(b, t)).is_some();
    if lo >= hi || !(before(lo) || before(hi)) {
        return None;
    }
    if before(lo) != before(hi) {
        let front = before(lo);
        let (mut low, mut high) = (lo, hi);
        for _ in 0..24 {
            let mid = (low + high) / 2.;
            if before(mid) == front {
                low = mid;
            } else {
                high = mid;
            }
        }
        (lo, hi) = if front { (lo, low) } else { (high, hi) };
    }
    Some((lo, hi))
}

/// A real stair goes 1.65 m along for each metre up.
const STAIR: f64 = 1.65;
/// Points of the screen between two places where a line asks for the height of the land.
const STEP: f64 = 16.;
/// Metres over the land from which on a hill before that does not hide a way.
const OFF: f64 = 2.;
/// How wide a ride's line is with its edge, and how much wider when seen from near by.
const EDGE: f64 = 9.;
const RIDE: f64 = 6.5;
const WIDER: f64 = 1.5;
/// Lines before the middle of a tilted map are so many times as wide.
const NEAREST: f64 = 1.4;
/// How wide the dots of a walk are, how much wider when seen from near by, and how many times as far apart.
const DOT: f64 = 3.5;
const DOTTER: f64 = 2.5;
const APART: f64 = 1.75;
/// How strong a line is behind the traveller, and the one that joins the dots under a roof.
const PAST: f64 = 0.27;
const ROOF: f64 = 0.6;
/// On the light map and on the dark one.
const FRIEND: [u32; 2] = [0x767676, 0x8e8e8e];
/// Dots are fainter below the ground, and where the way is only a guess.
fn fade(style: Style) -> f64 {
    match style {
        Style::Guess => 0.6,
        Style::Under => 0.5,
        _ => 1.,
    }
}
/// How much of a line is seen through a hill.
const BEHIND: f64 = 0.35;
/// Points of the screen, their nearness and the look of each stretch between them.
#[derive(Default)]
struct Chain {
    points: Vec<(DVec2, f64)>,
    looks: Vec<(f64, f64)>,
}
impl Line {
    /// Lays out the heights of a walk, with its stairs no longer than they need to be, and measures the way.
    fn measure(&mut self) {
        let metre = self.metre;
        if self.leg.heights.len() == self.points.len() {
            self.high = self.leg.heights.iter().map(|h| h * metre).collect();
            for i in (1..self.points.len()).rev() {
                let (a, b, low, high) = (self.points[i - 1], self.points[i], self.high[i - 1], self.high[i]);
                let half = (high - low).abs() * STAIR / 2. / a.distance(b).max(1e-12);
                if half == 0. || half >= 0.5 {
                    continue;
                }
                let (from, to, style) = (self.km[i - 1], self.km[i], self.style[i - 1]);
                for (t, h) in [(0.5 + half, high), (0.5 - half, low)] {
                    self.points.insert(i, a.lerp(b, t));
                    self.high.insert(i, h);
                    self.km.insert(i, from + (to - from) * t);
                    self.style.insert(i, style);
                }
            }
        } else {
            self.high = vec![0.; self.points.len()];
        }
        self.along = vec![0.];
        for i in 1..self.points.len() {
            let way = self.points[i].distance(self.points[i - 1]).hypot(self.high[i] - self.high[i - 1]);
            self.along.push(self.along[i - 1] + way);
        }
    }
    /// The tunnel a stretch is in, as deep as it runs under the land.
    fn tunnel(&self, v: &View<'_>, i: usize) -> Option<Tunnel> {
        let &(first, last, mouths) = self.under.iter().find(|u| u.0 <= i && i < u.1)?;
        let along = self.km[first..=last].iter().map(|km| km * 1000.).collect();
        let ground: Vec<_> = self.points[first..=last].iter().map(|p| v.eye.known(*p)).collect();
        Tunnel::new(along, &ground, Ends { mouths, ..Ends::default() })
    }
    /// Where the way lies that this goes on there, and how far over the land, or under it: a rope, a deck, or the floor of a
    /// short tunnel. It lies where the vehicles go (`vehicles::Sight`).
    fn lift(&self, eye: &Eye<'_>, place: DVec2, toward: DVec2) -> (DVec2, f64) {
        let toward = toward * DVec2::new(1., -1.) / self.metre;
        if let Some(rope) = self.leg.roped.then(|| eye.rope(place, toward)).flatten() {
            return (rope.place, eye.ground(rope.place).map_or(0., |land| (rope.sea - land) * self.metre));
        }
        let goes = match (self.leg.kind.as_str(), self.leg.mode) {
            ("walk", _) => Goes::Path,
            ("ride", Some(LineMode::Bus)) => Goes::Road,
            ("ride", Some(LineMode::Train | LineMode::Tram | LineMode::Cable)) => Goes::Rail,
            _ => return (place, 0.),
        };
        let way = eye.way(place, toward, goes).zip(eye.ground(place)).filter(|_| crate::world::rise(eye) > 0.);
        (place, way.map_or(0., |(way, land)| (way - land) * self.metre))
    }
    fn paint(&self, v: &View<'_>, f: &mut Frame<'_>, alpha: f64, cut: f64, ground: Ground) {
        let has_arrows = v.zoom >= 15.5;
        if ground == Ground::Laid && !(has_arrows && self.leg.kind == "walk") {
            return;
        }
        let z = ((v.zoom - 10.) / 7.).clamp(0., 1.);
        let world = v.camera.world();
        let mut chains: Vec<Chain> = vec![];
        let mut open = false;
        let (mut tested, mut behind) = (f64::NEG_INFINITY, false);
        let mut arrows = vec![];
        // (worked out once for all the stretches of a tunnel, and only if one is in sight)
        let (mut deep, mut deep_to) = (None, 0);
        for (i, pair) in self.points.windows(2).enumerate() {
            let style = match self.style[i] {
                Style::Ride(_) if ground == Ground::Whole => Style::Ride(0.),
                style => style,
            };
            let start = self.along[i] * world;
            let len = self.along[i + 1] * world - start;
            if style == Style::Raised || len <= 0. {
                open &= len <= 0.;
                continue;
            }
            let Some((lo, hi)) = sighted(v, pair[0], pair[1]) else {
                open = false;
                continue;
            };
            if v.eye.has_land() && ground == Ground::Tunnels && i >= deep_to {
                deep = self.tunnel(v, i);
                deep_to =
                    self.under.iter().map(|u| if u.0 <= i { u.1 } else { u.0 }).find(|&e| e > i).unwrap_or(usize::MAX);
            }
            let (low, high) = (self.high[i], self.high[i + 1]);
            let (from, to) = (self.km[i], self.km[i + 1]);
            // (in a station it is on that one's levels)
            let has_ways = low == 0. && high == 0. && deep.is_none();
            let lift = |place| if has_ways { self.lift(&v.eye, place, pair[1] - pair[0]) } else { (place, 0.) };
            // (a hill that hides the valley does not hide the bridge over it)
            let is_hidden = |t: f64| {
                let place = pair[0].lerp(pair[1], t);
                v.eye.is_hidden(place) && lift(place).1 <= OFF * self.metre
            };
            let on = |t: f64| {
                let mut place = pair[0].lerp(pair[1], t);
                let up = match &deep {
                    Some(d) => {
                        let ground = v.eye.known(place);
                        (d.at((from + (to - from) * t) * 1000., ground) - ground.unwrap_or(0.)) * self.metre
                    }
                    None => {
                        let (way, up) = lift(place);
                        place = way;
                        low + (high - low) * t + up
                    }
                };
                let (p, far) = v.look_up(place, up)?;
                Some((p, far.recip().clamp(0.5, NEAREST)))
            };
            let at = ((cut - from) / (to - from).max(1e-12)).clamp(lo, hi);
            for (u, w, opacity) in [(lo, at, PAST), (at, hi, 1.)] {
                if w <= u {
                    continue;
                }
                let (Some(a), Some(b)) = (on(u), on(w)) else {
                    open = false;
                    continue;
                };
                let strength = alpha * opacity;
                // A long stretch follows the land it lies on, in steps as short as the squares of its mesh look.
                let parts =
                    if v.eye.has_land() { ((w - u) * len / STEP * a.1.max(b.1)).ceil().clamp(1., 96.) } else { 1. };
                let place = |part: f64| u + (w - u) * part / parts;
                let ends = (1..=parts as usize).map(|n| place(n as f64));
                if let Style::Ride(deep) = style {
                    if !open || u > 0. && u == lo {
                        chains.push(Chain { points: vec![a], looks: vec![] });
                        tested = f64::NEG_INFINITY;
                    }
                    let chain = chains.last_mut().unwrap();
                    for t in ends {
                        let Some(b) = on(t) else { continue };
                        // Behind a hill it shines through. (That costs a look along the way to the eye: not for every point.)
                        let along = start + len * t;
                        if v.eye.has_land() && deep == 0. && (along - tested) * b.1 >= STEP {
                            tested = along;
                            behind = is_hidden(t);
                        }
                        let look = (strength * if behind && deep == 0. { BEHIND } else { 1. }, deep);
                        // (thousands of points of a long line fall into the same few pixels)
                        if chain.looks.last() != Some(&look) || chain.points.last().unwrap().0.distance(b.0) > 0.7 {
                            chain.points.push(b);
                            chain.looks.push(look);
                        }
                    }
                    open = w == 1. || w < hi;
                    continue;
                }
                let each = |period: f64, draw: &mut dyn FnMut((DVec2, f64), f64)| {
                    let mut pos = ((start + len * u) / period - 0.5).ceil().mul_add(period, period / 2.) - start;
                    while pos < len * w {
                        let is_seen = |_: &_| !is_hidden(pos / len);
                        if let Some(p) = on(pos / len).filter(|p| v.visible(p.0)).filter(is_seen) {
                            draw(p, pos / len);
                        }
                        pos += period;
                    }
                };
                if style == Style::Friend {
                    let width = 4. + 2. * z;
                    let c = rgba(FRIEND[usize::from(v.dark)], 1.);
                    each(3. * width, &mut |(p, near), t| {
                        if let Some(q) = on((t + 1.6 * width / len).min(1.)) {
                            stroke(f, p, q.0, width * near, c);
                        }
                    });
                    continue;
                }
                let width = DOT + DOTTER * z;
                let c = rgba(v.ink(), strength * fade(style));
                let is_laid = ground == Ground::Laid;
                if style == Style::Covered && v.zoom >= 15. && !is_laid {
                    let mut last = a.0;
                    for p in ends.filter_map(on) {
                        stroke(f, last, p.0, 1. + 0.5 * z, rgba(v.ink(), strength * ROOF));
                        last = p.0;
                    }
                }
                if !is_laid {
                    each(width * APART, &mut |(p, near), _| disc(f, p, width / 2. * near, c));
                }
                if has_arrows && style != Style::Guess {
                    let d = (b.0 - a.0).normalize_or_zero();
                    each(70., &mut |(p, _), _| arrows.push((p, d, c, strength)));
                }
            }
        }
        let color = self.leg.color.unwrap_or_else(|| v.accent());
        let edge = kante_line::route(color, true);
        // The whole edge first: at a bend it must not lie over the colour. Deep in a tunnel there is none.
        for (paint, width, deep) in
            [(if v.dark { edge.dark } else { edge.light }, EDGE + WIDER * z, 1.), (Some(color), RIDE + WIDER * z, 0.64)]
        {
            let Some(rgb) = paint else { continue };
            for chain in &chains {
                let colours = chain.looks.iter().map(|l| rgba(rgb, l.0 * (1. - deep * l.1))).collect::<Vec<_>>();
                ribbon(f, &chain.points, &colours, width / 2.);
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
