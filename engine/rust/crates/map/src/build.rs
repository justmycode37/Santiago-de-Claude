//! From the files of a tile to what is drawn of it. It needs nothing but the style, so it runs wherever there is time: on
//! threads of the phone, in a worker of the browser.
use crate::camera::TileId;
use crate::look::{Look, LookKind, Solid};
use crate::mesh::{Mesh, Vertex};
use crate::rule::{Asked, Bits, Rule, Value};
use crate::style::{Paint, Placement, SignLook, Style};
use crate::tile::{self, Kind, Spot, EXTENT};
use crate::tunnels;
use kante_station::Order;
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};
use std::sync::Arc;

/// Corners that follow each other in `Built::indices` and belong to one layer.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Run {
    pub least: f32,
    pub most: f32,
    /// It lies over the land's relief, not under it.
    pub over: bool,
    pub from: u32,
    pub to: u32,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Sign {
    /// Which layer of the style: the later ones have room first.
    pub layer: u16,
    pub look: u16,
    pub rank: f32,
    pub text: Rule,
    pub place: Place,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
pub enum Place {
    Spot(Spot),
    Line(Vec<Spot>),
    /// Along the line, once in its middle.
    Middle(Vec<Spot>),
}

/// How a layer's signs stand, and how they look.
#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct SignKind {
    pub least: Bits,
    pub most: Bits,
    pub text_turns: bool,
    pub icon_turns: bool,
    /// The name of a town or a village: a host's signs make way for it.
    pub is_place: bool,
    pub look: SignLook,
}

/// What a job makes of a file: the areas, lines and signs of a tile; the pixels of a picture from the air; the metres of the
/// land; the buildings of a cell; the shapes or a painted page of a kind of vehicle.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[repr(u8)]
pub enum What {
    Ground,
    Photo,
    Land,
    Houses,
    Station,
    Vehicle,
    /// The levels of a station (src/levels).
    Levels,
    /// A picture the host lays over the ground.
    Overlay,
    Trees,
    /// A level of detail of one.
    Landmark,
    /// Those of a neighbourhood.
    Cableways,
    /// The land and the streets at the start of a walk (src/hill.rs).
    Hill,
    /// A station by itself (src/viewer.rs).
    Viewer,
    /// Where the country's bridges are, and the floors of its tunnels (src/ways.rs).
    Ways,
    /// What is dug into the ground of a square (src/dug.rs).
    Dug,
    /// The bridges of a square, the long ones or the others (src/bridges.rs).
    Bridges,
    /// The tracks and roads that vehicles go along (`kante_rules::vehicles::run`): of no place, and no layer's.
    Lines,
}
impl What {
    /// By their numbers, by which a browser's workers are told of them.
    const ALL: [Self; 17] = {
        use What::*;
        [
            Ground, Photo, Land, Houses, Station, Vehicle, Levels, Overlay, Trees, Landmark, Cableways, Hill, Viewer,
            Ways, Dug, Bridges, Lines,
        ]
    };
    /// It is for a layer or an overlay, and the same in every style.
    pub fn is_of_layers(self) -> bool {
        !matches!(self, Self::Ground | Self::Photo | Self::Land)
    }
}
impl Built {
    /// It is the same in every style.
    pub fn is_of_layers(&self) -> bool {
        self.raw.as_ref().is_some_and(|(what, _)| what.is_of_layers())
    }
}
impl From<u8> for What {
    fn from(n: u8) -> Self {
        Self::ALL.get(usize::from(n)).copied().unwrap_or(Self::Ground)
    }
}

