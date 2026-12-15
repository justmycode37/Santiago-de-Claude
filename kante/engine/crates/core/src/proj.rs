//! The projections and datums the German and Austrian open data come in, to and from WGS84:
//!
//! - ETRS89 / UTM zones 32 and 33 (EPSG:25832, 25833): the German states' address points and terrain models. ETRS89
//!   and WGS84 differ by well under a metre in Europe (the plates' drift since 1989, some 0.8 m); taken as equal.
//! - MGI / Austria Gauss–Krüger West, Central, East (EPSG:31254, 31255, 31256): BEV's address register. MGI is on
//!   the Bessel ellipsoid; to WGS84 by EPSG's seven-parameter transformation for all of Austria (position
//!   vector, "MGI to WGS 84 (3)"; about 1 m).
//! - MGI / Austria Lambert (EPSG:31287): BEV's terrain model.
//!
//! Transverse Mercator by Krüger's series in n to the third order (Karney 2011; under a millimetre within a few
//! hundred kilometres of the central meridian), Lambert by EPSG's Guidance Note 7-2.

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

    /// The transformation back (exact to well under a millimetre for these small angles: two rounds).
    pub fn invert(&self, p: [f64; 3]) -> [f64; 3] {
        let mut q = p;
        for _ in 0..3 {
            let f = self.apply(q);
            q = [q[0] + (p[0] - f[0]), q[1] + (p[1] - f[1]), q[2] + (p[2] - f[2])];
        }
        q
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

struct Series {
    a_k0: f64,
    alpha: [f64; 3],
    beta: [f64; 3],
    delta: [f64; 3],
    n: f64,
}

impl TransverseMercator {
    pub const fn utm(zone: u8) -> TransverseMercator {
        TransverseMercator { ell: GRS80, lon0: zone as f64 * 6.0 - 183.0, k0: 0.9996, false_e: 500_000.0, false_n: 0.0 }
    }

    /// MGI / Austria GK West (M28), Central (M31), East (M34): EPSG:31254, 31255, 31256.
    pub const fn austria_gk(lon0: f64) -> TransverseMercator {
        TransverseMercator { ell: BESSEL, lon0, k0: 1.0, false_e: 0.0, false_n: -5_000_000.0 }
    }

    fn series(&self) -> Series {
        let n = self.ell.f / (2.0 - self.ell.f);
        let (n2, n3) = (n * n, n * n * n);
        let a = self.ell.a / (1.0 + n) * (1.0 + n2 / 4.0 + n2 * n2 / 64.0);
        Series {
            a_k0: a * self.k0,
            alpha: [n / 2.0 - 2.0 * n2 / 3.0 + 5.0 * n3 / 16.0, 13.0 * n2 / 48.0 - 3.0 * n3 / 5.0, 61.0 * n3 / 240.0],
            beta: [n / 2.0 - 2.0 * n2 / 3.0 + 37.0 * n3 / 96.0, n2 / 48.0 + n3 / 15.0, 17.0 * n3 / 480.0],
            delta: [2.0 * n - 2.0 * n2 / 3.0 - 2.0 * n3, 7.0 * n2 / 3.0 - 8.0 * n3 / 5.0, 56.0 * n3 / 15.0],
            n,
        }
    }

    /// (latitude, longitude) in degrees → (easting, northing).
    pub fn forward(&self, lat: f64, lon: f64) -> (f64, f64) {
        let s = self.series();
        let (phi, dl) = (lat.to_radians(), (lon - self.lon0).to_radians());
        let c = 2.0 * s.n.sqrt() / (1.0 + s.n);
        let t = (phi.sin().atanh() - c * (c * phi.sin()).atanh()).sinh();
        let xi = (t / dl.cos()).atan();
        let eta = (dl.sin() / (1.0 + t * t).sqrt()).atanh();
        let (mut e, mut n) = (eta, xi);
        for (j, a) in s.alpha.iter().enumerate() {
            let k = 2.0 * (j + 1) as f64;
            e += a * (k * xi).cos() * (k * eta).sinh();
            n += a * (k * xi).sin() * (k * eta).cosh();
        }
        (self.false_e + s.a_k0 * e, self.false_n + s.a_k0 * n)
    }

    /// (easting, northing) → (latitude, longitude) in degrees.
    pub fn inverse(&self, e: f64, n: f64) -> (f64, f64) {
        let s = self.series();
        let xi = (n - self.false_n) / s.a_k0;
        let eta = (e - self.false_e) / s.a_k0;
        let (mut xi1, mut eta1) = (xi, eta);
        for (j, b) in s.beta.iter().enumerate() {
            let k = 2.0 * (j + 1) as f64;
            xi1 -= b * (k * xi).sin() * (k * eta).cosh();
            eta1 -= b * (k * xi).cos() * (k * eta).sinh();
        }
        let chi = (xi1.sin() / eta1.cosh()).asin();
        let mut phi = chi;
        for (j, d) in s.delta.iter().enumerate() {
            phi += d * (2.0 * (j + 1) as f64 * chi).sin();
        }
        let lon = self.lon0 + eta1.sinh().atan2(xi1.cos()).to_degrees();
        (phi.to_degrees(), lon)
    }
}

/// A Lambert conic conformal projection with two standard parallels (EPSG method 9802).
#[derive(Clone, Copy, Debug)]
pub struct Lambert {
    pub ell: Ellipsoid,
    pub lat0: f64,
    pub lon0: f64,
    pub lat1: f64,
    pub lat2: f64,
    pub false_e: f64,
    pub false_n: f64,
}

/// MGI / Austria Lambert (EPSG:31287).
pub const AUSTRIA_LAMBERT: Lambert = Lambert {
    ell: BESSEL,
    lat0: 47.5,
    lon0: 13.0 + 1.0 / 3.0,
    lat1: 49.0,
    lat2: 46.0,
    false_e: 400_000.0,
    false_n: 400_000.0,
};

impl Lambert {
    fn t(&self, phi: f64) -> f64 {
        let e = self.ell.e2().sqrt();
        (PI / 4.0 - phi / 2.0).tan() / ((1.0 - e * phi.sin()) / (1.0 + e * phi.sin())).powf(e / 2.0)
    }

    fn consts(&self) -> (f64, f64, f64) {
        let e = self.ell.e2().sqrt();
        let m = |p: f64| p.cos() / (1.0 - e * e * p.sin().powi(2)).sqrt();
        let (p1, p2, p0) = (self.lat1.to_radians(), self.lat2.to_radians(), self.lat0.to_radians());
        let n = (m(p1).ln() - m(p2).ln()) / (self.t(p1).ln() - self.t(p2).ln());
        let f = m(p1) / (n * self.t(p1).powf(n));
        let r0 = self.ell.a * f * self.t(p0).powf(n);
        (n, f, r0)
    }

    pub fn forward(&self, lat: f64, lon: f64) -> (f64, f64) {
        let (n, f, r0) = self.consts();
        let r = self.ell.a * f * self.t(lat.to_radians()).powf(n);
        let th = n * (lon - self.lon0).to_radians();
        (self.false_e + r * th.sin(), self.false_n + r0 - r * th.cos())
    }

    pub fn inverse(&self, e: f64, nn: f64) -> (f64, f64) {
        let (n, f, r0) = self.consts();
        let (de, dn) = (e - self.false_e, r0 - (nn - self.false_n));
        let r = n.signum() * (de * de + dn * dn).sqrt();
        let t = (r / (self.ell.a * f)).powf(1.0 / n);
        let th = (n.signum() * de).atan2(n.signum() * dn);
        let ecc = self.ell.e2().sqrt();
        let mut phi = PI / 2.0 - 2.0 * t.atan();
        for _ in 0..10 {
            phi = PI / 2.0 - 2.0 * (t * ((1.0 - ecc * phi.sin()) / (1.0 + ecc * phi.sin())).powf(ecc / 2.0)).atan();
        }
        (phi.to_degrees(), (th / n).to_degrees() + self.lon0)
    }
}

/// Latitude, longitude (degrees) on `from` → on `to` through `h` (heights taken as 0).
fn datum(lat: f64, lon: f64, from: Ellipsoid, to: Ellipsoid, h: impl Fn([f64; 3]) -> [f64; 3]) -> (f64, f64) {
    let (la, lo, _) = to.from_xyz(h(from.to_xyz(lat.to_radians(), lon.to_radians(), 0.0)));
    (la.to_degrees(), lo.to_degrees())
}

/// MGI (Bessel) latitude, longitude → WGS84.
pub fn mgi_to_wgs84(lat: f64, lon: f64) -> (f64, f64) {
    datum(lat, lon, BESSEL, WGS84, |p| MGI_TO_WGS84.apply(p))
}

/// WGS84 latitude, longitude → MGI (Bessel).
pub fn wgs84_to_mgi(lat: f64, lon: f64) -> (f64, f64) {
    datum(lat, lon, WGS84, BESSEL, |p| MGI_TO_WGS84.invert(p))
}

/// The coordinate systems the registers and terrain models of Germany and Austria use.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Crs {
    /// ETRS89 / UTM zone 32 or 33 (EPSG:25832, 25833).
    EtrsUtm(u8),
    /// MGI / Austria GK West, Central, East (EPSG:31254, 31255, 31256).
    MgiGk(u32),
    /// MGI / Austria Lambert (EPSG:31287).
    MgiLambert,
}

