//! Flat geometry over the few kilometres that following a vehicle needs, and lines measured along their length.
//! One Earth, a sphere of 6371 km, as in the apps (LiveGeo.swift, geo.ts): the same numbers on every device.
use serde::{Deserialize, Serialize};

const EARTH_M: f64 = 6_371_000.0;
const RAD: f64 = std::f64::consts::PI / 180.0;
pub(super) const M_PER_DEG: f64 = EARTH_M * RAD;

/// `[latitude, longitude]` in degrees.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(from = "[f64; 2]", into = "[f64; 2]")]
pub struct Place {
    pub lat: f64,
    pub lon: f64,
}

#[cfg(feature = "bindings")]
impl schemars::JsonSchema for Place {
    fn schema_name() -> std::borrow::Cow<'static, str> {
        "Place".into()
    }
    fn inline_schema() -> bool {
        true
    }
    fn json_schema(generator: &mut schemars::SchemaGenerator) -> schemars::Schema {
        Vec::<f64>::json_schema(generator)
    }
}

impl From<[f64; 2]> for Place {
    fn from([lat, lon]: [f64; 2]) -> Self {
        Self { lat, lon }
    }
}

impl From<Place> for [f64; 2] {
    fn from(p: Place) -> Self {
        [p.lat, p.lon]
    }
}

/// Metres a degree of longitude at a latitude.
pub(super) fn kx(lat: f64) -> f64 {
    M_PER_DEG * (lat * RAD).cos()
}

pub(super) fn dist_km(a: Place, b: Place) -> f64 {
    let half = |d: f64| (d * RAD / 2.0).sin().powi(2);
    let h = half(b.lat - a.lat) + (a.lat * RAD).cos() * (b.lat * RAD).cos() * half(b.lon - a.lon);
    2.0 * (EARTH_M / 1000.0) * h.sqrt().min(1.0).asin()
}

/// Metres between two places near each other.
pub fn dist_m(a: Place, b: Place) -> f64 {
    ((b.lon - a.lon) * kx((a.lat + b.lat) / 2.0)).hypot((b.lat - a.lat) * M_PER_DEG)
}

/// Which way b lies from a: degrees clockwise from north, 0 ≤ deg < 360.
pub fn bearing(a: Place, b: Place) -> f64 {
    let x = (b.lon - a.lon) * ((a.lat + b.lat) / 2.0 * RAD).cos();
    norm(x.atan2(b.lat - a.lat) / RAD)
}

pub fn offset(p: Place, east: f64, north: f64) -> Place {
    Place { lat: p.lat + north / M_PER_DEG, lon: p.lon + east / kx(p.lat) }
}

/// Metres east and north of `origin`.
pub fn xy(p: Place, origin: Place) -> (f64, f64) {
    ((p.lon - origin.lon) * kx(origin.lat), (p.lat - origin.lat) * M_PER_DEG)
}

pub fn norm(deg: f64) -> f64 {
    let d = deg % 360.0;
    if d < 0.0 {
        d + 360.0
    } else {
        d
    }
}

/// The angle between two directions, 0…180.
pub fn turn(a: f64, b: f64) -> f64 {
    let d = norm(a - b);
    if d > 180.0 {
        360.0 - d
    } else {
        d
    }
}

/// Where a segment lies as seen from p.
pub struct Off {
    /// Metres from p to its nearest place, and how far along it (0…1) that is.
    pub d: f64,
    pub t: f64,
    /// p is to its left.
    pub is_left: bool,
}

/// None: the segment has no length.
pub fn off_segment(p: Place, a: Place, b: Place) -> Option<Off> {
    let kx = kx(p.lat);
    let (ax, ay) = ((a.lon - p.lon) * kx, (a.lat - p.lat) * M_PER_DEG);
    let (dx, dy) = ((b.lon - a.lon) * kx, (b.lat - a.lat) * M_PER_DEG);
    let l2 = dx * dx + dy * dy;
    if l2 <= 0.0 {
        return None;
    }
    let t = (-(ax * dx + ay * dy) / l2).clamp(0.0, 1.0);
    Some(Off { d: (ax + dx * t).hypot(ay + dy * t), t, is_left: ax * dy - ay * dx > 0.0 })
}

