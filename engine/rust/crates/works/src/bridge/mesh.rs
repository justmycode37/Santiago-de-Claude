//! The bridges of one square as triangles: a deck for each line of the survey, one body under those that lie side by side, what
//! it stands on, and how it goes over into the land. Edges are round for the light as those of the houses are.
use super::deck::{Drawn, Top};
use super::ends::{Cover, Rest};
use super::fences::Beside;
use super::file::{Structure, Way};
use super::index::{Index, Square, LEVEL};
use super::joints::{End, Joints};
use super::model_ends::ModelEnd;
use super::mouths::Mouth;
use super::{margins, painted, thick, Base, Kind};
use crate::line::Line;
use crate::{packed, Frame, Land};
use glam::{DVec2, DVec3, Vec3, Vec3Swizzles as _};
use rustc_hash::{FxHashMap, FxHashSet};
use serde::{Deserialize, Serialize};
use std::ops::Range;

/// 16 bytes; shaders/bridges.slang has the same.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Vertex {
    /// In `step` metres, round the square's middle.
    pub at: [i16; 3],
    /// Centimetres to the right of the middle of what runs there (where a road gets wider: of its two sides). Of a rope: how thick
    /// it is to this side of its middle.
    pub beside: i16,
    /// Which way it looks; of a rope: which way it runs. What lies on the land (`LAID`) looks up: the first is how much its lines
    /// have faded. A mouth looks to the side: the last is how far it is through to the other end (`DEEP`).
    pub normal: [i8; 3],
    /// A `Way`, or one of those below.
    pub tone: u8,
    /// Centimetres from the middle of what runs there to its edge (of a mouth: `mouths::size`). Of a parapet: above its deck, out
    /// of which it grows as one comes nearer.
    pub edge: u16,
    /// Decimetres above the land. Of what lies on it (`LAID`): how much of it there is, a hundredth each.
    pub high: i16,
}
/// Concrete and stone; a parapet; a rope, or a handrail (with `edge`, as a parapet); the slope of a bank; the shade under a deck;
/// a railing; an opening in a covered bridge's wall.
pub const BODY: u8 = 8;
pub const FENCE: u8 = 9;
pub const ROPE: u8 = 10;
pub const EARTH: u8 = 11;
pub const SHADE: u8 = 12;
pub const RAILING: u8 = 13;
pub const MOUTH: u8 = 14;
/// Added to a tone: it lies on the land and goes over into it.
pub const LAID: u8 = 16;

/// What is drawn from everywhere; only near by, for that is what has no size from afar; what one sees through; what lies on the
/// land.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Layer {
    Solid,
    Near,
    Veil,
    Laid,
}
pub const LAYERS: usize = 4;
/// Where each layer is in the indices.
pub type Run = [Range<u32>; LAYERS];

/// A part of a square: over a picture of the land that comes in many pieces, only what lies in one is drawn with that.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Block {
    /// Metres round the square's middle, and above the sea.
    pub low: Vec3,
    pub high: Vec3,
    /// Of the first two layers.
    pub parts: [Range<u32>; 2],
}
/// So many of them to each side.
const BLOCKS: f32 = 4.;

/// A bridge a landmark may stand for: it is in the mesh, and so is what there is without it. So one takes the other's place in the
/// very frame in which the landmark comes or goes. How its road goes over into the land is in neither: that is the same behind
/// both, and always there.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Swap {
    pub ids: Vec<u32>,
    /// Which of the `runs` it is, and which is there without it.
    pub plain: usize,
    pub gone: usize,
}

