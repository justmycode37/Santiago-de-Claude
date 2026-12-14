//! Several terrain models, each for its own part of the map: a point is asked of the first model whose area holds
//! it, and of the next whose area holds it where that one has no height there (the Swiss model ends somewhere beyond
//! the border; the world's tiles go on). A model that failed (its tiles could not be read, or most of the heights the
//! walks need are missing) is skipped: its points are asked of the next. Where no model answers, the map is timed
//! flat, and a region most of whose nodes have no height is timed flat as a whole and says so ([`crate::step`]);
//! no region is switched off by another's model.

use crate::dem::Terrain;
use kante_core::geo::BBox;
use kante_core::LatLon;
use rayon::prelude::*;

/// Where a model is asked.
#[derive(Clone, Debug)]
pub enum Area {
    Everywhere,
    BBox(BBox),
    /// Swiss LV95 (east, north) from (min) to (max).
    Lv95([f64; 2], [f64; 2]),
}

impl Area {
    /// Whether some point in `b` may be in it.
    pub fn may_hold(&self, b: &BBox) -> bool {
        match self {
            Area::BBox(a) => a.intersects(b),
            Area::Everywhere | Area::Lv95(..) => true,
        }
    }

    #[inline]
    pub fn contains(&self, p: &LatLon) -> bool {
        match self {
            Area::Everywhere => true,
            Area::BBox(b) => b.contains(p),
            Area::Lv95(lo, hi) => {
                let (e, n) = crate::dem::wgs84_to_lv95(p);
                (lo[0]..=hi[0]).contains(&e) && (lo[1]..=hi[1]).contains(&n)
            }
        }
    }
}

pub struct Layer<'a> {
    pub area: Area,
    pub terrain: &'a dyn Terrain,
    /// Failed: skipped.
    pub off: bool,
}

pub struct Layered<'a> {
    pub layers: Vec<Layer<'a>>,
}

impl Layered<'_> {
    /// The layer whose area holds `p` first.
    pub fn first(&self, p: &LatLon) -> Option<usize> {
        self.layers.iter().position(|l| l.area.contains(p))
    }
}

impl Terrain for Layered<'_> {
    fn heights(&self, pts: &[LatLon]) -> Vec<f32> {
        let mut out = vec![f32::NAN; pts.len()];
        // the points still to answer, and from which layer on
        let mut open: Vec<u32> = (0..pts.len() as u32).collect();
        for l in &self.layers {
            if open.is_empty() {
                break;
            }
            if l.off {
                continue;
            }
            let mine: Vec<u32> = open.par_iter().copied().filter(|&i| l.area.contains(&pts[i as usize])).collect();
            if mine.is_empty() {
                continue;
            }
            let q: Vec<LatLon> = mine.iter().map(|&i| pts[i as usize]).collect();
            let hs = l.terrain.heights(&q);
            drop(q);
            for (&i, h) in mine.iter().zip(hs) {
                out[i as usize] = h;
            }
            open.retain(|&i| !out[i as usize].is_finite());
        }
        out
    }

    fn release(&self) {
        for l in &self.layers {
            l.terrain.release();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Const(f32, BBox);
    impl Terrain for Const {
        fn heights(&self, pts: &[LatLon]) -> Vec<f32> {
            pts.iter().map(|p| if self.1.contains(p) { self.0 } else { f32::NAN }).collect()
        }
    }

    #[test]
    fn the_first_layer_with_a_height_answers() {
        let ch = Const(500.0, BBox::from_deg(46.0, 6.0, 47.8, 10.5));
        let world = Const(100.0, BBox::from_deg(40.0, 0.0, 60.0, 20.0));
        let pts = [LatLon::from_deg(47.0, 8.0), LatLon::from_deg(47.9, 9.0), LatLon::from_deg(52.0, 13.0), LatLon::from_deg(65.0, 13.0)];
        let mut l = Layered {
            layers: vec![
                Layer { area: Area::BBox(BBox::from_deg(45.5, 5.5, 48.0, 11.0)), terrain: &ch, off: false },
                Layer { area: Area::Everywhere, terrain: &world, off: false },
            ],
        };
        // in the Swiss model's area and with its height; in its area without; outside; outside everything
        let h = l.heights(&pts);
        assert_eq!(&h[..3], &[500.0, 100.0, 100.0]);
        assert!(h[3].is_nan());
        // the Swiss model failed: the next answers
        l.layers[0].off = true;
        assert_eq!(&l.heights(&pts)[..3], &[100.0, 100.0, 100.0]);
    }
}
