//! A hike's line and figures: how long and how high it is, in parts where a file's recording paused, and as it is kept.
use super::wire::{Profile, Row, Sample, Sign, Tier};
use crate::geo::{dist_km, Place};
use crate::sports::area::is_place;
use crate::sports::wire::Ll;
use serde_json::{json, Value};
use std::collections::VecDeque;

/// Points kept of a file, and of its height profile.
pub(super) const MAX_POINTS: usize = 1500;
pub(super) const MAX_SAMPLES: usize = 300;
/// Nearer than this, the end of one part and the start of the next are one place (km).
const LEAST_GAP_KM: f64 = 0.005;
/// What goes up and down by less is the measuring (m).
const NOISE_M: f64 = 3.;

#[derive(Clone, Copy, Debug, PartialEq)]
pub(super) struct Point {
    pub ll: Ll,
    /// The file's own height (m).
    pub height: Option<f64>,
}
/// A line with the way between its parts, which nobody walked (km), and where the parts after the first one begin. (Hikes kept before the apps wrote
/// this have only the gap.)
#[derive(Clone, Debug, Default, PartialEq)]
pub(super) struct Trail {
    pub points: Vec<Point>,
    pub gap: f64,
    pub starts: Vec<usize>,
}
#[derive(Clone, Debug, Default, PartialEq)]
pub(super) struct Hike {
    pub id: String,
    pub name: String,
    pub stretch: String,
    pub trail: Trail,
}

/// A height from outside. None: there is no such place on Earth, as with a watch's "1e20".
pub(super) fn sound_height(h: f64) -> Option<f64> {
    (-500.0..=10_000.).contains(&h).then_some(h)
}
pub(super) fn km(a: Ll, b: Ll) -> f64 {
    dist_km(Place { lat: a[1], lon: a[0] }, Place { lat: b[1], lon: b[0] })
}
/// How far each point is from the first one.
fn along(line: impl Iterator<Item = Ll>) -> Vec<f64> {
    let (mut all, mut before) = (0., None);
    line.map(|p| {
        all += before.replace(p).map_or(0., |b| km(b, p));
        all
    })
    .collect()
}
fn length(line: impl Iterator<Item = Ll>) -> f64 {
    along(line).last().copied().unwrap_or(0.)
}
/// The segment of `at` that holds `km`: its end, from 1 on.
fn segment(at: &[f64], km: f64) -> usize {
    at.partition_point(|a| *a < km).clamp(1, (at.len() - 1).max(1))
}
fn slices<'a, T>(all: &'a [T], starts: &'a [usize]) -> impl Iterator<Item = &'a [T]> {
    let from = std::iter::once(0).chain(starts.iter().copied());
    from.zip(starts.iter().copied().chain([all.len()])).map(|(a, b)| &all[a..b])
}

impl Trail {
    pub(super) fn parts(&self) -> impl Iterator<Item = &[Point]> {
        slices(&self.points, &self.starts)
    }
    fn whole(&self) -> f64 {
        length(self.points.iter().map(|p| p.ll))
    }
    /// The length walked: without the gaps.
    pub(super) fn km(&self) -> f64 {
        (self.whole() - self.gap).max(0.)
    }
    /// How far each point is along the way, without the gaps whose places are known.
    pub(super) fn walked(&self) -> Vec<f64> {
        let mut at = along(self.points.iter().map(|p| p.ll));
        let (mut gap, mut next) = (0., self.starts.iter().peekable());
        for i in 0..at.len() {
            if next.next_if_eq(&&i).is_some() {
                // (the one before has lost its own gaps already)
                gap = at[i] - at[i - 1];
            }
            at[i] -= gap;
        }
        at
    }
    pub(super) fn reverse(&mut self) {
        self.points.reverse();
        let all = self.points.len();
        self.starts = self.starts.iter().rev().map(|s| all - s).collect();
    }
    /// The points swisstopo is asked along: the line through them cuts the bends.
    pub(super) fn outline(&self) -> Vec<usize> {
        let all: Vec<usize> = (0..self.points.len()).collect();
        thin_in_parts(&all, &self.starts, MAX_SAMPLES, |i| self.points[*i].ll, thin).0
    }
    /// Thinned to what is kept of a file, its positions to a decimetre, and as long as the file's own parts.
    pub(super) fn kept(&self) -> Self {
        let round = |v: f64, k: f64| (v * k).round() / k;
        let (points, starts) = thin_in_parts(&self.points, &self.starts, MAX_POINTS, |p| p.ll, thinned);
        let to_keep = |p: Point| Point {
            ll: Ll([round(p.ll[0], 1e6), round(p.ll[1], 1e6)]),
            height: p.height.map(|h| round(h, 10.)),
        };
        let mut kept = Self { points: points.into_iter().map(to_keep).collect(), gap: 0., starts };
        if self.gap > 0. {
            kept.gap = round((kept.whole() - self.km()).max(0.), 1000.);
        }
        kept
    }
}

