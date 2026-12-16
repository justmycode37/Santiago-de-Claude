//! The projections and datums the German and Austrian open data come in, to WGS84:
//!
//! - ETRS89 / UTM zones 32 and 33 (EPSG:25832, 25833): the German states' address points and terrain models. ETRS89
//!   and WGS84 differ by well under a metre in Europe (the plates' drift since 1989, some 0.8 m); taken as equal.
//! - MGI / Austria Gauss–Krüger West, Central, East (EPSG:31254, 31255, 31256): BEV's address register. MGI is on
//!   the Bessel ellipsoid; to WGS84 by EPSG's seven-parameter transformation for all of Austria (position
//!   vector, "MGI to WGS 84 (3)"; about 1 m).
//!
//! Transverse Mercator by Krüger's series in n to the third order (Karney 2011; under a millimetre within a few
//! hundred kilometres of the central meridian).

use crate::geo::LatLon;
use std::f64::consts::PI;

#[derive(Clone, Copy, Debug)]
pub struct Ellipsoid {
    pub a: f64,
    /// Flattening.
    pub f: f64,
}

pub const GRS80: Ellipsoid = Ellipsoid { a: 6_378_137.0, f: 1.0 / 298.257_222_101 };
pub const WGS84: Ellipsoid = Ellipsoid { a: 6_378_137.0, f: 1.0 / 298.257_223_563 };
pub const BESSEL: Ellipsoid = Ellipsoid { a: 6_377_397.155, f: 1.0 / 299.152_812_8 };

impl Ellipsoid {
    fn e2(&self) -> f64 {
        self.f * (2.0 - self.f)
    }

    /// Geodetic (radians, metres) → geocentric.
    pub fn to_xyz(&self, lat: f64, lon: f64, h: f64) -> [f64; 3] {
        let e2 = self.e2();
        let n = self.a / (1.0 - e2 * lat.sin().powi(2)).sqrt();
        [(n + h) * lat.cos() * lon.cos(), (n + h) * lat.cos() * lon.sin(), (n * (1.0 - e2) + h) * lat.sin()]
    }

    /// Geocentric → geodetic (radians, metres).
    pub fn from_xyz(&self, [x, y, z]: [f64; 3]) -> (f64, f64, f64) {
        let e2 = self.e2();
        let p = (x * x + y * y).sqrt();
        let lon = y.atan2(x);
        let mut lat = z.atan2(p * (1.0 - e2));
        let mut h = 0.0;
        for _ in 0..10 {
            let n = self.a / (1.0 - e2 * lat.sin().powi(2)).sqrt();
            h = p / lat.cos() - n;
            let next = z.atan2(p * (1.0 - e2 * n / (n + h)));
            let done = (next - lat).abs() < 1e-14;
            lat = next;
            if done {
                break;
            }
        }
        (lat, lon, h)
    }
}

/// A seven-parameter Helmert transformation, position-vector convention: metres, arc-seconds, parts per million.
#[derive(Clone, Copy, Debug)]
pub struct Helmert {
    pub t: [f64; 3],
    pub r_sec: [f64; 3],
    pub s_ppm: f64,
}

/// MGI → WGS84 for all of Austria: EPSG's "MGI to WGS 84 (3)", as PROJ uses it.
pub const MGI_TO_WGS84: Helmert = Helmert { t: [577.326, 90.129, 463.919], r_sec: [5.137, 1.474, 5.297], s_ppm: 2.4232 };

impl Helmert {
    pub fn apply(&self, [x, y, z]: [f64; 3]) -> [f64; 3] {
        let r = |s: f64| s / 3600.0 * PI / 180.0;
        let (rx, ry, rz) = (r(self.r_sec[0]), r(self.r_sec[1]), r(self.r_sec[2]));
        let m = 1.0 + self.s_ppm * 1e-6;
        [
            self.t[0] + m * (x - rz * y + ry * z),
            self.t[1] + m * (rz * x + y - rx * z),
            self.t[2] + m * (-ry * x + rx * y + z),
        ]
    }
}

/// A transverse Mercator projection.
#[derive(Clone, Copy, Debug)]
pub struct TransverseMercator {
    pub ell: Ellipsoid,
    /// Central meridian, degrees.
    pub lon0: f64,
    pub k0: f64,
    pub false_e: f64,
    pub false_n: f64,
}

impl TransverseMercator {
    pub const fn utm(zone: u8) -> TransverseMercator {
        TransverseMercator { ell: GRS80, lon0: zone as f64 * 6.0 - 183.0, k0: 0.9996, false_e: 500_000.0, false_n: 0.0 }
    }

    /// MGI / Austria GK West (M28), Central (M31), East (M34): EPSG:31254, 31255, 31256.
    pub const fn austria_gk(lon0: f64) -> TransverseMercator {
        TransverseMercator { ell: BESSEL, lon0, k0: 1.0, false_e: 0.0, false_n: -5_000_000.0 }
    }

