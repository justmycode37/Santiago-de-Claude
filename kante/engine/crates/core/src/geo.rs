//! Coordinates and cheap planar geometry.
//!
//! Coordinates are stored as fixed-point WGS84 (degrees × 1e7, like OSM), which
//! keeps centimetre precision — the product is about telling bay A from bay B
//! six metres away, so `f32` degrees are not good enough.
//!
//! The shared geometry of every crate lives here: [`LatLon`] and [`BBox`], the
//! national frame ([`LatLon::xy`]), a [`LocalFrame`] around a point, flat
//! geometry in metres ([`planar`]), lines of [`LatLon`] measured along their
//! length ([`polyline`]) and items in square cells ([`grid`]). One Earth
//! throughout: [`M_PER_DEG_LAT`] metres a degree of latitude.

pub mod grid;
pub mod planar;
pub mod polyline;

pub use grid::CellGrid;

use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[repr(C)]
pub struct LatLon {
    /// degrees × 1e7
    pub lat: i32,
    /// degrees × 1e7
    pub lon: i32,
}

/// Metres per degree of latitude.
pub const M_PER_DEG_LAT: f64 = 111_132.0;
/// Reference latitude of the national planar projection used by [`LatLon::xy`].
pub const REF_LAT: f64 = 46.8;
pub const REF_LON: f64 = 8.2;

impl LatLon {
    pub const NONE: LatLon = LatLon { lat: i32::MIN, lon: i32::MIN };

    #[inline]
    pub fn from_deg(lat: f64, lon: f64) -> Self {
        LatLon { lat: (lat * 1e7).round() as i32, lon: (lon * 1e7).round() as i32 }
    }
    #[inline]
    pub fn is_none(&self) -> bool {
        self.lat == i32::MIN
    }
    #[inline]
    pub fn lat_deg(&self) -> f64 {
        self.lat as f64 * 1e-7
    }
    #[inline]
    pub fn lon_deg(&self) -> f64 {
        self.lon as f64 * 1e-7
    }

    /// Distance in metres (equirectangular; error < 0.1 % below 50 km).
    #[inline]
    pub fn dist_m(&self, o: &LatLon) -> f32 {
        let mid = ((self.lat as f64 + o.lat as f64) * 0.5e-7).to_radians();
        let dy = (self.lat as f64 - o.lat as f64) * 1e-7 * M_PER_DEG_LAT;
        let dx = (self.lon as f64 - o.lon as f64) * 1e-7 * M_PER_DEG_LAT * mid.cos();
        (dx * dx + dy * dy).sqrt() as f32
    }

    /// Initial bearing towards `o` in degrees, 0 = north, clockwise, 0..360.
    #[inline]
    pub fn bearing_deg(&self, o: &LatLon) -> f32 {
        let mid = ((self.lat as f64 + o.lat as f64) * 0.5e-7).to_radians();
        let dy = (o.lat as f64 - self.lat as f64) * 1e-7;
        let dx = (o.lon as f64 - self.lon as f64) * 1e-7 * mid.cos();
        let b = dx.atan2(dy).to_degrees();
        (if b < 0.0 { b + 360.0 } else { b }) as f32
    }

    /// Planar metres in the legacy Swiss national frame (x east, y north) relative
    /// to `(REF_LAT, REF_LON)` (46.8°N, 8.2°E).
    ///
    /// East–west scale error is below 2 % inside Switzerland, but reaches 17–19 %
    /// at 54–55°N (Hamburg/Flensburg). Keep only for Swiss-specific code that must
    /// match legacy constants; new or DACH-wide code should use [`LocalFrame`] for
    /// local metres (distances, projections, tolerances) and [`conformal`] for
    /// wide-area spatial grids.
    #[inline]
    pub fn xy(&self) -> (f32, f32) {
        let x = (self.lon_deg() - REF_LON) * M_PER_DEG_LAT * REF_LAT.to_radians().cos();
        let y = (self.lat_deg() - REF_LAT) * M_PER_DEG_LAT;
        (x as f32, y as f32)
    }

    /// Inverse of [`LatLon::xy`].
    #[inline]
    pub fn from_xy(x: f32, y: f32) -> LatLon {
        let lat = y as f64 / M_PER_DEG_LAT + REF_LAT;
        let lon = x as f64 / (M_PER_DEG_LAT * REF_LAT.to_radians().cos()) + REF_LON;
        LatLon::from_deg(lat, lon)
    }

