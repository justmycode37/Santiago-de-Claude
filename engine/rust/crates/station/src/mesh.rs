//! The triangles of a station, at three levels of detail. Flat faces of one tone each; what is painted along a ribbon (the
//! sleepers and rails of a track, the white line of a platform) is the shader's (crates/map/shaders/stations.slang).
use crate::file::{Body, BodyKind, Flight, FlightKind, Lift, Mast, Plan, Platform, Thing, ThingKind, Track};
use crate::rails::Rails;
use glam::{Vec2, Vec3};
use serde::{Deserialize, Serialize};
use std::f32::consts::TAU;
use std::ops::{Range, RangeInclusive};

/// What a face is made of; the shader's table has the same order.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Tone {
    Platform,
    Side,
    Bed,
    Bridge,
    Rail,
    Post,
    Roof,
    Wall,
    Step,
    Well,
    Sign,
    Ink,
    Face,
    Machine,
    Wood,
    Glass,
    Wire,
    /// The bed of a track with sleepers and rails, one that lies in a street, and the edge of a platform with its line.
    Track,
    Street,
    Kerb,
    /// A roof without walls, or of glass: a sheet one sees through a little.
    Pane,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Vertex {
    /// Steps of `Mesh::step`, round the station's middle and over its level.
    pub at: [i16; 3],
    pub tone: u8,
    /// 255: open to the sky; less: shade that is always there.
    pub shade: u8,
    /// Where the face looks, 127 = 1.
    pub normal: [i8; 3],
    /// 127: all there; less: thinner, at the ends of tracks.
    pub share: i8,
    /// Ribbons: 1/32 m along, 1/512 of half the gauge across. Solids: `v` is the height over the ground, 1/32 m. Wells: `u`
    /// is which well.
    pub u: i16,
    pub v: i16,
}

/// Through which one looks into a flight under the ground.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, bytemuck::Pod, bytemuck::Zeroable, Serialize, Deserialize)]
pub struct Mouth {
    /// Metres round the station's middle; `height` is of the ground round it.
    pub middle: [f32; 2],
    pub along: [f32; 2],
    pub half: [f32; 2],
    pub height: f32,
    pub pad: f32,
}
/// So many of them a station has at most: what a shader can be told at once.
pub const MOUTHS: usize = 256;

/// Of the triangles at each level: near, middle, far.
pub type Spans = [Range<u32>; 3];
pub const NEAR: usize = 0;
pub const FAR: usize = 2;

/// Between two corners, metres.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Bounds {
    pub low: Vec3,
    pub high: Vec3,
}
impl Default for Bounds {
    fn default() -> Self {
        Self { low: Vec3::INFINITY, high: Vec3::NEG_INFINITY }
    }
}
impl Bounds {
    pub fn add(&mut self, p: Vec3) {
        (self.low, self.high) = (self.low.min(p), self.high.max(p));
    }
    pub fn is_empty(&self) -> bool {
        self.low.x > self.high.x
    }
}

/// Some 100 m of a station.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Piece {
    pub bounds: Bounds,
    pub spans: Spans,
}
/// What stands for one of swisstopo's buildings, or is on a landmark's bridge: it is not drawn where a landmark stands in
/// its place.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Part {
    pub key: u64,
    /// The piece it is in, and which of that one's triangles are its own.
    pub piece: usize,
    pub spans: Spans,
    /// Of `Mesh::panes`.
    pub panes: Range<u32>,
}
/// Something written, on a sign or a board.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Words {
    pub text: String,
    /// Its middle, which way it is read, and the letters' size (an em), metres.
    pub at: Vec3,
    pub right: Vec3,
    pub high: f32,
}
/// A landmark's bridge that has its rails itself: its building's number, its middle in the station's metres, and how far
/// the rails go from there.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Carrier {
    pub key: u64,
    pub middle: Vec2,
    pub reach: f32,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Mesh {
    /// Metres.
    pub step: f32,
    #[serde(skip)]
    pub vertices: Vec<Vertex>,
    #[serde(skip)]
    pub indices: Vec<u32>,
    pub pieces: Vec<Piece>,
    pub parts: Vec<Part>,
    pub mouths: Vec<Mouth>,
    pub words: Vec<Words>,
    /// The middles of its tracks, for `Rails`.
    pub rails: Vec<[Vec3; 2]>,
    /// Only near by: the insides of wells, the ends of tracks, glass and wires. Roofs that are sheets, from anywhere.
    pub wells: Range<u32>,
    pub tails: Range<u32>,
    pub glass: Range<u32>,
    pub wires: Range<u32>,
    pub panes: Range<u32>,
    /// Where those roofs, the wells, the words and the glass are. They may lie beside all pieces: Bern's Baldachin and the
    /// stairs under it, on the square.
    pub aside: Bounds,
    pub bounds: Bounds,
}

/// How long a piece is, about, and how many there are at most.
const PIECE: f32 = 110.;
const PIECES: usize = 10;

impl Mesh {
    /// - `reach`: how far the station goes from its middle, metres
    pub fn new(plan: &Plan, reach: f32, carriers: &[Carrier]) -> Self {
        let step = (reach / 32_000.).max(0.02);
        let mut b = Builder { step, carriers, ..Default::default() };
        b.build(plan);
        let cells = b.cells();
        let mut out = Self { step, pieces: vec![Piece::default(); cells.len()], ..Default::default() };
        out.parts = b.keyed.iter().map(|k| Part { key: k.key, ..Default::default() }).collect();
        // Level by level and piece by piece, so that neighbours at the same level are one draw; what may go last in each.
        for level in 0..3 {
            for (i, cell) in cells.iter().enumerate() {
                let start = out.indices.len() as u32;
                for &(part, ref solids) in cell {
                    let from = out.indices.len() as u32;
                    for s in solids.iter().map(|s| &b.solid[*s as usize]).filter(|s| s.levels & (1 << level) != 0) {
                        out.indices.extend(s.corners);
                    }
                    if let Some(part) = part.and_then(|p| out.parts.get_mut(p)) {
                        part.piece = i;
                        part.spans[level] = from..out.indices.len() as u32;
                    }
                }
                let piece = &mut out.pieces[i];
                piece.spans[level] = start..out.indices.len() as u32;
                if level != 1 {
                    let all = &out.indices[start as usize..];
                    all.iter().for_each(|k| piece.bounds.add(b.place(*k)));
                }
            }
        }
        let mut put = |list: &[u32]| {
            let from = out.indices.len() as u32;
            out.indices.extend(list);
            from..out.indices.len() as u32
        };
        [out.wells, out.tails, out.glass, out.wires, out.panes] =
            [&b.wells, &b.tails, &b.glass, &b.wires, &b.panes].map(|l| put(l));
        for (part, k) in out.parts.iter_mut().zip(&b.keyed) {
            part.panes = out.panes.start + k.panes.start..out.panes.start + k.panes.end;
        }
        for k in b.wells.iter().chain(&b.glass).chain(&b.panes) {
            out.aside.add(b.place(*k));
        }
        b.words.iter().for_each(|w| out.aside.add(w.at));
        (0..b.vertices.len() as u32).for_each(|k| out.bounds.add(b.place(k)));
        (out.vertices, out.mouths, out.words) = (b.vertices, b.mouths, b.words);
        out.rails = Rails::of(&plan.tracks);
        out
    }