#[derive(Default, Serialize, Deserialize)]
pub struct Mesh {
    /// Metres above the sea of the square's middle, and of a vertex's unit.
    pub base: f64,
    pub step: f64,
    #[serde(skip)]
    pub vertices: Vec<Vertex>,
    #[serde(skip)]
    pub indices: Vec<u32>,
    /// First of all that is always there, then of each that something else may stand for (`Swap`).
    pub runs: Vec<Run>,
    /// What each of them is made of (`Block`).
    pub blocks: Vec<Vec<Block>>,
    pub swaps: Vec<Swap>,
    /// Metres round the square's middle, and above the sea: what it fills.
    pub low: Vec3,
    pub high: Vec3,
}
impl Mesh {
    pub fn is_empty(&self) -> bool {
        self.indices.is_empty()
    }
    /// Which of the `runs` are drawn while something else stands for these.
    pub fn shown(&self, is_gone: impl Fn(u32) -> bool) -> Vec<usize> {
        let of = |s: &Swap| if s.ids.iter().any(|i| is_gone(*i)) { s.gone } else { s.plain };
        (0..self.runs.len().min(1)).chain(self.swaps.iter().map(of)).collect()
    }
    /// To hand it from one thread to another; and back.
    pub fn pack(&self) -> Vec<u8> {
        packed::pack(self, &self.vertices, &self.indices)
    }
    pub fn unpack(file: &[u8]) -> Option<Self> {
        let (it, vertices, indices) = packed::unpack::<Self, _>(file)?;
        Some(Self { vertices, indices, ..it })
    }
}

/// Which bridges of a square are asked for, and on what.
pub struct Ask<'a> {
    pub square: Square,
    /// The long ones, which are seen from further away, or the others.
    pub is_long: bool,
    /// False: only its first layer, which is all there is to see from afar, and in that all is as plain as it looks there.
    pub whole: bool,
    /// What something else may stand for, the first eight digits of the ids: these are there both ways (`Swap`).
    pub swaps: FxHashSet<u32>,
    /// What it stands for from the beginning.
    pub without: FxHashSet<u32>,
    /// Where the decks of the models that do so end.
    pub ends: &'a FxHashMap<(u32, usize), ModelEnd>,
    /// Whose mouths end a way.
    pub tunnels: Option<&'a crate::tunnel::Index>,
    /// Metres the land may be off.
    pub rough: f64,
    /// The openings of covered bridges in this square; those of a house in `swaps` come and go with it.
    pub mouths: Vec<Mouth>,
    pub land: Land<'a>,
}

/// Metres from which on a bridge is drawn from further away than the others.
pub const LONG: f64 = 45.;
/// Metres a slab's own top is drawn below the survey's height, for what runs on it lies on that.
pub(super) const LOWER: f64 = 0.25;

/// (28 bytes: there are ten thousands of them, and they are copied as their list grows)
#[derive(Clone, Copy)]
pub(super) struct Corner {
    p: Vec3,
    pub beside: f32,
    pub edge: f32,
    pub high: f32,
    n: [i8; 3],
    tone: u8,
}
impl Corner {
    pub fn new(p: DVec3, n: DVec3, tone: u8, high: f64) -> Self {
        // (no direction at all, as that of a line without a length, looks up)
        let n = if n.is_finite() { n.clamp(-DVec3::ONE, DVec3::ONE) * 127. } else { DVec3::Z * 127. };
        Self { p: p.as_vec3(), beside: 0., edge: 0., high: high as f32, n: n.as_i8vec3().to_array(), tone }
    }
    pub fn of(self, beside: f64, edge: f64) -> Self {
        Self { beside: beside as f32, edge: edge as f32, ..self }
    }
    pub fn p(&self) -> DVec3 {
        self.p.as_dvec3()
    }
}

/// The decks of a square that are made now.
pub(super) struct Maker<'a> {
    pub base: &'a Base<'a>,
    pub joints: Joints<'a>,
    pub corners: Vec<Corner>,
    /// Where the triangles go that are made now.
    pub layer: Layer,
    made: [Vec<u32>; LAYERS],
    out: Mesh,
    is_long: bool,
    /// The pieces on each slab.
    on: FxHashMap<usize, Vec<usize>>,
    /// The decks that others have beside them (`fences`), by piece; after the pieces' own numbers those of the slabs.
    pub others: FxHashMap<usize, Beside>,
    /// What is drawn over the land so far, of these bodies and pieces.
    pub covers: Vec<Cover>,
    /// The slip roads that run out beside a carriageway of this square: much further than the survey's line goes, so they are looked
    /// for once for all.
    pub laned: Vec<(usize, Beside)>,
}

