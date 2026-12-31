//! Which fronts and galleries are where.
use super::file::{degrees, File, Front, Passage, Roof};
use crate::{mercator, metre};
use glam::{DVec2, IVec2};
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};

/// Squares of some 800 m.
const LEVEL: u32 = 15;
type Near = FxHashMap<IVec2, Vec<u32>>;

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Index {
    pub file: File,
    fronts: Near,
    roofs: Near,
}
fn square(m: DVec2) -> IVec2 {
    (m * f64::from(1 << LEVEL)).floor().as_ivec2()
}
fn near(places: impl Iterator<Item = DVec2>) -> Near {
    let mut out = Near::default();
    places.enumerate().for_each(|(i, p)| out.entry(square(mercator(p))).or_default().push(i as u32));
    out
}
/// Those whose middle is at most so many metres to the side of a place of Mercator's square, and to the north or south.
fn some(near: &Near, at: DVec2, room: f64, place: impl Fn(usize) -> DVec2) -> Vec<usize> {
    let r = room * metre(at.y);
    let (low, high) = (square(at - r), square(at + r));
    let mut out = vec![];
    for y in low.y..=high.y {
        for x in low.x..=high.x {
            let all = near.get(&IVec2::new(x, y)).into_iter().flatten().map(|i| *i as usize);
            out.extend(all.filter(|i| (mercator(place(*i)) - at).abs().max_element() <= r));
        }
    }
    out.sort_unstable();
    out
}
impl Index {
    pub fn new(file: File) -> Self {
        Self {
            fronts: near(file.fronts.iter().map(Front::place)),
            roofs: near(file.roofs.iter().map(Roof::place)),
            file,
        }
    }
    pub fn fronts_at(&self, at: DVec2, room: f64) -> Vec<usize> {
        some(&self.fronts, at, room, |i| self.file.fronts[i].place())
    }
    pub fn fronts(&self, at: DVec2, room: f64) -> impl Iterator<Item = &Front> {
        self.fronts_at(at, room).into_iter().map(|i| &self.file.fronts[i])
    }
    pub fn roofs_at(&self, at: DVec2, room: f64) -> Vec<usize> {
        some(&self.roofs, at, room, |i| self.file.roofs[i].place())
    }
    /// Only what is so near to a place, for a job of its own. (Of the long tunnels and the ways over floors, those with a corner
    /// there.)
    pub fn round(&self, at: DVec2, room: f64) -> Self {
        let r = room * metre(at.y);
        let is_near =
            |p: &&Passage| p.line.iter().any(|q| (mercator(degrees(q.truncate())) - at).abs().max_element() <= r);
        let some = |all: &[Passage]| all.iter().filter(is_near).cloned().collect();
        let mut file = File { passages: some(&self.file.passages), overs: some(&self.file.overs), ..File::default() };
        for f in self.fronts(at, room) {
            let mut f = f.clone();
            let holes = file.holes.len();
            for h in &self.file.holes[f.holes.clone()] {
                let (mut h, point, track) = (h.clone(), file.points.len(), file.tracks.len());
                file.points.extend(&self.file.points[h.line.clone()]);
                file.lower.extend(&self.file.lower[h.line.clone()]);
                file.tracks.extend(&self.file.tracks[h.tracks.clone()]);
                (h.line, h.tracks) = (point..file.points.len(), track..file.tracks.len());
                file.holes.push(h);
            }
            f.holes = holes..file.holes.len();
            let wings = file.wings.len();
            file.wings.extend(&self.file.wings[f.wings.clone()]);
            f.wings = wings..file.wings.len();
            file.fronts.push(f);
        }
        for r in self.roofs_at(at, room).into_iter().map(|i| &self.file.roofs[i]) {
            let from = file.corners.len();
            file.corners.extend(&self.file.corners[r.corners.clone()]);
            file.roofs.push(Roof { corners: from..file.corners.len(), ..r.clone() });
        }
        Self::new(file)
    }
}
