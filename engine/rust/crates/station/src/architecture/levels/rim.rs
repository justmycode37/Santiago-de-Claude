//! The cut through the ground round the place one looks into: an even wall from the ground of a floor up to the land,
//! and on it a smooth rounded edge that lies a hand's breadth over the land. A host asks for it anew when finer land has
//! come. SC1/132 takes the floor and the land along it as numbers and answers a packet with the corners of `mesh`.
use super::mesh::{Corners, Tone};
use super::*;

/// How far outside of the outline the land under the edge is asked for at each of its points, metres.
const ASKED: [f64; 3] = [0.1, 1., 1.9];
/// The edge from the wall outwards: metres from the outline, metres over the land, and how far it is turned up (0:
/// upright, 1.57: flat).
const EDGE: [[f64; 3]; 6] =
    [[-0.15, -0.25, 0.], [-0.1, -0.02, 0.5], [0.05, 0.12, 1.05], [0.3, 0.18, 1.57], [1.1, 0.18, 1.57], [1.4, 0.1, 2.2]];
const ACROSS: usize = EDGE.len() + 3;
/// How high the cut must be for a wall, and for all of its edge, metres.
const LEAST: f64 = 0.25;
const WHOLE: f64 = 1.2;
/// The land along it is another one if it differs by more than this, metres.
const OFF: f64 = 0.12;

fn at(p: Point, inwards: Point, out: f64) -> Point {
    add(p, inwards, -out)
}
/// Where the land at a point of a ring is asked for.
pub(super) fn asked([x, y, nx, ny]: &[f64; 4]) -> [Point; 3] {
    ASKED.map(|out| at([*x, *y], [*nx, *ny], out))
}

/// The cut round a floor and the edge on it: corners as those of `mesh`, and triangles.
/// - `land`: metres over the station's level 0 at a place; `None`: nobody knows, it is taken for the street
pub fn of(f: &Storey, land: impl Fn(Point) -> Option<f64>) -> (Vec<u8>, Vec<u32>) {
    let mut rim = Rim { id: f.id, top: f.top, corners: Corners::default(), indices: vec![] };
    for r in &f.rings {
        let land: Vec<_> = r.iter().map(|p| asked(p).map(|p| land(p).unwrap_or(0.))).collect();
        rim.ring(r, &land);
    }
    (rim.corners.0, rim.indices)
}

pub fn prepare(input: &[u8]) -> Option<Vec<u8>> {
    let mut input = input.as_chunks::<4>().0.iter();
    let mut next = || input.next().copied();
    let (id, top) = (f64::from(f32::from_le_bytes(next()?)), f64::from(f32::from_le_bytes(next()?)));
    let count = u32::from_le_bytes(next()?);
    let sizes = (0..count).map(|_| Some(u32::from_le_bytes(next()?) as usize)).collect::<Option<Vec<_>>>()?;
    let mut number = || Some(f64::from(f32::from_le_bytes(next()?)));
    let rings = sizes
        .iter()
        .map(|&n| (0..n).map(|_| Some([number()?, number()?, number()?, number()?])).collect::<Option<Vec<_>>>())
        .collect::<Option<Vec<_>>>()?;
    let mut rim = Rim { id, top, corners: Corners::default(), indices: vec![] };
    for r in &rings {
        // (nobody knows the land: it is taken for the street)
        let land = (0..r.len())
            .map(|_| Some([number()?, number()?, number()?].map(|h| if h.is_finite() { h } else { 0. })))
            .collect::<Option<Vec<_>>>()?;
        rim.ring(r, &land);
    }
    if input.next().is_some() {
        return None;
    }
    // (every eighth place is enough to see whether another land makes a difference)
    let mut first = 0;
    let watched: Vec<usize> = sizes
        .iter()
        .flat_map(|&n| {
            let from = first;
            first += n;
            (from..from + n).step_by(8).map(|i| i * ASKED.len() + 1)
        })
        .collect();
    let mut data = rim.corners.0;
    let header = json!({"vertices": data.len(), "indices": rim.indices.len(), "watched": watched, "off": OFF});
    data.extend(rim.indices.into_iter().flat_map(u32::to_le_bytes));
    Some(viewer::packet(header, &data))
}

struct Rim {
    id: f64,
    top: f64,
    corners: Corners,
    indices: Vec<u32>,
}
impl Rim {
    /// `r`: x, y and the way inwards at each point. `land`: metres over the station's level 0 at the places asked for.
    fn ring(&mut self, r: &[[f64; 4]], land: &[[f64; 3]]) {
        /// Metres along it the land is evened over, to either side.
        const EVEN: usize = 7;
        /// How far out it goes into the land, how deep, and how far it is turned: under it however roughly it is drawn.
        const HEM: [f64; 3] = [1.75, 0.9, 2.6];
        let n = r.len();
        if n == 0 {
            return;
        }
        let k = EVEN.min((n - 1) / 2);
        let beside = |v: &[f64], i: usize| -> Vec<f64> { (0..=2 * k).map(|d| v[(i + d + n - k) % n]).collect() };
        // (the highest the land is under its edge, then the highest near by, then the mean of those: it lies over the
        // land everywhere, and has no steps)
        let own: Vec<f64> = land.iter().map(|h| h.iter().copied().fold(f64::NEG_INFINITY, f64::max)).collect();
        let most: Vec<f64> = (0..n).map(|i| beside(&own, i).into_iter().fold(f64::NEG_INFINITY, f64::max)).collect();
        let up: Vec<f64> = (0..n)
            .map(|i| {
                let mean = beside(&most, i).iter().sum::<f64>() / (2 * k + 1) as f64;
                // (a place under the street has its edge all round, where the land beside it lies lower too)
                if self.id < 0. {
                    mean.max(self.top + 0.1)
                } else {
                    mean
                }
            })
            .collect();
        let foot = self.top - 0.4;
        let first = (self.corners.0.len() / 16) as u32;
        for (i, &[x, y, nx, ny]) in r.iter().enumerate() {
            // (on the street, where the land is as high as the floor, the edge goes into it, softly)
            let t = if self.id < 0. { 1. } else { ((up[i] - self.top - LEAST) / (WHOLE - LEAST)).clamp(0., 1.) };
            let top = foot.max(up[i] - (1. - t * t * (3. - 2. * t)) * 0.9);
            let mut last = 0.;
            let mut corner = |out: f64, z: f64, tone: Tone, u: f64| {
                let [x, y] = at([x, y], [nx, ny], out);
                // (what goes down into the land says where it began)
                if out < HEM[0] {
                    last = z;
                }
                self.corners.add([x, y, z], [nx, ny, 0.], tone, u, (last - self.top) * 32.);
            };
            let wall = (top - self.top) * 32.;
            corner(EDGE[0][0], foot, Tone::Rim, wall);
            corner(EDGE[0][0], foot.max(top + EDGE[0][1]), Tone::Rim, wall);
            for [out, rise, turned] in EDGE {
                corner(out, foot.max(top + rise), Tone::Lip, turned * 1000.);
            }
            corner(HEM[0], top.min(own[i]) - HEM[1], Tone::Lip, HEM[2] * 1000.);
        }
        for i in 0..n {
            let j = (i + 1) % n;
            if self.id >= 0. && up[i].max(up[j]) - self.top <= LEAST {
                continue;
            }
            for c in (0..ACROSS - 1).filter(|&c| c != 1) {
                let [a, b] = [i, j].map(|i| first + (i * ACROSS + c) as u32);
                self.indices.extend([a, b, b + 1, a, b + 1, a + 1]);
            }
        }
    }
}
