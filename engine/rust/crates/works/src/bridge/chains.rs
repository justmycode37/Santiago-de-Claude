//! The last piece of a bridge is often only a metre or two long: there the survey cuts the way, or a ramp goes on from the
//! bridge's end to where the land has come up to it (`Structure::Ramp`). Alone it would come down or up to the land within
//! half of that, as a kink in the road, and the land would lie over the corners of the deck before it. So that one takes its
//! part of the way.
use super::file::place;
use super::index::{Index, METRES};
use glam::{DVec2, Vec3Swizzles as _};
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Chain {
    /// The piece that comes to the land, and at which of its ends; and the one before it.
    pub last: usize,
    pub end: usize,
    pub before: usize,
    /// Metres from here to the land, where the piece this is asked of begins: the last one there itself, the one before it as
    /// long as that one is further away.
    pub far: f64,
    /// Metres of a deck that has as much room to come to the land as the two have: all of the last one and half of the one
    /// before; or half of both, where that one comes to the land at its other end.
    pub length: f64,
}

/// Metres from which on a last piece has room enough of its own.
const LONG: f64 = 18.;

/// Of all pieces, by twice their number, and one more for their last end: the last one's at the land, the one's before it where
/// they meet. Only where no third one lies there: that would be left behind.
pub fn all(index: &Index) -> FxHashMap<usize, Chain> {
    let file = &index.file;
    let long = |i: usize| -> f64 {
        let all = &file.points[file.pieces[i].points.clone()];
        let wide = DVec2::new(place(all[0]).y.to_radians().cos(), 1.) * METRES;
        all.windows(2).map(|w| ((w[1] - w[0]).xy().as_dvec2() * wide).length()).sum()
    };
    // (what lies on a slab comes to the land with that)
    let alone = |i: usize| file.pieces[i].body.is_none() && !file.pieces[i].is_funicular;
    let mut out = FxHashMap::default();
    for (i, p) in file.pieces.iter().enumerate() {
        if p.goes_on[0] == p.goes_on[1] || !alone(i) {
            continue;
        }
        let (own, end) = (long(i), usize::from(p.goes_on[0]));
        let at = file.tip(i, 1 - end);
        if own >= LONG {
            continue;
        }
        let mut others = vec![];
        index.each(place(at), DVec2::ZERO, 0., false, |s| {
            if s.piece != i && (s.height - f64::from(at.z) / 100.).abs() < 1.2 {
                others.push(s.piece);
            }
        });
        let [o] = others[..] else { continue };
        if !alone(o) {
            continue;
        }
        let there = usize::from(file.tip(o, 0).xy() != at.xy());
        let goes_on = file.pieces[o].goes_on;
        if file.tip(o, there).xy() != at.xy() || !goes_on[there] {
            continue;
        }
        let length = long(o) + if goes_on == [true; 2] { 2. } else { 1. } * own;
        out.insert(i * 2 + end, Chain { last: i, end, before: o, far: 0., length });
        out.insert(o * 2 + there, Chain { last: i, end, before: o, far: own, length });
    }
    out
}
