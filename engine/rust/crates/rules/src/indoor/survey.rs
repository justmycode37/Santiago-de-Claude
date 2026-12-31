//! The parts of a surveyed station that place somebody in it: the ways open on
//! a day with their lengths and heights, and what a sign there can name.
use super::model::{Graph, ELEVATOR, ESCALATOR, RAMP, STAIRS};
use crate::sign_match::{Landmark, Point};
use kante_ways::{active, level_height, Station};
use serde::Deserialize;
use serde_json::Value;

type Flat = [f64; 2];

pub(crate) struct Survey {
    pub day: String,
    pub(super) graph: Graph,
    pub landmarks: Vec<Landmark>,
    /// Stairs, escalators and lifts by their ends.
    pub access: Vec<[Point; 2]>,
}

fn list(v: &Value) -> &[Value] {
    v.as_array().map_or(&[], Vec::as_slice)
}
fn text(v: &Value) -> &str {
    v.as_str().unwrap_or_default()
}
fn flat(v: &Value) -> Option<Flat> {
    Some([v[0].as_f64()?, v[1].as_f64()?])
}
fn level(v: &Value) -> f64 {
    v["level"].as_f64().unwrap_or_default()
}
fn apart(a: Flat, b: Flat) -> f64 {
    (a[0] - b[0]).hypot(a[1] - b[1])
}
/// The floor a level belongs to: the nearest, and halfway up a flight the lower one.
pub(super) fn floor(levels: &[[f64; 3]], level: f64) -> usize {
    let mut best = 0;
    for i in 1..levels.len() {
        if (levels[i][0] - level).abs() < (levels[best][0] - level).abs() {
            best = i;
        }
    }
    best
}

fn centre(ring: &[Flat]) -> Option<Flat> {
    let (mut area, mut c) = (0., [0., 0.]);
    let mut q = *ring.last()?;
    for &p in ring {
        let f = q[0] * p[1] - p[0] * q[1];
        area += f;
        c = [c[0] + (q[0] + p[0]) * f, c[1] + (q[1] + p[1]) * f];
        q = p;
    }
    Some(if area == 0. { ring[0] } else { c.map(|v| v / (3. * area)) })
}

impl Survey {
    pub fn new(m: &Value, station: &Station, day: &str) -> Self {
        let mut levels: Vec<_> = list(&m["levels"])
            .iter()
            .filter_map(|l| Some([l["id"].as_f64()?, l["z"].as_f64()?, l["sh"].as_f64().unwrap_or(0.5)]))
            .collect();
        levels.sort_by(|a, b| a[0].total_cmp(&b[0]));
        let heights: Vec<_> = levels.iter().map(|l| (l[0], l[1])).collect();
        let nodes: Vec<_> = Vec::<[f64; 3]>::deserialize(&m["graph"]["nodes"])
            .unwrap_or_default()
            .into_iter()
            .map(|[x, y, l]| (x, y, level_height(&heights, l), floor(&levels, l)))
            .collect();
        let point = |i: usize| Point { x: nodes[i].0, y: nodes[i].1, li: nodes[i].3 as i32 };
        let (mut edges, mut refs, mut access) = (vec![], vec![], vec![]);
        for (i, e) in list(&m["graph"]["edges"]).iter().enumerate() {
            let end = |k: &str| e[k].as_u64().map(|n| n as usize).filter(|&n| n < nodes.len());
            let Some((a, b)) = end("a").zip(end("b")).filter(|_| !active(&e["closed"], day)) else { continue };
            let kind = match text(&e["kind"]) {
                "stairs" => STAIRS,
                "escalator" => ESCALATOR,
                "elevator" => ELEVATOR,
                "ramp" => RAMP,
                _ => 0,
            };
            let (p, q) = (nodes[a], nodes[b]);
            let (dx, dy) = (q.0 - p.0, q.1 - p.1);
            // The stated length of a flight is that of its plan. An escalator moves, and a lift has no length at all.
            let climb = if matches!(kind, STAIRS | RAMP) { q.2 - p.2 } else { 0. };
            let len = if kind == ELEVATOR { 0. } else { e["len"].as_f64().unwrap_or(dx.hypot(dy)).hypot(climb) };
            let bearing = (dx.atan2(dy).to_degrees() + 360.) % 360.;
            edges.push((a, b, kind, e["oneway"] == true, e["outdoor"] != true, len.max(0.05), bearing));
            refs.push(station.platforms_of(i).to_vec());
            if (STAIRS..=ELEVATOR).contains(&kind) {
                access.push([point(a), point(b)]);
            }
        }
        let landmarks = landmarks(m, &levels, day);
        Self { day: day.into(), graph: Graph { levels, nodes, edges, refs }, landmarks, access }
    }
}

