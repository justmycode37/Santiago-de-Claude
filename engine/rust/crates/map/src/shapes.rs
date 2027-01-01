//! Lines, areas and dots a host lays on the ground (docs/map-engine.md, "Shapes"): pistes, trails, the plan of a station.
//! They are cut into the ground's tiles and drawn with it, so they lie on the land without knowing of it.
use crate::camera::{lon_lat, mercator, TileId};
use crate::land::Eye;
use crate::look::{Look, LookKind, Solid};
use crate::mesh::{Mesh, Vertex};
use crate::rule::{Bits, Ease, Rule, Value};
use crate::style::{Corners, Ends};
use crate::tile::{Spot, EXTENT};
use crate::ways::Ways;
use glam::DVec2;
use rustc_hash::FxHasher;
use serde::Deserialize;
use serde_json::{json, Value as Json};
use std::collections::BTreeMap;
use std::hash::{Hash, Hasher};

/// The deepest tile they are cut into: finer than the ground's own, whose units are half a metre.
pub const DEEPEST: u8 = 20;
/// So far over the edge of a tile they go on, for lines that are wide: units of the tile.
const OVER: f64 = EXTENT as f64 / 8.;
/// A finger never means what is farther away, points.
const REACH: f64 = 44.;
/// A line or a dot this near is meant rather than the area it lies on.
const NEAR: f64 = 12.;
/// Corners of a circle.
const ROUND: usize = 72;
/// Metres round the equator.
const EARTH: f64 = 40_075_016.686;

/// A number, or `[[zoom, number], …]` with all between them.
#[derive(Clone, Deserialize)]
#[serde(untagged)]
enum Size {
    Always(f64),
    By(Vec<[f64; 2]>),
}
impl Size {
    fn rule(&self, of: impl Fn(f64) -> f64) -> Rule {
        let number = |n: f64| Rule::Value(Value::Number(Bits(of(n))));
        match self {
            Self::Always(n) => number(*n),
            Self::By(stops) if stops.is_empty() => number(0.),
            Self::By(stops) => {
                let stops = stops.iter().map(|[zoom, n]| (Bits(*zoom), number(*n))).collect();
                Rule::Ramp(Ease::Power(Bits(1.)), Box::new(Rule::Zoom), stops)
            }
        }
    }
}
fn at(r: &Rule, zoom: f64) -> f64 {
    r.at(zoom).as_number().unwrap_or(0.)
}

/// A shape as the host tells it.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Told {
    #[serde(default)]
    lines: Vec<Vec<[f64; 2]>>,
    /// The outer ring, then the holes.
    #[serde(default)]
    area: Vec<Vec<[f64; 2]>>,
    /// Longitude, latitude, metres.
    circle: Option<[f64; 3]>,
    dot: Option<[f64; 2]>,
    stroke: Option<[f64; 4]>,
    fill: Option<[f64; 4]>,
    width: Option<Size>,
    /// Of a dot, points.
    radius: Option<Size>,
    /// On and off, in widths of the line.
    #[serde(default)]
    dash: Vec<f64>,
    #[serde(default)]
    butt: bool,
    zooms: Option<[f64; 2]>,
    #[serde(default)]
    order: f64,
    tap: Option<Json>,
    lift: Option<Lift>,
}
/// The line is that of a lift: where its ropes stand they take its place from near.
#[derive(Clone, Copy, PartialEq, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Lift {
    Open,
    Closed,
}

#[derive(Clone, Copy, PartialEq)]
enum Kind {
    Line,
    Area,
    Dot,
}

struct Shape {
    kind: Kind,
    /// Places of the world, 0…1. The rings of an area are closed without their first point again.
    parts: Vec<Vec<DVec2>>,
    low: DVec2,
    high: DVec2,
    ends: Ends,
    /// What is drawn of it, from the lowest: an area, or a line along all parts.
    looks: Vec<Look>,
    /// Half of what a line or a dot is wide.
    half: Rule,
    zooms: [f64; 2],
    order: f64,
    tap: Option<Json>,
    lift: Option<Lift>,
    /// The cableway it is, once that is known.
    rope: Option<u32>,
}

