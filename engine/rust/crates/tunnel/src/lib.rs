//! Where rails run in a tunnel, and how deep they lie there: one place for the journey's line, the vehicles, and the
//! heights of a world in 3D, on every client. From the rail tunnels of Switzerland (OpenStreetMap,
//! `shared/rail-tunnels.txt`) and the tracks in the open right over one (swisstopo, `shared/open-tracks.txt`).
mod depth;
mod net;
mod rails;

pub use depth::{Ends, Tunnel};
pub use net::{Net, Portal};
pub use rails::{known, Rails};

/// Longitude and latitude, degrees.
pub type Point = [f64; 2];

/// Trains and trams apart: a street's trams run for hundreds of metres right above a railway's tunnel (Bahnhofplatz in
/// Zürich).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Track {
    /// A railway's; a funicular's and a rack railway's too.
    Train,
    /// A tram's or a metro's.
    Tram,
}
impl Track {
    /// By `kante.v1.Mode`; none for what goes on no rails.
    pub fn of(mode: i32) -> Option<Self> {
        match mode {
            1 | 6 | 8 => Some(Self::Train),
            2 | 4 => Some(Self::Tram),
            _ => None,
        }
    }
}

const METRES: f64 = 111_195.;

fn lerp(a: Point, b: Point, t: f64) -> Point {
    [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]
}

/// The lines of trains and those of trams.
fn file() -> [Vec<Vec<Point>>; 2] {
    let file = include_str!("../../../../../shared/rail-tunnels.txt");
    let (trains, trams) = file.split_once("\n\n").unwrap_or((file, ""));
    [trains, trams].map(|text| text.lines().map(|l| decode(l, 1e5)).collect())
}

/// Google's encoded polyline, latitude first. What cannot be read ends it.
fn decode(path: &str, unit: f64) -> Vec<Point> {
    let mut bytes = path.bytes();
    let mut next = || {
        let (mut value, mut shift) = (0_i64, 0);
        loop {
            let b = i64::from(bytes.next()?) - 63;
            if shift > 40 {
                return None;
            }
            value |= (b & 0x1f) << shift;
            shift += 5;
            if b < 0x20 {
                return Some(if value & 1 == 1 { !(value >> 1) } else { value >> 1 });
            }
        }
    };
    let (mut at, mut out) = ([0_i64; 2], vec![]);
    while let Some((lat, lon)) = next().and_then(|a| Some((a, next()?))) {
        at = [at[0] + lon, at[1] + lat];
        out.push(at.map(|v| v as f64 / unit));
    }
    out
}

#[cfg(test)]
mod tests;
