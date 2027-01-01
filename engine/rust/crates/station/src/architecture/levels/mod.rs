//! The levels of a station on a map: one of them at a time, open above, seen through the land. Which floors there are,
//! what is on them, what is written there and which of them is shown is decided here. `rim` makes the cut through the
//! land, `sight` says what is seen of the vehicles.
use super::*;
use std::collections::HashMap;
pub mod field;
pub mod guide;
mod mesh;
pub mod place;
mod plan;
pub mod rim;
pub mod sight;
pub mod signs;
#[cfg(test)]
mod tests;
use field::Grid;
use place::Standing;
use plan::Plan;
use signs::{Name, Sign};

/// Metres one square is long in which the map writes no names: it gives way to what is above.
pub const COVER: f64 = 24.;

/// How a map wants them: metres of its own for one of the model's, to the east and to the north, and metres between two
/// points of the fields.
pub struct How {
    pub scale: Point,
    pub cell: f64,
}
/// A station whose levels can be looked at, ready to be drawn. Everything is in the map's metres round the model's
/// origin, and over the station's level 0.
#[derive(Serialize, Deserialize)]
pub struct Levels {
    pub key: String,
    pub name: String,
    /// Whose survey it is made of.
    pub sources: Vec<String>,
    /// Longitude and latitude.
    pub origin: Point,
    /// How high its street is known to be, metres above the sea.
    pub street: Option<f64>,
    /// The lowest first.
    pub floors: Vec<Storey>,
    pub grid: Grid,
    pub signs: Vec<Sign>,
    /// The numbers (UIC) of the stops whose platforms these are.
    pub stops: Vec<String>,
    pub sight: sight::Told,
    /// What tells its floors from the numbers of its signs. `None`: they are the same.
    pub numbers: Option<kante_ways::Signs>,
    pub standing: Standing,
    /// The corners of `mesh`, and the triangles between them.
    pub vertices: Vec<u8>,
    pub indices: Vec<u32>,
    /// Where the station stands on the land: places of its tracks and doors there, metres over level 0.
    pub tracks: Vec<V3>,
    pub doors: Vec<V3>,
    /// A byte a cell of the grid each. They count from 1: 0 is none.
    pub masks: Vec<Vec<u8>>,
}
#[derive(Serialize, Deserialize)]
pub struct Storey {
    pub id: f64,
    pub z: f64,
    pub number: f64,
    /// "−1".
    pub tag: String,
    pub name: Name,
    /// The ground between its corridors: under its floor, or under its tracks.
    pub soil: f64,
    /// How high the ground goes on beside the floor: a man's height over it, cut through there as the walls are; on the street to
    /// its foot.
    pub top: f64,
    /// Its triangles, of what is solid and of what is glass: the first of `indices`, and how many.
    pub solid: [usize; 2],
    pub glass: [usize; 2],
    /// Which of the masks are its outline, where it has no ground beside its floor, and how far it is to the next thing that
    /// stands there.
    pub field: usize,
    pub room: usize,
    pub near: usize,
    /// The floors its stairs lead down to, from the lowest on; of one above the street all between that and it.
    pub under: Vec<usize>,
    /// Its outline: x, y and the way inwards at each point.
    pub rings: Vec<Vec<[f64; 4]>>,
    /// The middles of squares of `COVER` metres that lie in its outline.
    pub cover: Vec<Point>,
}