/// The segment (from point k − 1 to k) of a line measured as `cum` that holds a place; the first or last one beyond its ends.
pub fn seg_at(cum: &[f64], at: f64) -> usize {
    let (mut lo, mut hi) = (1, cum.len().saturating_sub(1).max(1));
    while lo < hi {
        let mid = (lo + hi) / 2;
        if cum[mid] < at {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    lo
}

/// The place a share of the way from one to the other.
pub fn between(a: Place, b: Place, t: f64) -> Place {
    Place { lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t }
}

/// A line laid along its length: its points and their cumulative km.
#[derive(Clone, Debug)]
pub struct Line {
    pub points: Vec<Place>,
    pub cum: Vec<f64>,
}

impl Line {
    pub fn new(points: Vec<Place>) -> Self {
        let mut cum = vec![0.0];
        for (k, w) in points.windows(2).enumerate() {
            cum.push(cum[k] + dist_km(w[0], w[1]));
        }
        Self { points, cum }
    }

    pub fn km(&self) -> f64 {
        self.cum.last().copied().unwrap_or(0.0)
    }

    pub fn at_km(&self, km: f64) -> Option<Place> {
        if self.points.len() < 2 {
            return self.points.first().copied();
        }
        let k = seg_at(&self.cum, km);
        let (from, l) = (self.cum[k - 1], self.cum[k] - self.cum[k - 1]);
        let t = if l > 0.0 && km > from { ((km - from) / l).min(1.0) } else { 0.0 };
        Some(between(self.points[k - 1], self.points[k], t))
    }
}

/// The precision of a vehicle's way between two stops: Google's encoded polyline, latitude first, in 1e-5 degrees.
const PRECISION: f64 = 1e5;
/// The same for a line that was measured: a centimetre.
pub const FINE: f64 = 1e7;

/// What cannot be read ends it: a path that is none is a short one.
pub fn decode(path: &str) -> Vec<Place> {
    decode_at(path, PRECISION)
}
pub fn decode_at(path: &str, precision: f64) -> Vec<Place> {
    let mut bytes = path.bytes();
    let mut next = || {
        let (mut value, mut shift) = (0_i64, 0);
        loop {
            let b = i64::from(bytes.next()?) - 63;
            if shift >= 60 {
                return None;
            }
            value |= (b & 0x1f) << shift;
            shift += 5;
            if b < 0x20 {
                return Some(if value & 1 == 1 { !(value >> 1) } else { value >> 1 });
            }
        }
    };
    let (mut lat, mut lon, mut out) = (0_i64, 0_i64, Vec::new());
    while let Some((a, b)) = next().and_then(|a| Some((a, next()?))) {
        (lat, lon) = (lat.wrapping_add(a), lon.wrapping_add(b));
        out.push(Place { lat: lat as f64 / precision, lon: lon as f64 / precision });
    }
    out
}

pub fn encode(points: &[Place]) -> String {
    encode_at(points, PRECISION)
}
pub fn encode_at(points: &[Place], precision: f64) -> String {
    let (mut out, mut was) = (String::new(), (0_i64, 0_i64));
    let mut put = |v: i64| {
        let mut r = if v < 0 { !(v << 1) } else { v << 1 };
        while r >= 0x20 {
            out.push(char::from((0x20 | (r & 0x1f)) as u8 + 63));
            r >>= 5;
        }
        out.push(char::from(r as u8 + 63));
    };
    for p in points {
        let to = ((p.lat * precision).round() as i64, (p.lon * precision).round() as i64);
        put(to.0.saturating_sub(was.0));
        put(to.1.saturating_sub(was.1));
        was = to;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    const BERN: Place = Place { lat: 46.949, lon: 7.4393 };

    #[test]
    fn a_path_is_read_as_it_was_written() {
        let points: Vec<_> = (0..40).map(|k| offset(BERN, 130.0 * f64::from(k), -47.0 * f64::from(k % 7))).collect();
        let read = decode(&encode(&points));
        assert_eq!(read.len(), points.len());
        assert!(read.iter().zip(&points).all(|(a, b)| dist_m(*a, *b) < 1.0));
        assert_eq!(encode(&read), encode(&points));
        // (what is no path neither stops nor breaks anything)
        for none in ["", "?", "~~~~~~~~~~~~~~~~~~~~~~~~", "é\u{1F689}", "_p~iF"] {
            assert!(decode(none).len() < 6, "{none}");
        }
    }

    #[test]
    fn places_on_a_line() {
        let line = Line::new(vec![BERN, offset(BERN, 1000.0, 0.0), offset(BERN, 1000.0, 500.0)]);
        assert!((line.km() - 1.5).abs() < 1e-3);
        assert!(dist_m(line.at_km(1.25).unwrap(), offset(BERN, 1000.0, 250.0)) < 1.0);
        assert_eq!(line.at_km(-1.0), Some(BERN));
        assert!((bearing(BERN, offset(BERN, 10.0, 10.0)) - 45.0).abs() < 0.01);
        assert_eq!((turn(350.0, 10.0), turn(10.0, 350.0), turn(-90.0, 90.0)), (20.0, 20.0, 180.0));
        let off = off_segment(offset(BERN, 300.0, 20.0), BERN, offset(BERN, 1000.0, 0.0)).unwrap();
        assert!(off.is_left && (off.d - 20.0).abs() < 0.01 && (off.t - 0.3).abs() < 1e-3);
    }
}
