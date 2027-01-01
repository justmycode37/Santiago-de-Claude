//! What is left out of the land, and of what stands on it (docs/map-engine.md, "What is left out").
//!
//! - `Holes` are in the land alone: a way that goes down into a tunnel, a quay. They go into the pictures of the ground's
//!   cells, as what is seen through there, and cost nothing where there are none.
//! - A `Cut` is a place one looks into, the level of a station: all that lies or stands over it goes, whatever layer it is of,
//!   and so does what stands between it and the eye. Each shader of a solid thing asks `isOut` (shaders/world.slang).
use crate::camera::lon_lat;
use crate::land::ROUND;
use crate::world::Stage;
use glam::{DVec2, DVec3};
use std::ops::Range;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;

/// Metres of the world 0…1 at a place.
pub fn metres_round(place: DVec2) -> f64 {
    ROUND * lon_lat(place)[1].to_radians().cos()
}

/// Holes in the land.
#[derive(Debug)]
pub struct Holes {
    id: u64,
    /// The corners of their triangles in the world, and from where to where each hole has them.
    corners: Vec<DVec2>,
    parts: Vec<([DVec2; 2], Range<usize>)>,
    ends: [DVec2; 2],
}
impl Holes {
    /// - `holes`: triangles, metres east and north of `place`
    pub fn new(place: DVec2, holes: &[Vec<[f32; 2]>]) -> Self {
        static NEXT: AtomicU64 = AtomicU64::new(0);
        let metre = 1. / metres_round(place);
        let none = [DVec2::MAX, DVec2::MIN];
        let (mut corners, mut parts, mut ends) = (vec![], vec![], none);
        for hole in holes.iter().filter(|h| !h.is_empty()) {
            let from = corners.len();
            corners.extend(hole.iter().map(|[x, y]| place + DVec2::new((*x).into(), -f64::from(*y)) * metre));
            let part = corners[from..].iter().fold(none, |[a, b], p| [a.min(*p), b.max(*p)]);
            ends = [ends[0].min(part[0]), ends[1].max(part[1])];
            parts.push((part, from..corners.len()));
        }
        Self { id: NEXT.fetch_add(1, Ordering::Relaxed), corners, parts, ends }
    }
    /// The holes that reach into a square of the world: what tells each from all others, and its corners.
    pub(crate) fn within(&self, low: DVec2, side: f64) -> impl Iterator<Item = ((u64, usize), &[DVec2])> {
        let meets = move |[a, b]: &[DVec2; 2]| a.cmple(low + side).all() && b.cmpge(low).all();
        let parts = if meets(&self.ends) { &self.parts[..] } else { &[] };
        parts
            .iter()
            .enumerate()
            .filter(move |(_, (ends, _))| meets(ends))
            .map(|(i, (_, which))| ((self.id, i), &self.corners[which.clone()]))
    }
}

/// The outlines of the places one can look into, a picture for each. A pixel says how far from the edge it is, `EDGE` on it
/// and more inside.
pub struct Masks {
    /// What `corner` is measured from.
    pub place: DVec2,
    /// The corner in the south-west, and to the one in the north-east; metres.
    pub corner: DVec2,
    pub size: DVec2,
    pixels: [usize; 2],
    layers: Vec<Vec<u8>>,
    pub(crate) view: wgpu::TextureView,
}
pub const EDGE: u8 = 128;
impl Masks {
    /// - `layers`: `pixels` wide and high, the first row in the south. They count from 1: 0 is none.
    pub fn new(
        stage: &Stage,
        place: DVec2,
        [corner, size]: [DVec2; 2],
        pixels: [usize; 2],
        layers: Vec<Vec<u8>>,
    ) -> Self {
        let view = stage.layers("masks", pixels, &layers);
        Self { place, corner, size, pixels, layers, view }
    }
    /// Whether a place is in an outline.
    pub fn holds(&self, layer: usize, p: DVec2) -> bool {
        let Some(mask) = layer.checked_sub(1).and_then(|i| self.layers.get(i)) else { return false };
        let at = ((p - self.place) * DVec2::new(1., -1.) * metres_round(self.place) - self.corner) / self.size;
        let [wide, high] = self.pixels;
        if !(at.cmpgt(DVec2::ZERO).all() && at.cmplt(DVec2::ONE).all()) {
            return false;
        }
        let (x, y) = ((at.x * wide as f64) as usize, (at.y * high as f64) as usize);
        mask[y * wide + x] >= EDGE
    }
}

/// A place one looks into, in a frame. Another one comes in for the one before in some of the pixels, then in all.
#[derive(Clone)]
pub struct Cut {
    pub masks: Arc<Masks>,
    /// Which of the masks it was and which it is, 0: none; and how far it has gone over, 0…1.
    pub was: usize,
    pub now: usize,
    pub share: f64,
    /// How high the ground of both is, metres above the sea.
    pub tops: [f64; 2],
    /// How far all round it steps back, 0…1.
    pub dim: f64,
    /// The level of a station it is, for what moves there.
    pub(crate) looked: Option<crate::levels::Looked>,
}
impl Cut {
    pub fn is_open(&self) -> bool {
        self.now > 0 || (self.was > 0 && self.share < 1.)
    }
    /// Whether a place is in the outline that is or comes; there is none any more: in the one that was.
    pub fn holds(&self, p: DVec2) -> bool {
        self.is_open() && self.masks.holds(if self.now > 0 { self.now } else { self.was }, p)
    }
    /// Its corner in the south-west and the one in the north-east, metres round another place.
    pub(crate) fn ends(&self, round: DVec2) -> [DVec2; 2] {
        let m = &self.masks;
        let (here, there) = (metres_round(round), metres_round(m.place));
        let low = (m.place - round) * DVec2::new(1., -1.) * here + m.corner * here / there;
        [low, low + m.size * here / there]
    }
    /// Whether a box lies over it, or between it and the eye: metres round the place `ends` are measured from.
    pub(crate) fn meets(&self, ends: [DVec2; 2], [low, high]: [DVec3; 2], eye: DVec3) -> bool {
        let (mut from, mut to) = (low.truncate(), high.truncate());
        let is_there = [self.was > 0, self.now > 0];
        let top = (0..2).filter(|i| is_there[*i]).map(|i| self.tops[i]).fold(f64::MAX, f64::min);
        if high.z > top && eye.z > top {
            let left = eye.z - high.z;
            if left <= 1. {
                return true;
            }
            let e = eye.truncate();
            let [p, q] = [from, to].map(|c| e + (c - e) * (eye.z - top) / left);
            (from, to) = (from.min(p).min(q), to.max(p).max(q));
        }
        from.cmplt(ends[1]).all() && to.cmpgt(ends[0]).all()
    }
}

#[cfg(test)]
mod tests;
