//! The signs at the mouths of road tunnels, found in the streets of the map's own tiles.
//! A road comes in pieces, and tiles cut it: what of a tunnel one tile shows is put together there (`read`, where tiles are
//! built), and the parts of several tiles here.
use crate::camera::TileId;
use crate::cut::metres_round;
use crate::layers::{Frame, Layer};
use crate::tile::{self, Kind, Spot, Value, EXTENT};
use crate::transit::paint::{disc, rgba};
use glam::DVec2;
use serde::{Deserialize, Serialize};

/// From this zoom on: of the map, and of the tiles that have all roads.
const LEAST: f64 = 14.;
/// Metres: ends so near to another road go on in it; the tracks of a station, whose stairs are no road; how long a tunnel is
/// at least, and one of a small road, which passes under every railway.
const TOUCHES: f64 = 3.;
const BY_TRACKS: f64 = 8.;
const LONG: [f64; 2] = [40., 150.];
/// Points from the middle of a sign to its rim, and to where the next thing may be.
const RIM: f64 = 10.6;
const ROOM: f64 = 12.;
/// How many times as far as the middle of the map there are signs yet.
const FAR: f64 = 4.;

/// What a tile shows of a tunnel.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Tunnel {
    /// Metres of its roads in the tile.
    long: f64,
    /// Where it ends, and whether in a small road.
    mouths: Vec<(Spot, bool)>,
    /// Where it leaves the tile.
    leaves: Vec<Spot>,
}

fn distance(p: DVec2, line: &[DVec2]) -> f64 {
    let to = |w: &[DVec2]| {
        let way = w[1] - w[0];
        let t = ((p - w[0]).dot(way) / way.length_squared()).clamp(0., 1.);
        // (a piece without a length has no nearest place but its own)
        p.distance_squared(if t.is_nan() { w[0] } else { w[0] + way * t })
    };
    line.windows(2).map(to).fold(f64::MAX, f64::min).sqrt()
}
/// The part of a piece of a line that is in the tile, as shares of it.
fn within(a: DVec2, b: DVec2) -> Option<[f64; 2]> {
    let (mut from, mut to) = (0_f64, 1_f64);
    for (a, way) in [(a.x, b.x - a.x), (a.y, b.y - a.y)] {
        if way == 0. {
            if !(0. ..=f64::from(EXTENT)).contains(&a) {
                return None;
            }
            continue;
        }
        let ends = [-a / way, (f64::from(EXTENT) - a) / way];
        from = from.max(ends[0].min(ends[1]));
        to = to.min(ends[0].max(ends[1]));
    }
    (from < to).then_some([from, to])
}

/// Which things are one, by their numbers.
struct Groups(Vec<usize>);
impl Groups {
    fn new(count: usize) -> Self {
        Self((0..count).collect())
    }
    fn of(&self, mut i: usize) -> usize {
        while self.0[i] != i {
            i = self.0[i];
        }
        i
    }
    fn join(&mut self, a: usize, b: usize) {
        let (a, b) = (self.of(a), self.of(b));
        self.0[a.max(b)] = a.min(b);
    }
}

/// The road tunnels of a tile's streets.
pub fn read<'a>(id: TileId, streets: impl Iterator<Item = &'a tile::Layer>) -> Vec<Tunnel> {
    if f64::from(id.z) < LEAST {
        return vec![];
    }
    let (low, side) = id.square();
    let metres = metres_round(low + side / 2.) * side / f64::from(EXTENT);
    let mut roads: Vec<(Vec<DVec2>, bool)> = vec![];
    let mut tracks: Vec<Vec<DVec2>> = vec![];
    for layer in streets {
        for f in layer.features.iter().filter(|f| f.kind == Kind::Line) {
            let text = |key| layer.value(f, key).and_then(Value::as_text);
            let is_under = text("brunnel") == Some("tunnel");
            let is_small = match text("class") {
                Some("rail") if !is_under => None,
                Some("motorway" | "trunk" | "primary" | "secondary" | "tertiary") if is_under => Some(false),
                Some("minor") if is_under => Some(true),
                _ => continue,
            };
            for line in layer.shape(f) {
                let line: Vec<_> = line.iter().map(|p| DVec2::new(p[0].into(), p[1].into())).collect();
                match is_small {
                    _ if line.len() < 2 => {}
                    Some(is_small) => roads.push((line, is_small)),
                    None => tracks.push(line),
                }
            }
        }
    }
    let is_near = |p: DVec2, line: &[DVec2], most: f64| distance(p, line) * metres <= most;
    let mut one = Groups::new(roads.len());
    let mut ends = vec![];
    for (i, (road, is_small)) in roads.iter().enumerate() {
        for p in [road[0], road[road.len() - 1]] {
            let mut goes_on = false;
            for (j, (other, _)) in roads.iter().enumerate() {
                if i != j && is_near(p, other, TOUCHES) {
                    one.join(i, j);
                    goes_on = true;
                }
            }
            // (tiles overlap a little: an end outside of this one is another's, or where the road was cut)
            let is_here = p.min_element() > 0. && p.max_element() < f64::from(EXTENT);
            if !goes_on && is_here && !tracks.iter().any(|t| is_near(p, t, BY_TRACKS)) {
                ends.push((i, p, *is_small));
            }
        }
    }
    let mut out = vec![Tunnel::default(); roads.len()];
    for (i, (road, _)) in roads.iter().enumerate() {
        let tunnel = &mut out[one.of(i)];
        for w in road.windows(2) {
            let Some(part) = within(w[0], w[1]) else { continue };
            let way = w[1] - w[0];
            tunnel.long += way.length() * (part[1] - part[0]) * metres;
            let cuts = [(part[0], 0.), (part[1], 1.)].into_iter().filter(|(at, end)| at != end);
            tunnel.leaves.extend(cuts.map(|(at, _)| (w[0] + way * at).as_vec2().to_array()));
        }
    }
    for (i, p, is_small) in ends {
        out[one.of(i)].mouths.push((p.as_vec2().to_array(), is_small));
    }
    // (one that is only passing through counts for its length)
    out.retain(|t| !t.mouths.is_empty() || !t.leaves.is_empty());
    out
}

