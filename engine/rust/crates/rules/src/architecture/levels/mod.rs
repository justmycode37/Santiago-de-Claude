//! The levels of a station on a map: one of them at a time, open above, seen through the land. SC1/131 has a UTF-8
//! command and returns a packet as the station viewer does (`viewer`): JSON, then packed numbers. `rim` (SC1/132) makes
//! the cut through the land, `sight` (SC1/133 to 135) says what is seen of the vehicles. A host draws what it gets;
//! which floors there are, what is on them, what is written there and which of them is shown is decided here. Only
//! `sight` keeps something between two questions.
use super::*;
use serde_json::json;
use std::collections::HashMap;
mod field;
mod guide;
mod mesh;
mod outline;
mod place;
mod plan;
pub(crate) mod rim;
pub(crate) mod sight;
mod signs;
#[cfg(test)]
mod tests;
use plan::Plan;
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
pub(crate) fn prepare(input: &[u8]) -> Vec<u8> {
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

/// A station whose levels can be looked at, ready to be drawn. Everything is in the map's metres round the model's
/// origin, and over the station's level 0.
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
const COVER: f64 = 24.;

impl Scene {
    /// None (as `null`): it has no levels to choose from.
    fn build(self) -> Result<Vec<u8>, String> {
        let plan = Plan::open(self.station)?;
        let Scale(scale) = self.scale;
        if !(self.cell > 0.1 && scale.iter().all(|s| *s > 0.)) {
            return Err("no scale for the levels".into());
        }
        let levels = plan.offered();
        let mesh = mesh::Mesh::new(&plan, scale, self.cell).filter(|m| !m.floors.is_empty());
        let Some(mesh) = mesh else { return Ok(packet(Value::Null, &[])) };
        let on = |[x, y]: Point| [x * scale[0], y * scale[1]];
        let lines = |l: &Line| -> Line { l.iter().map(|&p| on(p)).collect() };
        let (m, s) = (&plan.model, &plan.solid);

        // One picture after the other, a byte a cell of the grid; the first is empty.
        let mut masks = vec![0; mesh.grid.width * mesh.grid.height];
        let mut pictures = 0;
        let mut add = |f: &field::Field| {
            masks.extend(&f.bytes);
            pictures += 1;
            pictures
        };
        let (mut rings, mut asked) = (vec![], vec![]);
        let floors: Vec<_> = mesh
            .floors
            .iter()
            .zip(&levels)
            .map(|(f, l)| {
                let own = f.field.rings();
                rings.extend(own.iter().flat_map(|r| r.points.iter().zip(&r.inwards)).flat_map(|(p, i)| [*p, *i]));
                asked.extend(own.iter().flat_map(rim::asked));
                json!({"id": f.id, "z": f.z, "number": l.number(), "tag": signs::signed(l.number()),
                    "name": signs::name(l, &plan), "soil": f.soil, "top": f.top, "solid": f.solid, "glass": f.glass,
                    "field": add(&f.field), "room": f.room.as_ref().map_or(0, &mut add), "near": add(&f.near),
                    "under": f.under, "rings": own.iter().map(|r| r.points.len()).collect::<Vec<_>>(),
                    "cover": f.field.squares(COVER),
                    "plan": self.flat.then(|| outline::Flat::new(l, &plan, &f.field, &own, scale))})
            })
            .collect();
        // (what lies beside it, a square in front of the station, has its name from the map)
        let mut signs = signs::signs(&plan);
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
        for t in s.tracks.iter().filter(|t| !t.is_tram() && (self.surveyed || t.level >= 0.)) {
            for w in t.line.windows(2) {
                let n = (len(sub(w[1], w[0])) / 10.).floor().max(1.);
                tracks.extend((0..n as usize).map(|k| {
                    let [x, y] = on(self::add(w[0], sub(w[1], w[0]), (k as f64 + 0.5) / n));
                    [x, y, t.z]
                }));
            }
        }
        let doors: Vec<V3> =
            m.entrances.iter().map(|e| (on(e.xy), m.height(e.level))).map(|([x, y], z)| [x, y, z]).collect();
        let mut stops: Vec<&str> = vec![];
        for s in m.stops.iter().filter(|s| s.mode == "train") {
            if !stops.contains(&s.uic.as_str()) {
                stops.push(&s.uic);
            }
        }
        let standing = place::Standing::new(m, on);
        let own = |(f, l): (&mesh::Floor, &&plan::Floor)| sight::Floor { id: l.id, z: f.z, top: f.top };
        let sight = sight::Told {
            grid: mesh.grid,
            floors: mesh.floors.iter().zip(&levels).map(own).collect(),
            rails,
            onward,
            others: standing.others.clone(),
        };
        let header = json!({"key": s.key, "name": s.name, "street": s.street, "floors": floors, "grid": mesh.grid,
            "signs": signs, "stops": stops, "sight": serde_json::to_string(&sight).map_err(|e| e.to_string())?,
            // (the numbers of the signs are those of the model)
            "plain": s.levels.iter().all(|l| l.number() == l.id),
            "standing": standing.text()?,
            // What follows, one after the other, and how many there are of each: bytes, then four bytes each.
            "vertices": mesh.corners.0.len(), "indices": mesh.indices.len(), "ringed": rings.len() / 2,
            "tracks": tracks.len(), "doors": doors.len(), "masks": masks.len()});
        let mut data = mesh.corners.0;
        data.extend(mesh.indices.into_iter().flat_map(u32::to_le_bytes));
        let mut floats = |v: &mut dyn Iterator<Item = f64>| data.extend(v.flat_map(|v| (v as f32).to_le_bytes()));
        floats(&mut rings.into_iter().flatten());
        floats(&mut asked.into_iter().flatten());
        floats(&mut tracks.into_iter().chain(doors).flatten());
        data.extend(masks);
        Ok(packet(header, &data))
    }
}
type V3 = [f64; 3];
