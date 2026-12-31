//! The quays of Switzerland, and the retaining walls beside the railways round its big stations (`apps/ios/scripts/make-shores.py`
//! and `make-walls.py` make the files, `shore_file.py` tells what is in them). The land knows such a wall only as a slope some metres
//! wide. Banks, steps and landing places are not in them: that land stays as it is.
use crate::columns::{unpack, Columns};
use crate::{degrees, mercator, Rect};
use glam::{DVec2, IVec2};
use serde::{Deserialize, Serialize};

const VERSION: u32 = 1;
/// So many steps of a place are a degree: one is some 5 cm.
const UNIT: f64 = 2e6;
/// How many sides of a wall are looked at together.
const TOGETHER: usize = 24;

/// A place on a wall's edge.
#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
pub struct Point {
    at: IVec2,
    /// Metres above the sea of the water before it, or of the bed at its foot; and from there up to the land behind it.
    pub level: f32,
    pub high: f32,
    /// Metres up to which the land behind the edge is put right, and what is before it.
    pub land: f32,
    pub water: f32,
}
impl Point {
    /// On Mercator's square.
    pub fn at(&self) -> DVec2 {
        mercator(self.at.as_dvec2() / UNIT)
    }
}
/// The land is on its right.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Wall {
    pub points: Vec<Point>,
    /// No water lies before it.
    pub is_dry: bool,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Shores {
    /// In pieces, each of which goes on where the one before it ends if that is the same wall's.
    pub walls: Vec<Wall>,
}
impl Shores {
    /// Adds those of a file. - Returns: nothing for anything that is not such a file, or is damaged
    pub fn read(&mut self, file: &[u8], is_dry: bool) -> Option<()> {
        let raw = unpack(file, b"SNSH", VERSION, 32 << 20)?;
        let (n, mut c) = Columns::new(&raw, 2);
        // (each number is a byte at least: what is reserved for them is no more than a few times the file)
        if c.broken || n[0] > raw.len() / 13 || n[1] > raw.len() / 6 {
            return None;
        }
        c.next();
        let long: Vec<usize> = (0..n[0]).map(|_| c.number() as usize >> 1).collect();
        // (a damaged file may well unpack: what no quay can have is not calculated with)
        let mut column = |low: i64, high: i64| {
            c.next();
            let mut v = 0;
            let mut one = || {
                v += c.signed();
                (low..=high).contains(&v).then_some(v)
            };
            (0..n[1]).map(|_| one()).collect::<Option<Vec<_>>>()
        };
        let (x, y) = (column(11_500_000, 21_500_000)?, column(91_000_000, 96_000_000)?);
        let (level, up) = (column(2000, 94_000)?, column(4, 600)?);
        let (behind, before) = (column(1, 12)?, column(1, 16)?);
        if !c.is_done() || long.iter().sum::<usize>() != n[1] || long.iter().any(|l| *l < 2) {
            return None;
        }
        let point = |i: usize| Point {
            at: IVec2::new(x[i] as i32, y[i] as i32),
            level: level[i] as f32 / 20.,
            high: up[i] as f32 / 20.,
            land: behind[i] as f32 / 2.,
            water: before[i] as f32 / 2.,
        };
        let mut from = 0;
        for l in long {
            let last = from + l - 1;
            for a in (from..last).step_by(TOGETHER) {
                let points = (a..=(a + TOGETHER).min(last)).map(point).collect();
                self.walls.push(Wall { points, is_dry });
            }
            from += l;
        }
        Some(())
    }
    /// Those that come so near to a place of Mercator's square.
    pub fn round(&self, at: DVec2, metres: f64) -> Self {
        let mut near = Rect::NONE;
        near.add(at);
        let near = near.wider(metres * crate::metre(at.y));
        // (in degrees, for the many that are far away)
        let (a, b) = (degrees(near.low) * UNIT, degrees(near.high) * UNIT);
        let comes = |w: &&Wall| {
            let x = |p: &Point| f64::from(p.at.x);
            let y = |p: &Point| f64::from(p.at.y);
            let is = |f: &dyn Fn(&Point) -> bool| w.points.iter().any(f);
            is(&|p| x(p) >= a.x) && is(&|p| x(p) <= b.x) && is(&|p| y(p) >= b.y) && is(&|p| y(p) <= a.y)
        };
        Self { walls: self.walls.iter().filter(comes).cloned().collect() }
    }
}