/// The mouths of the tunnels of all these tiles.
fn mouths(tiles: &[(TileId, &[Tunnel])]) -> Vec<DVec2> {
    let place = |t: TileId, p: Spot| {
        let (low, side) = t.square();
        low + DVec2::from(p.map(f64::from)) * side / f64::from(EXTENT)
    };
    let parts: Vec<(TileId, &Tunnel)> = tiles.iter().flat_map(|(t, all)| all.iter().map(|p| (*t, p))).collect();
    let mut one = Groups::new(parts.len());
    let cuts = |(i, (t, part)): (usize, &(TileId, &Tunnel))| -> Vec<(usize, DVec2)> {
        part.leaves.iter().map(|p| (i, place(*t, *p))).collect()
    };
    let mut leaves: Vec<_> = parts.iter().enumerate().flat_map(cuts).collect();
    leaves.sort_unstable_by(|a, b| a.1.x.total_cmp(&b.1.x));
    for (n, &(i, p)) in leaves.iter().enumerate() {
        let near = TOUCHES / metres_round(p);
        let next = leaves[n + 1..].iter().take_while(|(_, q)| q.x - p.x <= near);
        next.filter(|(_, q)| q.distance(p) <= near).for_each(|(j, _)| one.join(i, *j));
    }
    let mut long = vec![0.; parts.len()];
    for (i, (_, part)) in parts.iter().enumerate() {
        long[one.of(i)] += part.long;
    }
    let mut out = vec![];
    for (i, (t, part)) in parts.iter().enumerate() {
        let is_long = |is_small: bool| long[one.of(i)] >= LONG[usize::from(is_small)];
        out.extend(part.mouths.iter().filter(|m| is_long(m.1)).map(|m| place(*t, m.0)));
    }
    out
}

#[derive(Default)]
pub struct Portals {
    /// The tiles that `mouths` are of.
    tiles: Vec<TileId>,
    mouths: Vec<DVec2>,
    is_quiet: bool,
}
impl Layer for Portals {
    fn update(&mut self, _: &str) -> bool {
        false
    }
    fn stand(&mut self, world: &mut crate::world::World<'_>) -> bool {
        self.is_quiet = world.quiet;
        false
    }
    fn draw(&mut self, frame: &mut Frame<'_>) -> bool {
        if frame.camera.zoom < LEAST || self.is_quiet {
            return false;
        }
        let mut tiles = crate::map::tunnels(frame.tiles);
        tiles.sort_unstable_by_key(|(t, _)| (t.z, t.x, t.y));
        if !tiles.iter().map(|(t, _)| t).eq(&self.tiles) {
            self.tiles = tiles.iter().map(|(t, _)| *t).collect();
            self.mouths = mouths(&tiles);
        }
        let size = frame.camera.size;
        let mut seen: Vec<_> = self.mouths.iter().filter_map(|m| frame.see(*m)).collect();
        seen.retain(|(p, far)| *far < FAR && p.cmpge(-DVec2::splat(ROOM)).all() && p.cmple(size + ROOM).all());
        // (the nearest first; of two tubes side by side one has the sign)
        seen.sort_by(|a, b| a.1.total_cmp(&b.1));
        let mut shown: Vec<(DVec2, f64)> = vec![];
        for (p, far) in seen {
            let scale = (0.5 + 0.5 / far).min(1.);
            if shown.iter().all(|(q, s)| (*q - p).abs().max_element() >= ROOM * (s + scale)) {
                sign(frame, p, scale);
                let [low, high] = [p - ROOM * scale, p + ROOM * scale].map(|v| v.as_vec2());
                frame.reserve([low.x, low.y, high.x, high.y]);
                shown.push((p, scale));
            }
        }
        false
    }
    fn hit(&self, _: DVec2) -> Option<String> {
        None
    }
}

/// A road that goes in under an arch.
fn sign(f: &mut Frame<'_>, p: DVec2, scale: f64) {
    let colours = if f.dark { [0x212121, 0x4a4a4a, 0xa0a0a0] } else { [0xffffff, 0xcdcdcd, 0x767676] };
    let [paper, rim, ink] = colours.map(|c| rgba(c, 1.));
    disc(f, p, RIM * scale, rim);
    disc(f, p, (RIM - 1.2) * scale, paper);
    let at = |x: f64, y: f64| (p + DVec2::new(x, y) * scale).as_vec2().to_array();
    let (wide, spring, foot) = (5.8, -0.5, 5.);
    let arch = (0..=10).map(|i| f64::from(i) * std::f64::consts::PI / 10.);
    let arch: Vec<_> = arch.map(|a| at(-wide * a.cos(), spring - wide * a.sin())).collect();
    for w in arch.windows(2) {
        f.triangle([at(0., spring), w[0], w[1]], ink);
    }
    f.triangle([at(-wide, spring), at(wide, spring), at(wide, foot)], ink);
    f.triangle([at(-wide, spring), at(wide, foot), at(-wide, foot)], ink);
    f.triangle([at(-1., -0.2), at(1., -0.2), at(2.6, foot)], paper);
    f.triangle([at(-1., -0.2), at(2.6, foot), at(-2.6, foot)], paper);
}

#[cfg(test)]
mod tests;