/// The plan of a house: its outlines and courtyards, in units of the tile. A roof on pillars is none.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct House {
    low: Spot,
    high: Spot,
    rings: Vec<Vec<Spot>>,
}
impl House {
    fn new(rings: Vec<Vec<Spot>>) -> Self {
        let all = || rings.iter().flatten();
        let low = all().fold([f32::MAX; 2], |a, p| [a[0].min(p[0]), a[1].min(p[1])]);
        let high = all().fold([f32::MIN; 2], |a, p| [a[0].max(p[0]), a[1].max(p[1])]);
        Self { low, high, rings }
    }
    pub fn holds(&self, [x, y]: Spot) -> bool {
        if x < self.low[0] || y < self.low[1] || x > self.high[0] || y > self.high[1] {
            return false;
        }
        let crosses =
            |a: Spot, b: Spot| (a[1] > y) != (b[1] > y) && x < a[0] + (y - a[1]) / (b[1] - a[1]) * (b[0] - a[0]);
        let edges = |r: &Vec<Spot>| (0..r.len()).filter(|i| crosses(r[*i], r[(i + 1) % r.len()])).count();
        self.rings.iter().map(edges).sum::<usize>() % 2 == 1
    }
}

#[derive(Default, Serialize, Deserialize)]
pub struct Built {
    /// Of anything but the ground; empty: the file could not be read.
    pub raw: Option<(What, Vec<u8>)>,
    #[serde(skip)]
    pub vertices: Vec<Vertex>,
    #[serde(skip)]
    pub indices: Vec<u32>,
    pub runs: Vec<Run>,
    pub looks: Vec<Look>,
    /// Where houses stand, for what goes under them.
    pub houses: Vec<House>,
    pub signs: Vec<Sign>,
    pub sign_kinds: Vec<SignKind>,
}

struct Seen<'a>(&'a tile::Layer, &'a tile::Feature);
impl Asked for Seen<'_> {
    fn value(&self, key: &str) -> Option<Value> {
        self.0.value(self.1, key).cloned()
    }
    fn kind(&self) -> &'static str {
        match self.1.kind {
            Kind::Point => "Point",
            Kind::Line => "LineString",
            Kind::Area => "Polygon",
        }
    }
}

/// Numbers things that are the same alike.
struct Numbers<T>(FxHashMap<Arc<T>, u16>, Vec<Arc<T>>);
impl<T: Eq + std::hash::Hash + Clone> Numbers<T> {
    fn new() -> Self {
        Self(FxHashMap::default(), vec![])
    }
    fn of(&mut self, thing: T) -> Option<u16> {
        if let Some(n) = self.0.get(&thing) {
            return Some(*n);
        }
        let n = u16::try_from(self.1.len()).ok()?;
        let thing = Arc::new(thing);
        self.0.insert(thing.clone(), n);
        self.1.push(thing);
        Some(n)
    }
    fn all(self) -> Vec<T> {
        drop(self.0);
        self.1.into_iter().map(Arc::unwrap_or_clone).collect()
    }
}

/// - `files`: of the ground one for each source, else the one there is
pub fn make(what: What, style: &Style, id: TileId, files: &[Option<Vec<u8>>]) -> Built {
    let file = files.first().and_then(Option::as_deref);
    let raw = match what {
        What::Ground => return build(style, id, files),
        What::Photo => file.and_then(crate::photo::decode),
        What::Land => file.and_then(|f| crate::land::decode(f, id)),
        What::Houses => file.and_then(crate::houses::read),
        What::Trees => crate::trees::read(id, files),
        What::Landmark => file.and_then(|f| crate::landmarks::read(f, id)),
        What::Station => file.zip(files.get(1).and_then(Option::as_deref)).and_then(|(f, o)| Order::make(o, f)),
        What::Vehicle => file.and_then(|f| crate::vehicles::read(f, id)),
        What::Levels => crate::levels::read(files),
        What::Overlay => file.and_then(crate::photo::decode_overlay),
        What::Cableways => crate::cableways::read(id, files),
        What::Ways => crate::ways::read(id, files),
        What::Dug => file.and_then(crate::dug::read),
        What::Bridges => file.and_then(crate::bridges::read),
        What::Hill => crate::hill::read(style, files),
        What::Viewer => crate::viewer::read(files),
        What::Lines => kante_rules::vehicles::run(files),
    };
    let raw = raw.unwrap_or_default();
    Built { raw: Some((what, raw)), ..Default::default() }
}

