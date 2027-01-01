//! The level one looks into, for what a journey has there (src/transit): its walk lies on the floors, and what of it is on
//! another level is out of the picture.
use crate::cut::Masks;
use glam::DVec2;
use kante_station::architecture::levels::Levels;
use std::sync::Arc;

#[derive(Clone)]
pub struct Open {
    pub(super) scene: Arc<Levels>,
    pub(super) masks: Arc<Masks>,
    pub(super) floor: usize,
    /// Metres of the map round its middle, for a place.
    pub(super) metres: [f64; 2],
    /// Metres above the sea of its level 0, and how much of its depth it has.
    pub(super) sea: f64,
    pub(super) lift: f64,
}
impl Open {
    pub fn key(&self) -> &str {
        &self.scene.key
    }
    /// On or beside one of its levels.
    pub fn holds(&self, p: DVec2) -> bool {
        self.scene.floors.iter().any(|f| self.masks.holds(f.field, p))
    }
    fn metres(&self, p: DVec2) -> [f64; 2] {
        ((p - self.masks.place) * DVec2::from(self.metres)).into()
    }
    /// The level that a number of the signs is at a place. `None`: the place is not in the station.
    pub fn level(&self, p: DVec2, number: f64) -> Option<f64> {
        if !self.holds(p) {
            return None;
        }
        let [x, y] = self.metres(p);
        let scale = super::standing::SCALE;
        let own = self.scene.numbers.as_ref().map(|n| n.floor_of(number, Some([x / scale[0], y / scale[1], 0.])));
        Some(own.flatten().unwrap_or(number))
    }
    /// The level a ride is boarded or left at. `None`: not in the station, or nobody knows.
    pub fn board(&self, p: DVec2, mode: Option<&str>, platform: &str) -> Option<f64> {
        self.holds(p).then(|| self.scene.standing.board(mode, platform, self.metres(p), None))?
    }
    /// On the level that is shown, or on the stairs from it.
    pub fn shows(&self, level: f64) -> bool {
        (level - self.shown()).abs() < 0.999
    }
    /// The level that is shown.
    pub fn shown(&self) -> f64 {
        self.scene.floors[self.floor].id
    }
    /// Metres above the sea; between two levels as far as one is there.
    pub fn height(&self, level: f64) -> f64 {
        let floors = &self.scene.floors;
        let i = floors.partition_point(|f| f.id < level).clamp(1, floors.len().max(2) - 1);
        let z = match floors.get(i - 1..=i) {
            Some([a, b]) => a.z + (b.z - a.z) * ((level - a.id) / (b.id - a.id)).clamp(0., 1.),
            _ => floors[0].z,
        };
        self.sea + z * self.lift
    }
}
