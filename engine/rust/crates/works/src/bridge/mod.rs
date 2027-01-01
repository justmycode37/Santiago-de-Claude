//! Bridges: what is known of them (`file`, `index`), and what is made of that. Known are a deck's middle line with its height,
//! its width, what runs on it, how the bridge is built and, where the survey has them, its piers. The rest is what such bridges
//! usually have, and as plain as that: `deck` has the deck and its joints (`joints`, `lanes`), `ends` where it begins and ends,
//! `fences` its parapets, `stand` what holds it.
mod chains;
mod deck;
mod ends;
mod fences;
pub mod file;
mod hills;
pub mod index;
mod joints;
mod lanes;
mod mesh;
mod model_ends;
pub mod mouths;
mod stand;
#[cfg(test)]
pub(crate) mod tests;

pub use file::{File, Way, Ways};
pub use index::{Index, Spot, Square, LEVEL};
pub use mesh::{Ask, Layer, Mesh, Vertex};
pub use model_ends::ModelEnd;
pub use mouths::{Mouth, Mouths};

use crate::line::{way, Line};
use crate::{smooth, Frame, Land};
use ends::Rest;
use file::{place, Piece, Point};
use glam::{DVec2, DVec3, Vec3Swizzles as _};
use rustc_hash::FxHashSet;

/// Metres before an end along which a deck comes down or up by this much: the more, the longer, so that no road has a kink.
fn ease(gap: f64) -> f64 {
    (gap.abs() * 14.).clamp(9., FARTHEST)
}
pub const FARTHEST: f64 = 24.;
/// How much of the way from the land up to the deck there is so many metres from the end.
/// - `length`: the whole deck's; `gap`: metres it comes down or up
fn eased(s: f64, length: f64, gap: f64) -> f64 {
    smooth(s / ease(gap).min((length / 2.).max(1.)))
}
/// Metres the land and an end of a deck may differ for the deck to come down to it: beyond that it ends in a bank.
const MOST: f64 = 2.5;
/// Metres an end comes down or up, for so many it lies under the land. Up only a little: a bank may cover the end of a deck, but
/// no road leaps up before it.
fn comes(gap: f64) -> f64 {
    if gap.abs() < MOST {
        gap.min(0.6)
    } else {
        0.
    }
}
/// How high the land is that an end comes down to: what is under it, or up to 3 m behind it where that is higher, for the land is
/// drawn more roughly than an abutment's edge is, and has fallen away there already. Never higher than the end is itself.
fn bank(end: f64, under: f64, behind: impl Fn(f64) -> Option<f64>) -> f64 {
    if under >= end - 0.25 {
        return under;
    }
    let high = behind(1.5).unwrap_or(under).max(behind(3.).unwrap_or(under));
    under.max(high.min(end - 0.06))
}

