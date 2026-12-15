//! Layered terrain models: first active layer covering a point with a finite height answers.

use crate::dem::Terrain;
use kante_core::geo::BBox;
use kante_core::LatLon;
use rayon::prelude::*;

#[derive(Clone, Debug)]
pub enum Area {
    Everywhere,
    BBox(BBox),
    /// Swiss LV95 (east, north) min..=max.
    Lv95([f64; 2], [f64; 2]),
}

impl Area {
    pub fn may_hold(&self, b: &BBox) -> bool { !matches!(self, Area::BBox(a) if !a.intersects(b)) }

    #[inline]
    pub fn contains(&self, p: &LatLon) -> bool {
        match self {
            Area::Everywhere => true,
            Area::BBox(b) => b.contains(p),
            Area::Lv95(lo, hi) => { let (e, n) = crate::dem::wgs84_to_lv95(p); (lo[0]..=hi[0]).contains(&e) && (lo[1]..=hi[1]).contains(&n) }
        }
    }
}

#[derive(Clone)]
pub struct Layer<'a> { pub area: Area, pub terrain: &'a dyn Terrain, pub off: bool }

pub struct Layered<'a> { pub layers: Vec<Layer<'a>> }

impl Terrain for Layered<'_> {
    fn heights(&self, pts: &[LatLon]) -> Vec<f32> {
        let (mut out, mut open) = (vec![f32::NAN; pts.len()], (0..pts.len() as u32).collect::<Vec<_>>());
        for l in &self.layers {
            if open.is_empty() { break; }
            if l.off { continue; }
            let mine: Vec<u32> = open.par_iter().copied().filter(|&i| l.area.contains(&pts[i as usize])).collect();
            if mine.is_empty() { continue; }
            let q: Vec<LatLon> = mine.iter().map(|&i| pts[i as usize]).collect();
            for (&i, h) in mine.iter().zip(l.terrain.heights(&q)) { out[i as usize] = h; }
            open.retain(|&i| !out[i as usize].is_finite());
        }
        out
    }

    fn release(&self) { for l in &self.layers { l.terrain.release(); } }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Const(f32, BBox);
    impl Terrain for Const {
        fn heights(&self, pts: &[LatLon]) -> Vec<f32> { pts.iter().map(|p| if self.1.contains(p) { self.0 } else { f32::NAN }).collect() }
    }

    #[test]
    fn the_first_layer_with_a_height_answers() {
        let ch = Const(500.0, BBox::from_deg(46.0, 6.0, 47.8, 10.5));
        let world = Const(100.0, BBox::from_deg(40.0, 0.0, 60.0, 20.0));
        let pts = [LatLon::from_deg(47.0, 8.0), LatLon::from_deg(47.9, 9.0), LatLon::from_deg(52.0, 13.0), LatLon::from_deg(65.0, 13.0)];
        let mut l = Layered { layers: vec![Layer { area: Area::BBox(BBox::from_deg(45.5, 5.5, 48.0, 11.0)), terrain: &ch, off: false }, Layer { area: Area::Everywhere, terrain: &world, off: false }] };
        let h = l.heights(&pts);
        assert!(h[..3] == [500.0, 100.0, 100.0] && h[3].is_nan());
        l.layers[0].off = true;
        assert_eq!(&l.heights(&pts)[..3], &[100.0, 100.0, 100.0]);
    }
}