impl Shape {
    fn new(t: Told) -> Option<Self> {
        let place = |p: &[f64; 2]| mercator(p[0], p[1]);
        let points = |l: &Vec<[f64; 2]>| l.iter().map(place).filter(|p| p.is_finite()).collect::<Vec<_>>();
        let ring = |l: &Vec<[f64; 2]>| {
            let mut ring = points(l);
            while ring.len() > 1 && ring.first() == ring.last() {
                ring.pop();
            }
            ring
        };
        let (kind, mut parts) = if let Some(p) = &t.dot {
            (Kind::Dot, vec![vec![place(p)]])
        } else if let Some([lon, lat, metres]) = t.circle {
            let far = metres / (EARTH * lat.to_radians().cos());
            let corner = |i| DVec2::from_angle(i as f64 / ROUND as f64 * std::f64::consts::TAU) * far;
            (Kind::Area, vec![(0..ROUND).map(|i| mercator(lon, lat) + corner(i)).collect()])
        } else if t.area.is_empty() {
            (Kind::Line, t.lines.iter().map(points).filter(|l| l.len() > 1).collect())
        } else {
            (Kind::Area, t.area.iter().map(ring).collect())
        };
        if kind == Kind::Area {
            // (an outer ring that is none has no holes either)
            if parts.first().is_none_or(|outer| outer.len() < 3) {
                return None;
            }
            parts.retain(|r| r.len() > 2);
        }
        let all = || parts.iter().flatten().copied();
        let low = all().reduce(DVec2::min).filter(|p| p.is_finite())?;
        let high = all().reduce(DVec2::max)?;

        let zooms = t.zooms.unwrap_or([0., 99.]);
        let look = |colour: [f64; 4], kind| Look {
            least: Bits(zooms[0]),
            most: Bits(zooms[1]),
            colour: Rule::Value(Value::Colour(
                [colour[0] * colour[3], colour[1] * colour[3], colour[2] * colour[3], colour[3]].map(Bits),
            )),
            opacity: Rule::Value(Value::Number(Bits(1.))),
            kind,
            solid: Solid::Never,
            aside: false,
        };
        let none = || Rule::Value(Value::Number(Bits(0.)));
        let line = |width, dash| LookKind::Line { width, blur: none(), offset: none(), dash };
        let width = t.width.unwrap_or(Size::Always(1.));
        let mut looks = vec![];
        let half;
        if kind == Kind::Dot {
            let radius = t.radius.unwrap_or(Size::Always(4.));
            // (the edge lies round the dot and under it)
            let edge = match (&t.stroke, &width) {
                (Some(_), Size::Always(w)) => *w,
                (Some(_), Size::By(w)) => w.first().map_or(0., |w| w[1]),
                (None, _) => 0.,
            };
            half = radius.rule(|r| r + edge);
            looks.extend(t.stroke.map(|c| look(c, line(radius.rule(|r| 2. * (r + edge)), None))));
            looks.extend(t.fill.map(|c| look(c, line(radius.rule(|r| 2. * r), None))));
        } else {
            half = if t.stroke.is_some() { width.rule(|w| w / 2.) } else { none() };
            let dash = match t.dash[..] {
                [on] => vec![on, on],
                _ => t.dash,
            };
            let dash = (!dash.is_empty())
                .then(|| Rule::Value(Value::List(dash.into_iter().map(|d| Value::Number(Bits(d))).collect())));
            if kind == Kind::Area {
                looks.extend(t.fill.map(|c| look(c, LookKind::Area { pattern: None })));
            }
            looks.extend(t.stroke.map(|c| look(c, line(width.rule(|w| w), dash))));
        }
        let ends = if t.butt { Ends::Butt } else { Ends::Round };
        Some(Self {
            kind,
            parts,
            low,
            high,
            ends,
            looks,
            half,
            zooms,
            order: t.order,
            tap: t.tap,
            lift: t.lift,
            rope: None,
        })
    }

    fn draw(&self, mesh: &mut Mesh, tile: TileId, numbers: &mut impl FnMut(&Look) -> u16) {
        let (low, side) = tile.square();
        let units = f64::from(EXTENT) / side;
        let [from, to] = [self.low, self.high].map(|p| (p - low) * units);
        let end = f64::from(EXTENT) + OVER;
        if from.max_element() > end || to.min_element() < -OVER {
            return;
        }
        let is_inside = from.min_element() >= -OVER && to.max_element() <= end;
        let local = |p: &DVec2| (*p - low) * units;
        for look in &self.looks {
            let number = numbers(look);
            if matches!(look.kind, LookKind::Area { .. }) {
                let rings: Vec<Vec<DVec2>> = self.parts.iter().map(|r| r.iter().map(local).collect()).collect();
                let cut = |r: Vec<DVec2>| if is_inside { r } else { cut_ring(r, -OVER, end) };
                let mut rings: Vec<Vec<Spot>> = rings.into_iter().map(|r| spots(&cut(r))).collect();
                if rings[0].len() < 3 {
                    continue;
                }
                // (which way a ring goes says whether it is a hole)
                for (i, r) in rings.iter_mut().enumerate() {
                    if (turns(r) > 0.) != (i == 0) {
                        r.reverse();
                    }
                }
                mesh.area(&rings, number);
                continue;
            }
            for part in &self.parts {
                let line: Vec<DVec2> = part.iter().map(local).collect();
                match self.kind {
                    Kind::Dot => mesh.dot(line[0].as_vec2().into(), number),
                    Kind::Area if is_inside => mesh.line(&spots(&line), true, self.ends, Corners::Round, number),
                    Kind::Line if is_inside => mesh.line(&spots(&line), false, self.ends, Corners::Round, number),
                    _ => {
                        let first = (self.kind == Kind::Area).then(|| line[0]);
                        let line: Vec<DVec2> = line.into_iter().chain(first).collect();
                        for piece in cut_line(&line, -OVER, end) {
                            mesh.line(&spots(&piece), false, self.ends, Corners::Round, number);
                        }
                    }
                }
            }
        }
    }