    /// As bytes, for another thread: the corners, the triangles, and the rest.
    pub fn pack(&self) -> Vec<u8> {
        let (v, i): (&[u8], &[u8]) = (bytemuck::cast_slice(&self.vertices), bytemuck::cast_slice(&self.indices));
        let mut out = Vec::with_capacity(8 + v.len() + i.len() + 4096);
        out.extend((v.len() as u32).to_le_bytes());
        out.extend((i.len() as u32).to_le_bytes());
        out.extend(v);
        out.extend(i);
        // (it holds numbers and words alone, which can always be written)
        out.extend(bincode::serialize(self).unwrap_or_default());
        out
    }
    pub fn unpack(bytes: &[u8]) -> Option<Self> {
        let (head, rest) = bytes.split_first_chunk::<8>()?;
        let [v, i] = [0, 4].map(|k| u32::from_le_bytes([head[k], head[k + 1], head[k + 2], head[k + 3]]) as usize);
        let (vertices, rest) = rest.split_at_checked(v)?;
        let (indices, rest) = rest.split_at_checked(i)?;
        let mut out: Self = bincode::deserialize(rest).ok()?;
        out.vertices = bytemuck::allocation::pod_collect_to_vec(vertices);
        out.indices = bytemuck::allocation::pod_collect_to_vec(indices);
        Some(out)
    }
    pub fn triangles(&self, level: usize) -> usize {
        self.pieces.iter().map(|p| p.spans[level].len() / 3).sum()
    }
}

struct Solid {
    corners: [u32; 3],
    levels: u8,
}
/// Triangles that may go: some of `solid` and some of `panes`.
struct Keyed {
    key: u64,
    solids: Range<u32>,
    panes: Range<u32>,
}

/// The levels a triangle is seen at.
const CLOSE: u8 = 1;
const MIDDLE: u8 = 2;
const AFAR: u8 = 4;
const ALL: u8 = 7;

/// Where new faces go.
#[derive(Clone, Copy, Default, PartialEq)]
enum Goal {
    #[default]
    Solid,
    Well,
    Tail,
    Glass,
    Wire,
    Pane,
}

struct Builder<'a> {
    step: f32,
    carriers: &'a [Carrier],
    vertices: Vec<Vertex>,
    solid: Vec<Solid>,
    mouths: Vec<Mouth>,
    words: Vec<Words>,
    wells: Vec<u32>,
    tails: Vec<u32>,
    glass: Vec<u32>,
    wires: Vec<u32>,
    panes: Vec<u32>,
    keyed: Vec<Keyed>,
    /// Stops of trams and buses, which have no tracks of their own.
    in_street: bool,
    goal: Goal,
    levels: u8,
    /// What new corners get.
    tone: Tone,
    shade: f32,
    foot: Option<f32>,
    share: f32,
}
impl Default for Builder<'_> {
    fn default() -> Self {
        Self {
            step: 0.02,
            carriers: &[],
            vertices: vec![],
            solid: vec![],
            mouths: vec![],
            words: vec![],
            wells: vec![],
            tails: vec![],
            glass: vec![],
            wires: vec![],
            panes: vec![],
            keyed: vec![],
            in_street: false,
            goal: Goal::Solid,
            levels: ALL,
            tone: Tone::Wall,
            shade: 1.,
            foot: None,
            share: 1.,
        }
    }
}

fn small(v: f32) -> i16 {
    v.round().clamp(-32_767., 32_767.) as i16
}
fn up(z: f32) -> Vec3 {
    Vec3::new(0., 0., z)
}
/// The way of an angle, and to the left of it.
fn ways(turn: f32) -> [Vec3; 2] {
    let (s, c) = turn.sin_cos();
    [Vec3::new(c, s, 0.), Vec3::new(-s, c, 0.)]
}

/// Directions across a line at its corners, long enough for ribbons to keep their width in bends.
pub(crate) fn across(line: &[Vec3]) -> Vec<Vec3> {
    let side = |a: usize, b: usize| {
        let d = (line[b] - line[a]).truncate();
        if d.length() > 1e-4 {
            d.perp() / d.length()
        } else {
            Vec2::ZERO
        }
    };
    let one = |i: usize| {
        let a = if i > 0 { side(i - 1, i) } else { side(i, i + 1) };
        let b = if i + 1 < line.len() { side(i, i + 1) } else { a };
        let m = a + b;
        if m.length() <= 0.3 {
            return a.extend(0.);
        }
        let n = m / m.length();
        (n / n.dot(b).max(0.5)).extend(0.)
    };
    (0..line.len()).map(one).collect()
}
/// How far along a line its corners are.
fn lengths(line: &[Vec3]) -> Vec<f32> {
    let mut at = 0.;
    let next = line.windows(2).map(|w| {
        at += w[0].distance(w[1]);
        at
    });
    std::iter::once(0.).chain(next).collect()
}
/// Which way an outline goes round: 1 against the clock, -1 with it.
fn inside(ring: &[Vec3]) -> f32 {
    let sum: f32 = (0..ring.len()).map(|i| ring[i].truncate().perp_dot(ring[(i + 1) % ring.len()].truncate())).sum();
    if sum >= 0. {
        1.
    } else {
        -1.
    }
}

/// The bed of a track lies so far below its rails' heads, metres, and is so much wider than its gauge on each side.
const BED: f32 = 0.16;
/// Half a rail's head.
const RAIL: f32 = 0.036;
/// How many metres of a track fade out where the station's piece of it ends.
const FADE: f32 = 48.;

