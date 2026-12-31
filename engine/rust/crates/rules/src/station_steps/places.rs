//! Public station names, signs and polygons, prepared once with the graph.
use super::*;
use kante_ways::{platform_key, Area, End};
use std::collections::{HashMap, HashSet};

#[derive(Clone, Default)]
pub(super) struct Place {
    pub kind: &'static str,
    pub text: String,
    pub key: String,
    pub prep: &'static str,
}

impl Place {
    fn named(kind: &'static str, name: &str, prep: &'static str) -> Self {
        let text = articled(name);
        Self { kind, key: format!("T{}", text.to_lowercase()), text, prep }
    }

    fn platform(refs: &[String], keys: &[&str]) -> Self {
        let all = refs.join("/");
        let id = keys.iter().copied().find(|&k| refs.iter().any(|s| s == k)).unwrap_or(&all);
        Self { kind: "platform", key: format!("P{all}"), text: format!("platform {id}"), prep: "along" }
    }
}

fn generic(low: &str) -> bool {
    matches!(
        low.strip_prefix("the ").unwrap_or(low),
        "underpass"
            | "subway"
            | "overpass"
            | "platform"
            | "platforms"
            | "platform level"
            | "terrace level"
            | "concourse level"
            | "mezzanine level"
            | "gallery level"
            | "shopping level"
            | "upper deck"
            | "lower deck"
            | "concourse"
            | "hall"
            | "station hall"
            | "main hall"
            | "ticket hall"
            | "passage"
            | "passageway"
            | "tunnel"
            | "footbridge"
            | "bridge"
            | "mezzanine"
            | "gallery"
            | "basement"
            | "lower level"
            | "upper level"
            | "lower floor"
            | "upper floor"
            | "ground floor"
            | "first floor"
            | "shops"
            | "mall"
            | "shopping centre"
            | "car park"
            | "parking"
            | "bus station"
            | "tram stop"
            | "forecourt"
            | "square"
            | "station square"
            | "terrace"
            | "deck"
            | "roof"
            | "east wing"
            | "west wing"
            | "main underpass"
            | "east underpass"
            | "west underpass"
            | "north underpass"
            | "south underpass"
    )
}

fn named_hall(s: &str) -> bool {
    let Some((name, tail)) = s.split_once(char::is_whitespace) else { return false };
    (name.starts_with(['Ä', 'Ö', 'Ü']) || name.starts_with(|c: char| c.is_ascii_uppercase()))
        && name.chars().all(|c| c.is_alphanumeric() || matches!(c, '-' | '_'))
        && matches!(
            tail.trim_start(),
            "deck"
                | "terrace"
                | "hall"
                | "underpass"
                | "overpass"
                | "passage"
                | "concourse"
                | "gallery"
                | "footbridge"
                | "mezzanine"
        )
}

fn plain_level(low: &str) -> Option<String> {
    if matches!(low, "street level" | "ground level" | "track level" | "platform level") {
        return Some(low.to_owned());
    }
    let digits = low.strip_prefix("level")?.trim_start();
    if digits.starts_with('+') {
        return None;
    }
    Some(format!("level {}", digits.parse::<i64>().ok()?.to_string().replace('-', "−")))
}

fn articled(s: &str) -> String {
    let parts = s.trim().split(" and ").map(str::trim);
    let first_generic = generic(&parts.clone().next().unwrap_or_default().to_lowercase());
    parts
        .enumerate()
        .map(|(i, name)| {
            let low = name.to_lowercase();
            if let Some(level) = plain_level(&low) {
                return level;
            }
            if generic(&low) {
                let bare = low.strip_prefix("the ").unwrap_or(&low);
                return if i == 0 || !first_generic { format!("the {bare}") } else { bare.to_owned() };
            }
            if i == 0 && named_hall(name) {
                format!("the {name}")
            } else {
                name.to_owned()
            }
        })
        .collect::<Vec<_>>()
        .join(" and ")
}