/// - `files`: one for each source of the style, `None` where it has nothing there. A damaged one counts as none.
pub fn build(style: &Style, id: TileId, files: &[Option<Vec<u8>>]) -> Built {
    let sources: Vec<Vec<tile::Layer>> = files
        .iter()
        .enumerate()
        .map(|(i, file)| {
            let is_drawn = |name: &str| style.layers.iter().any(|l| l.source == i && l.from == name);
            let signs_tunnels = id.z >= tunnels::FROM && is_drawn(tunnels::MOUTHS);
            let wanted = |name: &str| is_drawn(name) || signs_tunnels && name == tunnels::STREETS;
            let mut layers = file.as_ref().and_then(|b| tile::read(b, wanted).ok()).unwrap_or_default();
            if signs_tunnels {
                let streets = layers.iter().find(|l| l.name == tunnels::STREETS);
                layers.extend(streets.map(|l| tunnels::mouths(l, id)));
            }
            layers
        })
        .collect();
    // A tile is drawn from its own zoom on, and for a little while further out, until a coarser one is there. The deepest
    // are drawn however near one goes.
    let deepest = style.sources.iter().map(|s| s.deepest).max().unwrap_or(0);
    let (low, high) = (f64::from(id.z) - 1., if id.z < deepest { f64::from(id.z) + 1. } else { f64::MAX });

    let mut mesh = Mesh::default();
    let (mut looks, mut kinds) = (Numbers::new(), Numbers::new());
    let (mut runs, mut signs): (Vec<Run>, Vec<Sign>) = (vec![], vec![]);
    let houses = sources.iter().flatten().filter(|l| l.name == "building").flat_map(|l| {
        let is_house =
            |f: &&tile::Feature| f.kind == Kind::Area && l.value(f, "class").and_then(Value::as_text) != Some("roof");
        l.features.iter().filter(is_house).map(|f| House::new(l.shape(f)))
    });
    let houses = houses.collect();
    for (number, layer) in style.layers.iter().enumerate() {
        if layer.least >= high || layer.most <= low {
            continue;
        }
        let Some(from) = sources.get(layer.source).and_then(|s| s.iter().find(|l| l.name == layer.from)) else {
            continue;
        };
        let first = mesh.indices.len() as u32;
        let mut lines: FxHashMap<(Rule, u16), Vec<Vec<Spot>>> = FxHashMap::default();
        for f in &from.features {
            // (points are in no area or line, and most layers of a tile have none)
            if f.kind == Kind::Point && !matches!(layer.paint, Paint::Sign(_)) {
                continue;
            }
            let seen = Seen(from, f);
            if layer.filter.as_ref().is_some_and(|r| !r.takes(&seen, f64::from(id.z))) {
                continue;
            }
            let s = |r: &Rule| r.settle(&seen);
            let is_line = matches!(layer.paint, Paint::Line { .. });
            let solid = Solid::of(&layer.from, is_line, |key| seen.value(key));
            let aside = crate::look::is_aside(&layer.name);
            let mut look = |colour, opacity, kind| {
                let (least, most) = (Bits(layer.least), Bits(layer.most));
                let look = Look { least, most, colour, opacity, kind, solid, aside };
                if look.is_never_seen() {
                    None
                } else {
                    looks.of(look)
                }
            };
            match &layer.paint {
                Paint::Area { colour, opacity, pattern } => {
                    if f.kind != Kind::Area {
                        continue;
                    }
                    let kind = LookKind::Area { pattern: pattern.as_ref().map(s) };
                    if let Some(look) = look(s(colour), s(opacity), kind) {
                        mesh.area(&from.shape(f), look);
                    }
                }
                Paint::Line { colour, opacity, width, blur, offset, dash, ends, corners } => {
                    let dash = dash.as_ref().map(s);
                    let kind = LookKind::Line { width: s(width), blur: s(blur), offset: s(offset), dash };
                    if let Some(look) = look(s(colour), s(opacity), kind) {
                        for line in from.shape(f) {
                            mesh.line(&line, f.kind == Kind::Area, *ends, *corners, look);
                        }
                    }
                }
                Paint::Sign(rules) => {
                    let text = s(&rules.text);
                    let look = rules.look.settle(&seen);
                    let empty = |r: &Rule| matches!(r, Rule::Value(v) if v.as_text().is_none_or(str::is_empty) && v.as_number().is_none());
                    if empty(&text) && empty(&look.icon) {
                        continue;
                    }
                    let kind = SignKind {
                        least: Bits(layer.least),
                        most: Bits(layer.most),
                        text_turns: rules.text_turns,
                        icon_turns: rules.icon_turns,
                        is_place: layer.from == "place",
                        look,
                    };
                    let Some(look) = kinds.of(kind) else { continue };
                    let shape = from.shape(f);
                    if rules.placement == Placement::Line {
                        // (a street comes in pieces: only the whole of it has room for its name)
                        lines.entry((text, look)).or_default().extend(shape.into_iter().filter(|l| l.len() > 1));
                        continue;
                    }
                    let rank = s(&rules.rank).at(f64::from(id.z)).as_number().unwrap_or(0.) as f32;
                    if rules.placement == Placement::Middle && f.kind != Kind::Point {
                        signs.extend(shape.into_iter().filter(|l| l.len() > 1).map(|line| Sign {
                            layer: number as u16,
                            look,
                            rank,
                            text: text.clone(),
                            place: Place::Middle(line),
                        }));
                        continue;
                    }
                    let spots = match f.kind {
                        Kind::Point => shape.into_iter().flatten().collect(),
                        _ => shape.first().and_then(|l| middle(l)).into_iter().collect::<Vec<_>>(),
                    };
                    // (what lies beyond the edge is in the next tile too)
                    let inside = |p: &Spot| p.iter().all(|v| (0. ..EXTENT).contains(v));
                    signs.extend(spots.into_iter().filter(inside).map(|p| Sign {
                        layer: number as u16,
                        look,
                        rank,
                        text: text.clone(),
                        place: Place::Spot(p),
                    }));
                }
            }
        }
        let mut lines: Vec<_> = lines.into_iter().collect();
        lines.sort_by_key(|((_, look), l)| (*look, l.first().map(|l| l[0].map(f32::to_bits))));
        for ((text, look), lines) in lines {
            signs.extend(joined(lines).into_iter().map(|line| Sign {
                layer: number as u16,
                look,
                rank: 0.,
                text: text.clone(),
                place: Place::Line(line),
            }));
        }
        let to = mesh.indices.len() as u32;
        if to > first {
            let over = number >= style.relief;
            runs.push(Run { least: layer.least as f32, most: layer.most as f32, over, from: first, to });
        }
    }
    Built {
        raw: None,
        vertices: mesh.vertices,
        indices: mesh.indices,
        runs,
        looks: looks.all(),
        houses,
        signs,
        sign_kinds: kinds.all(),
    }
}

