//! Local stop guidance. Coordinates are [longitude, latitude], angles degrees, ages seconds.
//! Candidates refer to the input order so the caller keeps its platform objects and photo buffers.
use crate::display::{Board, Departure};
use crate::history::{fresh, EDGE_SECONDS, NAME_SECONDS};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashMap;

type Point = [f64; 2];
const PHOTO_FRAMES: usize = 3;

fn angle(a: f64, b: f64) -> f64 {
    ((a - b + 180.).rem_euclid(360.) - 180.).abs()
}

fn offset([x, y]: Point, [u, v]: Point, heading: f64) -> f64 {
    let (a, b, d) = (y.to_radians(), v.to_radians(), (u - x).to_radians());
    let bearing = (d.sin() * b.cos()).atan2(a.cos() * b.sin() - a.sin() * b.cos() * d.cos());
    angle(bearing.to_degrees(), heading)
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct View {
    position: Option<Point>,
    accuracy: Option<f64>,
    heading: Option<f64>,
    heading_accuracy: Option<f64>,
    fov: f64,
    still: bool,
}

impl View {
    fn fresh(&self, age: Option<f64>, limit: f64) -> bool {
        age.is_some_and(|s| fresh(s, limit, self.still))
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Candidate {
    distance: f64,
    edges: Vec<Point>,
    ocr: Option<f64>,
    ocr_age: Option<f64>,
    ocr_named: bool,
    lines: usize,
    lines_age: Option<f64>,
    relative: f64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Rank {
    index: usize,
    ahead: Option<bool>,
    ahead_edge: Option<usize>,
    geo: f64,
    geo_top: bool,
    score: f64,
}

#[derive(Deserialize)]
pub(super) struct Candidates {
    view: View,
    candidates: Vec<Candidate>,
    previous: Option<usize>,
}

pub(super) fn rank(q: Candidates) -> Value {
    let v = q.view;
    let mut ranked = Vec::new();
    for (index, c) in q.candidates.iter().enumerate() {
        let mut geo = -c.distance / (40. + v.accuracy.unwrap_or(50.).max(0.));
        let mut ahead = None;
        let mut ahead_edge = None;
        if let (Some(p), Some(h), Some(acc), false) = (v.position, v.heading, v.heading_accuracy, v.still) {
            let slack = v.fov / 2. + acc.min(40.);
            let mut best = 180.;
            for (i, &edge) in c.edges.iter().enumerate() {
                let off = offset(p, edge, h);
                if off < best {
                    best = off;
                    ahead_edge = Some(i);
                }
            }
            ahead = Some(best <= slack);
            geo += if best <= slack { 0.8 } else { -((best - slack) / 40.).min(1.5) };
        }
        let mut score = geo;
        if let Some(ocr) = c.ocr.filter(|&s| s >= 0.72 && v.fresh(c.ocr_age, NAME_SECONDS)) {
            score += (if c.ocr_named { 6. } else { 1.5 }) * (ocr - 0.6) / 0.4;
        }
        if v.fresh(c.lines_age, NAME_SECONDS) {
            score += (0.4 * c.lines as f64).min(1.);
        }
        score += (c.relative * 12.).clamp(-0.5, 1.5);
        ranked.push(Rank { index, ahead, ahead_edge, geo, geo_top: false, score });
    }
    // Photo recognition needs an independent geographic lead, before any visual evidence.
    let mut by_geo: Vec<_> = ranked.iter().map(|r| (r.index, r.geo)).collect();
    by_geo.sort_by(|a, b| b.1.total_cmp(&a.1));
    if let Some(&(i, best)) = by_geo.first() {
        ranked[i].geo_top = by_geo.get(1).is_none_or(|&(_, second)| best - second > 0.15);
    }
    ranked.sort_by(|a, b| b.score.total_cmp(&a.score));
    if let Some(i) = ranked.iter().position(|r| Some(r.index) == q.previous) {
        if i > 0 && ranked[0].score - ranked[i].score < 0.3 {
            ranked[..=i].rotate_right(1);
        }
    }
    json!({"ranked": ranked})
}

#[derive(Deserialize)]
struct Read {
    index: usize,
    age: f64,
    maybe: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Look {
    view: View,
    edges: Vec<Point>,
    label: Option<Read>,
    destination: Option<Read>,
    sure_age: Option<f64>,
    streak: usize,
    photo_age: Option<f64>,
    geo_top: bool,
    ahead: Option<bool>,
}

impl Look {
    fn edge(&self) -> Option<Value> {
        let v = &self.view;
        for (read, why) in [(&self.label, "platformRead"), (&self.destination, "destinationRead")] {
            if let Some(r) = read {
                if r.index < self.edges.len() && v.fresh(Some(r.age), EDGE_SECONDS) {
                    return Some(json!({"index":r.index,"why":why,"maybe":r.maybe}));
                }
            }
        }
        if self.edges.len() == 1 {
            return Some(json!({"index":0,"why":"onlyOne","maybe":false}));
        }
        let (p, h) = (v.position?, v.heading?);
        if v.heading_accuracy? > 30. {
            return None;
        }
        let half = v.fov / 2.;
        let mut near =
            self.edges.iter().enumerate().map(|(i, &e)| (i, offset(p, e, h))).filter(|&(_, a)| a <= half + 25.);
        let (i, off) = near.next()?;
        (off <= half && near.next().is_none()).then(|| json!({"index":i,"why":"onlySide","maybe":true}))
    }
}

pub(super) fn inspect(q: Look) -> Value {
    let how = if q.view.fresh(q.sure_age, NAME_SECONDS) {
        Some("sign")
    } else if q.streak >= PHOTO_FRAMES
        && q.photo_age.is_some_and(|s| (0.0..6.).contains(&s))
        && q.geo_top
        && q.ahead != Some(false)
        && q.view.position.is_some()
    {
        Some("photo")
    } else {
        None
    };
    json!({"how":how,"edge":q.edge()})
}

#[derive(Deserialize)]
struct Edge {
    ll: Point,
    bearing: Option<f64>,
    level: Option<f64>,
}

#[derive(Deserialize)]
pub(super) struct Street {
    position: Point,
    accuracy: f64,
    heading: Option<f64>,
    road: bool,
    edges: Vec<Edge>,
    /// A definitely read post, never a guess from the field of view.
    seen: Option<usize>,
}

struct Pair {
    mine: usize,
    other: usize,
    confidence: f64,
    across: f64,
    near: f64,
}

fn side(q: &Street) -> Option<Pair> {
    if !q.road {
        return None;
    }
    let [lon, lat] = q.position;
    let east = 111_195. * lat.to_radians().cos();
    let xy = |[x, y]: Point| ((x - lon) * east, (y - lat) * 111_195.);
    let mut pairs = vec![];
    for (i, a) in q.edges.iter().enumerate() {
        for (j, b) in q.edges.iter().enumerate() {
            let (Some(bi), Some(bj)) = (a.bearing, b.bearing) else { continue };
            if i == j || a.level.unwrap_or_default() != 0. || b.level.unwrap_or_default() != 0. || angle(bi, bj) < 150.
            {
                continue;
            }
            let (s, c) = bi.to_radians().sin_cos();
            let ((x, y), (u, v)) = (xy(a.ll), xy(b.ll));
            let across = (x - u) * c - (y - v) * s;
            let along = ((x - u) * s + (y - v) * c).abs();
            let (mx, my) = ((x + u) / 2., (y + v) / 2.);
            let near = mx.hypot(my);
            if (3.0..=40.0).contains(&across) && along <= 80. && near <= 35. + q.accuracy {
                let offset = my * s - mx * c;
                let (mine, other) = if offset > 0. { (i, j) } else { (j, i) };
                pairs.push(Pair { mine, other, confidence: offset.abs() / q.accuracy.max(3.), across, near });
            }
        }
    }
    pairs.sort_by(|a, b| a.near.total_cmp(&b.near));
    let best = pairs.first()?;
    if pairs.iter().any(|p| {
        p.near <= best.near + 10.
            && (p.mine, p.other) != (best.mine, best.other)
            && (p.mine, p.other) != (best.other, best.mine)
    }) {
        return None;
    }
    pairs.into_iter().next()
}

pub(super) fn standing(q: Street) -> Value {
    let answer = |index: usize, other: Option<usize>, maybe: bool, across: bool| json!({"index":index,"other":other,"maybe":maybe,"unsure":false,"across":across});
    let Some(p) = side(&q) else {
        return if q.edges.len() == 1 { answer(0, None, false, false) } else { Value::Null };
    };
    if p.confidence >= 1.5 {
        return answer(p.mine, Some(p.other), false, false);
    }
    if let (Some(i), Some(h)) = (q.seen.filter(|&i| i == p.mine || i == p.other), q.heading) {
        let e = &q.edges[i];
        let [x, y] = q.position;
        let [u, v] = e.ll;
        let a = ((v - y).to_radians() / 2.).sin().powi(2)
            + y.to_radians().cos() * v.to_radians().cos() * ((u - x).to_radians() / 2.).sin().powi(2);
        let distance = 2. * 6_371_008.8 * a.sqrt().min(1.).asin();
        if e.bearing.is_some_and(|b| angle(h, b + 90.) < 40.) && distance > (p.across * 0.6).max(q.accuracy) {
            return answer(if i == p.mine { p.other } else { p.mine }, Some(i), true, true);
        }
    }
    if p.confidence >= 0.8 {
        answer(p.mine, Some(p.other), true, false)
    } else {
        json!({"index":null,"other":null,"maybe":false,"unsure":true,"pair":[p.mine,p.other]})
    }
}

#[derive(Deserialize)]
struct Photo {
    id: String,
    similarity: Option<f64>,
    provenance: String,
    heading: Option<f64>,
}

#[derive(Deserialize)]
struct Album {
    photos: Vec<Photo>,
    streak: usize,
    #[serde(default)]
    suggested: usize,
}

#[derive(Deserialize)]
pub(super) struct Photos {
    albums: Vec<Album>,
    still: bool,
    heading: Option<f64>,
}

pub(super) fn photos(q: Photos) -> Value {
    // Compare native model outputs, without copying the embedding vectors across the bridge.
    let mut count = HashMap::new();
    for p in q.albums.iter().flat_map(|a| &a.photos) {
        *count.entry(&p.id).or_insert(0) += 1;
    }
    let mut best = vec![];
    for (index, a) in q.albums.iter().enumerate() {
        let mut top = -1.;
        let mut chosen = None;
        for (i, p) in a.photos.iter().enumerate() {
            let Some(mut score) = p.similarity else { continue };
            if count[&p.id] != 1 {
                continue;
            }
            if p.provenance == "geo" {
                score -= 0.02;
            }
            if !q.still && q.heading.zip(p.heading).is_some_and(|(a, b)| angle(a, b) < 45.) {
                score += 0.02;
            }
            if score > top {
                top = score;
                chosen = Some(i);
            }
        }
        if let Some(i) = chosen {
            best.push((index, i, top));
        }
    }
    best.sort_by(|a, b| b.2.total_cmp(&a.2));
    let matches: Vec<_> = best
        .iter()
        .enumerate()
        .map(|(i, &(index, photo, score))| {
            let comparable = score >= 0.6 && best.len() > 1;
            let relative = if comparable { score - best[best.len() / 2].2 } else { 0. };
            let clear = comparable && !q.still && i == 0 && score - best[1].2 >= 0.05;
            let streak = if clear { q.albums[index].streak.saturating_add(1) } else { 0 };
            json!({"index":index,"photo":photo,"score":score,"relative":relative,"streak":streak})
        })
        .collect();
    // A tie-break for suggestions may use one reference, or one still picture. This is never
    // recognition: only the independent live streak above can contribute to "inspect".
    let suggestion = best.first().and_then(|&(index, photo, score)| {
        if score < 0.6 || best.get(1).is_some_and(|&(_, _, other)| score - other < 0.05) {
            return None;
        }
        let streak = if q.still { 0 } else { q.albums[index].suggested.saturating_add(1) };
        Some(
            json!({"index":index,"photo":photo,"score":score,"streak":streak,"show":q.still || streak >= PHOTO_FRAMES}),
        )
    });
    json!({"matches":matches, "suggestion":suggestion})
}

#[derive(Deserialize)]
struct Run {
    line: String,
    destination: String,
    key: String,
    bearing: Option<f64>,
}

#[derive(Deserialize)]
pub(super) struct Route {
    line: String,
    destination: Option<String>,
    runs: Vec<Run>,
    keys: Vec<String>,
    bearings: Vec<Option<f64>>,
}

pub(super) fn route(q: Route) -> Value {
    let run = if let Some(to) = q.destination.filter(|s| !s.is_empty()) {
        let mut names = vec![Departure { line: q.line, destination: to, vias: vec![] }];
        names.extend(q.runs.iter().map(|r| Departure {
            line: r.line.clone(),
            destination: r.destination.clone(),
            vias: vec![],
        }));
        let displays = Board::new(&names, Some(0), &[]).displays(names.len());
        displays[0].as_ref().and_then(|own| displays[1..].iter().position(|d| d.as_ref() == Some(own)))
    } else {
        q.runs.iter().position(|r| r.line == q.line)
    };
    let edge = run.and_then(|i| {
        let r = &q.runs[i];
        if let Some(i) = q.keys.iter().position(|k| !k.is_empty() && *k == r.key) {
            return Some(i);
        }
        let b = r.bearing?;
        let mut fits = q
            .bearings
            .iter()
            .enumerate()
            .filter_map(|(i, a)| a.map(|a| (i, angle(a, b))))
            .filter(|&(_, off)| off <= 60.);
        let (i, off) = fits.next()?;
        (off <= 35. && fits.next().is_none()).then_some(i)
    });
    json!({"run":run,"edge":edge})
}