impl Crs {
    pub fn from_epsg(code: u32) -> Option<Crs> {
        match code {
            25832 => Some(Crs::EtrsUtm(32)),
            25833 => Some(Crs::EtrsUtm(33)),
            31254..=31256 => Some(Crs::MgiGk(code)),
            31287 => Some(Crs::MgiLambert),
            _ => None,
        }
    }

    fn gk(code: u32) -> TransverseMercator {
        TransverseMercator::austria_gk(match code {
            31254 => 10.0 + 1.0 / 3.0,
            31255 => 13.0 + 1.0 / 3.0,
            _ => 16.0 + 1.0 / 3.0,
        })
    }

    /// (easting, northing) → WGS84.
    pub fn to_wgs84(&self, e: f64, n: f64) -> LatLon {
        let (lat, lon) = match *self {
            Crs::EtrsUtm(z) => TransverseMercator::utm(z).inverse(e, n),
            Crs::MgiGk(code) => {
                let (la, lo) = Crs::gk(code).inverse(e, n);
                mgi_to_wgs84(la, lo)
            }
            Crs::MgiLambert => {
                let (la, lo) = AUSTRIA_LAMBERT.inverse(e, n);
                mgi_to_wgs84(la, lo)
            }
        };
        LatLon::from_deg(lat, lon)
    }

