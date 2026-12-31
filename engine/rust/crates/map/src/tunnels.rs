//! Where road tunnels begin: a sign at each mouth. No tile says it; it follows from the pieces its tunnels are cut into,
//! and the engine's own layer of the style (`LAYER`) shows it as any other.
use crate::camera::{lon_lat, TileId};
use crate::rule::Value;
use crate::tile::{self, Kind, Spot, EXTENT};
use glam::Vec2;

/// What it is read from, and what it is called as a layer of a tile.
pub const STREETS: &str = "transportation";
pub const MOUTHS: &str = "tunnel_mouths";
/// From this zoom on. (its tiles have every street)
pub const FROM: u8 = 14;
const MAJOR: [&str; 5] = ["motorway", "trunk", "primary", "secondary", "tertiary"];
/// Metres: shorter ones are underpasses. (under a station the ways to the platforms are minor roads, too)
const SHORTEST: [f32; 2] = [40., 150.];
/// Metres: an end that is no further from another piece goes on in that.
const JOINED: f32 = 3.;
/// Metres: an end so near to rails is the stairs to a platform.
const STAIRS: f32 = 8.;

/// The style's layer for them, which has room last.
pub fn layer(source: &str, is_dark: bool) -> serde_json::Value {
    serde_json::json!({
        "id": MOUTHS, "type": "symbol", "source": source, "source-layer": MOUTHS, "minzoom": FROM,
        "layout": {"icon-image": crate::drawn::TUNNELS[usize::from(is_dark)], "icon-padding": 1},
    })
}

/// - `streets`: of a tile of zoom `FROM`
pub fn mouths(streets: &tile::Layer, id: TileId) -> tile::Layer {
    let (low, side) = id.square();
    let around = std::f64::consts::TAU * 6_378_137. * lon_lat(low + side / 2.)[1].to_radians().cos();
    let unit = (side * around) as f32 / EXTENT;
    let mut tunnels: [Vec<Vec<Vec2>>; 2] = Default::default();
    let mut rails = vec![];
    for f in streets.features.iter().filter(|f| f.kind == Kind::Line) {
        let text = |key| streets.value(f, key).and_then(Value::as_text);
        let into = match (text("class"), text("brunnel") == Some("tunnel")) {
            (Some("rail"), false) => &mut rails,
            (Some("minor"), true) => &mut tunnels[1],
            (Some(c), true) if MAJOR.contains(&c) => &mut tunnels[0],
            _ => continue,
        };
        let lines = streets.shape(f).into_iter().filter(|l| l.len() > 1);
        into.extend(lines.map(|l| l.into_iter().map(Vec2::from).collect()));
    }
    let mut out: Vec<Spot> = vec![];
    for (pieces, shortest) in tunnels.iter().zip(SHORTEST) {
        let ends = ends(pieces, shortest / unit, JOINED / unit);
        out.extend(ends.filter(|p| !rails.iter().any(|r| is_near(r, *p, STAIRS / unit))).map(<[f32; 2]>::from));
    }
    tile::Layer::of_points(MOUTHS, &out)
}

/// What lies on the edge of the tile or beyond it goes on in the next one.
fn is_inside(p: Vec2) -> bool {
    p.min_element() > 0. && p.max_element() < EXTENT
}

/// The ends of tunnels that are pieces of the same, but for those of short ones. All in units of the tile.
fn ends(pieces: &[Vec<Vec2>], shortest: f32, joined: f32) -> impl Iterator<Item = Vec2> {
    let mut whole: Vec<usize> = (0..pieces.len()).collect();
    let mut free = vec![];
    for (i, piece) in pieces.iter().enumerate() {
        for end in [piece[0], piece[piece.len() - 1]] {
            match pieces.iter().enumerate().position(|(j, other)| j != i && is_near(other, end, joined)) {
                Some(j) => {
                    let (from, to) = (whole[i], whole[j]);
                    whole.iter_mut().filter(|w| **w == from).for_each(|w| *w = to);
                }
                None => free.push((i, end)),
            }
        }
    }
    let mut lengths = vec![0.; pieces.len()];
    for (w, piece) in whole.iter().zip(pieces) {
        lengths[*w] += piece.windows(2).map(|p| p[0].distance(p[1])).sum::<f32>();
    }
    // (nobody knows here how long one is that leaves the tile)
    for (i, _) in free.iter().filter(|(_, end)| !is_inside(*end)) {
        lengths[whole[*i]] = f32::INFINITY;
    }
    free.into_iter().filter(move |(i, end)| is_inside(*end) && lengths[whole[*i]] >= shortest).map(|(_, end)| end)
}

fn is_near(line: &[Vec2], p: Vec2, reach: f32) -> bool {
    line.windows(2).any(|w| {
        let (a, along) = (w[0], w[1] - w[0]);
        let t = (p - a).dot(along) / along.length_squared().max(f32::MIN_POSITIVE);
        (a + along * t.clamp(0., 1.)).distance_squared(p) <= reach * reach
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn found(pieces: &[&[[f32; 2]]], shortest: f32) -> Vec<Spot> {
        let pieces: Vec<Vec<Vec2>> = pieces.iter().map(|l| l.iter().map(|p| Vec2::from(*p)).collect()).collect();
        ends(&pieces, shortest, 3.).map(<[f32; 2]>::from).collect()
    }

    #[test]
    fn a_tunnel_in_pieces_has_two_mouths_and_an_underpass_none() {
        let long: [&[_]; 3] = [&[[100., 9.], [600., 9.]], &[[599., 9.], [1100., 9.]], &[[100., 100.], [130., 100.]]];
        assert_eq!(found(&long, 40.), [[100., 9.], [1100., 9.]]);
        assert_eq!(found(&[&[[100., 9.], [220., 9.]]], 150.).len(), 0);
        assert_eq!(found(&[&[[100., 9.], [300., 9.]]], 150.).len(), 2);
    }

    #[test]
    fn what_goes_on_in_the_next_tile_has_its_mouth_there() {
        assert_eq!(found(&[&[[4000., 9.], [4160., 9.]]], 1000.), [[4000., 9.]]);
        assert_eq!(found(&[&[[-60., 9.], [4160., 9.]]], 40.).len(), 0);
    }
}