impl Builder<'_> {
    fn place(&self, i: u32) -> Vec3 {
        Vec3::from(self.vertices[i as usize].at.map(f32::from)) * self.step
    }
    fn set(&mut self, tone: Tone, shade: f32, levels: u8) {
        (self.tone, self.shade, self.levels, self.foot) = (tone, shade, levels, None);
    }

    fn corner_at(&mut self, p: Vec3, n: Vec3, u: f32, v: Option<f32>) -> u32 {
        let byte = |x: f32| (x * 127.).round().clamp(-127., 127.) as i8;
        self.vertices.push(Vertex {
            at: (p / self.step).to_array().map(small),
            tone: self.tone as u8,
            shade: (self.shade * 255.).clamp(0., 255.) as u8,
            normal: n.to_array().map(byte),
            share: byte(self.share),
            u: small(u),
            v: small(v.unwrap_or(self.foot.map_or(100., |f| p.z - f) * 32.)),
        });
        self.vertices.len() as u32 - 1
    }
    fn corner(&mut self, p: Vec3, n: Vec3) -> u32 {
        self.corner_at(p, n, 0., None)
    }
    fn triangle(&mut self, corners: [u32; 3]) {
        match self.goal {
            Goal::Solid => self.solid.push(Solid { corners, levels: self.levels }),
            Goal::Well => self.wells.extend(corners),
            Goal::Tail => self.tails.extend(corners),
            Goal::Glass => self.glass.extend(corners),
            Goal::Wire => self.wires.extend(corners),
            Goal::Pane => self.panes.extend(corners),
        }
    }
    fn four(&mut self, [a, b, c, d]: [u32; 4]) {
        self.triangle([a, b, c]);
        self.triangle([a, c, d]);
    }
    /// - `u`: which well it is in
    fn quad_in(&mut self, p: [Vec3; 4], u: f32) {
        let m = (p[2] - p[0]).cross(p[3] - p[1]);
        if m.length() > 1e-5 {
            let four = p.map(|p| self.corner_at(p, m / m.length(), u, None));
            self.four(four);
        }
    }
    fn quad(&mut self, p: [Vec3; 4]) {
        self.quad_in(p, 0.);
    }
    /// The same with where the face looks at each of its corners: round.
    fn round_quad(&mut self, p: [Vec3; 4], n: [Vec3; 4]) {
        let four = std::array::from_fn(|i| self.corner(p[i], n[i]));
        self.four(four);
    }
    /// A box on its foot: `size.x` along `turn`, `size.y` across.
    fn block(&mut self, at: Vec3, size: Vec3, turn: f32, [top, bottom]: [bool; 2]) {
        let [u, w] = ways(turn);
        let (u, w, h) = (u * size.x / 2., w * size.y / 2., up(size.z));
        let c = [at - u - w, at + u - w, at + u + w, at - u + w];
        for i in 0..4 {
            let j = (i + 1) % 4;
            self.quad([c[i], c[j], c[j] + h, c[i] + h]);
        }
        if top {
            self.quad(c.map(|p| p + h));
        }
        if bottom {
            self.quad([c[3], c[2], c[1], c[0]]);
        }
    }
    /// A round post.
    fn post(&mut self, at: Vec3, height: f32, radius: f32, sides: u32) {
        let ring: Vec<[u32; 2]> = (0..sides)
            .map(|i| {
                let [n, _] = ways(i as f32 / sides as f32 * TAU);
                let p = at + n * radius;
                [self.corner(p, n), self.corner(p + up(height), n)]
            })
            .collect();
        for i in 0..ring.len() {
            let (a, b) = (ring[i], ring[(i + 1) % ring.len()]);
            self.four([a[0], b[0], b[1], a[1]]);
        }
    }
    /// A bar from one point to another.
    fn bar(&mut self, a: Vec3, b: Vec3, thick: f32) {
        let d = (b - a).normalize_or_zero();
        let side = if d.z.abs() > 0.95 { Vec3::X } else { d.cross(Vec3::Z).normalize_or_zero() };
        let (side, over) = (side * thick / 2., side.cross(d) * thick / 2.);
        let c = [-side - over, side - over, side + over, over - side];
        for i in 0..4 {
            let j = (i + 1) % 4;
            self.quad([a + c[i], b + c[i], b + c[j], a + c[j]]);
        }
    }
    /// The two sides of a strip from `a` to `b`, `h` down from it. `x` and `y`: from its middle to its left at both ends.
    fn sides(&mut self, a: Vec3, b: Vec3, x: Vec3, y: Vec3, h: Vec3) {
        self.quad([a - x - h, b - y - h, b - y, a - x]);
        self.quad([a + x, b + y, b + y - h, a + x - h]);
    }
    fn surface(&mut self, points: impl Iterator<Item = Vec3>, corners: &[u32]) {
        let base = self.vertices.len() as u32;
        points.for_each(|p| {
            self.corner(p, Vec3::Z);
        });
        for t in corners.as_chunks::<3>().0 {
            self.triangle(t.map(|c| base + c));
        }
    }

    fn build(&mut self, s: &Plan) {
        self.in_street = s.tracks.is_empty();
        s.tracks.iter().for_each(|t| self.track(t));
        self.set(Tone::Bed, 1., ALL);
        s.beds.iter().for_each(|(points, corners)| self.surface(points.iter().copied(), corners));
        self.set(Tone::Bridge, 1., ALL);
        for p in &s.piers {
            self.foot = Some(p.at.z);
            self.block(p.at, Vec3::new(0.9, p.wide, p.height), p.turn, [false; 2]);
        }
        s.platforms.iter().for_each(|p| self.platform(p));
        s.bodies.iter().for_each(|b| self.body(b));
        s.flights.iter().for_each(|f| self.flight(f));
        s.lifts.iter().for_each(|l| self.lift(l));
        s.decks.iter().for_each(|d| self.deck(&d.line, d.width));
        s.masts.iter().for_each(|m| self.mast(m));
        s.things.iter().for_each(|t| self.thing(t));
    }

    /// The bed as a ribbon with sleepers and rails painted on; near by, real rails lie on it.
    fn track(&mut self, t: &Track) {
        if t.line.len() < 2 {
            return;
        }
        let d = lengths(&t.line);
        let all = d[d.len() - 1];
        let cut = |at: f32| match d.iter().position(|v| *v >= at) {
            Some(i) if i > 0 => t.line[i - 1].lerp(t.line[i], (at - d[i - 1]) / (d[i] - d[i - 1]).max(1e-4)),
            _ => t.line[0],
        };
        let part = |a: f32, b: f32| -> Vec<Vec3> {
            let between = t.line.iter().zip(&d).filter(|(_, d)| **d > a + 0.05 && **d < b - 0.05).map(|(p, _)| *p);
            let end = if b >= all { t.line[t.line.len() - 1] } else { cut(b) };
            std::iter::once(cut(a)).chain(between).chain([end]).collect()
        };
        // The pieces that fade out are cut off where they begin to.
        let from = if t.fades[0] { FADE.min(all / 2.) } else { 0. };
        let to = if t.fades[1] { (all - FADE).max(all / 2.) } else { all };
        self.goal = Goal::Tail;
        if from > 0. {
            self.ribbon(&part(0., from), t, 0., |d| d / from);
        }
        if to < all {
            self.ribbon(&part(to, all), t, to, |d| 1. - d / (all - to));
        }
        self.goal = Goal::Solid;
        if to - from <= 0.5 {
            return;
        }
        for (a, b, key) in self.carried(t, &d, from..=to) {
            let first = self.solid.len() as u32;
            self.lay(&part(a, b), t, a);
            // (it goes when the landmark comes, which has rails of its own)
            if key != 0 {
                self.keyed.push(Keyed { key, solids: first..self.solid.len() as u32, panes: 0..0 });
            }
        }
        for r in &t.wires {
            let (a, b) = (from.max(r[0]), to.min(r[1]));
            if b - a > 5. {
                self.wire(&part(a, b));
            }
        }
        self.levels = ALL;
    }

    /// The bed, and near by the rails on it.
    fn lay(&mut self, line: &[Vec3], t: &Track, start: f32) {
        self.levels = ALL;
        self.ribbon(line, t, start, |_| 1.);
        self.set(Tone::Rail, 1., CLOSE);
        let w = across(line);
        let half = t.gauge / 2. + RAIL;
        for s in [-1., 1.] {
            for i in 1..line.len() {
                let (a, b) = (line[i - 1] + w[i - 1] * half * s + up(0.01), line[i] + w[i] * half * s + up(0.01));
                let (x, y) = (w[i - 1] * RAIL, w[i] * RAIL);
                self.quad([a - x, b - y, b + y, a + x]);
                if !t.in_street {
                    self.sides(a, b, x, y, up(0.15));
                }
            }
        }
        if t.rack {
            for i in 1..line.len() {
                let (a, b, x, y) = (line[i - 1] + up(0.03), line[i] + up(0.03), w[i - 1] * 0.05, w[i] * 0.05);
                self.quad([a - x, b - y, b + y, a + x]);
                self.sides(a, b, x, y, up(0.16));
            }
        }
        self.levels = ALL;
    }

    /// A track cut where it comes onto a landmark's bridge and leaves it: metres along it, and that one's key, 0 for the
    /// rest. - `d`: how far along its corners are
    fn carried(&self, t: &Track, d: &[f32], all: RangeInclusive<f32>) -> Vec<(f32, f32, u64)> {
        let (low, high) = all.into_inner();
        let mut on = vec![];
        for c in self.carriers.iter().filter(|_| t.on_bridge) {
            let mut span = None::<(f32, f32)>;
            for i in 1..t.line.len() {
                let a = t.line[i - 1].truncate() - c.middle;
                let u = t.line[i].truncate() - c.middle - a;
                let l = u.length_squared();
                let m = -a.dot(u) / l;
                let h = (c.reach * c.reach - (a + u * m).length_squared()) / l;
                if l <= 1e-6 || h <= 0. {
                    continue;
                }
                let (from, to) = ((m - h.sqrt()).max(0.), (m + h.sqrt()).min(1.));
                if from < to {
                    let long = d[i] - d[i - 1];
                    span = Some((span.map_or(d[i - 1] + long * from, |s| s.0), d[i - 1] + long * to));
                }
            }
            if let Some((a, b)) = span.map(|(a, b)| (a.max(low), b.min(high))).filter(|(a, b)| b - a > 0.5) {
                on.push((a, b, c.key));
            }
        }
        on.sort_by(|a, b| a.0.total_cmp(&b.0));
        let (mut out, mut at) = (vec![], low);
        for (from, to, key) in on {
            if to > at {
                if from - at > 0.05 {
                    out.push((at, from, 0));
                }
                out.push((at.max(from), to, key));
                at = to;
            }
        }
        if high - at > 0.05 || out.is_empty() {
            out.push((at, high, 0));
        }
        out
    }

    /// - `share`: how much of it there is so many metres along
    fn ribbon(&mut self, line: &[Vec3], t: &Track, start: f32, share: impl Fn(f32) -> f32) {
        let (w, d) = (across(line), lengths(line));
        let half = t.gauge / 2. + RAIL;
        let top = t.gauge / 2. + if t.gauge > 1.2 { 1.02 } else { 0.75 };
        let out = top + if t.on_bridge { 0.05 } else { 0.7 };
        let low = up(if t.in_street {
            0.3
        } else if t.on_bridge {
            0.75
        } else {
            0.4
        });
        (self.shade, self.foot) = (1., None);
        let mut rows: Vec<[u32; 6]> = vec![];
        for i in 0..line.len() {
            let bed = line[i] - up(if t.in_street { 0.015 } else { BED });
            // (where the count begins anew the pattern would run backwards: 960 m, longer than any station's piece)
            let u = (start + d[i]) % 960. * 32.;
            self.share = share(d[i]);
            self.tone = if t.in_street { Tone::Street } else { Tone::Track };
            let a = self.corner_at(bed - w[i] * top, Vec3::Z, u, Some(-top / half * 512.));
            let b = self.corner_at(bed + w[i] * top, Vec3::Z, u, Some(top / half * 512.));
            self.tone = Tone::Bed;
            let n = w[i].normalize_or_zero() * 0.7;
            let (right, left) = ((Vec3::Z - n).normalize(), (Vec3::Z + n).normalize());
            rows.push([
                a,
                b,
                self.corner(bed - w[i] * top, right),
                self.corner(bed - w[i] * out - low, right),
                self.corner(bed + w[i] * top, left),
                self.corner(bed + w[i] * out - low, left),
            ]);
        }
        for r in rows.windows(2) {
            for (x, y) in [(1, 0), (3, 2), (4, 5)] {
                self.four([r[0][x], r[1][x], r[1][y], r[0][y]]);
            }
        }
        self.share = 1.;
        if t.on_bridge {
            self.tone = Tone::Bridge;
            for i in 1..line.len() {
                let (a, b) = (line[i - 1] - up(0.35), line[i] - up(0.35));
                let (x, y, h) = (w[i - 1] * out, w[i] * out, up(0.9));
                self.quad([a - x - h, b - y - h, b - y + h * 0.35, a - x + h * 0.35]);
                self.quad([a + x + h * 0.35, b + y + h * 0.35, b + y - h, a + x - h]);
                self.quad([a + x - h, b + y - h, b - y - h, a - x - h]);
            }
        }
    }

    /// Contact wire and its carrier. The normal is the wire's direction, `v` its side: the shader makes it as wide as it
    /// has to be.
    fn wire(&mut self, line: &[Vec3]) {
        (self.goal, self.tone) = (Goal::Wire, Tone::Wire);
        for h in [5.5, 6.8] {
            for l in line.windows(2) {
                let (a, b) = (l[0] + up(h), l[1] + up(h));
                let d = (b - a).normalize_or_zero();
                let four = [(a, -1.), (b, -1.), (b, 1.), (a, 1.)].map(|(p, v)| self.corner_at(p, d, 0., Some(v)));
                self.four(four);
            }
        }
        self.goal = Goal::Solid;
    }

    fn platform(&mut self, p: &Platform) {
        self.set(Tone::Platform, 1., ALL);
        self.surface(p.rings.iter().flatten().copied(), &p.corners);
        let kerbed = p.over + 0.9;
        let mut at = 0;
        for (r, ring) in p.rings.iter().enumerate() {
            let n = ring.len();
            let turn = inside(ring) * if r == 0 { 1. } else { -1. };
            // Where each wall looks, and each corner: round where the outline is, not where it is a real corner.
            let out: Vec<Vec3> = (0..n)
                .map(|i| {
                    let d = ring[(i + 1) % n] - ring[i];
                    let w = Vec3::new(d.y, -d.x, 0.);
                    w * (turn / w.length().max(1e-4))
                })
                .collect();
            let round =
                |i: usize, o: usize| if out[i].dot(out[o]) > 0.7 { (out[i] + out[o]).normalize() } else { out[i] };
            for i in 0..n {
                let (a, b, beside) = (ring[i], ring[(i + 1) % n], p.kerbs[at + i]);
                let h = up(if beside { kerbed.min(p.deep) } else { p.deep });
                let (x, y) = (round(i, (i + n - 1) % n), round(i, (i + 1) % n));
                // Near by the edge is round, 4 cm of it.
                let (c0, d0) = (a + x * 0.04, b + y * 0.04);
                let (c, d) = (c0 - up(0.04), d0 - up(0.04));
                self.set(Tone::Side, 1., CLOSE);
                self.round_quad([c, d, b, a], [x, y, Vec3::Z, Vec3::Z]);
                if beside {
                    // The kerb's stone reaches out a little over the wall below it.
                    let (lip, e, f) = (up(0.16), a - x * 0.12, b - y * 0.12);
                    self.round_quad([c0 - lip, d0 - lip, d, c], [x, y, y, x]);
                    self.shade = 0.75;
                    self.quad([e - lip, f - lip, d0 - lip, c0 - lip]);
                    self.round_quad([e - h, f - h, f - lip, e - lip], [x, y, y, x]);
                    self.shade = 1.;
                } else {
                    self.round_quad([c0 - h, d0 - h, d, c], [x, y, y, x]);
                }
                self.levels = MIDDLE | AFAR;
                self.round_quad([a - h, b - h, b, a], [x, y, y, x]);
            }
            at += n;
        }
        self.line(p);
        self.levels = ALL;
    }

    /// The safety line: a ribbon along the edges with a track, the line painted on it. It bends with them. At stops in
    /// streets it is nearer to the edge.
    fn line(&mut self, p: &Platform) {
        const WIDE: f32 = 1.15;
        let Some(ring) = p.rings.first().filter(|r| r.len() > 2) else { return };
        let (n, turn, broad) = (ring.len(), inside(ring), if self.in_street { 0.55 } else { WIDE });
        let inward = |i: usize| {
            let d = (ring[(i + 1) % n] - ring[i]).truncate();
            (d.perp() / d.length().max(1e-4)).extend(0.) * turn
        };
        self.set(Tone::Kerb, 1., CLOSE);
        for i in (0..n).filter(|i| p.kerbs[*i]) {
            let (here, j) = (inward(i), (i + 1) % n);
            let joint = |other: usize| {
                let m = (here + inward(other)).normalize_or_zero();
                if !p.kerbs[other] || (here + inward(other)).length() < 0.5 {
                    return here * broad;
                }
                m / m.dot(here).max(0.6) * broad
            };
            let (a, b, x, y) = (ring[i] + up(0.012), ring[j] + up(0.012), joint((i + n - 1) % n), joint(j));
            let four = [(a, 0.), (b, 0.), (b + y, WIDE), (a + x, WIDE)]
                .map(|(p, v)| self.corner_at(p, Vec3::Z, 0., Some(v * 512.)));
            self.four(four);
        }
    }

    fn body(&mut self, b: &Body) {
        let (first, first_pane) = (self.solid.len() as u32, self.panes.len() as u32);
        let ground = b.points.iter().map(|p| p.z).fold(f32::INFINITY, f32::min);
        let is_sheet = matches!(b.kind, BodyKind::Glass | BodyKind::Roof | BodyKind::Skylight);
        // (of a sheet: the platform its shadow falls on)
        self.foot = match b.kind {
            BodyKind::House => Some(ground),
            BodyKind::Hall => None,
            _ if b.columns.is_empty() => Some(ground),
            _ => {
                let mut feet: Vec<f32> = b.columns.iter().map(|c| c.z).collect();
                feet.sort_by(f32::total_cmp);
                Some(feet[feet.len() / 2])
            }
        };
        self.shade = 1.;
        self.goal = if is_sheet { Goal::Pane } else { Goal::Solid };
        let round = round(b);
        for (t, n) in b.corners.as_chunks::<3>().0.iter().zip(round.as_chunks::<3>().0) {
            let p = t.map(|c| b.points[c as usize]);
            let m = (p[1] - p[0]).cross(p[2] - p[0]);
            let l = m.length();
            if l <= 1e-5 {
                continue;
            }
            let z = p.map(|p| p.z);
            let high = z.iter().copied().fold(f32::MIN, f32::max) - z.iter().copied().fold(f32::MAX, f32::min);
            self.tone = match b.kind {
                _ if is_sheet => Tone::Pane,
                _ if m.z.abs() / l > 0.3 => Tone::Roof,
                // (the edge of a roof is no wall)
                BodyKind::Hall if high < 2.5 => Tone::Bridge,
                _ => Tone::Wall,
            };
            // (what is smaller than a pixel from afar is left out there)
            self.levels = match l {
                l if l < 0.5 => CLOSE,
                l if l < 5. => CLOSE | MIDDLE,
                _ => ALL,
            };
            // (0 metres over the platform: it throws no shadow)
            let v = (b.kind == BodyKind::Skylight).then_some(0.);
            let three = std::array::from_fn(|i| self.corner_at(p[i], n[i], 0., v));
            self.triangle(three);
        }
        self.goal = Goal::Solid;
        self.set(Tone::Post, 1., ALL);
        for c in &b.columns {
            self.levels = CLOSE;
            self.post(c.truncate(), c.w, 0.14, 10);
            self.levels = MIDDLE;
            self.post(c.truncate(), c.w, 0.15, 4);
        }
        self.levels = ALL;
        if b.key != 0 {
            let (solids, panes) = (first..self.solid.len() as u32, first_pane..self.panes.len() as u32);
            self.keyed.push(Keyed { key: b.key, solids, panes });
        }
    }

    fn flight(&mut self, f: &Flight) {
        let [top, .., low] = f.line[..] else { return };
        if f.is_well {
            return self.well(f, top, low);
        }
        // In the open: a solid flight on its strings.
        let (w, d) = (across(&f.line), lengths(&f.line));
        self.foot = None;
        for i in 1..f.line.len() {
            let (a, b, x, y) = (f.line[i - 1], f.line[i], w[i - 1] * f.width / 2., w[i] * f.width / 2.);
            let is_ramp = f.kind == FlightKind::Ramp;
            self.set(Tone::Step, 1., if is_ramp { ALL } else { MIDDLE | AFAR });
            self.quad([a - x, b - y, b + y, a + x]);
            self.set(Tone::Side, 1., ALL);
            self.sides(a, b, x, y, up(0.45));
            self.quad([a + x, b + y, b - y, a - x].map(|p| p - up(0.45)));
            if !is_ramp {
                self.set(Tone::Step, 1., CLOSE);
                let n = (f.steps as f32 * (d[i] - d[i - 1]) / d[d.len() - 1].max(0.1)).round();
                self.steps(a, b, x, y, (n as u32).clamp(1, 120), 0.);
            }
            self.rails(a, b, x, y);
        }
        self.levels = ALL;
    }
    /// Treads and risers from `a` down to `b`.
    fn steps(&mut self, a: Vec3, b: Vec3, x: Vec3, y: Vec3, n: u32, well: f32) {
        for k in 0..n {
            let (s, e) = (k as f32 / n as f32, (k + 1) as f32 / n as f32);
            let (p, q, m, o) = (a.lerp(b, s), a.lerp(b, e), x.lerp(y, s), x.lerp(y, e));
            let flat = q.truncate().extend(p.z);
            self.quad_in([p - m, flat - o, flat + o, p + m], well);
            self.quad_in([flat - o, q - o, q + o, flat + o], well);
        }
    }
    /// Handrails on posts on both sides.
    fn rails(&mut self, a: Vec3, b: Vec3, x: Vec3, y: Vec3) {
        let n = (a.distance(b) / 2.4) as u32;
        for s in [-1., 1.] {
            let (a, b) = (a + x * s, b + y * s);
            self.set(Tone::Post, 1., CLOSE | MIDDLE);
            self.bar(a + Vec3::Z, b + Vec3::Z, 0.05);
            self.levels = CLOSE;
            for k in 0..=n.max(1) {
                let p = a.lerp(b, k as f32 / n.max(1) as f32);
                self.bar(p, p + Vec3::Z, 0.04);
            }
        }
    }
    /// A flight under the ground: steps between walls in a shaft, a parapet round its mouth.
    fn well(&mut self, f: &Flight, top: Vec3, low: Vec3) {
        let id = self.mouths.len() as f32;
        let along = (low - top).truncate();
        let run = along.length();
        if run <= 1.5 || self.mouths.len() >= MOUTHS {
            return;
        }
        // (one with a turn is looked into along its first piece)
        let next = if f.line.len() > 2 { f.line[1] } else { low };
        let first = (next - top).truncate().normalize_or_zero();
        let end = if f.line.len() == 2 || first.dot(along / run) > 0.985 { low } else { next };
        let way = (end - top).truncate();
        let l = way.length();
        if l <= 1.2 {
            return;
        }
        let u = way / l;
        let (d, w, fall) = (u.extend(0.), u.perp().extend(0.) * f.width / 2., top.z - end.z);
        // As far as one's head fits under the edge at its end: 2.6 m below the ground.
        let open = l.min((l * 0.62).max(l * (3. / fall.max(0.5)).min(1.)));
        self.mouths.push(Mouth {
            middle: (top.truncate() + u * open / 2.).into(),
            along: u.into(),
            half: [open / 2., f.width / 2.],
            height: top.z,
            pad: 0.,
        });
        self.set(Tone::Step, 1., ALL);
        self.goal = Goal::Well;
        let floor = end + d * 3.;
        if f.kind == FlightKind::Ramp {
            self.quad_in([top - w, end - w, end + w, top + w], id);
        } else {
            let n = (f.steps as f32 * l / run) as u32;
            self.steps(top, end, w, w, n.clamp(2, 60), id);
        }
        (self.tone, self.shade) = (Tone::Platform, 0.6);
        self.quad_in([end - w, floor - w, floor + w, end + w], id);
        (self.tone, self.shade) = (Tone::Well, 0.85);
        let at = |p: Vec3, z: f32| p.truncate().extend(z);
        for s in [-1., 1.] {
            let (a, foot, back) = (top + w * s, end + w * s, floor + w * s);
            self.quad_in([a - up(0.02), foot, at(foot, top.z), a], id);
            self.quad_in([foot, back, at(back, top.z - 0.4), at(foot, top.z)], id);
        }
        // The far wall over the passage, and the dark of the passage below it.
        let lip = top + d * open;
        self.quad_in([lip - w - up(0.5), lip + w - up(0.5), lip + w, lip - w], id);
        self.shade = 0.35;
        self.quad_in([floor - w, floor + w, at(floor, top.z) + w, at(floor, top.z) - w], id);
        // The parapet, on three sides.
        self.goal = Goal::Solid;
        self.set(Tone::Side, 1., CLOSE | MIDDLE);
        const TALL: f32 = 1.05;
        const THICK: f32 = 0.14;
        let (angle, out) = (u.to_angle(), w.normalize_or_zero() * THICK / 2.);
        let long = Vec3::new(open, THICK, TALL);
        self.block((top + lip) / 2. - w - out, long, angle, [true, false]);
        self.block((top + lip) / 2. + w + out, long, angle, [true, false]);
        self.block(lip + d * THICK / 2., Vec3::new(THICK, f.width + THICK * 2., TALL), angle, [true, false]);
        self.levels = ALL;
    }

    fn lift(&mut self, l: &Lift) {
        const WIDE: f32 = 2.;
        let high = if l.up > 0. { l.up + 2.7 } else { 2.9 };
        let [u, v] = ways(l.turn);
        self.set(Tone::Post, 1., CLOSE | MIDDLE);
        for (s, t) in [(-1., -1.), (-1., 1.), (1., -1.), (1., 1.)] {
            let at = l.at + (u * s + v * t) * WIDE / 2.;
            self.block(at, Vec3::new(0.12, 0.12, high), l.turn, [true, false]);
        }
        self.set(Tone::Roof, 1., ALL);
        self.block(l.at + up(high), Vec3::new(WIDE + 0.3, WIDE + 0.3, 0.18), l.turn, [true; 2]);
        self.set(Tone::Machine, 1., CLOSE | MIDDLE);
        self.block(l.at, Vec3::new(WIDE - 0.3, WIDE - 0.3, 0.12), l.turn, [true, false]);
        (self.goal, self.tone) = (Goal::Glass, Tone::Glass);
        self.block(l.at + up(0.05), Vec3::new(WIDE, WIDE, high - 0.05), l.turn, [false; 2]);
        (self.goal, self.levels) = (Goal::Solid, ALL);
    }

    fn deck(&mut self, line: &[Vec3], width: f32) {
        let w = if line.len() > 1 { across(line) } else { vec![] };
        for i in 1..w.len() {
            let (a, b, x, y) = (line[i - 1], line[i], w[i - 1] * width / 2., w[i] * width / 2.);
            self.set(Tone::Platform, 1., ALL);
            self.quad([a - x, b - y, b + y, a + x]);
            self.tone = Tone::Bridge;
            self.sides(a, b, x, y, up(0.5));
            self.quad([a + x, b + y, b - y, a - x].map(|p| p - up(0.5)));
            self.rails(a, b, x, y);
        }
        self.levels = ALL;
    }

    fn mast(&mut self, m: &Mast) {
        self.set(Tone::Post, 1., CLOSE);
        let u = ways(m.turn)[0] * m.reach;
        self.block(m.at, Vec3::new(0.2, 0.2, m.height + 0.5), m.turn, [true, false]);
        let mut bar = |from: f32, a: f32, to: f32, b: f32, thick| {
            self.bar(m.at + u * from + up(a), m.at + u * to + up(b), thick);
        };
        if m.reach > 5. {
            // A portal: a flat beam to its other foot.
            let (low, high) = (m.height - 0.1, m.height + 0.45);
            bar(0., low, 1., low, 0.1);
            bar(0., high, 1., high, 0.1);
            let n = ((m.reach / 1.6) as u32).max(2);
            for i in 0..n {
                let (a, b) = if i % 2 == 0 { (low, high) } else { (high, low) };
                bar(i as f32 / n as f32, a, (i + 1) as f32 / n as f32, b, 0.05);
            }
        } else if m.reach > 0. {
            bar(0., 7., 1., 6.8, 0.06);
            bar(0., 5.6, 1., 6.8, 0.06);
            bar(0., 5.75, 1., 5.55, 0.04);
        }
        self.levels = ALL;
    }

    fn write(&mut self, text: &str, at: Vec3, right: Vec3, high: f32) {
        if !text.is_empty() {
            self.words.push(Words { text: text.into(), at, right, high });
        }
    }
    fn thing(&mut self, t: &Thing) {
        let [u, v] = ways(t.turn);
        let (at, letters) = (t.at, t.text.chars().count());
        let of = |x: f32, y: f32, z: f32| Vec3::new(x, y, z);
        self.set(Tone::Post, 1., CLOSE);
        /// A plate standing across, words on both sides.
        fn plate(b: &mut Builder, t: &Thing, z: f32, [wide, tall]: [f32; 2], text: &str, high: f32) {
            let [u, v] = ways(t.turn);
            b.tone = Tone::Sign;
            b.block(t.at + up(z), Vec3::new(0.1, wide, tall), t.turn, [true; 2]);
            for s in [-1., 1.] {
                b.write(text, t.at + u * s * 0.056 + up(z + tall / 2.), v * s, high);
            }
        }
        match t.kind {
            ThingKind::Number => {
                self.post(at, 3.1, 0.045, 6);
                plate(self, t, 2.5, [0.75; 2], &t.text, if letters > 2 { 0.3 } else { 0.46 });
            }
            ThingKind::Stop => {
                // The post of a bus or tram stop: a small sign at its top, along the street.
                self.post(at, 2.75, 0.035, 6);
                self.tone = Tone::Sign;
                self.block(at + up(2.2), of(0.5, 0.05, 0.5), t.turn, [true; 2]);
                for s in [-1., 1.] {
                    let high = if letters > 1 { 0.22 } else { 0.32 };
                    self.write(&t.text, at + v * s * 0.03 + up(2.45), u * -s, high);
                }
            }
            ThingKind::Sector => {
                self.post(at, 3., 0.04, 6);
                let wide = if letters > 1 { 0.8 } else { 0.5 };
                plate(self, t, 2.55, [wide, 0.5], &t.text.replace('|', " "), 0.32);
            }
            ThingKind::Name => {
                // (a letter is about half as wide as it is high, and as wide as the narrow ones it is written in now)
                let wide = (letters as f32 * 0.6 * 0.3 + 0.5).max(2.);
                for s in [-1., 1.] {
                    self.post(at + v * s * (wide / 2. - 0.15), 2.95, 0.045, 6);
                }
                plate(self, t, 2.35, [wide, 0.6], &t.text, 0.3);
            }
            ThingKind::Clock => {
                self.post(at, 3., 0.045, 6);
                self.clock(at + up(3.35), u, 0.36);
            }
            ThingKind::Machine => {
                self.tone = Tone::Machine;
                self.block(at, of(0.55, 0.9, 1.95), t.turn, [true, false]);
            }
            ThingKind::Bench => {
                self.tone = Tone::Wood;
                self.block(at + up(0.42), of(0.42, 1.9, 0.06), t.turn, [true; 2]);
                self.block(at - u * 0.2 + up(0.55), of(0.05, 1.9, 0.35), t.turn, [true; 2]);
                self.tone = Tone::Post;
                for s in [-1., 1.] {
                    self.block(at + v * s * 0.7, of(0.36, 0.06, 0.42), t.turn, [true, false]);
                }
            }
            ThingKind::Shelter => self.shelter(at, t.size.max(2.), t.turn),
            ThingKind::Buffer => {
                self.tone = Tone::Side;
                self.block(at - up(0.1), of(0.9, 0.5, 0.75), t.turn, [true, false]);
                self.tone = Tone::Machine;
                self.block(at + up(0.65), of(0.25, 2.4, 0.35), t.turn, [true; 2]);
            }
        }
        self.levels = ALL;
    }
    fn shelter(&mut self, at: Vec3, long: f32, turn: f32) {
        const DEEP: f32 = 1.6;
        let [u, v] = ways(turn);
        for (a, b) in [(-1., -1.), (-1., 1.), (1., -1.), (1., 1.)] {
            let foot = at + v * a * (long / 2. - 0.05) + u * b * (DEEP / 2. - 0.05);
            self.block(foot, Vec3::new(0.08, 0.08, 2.35), turn, [true, false]);
        }
        self.set(Tone::Roof, 1., CLOSE | MIDDLE);
        self.block(at + up(2.35), Vec3::new(DEEP + 0.4, long + 0.3, 0.12), turn, [true; 2]);
        (self.goal, self.tone) = (Goal::Glass, Tone::Glass);
        let (back, front, side) = (at - u * DEEP / 2., at + u * DEEP / 2., v * long / 2.);
        let mut wall = |a: Vec3, b: Vec3| self.quad([a, b, b + up(2.3), a + up(2.3)]);
        wall(back - side, back + side);
        wall(back - side, front - side);
        wall(back + side, front + side);
        self.goal = Goal::Solid;
    }
    /// A white face to both sides, its marks and hands: it is eight past ten.
    fn clock(&mut self, at: Vec3, n: Vec3, r: f32) {
        const SIDES: usize = 20;
        let side = Vec3::Z.cross(n);
        let round = |i: usize| {
            let (s, c) = (i as f32 / SIDES as f32 * TAU).sin_cos();
            (side * c + up(s)) * r
        };
        for s in [-1., 1.] {
            self.tone = Tone::Face;
            let m = at + n * s * 0.07;
            let middle = self.corner(m, n * s);
            let ring: Vec<u32> = (0..SIDES).map(|i| self.corner(m + round(i), n * s)).collect();
            for i in 0..SIDES {
                self.triangle([middle, ring[i], ring[(i + 1) % SIDES]]);
            }
            self.tone = Tone::Ink;
            let mut hand = |degrees: f32, from: f32, to: f32, wide: f32| {
                let a = degrees.to_radians();
                let d = side * s * a.sin() + up(a.cos());
                let (e, o) = (d.cross(n) * wide / 2., at + n * s * 0.078);
                self.quad([o + d * from - e, o + d * to - e, o + d * to + e, o + d * from + e]);
            };
            for i in 0..12 {
                hand(i as f32 * 30., r * 0.8, r * 0.95, 0.035);
            }
            hand((10. + 8. / 60.) * 30., -0.05, r * 0.6, 0.05);
            hand(8. * 6., -0.05, r * 0.88, 0.04);
        }
        self.tone = Tone::Post;
        for i in 0..SIDES {
            let (p, q, h) = (at + round(i), at + round(i + 1), n * 0.07);
            self.quad([p - h, q - h, q + h, p + h]);
        }
    }

    /// The solid triangles of each piece of the station: what always stands there, and then what may go, one by one.
    #[allow(clippy::type_complexity)] // (which part they are, and their numbers)
    fn cells(&self) -> Vec<Vec<(Option<usize>, Vec<u32>)>> {
        if self.solid.is_empty() && self.keyed.is_empty() {
            return vec![];
        }
        let middle = |s: &Solid| s.corners.iter().map(|c| self.place(*c).truncate()).sum::<Vec2>() / 3.;
        let (low, high) = (self.solid.iter().map(middle))
            .fold((Vec2::INFINITY, Vec2::NEG_INFINITY), |(a, b), m| (a.min(m), b.max(m)));
        // Along the longer side only: a station is long, not deep.
        let axis = usize::from(high.x - low.x < high.y - low.y);
        let all = (high[axis] - low[axis]).max(1.);
        let n = ((all / PIECE).round() as usize).clamp(1, PIECES);
        let cell = |m: Vec2| (((m[axis] - low[axis]) / all * n as f32) as usize).min(n - 1);
        let mut out: Vec<Vec<(Option<usize>, Vec<u32>)>> = vec![vec![(None, vec![])]; n];
        let mut next = 0;
        for (i, s) in self.solid.iter().enumerate() {
            let i = i as u32;
            while self.keyed.get(next).is_some_and(|k| k.solids.end <= i) {
                next += 1;
            }
            if self.keyed.get(next).is_none_or(|k| !k.solids.contains(&i)) {
                out[cell(middle(s))][0].1.push(i);
            }
        }
        for (part, k) in self.keyed.iter().enumerate().filter(|(_, k)| !k.solids.is_empty()) {
            let of = &self.solid[k.solids.start as usize..k.solids.end as usize];
            let m = of.iter().map(middle).sum::<Vec2>() / of.len() as f32;
            out[cell(m)].push((Some(part), k.solids.clone().collect()));
        }
        out
    }
}

/// Where a body's surface looks at each corner of its triangles: a vault, of faces that bend by less than 23° from one to
/// the next, is smooth; a fold stays one.
fn round(b: &Body) -> Vec<Vec3> {
    let triangles = b.corners.as_chunks::<3>().0;
    let faces: Vec<Vec3> = triangles
        .iter()
        .map(|t| {
            let [o, x, y] = t.map(|c| b.points[c as usize]);
            (x - o).cross(y - o)
        })
        .collect();
    let mut at = vec![vec![]; b.points.len()];
    for (t, face) in triangles.iter().zip(&faces) {
        t.iter().for_each(|c| at[*c as usize].push(*face));
    }
    let corner = |(i, c): (usize, &u32)| {
        let own = faces[i / 3];
        let is_near = |f: &&Vec3| f.dot(own) > 0.92 * own.length() * f.length();
        at[*c as usize].iter().filter(is_near).sum::<Vec3>().try_normalize().unwrap_or(Vec3::Z)
    };
    triangles.as_flattened().iter().enumerate().map(corner).collect()
}