fn middle(line: &[Spot]) -> Option<Spot> {
    let long = |w: &[Spot]| (w[1][0] - w[0][0]).hypot(w[1][1] - w[0][1]);
    let mut left = line.windows(2).map(long).sum::<f32>() / 2.;
    for w in line.windows(2) {
        let l = long(w);
        if l > 0. && left <= l {
            let t = left / l;
            return Some([w[0][0] + (w[1][0] - w[0][0]) * t, w[0][1] + (w[1][1] - w[0][1]) * t]);
        }
        left -= l;
    }
    line.first().copied()
}

/// Lines that begin where another ends become one.
fn joined(lines: Vec<Vec<Spot>>) -> Vec<Vec<Spot>> {
    let key = |p: Spot| p.map(f32::to_bits);
    let mut out: Vec<Option<Vec<Spot>>> = vec![];
    let mut ends: FxHashMap<[u32; 2], usize> = FxHashMap::default();
    for mut line in lines {
        for _ in 0..2 {
            let (a, b) = (line[0], line[line.len() - 1]);
            if a == b {
                break;
            }
            let (at, other) = match (ends.get(&key(a)), ends.get(&key(b))) {
                (Some(i), _) => (a, *i),
                (_, Some(i)) => (b, *i),
                _ => break,
            };
            let Some(mut other) = out[other].take() else { break };
            ends.remove(&key(other[0]));
            ends.remove(&key(other[other.len() - 1]));
            // Both so that one ends where the next begins.
            if at == a {
                if other[0] == a {
                    other.reverse();
                }
                other.extend_from_slice(&line[1..]);
                line = other;
            } else {
                if other[0] != b {
                    other.reverse();
                }
                line.extend_from_slice(&other[1..]);
            }
        }
        // (where three meet the first two are joined, and the third is one of its own)
        let (a, b) = (key(line[0]), key(line[line.len() - 1]));
        ends.entry(a).or_insert(out.len());
        ends.entry(b).or_insert(out.len());
        out.push(Some(line));
    }
    out.into_iter().flatten().collect()
}

