//! All floors of a station as triangles, from the 3D view's model, at true heights, and open above.
use super::field::{area, beside, outline, rooms, whole, Field, Grid, Way, REACH};
use super::plan::{Connector, Floor as Level, Plan, Slab, Track};
use super::*;

/// What a face is made of: every host's table of colours has the same order.
#[derive(Clone, Copy, PartialEq)]
#[repr(u8)]
pub(super) enum Tone {
    Floor,
    Platform,
    Side,
    Wall,
    Top,
    Room,
    Roof,
    Step,
    Riser,
    Belt,
    Arrow,
    Rail,
    Track,
    Line,
    Post,
    Pane,
    Pillar,
    Rim,
    Soil,
    /// (a host draws the ground beside a floor by itself, in this tone)
    #[allow(dead_code)]
    Earth,
    Lip,
}
/// Metres of one step of a corner's place: enough for 1 km either way.
pub(super) const STEP: f64 = 1. / 32.;
/// How high walls are drawn: lower than they are, so that one looks into the corridors.
const WALL: f64 = 2.;
const WALL_WIDE: f64 = 0.24;
const RAILING: f64 = 1.05;
const SLAB: f64 = 0.35;
/// How far the outline of the deepest floor goes beyond it, metres, and half of what a track takes.
const MARGIN: f64 = 7.;
const BED: f64 = 2.6;
/// How far a track's bed goes on after its end, and how far beyond its platforms a tunnel is open.
const BUFFER: f64 = 8.;
const TUNNEL: f64 = 45.;
/// (a grid of a million places at most)
const CELLS: f64 = 1e6;
type V3 = [f64; 3];

pub(super) struct Floor {
    pub id: f64,
    pub z: f64,
    /// The ground between its corridors: under its floor, or under its tracks.
    pub soil: f64,
    /// How high the ground goes on beside the floor: a man's height over it, cut through there as the walls are; on
    /// the street to its foot.
    pub top: f64,
    /// Its triangles, of what is solid and of what is glass: the first of `indices`, and how many.
    pub solid: [usize; 2],
    pub glass: [usize; 2],
    /// What one looks into.
    pub field: Field,
    /// Where there is no such ground: on its floors and tracks, and where a flight goes up or down. None over the
    /// street.
    pub room: Option<Field>,
    /// How far it is on it to the next thing that stands there: a wall, a block, a flight up.
    pub near: Field,
    /// The floors its stairs lead down to, from the lowest on; of one above the street all between that and it.
    pub under: Vec<usize>,
}

fn v3(p: Point, z: f64) -> V3 {
    [p[0], p[1], z]
}
fn flat(p: V3) -> Point {
    [p[0], p[1]]
}
fn on(r: &[Point], scale: Point) -> Line {
    r.iter().map(|p| [p[0] * scale[0], p[1] * scale[1]]).collect()
}
fn middle(r: &[Point]) -> Point {
    let sum = r.iter().fold([0., 0.], |s, &p| add(s, p, 1.));
    sum.map(|v| v / r.len() as f64)
}
fn pairs(l: &[Point]) -> impl Iterator<Item = Segment> + '_ {
    l.windows(2).map(|s| [s[0], s[1]])
}
/// The unit way from one place to another, and how far it is.
fn way(a: Point, b: Point) -> (Point, f64) {
    let (v, l) = (sub(b, a), len(sub(b, a)));
    (v.map(|x| x / l), l)
}

/// Corners, as many as come. Each has 16 bytes: x, y, z in steps (int16), its tone, nothing, its normal (int8),
/// nothing, and u, v (int16): of a track 1/32 m along and 1/512 of half the gauge across; of all else v is the height
/// over the floor, 1/32 m.
#[derive(Default)]
pub(super) struct Corners(pub Vec<u8>);
impl Corners {
    pub fn add(&mut self, [x, y, z]: V3, normal: V3, tone: Tone, u: f64, v: f64) -> u32 {
        let n = (self.0.len() / 16) as u32;
        let short = |v: f64| (v.round().clamp(-32767., 32767.) as i16).to_le_bytes();
        self.0.extend([x, y, z].into_iter().flat_map(|v| short(v / STEP)));
        self.0.extend([tone as u8, 0]);
        self.0.extend(normal.map(|v| (v * 127.).round() as i8 as u8));
        self.0.push(0);
        self.0.extend([u, v].into_iter().flat_map(short));
        n
    }
    /// A corner of something long and thin: on which side of its middle it is, as 256ths of a turn from the east against the
    /// clock, and how far from there, 1/256 m. So whoever draws it can keep it as wide as a pixel.
    fn thin(&mut self, i: u32, side: Point, half: f64) {
        let corner = &mut self.0[i as usize * 16..][..16];
        corner[7] = (side[1].atan2(side[0]) / std::f64::consts::TAU * 256.).round() as i32 as u8;
        corner[11] = (half * 256.).round().clamp(1., 127.) as u8;
    }
    /// A corner of the upright side of a floor: how much of its height is seen, 1/32 m, whether this is one of the upper ones, and
    /// whether nothing lies against that side.
    fn side(&mut self, i: u32, high: f64, is_up: bool, is_free: bool) {
        let corner = &mut self.0[i as usize * 16..][..16];
        corner[7] = (high * 32.).round().clamp(1., 255.) as u8;
        corner[11] = u8::from(is_up) + 2 * u8::from(is_free);
    }
    /// All from the `first` on are of stairs: far away one sees none of what they are made of.
    fn stairs(&mut self, first: usize) {
        for corner in self.0[first * 16..].as_chunks_mut::<16>().0 {
            corner[11] = -1i8 as u8;
        }
    }
}