// MARK: Fewer points

/// `max` of `count`, evenly, the first and the last included.
fn evenly(count: usize, max: usize) -> impl Iterator<Item = usize> {
    let n = count.min(max);
    let step = count.saturating_sub(1) as f64 / n.saturating_sub(1).max(1) as f64;
    (0..n).map(move |i| (i as f64 * step).round() as usize)
}
pub(super) fn thin<T: Clone>(all: &[T], max: usize) -> Vec<T> {
    evenly(all.len(), max).map(|i| all[i].clone()).collect()
}
/// A point without a height takes the nearest one's within half a step, so that thinning never drops a file's heights.
pub(super) fn thinned(all: &[Point], max: usize) -> Vec<Point> {
    if all.len() <= max || max < 2 {
        return thin(all, max);
    }
    let reach = ((all.len() - 1) as f64 / (max - 1) as f64 / 2.).ceil() as usize;
    let height = |i: usize| {
        let near = (0..=reach).flat_map(|d| [i.checked_sub(d), i.checked_add(d)]);
        near.flatten().find_map(|j| all.get(j)?.height)
    };
    evenly(all.len(), max).map(|i| Point { ll: all[i].ll, height: height(i) }).collect()
}
/// The same of a way in parts: each keeps its first and its last point, and the longer ones more between them, so that a way with many pauses stays as
/// long as it is. No part begins where there is no gap; where there are too many, those with the smallest gaps between them become one.
pub(super) fn thin_in_parts<T: Clone>(
    all: &[T],
    starts: &[usize],
    max: usize,
    ll: impl Fn(&T) -> Ll,
    thin: impl Fn(&[T], usize) -> Vec<T>,
) -> (Vec<T>, Vec<usize>) {
    if starts.is_empty() {
        return (thin(all, max), vec![]);
    }
    let gaps = starts.iter().map(|&i| (i, km(ll(&all[i - 1]), ll(&all[i]))));
    let mut gaps: Vec<_> = gaps.filter(|g| g.1 >= LEAST_GAP_KM).collect();
    if all.len() > max {
        gaps.sort_by(|a, b| b.1.total_cmp(&a.1));
        gaps.truncate((max / 3).max(1) - 1);
    }
    let mut kept: Vec<usize> = gaps.into_iter().map(|g| g.0).collect();
    kept.sort_unstable();
    if all.len() <= max {
        return (all.to_vec(), kept);
    }
    let parts: Vec<_> = slices(all, &kept).map(|p| (p, length(p.iter().map(&ll)))).collect();
    let (mut out, mut begins) = (Vec::with_capacity(max), vec![]);
    for ((part, _), share) in parts.iter().zip(shares(&parts, max)) {
        if !out.is_empty() {
            begins.push(out.len());
        }
        out.extend(thin(part, share));
    }
    (out, begins)
}
/// How many of `max` points each part keeps: two, and of the rest its share by length, but never more than it has.
fn shares<T>(parts: &[(&[T], f64)], max: usize) -> Vec<usize> {
    let count = |i: usize| parts[i].0.len();
    let mut out: Vec<usize> = (0..parts.len()).map(|i| count(i).min(2)).collect();
    let mut open: Vec<usize> = (0..parts.len()).filter(|&i| count(i) > 2).collect();
    while !open.is_empty() {
        let rest = max.saturating_sub(out.iter().sum()) as f64;
        let all: f64 = open.iter().map(|&i| parts[i].1).sum();
        let share = |i: usize| 2 + (rest * if all > 0. { parts[i].1 / all } else { 1. / open.len() as f64 }) as usize;
        let (full, other): (Vec<_>, Vec<_>) = open.iter().partition(|&&i| share(i) >= count(i));
        if full.is_empty() {
            for &i in &open {
                out[i] = share(i);
            }
            // (what is lost in rounding down goes to the first ones)
            let left = max.saturating_sub(out.iter().sum());
            for &i in open.iter().take(left) {
                out[i] += 1;
            }
            break;
        }
        for i in full {
            out[i] = count(i);
        }
        open = other;
    }
    out
}