fn norm(s: &str) -> String {
    s.to_lowercase()
        .split(|c: char| !c.is_ascii_alphanumeric() && !('à'..='ÿ').contains(&c))
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

fn square(name: &str) -> bool {
    let low = name.to_lowercase();
    ["platz", "place", "square", "plaza", "piazza", "hof"].iter().any(|s| low.ends_with(s))
}

fn list(v: &Value) -> &[Value] {
    v.as_array().map_or(&[], Vec::as_slice)
}
pub(super) fn label(v: &Value) -> String {
    if v.is_number() {
        v.to_string()
    } else {
        v.as_str().unwrap_or_default().to_owned()
    }
}
fn node(p: Point) -> [i64; 3] {
    p.map(|v| round(v * 100.) as i64)
}
fn sorted(refs: &mut Vec<String>) {
    refs.sort_by(|a, b| a.parse::<u64>().unwrap_or_default().cmp(&b.parse::<u64>().unwrap_or_default()).then(a.cmp(b)));
    refs.dedup();
}

struct Region {
    priority: u8,
    polygon: Area,
    name: Option<Place>,
}

#[derive(Deserialize)]
pub(crate) struct Level {
    pub(super) id: f64,
    #[serde(default)]
    name: String,
    number: Option<f64>,
}
fn level_info(levels: &[Level], at: f64) -> Option<&Level> {
    levels
        .iter()
        .min_by(|a, b| (a.id - at).abs().total_cmp(&(b.id - at).abs()))
        .filter(|l| (l.id - at).abs() < 0.5 && !l.name.is_empty())
}

/// The number on the signs of a floor, or of a place on the stairs between two. The floors go up.
pub(super) fn level_number(levels: &[Level], at: f64) -> f64 {
    let number = |l: &Level| l.number.unwrap_or(l.id);
    match levels.iter().position(|l| l.id >= at) {
        Some(i) if i > 0 && levels[i].id > at => {
            let (a, b) = (&levels[i - 1], &levels[i]);
            number(a) + (number(b) - number(a)) * (at - a.id) / (b.id - a.id)
        }
        Some(i) => number(&levels[i]) + at - levels[i].id,
        None => at + levels.last().map_or(0., |l| number(l) - l.id),
    }
}
pub(super) fn level_name(levels: &[Level], at: f64) -> String {
    if let Some(l) = level_info(levels, at) {
        return articled(&l.name);
    }
    format!("level {}", (round(level_number(levels, at)) as i64).to_string().replace('-', "−"))
}

pub(super) struct Sector {
    pub key: String,
    pub name: String,
    pub a: Point,
    pub b: Option<Point>,
}

pub(crate) struct Landmarks {
    regions: Vec<Region>,
    nodes: HashMap<[i64; 3], Vec<String>>,
    edges: Vec<Option<Place>>,
    levels: Vec<Level>,
    stops: Vec<Value>,
    entrances: Vec<Value>,
    pub(super) sectors: Vec<Sector>,
}

impl Landmarks {
    pub(crate) fn new(m: &Value, stop_nodes: &[Vec<usize>]) -> Self {
        let stops = list(&m["stops"]);
        let base = norm(&label(&m["name"]));
        let mut names: HashSet<_> = stops.iter().map(|s| norm(&label(&s["name"]))).filter(|s| !s.is_empty()).collect();
        if !base.is_empty() {
            for word in ["bahnhof", "hauptbahnhof", "hbf", "bhf", "station", "gare", "stazione"] {
                names.insert(format!("{base} {word}"));
            }
            names.insert(base);
        }
        let useful = |s: &str| !s.trim().is_empty() && !names.contains(&norm(s));
        let mut regions = Vec::new();
        for a in list(&m["areas"]) {
            let (priority, kind) = match a["kind"].as_str() {
                Some("room") => continue,
                Some("platform") => (0, "platform"),
                Some("floor") => (1, "floor"),
                Some("plaza") => (2, "plaza"),
                _ => (3, "floor"),
            };
            if list(&a["ring"]).len() < 3 {
                continue;
            }
            let text = label(&a["name"]);
            let prep = if kind == "plaza" || square(&text) {
                "across"
            } else if kind == "platform" {
                "along"
            } else {
                "through"
            };
            let name = useful(&text).then(|| Place::named(kind, &text, prep));
            let mut polygon = Area::new(a);
            polygon.refs.retain(|s| !s.is_empty());
            if priority != 0 || !polygon.refs.iter().all(|k| k.bytes().all(|c| c.is_ascii_digit())) {
                polygon.refs.clear();
            }
            sorted(&mut polygon.refs);
            regions.push(Region { priority, polygon, name });
        }
        regions.sort_by_key(|a| a.priority);
        let point = |p: &Value| Some([p[0].as_f64()?, p[1].as_f64()?, p[2].as_f64().unwrap_or_default()]);
        let graph = list(&m["graph"]["nodes"]);
        let mut nodes = HashMap::<_, Vec<_>>::new();
        for (s, ns) in stops.iter().zip(stop_nodes) {
            let key = platform_key(&label(&s["ref"]));
            if key.is_empty() || !key.bytes().all(|c| c.is_ascii_digit()) {
                continue;
            }
            for p in ns.iter().filter_map(|&n| graph.get(n).and_then(point)) {
                nodes.entry(node(p)).or_default().push(key.clone());
            }
        }
        nodes.values_mut().for_each(sorted);
        let mut sectors: Vec<_> = list(&m["sectors"])
            .iter()
            .filter_map(|s| {
                let a = point(&s["xy"]).or_else(|| point(graph.get(s["node"].as_u64()? as usize)?))?;
                Some(Sector { key: platform_key(&label(&s["ref"])), name: label(&s["name"]), a, b: None })
            })
            .collect();
        sectors.sort_by(|a, b| a.name.cmp(&b.name));
        sectors.extend(list(&m["sectorSpans"]).iter().filter_map(|s| {
            Some(Sector {
                key: platform_key(&label(&s["ref"])),
                name: label(&s["name"]),
                a: point(&s["a"])?,
                b: Some(point(&s["b"])?),
            })
        }));
        let edges = list(&m["graph"]["edges"])
            .iter()
            .map(|e| {
                let name = label(&e["name"]);
                useful(&name).then(|| Place::named("edge", &name, if square(&name) { "across" } else { "along" }))
            })
            .collect();
        let mut levels: Vec<_> = list(&m["levels"]).iter().filter_map(|v| Level::deserialize(v).ok()).collect();
        levels.sort_by(|a, b| a.id.total_cmp(&b.id));
        Self {
            regions,
            nodes,
            edges,
            levels,
            stops: stops.to_vec(),
            entrances: list(&m["entrances"]).to_vec(),
            sectors,
        }
    }

    pub(super) fn stop(&self, end: &End) -> Option<&Value> {
        self.stops.get(end.stop?)
    }
    pub(super) fn at(&self, end: &End, entrance: bool) -> Option<&Value> {
        let (list, i) = if entrance { (&self.entrances, end.entrance) } else { (&self.stops, end.stop) };
        i.and_then(|i| list.get(i)).or_else(|| {
            let n = end.node?;
            list.iter().find(|s| s["node"] == n)
        })
    }

    fn areas(&self, p: Point) -> impl Iterator<Item = &Region> {
        self.regions.iter().filter(move |a| (p[2] - round(p[2])).abs() <= 0.3 && a.polygon.contains(p))
    }

    pub(super) fn piece(&self, p: Point, q: Point, s: &Segment, keys: &[&str]) -> Place {
        let mid = std::array::from_fn(|i| (p[i] + q[i]) / 2.);
        let mut area = None;
        for a in self.areas(mid) {
            if !a.polygon.refs.is_empty() {
                return Place::platform(&a.polygon.refs, keys);
            }
            if area.is_none() {
                area = a.name.as_ref()
            }
        }
        let edge = self.edges.get(s.edge).and_then(Option::as_ref);
        if let Some(place) = if s.outdoor { edge.or(area) } else { area.or(edge) } {
            return place.clone();
        }
        let l = round(mid[2]);
        if l != 0. && (mid[2] - l).abs() <= 0.15 {
            if let Some(info) = level_info(&self.levels, l) {
                let low = info.name.trim().to_lowercase();
                if plain_level(&low).is_none() {
                    let across = ["deck", "terrace", "square", "platz", "plaza"].iter().any(|tail| low.ends_with(tail));
                    return Place::named("level", &info.name, if across { "across" } else { "through" });
                }
            }
        }
        Place::default()
    }

    pub(super) fn landing(
        &self,
        p: Point,
        target: &str,
        next: Option<usize>,
        segs: &[Segment],
        places: &[Place],
    ) -> String {
        let mut area = None;
        let mut inside = false;
        for a in self.areas(p) {
            inside = true;
            if !a.polygon.refs.is_empty() {
                return Place::platform(&a.polygon.refs, &[target]).text;
            }
            if area.is_none() {
                area = a.name.as_ref()
            }
        }
        if let Some(refs) = self.nodes.get(&node(p)) {
            return Place::platform(refs, &[target]).text;
        }
        let mut edge = None;
        if let Some(i) = next {
            let mut d = 0.;
            for (j, s) in segs.iter().enumerate().skip(i) {
                if s.kind != Walk || d >= 60. {
                    break;
                }
                let place = &places[j];
                if d < 10. && place.kind == "platform" {
                    return place.text.clone();
                }
                if j == i && !inside && matches!(place.kind, "floor" | "plaza") {
                    area = Some(place)
                }
                if edge.is_none() {
                    edge = self.edges.get(s.edge).and_then(Option::as_ref)
                }
                d += s.len;
            }
        }
        area.or(edge).map(|a| a.text.clone()).unwrap_or_else(|| level_name(&self.levels, p[2]))
    }
}