/// What one bridge is made of: a body, or a piece on its own.
struct Whole<'a> {
    rest: Rest,
    structure: Structure,
    goes_on: [bool; 2],
    kind: Kind,
    build: Option<usize>,
    top: Top,
    thick: f64,
    ends: [Option<End>; 2],
    after: [Vec<usize>; 2],
    fades: bool,
    over: Option<DVec2>,
    own: &'a dyn Fn(usize) -> bool,
}

impl Mesh {
    pub fn new(index: &Index, ask: &Ask<'_>) -> Self {
        let [x, y] = ask.square;
        let Some(cell) = index.cells.get(&ask.square) else { return Self::default() };
        let base = Base {
            index,
            frame: Frame::of([LEVEL, x, y]),
            land: Some(ask.land),
            rough: ask.rough,
            tunnels: ask.tunnels,
            whole: ask.whole,
            modelled: ask.swaps.union(&ask.without).copied().collect(),
            is_finding: false,
        };
        let file = &index.file;
        // (a body and what lies on it are in one square; rails in a road lie on that, also where both go over into the land)
        let (mut order, trams): (Vec<usize>, Vec<usize>) =
            cell.pieces.iter().partition(|i| file.pieces[**i].way != Way::Tram);
        order.extend(trams);
        let mut on: FxHashMap<usize, Vec<usize>> = FxHashMap::default();
        for i in &order {
            if let Some(b) = file.pieces[*i].body {
                on.entry(b).or_default().push(*i);
            }
        }
        let mut to = Maker {
            base: &base,
            joints: Joints::new(&base),
            corners: vec![],
            layer: Layer::Solid,
            made: Default::default(),
            out: Self::default(),
            is_long: ask.is_long,
            on,
            others: FxHashMap::default(),
            covers: vec![],
            laned: vec![],
        };
        if ask.whole {
            to.find_lanes(&cell.pieces);
        }
        let has = |ids: &FxHashSet<u32>, i: usize| ids.contains(&file.pieces[i].id);
        // Each that may be swapped is on its own, with the body it lies on and what else does.
        let mut groups: Vec<(Vec<usize>, Vec<usize>)> = vec![];
        let (mut is_in, mut bodies): (FxHashSet<usize>, FxHashSet<usize>) = Default::default();
        for &i in &order {
            if !has(&ask.swaps, i) || has(&ask.without, i) || is_in.contains(&i) {
                continue;
            }
            let body = file.pieces[i].body;
            let all = body.map_or_else(|| vec![i], |b| to.on[&b].clone());
            if body.is_some() && all.iter().any(|i| has(&ask.without, *i)) {
                continue;
            }
            bodies.extend(body);
            is_in.extend(&all);
            groups.push((body.into_iter().collect(), all));
        }
        let rest: Vec<_> = cell.bodies.iter().copied().filter(|b| !bodies.contains(b)).collect();
        let alone: Vec<_> = order.iter().copied().filter(|i| !is_in.contains(i)).collect();
        to.add(&rest, &alone, &ask.without);
        if ask.whole {
            to.covers.clear();
            for &i in order.iter().filter(|i| base.is_modelled(**i)) {
                to.on_the_land(i, ask.ends);
            }
        }
        let near =
            |m: &&Mouth| m.floor > cell.low - 50. && m.floor < cell.high + 50. && !ask.without.contains(&m.house);
        let mouths: Vec<Mouth> = ask.mouths.iter().filter(|_| ask.whole).filter(near).copied().collect();
        to.mouths(mouths.iter().filter(|m| !ask.swaps.contains(&m.house)));
        to.close();
        for (body, pieces) in &groups {
            let first = to.out.runs.len();
            for gone in [&FxHashSet::default(), &ask.swaps] {
                to.add(body, pieces, gone);
                to.close();
            }
            // (it may all be in the other mesh, of the long ones or of the others)
            if to.out.runs[first..].iter().flatten().any(|r| !r.is_empty()) {
                let ids = pieces.iter().map(|i| file.pieces[*i].id).filter(|i| ask.swaps.contains(i)).collect();
                to.out.swaps.push(Swap { ids, plain: first, gone: first + 1 });
            }
        }
        let mut houses: Vec<u32> = mouths.iter().map(|m| m.house).filter(|h| ask.swaps.contains(h)).collect();
        houses.sort_unstable();
        houses.dedup();
        for house in houses {
            let plain = to.out.runs.len();
            to.out.swaps.push(Swap { ids: vec![house], plain, gone: plain + 1 });
            to.mouths(mouths.iter().filter(|m| m.house == house));
            to.close();
            to.close();
        }
        to.pack()
    }
}