impl Levels {
    /// None: it has no levels to choose from.
    fn of(plan: &Plan, how: &How) -> Result<Option<Self>, String> {
        let scale = how.scale;
        if !(how.cell > 0.1 && scale.iter().all(|s| *s > 0.)) {
            return Err("no scale for the levels".into());
        }
        let levels = plan.offered();
        let mesh = mesh::Mesh::new(plan, scale, how.cell).filter(|m| !m.floors.is_empty());
        let Some(mesh) = mesh else { return Ok(None) };
        let on = |[x, y]: Point| [x * scale[0], y * scale[1]];
        let lines = |l: &Line| -> Line { l.iter().map(|&p| on(p)).collect() };
        let (m, s) = (&plan.model, &plan.solid);

        let mut masks = vec![];
        let mut add = |f: &field::Field| {
            masks.push(f.bytes.clone());
            masks.len()
        };
        let floors: Vec<_> = mesh
            .floors
            .iter()
            .zip(&levels)
            .map(|(f, l)| {
                let own = f.field.rings();
                let ring =
                    |r: &field::Ring| r.points.iter().zip(&r.inwards).map(|(p, i)| [p[0], p[1], i[0], i[1]]).collect();
                Storey {
                    id: f.id,
                    z: f.z,
                    number: l.number(),
                    tag: signs::signed(l.number()),
                    name: signs::name(l, plan),
                    soil: f.soil,
                    top: f.top,
                    solid: f.solid,
                    glass: f.glass,
                    field: add(&f.field),
                    room: f.room.as_ref().map_or(0, &mut add),
                    near: add(&f.near),
                    under: f.under.clone(),
                    cover: f.field.squares(COVER),
                    rings: own.iter().map(ring).collect(),
                }
            })
            .collect();
        // (what lies beside it, a square in front of the station, has its name from the map)
        let mut signs = signs::signs(plan);
        signs.retain_mut(|s| {
            s.xy = on(s.xy);
            mesh.floors[s.floor].field.at(s.xy) > if s.kind == "exit" { -5. } else { 0. }
        });
        let rails: Vec<_> = s
            .tracks
            .iter()
            .filter(|t| !t.is_tram() && t.line.len() > 1)
            .filter_map(|t| {
                // (a track lies up to a metre under its platforms)
                let floor = levels.iter().position(|l| l.id == t.level && (l.z - 0.5 - t.z).abs() < 1.6)?;
                Some(place::Rail { line: lines(&t.line), up: t.z, floor })
            })
            .collect();
        let onward = place::lead_out(&rails, |floor, p| mesh.floors[floor].field.holds(p));
        // Where the station stands on the land: places of its tracks and doors there, metres over level 0.
        let mut tracks: Vec<V3> = vec![];
        for t in s.tracks.iter().filter(|t| !t.is_tram() && t.level >= 0.) {
            for w in t.line.windows(2) {
                let n = (len(sub(w[1], w[0])) / 10.).floor().max(1.);
                tracks.extend((0..n as usize).map(|k| {
                    let [x, y] = on(self::add(w[0], sub(w[1], w[0]), (k as f64 + 0.5) / n));
                    [x, y, t.z]
                }));
            }
        }
        let doors = m.entrances.iter().map(|e| (on(e.xy), m.height(e.level))).map(|([x, y], z)| [x, y, z]).collect();
        let mut stops: Vec<String> = vec![];
        for s in m.stops.iter().filter(|s| s.mode == "train") {
            if !stops.contains(&s.uic) {
                stops.push(s.uic.clone());
            }
        }
        let standing = Standing::new(m, on);
        let own = |(f, l): (&mesh::Floor, &&plan::Floor)| sight::Floor { id: l.id, z: f.z, top: f.top };
        let sight = sight::Told {
            grid: mesh.grid,
            floors: mesh.floors.iter().zip(&levels).map(own).collect(),
            rails,
            onward,
            others: standing.others.clone(),
        };
        Ok(Some(Self {
            key: s.key.clone(),
            name: s.name.clone(),
            sources: {
                let mut all = [&*m.attribution, &*s.attribution].concat();
                let mut seen = std::collections::HashSet::new();
                all.retain(|a| seen.insert(a.clone()));
                all
            },
            origin: m.origin,
            street: s.street,
            floors,
            grid: mesh.grid,
            signs,
            stops,
            sight,
            numbers: plan.signs.clone(),
            standing,
            vertices: mesh.corners.0,
            indices: mesh.indices,
            tracks,
            doors,
            masks,
        }))
    }
    /// Of a station's files, as they are read by `library`.
    pub fn read(load: crate::library::Load, how: &How) -> Result<Option<Self>, String> {
        Self::of(&Plan::open(load.open()?)?, how)
    }
}
pub type V3 = [f64; 3];
