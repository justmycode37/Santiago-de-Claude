//! Stations as they are drawn.
//!
//! - The country's stations and stops as solid things on the map: from the files of apps/ios/Santiago/Resources/Stations
//!   (their format is in apps/ios/docs/world-stations.md) to triangles. How they are drawn is in crates/map/src/stations.rs.
//! - `architecture`: the inside of a station from its survey (data/stations3d), for the viewer and for its levels on a map.
pub mod architecture;
pub mod detail;
pub mod file;
pub mod land;
pub mod library;
pub mod mesh;
pub mod rails;

use serde::{Deserialize, Serialize};

/// What is made of a station's part of the file, on another thread, and what is needed for it besides.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Order {
    /// `Head::step` and `Row::reach`.
    pub step: f32,
    pub reach: f32,
    /// What it is laid on, where it has no heights of its own, and what they are counted from then.
    pub ground: Option<(land::Ground, f32)>,
    pub carriers: Vec<mesh::Carrier>,
}
impl Order {
    pub fn pack(&self) -> Vec<u8> {
        bincode::serialize(self).unwrap_or_default()
    }
    /// - Returns: a `Mesh`, packed; `None`: the file is damaged
    pub fn make(order: &[u8], file: &[u8]) -> Option<Vec<u8>> {
        let order: Self = bincode::deserialize(order).ok()?;
        Some(order.mesh(file)?.pack())
    }
    pub fn mesh(&self, file: &[u8]) -> Option<mesh::Mesh> {
        let mut plan = file::Plan::read(file, self.step)?;
        if let Some((ground, level)) = &self.ground {
            plan.lay(ground, *level);
        }
        Some(mesh::Mesh::new(&plan, self.reach, &self.carriers))
    }
}

#[cfg(test)]
mod tests;