    /// WGS84 → (easting, northing).
    pub fn from_wgs84(&self, p: &LatLon) -> (f64, f64) {
        let (lat, lon) = (p.lat_deg(), p.lon_deg());
        match *self {
            Crs::EtrsUtm(z) => TransverseMercator::utm(z).forward(lat, lon),
            Crs::MgiGk(code) => {
                let (la, lo) = wgs84_to_mgi(lat, lon);
                Crs::gk(code).forward(la, lo)
            }
            Crs::MgiLambert => {
                let (la, lo) = wgs84_to_mgi(lat, lon);
                AUSTRIA_LAMBERT.forward(la, lo)
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn transverse_mercator_epsg_example() {
        // EPSG Guidance Note 7-2, 3.5.3: OSGB 1936 / British National Grid (Airy 1830):
        // 50°30'N 0°30'E ↔ E 577 274.99, N 69 740.50
        let airy = Ellipsoid { a: 6_377_563.396, f: 1.0 / 299.324_964_6 };
        let tm = TransverseMercator { ell: airy, lon0: -2.0, k0: 0.999_601_271_7, false_e: 400_000.0, false_n: 0.0 };
        // (the grid's false northing −100 000 m is at 49° N: its meridian arc there is the northing of 49° N)
        let (_, n49) = tm.forward(49.0, -2.0);
        let (e, n) = tm.forward(50.5, 0.5);
        assert!((e - 577_274.99).abs() < 0.01 && (n - n49 - 100_000.0 - 69_740.50).abs() < 0.01, "{e} {}", n - n49 - 100_000.0);
        let (lat, lon) = tm.inverse(e, n);
        assert!((lat - 50.5).abs() < 1e-7 && (lon - 0.5).abs() < 1e-7, "{lat} {lon}");
    }

    #[test]
    fn utm_round_trip() {
        let tm = TransverseMercator::utm(33);
        for (e, n) in [(392_931.938, 5_820_647.869), (300_000.0, 5_200_000.0), (700_000.0, 6_000_000.0)] {
            let (lat, lon) = tm.inverse(e, n);
            let (e2, n2) = tm.forward(lat, lon);
            assert!((e - e2).abs() < 1e-3 && (n - n2).abs() < 1e-3, "{e} {n}");
        }
    }

    /// Points of every system and their WGS84 as PROJ 9.8.1 (pyproj 3.8.0, no grids, the operation named) gives them: "MGI to WGS 84
    /// (3)" for the MGI systems, "ETRS89 to WGS 84 (1)" (the identity) for UTM. Some are rows of the registers.
    const PROJ: [(u32, f64, f64, f64, f64); 13] = [
        (31254, 50_000.0, 230_000.0, 47.206998573, 10.992984286),
        (31254, -70_000.0, 240_000.0, 47.295065934, 9.407537440),
        (31255, 10_000.0, 280_000.0, 47.658617743, 13.465709468),
        (31255, -40_000.0, 260_000.0, 47.477561886, 12.801922269),
        (31256, 14347.76, 300941.93, 47.846986583, 16.523859000),
        (31256, -68_000.0, 215_000.0, 47.070614160, 15.436963825),
        (31256, 2_000.0, 340_000.0, 48.198406948, 16.359038758),
        (25832, 370279.838, 5705335.366, 51.484274860, 7.131745305),
        (25832, 450_000.0, 5_400_000.0, 48.751005509, 8.319785299),
        (25833, 392931.938, 5820647.869, 52.525401438, 13.421796143),
        (31287, 400_000.0, 400_000.0, 47.499482137, 13.332594128),
        (31287, 250_000.0, 380_000.0, 47.302235909, 11.348291771),
        (25832, 450_000.0, 5_400_000.0, 48.751005509, 8.319785299),
    ];

    #[test]
    fn as_proj_gives_them() {
        for (code, e, n, lat, lon) in PROJ {
            let crs = Crs::from_epsg(code).unwrap();
            let p = crs.to_wgs84(e, n);
            let d = p.dist_m(&LatLon::from_deg(lat, lon));
            assert!(d < 0.02, "EPSG:{code} {e} {n}: {d} m from PROJ's");
            let (e2, n2) = crs.from_wgs84(&LatLon::from_deg(lat, lon));
            assert!((e - e2).abs() < 0.02 && (n - n2).abs() < 0.02, "EPSG:{code}: {e2} {n2}");
        }
    }

    #[test]
    fn mgi_reference_points() {
        // EPSG Guidance Note 7-2, 2.4.3.2.2 (position vector, WGS 72 → WGS 84): a worked example of the Helmert
        // convention used here
        let h = Helmert { t: [0.0, 0.0, 4.5], r_sec: [0.0, 0.0, 0.554], s_ppm: 0.219 };
        let p = h.apply([3_657_660.66, 255_768.55, 5_201_382.11]);
        assert!((p[0] - 3_657_660.78).abs() < 0.01 && (p[1] - 255_778.43).abs() < 0.01 && (p[2] - 5_201_387.75).abs() < 0.01, "{p:?}");
        // a round trip through every system
        for (crs, e, n) in [
            (Crs::MgiGk(31254), 50_000.0, 230_000.0),
            (Crs::MgiGk(31255), 10_000.0, 280_000.0),
            (Crs::MgiLambert, 400_000.0, 400_000.0),
            (Crs::EtrsUtm(32), 370_000.0, 5_680_000.0),
        ] {
            let p = crs.to_wgs84(e, n);
            let (e2, n2) = crs.from_wgs84(&p);
            // (LatLon holds 1e-7 degrees: about a centimetre)
            assert!((e - e2).abs() < 0.03 && (n - n2).abs() < 0.03, "{crs:?} {e} {n} → {e2} {n2}");
        }
        // the Lambert origin is the grid's (400 000, 400 000), on the Bessel ellipsoid
        let (e, n) = AUSTRIA_LAMBERT.forward(47.5, 13.0 + 1.0 / 3.0);
        assert!((e - 400_000.0).abs() < 1e-6 && (n - 400_000.0).abs() < 1e-6);
    }
}