/// Whether a ring comes as near as that to some pieces of a line.
fn is_near(r: &[Point], line: impl Iterator<Item = Segment>, d: f64) -> bool {
    let [x0, y0, x1, y1] = bounds(r);
    line.filter(|[p, q]| {
        p[0].min(q[0]) < x1 + d && p[0].max(q[0]) > x0 - d && p[1].min(q[1]) < y1 + d && p[1].max(q[1]) > y0 - d
    })
    .any(|[p, q]| {
        edges(r).any(|[a, b]| {
            distance(a, [p, q]) < d || distance(add(a, sub(b, a), 0.5), [p, q]) < d || distance(p, [a, b]) < d
        })
    })
}
/// The slabs of the street that are the station's: those at its tracks, large ones, and what lies against them.
fn own_slabs<'a>(all: Vec<&'a Slab>, tracks: &[Track]) -> Vec<&'a Slab> {
    let (mut mine, mut rest): (Vec<&Slab>, Vec<&Slab>) = all.iter().copied().partition(|s| {
        let r = &s.rings[0];
        area(r).abs() >= 800. || tracks.iter().any(|t| is_near(r, pairs(&t.line), 8.))
    });
    if mine.is_empty() {
        return all;
    }
    loop {
        let (more, left): (Vec<&Slab>, Vec<&Slab>) =
            rest.into_iter().partition(|s: &&Slab| mine.iter().any(|m| is_near(&s.rings[0], edges(&m.rings[0]), 3.)));
        if more.is_empty() {
            return mine;
        }
        mine.extend(more);
        rest = left;
    }
}
/// What of a track lies at these platforms, or a little beyond.
fn pieces(t: &Track, platforms: &[&Line]) -> Vec<Track> {
    let is_at = |p: Point| platforms.iter().any(|r| is_near(&[p], edges(r), TUNNEL) || inside(p, r));
    let mut lines: Vec<Line> = vec![vec![]];
    for (n, [a, b]) in pairs(&t.line).enumerate() {
        let steps = (len(sub(b, a)) / 6.).ceil().max(1.) as usize;
        for k in usize::from(n > 0)..=steps {
            let p = add(a, sub(b, a), k as f64 / steps as f64);
            if !is_at(p) {
                lines.push(vec![]);
            } else if let Some(line) = lines.last_mut() {
                line.push(p);
            }
        }
    }
    lines.into_iter().filter(|l| l.len() > 1).map(|line| Track { line, ..t.clone() }).collect()
}
/// A line that goes on straight at both ends.
fn longer(l: &[Point], by: f64) -> Line {
    let on = |p: Point, from: Point| {
        let (d, n) = way(from, p);
        if n > 1e-6 {
            add(p, d, by)
        } else {
            p
        }
    };
    let [first, second, ..] = l else { return l.to_vec() };
    let [.., before, last] = l else { return l.to_vec() };
    std::iter::once(on(*first, *second)).chain(l.iter().copied()).chain([on(*last, *before)]).collect()
}
/// A hole in a floor is open where stairs lead down through it, and a small one always; the others are what the
/// corridors go round.
fn is_open(hole: &[Point], down: &[&Connector]) -> bool {
    let size = area(hole).abs();
    let flights = down.iter().filter(|c| inside(middle(&c.line()), hole));
    let long = |c: &Connector| pairs(&c.line()).map(|[a, b]| len(sub(b, a))).sum::<f64>();
    size < 30. || size < 14. * flights.map(|c| c.wide() * long(c)).sum::<f64>()
}

