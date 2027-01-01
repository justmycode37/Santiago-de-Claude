//! What the layers of the channel `scenery` have in common: what the host says of all that stands on the land.
use crate::world::World;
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
}
impl Default for Told {
    fn default() -> Self {
        Self { houses: false, much: 1., lean: false }
    }
}

impl Told {
    pub fn read(json: &str) -> Option<Self> {
        serde_json::from_str(json).ok()
    }
    pub fn wants(&self, world: &World) -> bool {
        self.houses && !world.quiet && world.eye.has_land() && world.rise > 0.
    }
}