impl Maker<'_> {
    pub fn point(&self, k: usize) -> DVec3 {
        self.base.point(self.base.index.file.points[k])
    }
    /// What was made up to here is one of the `runs`.
    fn close(&mut self) {
        let indices = &mut self.out.indices;
        self.out.runs.push(self.made.each_mut().map(|made| {
            let from = indices.len() as u32;
            indices.append(made);
            from..indices.len() as u32
        }));
    }

    fn find_lanes(&mut self, pieces: &[usize]) {
        let file = &self.base.index.file;
        let roads = pieces.iter().map(|i| &file.pieces[*i]).filter(|p| p.way.is_road() && p.goes_on != [false; 2]);
        let points: Vec<DVec2> = roads.flat_map(|p| p.points.clone()).map(|k| self.point(k).xy()).collect();
        let Some(low) = points.iter().copied().reduce(DVec2::min) else { return };
        let high = points.iter().copied().fold(low, DVec2::max);
        // (a lane's own box is known: only its parapet is asked about from beside it)
        let frame = &self.base.frame;
        for i in self.base.index.lanes(frame.degrees(low - 10.), frame.degrees(high + 10.)) {
            if self.joints.lane(i, 0).is_none() && self.joints.lane(i, 1).is_none() {
                continue;
            }
            let r = self.joints.led(i);
            // (up to its nose nobody falls between the two where they are that near; beyond it only its outer edge matters)
            let mut line = r.line.clone();
            for (e, lane) in r.lanes.iter().enumerate() {
                let Some(lane) = lane else { continue };
                let mut last = line.clone();
                if last.cut(last.length() - lane.tip, e == 0) && line.cut(lane.tip, e == 1) {
                    self.laned.push((i, Beside::new(&last, 0., false)));
                }
            }
            let mut b = Beside::new(&line, super::lanes::NARROW, false);
            for e in (0..2).filter(|e| file.pieces[i].goes_on[*e] && r.lanes[*e].is_none()) {
                b.open(e);
            }
            self.laned.push((i, b));
        }
    }

    /// These bodies and pieces, but for those something else stands for: with a piece its whole body goes, and what else lies on
    /// that is a deck of its own.
    fn add(&mut self, bodies: &[usize], pieces: &[usize], without: &FxHashSet<u32>) {
        let base = self.base;
        let (file, whole) = (&base.index.file, base.whole);
        let (mut lengths, mut gone): (FxHashMap<usize, f64>, FxHashSet<usize>) = Default::default();
        self.covers.clear();
        for &i in bodies {
            let b = &file.bodies[i];
            let all = self.on.get(&i).cloned().unwrap_or_default();
            if all.iter().any(|j| without.contains(&file.pieces[*j].id)) {
                gone.insert(i);
                continue;
            }
            let given = base.body_line(i);
            let (long, wide) = (given.length(), given.widest());
            lengths.insert(i, long);
            if (long >= LONG) != self.is_long {
                continue;
            }
            let kind = Kind::new(&all.iter().map(|j| file.pieces[*j].way).collect::<Vec<_>>(), wide);
            let tips = [0, 1].map(|e| given.from(e, 0.));
            let mut rest = base.settled(given, b.goes_on, b.is_funicular, [None; 2]);
            let mut after = [vec![], vec![]];
            if whole {
                rest.walls = self.walls_at(&rest.line, &all);
                after = [0, 1].map(|e| {
                    let (a, out) = (tips[e].p.xy(), if e == 0 { -tips[e].d } else { tips[e].d });
                    self.joints.followers_of(&all, a, out, &self.on)
                });
            }
            let fades = !all.iter().any(|j| base.is_modelled(*j));
            let own = |j: usize| file.pieces[j].body == Some(i);
            self.whole(Whole {
                rest,
                structure: b.structure,
                goes_on: b.goes_on,
                kind,
                build: b.build,
                top: Top { tone: BODY, width: wide, margins: DVec2::ZERO, painted: 0., sink: LOWER },
                thick: (0.45 + long * 0.03).min(1.4),
                ends: [None, None],
                after,
                fades,
                over: None,
                own: &own,
            });
        }
        for &i in pieces {
            let p = &file.pieces[i];
            let on = p.body.filter(|b| !gone.contains(b));
            let long = on.map_or_else(|| self.joints.length(i), |b| lengths.get(&b).copied().unwrap_or(0.));
            if without.contains(&p.id) || (long >= LONG) != self.is_long {
                continue;
            }
            let mut rest = self.joints.led(i);
            if p.way.is_walked() {
                rest.walls = self.walls_at(&rest.line, &[]);
            }
            let top =
                Top { tone: p.way as u8, width: p.width, margins: margins(p), painted: painted(p), sink: base.sink(i) };
            let thick = thick(p.way).min(0.25 + rest.line.length() * 0.04);
            // (where two of them meet they overlap: never at one height, or they would flicker; rails in a road stay on top)
            let ends = [self.joints.end(i, 0), self.joints.end(i, 1)];
            if on.is_some() {
                // (on a body its edge goes down into that: they are not all of one height)
                let deep = if p.way == Way::Tram { thick } else { 1.2 };
                let lands = rest.lands;
                let d = self.deck(&rest, p.goes_on, &top, None, deep, ends, true, false);
                for e in (0..2).filter(|_| !base.is_modelled(i)) {
                    self.apron(&d, e, &top, lands[e], super::ends::LAPS);
                }
                continue;
            }
            let follow = |e| if whole { self.joints.followers(i, e) } else { vec![] };
            let after = [follow(0), follow(1)];
            let over = Some(top.margins).filter(|m| whole && Joints::has_rims(*m));
            self.whole(Whole {
                rest,
                structure: p.structure,
                goes_on: p.goes_on,
                kind: Kind::new(&[p.way], p.width),
                build: p.build,
                top,
                thick,
                ends: ends.clone(),
                after,
                fades: !base.is_modelled(i),
                over,
                own: &|j| j == i,
            });
            for e in (0..2).filter(|_| whole) {
                // (not where something else stands for that slab)
                let Some((body, piece, along)) = self.joints.slab_after(i, e) else { continue };
                if gone.contains(&body) || without.contains(&file.pieces[piece].id) {
                    continue;
                }
                let b = &file.bodies[body];
                let mut slab = base.settled(base.body_line(body), b.goes_on, b.is_funicular, [None; 2]).line;
                if slab.points.len() > 1 {
                    slab.points.iter_mut().for_each(|p| p.z -= LOWER);
                    self.pavements(&ends[e], e, &slab, along);
                }
            }
        }
    }

    /// How the road of a bridge that a landmark stands for, or may, goes over into the land: from the end of the survey's line, on
    /// which the model's deck lies too, and as wide as that is. Where another piece goes on there is none: but often that is one of
    /// two metres, up to where the survey cuts the road, and the land is right behind it.
    fn on_the_land(&mut self, i: usize, ends: &FxHashMap<(u32, usize), ModelEnd>) {
        let base = self.base;
        let p = &base.index.file.pieces[i];
        let rest = self.joints.deck(i).rest;
        if (rest.line.length() >= LONG) != self.is_long {
            return;
        }
        let top =
            Top { tone: p.way as u8, width: p.width, margins: margins(p), painted: painted(p), sink: base.sink(i) };
        for e in 0..2 {
            if let Some(model) = ends.get(&(p.id, e)).filter(|_| rest.lands[e] || self.is_near(&rest.line, e)) {
                let under = self.road_under(i, e, model, ends);
                self.model_apron(&base.line_of(p, DVec2::ZERO), e, model, p.way, top.painted, under);
            } else if rest.lands[e] {
                let mut d = Drawn::new(rest.line.clone());
                self.fit(&mut d.line, &rest, &top);
                // (a model's deck ends in its own way: nothing lies on that)
                self.apron(&d, e, &top, true, 0.);
            }
        }
    }
    /// The land is as high as the deck behind an end where another piece goes on, or a tunnel begins there.
    fn is_near(&self, line: &Line, e: usize) -> bool {
        let at = line.from(e, 0.);
        let out = if e == 0 { -at.d } else { at.d };
        let up = [3., 6.].map(|s| self.base.ground(at.p.xy() + out * s).map_or(f64::NEG_INFINITY, |g| g - at.p.z));
        up.iter().all(|u| u.abs() < 0.7) || up.iter().all(|u| *u > 1.5)
    }

    /// What one bridge is made of, from its deck to the land.
    fn whole(&mut self, w: Whole<'_>) {
        let Whole { rest, structure, goes_on, kind, build, top, thick, ends, after, fades, over, own } = w;
        if structure == Structure::Ramp {
            return self.ramp(&rest, goes_on, &top, ends);
        }
        let stand = self.plan(&rest, structure, build, kind, thick);
        let d = self.deck(&rest, goes_on, &top, Some(&stand), thick, ends, true, false);
        for e in 0..2 {
            let lies = rest.lands[e] && (top.tone < BODY || !kind.is_rail) || top.tone == Way::Tram as u8;
            if fades && lies {
                self.apron(&d, e, &top, rest.lands[e], super::ends::LAPS);
            }
        }
        if structure == Structure::Dam {
            return self.walls(&rest.line, thick + top.sink);
        }
        for e in (0..2).filter(|e| rest.lands[*e]) {
            let mut line = d.line.clone();
            // (a short one may be all mouth but for its last metres: it is held as if that were still its deck)
            if d.mouths[1 - e] && line.length() < rest.line.length() / 2. {
                let half = top.width / 2. + (top.margins.x + top.margins.y) / 2.;
                let own = &rest.line;
                let far = |k: &usize| {
                    (if e == 0 { own.along[*k] } else { own.length() - own.along[*k] }) > line.length() + 0.05
                };
                let points: Vec<_> =
                    (0..own.points.len()).filter(far).map(|k| own.points[k] - DVec3::Z * top.sink).collect();
                let sides = vec![DVec2::splat(half); points.len()];
                line = if e == 0 {
                    Line::new(&[line.points, points].concat(), &[line.sides, sides].concat())
                } else {
                    Line::new(&[points, line.points].concat(), &[sides, line.sides].concat())
                };
            }
            self.abutment(&line, e, thick, rest.walls[e], structure != Structure::Arch);
        }
        for e in (0..2).filter(|e| rest.hangs[*e]) {
            self.cone(&rest.line, e);
        }
        self.fences(&d, &rest, kind, structure, &after, top.tone == BODY, over, own);
        self.hold(&stand, &rest.line, kind, top.sink, own);
        self.contact(&rest.line, &stand);
    }

    pub fn put(&mut self, c: Corner) -> usize {
        self.corners.push(c);
        self.corners.len() - 1
    }
    /// Two at one side, and two across from them. (One of its sides may be a corner.)
    pub fn quad(&mut self, [a, b, c, d]: [usize; 4]) {
        let to = &mut self.made[self.layer as usize];
        if a != c {
            to.extend([a, b, c].map(|k| k as u32));
        }
        if b != d {
            to.extend([c, b, d].map(|k| k as u32));
        }
    }
    /// Rows of so many corners one after the other: a face between each two that follow each other in `faces`.
    pub fn rows(&mut self, first: usize, rows: usize, n: usize, faces: &[(usize, usize)]) {
        for k in 0..rows.saturating_sub(1) {
            let (p, q) = (first + k * n, first + (k + 1) * n);
            faces.iter().for_each(|(a, b)| self.quad([p + a, p + b, q + a, q + b]));
        }
    }
    /// A face of four corners that all look the same way, the first two at one side, the others across from them.
    pub fn face(&mut self, p: [DVec3; 4], n: DVec3, high: [f64; 4]) {
        let k = self.corners.len();
        for (p, high) in p.into_iter().zip(high) {
            self.put(Corner::new(p, n, BODY, high));
        }
        self.quad([k, k + 1, k + 2, k + 3]);
    }
    /// A rope, a cable or a handrail from here to there: it is turned to the eye, and never thinner than one can see it.
    pub fn rope(&mut self, a: DVec3, b: DVec3, radius: f64, grows: f64) {
        let (l, k) = (a.distance(b), self.corners.len());
        if l > 0.05 {
            for (p, s) in [(a, 1.), (a, -1.), (b, 1.), (b, -1.)] {
                self.put(Corner::new(p, (b - a) / l, ROPE, 5.).of(radius * s, grows));
            }
            self.quad([k, k + 1, k + 2, k + 3]);
        }
    }

    fn pack(self) -> Mesh {
        let Self { corners, mut out, .. } = self;
        // (a file may have what no bridge has, as an arch between two feet at one place: nothing is drawn of what is nowhere)
        let is_there = |i: u32| corners[i as usize].p.is_finite();
        for t in out.indices.as_chunks_mut::<3>().0 {
            if !t.iter().all(|i| is_there(*i)) {
                t.fill(0);
            }
        }
        let there = || corners.iter().map(|c| c.p).filter(|p| p.is_finite());
        let (Some(low), Some(high)) = (there().reduce(Vec3::min), there().reduce(Vec3::max)) else {
            return Mesh::default();
        };
        if out.indices.is_empty() {
            return Mesh::default();
        }
        (out.low, out.high) = (low, high);
        out.base = f64::from((low.z + high.z) / 2.).round();
        let far = f64::from(low.xy().abs().max(high.xy().abs()).max_element().max((high.z - low.z) / 2. + 1.));
        out.step = (far / 32_000.).max(0.02);
        let small = |v: f64| v.round().clamp(-32_767., 32_767.) as i16;
        let one = |c: &Corner| {
            let p = (c.p() - DVec3::Z * out.base) / out.step;
            Vertex {
                at: p.to_array().map(small),
                beside: small(f64::from(c.beside) * 100.),
                normal: c.n,
                tone: c.tone,
                edge: (c.edge * 100.).round().clamp(0., 65_535.) as u16,
                high: small(f64::from(c.high) * if c.tone >= LAID { 100. } else { 10. }),
            }
        };
        out.vertices = corners.iter().map(one).collect();
        let at: Vec<Vec3> = corners.iter().map(|c| c.p).collect();
        out.blocks = out.runs.iter().map(|run| blocks(&at, &mut out.indices, run, [low, high])).collect();
        out
    }
}

