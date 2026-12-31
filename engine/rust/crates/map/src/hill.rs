//! What tells whether a walk begins uphill: the heights of some places, and the streets round them. Which places those are
//! and what follows from them is asked of the shared rules (rules/src/slope.rs); the map only has the land and the streets.
use crate::build::What;
use crate::camera::{lon_lat, mercator, TileId};
use crate::land;
use crate::layers::{Frame, Layer};
use crate::style::Style;
use crate::tile::{self, Kind, Value, EXTENT};
use crate::world::{Stage, World};
use glam::DVec2;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value as Json};

/// The name of the streets in a tile.
const STREETS: &str = "transportation";
/// So many places are no walk's.
const MOST: usize = 500;

/// All points are longitude and latitude.
#[derive(Clone, Debug, PartialEq, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Question {
    points: Vec<[f64; 2]>,
    /// The corners in the south-west and the north-east of where streets matter.
    bounds: [[f64; 2]; 2],
}
impl Question {
    /// The tiles with the heights, and those with the streets.
    fn tiles(&self, streets: u8) -> [Vec<TileId>; 2] {
        let mut land: Vec<_> = self.points.iter().map(|[lon, lat]| land::deepest(mercator(*lon, *lat))).collect();
        land.sort_unstable_by_key(|t| (t.x, t.y));
        land.dedup();
        let [a, b] = self.bounds.map(|[lon, lat]| TileId::at(mercator(lon, lat), streets));
        let row = |x| (b.y..=a.y).map(move |y| TileId { z: streets, x, y });
        [land, (a.x..=b.x).flat_map(row).collect()]
    }
    fn is_right(&self) -> bool {
        let [[west, south], [east, north]] = self.bounds;
        let all = || self.points.iter().chain(&self.bounds).flatten();
        // (a walk's start, not a country)
        (1..=MOST).contains(&self.points.len())
            && all().all(|v| v.is_finite())
            && self.points.iter().all(|[_, lat]| lat.abs() < 85.)
            && (0. ..0.05).contains(&(east - west))
            && (0. ..0.05).contains(&(north - south))
    }
}

#[derive(Default)]
pub struct Hill {
    asked: Option<Question>,
    /// `Some(None)`: something of it cannot be had.
    known: Option<Option<String>>,
    /// Another one for each question.
    number: u32,
}
impl Layer for Hill {
    fn update(&mut self, json: &str) -> bool {
        let asked: Option<Question> = match serde_json::from_str(json) {
            Ok(q) => q,
            Err(e) => {
                log::error!("the start of a walk cannot be read: {e}");
                return false;
            }
        };
        if asked.as_ref().is_some_and(|q| !q.is_right()) {
            return false;
        }
        if asked != self.asked {
            (self.asked, self.known) = (asked, None);
            self.number += 1;
        }
        true
    }
    fn stand(&mut self, world: &mut World<'_>) -> bool {
        let (Some(asked), None) = (&self.asked, &self.known) else { return false };
        let Some(source) = streets_of(world.style) else { return false };
        let [land, streets] = asked.tiles(source.1.deepest);
        let land = land.into_iter().map(land::address);
        let files = land.chain(streets.into_iter().map(|t| crate::photo::filled(&source.1.address, t))).collect();
        let id = TileId { z: 0, x: self.number, y: 0 };
        world.makes.push((What::Hill, id, files, serde_json::to_vec(asked).ok()));
        false
    }
    fn made(&mut self, what: What, id: TileId, file: Option<&[u8]>, _: &Stage, _: f64) {
        if what == What::Hill && id.x == self.number {
            self.known = Some(file.and_then(|f| String::from_utf8(f.to_vec()).ok()));
        }
    }
    fn draw(&mut self, _: &mut Frame<'_>) -> bool {
        false
    }
    fn hit(&self, _: DVec2) -> Option<String> {
        self.known.clone().flatten()
    }
}

fn streets_of(style: &Style) -> Option<(usize, &crate::style::Source)> {
    let n = style.layers.iter().find(|l| l.from == STREETS)?.source;
    Some((n, style.sources.get(n)?))
}

/// From the files of `Question::tiles` and the question after them to what is told. It runs where the tiles are built.
pub fn read(style: &Style, files: &[Option<Vec<u8>>]) -> Option<Vec<u8>> {
    let (asked, files) = files.split_last()?;
    let asked: Question = serde_json::from_slice(asked.as_ref()?).ok()?;
    let [land, streets] = asked.tiles(streets_of(style)?.1.deepest);
    if files.len() != land.len() + streets.len() {
        return None;
    }
    let (heights, ways) = files.split_at(land.len());
    let metres = land.iter().zip(heights).map(|(t, f)| land::metres(f.as_ref()?).map(|m| (*t, m)));
    let metres: Vec<_> = metres.collect::<Option<_>>()?;
    let height = |[lon, lat]: &[f64; 2]| {
        let p = mercator(*lon, *lat);
        let (t, m) = metres.iter().find(|(t, _)| *t == land::deepest(p))?;
        let (low, side) = t.square();
        Some(land::height(m, (p - low) / side))
    };
    let heights: Vec<f64> = asked.points.iter().map(height).collect::<Option<_>>()?;
    let mut out = vec![];
    for (t, file) in streets.iter().zip(ways) {
        out.extend(streets_in(*t, file.as_ref()?, asked.bounds)?);
    }
    serde_json::to_vec(&json!({"heights": heights, "streets": out})).ok()
}

/// The pieces of the streets of a tile that can reach into `bounds`, but for rails. - `separated`: a bridge, a tunnel,
/// steps, or on another layer than the ground.
fn streets_in(t: TileId, file: &[u8], [[west, south], [east, north]]: [[f64; 2]; 2]) -> Option<Vec<Json>> {
    let mut out = vec![];
    let (low, side) = t.square();
    for layer in tile::read(file, |name| name == STREETS).ok()? {
        for f in layer.features.iter().filter(|f| f.kind == Kind::Line) {
            let text = |key| layer.value(f, key).and_then(Value::as_text).filter(|t| !t.is_empty());
            // (one of an unknown kind could be anything: then nothing is said)
            let kind = text("class")?;
            if matches!(kind, "rail" | "transit") {
                continue;
            }
            let on = layer.value(f, "layer");
            let on = on.and_then(|v| v.as_number().or_else(|| v.as_text().and_then(|t| t.parse().ok())));
            let separated = text("brunnel").is_some() || text("subclass") == Some("steps") || on.unwrap_or(0.) != 0.;
            for line in layer.shape(f) {
                let points =
                    line.iter().map(|p| lon_lat(low + DVec2::new(p[0].into(), p[1].into()) * side / f64::from(EXTENT)));
                let points: Vec<[f64; 2]> = points.collect();
                for pair in points.windows(2) {
                    let ([a, b], [c, d]) = (pair[0], pair[1]);
                    let is_near = a.min(c) <= east && a.max(c) >= west && b.min(d) <= north && b.max(d) >= south;
                    if is_near && pair[0] != pair[1] {
                        out.push(json!({"a": pair[0], "b": pair[1], "separated": separated}));
                    }
                }
            }
        }
    }
    Some(out)
}

#[cfg(test)]
mod tests;