pub(super) struct Mesh {
    pub corners: Corners,
    pub indices: Vec<u32>,
    pub grid: Grid,
    pub floors: Vec<Floor>,
}
impl Mesh {
    /// `scale`: from the model's metres to the map's round its origin. `cell`: metres between two points of the
    /// fields.
    pub fn new(plan: &Plan, scale: Point, cell: f64) -> Option<Self> {
        let solid = &plan.solid;
        let levels = plan.offered();
        // (a tunnel is looked into at its platforms, not all along)
        let tracks: Vec<Vec<Track>> = levels
            .iter()
            .map(|l| {
                let all = solid.tracks.iter().filter(|t| !t.is_tram() && t.line.len() > 1 && t.level == l.id);
                if l.id >= 0. {
                    return all.cloned().collect();
                }
                let platforms: Vec<_> =
                    plan.slabs(l.id).map(|s| &s.rings[0]).filter(|r| area(r).abs() > 100.).collect();
                all.flat_map(|t| pieces(t, &platforms)).collect()
            })
            .collect();
        let flights: Vec<_> = solid.connectors.iter().filter(|c| !c.is_lift() && c.pts.len() > 1).collect();
        // (the stops on the street beside a station are the map's own)
        let slabs: Vec<Vec<&Slab>> = levels
            .iter()
            .zip(&tracks)
            .map(|(l, t)| {
                let all = plan.slabs(l.id).collect();
                if l.id == 0. {
                    own_slabs(all, t)
                } else {
                    all
                }
            })
            .collect();
        let mut all: Line = slabs.iter().flatten().flat_map(|s| s.rings[0].iter().copied()).collect();
        all.extend(tracks.iter().flatten().flat_map(|t| &t.line));
        all.extend(flights.iter().flat_map(|c| c.line()));
        all.extend(solid.rooms.iter().flat_map(|r| &r.ring));
        if all.is_empty() {
            return None;
        }
        let [l, b, r, t] = bounds(&on(&all, scale));
        let room = MARGIN + REACH + BUFFER;
        let (low, high) = ([l - room, b - room], [r + room, t + room]);
        let grid = Grid::over(low, high, cell.max(((high[0] - low[0]) * (high[1] - low[1]) / CELLS).sqrt()));

        // (a track ends some metres before what stops the trains: its bed goes on up to that)
        let beds: Vec<Vec<Way>> = tracks
            .iter()
            .map(|all| all.iter().map(|t| Way { line: on(&longer(&t.line, BUFFER), scale), half: BED }).collect())
            .collect();
        let shapes = |n: usize| {
            let id = levels[n].id;
            let slabs = slabs[n].iter().map(|s| &s.rings[0]).filter(move |r| id >= 0. || area(r).abs() > 30.);
            let fills = solid.av.iter().flat_map(|a| &a.fills).filter(move |f| f.level == id).map(|f| &f.ring);
            slabs.chain(fills).map(|r| on(r, scale))
        };
        let mut build = Builder {
            plan,
            scale,
            corners: Corners::default(),
            solid: vec![],
            glass: vec![],
            foot: 0.,
            flights: HashMap::new(),
        };
        let mut out = Self { corners: Corners::default(), indices: vec![], grid, floors: vec![] };
        for (n, lv) in levels.iter().enumerate() {
            let own = &slabs[n];
            let below = |c: &&&Connector| c.pts.iter().any(|p| p[2] < lv.z - 0.6);
            let through: Vec<_> =
                flights.iter().filter(below).filter(|c| c.pts.iter().any(|p| p[2] > lv.z - 0.7)).copied().collect();
            // (each with its line, and whether it goes on up)
            let stairs: Vec<(&Connector, Way)> = flights
                .iter()
                .filter(|c| c.meets(lv.z))
                .map(|c| (*c, Way { line: on(&c.line(), scale), half: c.wide() / 2. + 0.2 }))
                .collect();
            let blocks: Vec<Vec<Line>> = solid
                .rooms
                .iter()
                .filter(|r| r.level == lv.id && r.ring.len() > 2)
                .map(|r| vec![on(&r.ring, scale)])
                .collect();
            let is_own = |p: Point| own.iter().any(|s| is_near(&[p], edges(&s.rings[0]), 2.));
            let own_beds: Vec<&Way> = beds[n].iter().collect();
            let all_stairs: Vec<&Way> = stairs.iter().map(|s| &s.1).collect();
            let field = if lv.id < 0. {
                // (nothing stands between the eye and it, whatever the depth: so a little room round it is enough;
                // a landing by itself, far off in the ground, is no place to look into)
                let shapes: Vec<_> = shapes(n).chain(blocks.iter().flatten().cloned()).collect();
                outline(&grid, &shapes, &[&own_beds[..], &all_stairs].concat(), MARGIN.min(3. - lv.z * 0.4))
            } else {
                let up_to = || (0..=n).filter(|&k| levels[k].id >= 0.);
                // (a lift beside its floor belongs to it)
                let lifts = solid
                    .connectors
                    .iter()
                    .filter(|c| c.is_lift() && c.zs.iter().any(|z| (z - lv.z).abs() < 0.8))
                    .filter_map(|c| c.xy.filter(|&p| is_own(p)))
                    .map(|p| on(&square(p, 1.2), scale));
                let mut ways: Vec<&Way> = up_to().flat_map(|k| &beds[k]).collect();
                ways.extend(stairs.iter().filter_map(|(c, w)| {
                    c.pts.iter().any(|&p| (p[2] - lv.z).abs() < 0.8 && is_own(flat(p))).then_some(w)
                }));
                whole(&grid, up_to().flat_map(shapes).chain(lifts).collect(), &ways)
            };
            let deepest = tracks[n].iter().map(|t| t.z).fold(f64::INFINITY, f64::min) - 0.12;
            let leads = |k: usize| {
                let l = levels[k];
                if lv.id > 0. {
                    l.id >= 0.
                } else {
                    stairs.iter().map(|s| &s.0).filter(|c| below(c)).any(|c| c.meets(l.z))
                }
            };
            let under: Vec<usize> = (0..n).filter(|&k| leads(k)).collect();
            let room = (lv.id <= 0.).then(|| {
                let floors = own.iter().map(|s| {
                    let holes = s.rings[1..].iter().filter(|r| r.len() > 2 && !is_open(r, &through));
                    std::iter::once(&s.rings[0]).chain(holes).map(|r| on(r, scale)).collect()
                });
                rooms(&grid, &floors.chain(blocks.iter().cloned()).collect::<Vec<_>>(), &own_beds, &all_stairs)
            });
            let walls = plan.walls(lv.id);
            let mut upright: Vec<Way> =
                walls.iter().map(|l| Way { line: on(l, scale), half: WALL_WIDE / 2. }).collect();
            upright
                .extend(stairs.into_iter().filter_map(|(c, w)| c.pts.iter().any(|p| p[2] > lv.z + 0.6).then_some(w)));
            let near = beside(&grid, &blocks, &upright.iter().collect::<Vec<_>>(), room.as_ref());
            let mut f = Floor {
                id: lv.id,
                z: lv.z,
                soil: (lv.z - SLAB - 0.02).min(deepest),
                top: if lv.id < 0. { lv.z + WALL - 0.04 } else { lv.z - 0.06 },
                solid: [0; 2],
                glass: [0; 2],
                field,
                room,
                near,
                under,
            };
            build.floor(lv, own, walls, &tracks[n], &f);
            for (part, range) in [(&mut build.solid, &mut f.solid), (&mut build.glass, &mut f.glass)] {
                *range = [out.indices.len(), part.len()];
                out.indices.append(part);
            }
            out.floors.push(f);
        }
        out.corners = build.corners;
        Some(out)
    }
}
/// The edges of a face, against the clock, and the other way round its holes.
fn around(rings: &[Line]) -> Vec<Segment> {
    let mut all = vec![];
    for (n, ring) in rings.iter().enumerate().filter(|(_, r)| r.len() > 2) {
        let mut r = ring.clone();
        if (area(ring) > 0.) != (n == 0) {
            r.reverse();
        }
        all.extend(edges(&r));
    }
    all
}
pub(super) fn square(p: Point, r: f64) -> [Point; 4] {
    [[-r, -r], [r, -r], [r, r], [-r, r]].map(|d| add(p, d, 1.))
}

