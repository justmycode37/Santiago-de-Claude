//! The cableways of a neighbourhood: what they stand on, made of nothing but beams, and their ropes, made of straight pieces.
//! The graphics chip makes the triangles of both (crates/map, shaders/cableways.slang).
//!
//! Known are each support's place, its kind and the height of the rope over it. How stout a mast of that height is, how a
//! crossarm looks and how far apart the ropes of one direction hang is as usual.
use super::mast::Maker;
use super::rope::{Cable, Index, Rope, Stay};
use super::{Feet, Hall, Kind};
use bytemuck::{Pod, Zeroable};
use glam::{DVec2, DVec3, Vec3, Vec3Swizzles};
use kante_works::Frame;
use serde::{Deserialize, Serialize};
use std::ops::Range;

/// How far drag lifts and ropeways for goods are seen, as a share of the others.
pub const SLIM: f64 = 0.36;
/// Metres a hall is seen from, a little less far than the houses round it.
const HALL: f64 = 5500.;
/// Metres to which cableways are seen with their masts and ropes, and to which as a line; and how far the eye may go on from
/// the middle of a neighbourhood, and once more while the next one is made.
pub const FAR: f64 = 7000.;
pub const MARKED: f64 = 15_000.;
pub const HOP: f64 = 1200.;
/// So many pieces of a rope, one after the other, are chosen and drawn together.
const GROUP: usize = 8;

/// A straight bar from one place to another, thinner towards its end or not. The shader has the same.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Pod, Zeroable)]
pub struct Beam {
    /// Metres round the mesh's middle, and above the sea.
    pub a: [f32; 3],
    pub b: [f32; 3],
    /// Half of its width and of its thickness, at both ends, in `FINE`.
    pub half: [u8; 4],
    /// Which way it is wide: 256 to half a circle, 0 east, 128 north. (As far as that is across it; the thickness is across
    /// both.)
    pub turn: u8,
    /// Its tone (0 steel, 1 concrete, 2 dark), and what is below.
    pub look: u8,
    /// Metres its mast is seen from: on the way there it fades.
    pub reach: u16,
}
impl Beam {
    pub const FINE: f64 = 0.02;
    /// Seen from near only: it gets thinner until there is nothing left. The same from further away: part of a large one.
    pub const NEAR: u8 = 128;
    pub const TALL: u8 = 64;
    /// Of a drag lift or a ropeway for goods: from nearer still.
    pub const SLIM: u8 = 32;
    /// There is as much of it as of its ropes, which make room for the line another map has for them.
    pub const OWN: u8 = 16;

    /// The corners all of it lies between.
    pub(super) fn ends(&self) -> [Vec3; 2] {
        let [wide, thick, wider, thicker] = self.half.map(f32::from);
        let room = Vec3::splat(Self::FINE as f32 * (wide.max(wider) + thick.max(thicker)));
        let (a, b) = (Vec3::from(self.a), Vec3::from(self.b));
        [a.min(b) - room, a.max(b) + room]
    }
}

/// A straight piece of a rope.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Pod, Zeroable)]
pub struct Piece {
    pub a: [f32; 3],
    pub b: [f32; 3],
    /// Tenths of a millimetre from its middle to its edge, and what is below.
    pub look: u32,
}
impl Piece {
    /// Of a drag lift or a ropeway for goods.
    pub const SLIM: u32 = 1 << 30;
    /// Not a rope but the line a map has for one: what a cableway is from afar.
    pub const MARK: u32 = 1 << 29;
    /// Another map has a line for it; and the lift is closed.
    pub const OWN: u32 = 1 << 31;
    pub const SHUT: u32 = 1 << 28;
}

