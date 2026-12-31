//! What the layers of the channel `scenery` have in common: what the host says of all that stands on the land.
use crate::camera::mercator;
use crate::world::World;
use glam::DVec2;
use serde::Deserialize;

/// What the host says of what stands on the land, all of it each time.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Told {
    /// All of it is there: buildings, landmarks, trees, cableways.
    pub houses: bool,
    /// How much of them this device can draw in time, up to 1.
    pub much: f64,
    /// Data or the battery have to last.
    pub lean: bool,
    /// The buildings (by swisstopo's identifier) in whose place the host has something of its own.
    pub gone: Vec<String>,
    /// The outlines, longitude and latitude, of what the host shows under the ground: no house stands over it.
    pub open: Vec<Vec<[f64; 2]>>,
}
impl Default for Told {
    fn default() -> Self {
        Self { houses: false, much: 1., lean: false, gone: vec![], open: vec![] }
    }
}

impl Told {
    pub fn read(json: &str) -> Option<Self> {
        serde_json::from_str(json).ok()
    }
    /// Web mercator, 0…1.
    pub fn rings(&self) -> Vec<Vec<DVec2>> {
        self.open.iter().map(|r| r.iter().map(|[lon, lat]| mercator(*lon, *lat)).collect()).collect()
    }
    pub fn wants(&self, world: &World) -> bool {
        self.houses && !world.quiet && world.eye.has_land() && world.rise > 0.
    }
}

/// Whether a point is inside rings: in an odd number of them, so what one leaves out of another is outside.
pub fn holds<'a>(rings: impl IntoIterator<Item = &'a [DVec2]>, p: DVec2) -> bool {
    let crosses =
        |a: DVec2, b: DVec2| (a.y > p.y) != (b.y > p.y) && p.x < a.x + (p.y - a.y) / (b.y - a.y) * (b.x - a.x);
    let count = |r: &[DVec2]| (0..r.len()).filter(|&i| crosses(r[i], r[(i + 1) % r.len()])).count();
    rings.into_iter().map(count).sum::<usize>() % 2 == 1
}
/// Whether a house stands over an opening, or part of it: a corner of either lies in the other, or the house's middle does.
pub fn meets(open: &[Vec<DVec2>], feet: &[DVec2; 8]) -> bool {
    let is_open = |p: DVec2| holds(open.iter().map(Vec::as_slice), p);
    is_open(feet.iter().sum::<DVec2>() / 8.)
        || feet.iter().any(|p| is_open(*p))
        || open.iter().flatten().any(|p| holds([feet.as_slice()], *p))
}