struct Builder<'a> {
    plan: &'a Plan,
    scale: Point,
    corners: Corners,
    solid: Vec<u32>,
    glass: Vec<u32>,
    /// The floor `v` is counted from.
    foot: f64,
    /// Flights are the same on each of their floors: made once.
    flights: HashMap<usize, Vec<u32>>,
}
impl Builder<'_> {
    fn corner_at(&mut self, p: V3, n: V3, tone: Tone, u: f64, v: f64) -> u32 {
        self.corners.add([p[0] * self.scale[0], p[1] * self.scale[1], p[2]], n, tone, u, v)
    }
    fn corner(&mut self, p: V3, n: V3, tone: Tone) -> u32 {
        self.corner_at(p, n, tone, 0., (p[2] - self.foot) * 32.)
    }
    fn face(&mut self, q: [V3; 4], tone: Tone) -> Option<[u32; 6]> {
        let edge = |a: usize, b: usize| -> V3 { std::array::from_fn(|k| q[b][k] - q[a][k]) };
        let normal = |a: V3, b: V3| {
            let n = [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
            (n, n[0].hypot(n[1]).hypot(n[2]))
        };
        let (mut n, mut l) = normal(edge(0, 1), edge(0, 3));
        if l <= 1e-9 {
            (n, l) = normal(edge(1, 2), edge(1, 0));
        }
        if l <= 1e-9 {
            return None;
        }
        let i = q.map(|p| self.corner(p, n.map(|v| v / l), tone));
        Some([i[0], i[1], i[2], i[0], i[2], i[3]])
    }
    fn quad(&mut self, q: [V3; 4], tone: Tone) {
        let i = self.face(q, tone);
        self.solid.extend(i.into_iter().flatten());
    }
    /// The same of a face that is long and thin, `across` of it from its first two corners to the others.
    fn strip(&mut self, q: [V3; 4], tone: Tone, across: Point, wide: f64) {
        let Some(i) = self.face(q, tone) else { return };
        for (i, k) in [i[0], i[1], i[2], i[5]].into_iter().zip([-1., -1., 1., 1.]) {
            self.corners.thin(i, across.map(|v| v * k), wide / 2.);
        }
        self.solid.extend(i);
    }
    fn pane(&mut self, a: Point, b: Point, z: f64, high: f64) {
        let i = self.face([v3(a, z), v3(b, z), v3(b, z + high), v3(a, z + high)], Tone::Pane);
        self.glass.extend(i.into_iter().flatten());
    }
    fn area(&mut self, rings: &[Line], z: f64, tone: Tone) {
        let face = Face::new(rings, &[], false);
        let mut known = HashMap::new();
        for &[x, y] in face.triangles.as_chunks::<2>().0 {
            // (0 and −0 are one place)
            let i = *known
                .entry([x + 0., y + 0.].map(f64::to_bits))
                .or_insert_with(|| self.corner([x, y, z], [0., 0., 1.], tone));
            self.solid.push(i);
        }
    }
    /// Its sides, from `low` up to `high`, seen from outside.
    fn sides(&mut self, rings: &[Line], low: f64, high: f64, tone: Tone) {
        for [a, b] in around(rings) {
            self.quad([v3(a, low), v3(b, low), v3(b, high), v3(a, high)], tone);
        }
    }
    /// The same of a floor, which know how much of them is seen where it ends there: all beside a track, elsewhere land lies
    /// against them.
    fn floor_sides(&mut self, level: f64, rings: &[Line], tracks: &[Track], low: f64, high: f64) {
        for [a, b] in around(rings) {
            let q = [v3(a, low), v3(b, low), v3(b, high), v3(a, high)];
            let Some(i) = self.face(q, Tone::Side) else { continue };
            let (d, m) = (way(a, b).0, add(a, sub(b, a), 0.5));
            if !self.plan.is_on_floor(level, add(m, [d[1], -d[0]], 0.3)) {
                let is_free = tracks.iter().any(|t| is_near(&[m], pairs(&t.line), 3.2));
                let seen = if is_free { high - low } else { SLAB };
                [0, 1, 2, 5].into_iter().for_each(|k| self.corners.side(i[k], seen, k > 1, is_free));
            }
            self.solid.extend(i);
        }
    }
    fn block(&mut self, ring: &Line, low: f64, high: f64, side: Tone, top: Tone) {
        self.sides(std::slice::from_ref(ring), low, high, side);
        self.area(std::slice::from_ref(ring), high, top);
    }
    /// A bar between two points of the same height, `wide` across and from `low` to `high` over them, as much longer
    /// at both ends.
    fn bar(&mut self, [a, b]: Segment, z: f64, (wide, more): (f64, f64), low: f64, high: f64, tones: [Tone; 2]) {
        let (d, l) = way(a, b);
        if l <= 0.02 {
            return;
        }
        let s = [-d[1] * wide / 2., d[0] * wide / 2.];
        let (p, q) = (add(a, d, -more), add(b, d, more));
        let at = |o: Point, k: f64, up: f64| v3(add(o, s, k), z + up);
        let [side, top] = tones;
        self.strip([at(p, -1., high), at(q, -1., high), at(q, 1., high), at(p, 1., high)], top, [-d[1], d[0]], wide);
        self.quad([at(p, -1., low), at(q, -1., low), at(q, -1., high), at(p, -1., high)], side);
        self.quad([at(q, 1., low), at(p, 1., low), at(p, 1., high), at(q, 1., high)], side);
        self.quad([at(q, -1., low), at(q, 1., low), at(q, 1., high), at(q, -1., high)], side);
        self.quad([at(p, 1., low), at(p, -1., low), at(p, -1., high), at(p, 1., high)], side);
    }

    /// `slabs`: those of its floor that are the station's. `f`: where it is looked into; what stands beside that is
    /// left out.
    fn floor(&mut self, lv: &Level, slabs: &[&Slab], walls: &[Line], tracks: &[Track], f: &Floor) {
        self.foot = lv.z;
        let (solid, scale) = (&self.plan.solid, self.scale);
        let at = |p: Point| f.field.at([p[0] * scale[0], p[1] * scale[1]]);
        let is_in = |p: Point| at(p) > -0.5;
        let is_ring_in = |r: &Line| r.len() > 2 && is_in(middle(r));
        let is_platform = self.plan.has_tracks(lv.id);
        let tone = if is_platform { Tone::Platform } else { Tone::Floor };
        let thick = if is_platform { self.plan.bed_depth(lv.id) + 0.1 } else { SLAB };
        for s in slabs {
            self.area(&s.rings, lv.z, tone);
            self.floor_sides(lv.id, &s.rings, tracks, lv.z - thick, lv.z);
        }
        if is_platform {
            self.edges(lv, &is_in);
        }
        for s in walls.iter().flat_map(|l| pairs(l)).filter(|&[a, b]| is_in(a) && is_in(b)) {
            self.bar(s, lv.z, (WALL_WIDE, WALL_WIDE / 2.), 0., WALL, [Tone::Wall, Tone::Top]);
        }
        for r in solid.rooms.iter().filter(|r| r.level == lv.id && is_ring_in(&r.ring)) {
            self.block(&r.ring, lv.z, lv.z + WALL - 0.1, Tone::Room, Tone::Roof);
        }
        let pillars = solid.av.iter().flat_map(|a| &a.pillars);
        for p in pillars.filter(|p| p.level == lv.id && is_ring_in(&p.ring)) {
            self.block(&p.ring, lv.z, lv.z + WALL, Tone::Pillar, Tone::Top);
        }
        for t in tracks {
            self.track(t);
            self.bed(&longer(&t.line, BUFFER), f.soil, BED + 0.2, Tone::Soil);
        }
        for w in solid.walls.iter().filter(|w| w.kind == "rail" && w.level == lv.id) {
            for s in pairs(&w.line).filter(|&[a, b]| len(sub(b, a)) > 0.02 && is_in(a) && is_in(b)) {
                self.pane(s[0], s[1], lv.z, RAILING);
                self.bar(s, lv.z, (0.07, 0.), RAILING, RAILING + 0.06, [Tone::Post; 2]);
            }
        }
        for (n, c) in solid.connectors.iter().enumerate() {
            if c.is_lift() {
                if let Some(p) = c.xy.filter(|&p| is_in(p) && c.zs.iter().any(|z| (z - lv.z).abs() < 0.8)) {
                    self.lift(p, lv.z);
                }
                continue;
            }
            let lo = c.pts.iter().map(|p| p[2]).fold(f64::INFINITY, f64::min);
            let hi = c.pts.iter().map(|p| p[2]).fold(f64::NEG_INFINITY, f64::max);
            if lo - 0.6 >= lv.z || hi + 0.6 <= lv.z || !c.pts.iter().all(|&p| at(flat(p)) > 0.3) {
                continue;
            }
            // (the floor goes on under the stairs up)
            if lo > lv.z - 0.6 {
                self.bed(&c.line(), lv.z - 0.03, c.wide() / 2. + 0.6, tone);
            }
            if !self.flights.contains_key(&n) {
                let (was, first) = (std::mem::take(&mut self.solid), self.corners.0.len() / 16);
                self.flight(c);
                self.corners.stairs(first);
                let own = std::mem::replace(&mut self.solid, was);
                self.flights.insert(n, own);
            }
            self.solid.extend(&self.flights[&n]);
        }
        self.banks(f);
    }
    /// Where the ground beside a floor ends: upright, from under the floor to its top.
    fn banks(&mut self, f: &Floor) {
        for e in f.room.iter().flat_map(Field::edge) {
            if f.field.at(e.a) <= 0. && f.field.at(e.b) <= 0. {
                continue;
            }
            let [a, b] = [(e.a, e.na), (e.b, e.nb)].map(|(p, n)| {
                let p = [p[0] / self.scale[0], p[1] / self.scale[1]];
                [f.soil, f.top].map(|z| self.corner(v3(p, z), v3(n, 0.), Tone::Wall))
            });
            self.solid.extend([a[0], b[0], b[1], a[0], b[1], a[1]]);
        }
    }
    /// The ground along a line.
    fn bed(&mut self, line: &[Point], z: f64, half: f64, tone: Tone) {
        for [a, b] in pairs(line) {
            let (d, l) = way(a, b);
            if l <= 0.02 {
                continue;
            }
            let side = [-d[1] * half, d[0] * half];
            let (p, q) = (add(a, d, -half * 0.4), add(b, d, half * 0.4));
            self.quad([(p, -1.), (q, -1.), (q, 1.), (p, 1.)].map(|(o, k)| v3(add(o, side, k), z)), tone);
        }
    }
    /// The white line along the platforms' edges.
    fn edges(&mut self, lv: &Level, is_in: &dyn Fn(Point) -> bool) {
        for [a, b] in self.plan.platform_edges(lv.id) {
            let (f, l) = way(a, b);
            if l < 0.3 || !is_in(a) {
                continue;
            }
            let (m, left) = (add(a, sub(b, a), 0.5), [-f[1], f[0]]);
            // (against the clock the floor is on its left; not all outlines go round that way)
            let Some(k) = [1., -1.].into_iter().find(|&k| self.plan.is_on_floor(lv.id, add(m, left, k))) else {
                continue;
            };
            let at = |p: Point, by: f64| v3(add(p, left, k * by), lv.z + 0.02);
            let (p, q) = if k > 0. { (a, b) } else { (b, a) };
            self.strip([at(p, 0.85), at(q, 0.85), at(q, 1.03), at(p, 1.03)], Tone::Line, left.map(|v| v * k), 0.18);
        }
    }
    fn track(&mut self, t: &Track) {
        const HALF: f64 = 1.6;
        const OVER: f64 = 512. * HALF / 0.7175;
        let mut along = 0.;
        for [a, b] in pairs(&t.line) {
            let (d, l) = way(a, b);
            if l <= 0.02 {
                continue;
            }
            let s = [-d[1] * HALF, d[0] * HALF];
            let i = [(a, -1., along), (b, -1., along + l), (b, 1., along + l), (a, 1., along)].map(|(p, k, m)| {
                self.corner_at(v3(add(p, s, k), t.z + 0.1), [0., 0., 1.], Tone::Track, m * 32., OVER * k)
            });
            self.solid.extend([i[0], i[1], i[2], i[0], i[2], i[3]]);
            along += l;
            // (as many sleepers as fit into the numbers)
            if along > 900. {
                along = 0.;
            }
        }
    }
    fn lift(&mut self, p: Point, z: f64) {
        const HIGH: f64 = 2.4;
        let c = square(p, 1.05);
        self.area(&[c.to_vec()], z + 0.03, Tone::Riser);
        for [a, b] in edges(&c) {
            self.pane(a, b, z, HIGH);
            self.bar([a, b], z, (0.14, 0.07), HIGH, HIGH + 0.12, [Tone::Post; 2]);
            let d = way(a, p).0;
            self.bar([add(a, d, -0.1), add(a, d, 0.1)], z, (0.2, 0.), 0., HIGH, [Tone::Post; 2]);
        }
    }
    fn flight(&mut self, c: &Connector) {
        let [first, .., last] = c.pts[..] else { return };
        let rise = (last[2] - first[2]).abs().max(1e-3);
        let was = std::mem::replace(&mut self.foot, first[2].min(last[2]));
        for s in c.pts.windows(2) {
            let [p, q] = [s[0], s[1]];
            let up = (q[2] - p[2]).abs();
            if len(sub(flat(q), flat(p))).hypot(up) < 0.05 {
                continue;
            }
            let (lo, hi) = if q[2] >= p[2] { (p, q) } else { (q, p) };
            match c.kind.as_str() {
                "escalator" if up > 0.05 => self.escalator(lo, hi, c.dir.as_deref()),
                "stairs" if up > 0.05 => {
                    self.stairs(lo, hi, c.wide(), c.steps.unwrap_or((rise / 0.17).trunc()) * up / rise)
                }
                _ => self.ramp(p, q, c.wide()),
            }
        }
        self.foot = was;
    }
    fn ramp(&mut self, p: V3, q: V3, wide: f64) {
        let (d, l) = way(flat(p), flat(q));
        if l <= 0.02 {
            return;
        }
        let s = [-d[1] * wide / 2., d[0] * wide / 2.];
        let at = |o: V3, k: f64, z: f64| v3(add(flat(o), s, k), o[2] + z);
        self.quad([at(p, -1., 0.03), at(q, -1., 0.03), at(q, 1., 0.03), at(p, 1., 0.03)], Tone::Step);
        self.quad([at(p, -1., -0.35), at(q, -1., -0.35), at(q, -1., 0.03), at(p, -1., 0.03)], Tone::Side);
        self.quad([at(q, 1., -0.35), at(p, 1., -0.35), at(p, 1., 0.03), at(q, 1., 0.03)], Tone::Side);
    }
    fn stairs(&mut self, lo: V3, hi: V3, wide: f64, steps: f64) {
        let (d, l) = way(flat(lo), flat(hi));
        let fall = hi[2] - lo[2];
        if l <= 0.2 {
            return;
        }
        let n = steps.round().min(40.).min((l / 0.26).trunc()).max(2.);
        let s = [-d[1] * wide / 2., d[0] * wide / 2.];
        let at = |f: f64, z: f64, k: f64| v3(add(add(flat(lo), d, l * f), s, k), z);
        for k in 0..n as usize {
            let (f0, f1) = (k as f64 / n, (k + 1) as f64 / n);
            let z0 = lo[2] + fall * f0;
            let z1 = lo[2] + fall * f1 + if k + 1 == n as usize { 0.01 } else { 0. };
            self.quad([at(f0, z0, 1.), at(f0, z0, -1.), at(f0, z1, -1.), at(f0, z1, 1.)], Tone::Riser);
            self.quad([at(f0, z1, -1.), at(f1, z1, -1.), at(f1, z1, 1.), at(f0, z1, 1.)], Tone::Step);
        }
        // Its cheeks: a hand higher than the steps.
        let (out, inner, up, thick) = (1. + 0.16 / wide, 1. - 0.08 / wide, 0.22, (fall / 2.).min(0.4));
        for k in [-1., 1.] {
            let (a0, b0) = (at(0., lo[2] - 0.05, out * k), at(1., hi[2] - thick, out * k));
            let (a1, b1) = (at(0., lo[2] + up, out * k), at(1., hi[2] + up, out * k));
            let (a2, b2) = (at(0., lo[2] + up, inner * k), at(1., hi[2] + up, inner * k));
            let (a3, b3) = (at(0., lo[2], inner * k), at(1., hi[2], inner * k));
            for [e, f, g, h] in [[a0, b0, b1, a1], [a1, b1, b2, a2], [b2, a2, a3, b3]] {
                self.quad(if k < 0. { [e, f, g, h] } else { [f, e, h, g] }, Tone::Side);
            }
        }
        let (high, low) = (hi[2] - thick, lo[2] - 0.05);
        self.quad([at(1., high, -1.), at(0., low, -1.), at(0., low, 1.), at(1., high, 1.)], Tone::Side);
    }
    fn escalator(&mut self, lo: V3, hi: V3, dir: Option<&str>) {
        const HALF: f64 = 0.52;
        let (d, l) = way(flat(lo), flat(hi));
        if l <= 0.2 {
            return;
        }
        let long = l.hypot(hi[2] - lo[2]);
        let side = [-d[1], d[0]];
        let at = |o: V3, by: f64, z: f64| v3(add(flat(o), side, by), o[2] + z);
        self.quad([at(lo, -HALF, 0.1), at(hi, -HALF, 0.1), at(hi, HALF, 0.1), at(lo, HALF, 0.1)], Tone::Belt);
        // Arrows the way it runs.
        if let Some(dir) = dir.filter(|d| !d.is_empty()) {
            let (from, to, w) = if dir == "up" { (lo, hi, 0.36) } else { (hi, lo, -0.36) };
            for k in 0..((long - 0.4) / 1.5) as usize {
                let tip = |back: f64, by: f64| {
                    let f = (k as f64 * 1.5 + 1.2 - back) / long;
                    at(std::array::from_fn(|n| from[n] + (to[n] - from[n]) * f), by, 0.13)
                };
                self.quad([tip(0.64, -w), tip(0.24, 0.), tip(0., 0.), tip(0.4, -w)], Tone::Arrow);
                self.quad([tip(0.24, 0.), tip(0.64, w), tip(0.4, w), tip(0., 0.)], Tone::Arrow);
            }
        }
        const LOW: f64 = -0.75;
        const TOP: f64 = 0.95;
        for k in [-1., 1.] {
            let (i, o) = (HALF * k, (HALF + 0.16) * k);
            let (a, b) = if k < 0. { (lo, hi) } else { (hi, lo) };
            self.quad([at(a, o, LOW), at(b, o, LOW), at(b, o, TOP), at(a, o, TOP)], Tone::Side);
            self.quad([at(b, i, 0.), at(a, i, 0.), at(a, i, TOP), at(b, i, TOP)], Tone::Side);
            let (r, t) = if k < 0. { (o, i) } else { (i, o) };
            self.quad([at(lo, r, TOP), at(hi, r, TOP), at(hi, t, TOP), at(lo, t, TOP)], Tone::Rail);
            for (e, n) in [(lo, -1.), (hi, 1.)] {
                let (c, d) = if k * n > 0. { (i, o) } else { (o, i) };
                self.quad([at(e, d, LOW), at(e, c, LOW), at(e, c, TOP), at(e, d, TOP)], Tone::Side);
            }
        }
    }
}
