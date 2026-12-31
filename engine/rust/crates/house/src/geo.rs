//! From the earth's own coordinates (ECEF) to metres round a place.
use std::f64::consts::PI;

pub const A: f64 = 6_378_137.;
pub const F: f64 = 1. / 298.257223563;
pub const E2: f64 = F * (2. - F);
pub const CIRCUMFERENCE: f64 = 40_075_016.685_578_5;
pub type Point = [f64; 3];

/// Metres east and north of a place in the measure of the map there (web mercator), and the height above the ellipsoid.
pub struct Frame {
    origin: Point,
    axes: [Point; 3],
    world: [f64; 2],
}
impl Frame {
    pub fn new([lon, lat]: [f64; 2]) -> Self {
        let (sl, cl) = lon.to_radians().sin_cos();
        let (s, c) = lat.to_radians().sin_cos();
        let w = 1. - E2 * s * s;
        let n = A / w.sqrt();
        let k = w * w.sqrt() / (1. - E2);
        Self {
            origin: [n * c * cl, n * c * sl, n * (1. - E2) * s],
            axes: [[-sl * w.sqrt(), cl * w.sqrt(), 0.], [-s * cl * k, -s * sl * k, c * k], [c * cl, c * sl, s]],
            world: [(lon + 180.) / 360., mercator_y(lat.to_radians())],
        }
    }
    pub fn local(&self, p: Point) -> Point {
        let [x, y, z] = sub(p, self.origin);
        let [e, n, h] = self.axes.map(|[a, b, c]| a * x + b * y + c * z);
        [e, n, h + (e * e + n * n) / (2. * A)]
    }
    /// The same, exact far from the place too, in metres at the equator.
    pub fn mercator(&self, [x, y, z]: Point) -> Point {
        let [lon, lat] = angles([x, y, z]);
        let h = x.hypot(y) / lat.cos() - A / (1. - E2 * lat.sin().powi(2)).sqrt();
        [
            ((lon.to_degrees() + 180.) / 360. - self.world[0]) * CIRCUMFERENCE,
            (self.world[1] - mercator_y(lat)) * CIRCUMFERENCE,
            h,
        ]
    }
}
/// The longitude and latitude of a place, radians.
pub fn angles([x, y, z]: Point) -> [f64; 2] {
    let b = A * (1. - F);
    let p = x.hypot(y);
    let (s, c) = (z * A).atan2(p * b).sin_cos();
    [y.atan2(x), (z + (A * A - b * b) / b * s * s * s).atan2(p - E2 * A * c * c * c)]
}
pub fn mercator_y(lat: f64) -> f64 {
    let phi = lat.clamp(-85.05112878_f64.to_radians(), 85.05112878_f64.to_radians());
    (1. - (phi.tan() + 1. / phi.cos()).ln() / PI) / 2.
}
pub fn sub(a: Point, b: Point) -> Point {
    [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
}
pub fn normal([a, b, c]: [Point; 3]) -> Point {
    let [x, y, z] = sub(b, a);
    let [u, v, w] = sub(c, a);
    let n = [y * w - z * v, z * u - x * w, x * v - y * u];
    let l = n.iter().map(|v| v * v).sum::<f64>().sqrt();
    if l > 1e-12 {
        n.map(|v| v / l)
    } else {
        [0.; 3]
    }
}

#[test]
fn metres_round_a_place() {
    let ecef = |lon: f64, lat: f64, h: f64| {
        let ((sl, cl), (s, c)) = (lon.to_radians().sin_cos(), lat.to_radians().sin_cos());
        let n = A / (1. - E2 * s * s).sqrt();
        [(n + h) * c * cl, (n + h) * c * sl, (n * (1. - E2) + h) * s]
    };
    let (lon, lat) = (8.54, 47.378);
    let frame = Frame::new([lon, lat]);
    let scale = CIRCUMFERENCE * lat.to_radians().cos();
    for (dx, dy) in [(0.0013, 0.0004), (-0.004, 0.003)] {
        let [x, y, z] = frame.local(ecef(lon + dx, lat + dy, 10.));
        assert!((x - dx / 360. * scale).abs() < 0.05);
        let north = mercator_y(lat.to_radians()) - mercator_y((lat + dy).to_radians());
        assert!((y - north * scale).abs() < 0.05 && (z - 10.).abs() < 0.02);
    }
}
