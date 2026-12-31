//! What stands on the map besides plain houses: swisstopo's trees, the landmarks made by hand, and the cableways. Their files
//! are read here and made into what can be drawn; what of it is drawn, and how, is in crates/map.
pub mod cable;
pub mod landmark;
pub mod tree;
pub mod tree_shape;

use glam::DVec2;
use kante_house::geo::{mercator_y, CIRCUMFERENCE};

/// Web mercator, 0…1 to the east and to the south, of a longitude and latitude in degrees.
pub fn mercator([lon, lat]: [f64; 2]) -> DVec2 {
    DVec2::new((lon + 180.) / 360., mercator_y(lat.to_radians()))
}
/// How much of that a metre is, so far south.
pub fn metre(y: f64) -> f64 {
    let lat = (std::f64::consts::PI * (1. - 2. * y)).sinh().atan();
    1. / (CIRCUMFERENCE * lat.cos())
}
/// The point of a line that is nearest to a place.
fn nearest(p: DVec2, [a, b]: [DVec2; 2]) -> DVec2 {
    let d = b - a;
    a + d * ((p - a).dot(d) / d.length_squared().max(1e-9)).clamp(0., 1.)
}
/// The first bytes of what is packed with xz.
fn xz(packed: &[u8], count: usize) -> Option<Vec<u8>> {
    let mut out = vec![0; count];
    std::io::Read::read_exact(&mut lzma_rust2::XzReader::new(packed, true), &mut out).ok()?;
    Some(out)
}