    /// Linear interpolation, `t` in 0..=1.
    #[inline]
    pub fn lerp(&self, o: &LatLon, t: f32) -> LatLon {
        LatLon {
            lat: self.lat + ((o.lat - self.lat) as f64 * t as f64).round() as i32,
            lon: self.lon + ((o.lon - self.lon) as f64 * t as f64).round() as i32,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[repr(C)]
pub struct BBox {
    pub min: LatLon,
    pub max: LatLon,
}

impl BBox {
    pub fn empty() -> Self {
        BBox { min: LatLon { lat: i32::MAX, lon: i32::MAX }, max: LatLon { lat: i32::MIN, lon: i32::MIN } }
    }
    pub fn from_deg(min_lat: f64, min_lon: f64, max_lat: f64, max_lon: f64) -> Self {
        BBox { min: LatLon::from_deg(min_lat, min_lon), max: LatLon::from_deg(max_lat, max_lon) }
    }
    pub fn around(c: LatLon, radius_m: f32) -> Self {
        let dlat = (radius_m as f64 / M_PER_DEG_LAT * 1e7) as i32;
        let dlon = (radius_m as f64 / (M_PER_DEG_LAT * c.lat_deg().to_radians().cos()) * 1e7) as i32;
        // Saturating: a caller may pass any coordinate (a hostile request), and near a pole dlon is i32::MAX.
        BBox {
            min: LatLon { lat: c.lat.saturating_sub(dlat), lon: c.lon.saturating_sub(dlon) },
            max: LatLon { lat: c.lat.saturating_add(dlat), lon: c.lon.saturating_add(dlon) },
        }
    }
    #[inline]
    pub fn contains(&self, p: &LatLon) -> bool {
        p.lat >= self.min.lat && p.lat <= self.max.lat && p.lon >= self.min.lon && p.lon <= self.max.lon
    }
    #[inline]
    pub fn intersects(&self, o: &BBox) -> bool {
        self.min.lat <= o.max.lat && self.max.lat >= o.min.lat && self.min.lon <= o.max.lon && self.max.lon >= o.min.lon
    }
    pub fn extend(&mut self, p: &LatLon) {
        self.min.lat = self.min.lat.min(p.lat);
        self.min.lon = self.min.lon.min(p.lon);
        self.max.lat = self.max.lat.max(p.lat);
        self.max.lon = self.max.lon.max(p.lon);
    }
}

/// Planar metres around an origin: x east, y north, a degree of longitude as
/// long as at the origin's latitude. Exact enough over a few kilometres, and
/// on the scale of [`LatLon::dist_m`] (unlike the national [`LatLon::xy`],
/// which is up to 2 % off east–west away from its reference latitude).
#[derive(Clone, Copy, Debug)]
pub struct LocalFrame {
    pub origin: LatLon,
    /// Metres per unit (1e-7°) of longitude.
    pub kx: f64,
    /// Metres per unit (1e-7°) of latitude.
    pub ky: f64,
}

impl LocalFrame {
    #[inline]
    pub fn new(origin: LatLon) -> Self {
        LocalFrame { origin, kx: origin.lat_deg().to_radians().cos() * M_PER_DEG_LAT * 1e-7, ky: M_PER_DEG_LAT * 1e-7 }
    }
    /// The frame around a point given in degrees.
    pub fn at_deg(lat: f64, lon: f64) -> Self {
        Self::new(LatLon::from_deg(lat, lon))
    }
    /// The Swiss national frame at (`REF_LAT`, `REF_LON`): same scale and origin as [`LatLon::xy`].
    pub fn swiss() -> Self {
        Self::at_deg(REF_LAT, REF_LON)
    }
    /// A local frame centred on the midpoint of `b`.
    pub fn for_bbox(b: &BBox) -> Self {
        let lat = ((b.min.lat as i64 + b.max.lat as i64) / 2) as i32;
        let lon = ((b.min.lon as i64 + b.max.lon as i64) / 2) as i32;
        Self::new(LatLon { lat, lon })
    }
    /// `p` in metres east and north of the origin.
    #[inline]
    pub fn xy(&self, p: LatLon) -> (f64, f64) {
        ((p.lon as i64 - self.origin.lon as i64) as f64 * self.kx, (p.lat as i64 - self.origin.lat as i64) as f64 * self.ky)
    }
    /// [`LocalFrame::xy`] in `f32` throughout (for the hot loops that work in `f32`).
    #[inline]
    pub fn xy32(&self, p: LatLon) -> (f32, f32) {
        ((p.lon as i64 - self.origin.lon as i64) as f32 * self.kx as f32, (p.lat as i64 - self.origin.lat as i64) as f32 * self.ky as f32)
    }
    /// The point `x` metres east and `y` north of the origin (the inverse of [`LocalFrame::xy`]).
    #[inline]
    pub fn ll(&self, (x, y): (f64, f64)) -> LatLon {
        LatLon { lat: (self.origin.lat as i64 + (y / self.ky).round() as i64) as i32, lon: (self.origin.lon as i64 + (x / self.kx).round() as i64) as i32 }
    }
    /// [`LocalFrame::ll`] in `f32` throughout.
    #[inline]
    pub fn ll32(&self, (x, y): (f32, f32)) -> LatLon {
        LatLon { lat: (self.origin.lat as i64 + (y / self.ky as f32).round() as i64) as i32, lon: (self.origin.lon as i64 + (x / self.kx as f32).round() as i64) as i32 }
    }
}

/// Is p inside the ring (even–odd), tested in degrees: for a test that needs no metres.
pub fn in_ring_deg(p: LatLon, ring: &[LatLon]) -> bool {
    planar::in_ring_by((p.lon as f64, p.lat as f64), ring.len(), |i| (ring[i].lon as f64, ring[i].lat as f64))
}

/// Is p inside the rings taken together (even–odd: an outline and its holes), tested in degrees.
pub fn in_rings_deg<R: AsRef<[LatLon]>>(p: LatLon, rings: &[R]) -> bool {
    rings.iter().fold(false, |inside, r| inside != in_ring_deg(p, r.as_ref()))
}

/// Project `p` onto segment `a`–`b` in planar metres. Returns (fraction 0..=1
/// along a→b, distance in metres from `p` to the projected point).
pub fn project_on_segment(p: &LatLon, a: &LatLon, b: &LatLon) -> (f32, f32) {
    let f = LocalFrame::new(*p);
    let (t, _, d) = planar::project((0.0, 0.0), f.xy(*a), f.xy(*b));
    (t as f32, d as f32)
}

/// Eight-way compass word for a bearing in degrees.
pub fn compass8(bearing: f32) -> &'static str {
    const N: [&str; 8] = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"];
    N[(((bearing.rem_euclid(360.0)) + 22.5) / 45.0) as usize % 8]
}

/// Conformal (spherical Mercator) planar coordinates scaled to true metres at
/// [`REF_LAT`], with origin at (`REF_LAT`, `REF_LON`).
///
/// Unlike [`LatLon::xy`] (which stretches east–west by 17–19 % at 54–55°N),
/// east–west and north–south scale identically everywhere by
/// `scale_at(lat) = cos(REF_LAT) / cos(lat)`: square grid cells are true squares
/// on the ground with 0° angular distortion (1 conformal unit = 1.000 m at
/// 46.8°N, 0.869 m at 53.5°N Hamburg, 0.838 m at 55.0°N Flensburg).
///
/// Use this for wide-area spatial grids (with [`radius_bound`] / [`scale_bound`]
/// for exact pruning), and [`LocalFrame`] for local metric geometry.
pub mod conformal {
    use super::{LatLon, M_PER_DEG_LAT, REF_LON};
    use std::f64::consts::{FRAC_PI_2, FRAC_PI_4, PI};

    /// Mean Earth radius matching [`M_PER_DEG_LAT`].
    pub const EARTH_R: f64 = M_PER_DEG_LAT * 180.0 / PI;
    /// `cos(REF_LAT.to_radians())`.
    const REF_COS: f64 = 0.684_547_105_928_688_7;
    /// `ln(tan(PI/4 + REF_LAT.to_radians() / 2))`.
    const REF_MERC: f64 = 0.926_522_880_219_896;
    /// Conformal units per radian (`EARTH_R * REF_COS`).
    const R_SCALED: f64 = EARTH_R * REF_COS;
    /// Maximum absolute latitude clamped in Mercator projection.
    const MAX_LAT: f64 = 85.0;
    /// Small safety factor for floating-point rounding in radius bounds.
    const BOUND_EPS: f64 = 1.001;

    /// Conformal (x east, y north) in metres at [`REF_LAT`], relative to (`REF_LAT`, `REF_LON`).
    #[inline]
    pub fn xy(p: LatLon) -> (f64, f64) {
        let x = (p.lon_deg() - REF_LON) * (M_PER_DEG_LAT * REF_COS);
        let lat_rad = p.lat_deg().clamp(-MAX_LAT, MAX_LAT).to_radians();
        let y = R_SCALED * ((FRAC_PI_4 + 0.5 * lat_rad).tan().ln() - REF_MERC);
        (x, y)
    }

    /// Inverse of [`xy`].
    #[inline]
    pub fn ll(x: f64, y: f64) -> LatLon {
        let lon = x / (M_PER_DEG_LAT * REF_COS) + REF_LON;
        let lat_rad = 2.0 * (y / R_SCALED + REF_MERC).exp().atan() - FRAC_PI_2;
        LatLon::from_deg(lat_rad.to_degrees(), lon)
    }

    /// Conformal units per true metre at `lat_deg`: `cos(REF_LAT) / cos(lat_deg)`.
    #[inline]
    pub fn scale_at(lat_deg: f64) -> f64 {
        REF_COS / lat_deg.clamp(-MAX_LAT, MAX_LAT).to_radians().cos()
    }

    /// True metres per conformal unit at `lat_deg`: `cos(lat_deg) / cos(REF_LAT)`.
    #[inline]
    pub fn inv_scale_at(lat_deg: f64) -> f64 {
        lat_deg.clamp(-MAX_LAT, MAX_LAT).to_radians().cos() / REF_COS
    }

    /// Upper bound on the conformal-to-true scale factor across a disc of radius
    /// `max_radius_m` metres around `p`. Multiplying any true distance `d <= max_radius_m`
    /// by this factor gives a guaranteed upper bound on the conformal distance between
    /// `p` and any point at true distance `d` (under both [`super::LocalFrame::new`] and
    /// [`LatLon::dist_m`]).
    #[inline]
    pub fn scale_bound(p: LatLon, max_radius_m: f64) -> f64 {
        let dlat = max_radius_m.max(0.0) / M_PER_DEG_LAT;
        let max_abs_lat = (p.lat_deg().abs() + dlat).min(MAX_LAT);
        scale_at(max_abs_lat) * BOUND_EPS
    }

    /// Upper bound in conformal units on the conformal distance from `p` to any
    /// point within `radius_m` true metres of `p`.
    #[inline]
    pub fn radius_bound(p: LatLon, radius_m: f64) -> f64 {
        radius_m.max(0.0) * scale_bound(p, radius_m)
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        use crate::geo::{LocalFrame, REF_LAT};

        #[test]
        fn constants_are_exact() {
            let r = REF_LAT.to_radians();
            assert!((REF_COS - r.cos()).abs() < 1e-15, "REF_COS mismatch: {}", r.cos());
            let m = (FRAC_PI_4 + 0.5 * r).tan().ln();
            assert!((REF_MERC - m).abs() < 1e-15, "REF_MERC mismatch: {m}");
        }

        #[test]
        fn roundtrip_and_conformality_across_dach() {
            for (name, lat, lon) in [
                ("Milan", 45.4642, 9.1900),
                ("Bern", 46.9480, 7.4474),
                ("Ref", REF_LAT, REF_LON),
                ("Munich", 48.1351, 11.5820),
                ("Berlin", 52.5200, 13.4050),
                ("Bremen", 53.0793, 8.8017),
                ("Hamburg", 53.5511, 9.9937),
                ("Flensburg", 54.7836, 9.4321),
                ("Sylt", 55.0500, 8.4100),
            ] {
                let p = LatLon::from_deg(lat, lon);
                let (x, y) = xy(p);
                let back = ll(x, y);
                assert!(p.dist_m(&back) < 0.02, "{name}: roundtrip error {}", p.dist_m(&back));

                // East-west and north-south 100 m steps must have the same conformal length.
                let f = LocalFrame::new(p);
                let pe = f.ll((100.0, 0.0));
                let pn = f.ll((0.0, 100.0));
                let (xe, ye) = xy(pe);
                let (xn, yn) = xy(pn);
                let de = (xe - x).hypot(ye - y);
                let dn = (xn - x).hypot(yn - y);
                let want = 100.0 * scale_at(lat);
                assert!((de - want).abs() / want < 1e-3, "{name} east: {de} vs {want}");
                assert!((dn - want).abs() / want < 1e-3, "{name} north: {dn} vs {want}");
                assert!((de - dn).abs() / want < 1e-3, "{name} aspect: {de} vs {dn}");
            }
        }

        #[test]
        fn radius_bound_holds_everywhere() {
            for lat in [45.0, 46.8, 50.0, 53.5, 55.5, -45.0] {
                let p = LatLon::from_deg(lat, 9.5);
                let (px, py) = xy(p);
                let f = LocalFrame::new(p);
                for &r in &[1.0, 25.0, 100.0, 500.0, 1000.0, 5000.0, 20_000.0] {
                    for deg in (0..360).step_by(15) {
                        let a = (deg as f64).to_radians();
                        let q = f.ll((r * a.cos(), r * a.sin()));
                        let (lx, ly) = f.xy(q);
                        let d_local = lx.hypot(ly);
                        let (qx, qy) = xy(q);
                        let dc = (qx - px).hypot(qy - py);
                        let b_local = radius_bound(p, d_local);
                        assert!(dc <= b_local, "lat {lat} r {r} deg {deg}: dc={dc} > b_local={b_local} (d_local={d_local})");
                        let dm = p.dist_m(&q) as f64;
                        let b_dist = radius_bound(p, dm);
                        assert!(dc <= b_dist, "dist_m bound failed at lat {lat} r {r} deg {deg}: dc={dc} > {b_dist} (dm={dm})");
                    }
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn bern_bays() {
        // Bern, Bahnhof bay A vs bay K2: about 105 m apart.
        let a = LatLon::from_deg(46.947568, 7.440602);
        let k2 = LatLon::from_deg(46.946648, 7.440871);
        let d = a.dist_m(&k2);
        assert!((d - 104.0).abs() < 3.0, "{d}");
        let (x, y) = a.xy();
        let back = LatLon::from_xy(x, y);
        assert!(a.dist_m(&back) < 0.05);
        assert_eq!(compass8(a.bearing_deg(&k2)), "S");
    }

    #[test]
    fn local_frame() {
        let f = LocalFrame::at_deg(46.948, 7.4474);
        let p = f.ll((120.0, -45.0));
        let (x, y) = f.xy(p);
        assert!((x - 120.0).abs() < 0.01 && (y + 45.0).abs() < 0.01);
        assert!((f.origin.dist_m(&p) - (120f32.hypot(45.0))).abs() < 0.05, "on the scale of dist_m");
        let w = LocalFrame::at_deg(0.0, -120.0);
        assert_eq!(w.ll(w.xy(LatLon::from_deg(0.0, 120.0))), LatLon::from_deg(0.0, 120.0), "far from the origin, in range");
        let (x32, y32) = f.xy32(p);
        assert!((x32 as f64 - x).abs() < 1e-3 && (y32 as f64 - y).abs() < 1e-3);
        let (t, d) = project_on_segment(&f.ll((50.0, 10.0)), &f.ll((0.0, 0.0)), &f.ll((100.0, 0.0)));
        assert!((t - 0.5).abs() < 1e-3 && (d - 10.0).abs() < 0.02);
        let sq = [f.ll((0.0, 0.0)), f.ll((10.0, 0.0)), f.ll((10.0, 10.0)), f.ll((0.0, 10.0))];
        let hole = [f.ll((4.0, 4.0)), f.ll((6.0, 4.0)), f.ll((6.0, 6.0)), f.ll((4.0, 6.0))];
        assert!(in_ring_deg(f.ll((2.0, 5.0)), &sq) && !in_ring_deg(f.ll((12.0, 5.0)), &sq));
        assert!(!in_rings_deg(f.ll((5.0, 5.0)), &[&sq[..], &hole[..]]) && in_rings_deg(f.ll((2.0, 5.0)), &[&sq[..], &hole[..]]));
    }
}
crate::flat_struct!(LatLon: i32, i32);
crate::flat_struct!(BBox: LatLon, LatLon);