// MARK: Heights

/// Metres up and down.
pub(super) fn climb(heights: impl IntoIterator<Item = f64>) -> (u32, u32) {
    let mut heights = heights.into_iter();
    let Some(mut last) = heights.next() else { return (0, 0) };
    let (mut up, mut down) = (0., 0.);
    for h in heights {
        let diff = h - last;
        if diff.abs() >= NOISE_M {
            up += diff.max(0.);
            down += (-diff).max(0.);
            last = h;
        }
    }
    (up.round() as u32, down.round() as u32)
}
/// The walking time by DIN 33466.
pub(super) fn minutes(km: f64, up: u32, down: u32) -> f64 {
    let flat = km * 15.;
    let steep = (f64::from(up) / 300. + f64::from(down) / 500.) * 60.;
    (flat.max(steep) + flat.min(steep) / 2.).round()
}
/// To five minutes.
pub(super) fn rounded(minutes: f64) -> u32 {
    ((minutes / 5.).round() * 5.).max(5.) as u32
}

impl Profile {
    fn new(samples: Vec<Sample>, starts: Vec<usize>, end: f64) -> Self {
        let of = |f: fn(f64, f64) -> f64| samples.iter().map(|s| s.height).reduce(f).unwrap_or(0.);
        let (low, high) = (of(f64::min), of(f64::max));
        let mut p = Self { samples, starts, end, low, high, up: 0, down: 0 };
        (p.up, p.down) = climb(p.walked());
        p
    }
    /// What goes up or down in a gap was not walked: each part goes on at the height where the one before it ended.
    pub(super) fn walked(&self) -> Vec<f64> {
        let mut jump = 0.;
        let at = |i: usize| self.samples[i].height;
        (0..self.samples.len())
            .map(|i| {
                if self.starts.contains(&i) {
                    jump += at(i) - at(i - 1);
                }
                at(i) - jump
            })
            .collect()
    }
    pub(super) fn reversed(&self) -> Self {
        let samples = self.samples.iter().rev().map(|s| Sample { km: self.end - s.km, ..*s }).collect();
        let starts = self.starts.iter().rev().map(|s| self.samples.len() - s).collect();
        Self { samples, starts, up: self.down, down: self.up, ..*self }
    }
    /// The height on the drawn curve.
    pub(super) fn height(&self, km: f64) -> Option<f64> {
        let s = &self.samples;
        if let Some(i) = self.starts.iter().rev().find(|&&i| (s[i].km - km).abs() < 1e-6) {
            return Some(s[*i].height);
        }
        let i = s.partition_point(|x| x.km < km).clamp(1, s.len().checked_sub(1).filter(|n| *n > 0)?);
        let (a, b) = (s[i - 1], s[i]);
        if self.starts.contains(&i) {
            return Some(b.height);
        }
        let t = if b.km > a.km { ((km - a.km) / (b.km - a.km)).clamp(0., 1.) } else { 0. };
        Some(a.height + (b.height - a.height) * t)
    }
}
/// Where the parts that begin at `starts` do so among the points `kept`; one without any of them is none.
fn begins(starts: &[usize], kept: &[usize]) -> Vec<usize> {
    let mut out: Vec<usize> = starts.iter().map(|s| kept.partition_point(|k| k < s)).collect();
    out.retain(|i| *i > 0 && *i < kept.len());
    out.dedup();
    out
}
impl Trail {
    fn end(&self) -> f64 {
        self.walked().last().copied().unwrap_or(0.)
    }
    /// The file's own heights, and whether they are enough. None: they are all the same, as planners write 0 for "unknown".
    pub(super) fn own_heights(&self) -> Option<(Profile, bool)> {
        let at = self.walked();
        let known = self.points.iter().zip(&at).enumerate();
        let (is, all): (Vec<usize>, Vec<Sample>) =
            known.filter_map(|(i, (p, km))| Some((i, Sample { km: *km, height: p.height?, ll: p.ll }))).unzip();
        all.iter().find(|s| s.height != all[0].height)?;
        let is_enough = all.len() as f64 > self.points.len() as f64 * 0.8;
        let (few, starts) = thin_in_parts(&all, &begins(&self.starts, &is), MAX_SAMPLES, |s| s.ll, thin);
        Some((Profile::new(few, starts, self.end()), is_enough))
    }
    /// Heights measured at shares of the `outline`; those in a gap between two parts are left out. None: too few.
    pub(super) fn heights(&self, measured: &[(f64, f64)]) -> Option<Profile> {
        let (whole, walked, outline) = (along(self.points.iter().map(|p| p.ll)), self.walked(), self.outline());
        let short = along(outline.iter().map(|&i| self.points[i].ll));
        let (mut is, mut all) = (vec![], vec![]);
        for &(share, height) in measured {
            // (from the outline to the same place on the whole way)
            let at = share * short.last()?;
            let k = segment(&short, at);
            let (from, to) = (whole[*outline.get(k - 1)?], whole[*outline.get(k)?]);
            let span = short[k] - short[k - 1];
            let at = from + (to - from) * if span > 0. { ((at - short[k - 1]) / span).min(1.) } else { 0. };
            let i = segment(&whole, at);
            if self.starts.contains(&i) {
                continue;
            }
            let (a, b) = (self.points[i - 1].ll, self.points[i].ll);
            let t = if whole[i] > whole[i - 1] { (at - whole[i - 1]) / (whole[i] - whole[i - 1]) } else { 0. };
            let ll = Ll([a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]);
            is.push(i);
            all.push(Sample { km: at - whole[i] + walked[i], height, ll });
        }
        (all.len() > 1).then(|| Profile::new(all, begins(&self.starts, &is), self.end()))
    }
}

