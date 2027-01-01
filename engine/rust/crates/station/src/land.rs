//! The stops of trams, buses and boats are kept by squares, without heights: they lie on the land.
use crate::file::Plan;
use glam::{Vec2, Vec3};
use serde::{Deserialize, Serialize};

/// Points of a square of the land on each side, for `Ground`.
pub const SIDE: usize = 33;

/// The land round the middle of a square: metres above the sea at evenly spaced points, row by row from the south-west.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Ground {
    /// From the middle to its edges, metres.
    pub reach: f32,
    pub metres: Vec<f32>,
}
impl Ground {
    /// Where the points are, metres round the middle.
    pub fn places(reach: f32) -> impl Iterator<Item = Vec2> {
        let at = move |i: usize| (i as f32 / (SIDE - 1) as f32 * 2. - 1.) * reach;
        (0..SIDE * SIDE).map(move |i| Vec2::new(at(i % SIDE), at(i / SIDE)))
    }
    pub fn at(&self, p: Vec2) -> f32 {
        let most = (SIDE - 1) as f32;
        let p = ((p / self.reach + 1.) / 2. * most).clamp(Vec2::ZERO, Vec2::splat(most));
        let (x, y) = ((p.x as usize).min(SIDE - 2), (p.y as usize).min(SIDE - 2));
        let (fx, fy) = (p.x - x as f32, p.y - y as f32);
        let h = |x: usize, y: usize| self.metres.get(y * SIDE + x).copied().unwrap_or_default();
        let row = |y: usize| h(x, y) + (h(x + 1, y) - h(x, y)) * fx;
        row(y) + (row(y + 1) - row(y)) * fy
    }
}

impl Plan {
    /// Puts it on the land; its heights are counted from `level` then.
    pub fn lay(&mut self, on: &Ground, level: f32) {
        let up = |p: Vec3| p.z + on.at(p.truncate()) - level;
        self.platforms.iter_mut().flat_map(|p| &mut p.rings).flatten().for_each(|p| p.z = up(*p));
        self.things.iter_mut().for_each(|t| t.at.z = up(t.at));
        self.decks.iter_mut().flat_map(|d| &mut d.line).for_each(|p| p.z = up(*p));
        // (a roof is level: as high as the land in its middle)
        for b in &mut self.bodies {
            let middle = b.points.iter().sum::<Vec3>() / b.points.len().max(1) as f32;
            let rise = on.at(middle.truncate()) - level;
            b.points.iter_mut().for_each(|p| p.z += rise);
            b.columns.iter_mut().for_each(|c| c.z += rise);
        }
    }
}