/// One support, or what stands at an end: which beams it is made of.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Mast {
    /// The corners all of it lies between.
    pub low: Vec3,
    pub high: Vec3,
    /// Metres it is seen from.
    pub reach: f64,
    /// Seen from near: square ones and round ones; from far: a few square ones.
    pub boxes: Range<usize>,
    pub rounds: Range<usize>,
    pub plain: Range<usize>,
    /// How much further than others it is drawn in full from: a lattice tower more, a thin mast less.
    pub near: f64,
}
/// Pieces of a rope, and the ball round them.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Group {
    pub at: Vec3,
    pub reach: f32,
    pub pieces: Range<usize>,
}
/// One cableway: all of it lies between two corners, and what of the lists is its own.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Set {
    /// `Cable::id`; 0: a hall.
    pub id: u32,
    pub low: Vec3,
    pub high: Vec3,
    pub masts: Range<usize>,
    /// Groups of its ropes, and of the one line it is from afar, in the middle between them.
    pub ropes: Range<usize>,
    pub mark: Range<usize>,
    pub is_slim: bool,
}
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Mesh {
    pub frame: Frame,
    #[serde(skip)]
    pub beams: Vec<Beam>,
    pub masts: Vec<Mast>,
    #[serde(skip)]
    pub pieces: Vec<Piece>,
    pub groups: Vec<Group>,
    pub sets: Vec<Set>,
}

/// The ropes of one direction: metres beside its middle and above it, and half of their thickness. (Usual ones: carrying ropes
/// of 45 to 55 mm some decimetres apart, and the thinner one that hauls between and under them.)
fn strands(kind: Kind, ropes: u8) -> &'static [[f64; 3]] {
    match (kind, ropes > 1) {
        (Kind::Tram, true) => &[[-0.4, 0., 0.026], [0.4, 0., 0.026], [0., -0.35, 0.015]],
        (Kind::Tram, false) => &[[0., 0., 0.026], [0., -0.35, 0.013]],
        (Kind::Gondola | Kind::Mixed, true) => &[[-0.4, 0., 0.028], [0.4, 0., 0.028], [0., -0.3, 0.021]],
        (Kind::Gondola | Kind::Mixed, false) => &[[0., 0., 0.026]],
        (Kind::Chair, _) => &[[0., 0., 0.022]],
        (Kind::Funitel, _) => &[[-1.6, 0., 0.025], [1.6, 0., 0.025]],
        (Kind::Drag, _) => &[[0., 0., 0.011]],
        (Kind::Goods, _) => &[[0., 0., 0.014], [0., -0.25, 0.008]],
    }
}
/// (bytes of a browser's worker need not lie where such a number may)
fn whole<T: Pod>(bytes: &[u8]) -> Vec<T> {
    bytes.chunks_exact(size_of::<T>()).map(bytemuck::pod_read_unaligned).collect()
}
/// The corners of a rope, with so many pieces in each span.
fn corners(r: &Rope, across: f64, pieces: impl Fn(&Stay) -> u32) -> Vec<DVec3> {
    let of = |w: &[Stay]| {
        let (from, to, n) = (w[0].along, w[1].along, pieces(&w[0]));
        (0..n).map(move |k| from + (to - from) * f64::from(k) / f64::from(n))
    };
    r.stays.windows(2).flat_map(of).chain([r.length()]).map(|s| r.at(s, across)).collect()
}

impl Mesh {
    /// As it comes from where it was made: the lists the graphics chip gets are as it wants them.
    pub fn pack(&self) -> Option<Vec<u8>> {
        let rest = bincode::serialize(self).ok()?;
        let counts = [rest.len(), size_of_val(&self.beams[..])].map(|n| (n as u32).to_le_bytes());
        let lists = [bytemuck::cast_slice(&self.beams), bytemuck::cast_slice(&self.pieces)];
        Some([counts.as_flattened(), &rest, lists[0], lists[1]].concat())
    }
    pub fn unpack(bytes: &[u8]) -> Option<Self> {
        let (counts, all) = bytes.split_first_chunk::<8>()?;
        let [rest, beams] = bytemuck::pod_read_unaligned::<[u32; 2]>(counts).map(|n| n as usize);
        let (rest, lists) = all.split_at_checked(rest)?;
        let (beams, pieces) = lists.split_at_checked(beams)?;
        let mut out: Self = bincode::deserialize(rest).ok()?;
        (out.beams, out.pieces) = (whole(beams), whole(pieces));
        Some(out)
    }

