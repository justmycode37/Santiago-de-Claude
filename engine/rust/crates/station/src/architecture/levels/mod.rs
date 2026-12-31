//! The levels of a station on a map: one of them at a time, open above, seen through the land. SC1/131 has a UTF-8
//! command and returns a packet as the station viewer does (`viewer`): JSON, then packed numbers. `rim` (SC1/132) makes
//! the cut through the land, `sight` (SC1/133 to 135) says what is seen of the vehicles. A host draws what it gets;
//! which floors there are, what is on them, what is written there and which of them is shown is decided here. Only
//! `sight` keeps something between two questions.
use super::*;
use serde_json::json;
use std::collections::HashMap;
pub mod field;
pub mod guide;
mod mesh;
mod outline;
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
use viewer::packet;

/// From the model's metres (111 320 and 110 540 to a degree: stations3d/SCHEMA.md) to the map's round its origin.
#[derive(Deserialize)]
struct Scale(Point);
impl Default for Scale {
    /// Those of MapLibre's globe on the web.
    fn default() -> Self {
        let degree = std::f64::consts::TAU * 6371008.8 / 360.;
        Self([degree / 111320., degree / 110540.])
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Command {
    Scene(Scene),
    Sea(place::Sea),
    Board(place::Board),
    Near(place::Near),
    Walk(guide::Walk),
    Level(guide::Along),
    Go(Box<guide::Go>),
    Choose(guide::Choose),
}
/// A question that cannot be answered is told why, as `{"wrong": …}`.
pub fn prepare(input: &[u8]) -> Vec<u8> {
    answer(input).unwrap_or_else(|wrong| packet(json!({ "wrong": wrong }), &[]))
}
fn answer(input: &[u8]) -> Result<Vec<u8>, String> {
    let result = match serde_json::from_slice(input).map_err(|e| e.to_string())? {
        Command::Scene(scene) => return scene.build(),
        Command::Sea(sea) => json!(sea.height()),
        Command::Board(board) => json!(board.level()?),
        Command::Near(near) => json!(near.shown()),
        Command::Walk(walk) => json!(walk.here()?),
        Command::Level(along) => json!(along.level()),
        Command::Go(go) => json!(go.shown()?),
        Command::Choose(choose) => json!(choose.shown()?),
    };
    Ok(packet(result, &[]))
}

/// SC1/131: the levels of a station, for a host that draws them itself.
#[derive(Deserialize)]
struct Scene {
    station: u64,
    #[serde(default)]
    scale: Scale,
    /// Metres between two points of the fields.
    #[serde(default = "cell")]
    cell: f64,
    /// With the levels as plans, for a map that lies flat.
    #[serde(default)]
    flat: bool,
    /// With `tracks` under the ground too, for a host that knows how high surveyed rails lie and not only the land.
    #[serde(default)]
    surveyed: bool,
}
fn cell() -> f64 {
    1.
}
/// Metres one square is long in which the map writes no names: it gives way to what is above.
pub const COVER: f64 = 24.;

impl Scene {
    fn build(self) -> Result<Vec<u8>, String> {
        let Scale(scale) = self.scale;
        let (plan, how) =
            (Plan::open(self.station)?, How { scale, cell: self.cell, flat: self.flat, surveyed: self.surveyed });
        Ok(match Levels::of(&plan, &how)? {
            Some(levels) => levels.packet()?,
            None => packet(Value::Null, &[]),
        })
    }
}

/// How a map wants them: metres of its own for one of the model's, to the east and to the north, metres between two points
/// of the fields, and what of `Levels` it needs besides.
pub struct How {
    pub scale: Point,
    pub cell: f64,
    pub flat: bool,
    pub surveyed: bool,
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
    plan: Option<outline::Flat>,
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
                    plan: how.flat.then(|| outline::Flat::new(l, plan, &f.field, &own, scale)),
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
        for t in s.tracks.iter().filter(|t| !t.is_tram() && (how.surveyed || t.level >= 0.)) {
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
    /// SC1/131's answer, for a host that draws them itself.
    fn packet(self) -> Result<Vec<u8>, String> {
        let points = || self.floors.iter().flat_map(|f| f.rings.iter().flatten());
        let rings = points().copied().flatten();
        let asked = points().flat_map(rim::asked).flatten();
        let floors: Vec<_> = (self.floors.iter())
            .map(|f| {
                json!({"id": f.id, "z": f.z, "number": f.number, "tag": f.tag, "name": f.name, "soil": f.soil, "top": f.top,
                    "solid": f.solid, "glass": f.glass, "field": f.field, "room": f.room, "near": f.near, "under": f.under,
                    "rings": f.rings.iter().map(Vec::len).collect::<Vec<_>>(), "cover": f.cover, "plan": f.plan})
            })
            .collect();
        // One picture after the other; the first is empty.
        let size = self.grid.width * self.grid.height;
        let header = json!({"key": self.key, "name": self.name, "street": self.street, "floors": floors, "grid": self.grid,
            "signs": self.signs, "stops": self.stops,
            "sight": serde_json::to_string(&self.sight).map_err(|e| e.to_string())?,
            // (the numbers of the signs are those of the model)
            "plain": self.numbers.is_none(),
            "standing": self.standing.text()?,
            // What follows, one after the other, and how many there are of each: bytes, then four bytes each.
            "vertices": self.vertices.len(), "indices": self.indices.len(), "ringed": points().count(),
            "tracks": self.tracks.len(), "doors": self.doors.len(), "masks": size * (self.masks.len() + 1)});
        let mut data = self.vertices.clone();
        data.extend(self.indices.iter().flat_map(|i| i.to_le_bytes()));
        let mut floats = |v: &mut dyn Iterator<Item = f64>| data.extend(v.flat_map(|v| (v as f32).to_le_bytes()));
        floats(&mut rings.into_iter());
        floats(&mut asked.into_iter());
        floats(&mut self.tracks.iter().chain(&self.doors).copied().flatten());
        data.extend(std::iter::repeat_n(0, size).chain(self.masks.iter().flatten().copied()));
        Ok(packet(header, &data))
    }
}
pub type V3 = [f64; 3];