    /// How far its edge is from a point of the screen, points, and the place there; 0 inside an area.
    fn away(&self, eye: &Eye, finger: DVec2, under: Option<DVec2>) -> Option<(f64, DVec2)> {
        if let Some(p) = under.filter(|p| self.kind == Kind::Area && self.holds(*p)) {
            return Some((0., p));
        }
        let half = at(&self.half, eye.camera.zoom);
        let mut best: Option<(f64, DVec2)> = None;
        let mut take = |distance: f64, place: DVec2| {
            if best.is_none_or(|b| distance < b.0) {
                best = Some((distance, place));
            }
        };
        for part in &self.parts {
            let first = (self.kind == Kind::Area).then(|| part[0]);
            let mut last: Option<(DVec2, DVec2)> = None;
            for p in part.iter().copied().chain(first) {
                let Some((spot, _)) = eye.spot(p) else {
                    last = None;
                    continue;
                };
                let (from, place) = last.unwrap_or((spot, p));
                let way = spot - from;
                let t = ((finger - from).dot(way) / way.length_squared().max(1e-9)).clamp(0., 1.);
                take((from + way * t).distance(finger), place.lerp(p, t));
                last = Some((spot, p));
            }
        }
        best.map(|(distance, place)| ((distance - half).max(0.), place))
            .filter(|(distance, place)| *distance <= REACH && !eye.is_hidden(*place))
    }
    fn holds(&self, p: DVec2) -> bool {
        if p.cmplt(self.low).any() || p.cmpgt(self.high).any() {
            return false;
        }
        let crosses =
            |a: DVec2, b: DVec2| (a.y > p.y) != (b.y > p.y) && p.x < a.x + (p.y - a.y) / (b.y - a.y) * (b.x - a.x);
        let edges = |r: &Vec<DVec2>| (0..r.len()).filter(|i| crosses(r[*i], r[(i + 1) % r.len()])).count();
        self.parts.iter().map(edges).sum::<usize>() % 2 == 1
    }
}

fn spots(line: &[DVec2]) -> Vec<Spot> {
    // (as the mesh rounds them: what falls together there is one point)
    let mut out: Vec<Spot> = line.iter().map(|p| p.round().as_vec2().into()).collect();
    out.dedup();
    out
}
/// Twice the area; above 0 where the mesh takes a ring for an outer one.
fn turns(ring: &[Spot]) -> f32 {
    (0..ring.len())
        .map(|i| {
            let (a, b) = (ring[i], ring[(i + 1) % ring.len()]);
            (a[0] - b[0]) * (a[1] + b[1])
        })
        .sum()
}

/// The pieces of a line inside a square.
fn cut_line(line: &[DVec2], low: f64, high: f64) -> Vec<Vec<DVec2>> {
    let mut out: Vec<Vec<DVec2>> = vec![];
    let mut goes_on = false;
    for w in line.windows(2) {
        let (a, way) = (w[0], w[1] - w[0]);
        let (mut from, mut to) = (0f64, 1f64);
        for (start, along) in [(a.x, way.x), (a.y, way.y)] {
            if along == 0. {
                if start < low || start > high {
                    to = -1.;
                }
                continue;
            }
            let (s, t) = ((low - start) / along, (high - start) / along);
            (from, to) = (from.max(s.min(t)), to.min(s.max(t)));
        }
        if from >= to {
            goes_on = false;
            continue;
        }
        if !goes_on || from > 0. {
            out.push(vec![a + way * from]);
        }
        if let Some(piece) = out.last_mut() {
            piece.push(a + way * to);
        }
        goes_on = to == 1.;
    }
    out
}

