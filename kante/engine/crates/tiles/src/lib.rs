//! The app's data that grows with the covered area, as static tiles (kante/docs/ARCHITECTURE.md, "kante-tiles").
//!
//! `kante build` writes each kind of tile (today: `platforms`) into one **store** file in `data/built`, and the
//! engine serves its tiles as files at `/tiles/<kind>/<hash>/<z>/<x>/<y>.<format>` (`kante-server`'s `tiles.rs`),
//! listing the set in `Meta.tiles`. The app then fetches what its screen shows, so its first load and memory do not
//! grow with the number of countries.
//!
//! - [`tile_of`], [`tile_box`]: the web map's grid (Web Mercator, as the base map's tiles), computed the way the app
//!   computes it (`src/platform-tiles.ts`, `tileOf`): the same operations in the same order on the same numbers
//!   (positions in degrees × 10⁷), so that a station is filed under the tile the app asks for.
//! - [`Writer`], [`Store`]: one file per set with an index read in place (mapped, never copied to the heap), the
//!   tiles written one after the other as they are made (the build holds one tile at a time), each kept as it is
//!   and compressed twice (gzip, brotli) so that the engine compresses nothing per request.
//! - [`platforms`]: the `platforms` set (format `pf1`) from the timetable's own stations and boarding points.
//!
//! A set's **hash** names its content: its version tag, the first 16 hex digits of the engine's 128-bit content hash
//! ([`kante_core::hash::Hasher128`]) over its non-empty tiles in grid order (x, then y), each as `z`, `x`, `y`, its
//! length and its bytes. The same stops give the same bytes and so the same path on every build and machine.

pub mod platforms;
mod store;

pub use store::{Store, StoreHead, Tile, Writer};

use std::f64::consts::PI;

/// The latitude the web map's grid stops at (as the app's `tileOf` clamps).
const MAX_LAT: f64 = 85.05112878;

/// The tile `(x, y)` of the web map's grid at zoom `z` that holds a position given in degrees × 10⁷: the app's
/// `tileOf([lon, lat], z)` of the same position (`src/platform-tiles.ts`), operation for operation.
pub fn tile_of(lat_e7: i32, lon_e7: i32, z: u8) -> (u32, u32) {
    let n = (1u64 << z) as f64;
    let lng = lon_e7 as f64 / 1e7;
    let lat = lat_e7 as f64 / 1e7;
    let clamp_lat = (-MAX_LAT).max(MAX_LAT.min(lat));
    let rad = (clamp_lat * PI) / 180.0;
    let x = (((lng + 180.0) / 360.0) * n).floor();
    let y = (((1.0 - (rad.tan() + 1.0 / rad.cos()).ln() / PI) / 2.0) * n).floor();
    let last = n - 1.0;
    (x.clamp(0.0, last) as u32, y.clamp(0.0, last) as u32)
}

/// The box of tile `(x, y)` at zoom `z`: west, south, east, north in degrees (the app's `tileBox`).
pub fn tile_box(z: u8, x: u32, y: u32) -> [f64; 4] {
    let n = (1u64 << z) as f64;
    let lat = |row: f64| (PI * (1.0 - (2.0 * row) / n)).sinh().atan() * 180.0 / PI;
    [(x as f64 / n) * 360.0 - 180.0, lat(y as f64 + 1.0), ((x as f64 + 1.0) / n) * 360.0 - 180.0, lat(y as f64)]
}

/// Whether `(x, y)` is a tile of the grid at zoom `z`.
pub fn in_grid(z: u8, x: u64, y: u64) -> bool {
    z <= 30 && x < (1u64 << z) && y < (1u64 << z)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn e7(d: f64) -> i32 {
        (d * 1e7).round() as i32
    }

    #[test]
    fn tiles_of_known_places() {
        // Zürich HB and Bern at zoom 12 (as any web map's tile grid has them)
        assert_eq!(tile_of(e7(47.378177), e7(8.540192), 12), (2145, 1434));
        assert_eq!(tile_of(e7(46.948832), e7(7.439131), 12), (2132, 1441));
        // the corners of the grid
        assert_eq!(tile_of(e7(89.0), e7(-180.0), 12), (0, 0));
        assert_eq!(tile_of(e7(-89.0), e7(179.9999999), 12), (4095, 4095));
        assert_eq!(tile_of(0, 0, 0), (0, 0));
    }

    #[test]
    fn a_tile_holds_what_is_inside_its_box() {
        for (x, y) in [(2145u32, 1434u32), (2132, 1441), (2200, 1343)] {
            let [w, s, e, n] = tile_box(12, x, y);
            assert!(w < e && s < n);
            // a little inside each corner: this tile; a little outside: the neighbour
            assert_eq!(tile_of(e7(n - 1e-6), e7(w + 1e-6), 12), (x, y));
            assert_eq!(tile_of(e7(s + 1e-6), e7(e - 1e-6), 12), (x, y));
            assert_eq!(tile_of(e7(s - 1e-6), e7(e + 1e-6), 12), (x + 1, y + 1));
        }
        // a meridian that is a tile edge in degrees × 10⁷: 8.4375° is x = 2144 exactly at zoom 12
        assert_eq!(tile_of(e7(47.0), 84_375_000, 12).0, 2144);
        assert_eq!(tile_of(e7(47.0), 84_374_999, 12).0, 2143);
    }

    #[test]
    fn the_grid_has_its_bounds() {
        assert!(in_grid(12, 4095, 0));
        assert!(!in_grid(12, 4096, 0));
        assert!(!in_grid(12, 0, 4096));
        assert!(!in_grid(31, 0, 0));
    }
}
