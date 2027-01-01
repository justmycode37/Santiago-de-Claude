//! Where rails are in tunnels (kante-tunnel).
use crate::geo::{Line, Place};
use kante_tunnel::{Point, Rails, Track};

fn point(p: Place) -> Point {
    [p.lon, p.lat]
}
/// Metres of a line from where to where it is in a tunnel.
pub fn along(line: &Line, track: Track) -> Vec<[f64; 2]> {
    let path: Vec<_> = line.points.iter().map(|p| point(*p)).collect();
    let along: Vec<_> = line.cum.iter().map(|km| km * 1000.).collect();
    Rails::all().tunnels(&path, &along, track)
}
pub fn is_along([a, b]: [Place; 2], track: Track) -> bool {
    Rails::all().is_along(point(a), point(b), track)
}
