//! Indoor station walks. Coordinates are local metres and level numbers.
//! The rules crate turns the graph walk into instructions.
mod access;
mod change;
pub mod cues;
mod ends;
pub mod file;
mod floor;
pub mod follow;
pub mod identity;
mod moved;
mod numbers;
mod search;
mod shape;
pub use change::{Change, Limits, Timing};
pub use ends::End;
pub use identity::platform_key;
pub use moved::{Quay, Revision};
pub use numbers::{floor_number, level_number, mapped_level, numbering, Level, Signs};
pub use search::{Route, Segment};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
pub use shape::Shape;

type Point = [f64; 3];
fn distance(a: Point, b: Point) -> f64 {
    (a[0] - b[0]).hypot(a[1] - b[1])
}
fn along(a: Point, b: Point, t: f64) -> Point {
    std::array::from_fn(|i| a[i] + t * (b[i] - a[i]))
}
fn project(a: Point, b: Point, p: Point) -> f64 {
    let (x, y) = (b[0] - a[0], b[1] - a[1]);
    let l = x * x + y * y;
    if l < 1e-9 {
        0.
    } else {
        (((p[0] - a[0]) * x + (p[1] - a[1]) * y) / l).clamp(0., 1.)
    }
}
fn point(v: &Value) -> Option<Point> {
    Some([v[0].as_f64()?, v[1].as_f64()?, number(&v[2])])
}
fn number(v: &Value) -> f64 {
    v.as_f64().unwrap_or_default()
}
fn list(v: &Value) -> &[Value] {
    v.as_array().map_or(&[], Vec::as_slice)
}
fn index(v: &Value) -> Option<usize> {
    usize::try_from(v.as_u64()?).ok()
}
fn label(v: &Value) -> String {
    if v.is_number() {
        v.to_string()
    } else {
        v.as_str().unwrap_or_default().to_owned()
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Walk,
    Stairs,
    Escalator,
    Ramp,
    Elevator,
}
use Kind::*;
impl Kind {
    fn read(v: &Value) -> Self {
        match v.as_str().unwrap_or_default() {
            "stairs" | "steps" => Stairs,
            "escalator" => Escalator,
            "ramp" => Ramp,
            "lift" | "elevator" => Elevator,
            _ => Walk,
        }
    }
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Prefs {
    pub day: String,
    pub step_free: bool,
    pub wheelchair: bool,
    pub fewer_stairs: bool,
    pub no_escalators: bool,
    pub walk_kmh: Option<f64>,
    /// The walk counts towards a journey. Both ends have to be the places asked for.
    pub timed: bool,
}
impl Prefs {
    fn active(&self) -> u8 {
        if self.wheelchair {
            15
        } else if self.step_free {
            3
        } else if self.no_escalators {
            2
        } else {
            0
        }
    }
    fn fewer(&self) -> bool {
        self.fewer_stairs || self.active() & 1 != 0
    }
}

struct Edge {
    a: usize,
    b: usize,
    kind: Kind,
    run: Kind,
    len: f64,
    rise: f64,
    slope: f64,
    heading: f64,
    oneway: bool,
    outdoor: bool,
    mask: u8,
    entry: u8,
    platform: Option<usize>,
}

pub struct Area {
    level: f64,
    pub refs: Vec<String>,
    rings: Vec<Vec<Point>>,
    bounds: [f64; 4],
}
impl Area {
    pub fn new(v: &Value) -> Self {
        let rings: Vec<Vec<Point>> = std::iter::once(&v["ring"])
            .chain(list(&v["holes"]))
            .map(|r| list(r).iter().filter_map(point).collect())
            .collect();
        let mut bounds = [f64::INFINITY, f64::INFINITY, f64::NEG_INFINITY, f64::NEG_INFINITY];
        for p in &rings[0] {
            for i in 0..2 {
                bounds[i] = bounds[i].min(p[i]);
                bounds[i + 2] = bounds[i + 2].max(p[i]);
            }
        }
        Self {
            level: number(&v["level"]),
            refs: list(&v["refs"]).iter().map(|r| platform_key(&label(r))).collect(),
            rings,
            bounds,
        }
    }
    pub fn contains(&self, [x, y, z]: Point) -> bool {
        let [l, b, r, t] = self.bounds;
        if x < l || x > r || y < b || y > t || (z - self.level).abs() > 0.3 {
            return false;
        }
        let inside = |ring: &Vec<Point>| {
            let mut yes = false;
            let Some(mut prev) = ring.last() else { return false };
            for p in ring {
                if (p[1] > y) != (prev[1] > y) && x < (prev[0] - p[0]) * (y - p[1]) / (prev[1] - p[1]) + p[0] {
                    yes = !yes;
                }
                prev = p;
            }
            yes
        };
        inside(&self.rings[0]) && !self.rings[1..].iter().any(inside)
    }
}

/// Immutable once built. Queries may use different days, speeds and access needs concurrently.
pub struct Station {
    nodes: Vec<Point>,
    // A dangling edge has no arcs, but later edges keep their model indices.
    edges: Vec<Option<Edge>>,
    levels: Vec<(f64, f64)>,
    numbers: numbers::Numbers,
    platforms: Vec<Area>,
    stops: Vec<Value>,
    entrances: Vec<Value>,
    sectors: Vec<Value>,
    pub stop_nodes: Vec<Vec<usize>>,
    components: Vec<usize>,
    main: usize,
    closures: Vec<(Value, Vec<usize>)>,
    outgoing: Vec<Vec<usize>>,
    incoming: Vec<Vec<usize>>,
    /// Halls and passages with their closures.
    halls: Vec<(Area, Value)>,
    /// Read with the first walk that is drawn: the obstacles of a large station take a while.
    floors: std::sync::OnceLock<floor::Floors>,
}
fn root(comp: &mut [usize], mut n: usize) -> usize {
    while comp[n] != n {
        comp[n] = comp[comp[n]];
        n = comp[n];
    }
    n
}
/// Closed from the first day until the last, which is open again. Without dates it is closed until further notice.
pub fn active(v: &Value, day: &str) -> bool {
    let date = |key: &str| {
        v[key].as_str().and_then(|s| s.get(..10)).filter(|s| s.as_bytes()[4] == b'-' && s.as_bytes()[7] == b'-')
    };
    v == true || v.is_object() && date("from").is_none_or(|d| d <= day) && date("until").is_none_or(|d| day < d)
}
fn closure(what: &str, v: &Value) -> Value {
    let mut out = json!({"what":what});
    for k in ["from", "until", "note"] {
        if v["closed"][k].is_string() {
            out[k] = v["closed"][k].clone();
        }
    }
    if v["name"].is_string() {
        out["name"] = v["name"].clone();
    }
    if what == "stop" {
        for k in ["ref", "uic", "mode"] {
            out[k] = label(&v[k]).into();
        }
    }
    if what == "area" {
        out["ref"] = list(&v["refs"]).iter().map(label).collect::<Vec<_>>().join("/").into();
    }
    if matches!(what, "area" | "edge" | "connector") {
        out["kind"] = v["kind"].clone();
    }
    out
}

/// Height of a station level, interpolating between the sorted model floors.
pub fn level_height(levels: &[(f64, f64)], level: f64) -> f64 {
    match levels {
        [] => level * 4.5,
        [(l, z)] => z + (level - l) * 4.5,
        levels => {
            let i = levels.partition_point(|(l, _)| *l <= level).clamp(1, levels.len() - 1);
            let ((a, x), (b, y)) = (levels[i - 1], levels[i]);
            x + (level - a) * (y - x) / (b - a)
        }
    }
}

impl Station {
    fn z(&self, level: f64) -> f64 {
        level_height(&self.levels, level)
    }
    /// Reads just the routing fields of a stations3d model. Keep the original indices.
    pub fn new(model: &Value) -> Result<Self, String> {
        let graph = &model["graph"];
        let nodes = Vec::<Point>::deserialize(&graph["nodes"]).map_err(|_| "invalid station nodes")?;
        let edges = graph["edges"].as_array().ok_or("invalid station edges")?;
        let n = nodes.len();
        let mut levels: Vec<_> =
            list(&model["levels"]).iter().filter_map(|l| Some((l["id"].as_f64()?, l["z"].as_f64()?))).collect();
        levels.sort_by(|a, b| a.0.total_cmp(&b.0));
        levels.dedup_by(|a, b| a.0 == b.0);
        let mut station = Self {
            nodes,
            levels,
            numbers: numbers::Numbers::read(&model["levels"]),
            edges: vec![],
            components: (0..n).collect(),
            main: 0,
            stop_nodes: vec![],
            closures: vec![],
            incoming: vec![vec![]; n],
            halls: list(&model["areas"])
                .iter()
                .filter(|a| a["kind"] == "floor")
                .map(|a| (Area::new(a), a["closed"].clone()))
                .collect(),
            floors: Default::default(),
            outgoing: vec![vec![]; n],
            stops: list(&model["stops"]).to_vec(),
            entrances: list(&model["entrances"]).to_vec(),
            sectors: list(&model["sectors"]).to_vec(),
            platforms: list(&model["areas"]).iter().filter(|a| a["kind"] == "platform").map(Area::new).collect(),
        };
        let mut landing = vec![0; n];
        for (i, v) in edges.iter().enumerate() {
            let node = |k: &str| index(&v[k]).filter(|&j| j < n);
            let Some((a, b)) = node("a").zip(node("b")).filter(|(a, b)| a != b) else {
                station.edges.push(None);
                continue;
            };
            let (p, q) = (station.nodes[a], station.nodes[b]);
            let kind = Kind::read(&v["kind"]);
            let geo = distance(p, q);
            let len = if kind == Elevator { 0. } else { v["len"].as_f64().filter(|l| *l >= 0.).unwrap_or(geo) };
            let rise = station.z(q[2]) - station.z(p[2]);
            let mut slope = number(&v["incline"]);
            let graded = matches!(kind, Walk | Ramp);
            if graded && rise.abs() > 0.05 {
                slope = rise.signum()
                    * if slope != 0. {
                        slope.abs()
                    } else if len > 0.5 {
                        rise.abs() / len
                    } else {
                        1.
                    };
            }
            let mut mask = match kind {
                Stairs => 1,
                Escalator => 2,
                _ => 0,
            };
            landing[a] |= mask;
            landing[b] |= mask;
            if v["wheelchair"] == false {
                mask |= 4;
            }
            if graded && slope.abs() > 0.080000001 {
                mask |= 8;
            }
            let heading = if geo > 0.3 && len >= 0.3 { (q[1] - p[1]).atan2(q[0] - p[0]) } else { f64::NAN };
            let oneway = v["oneway"] == true;
            station.edges.push(Some(Edge {
                a,
                b,
                kind,
                run: kind,
                len,
                rise,
                slope,
                heading,
                oneway,
                outdoor: v["outdoor"] == true,
                mask,
                entry: mask,
                platform: station.platforms.iter().position(|area| area.contains(along(p, q, 0.5))),
            }));
            let x = root(&mut station.components, a);
            station.components[x] = root(&mut station.components, b);
            station.outgoing[a].push(2 * i);
            station.incoming[b].push(2 * i);
            if !oneway {
                station.outgoing[b].push(2 * i + 1);
                station.incoming[a].push(2 * i + 1);
            }
            if v["closed"].is_object() || v["closed"] == true {
                station.closures.push((closure("edge", v), vec![i]));
            }
        }
        // Short landings between flights are part of the same climb.
        for e in station.edges.iter_mut().flatten() {
            if e.kind == Walk && e.len < 8. {
                e.entry |= landing[e.a] & landing[e.b];
                if e.entry & 1 != 0 {
                    e.run = Stairs;
                }
            }
        }
        let mut size = vec![0; n];
        for i in 0..n {
            let component = root(&mut station.components, i);
            station.components[i] = component;
            size[component] += 1;
        }
        station.main = station
            .stops
            .iter()
            .find_map(|s| station.components.get(index(&s["node"])?).copied())
            .or_else(|| station.components.iter().copied().max_by_key(|&i| size[i]))
            .unwrap_or(0);
        station.stop_nodes = station.stops.iter().map(|s| station.platform_nodes(s)).collect();
        station.sectors.sort_by_key(|s| label(&s["name"]));
        station.match_closures(model);
        if !model["solid"].is_null() {
            station.survey(|| model.clone());
        }
        Ok(station)
    }

    /// The floors and what stands on them, from the model with its `solid`. Drawn walks keep clear of it.
    /// It is read only for the first walk.
    pub fn survey(&self, model: impl FnOnce() -> Value) {
        self.floors.get_or_init(|| floor::Floors::read(&model(), |l| self.z(l)).unwrap_or_default());
    }

    /// The platforms along an edge, by their keys.
    pub fn platforms_of(&self, edge: usize) -> &[String] {
        self.edges.get(edge).and_then(Option::as_ref).and_then(|e| e.platform).map_or(&[], |i| &self.platforms[i].refs)
    }

    /// A release must not ship a graph that local routing could only read in part.
    pub fn has_complete_edges(&self) -> bool {
        !self.edges.is_empty() && self.edges.iter().all(Option::is_some)
    }

    fn match_closures(&mut self, model: &Value) {
        for what in ["connector", "area", "entrance"] {
            for v in list(&model[format!("{what}s")]).iter().filter(|v| v["closed"].is_object() || v["closed"] == true)
            {
                let area = Area::new(v);
                let line: Vec<_> = list(&v["line"]).iter().filter_map(point).collect();
                // Native models encode a missing list of floors as an empty array.
                let levels = list(&v["levels"]);
                let on_connector = |p: Point| {
                    if let Some(xy) = point(&v["xy"]) {
                        return distance(p, xy) < 2.5
                            && (levels.is_empty() || levels.iter().any(|l| (number(l) - p[2]).abs() < 0.3));
                    }
                    line.iter().any(|q| q[2] <= p[2] + 0.15)
                        && line.iter().any(|q| q[2] >= p[2] - 0.15)
                        && line.windows(2).any(|s| distance(p, along(s[0], s[1], project(s[0], s[1], p))) < 1.5)
                };
                let mut edges = vec![];
                for (i, e) in self.edges.iter().enumerate() {
                    let Some(e) = e else { continue };
                    let (p, q) = (self.nodes[e.a], self.nodes[e.b]);
                    if match what {
                        "connector" => e.kind == Kind::read(&v["kind"]) && on_connector(p) && on_connector(q),
                        "area" => area.contains(p) || area.contains(q),
                        _ => !e.outdoor && index(&v["node"]).is_some_and(|n| n == e.a || n == e.b),
                    } {
                        edges.push(i);
                    }
                }
                self.closures.push((closure(what, v), edges));
            }
        }
    }
    pub fn closed(&self, day: &str) -> Vec<bool> {
        let mut mask = vec![false; self.edges.len()];
        for (c, edges) in &self.closures {
            if active(c, day) {
                for &i in edges {
                    mask[i] = true;
                }
            }
        }
        mask
    }

    /// Compact binary serialization of a pre-built `Station` (skips runtime JSON parsing & polygon checks).
    pub fn encode_bin(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(self.nodes.len() * 24 + self.edges.len() * 48);
        let put_u32 = |o: &mut Vec<u8>, mut v: u32| {
            while v >= 0x80 {
                o.push((v as u8) | 0x80);
                v >>= 7;
            }
            o.push(v as u8);
        };
        let put_f64 = |o: &mut Vec<u8>, v: f64| o.extend_from_slice(&v.to_le_bytes());
        let put_str = |o: &mut Vec<u8>, s: &str| {
            put_u32(o, s.len() as u32);
            o.extend_from_slice(s.as_bytes());
        };
        let put_val = |o: &mut Vec<u8>, v: &Value| {
            let s = serde_json::to_string(v).unwrap_or_else(|_| "null".into());
            put_str(o, &s);
        };
        let put_area = |o: &mut Vec<u8>, a: &Area| {
            put_f64(o, a.level);
            for b in a.bounds {
                put_f64(o, b);
            }
            put_u32(o, a.refs.len() as u32);
            for r in &a.refs {
                put_str(o, r);
            }
            put_u32(o, a.rings.len() as u32);
            for ring in &a.rings {
                put_u32(o, ring.len() as u32);
                for p in ring {
                    put_f64(o, p[0]);
                    put_f64(o, p[1]);
                    put_f64(o, p[2]);
                }
            }
        };
        put_u32(&mut out, self.nodes.len() as u32);
        for p in &self.nodes {
            put_f64(&mut out, p[0]);
            put_f64(&mut out, p[1]);
            put_f64(&mut out, p[2]);
        }
        put_u32(&mut out, self.edges.len() as u32);
        for e in &self.edges {
            match e {
                None => out.push(0),
                Some(e) => {
                    let k = |k: Kind| match k {
                        Walk => 0u8,
                        Stairs => 1,
                        Escalator => 2,
                        Ramp => 3,
                        Elevator => 4,
                    };
                    let mut flags = 1u8;
                    if e.oneway {
                        flags |= 2;
                    }
                    if e.outdoor {
                        flags |= 4;
                    }
                    if e.platform.is_some() {
                        flags |= 8;
                    }
                    out.push(flags);
                    put_u32(&mut out, e.a as u32);
                    put_u32(&mut out, e.b as u32);
                    out.push((k(e.kind) << 4) | k(e.run));
                    put_f64(&mut out, e.len);
                    put_f64(&mut out, e.rise);
                    put_f64(&mut out, e.slope);
                    put_f64(&mut out, e.heading);
                    out.push(e.mask);
                    out.push(e.entry);
                    if let Some(p) = e.platform {
                        put_u32(&mut out, p as u32);
                    }
                }
            }
        }
        put_u32(&mut out, self.levels.len() as u32);
        for &(a, b) in &self.levels {
            put_f64(&mut out, a);
            put_f64(&mut out, b);
        }
        out.push(u8::from(self.numbers.plain));
        put_u32(&mut out, self.numbers.floors.len() as u32);
        for &(a, b) in &self.numbers.floors {
            put_f64(&mut out, a);
            put_f64(&mut out, b);
        }
        put_u32(&mut out, self.platforms.len() as u32);
        for a in &self.platforms {
            put_area(&mut out, a);
        }
        put_val(&mut out, &Value::Array(self.stops.clone()));
        put_val(&mut out, &Value::Array(self.entrances.clone()));
        put_val(&mut out, &Value::Array(self.sectors.clone()));
        put_u32(&mut out, self.stop_nodes.len() as u32);
        for sn in &self.stop_nodes {
            put_u32(&mut out, sn.len() as u32);
            for &x in sn {
                put_u32(&mut out, x as u32);
            }
        }
        put_u32(&mut out, self.components.len() as u32);
        for &c in &self.components {
            put_u32(&mut out, c as u32);
        }
        put_u32(&mut out, self.main as u32);
        put_u32(&mut out, self.closures.len() as u32);
        for (v, es) in &self.closures {
            put_val(&mut out, v);
            put_u32(&mut out, es.len() as u32);
            for &x in es {
                put_u32(&mut out, x as u32);
            }
        }
        put_u32(&mut out, self.halls.len() as u32);
        for (a, v) in &self.halls {
            put_area(&mut out, a);
            put_val(&mut out, v);
        }
        out
    }

    pub fn decode_bin(data: &[u8]) -> Result<Self, String> {
        let mut at = 0usize;
        let get_u8 = |at: &mut usize| -> Result<u8, String> {
            let b = *data.get(*at).ok_or("station bin truncated")?;
            *at += 1;
            Ok(b)
        };
        let get_u32 = |at: &mut usize| -> Result<u32, String> {
            let (mut val, mut shift) = (0u32, 0u32);
            loop {
                let b = get_u8(at)?;
                val |= ((b & 0x7f) as u32) << shift;
                if b < 0x80 {
                    return Ok(val);
                }
                shift += 7;
                if shift >= 32 {
                    return Err("station bin varint overflow".into());
                }
            }
        };
        let get_f64 = |at: &mut usize| -> Result<f64, String> {
            let slice = data.get(*at..*at + 8).ok_or("station bin truncated f64")?;
            *at += 8;
            Ok(f64::from_le_bytes(slice.try_into().unwrap()))
        };
        let get_str = |at: &mut usize| -> Result<String, String> {
            let n = get_u32(at)? as usize;
            let slice = data.get(*at..*at + n).ok_or("station bin truncated str")?;
            *at += n;
            std::str::from_utf8(slice).map(str::to_owned).map_err(|_| "station bin invalid utf8".into())
        };
        let get_val = |at: &mut usize| -> Result<Value, String> {
            let s = get_str(at)?;
            serde_json::from_str(&s).map_err(|e| format!("station bin json: {e}"))
        };
        let get_area = |at: &mut usize| -> Result<Area, String> {
            let level = get_f64(at)?;
            let bounds = [get_f64(at)?, get_f64(at)?, get_f64(at)?, get_f64(at)?];
            let n_refs = get_u32(at)? as usize;
            let mut refs = Vec::with_capacity(n_refs);
            for _ in 0..n_refs {
                refs.push(get_str(at)?);
            }
            let n_rings = get_u32(at)? as usize;
            let mut rings = Vec::with_capacity(n_rings);
            for _ in 0..n_rings {
                let n_pts = get_u32(at)? as usize;
                let mut ring = Vec::with_capacity(n_pts);
                for _ in 0..n_pts {
                    ring.push([get_f64(at)?, get_f64(at)?, get_f64(at)?]);
                }
                rings.push(ring);
            }
            Ok(Area { level, refs, rings, bounds })
        };
        let n_nodes = get_u32(&mut at)? as usize;
        let mut nodes = Vec::with_capacity(n_nodes);
        for _ in 0..n_nodes {
            nodes.push([get_f64(&mut at)?, get_f64(&mut at)?, get_f64(&mut at)?]);
        }
        let n_edges = get_u32(&mut at)? as usize;
        let mut edges = Vec::with_capacity(n_edges);
        let mut outgoing = vec![Vec::new(); n_nodes];
        let mut incoming = vec![Vec::new(); n_nodes];
        let dec_k = |b: u8| -> Result<Kind, String> {
            match b {
                0 => Ok(Walk),
                1 => Ok(Stairs),
                2 => Ok(Escalator),
                3 => Ok(Ramp),
                4 => Ok(Elevator),
                _ => Err("station bin bad kind".into()),
            }
        };
        for i in 0..n_edges {
            let flags = get_u8(&mut at)?;
            if flags == 0 {
                edges.push(None);
                continue;
            }
            let a = get_u32(&mut at)? as usize;
            let b = get_u32(&mut at)? as usize;
            if a >= n_nodes || b >= n_nodes {
                return Err("station bin edge out of range".into());
            }
            let kr = get_u8(&mut at)?;
            let kind = dec_k(kr >> 4)?;
            let run = dec_k(kr & 0x0f)?;
            let len = get_f64(&mut at)?;
            let rise = get_f64(&mut at)?;
            let slope = get_f64(&mut at)?;
            let heading = get_f64(&mut at)?;
            let mask = get_u8(&mut at)?;
            let entry = get_u8(&mut at)?;
            let platform = if flags & 8 != 0 { Some(get_u32(&mut at)? as usize) } else { None };
            let oneway = flags & 2 != 0;
            let outdoor = flags & 4 != 0;
            edges.push(Some(Edge { a, b, kind, run, len, rise, slope, heading, oneway, outdoor, mask, entry, platform }));
            outgoing[a].push(2 * i);
            incoming[b].push(2 * i);
            if !oneway {
                outgoing[b].push(2 * i + 1);
                incoming[a].push(2 * i + 1);
            }
        }
        let n_levels = get_u32(&mut at)? as usize;
        let mut levels = Vec::with_capacity(n_levels);
        for _ in 0..n_levels {
            levels.push((get_f64(&mut at)?, get_f64(&mut at)?));
        }
        let plain = get_u8(&mut at)? != 0;
        let n_floors = get_u32(&mut at)? as usize;
        let mut floors_v = Vec::with_capacity(n_floors);
        for _ in 0..n_floors {
            floors_v.push((get_f64(&mut at)?, get_f64(&mut at)?));
        }
        let numbers = numbers::Numbers { floors: floors_v, plain };
        let n_plat = get_u32(&mut at)? as usize;
        let mut platforms = Vec::with_capacity(n_plat);
        for _ in 0..n_plat {
            platforms.push(get_area(&mut at)?);
        }
        let arr = |v: Value| match v {
            Value::Array(a) => Ok(a),
            _ => Err("station bin expected array".to_string()),
        };
        let stops = arr(get_val(&mut at)?)?;
        let entrances = arr(get_val(&mut at)?)?;
        let sectors = arr(get_val(&mut at)?)?;
        let n_sn = get_u32(&mut at)? as usize;
        let mut stop_nodes = Vec::with_capacity(n_sn);
        for _ in 0..n_sn {
            let m = get_u32(&mut at)? as usize;
            let mut v = Vec::with_capacity(m);
            for _ in 0..m {
                v.push(get_u32(&mut at)? as usize);
            }
            stop_nodes.push(v);
        }
        let n_comp = get_u32(&mut at)? as usize;
        let mut components = Vec::with_capacity(n_comp);
        for _ in 0..n_comp {
            components.push(get_u32(&mut at)? as usize);
        }
        let main = get_u32(&mut at)? as usize;
        let n_cl = get_u32(&mut at)? as usize;
        let mut closures = Vec::with_capacity(n_cl);
        for _ in 0..n_cl {
            let v = get_val(&mut at)?;
            let m = get_u32(&mut at)? as usize;
            let mut es = Vec::with_capacity(m);
            for _ in 0..m {
                es.push(get_u32(&mut at)? as usize);
            }
            closures.push((v, es));
        }
        let n_halls = get_u32(&mut at)? as usize;
        let mut halls = Vec::with_capacity(n_halls);
        for _ in 0..n_halls {
            halls.push((get_area(&mut at)?, get_val(&mut at)?));
        }
        if at != data.len() {
            return Err("station bin trailing bytes".into());
        }
        Ok(Station {
            nodes,
            edges,
            levels,
            numbers,
            platforms,
            stops,
            entrances,
            sectors,
            stop_nodes,
            components,
            main,
            closures,
            outgoing,
            incoming,
            halls,
            floors: Default::default(),
        })
    }
}

#[cfg(test)]
mod tests;