    /// All of what is near a place of Mercator's square, and the lines of what is far.
    pub fn round(index: &Index, halls: &[Hall], feet: &Feet, place: DVec2) -> Self {
        let frame = Frame { at: place, metre: kante_works::metre(place.y) };
        let (near, far) = (FAR + 2. * HOP, MARKED + 2. * HOP);
        let away = |c: &Cable| (place - place.clamp(c.rect.low, c.rect.high)).length() / frame.metre;
        let is_near = |c: &Cable| away(c) < if c.kind.is_slim() { near * SLIM + 1600. } else { near };
        let all: Vec<_> = index.0.iter().filter(|c| away(c) < far).collect();
        let (own, rest): (Vec<_>, Vec<_>) = all.into_iter().partition(|c| is_near(c));
        let halls = halls.iter().filter(|h| frame.metres(h.middle).length() < near);
        Self::new(&own, &rest, halls, feet, frame)
    }

    /// - `far`: others, of which only the line is needed that they are from afar
    pub(super) fn new<'a>(
        near: &[&Cable],
        far: &[&Cable],
        halls: impl Iterator<Item = &'a Hall>,
        feet: &Feet,
        frame: Frame,
    ) -> Self {
        let mut out = Self { frame, beams: vec![], masts: vec![], pieces: vec![], groups: vec![], sets: vec![] };
        near.iter().for_each(|c| out.add(c, Some(feet)));
        // (no map marks a ropeway for goods or a drag lift)
        far.iter().filter(|c| !c.kind.is_slim()).for_each(|c| out.add(c, None));
        halls.for_each(|h| out.hall(h));
        out
    }
    /// - `feet`: `None`: it is only seen from afar
    fn add(&mut self, c: &Cable, feet: Option<&Feet>) {
        let (rope, is_slim) = (&c.rope, c.kind.is_slim());
        let (masts, ropes) = (self.masts.len(), self.groups.len());
        let slim = if is_slim { Piece::SLIM } else { 0 };
        if let Some(feet) = feet {
            (0..rope.stays.len()).for_each(|n| self.stand(c, n, feet));
            for s in strands(c.kind, c.ropes) {
                let sides: &[f64] = if rope.half > 0.1 { &[1., -1.] } else { &[1.] };
                sides.iter().for_each(|side| self.lay(c, *side, *s, slim));
            }
        }
        let mark = self.groups.len();
        if !is_slim {
            let line = corners(rope, 0., |s| ((s.sag / 2.).sqrt().ceil() as u32).clamp(1, 8));
            self.string(&line, rope, 0., Piece::MARK);
        }
        let (mut low, mut high) = (Vec3::INFINITY, Vec3::NEG_INFINITY);
        for s in &rope.stays {
            let p = self.place(s.p, rope).extend(s.rope);
            let room = DVec3::splat(rope.half + 6.);
            low = low.min((p - room - DVec3::Z * s.sag).as_vec3());
            high = high.max((p + room).as_vec3());
        }
        for m in &self.masts[masts..] {
            (low, high) = (low.min(m.low), high.max(m.high));
        }
        self.sets.push(Set {
            id: c.id,
            low,
            high,
            masts: masts..self.masts.len(),
            ropes: ropes..mark,
            mark: mark..self.groups.len(),
            is_slim,
        });
    }
    /// Metres round this mesh's middle of a place round the rope's.
    fn place(&self, p: DVec2, r: &Rope) -> DVec2 {
        (r.frame.mercator(p) - self.frame.at) / self.frame.metre * DVec2::new(1., -1.)
    }

    /// One rope of a direction.
    fn lay(&mut self, c: &Cable, side: f64, [across, up, thick]: [f64; 3], slim: u32) {
        let r = &c.rope;
        let mut points = corners(r, r.half * side + across, |s| s.pieces);
        if c.kind.goes_round() && r.half > 0.1 {
            // (each direction has the half of the way round the wheel it comes to: up on the right, down on the left)
            let round = |end: Stay, out: DVec2| {
                (0..=6).map(move |k| {
                    let a = f64::from(k) / 6. * std::f64::consts::PI;
                    let v = end.right.normalize() * (side * a.cos()) + out * a.sin();
                    (end.p + v * r.half).extend(end.rope)
                })
            };
            if side > 0. {
                points.extend(round(r.stays[r.stays.len() - 1], r.toward(r.length())).skip(1));
            } else {
                points.splice(0..1, round(r.stays[0], -r.toward(0.)).rev());
            }
        }
        self.string(&points, r, up, (thick * 10_000.) as u32 | slim);
    }
    fn string(&mut self, points: &[DVec3], r: &Rope, up: f64, look: u32) {
        let own = |p: &DVec3| self.place(p.xy(), r).extend(p.z + up).as_vec3();
        let points: Vec<Vec3> = points.iter().map(own).collect();
        let last = points.len() - 1;
        for from in (0..last).step_by(GROUP) {
            let own = &points[from..=(from + GROUP).min(last)];
            let ends = own.iter().fold([own[0]; 2], |[low, high], p| [low.min(*p), high.max(*p)]);
            let first = self.pieces.len();
            self.pieces.extend(own.windows(2).map(|w| Piece { a: w[0].into(), b: w[1].into(), look }));
            let pieces = first..self.pieces.len();
            self.groups.push(Group { at: (ends[0] + ends[1]) / 2., reach: ends[0].distance(ends[1]) / 2., pieces });
        }
    }

    fn stand(&mut self, c: &Cable, n: usize, feet: &Feet) {
        let (s, r) = (&c.rope.stays[n], &c.rope);
        let made = Maker::new(self.place(s.p, r), s, c.kind.is_slim());
        let under = feet.under(r.frame.degrees(s.p)).unwrap_or_default();
        let Some((made, reach, near)) = made.stand(c, n, under) else { return };
        let Maker { boxes, rounds, plain, .. } = made;
        self.mast([boxes, rounds, plain], reach, near, if c.kind.is_slim() { Beam::SLIM } else { 0 });
    }
    fn mast(&mut self, beams: [Vec<Beam>; 3], reach: f64, near: f64, look: u8) {
        let (mut low, mut high) = (Vec3::INFINITY, Vec3::NEG_INFINITY);
        let [boxes, rounds, plain] = beams.map(|beams| {
            let first = self.beams.len();
            for mut b in beams {
                (b.reach, b.look) = (reach as u16, b.look | look);
                let ends = b.ends();
                (low, high) = (low.min(ends[0]), high.max(ends[1]));
                self.beams.push(b);
            }
            first..self.beams.len()
        });
        self.masts.push(Mast { low, high, reach, boxes, rounds, plain, near });
    }

    /// A hall is one support more, on a line without ropes.
    fn hall(&mut self, h: &Hall) {
        let there = Frame::new(h.middle);
        let at = (there.at - self.frame.at) / self.frame.metre * DVec2::new(1., -1.);
        let k = there.metre / self.frame.metre;
        let one = |b: &super::Bar| {
            let ends = b.ends.map(|p| (p.xy() * k).extend(p.z));
            let way = (ends[1] - ends[0]).xy();
            let right = if way.length() > 0.01 { way.normalize() } else { DVec2::Y };
            super::mast::beam(
                ends.map(|p| (at + p.xy()).extend(p.z + h.floor)),
                [b.half; 2],
                DVec2::new(right.y, -right.x),
                b.tone,
            )
        };
        let all: Vec<_> = h.bars.iter().map(one).collect();
        if all.is_empty() {
            return;
        }
        let masts = self.masts.len();
        self.mast([all.clone(), vec![], vec![]], HALL, 1., 0);
        // (the same from near and from afar)
        let mast = &mut self.masts[masts];
        mast.plain = mast.boxes.clone();
        let (low, high) = (mast.low, mast.high);
        let none = self.groups.len()..self.groups.len();
        let set = Set { id: 0, low, high, masts: masts..masts + 1, ropes: none.clone(), mark: none, is_slim: false };
        self.sets.push(set);
    }
}