/// Puts the triangles of a run in the order of the blocks they lie in.
fn blocks(at: &[Vec3], indices: &mut [u32], run: &Run, [low, high]: [Vec3; 2]) -> Vec<Block> {
    let side = ((high - low).max(Vec3::ONE) / BLOCKS).xy();
    let mut out: Vec<(u32, Block)> = vec![];
    for (layer, part) in run.iter().take(2).enumerate() {
        let part = part.start as usize..part.end as usize;
        let mut all: Vec<(u32, [u32; 3])> = (indices[part.clone()].as_chunks::<3>().0.iter())
            .map(|t| {
                let middle = t.iter().map(|i| at[*i as usize].xy()).sum::<glam::Vec2>() / 3.;
                let b = ((middle - low.xy()) / side).as_uvec2();
                (b.y * 16 + b.x, [t[0], t[1], t[2]])
            })
            .collect();
        all.sort_by_key(|(b, _)| *b);
        for (k, (block, t)) in all.iter().enumerate() {
            let (from, places) = ((part.start + k * 3) as u32, t.map(|i| at[i as usize]));
            indices[from as usize..from as usize + 3].copy_from_slice(t);
            let i = out.iter().position(|(b, _)| b == block).unwrap_or_else(|| {
                out.push((*block, Block { low: Vec3::INFINITY, high: Vec3::NEG_INFINITY, parts: [0..0, 0..0] }));
                out.len() - 1
            });
            let b = &mut out[i].1;
            if b.parts[layer].is_empty() {
                b.parts[layer] = from..from;
            }
            b.parts[layer].end = from + 3;
            (b.low, b.high) = places.iter().fold((b.low, b.high), |(l, h), p| (l.min(*p), h.max(*p)));
        }
    }
    out.into_iter().map(|(_, b)| b).collect()
}
