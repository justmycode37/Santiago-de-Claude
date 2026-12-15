//! Static map tile stores (`KTILES`) and Web Mercator tile math matching `src/platform-source.ts`.

pub mod platforms;
mod store;

pub use store::{Store, StoreHead, Tile, Writer};

use std::f64::consts::PI;

const MAX_LAT: f64 = 85.05112878;

/// Tile `(x, y)` at zoom `z` for degrees × 10⁷; matches `tileOf` in `src/platform-source.ts` operation-for-operation.
pub fn tile_of(lat_e7: i32, lon_e7: i32, z: u8) -> (u32, u32) {
    let n = (1u64 << z) as f64;
    let (lng, lat) = (lon_e7 as f64 / 1e7, lat_e7 as f64 / 1e7);
    let rad = ((-MAX_LAT).max(MAX_LAT.min(lat)) * PI) / 180.0;
    let x = (((lng + 180.0) / 360.0) * n).floor();
    let y = (((1.0 - (rad.tan() + 1.0 / rad.cos()).ln() / PI) / 2.0) * n).floor();
    let last = n - 1.0;
    (x.clamp(0.0, last) as u32, y.clamp(0.0, last) as u32)
}

/// `[west, south, east, north]` in degrees for tile `(z, x, y)`.
pub fn tile_box(z: u8, x: u32, y: u32) -> [f64; 4] {
    let n = (1u64 << z) as f64;
    let lat = |row: f64| (PI * (1.0 - (2.0 * row) / n)).sinh().atan() * 180.0 / PI;
    [(x as f64 / n) * 360.0 - 180.0, lat(y as f64 + 1.0), ((x as f64 + 1.0) / n) * 360.0 - 180.0, lat(y as f64)]
}

pub fn in_grid(z: u8, x: u64, y: u64) -> bool {
    z <= 30 && x < (1u64 << z) && y < (1u64 << z)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn e7(d: f64) -> i32 { (d * 1e7).round() as i32 }

    #[test]
    fn grid_and_boxes() {
        assert_eq!(tile_of(e7(47.378177), e7(8.540192), 12), (2145, 1434));
        assert_eq!(tile_of(e7(46.948832), e7(7.439131), 12), (2132, 1441));
        assert_eq!(tile_of(e7(89.0), e7(-180.0), 12), (0, 0));
        assert_eq!(tile_of(e7(-89.0), e7(179.9999999), 12), (4095, 4095));
        assert_eq!(tile_of(0, 0, 0), (0, 0));
        for (x, y) in [(2145u32, 1434u32), (2132, 1441), (2200, 1343)] {
            let [w, s, e, n] = tile_box(12, x, y);
            assert!(w < e && s < n);
            assert_eq!(tile_of(e7(n - 1e-6), e7(w + 1e-6), 12), (x, y));
            assert_eq!(tile_of(e7(s + 1e-6), e7(e - 1e-6), 12), (x, y));
            assert_eq!(tile_of(e7(s - 1e-6), e7(e + 1e-6), 12), (x + 1, y + 1));
        }
        assert_eq!((tile_of(e7(47.0), 84_375_000, 12).0, tile_of(e7(47.0), 84_374_999, 12).0), (2144, 2143));
        assert!(in_grid(12, 4095, 0) && !in_grid(12, 4096, 0) && !in_grid(12, 0, 4096) && !in_grid(31, 0, 0));
    }
}