/// What the bridges of a square are made on.
struct Base<'a> {
    index: &'a Index,
    frame: Frame,
    land: Option<Land<'a>>,
    /// Metres the land may be off there.
    rough: f64,
    tunnels: Option<&'a crate::tunnel::Index>,
    /// Whether what is only seen near by is made, too: parapets, how a road goes over into the land, the shade under a deck.
    whole: bool,
    /// What a landmark stands for, or may.
    modelled: FxHashSet<u32>,
    /// It looks for the slip roads that run out beside a carriageway; else it takes those the index has.
    is_finding: bool,
}
impl<'a> Base<'a> {
    fn finding(index: &'a Index, frame: Frame) -> Self {
        let modelled = FxHashSet::default();
        Self { index, frame, land: None, rough: 0., tunnels: None, whole: false, modelled, is_finding: true }
    }
    /// Metres round the square's middle, and above the sea.
    fn point(&self, p: Point) -> DVec3 {
        self.frame.metres(place(p)).extend(f64::from(p.z) / 100.)
    }
    fn ground(&self, p: DVec2) -> Option<f64> {
        self.land?(self.frame.mercator(p))
    }
    /// Metres above the land.
    fn clear(&self, p: DVec3) -> f64 {
        self.ground(p.xy()).map_or(3., |g| p.z - g)
    }
    fn is_modelled(&self, i: usize) -> bool {
        self.modelled.contains(&self.index.file.pieces[i].id)
    }
    fn line_of(&self, p: &Piece, sides: DVec2) -> Line {
        let points: Vec<_> = self.index.file.points[p.points.clone()].iter().map(|q| self.point(*q)).collect();
        Line::new(&points, &[sides])
    }
    fn body_line(&self, b: usize) -> Line {
        let (file, r) = (&self.index.file, self.index.file.bodies[b].points.clone());
        let points: Vec<_> = file.spines[r.clone()].iter().map(|q| self.point(*q)).collect();
        Line::new(&points, &file.sides[r].iter().map(|s| s.as_dvec2() / 100.).collect::<Vec<_>>())
    }
    /// Metres it is drawn below the survey's height, so that no two lie at one height where they overlap. (A model's deck is at
    /// that height.)
    fn sink(&self, i: usize) -> f64 {
        let p = &self.index.file.pieces[i];
        if p.way == Way::Tram || self.is_finding || self.is_modelled(i) {
            0.
        } else {
            f64::from(p.number % 3) * 0.05
        }
    }
    fn deck_of(&self, i: usize) -> joints::Deck {
        let p = &self.index.file.pieces[i];
        let (m, half) = (margins(p), p.width / 2.);
        let given = self.line_of(p, m + half);
        let rest = if self.is_finding {
            Rest::new(given)
        } else {
            let chains = [0, 1].map(|e| self.index.chains.get(&(i * 2 + e)).copied());
            self.settled(given, p.goes_on, self.index.file.stays(i), chains)
        };
        joints::Deck::new(rest.line.clone(), half + (m.x + m.y) / 2., self.sink(i), rest, m)
    }
    /// How far the land is off at an end, at a place and height that a way comes to from there.
    fn landing(&self, end: DVec3, back: DVec2) -> Option<f64> {
        let under = self.ground(end.xy())?;
        Some(bank(end.z, under, |s| self.ground(end.xy() + back * s)) + 0.06 - end.z)
    }
    /// A line as it comes to the land at its ends.
    /// - `chains`: at its first and its last end
    fn settled(&self, given: Line, goes_on: [bool; 2], stays: bool, chains: [Option<chains::Chain>; 2]) -> Rest {
        let mut out = Rest::new(given);
        if out.line.points.len() < 2 {
            return out;
        }
        let whole = out.line.length();
        // (metres to the land behind that end, and of how long a deck)
        let (mut gaps, mut far, mut long) = ([0.; 2], [0.; 2], [whole; 2]);
        for e in 0..2 {
            if let Some(c) = chains[e] {
                (far[e], long[e]) = (c.far, c.length);
            }
            let gap = if !goes_on[e] {
                let d = out.line.from(e, 0.).d;
                let Some(off) = self.landing(out.line.tip(e), if e == 0 { -d } else { d }) else { continue };
                let gap = if stays { 0. } else { comes(off) };
                out.lands[e] = off - gap > -0.35 && off - gap < MOST;
                out.hangs[e] = off - gap < -0.35;
                gap
            } else if let Some(c) = chains[e] {
                let file = &self.index.file;
                let r = &file.pieces[c.last].points;
                let (k, next) = if c.end == 0 { (r.start, r.start + 1) } else { (r.end - 1, r.end - 2) };
                let end = self.point(file.points[k]);
                self.landing(end, way((end - self.point(file.points[next])).xy())).map_or(0., comes)
            } else {
                0.
            };
            if gap.abs() <= 0.005 {
                continue;
            }
            gaps[e] = gap;
            let room = ease(gap).min(long[e] / 2.) - far[e];
            if room > 0. {
                let at = [0.2, 0.4, 0.6, 0.8, 1.].map(|t| t * room);
                out.line.add(at.map(|s| if e == 0 { s } else { whole - s }));
            }
        }
        if gaps == [0.; 2] {
            return out;
        }
        for (p, s) in out.line.points.iter_mut().zip(&out.line.along) {
            let up = |e: usize, s: f64| gaps[e] * (1. - eased(far[e] + s, long[e], gaps[e]));
            p.z += up(0, *s) + up(1, whole - s);
        }
        out
    }
}

/// What kind of bridge it is, for all that is only known of its kind.
#[derive(Clone, Copy)]
struct Kind {
    /// Only trains go there; or only people on foot.
    is_rail: bool,
    is_path: bool,
    /// Its parapet is a wall; else a slim railing.
    is_walled: bool,
}
impl Kind {
    fn new(ways: &[Way], wide: f64) -> Self {
        let all = |f: fn(&Way) -> bool| !ways.is_empty() && ways.iter().all(f);
        let (is_rail, is_path) = (all(|w| matches!(w, Way::Rail | Way::Narrow)), all(|w| w.is_walked()));
        let is_walled =
            ways.iter().any(|w| matches!(w, Way::Motorway | Way::Road)) || !is_rail && !is_path && wide > 6.;
        Self { is_rail, is_path, is_walled }
    }
}

/// Metres a deck is drawn wider than what runs on it, to its left and to its right. (On a body only what is painted: that one has
/// the concrete, and beside another track or lane a rim of its own would lie on that.)
fn margins(p: &Piece) -> DVec2 {
    if p.body.is_none() || p.way == Way::Tram {
        p.margins
    } else {
        p.margins.min(DVec2::splat(0.25))
    }
}
fn thick(w: Way) -> f64 {
    match w {
        Way::Rail => 1.2,
        Way::Motorway => 1.4,
        Way::Narrow | Way::Road => 1.,
        Way::Lane => 0.7,
        Way::Path | Way::Stairs => 0.4,
        Way::Tram => 0.3,
    }
}
/// Metres the ground's picture has it wide where it goes on on the land; 0: as here.
fn painted(p: &Piece) -> f64 {
    match p.way {
        _ if p.painted > 0. => p.painted,
        Way::Motorway => 7.3,
        Way::Road => p.width.clamp(5.3, 7.),
        Way::Lane => 5.3,
        _ => 0.,
    }
}