/// What of an area lies inside a square.
fn cut_ring(mut ring: Vec<DVec2>, low: f64, high: f64) -> Vec<DVec2> {
    for (axis, edge, sign) in [(0, low, 1.), (0, high, -1.), (1, low, 1.), (1, high, -1.)] {
        let inside = |p: DVec2| (p[axis] - edge) * sign;
        let mut out = Vec::with_capacity(ring.len() + 4);
        for i in 0..ring.len() {
            let (a, b) = (ring[i], ring[(i + 1) % ring.len()]);
            let (da, db) = (inside(a), inside(b));
            if da >= 0. {
                out.push(a);
            }
            if (da >= 0.) != (db >= 0.) {
                out.push(a.lerp(b, da / (da - db)));
            }
        }
        ring = out;
    }
    ring
}

/// All shapes there are, in the sets the host sends them in.
#[derive(Default)]
pub struct Shapes {
    sets: BTreeMap<String, Vec<Shape>>,
    /// Another one with each change.
    pub version: u32,
    /// For which of these, and how many regions of ways, it was asked which cableways the lifts are.
    hung: (u32, u32),
}

impl Shapes {
    /// - Returns: whether it could be read; if not, the set stays as it was
    pub fn update(&mut self, set: &str, json: &str) -> bool {
        let told: Vec<Told> = match serde_json::from_str(json) {
            Ok(t) => t,
            Err(e) => {
                log::error!("the shapes of {set} cannot be read: {e}");
                return false;
            }
        };
        let shapes: Vec<Shape> = told.into_iter().filter_map(Shape::new).collect();
        if shapes.is_empty() {
            if self.sets.remove(set).is_none() {
                return true;
            }
        } else {
            self.sets.insert(set.into(), shapes);
        }
        self.version += 1;
        true
    }
    /// Finds the cableways that are the lifts among them, and tells them of it.
    pub fn hang(&mut self, ways: &mut Ways) {
        if self.hung == (self.version, ways.came) {
            return;
        }
        ways.lifts.clear();
        let mut has_found = false;
        for s in self.sets.values_mut().flatten() {
            let (Some(lift), Some(line)) = (s.lift.filter(|_| s.kind == Kind::Line), s.parts.first()) else { continue };
            if s.rope.is_none() {
                let Some((rope, is_slim)) = ways.lift(line) else { continue };
                s.looks.iter_mut().for_each(|l| l.solid = Solid::Lift { is_slim });
                (s.rope, has_found) = (Some(rope), true);
            }
            // (of two on one rope an open one is enough)
            let is_closed = lift == Lift::Closed;
            s.rope.map(|rope| ways.lifts.entry(rope).and_modify(|c| *c &= is_closed).or_insert(is_closed));
        }
        self.version += u32::from(has_found);
        self.hung = (self.version, ways.came);
    }
    pub fn is_empty(&self) -> bool {
        self.sets.is_empty()
    }

    /// All, from the lowest.
    fn sorted(&self) -> Vec<(&str, &Shape)> {
        let mut all: Vec<_> = self.sets.iter().flat_map(|(n, s)| s.iter().map(move |s| (n.as_str(), s))).collect();
        all.sort_by(|a, b| a.1.order.total_cmp(&b.1.order));
        all
    }

    /// The triangles of each tile, and a number that is another one if they are.
    pub fn cut(
        &self,
        tiles: impl Iterator<Item = TileId>,
        mut numbers: impl FnMut(&Look) -> u16,
        mut done: impl FnMut(TileId, u64, &[Vertex], &[u32]),
    ) {
        let all = self.sorted();
        for t in tiles {
            let mut mesh = Mesh::default();
            for (_, s) in &all {
                s.draw(&mut mesh, t, &mut numbers);
            }
            let mut holds = FxHasher::default();
            bytemuck::cast_slice::<Vertex, u8>(&mesh.vertices).hash(&mut holds);
            let holds = if mesh.indices.is_empty() { 0 } else { holds.finish() | 1 };
            done(t, holds, &mesh.vertices, &mesh.indices);
        }
    }

    /// The shape with a `tap` that is meant by a finger: `{set, tap, place, distance}`.
    pub fn hit(&self, eye: &Eye, finger: DVec2) -> Option<String> {
        let (zoom, under) = (eye.camera.zoom, eye.place(finger));
        let mut best: Option<(f64, String)> = None;
        // (of two as near the upper one)
        for (set, s) in self.sorted().into_iter().rev() {
            let Some(tap) = s.tap.as_ref().filter(|_| zoom >= s.zooms[0] && zoom < s.zooms[1]) else { continue };
            let Some((distance, place)) = s.away(eye, finger, under) else { continue };
            let counts = if s.kind == Kind::Area { distance + NEAR } else { distance };
            if best.as_ref().is_none_or(|b| counts < b.0) {
                let hit = json!({"set": set, "tap": tap, "place": lon_lat(place), "distance": distance});
                best = Some((counts, hit.to_string()));
            }
        }
        best.map(|b| b.1)
    }
}

#[cfg(test)]
mod tests;