// MARK: Names

/// "Gantrisch-Panoramaweg (Plaffeien (Zollhaus) - Gurnigelbad)" → the name, and the stretch in the last balanced pair of brackets. Only a spaced hyphen
/// denotes a stretch.
pub(super) fn title(label: &str) -> (String, String) {
    let label = label.trim();
    let whole = || (label.to_string(), String::new());
    let Some(body) = label.strip_suffix(')') else { return whole() };
    let mut depth = 0;
    let open = body.char_indices().rev().find(|(_, c)| {
        depth += i32::from(*c == ')') - i32::from(*c == '(');
        depth < 0
    });
    let Some((i, _)) = open else { return whole() };
    let (name, inner) = (body[..i].trim(), &body[i + 1..]);
    let (mut stretch, mut start) = (String::new(), 0);
    for (j, _) in inner.match_indices('-') {
        let is_spaced = inner[..j].ends_with(char::is_whitespace) && inner[j + 1..].starts_with(char::is_whitespace);
        if is_spaced && j > start {
            stretch.push_str(inner[start..j].trim_end());
            stretch.push_str(" – ");
            start = inner.len() - inner[j + 1..].trim_start().len();
        }
    }
    if name.is_empty() || stretch.is_empty() {
        return whole();
    }
    (name.into(), stretch + &inner[start..])
}
pub(super) fn sign(id: &str) -> Option<Sign> {
    let number: u32 = id.strip_prefix("s:")?.split_once('.')?.0.parse().ok().filter(|n| *n > 0)?;
    let tier = match number {
        ..10 => Tier::National,
        ..100 => Tier::Regional,
        _ => Tier::Local,
    };
    Some(Sign { number, tier })
}
/// The parts of a route as one line, each at the end it is nearest to.
pub(super) fn join(parts: Vec<Vec<Ll>>) -> Vec<Ll> {
    let d = |a: Ll, b: Ll| (a[0] - b[0]).powi(2) + (a[1] - b[1]).powi(2);
    let mut left: Vec<Vec<Ll>> = parts.into_iter().filter(|p| !p.is_empty()).collect();
    if left.is_empty() {
        return vec![];
    }
    let mut out = VecDeque::from(left.remove(0));
    while !left.is_empty() {
        let (head, tail) = (out[0], out[out.len() - 1]);
        let mut best = (f64::INFINITY, 0, 0);
        for (j, p) in left.iter().enumerate() {
            let (a, b) = (p[0], p[p.len() - 1]);
            for (how, far) in [d(tail, a), d(tail, b), d(head, b), d(head, a)].into_iter().enumerate() {
                if far < best.0 {
                    best = (far, j, how);
                }
            }
        }
        let mut part = left.remove(best.1);
        if best.2 % 2 == 1 {
            part.reverse();
        }
        if best.2 < 2 {
            out.extend(part);
        } else {
            part.into_iter().rev().for_each(|p| out.push_front(p));
        }
    }
    out.into()
}