    /// (easting, northing) → (latitude, longitude) in degrees.
    pub fn inverse(&self, e: f64, n: f64) -> (f64, f64) {
        let m = self.ell.f / (2.0 - self.ell.f);
        let (m2, m3) = (m * m, m * m * m);
        let a_k0 = self.ell.a / (1.0 + m) * (1.0 + m2 / 4.0 + m2 * m2 / 64.0) * self.k0;
        let beta = [m / 2.0 - 2.0 * m2 / 3.0 + 37.0 * m3 / 96.0, m2 / 48.0 + m3 / 15.0, 17.0 * m3 / 480.0];
        let delta = [2.0 * m - 2.0 * m2 / 3.0 - 2.0 * m3, 7.0 * m2 / 3.0 - 8.0 * m3 / 5.0, 56.0 * m3 / 15.0];
        let (xi, eta) = ((n - self.false_n) / a_k0, (e - self.false_e) / a_k0);
        let (mut xi1, mut eta1) = (xi, eta);
        for (j, b) in beta.iter().enumerate() {
            let k = 2.0 * (j + 1) as f64;
            xi1 -= b * (k * xi).sin() * (k * eta).cosh();
            eta1 -= b * (k * xi).cos() * (k * eta).sinh();
        }
        let chi = (xi1.sin() / eta1.cosh()).asin();
        let mut phi = chi;
        for (j, d) in delta.iter().enumerate() {
            phi += d * (2.0 * (j + 1) as f64 * chi).sin();
        }
        (phi.to_degrees(), self.lon0 + eta1.sinh().atan2(xi1.cos()).to_degrees())
    }
}

/// MGI (Bessel) latitude, longitude (degrees) → WGS84 (heights taken as 0).
pub fn mgi_to_wgs84(lat: f64, lon: f64) -> (f64, f64) {
    let (la, lo, _) = WGS84.from_xyz(MGI_TO_WGS84.apply(BESSEL.to_xyz(lat.to_radians(), lon.to_radians(), 0.0)));
    (la.to_degrees(), lo.to_degrees())
}

/// The coordinate systems the registers of Germany and Austria use.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Crs {
    /// ETRS89 / UTM zone 32 or 33 (EPSG:25832, 25833).
    EtrsUtm(u8),
    /// MGI / Austria GK West, Central, East (EPSG:31254, 31255, 31256).
    MgiGk(u32),
}

impl Crs {
    /// (easting, northing) → WGS84.
    pub fn to_wgs84(&self, e: f64, n: f64) -> LatLon {
        let (lat, lon) = match *self {
            Crs::EtrsUtm(z) => TransverseMercator::utm(z).inverse(e, n),
            Crs::MgiGk(code) => {
                let lon0 = match code {
                    31254 => 10.0 + 1.0 / 3.0,
                    31255 => 13.0 + 1.0 / 3.0,
                    _ => 16.0 + 1.0 / 3.0,
                };
                let (la, lo) = TransverseMercator::austria_gk(lon0).inverse(e, n);
                mgi_to_wgs84(la, lo)
            }
        };
        LatLon::from_deg(lat, lon)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Points of every system and their WGS84 as PROJ 9.8.1 (pyproj 3.8.0, no grids, the operation named) gives them:
    /// "MGI to WGS 84 (3)" for the MGI systems, "ETRS89 to WGS 84 (1)" (the identity) for UTM. Some are rows of the registers.
    const PROJ: [(Crs, f64, f64, f64, f64); 11] = [
        (Crs::MgiGk(31254), 50_000.0, 230_000.0, 47.206998573, 10.992984286),
        (Crs::MgiGk(31254), -70_000.0, 240_000.0, 47.295065934, 9.407537440),
        (Crs::MgiGk(31255), 10_000.0, 280_000.0, 47.658617743, 13.465709468),
        (Crs::MgiGk(31255), -40_000.0, 260_000.0, 47.477561886, 12.801922269),
        (Crs::MgiGk(31256), 14347.76, 300941.93, 47.846986583, 16.523859000),
        (Crs::MgiGk(31256), -68_000.0, 215_000.0, 47.070614160, 15.436963825),
        (Crs::MgiGk(31256), 2_000.0, 340_000.0, 48.198406948, 16.359038758),
        (Crs::EtrsUtm(32), 370279.838, 5705335.366, 51.484274860, 7.131745305),
        (Crs::EtrsUtm(32), 450_000.0, 5_400_000.0, 48.751005509, 8.319785299),
        (Crs::EtrsUtm(33), 392931.938, 5820647.869, 52.525401438, 13.421796143),
        (Crs::EtrsUtm(32), 450_000.0, 5_400_000.0, 48.751005509, 8.319785299),
    ];

    #[test]
    fn as_proj_gives_them() {
        for (crs, e, n, lat, lon) in PROJ {
            let d = crs.to_wgs84(e, n).dist_m(&LatLon::from_deg(lat, lon));
            assert!(d < 0.02, "{crs:?} {e} {n}: {d} m from PROJ's");
        }
        // EPSG Guidance Note 7-2, 2.4.3.2.2 (position vector, WGS 72 → WGS 84): worked example of the Helmert convention
        let h = Helmert { t: [0.0, 0.0, 4.5], r_sec: [0.0, 0.0, 0.554], s_ppm: 0.219 };
        let p = h.apply([3_657_660.66, 255_768.55, 5_201_382.11]);
        assert!((p[0] - 3_657_660.78).abs() < 0.01 && (p[1] - 255_778.43).abs() < 0.01 && (p[2] - 5_201_387.75).abs() < 0.01, "{p:?}");
    }
}