/// Where each name can be read. A platform sign says little of the place along
/// a platform, the signs of its sectors say more.
fn landmarks(m: &Value, levels: &[[f64; 3]], day: &str) -> Vec<Landmark> {
    let mut out = vec![];
    let mut add = |level: f64, p: Flat, kind: &str, text: String, group: Option<String>| {
        let at = Point { x: p[0], y: p[1], li: floor(levels, level) as i32 };
        out.push(Landmark { kind: kind.into(), text, group, at });
    };
    let open = |v: &&Value| !active(&v["closed"], day);
    let stops: Vec<_> = list(&m["stops"])
        .iter()
        .filter(|s| !text(&s["ref"]).is_empty())
        .filter(open)
        .filter_map(|s| Some((s, flat(&s["xy"])?)))
        .collect();
    for (s, xy) in &stops {
        add(level(s), *xy, "platform", text(&s["ref"]).into(), None);
    }
    let props = || list(&m["props"]).iter().filter_map(|p| Some((p, flat(&p["xy"])?)));
    let mut signs = props().filter(|(p, _)| p["kind"] == "sector-sign").peekable();
    if signs.peek().is_none() {
        for s in list(&m["sectors"]) {
            let node = || flat(&m["graph"]["nodes"][s["node"].as_u64()? as usize]);
            let Some(xy) = flat(&s["xy"]).or_else(node) else { continue };
            // A platform number can come twice in a station, on two floors. The sector is on the one beside it.
            let own = stops.iter().filter(|(o, _)| o["ref"] == s["ref"]);
            let near = own.min_by(|a, b| apart(a.1, xy).total_cmp(&apart(b.1, xy)));
            let name = format!("{}:{}", text(&s["ref"]), text(&s["name"]));
            add(near.map_or(0., |(o, _)| level(o)), xy, "sector", name, None);
        }
    }
    for (p, xy) in signs {
        let letters: String = text(&p["name"]).chars().filter(char::is_ascii_alphabetic).collect();
        add(level(p), xy, "sector", format!("{}:{letters}", text(&p["ref"])), None);
    }
    let named = |v: &&Value| !text(&v["name"]).is_empty();
    for e in list(&m["entrances"]).iter().filter(named).filter(open) {
        if let Some(xy) = flat(&e["xy"]) {
            add(level(e), xy, "exit", text(&e["name"]).into(), None);
        }
    }
    for (i, a) in list(&m["areas"]).iter().enumerate().filter(|(_, a)| named(a) && open(a) && a["kind"] != "platform") {
        let ring: Vec<_> = list(&a["ring"]).iter().filter_map(flat).collect();
        let Some(c) = centre(&ring) else { continue };
        let room = a["kind"] == "room";
        let mut places = vec![c];
        if !room {
            // The name of a long underpass or a big hall can be read anywhere along it.
            for v in ring {
                let q = [v[0] + (c[0] - v[0]) / 3., v[1] + (c[1] - v[1]) / 3.];
                if places.len() < 12 && places.iter().all(|&p| apart(p, q) >= 25.) {
                    places.push(q);
                }
            }
        }
        for p in places {
            let kind = if room { "shop" } else { "passage" };
            add(level(a), p, kind, text(&a["name"]).into(), Some(format!("area:{i}")));
        }
    }
    for p in list(&m["pois"]).iter().filter(named) {
        if let Some(xy) = flat(&p["xy"]) {
            add(level(p), xy, "amenity", text(&p["name"]).into(), None);
        }
    }
    for (p, xy) in props().filter(|(p, _)| matches!(text(&p["kind"]), "clock" | "ticket-machine" | "meeting-point")) {
        add(level(p), xy, "prop", text(&p["name"]).into(), None);
    }
    out
}