// MARK: Kept

impl Hike {
    pub(super) fn is_own(&self) -> bool {
        self.id.starts_with("g:")
    }
    pub(super) fn reverse(&mut self) {
        self.trail.reverse();
        self.stretch = self.stretch.rsplit(" – ").collect::<Vec<_>>().join(" – ");
    }
    pub(super) fn row(&self) -> Row {
        Row {
            id: self.id.clone(),
            name: self.name.clone(),
            stretch: self.stretch.clone(),
            sign: sign(&self.id),
            km: self.is_own().then(|| self.trail.km()),
            unsaved: false,
        }
    }
    fn read(v: &Value) -> Option<Self> {
        let text = |k: &str| Some(v.get(k)?.as_str()?.to_string());
        let point = |p: &Value| {
            let p: Vec<f64> = p.as_array()?.iter().map(Value::as_f64).collect::<Option<_>>()?;
            let (ll, height) = match p[..] {
                [x, y] => (Ll([x, y]), None),
                [x, y, h] => (Ll([x, y]), sound_height(h)),
                _ => return None,
            };
            is_place(ll).then_some(Point { ll, height })
        };
        let points = v.get("points")?.as_array()?.iter().map(point).collect::<Option<Vec<_>>>()?;
        let gap = match v.get("gapKm") {
            None | Some(Value::Null) => 0.,
            Some(gap) => gap.as_f64()?.max(0.),
        };
        let starts = v.get("starts").and_then(Value::as_array);
        let starts = starts.and_then(|s| s.iter().map(|i| Some(i.as_u64()? as usize)).collect::<Option<Vec<_>>>());
        let is_right = |s: &Vec<usize>| {
            let from = std::iter::once(0).chain(s.iter().copied());
            from.zip(s.iter().copied().chain([points.len()])).all(|(a, b)| a < b)
        };
        let starts = starts.filter(is_right).unwrap_or_default();
        let hike = Self {
            id: text("id")?,
            name: text("name")?,
            stretch: text("stretch")?,
            trail: Trail { points, gap, starts },
        };
        (hike.is_own() && hike.trail.points.len() > 1).then_some(hike)
    }
}
/// Kept hikes, as any version of the apps wrote them. One that is damaged is left out; `false`: there is one.
pub(super) fn read(text: &str) -> (Vec<Hike>, bool) {
    if text.trim().is_empty() {
        return (vec![], true);
    }
    let Ok(all) = serde_json::from_str::<Vec<Value>>(text) else { return (vec![], false) };
    let mut hikes: Vec<Hike> = vec![];
    for h in all.iter().filter_map(Hike::read) {
        if !hikes.iter().any(|o| o.id == h.id) {
            hikes.push(h);
        }
    }
    let is_whole = all.iter().all(|v| v.get("id").is_some_and(|id| hikes.iter().any(|h| Some(h.id.as_str()) == id.as_str())));
    (hikes, is_whole)
}
pub(super) fn write<'a>(hikes: impl Iterator<Item = &'a Hike>) -> String {
    let all = hikes.map(|h| {
        let points = h.trail.points.iter().map(|p| match p.height {
            Some(z) => json!([p.ll[0], p.ll[1], z]),
            None => json!([p.ll[0], p.ll[1]]),
        });
        let mut v = json!({"id":h.id,"name":h.name,"stretch":h.stretch,"points":points.collect::<Vec<_>>()});
        if h.trail.gap > 0. {
            v["gapKm"] = json!(h.trail.gap);
        }
        if !h.trail.starts.is_empty() {
            v["starts"] = json!(h.trail.starts);
        }
        v
    });
    json!(all.collect::<Vec<_>>()).to_string()
}