/// What goes from the browser's worker to its page: the triangles as they are, the rest in one piece.
impl Built {
    pub fn pack(&self) -> [Vec<u8>; 3] {
        let rest = bincode::serialize(self).unwrap_or_default();
        [bytemuck::cast_slice(&self.vertices).to_vec(), bytemuck::cast_slice(&self.indices).to_vec(), rest]
    }
    pub fn unpack(vertices: &[u8], indices: &[u8], rest: &[u8]) -> Option<Self> {
        let mut out: Self = bincode::deserialize(rest).ok()?;
        // (copied: bytes from elsewhere need not lie on a whole corner)
        out.vertices = vec![bytemuck::Zeroable::zeroed(); vertices.len() / size_of::<Vertex>()];
        bytemuck::cast_slice_mut(&mut out.vertices).copy_from_slice(vertices);
        out.indices = vec![0; indices.len() / 4];
        bytemuck::cast_slice_mut(&mut out.indices).copy_from_slice(indices);
        Some(out)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_worker_makes_what_was_asked_for() {
        for (n, what) in What::ALL.into_iter().enumerate() {
            assert_eq!((what as usize, What::from(n as u8)), (n, what));
        }
    }

    #[test]
    fn pieces_of_a_street_are_one_line() {
        let p = |x: f32| [x, 0.];
        let lines = vec![vec![p(0.), p(1.)], vec![p(3.), p(2.)], vec![p(1.), p(2.)], vec![p(9.), p(10.)]];
        let mut out = joined(lines);
        out.sort_by_key(Vec::len);
        assert_eq!(out[0], [p(9.), p(10.)]);
        let mut long = out[1].clone();
        if long[0] != p(0.) {
            long.reverse();
        }
        assert_eq!(long, [p(0.), p(1.), p(2.), p(3.)]);
    }

    #[test]
    fn the_middle_of_a_line() {
        assert_eq!(middle(&[[0., 0.], [2., 0.], [10., 0.]]), Some([5., 0.]));
    }

    #[test]
    fn a_house_holds_what_is_inside_its_walls_and_not_its_courtyard() {
        let square = |a: f32, b: f32| vec![[a, a], [b, a], [b, b], [a, b]];
        let h = House::new(vec![square(0., 10.), square(4., 6.)]);
        assert!(h.holds([2., 2.]) && h.holds([5., 8.]));
        assert!(!h.holds([5., 5.]) && !h.holds([11., 5.]) && !h.holds([5., -1.]));
    }
}
