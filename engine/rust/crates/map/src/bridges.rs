//! Bridges on the tilted map, square by square: the long ones, which are seen from far away, and the others (crates/works makes
//! both, off the frame's thread). A landmark's model takes the place of those it stands for.
use crate::build::What;
use crate::camera::TileId;
use crate::land::{DEEPEST, SIDE};
use crate::layers::Layer;
use crate::scenery::Told;
use crate::world::{Kind, Pass, Program, Solid, Stage, When, World};
use glam::DVec2;
use kante_works::bridge::{self, Ask, Mesh, ModelEnd, Mouth, Vertex, LEVEL};
use kante_works::dug::Heights;
use kante_works::{tunnel, Rect};
use rustc_hash::{FxHashMap, FxHashSet};
use serde::{Deserialize, Serialize};
use std::ops::Range;

const ZOOM: u8 = LEVEL as u8;
/// Metres from the eye within which there are the long ones and the others; and where data or the battery have to last.
const REACH: [f64; 2] = [6000., 1800.];
const LEAN: [f64; 2] = [3500., 1000.];
/// From here on a square is made with all it has (`Ask::whole`): its parapets are seen within 1800 m (shaders/bridges.slang).
const WHOLE: f64 = 2300.;
const NEAR: f64 = 1800.;
/// Railings, and how a road goes over into the land.
const VEIL: f64 = 1100.;
/// Metres below a square's lowest deck its piers may stand.
const PIERS: f64 = 60.;
/// Metres round a square of what may meet something in it, and of the land that it stands on.
const ROOM: f64 = 300.;
const FOOT: f64 = 120.;
/// How many heights of the land are taken together, some 50 m: those near a bridge.
const PART: i32 = 8;
/// Metres the map's land may be off (`Ask::rough`).
const ROUGH: f64 = 2.;
/// Squares that are made at a time, and how many are kept.
const MADE: usize = 2;
const KEPT: usize = 90;
/// Seconds it takes to rise out of the land.
const GROWS: f64 = 0.3;

/// Whose land a square was made on, at its corners and in its middle: how deep a tile; 0: none.
type Under = [u8; 5];
struct Square {
    place: DVec2,
    solid: Solid,
    /// (without what is on the chip)
    mesh: Mesh,
    under: Under,
    whole: bool,
    since: f64,
}
#[derive(Default)]
struct Slot {
    /// Nothing: it has none of these.
    square: Option<Square>,
    is_known: bool,
    /// It is being made, on this land, and whole.
    making: Option<(Under, bool)>,
    used: u64,
}
struct Shown {
    key: TileId,
    at: u32,
    /// Which of the mesh's runs.
    runs: Vec<usize>,
    /// Over pictures from the air: a place for each block of it and piece of the ground.
    laid: Vec<(u32, [Range<u32>; 2])>,
    has_near: bool,
    has_veil: bool,
}
/// What there is to look at: which square, where, and how far away.
struct Seen {
    key: TileId,
    place: DVec2,
    away: f64,
    is_seen: bool,
}

#[derive(Default)]
pub struct Bridges {
    told: Told,
    /// By square; `z`: 1, its long ones, or 0, the others.
    slots: FxHashMap<TileId, Slot>,
    shown: Vec<Shown>,
    programs: Option<Programs>,
    over_photos: bool,
    frame: u64,
    waits: usize,
}
struct Programs {
    solid: Program,
    /// On top it has the ground's picture.
    photo: Program,
    laid: Program,
    veil: Program,
}

/// All that a square is made of, for a job of its own.
#[derive(Serialize, Deserialize)]
struct Job {
    square: bridge::Square,
    is_long: bool,
    whole: bool,
    swaps: FxHashSet<u32>,
    ends: FxHashMap<(u32, usize), ModelEnd>,
    mouths: Vec<Mouth>,
    index: bridge::Index,
    tunnels: tunnel::Index,
    land: Heights,
}

/// It runs where the tiles are built.
pub(crate) fn read(job: &[u8]) -> Option<Vec<u8>> {
    let Job { square, is_long, whole, swaps, ends, mouths, index, tunnels, land } = bincode::deserialize(job).ok()?;
    let land = |p: DVec2| land.known(p);
    let ask = Ask {
        square,
        is_long,
        whole,
        swaps,
        without: FxHashSet::default(),
        ends: &ends,
        tunnels: Some(&tunnels),
        rough: ROUGH,
        mouths,
        land: &land,
    };
    let made = Mesh::new(&index, &ask);
    (!made.is_empty()).then(|| made.pack())
}

const fn at(format: wgpu::VertexFormat, offset: u64, shader_location: u32) -> wgpu::VertexAttribute {
    wgpu::VertexAttribute { format, offset, shader_location }
}
/// (`bridge::Vertex`; the tone is the byte after the way it looks)
const CORNER: [wgpu::VertexAttribute; 4] = [
    at(wgpu::VertexFormat::Sint16x4, 0, 0),
    at(wgpu::VertexFormat::Snorm8x4, 8, 1),
    at(wgpu::VertexFormat::Uint8x4, 8, 2),
    at(wgpu::VertexFormat::Sint16x2, 12, 3),
];

impl Programs {
    fn new(stage: &Stage) -> Self {
        let one = |name, fragment, distance, when, has_image| {
            stage.program(Kind {
                name,
                shader: wgpu::include_wgsl!("bridges.wgsl"),
                entries: ["bridgeVertex", fragment, distance],
                corner: wgpu::VertexBufferLayout {
                    array_stride: size_of::<Vertex>() as u64,
                    step_mode: wgpu::VertexStepMode::Vertex,
                    attributes: &CORNER,
                },
                when,
                has_image,
            })
        };
        Self {
            solid: one("bridges", "bridgeFragment", "bridgeDistance", When::Solid, false),
            photo: one("bridges over photos", "photoFragment", "photoDistance", When::Solid, true),
            laid: one("bridges' ends", "laidFragment", "bridgeDistance", When::Over, false),
            veil: one("railings", "veilFragment", "bridgeDistance", When::Over, false),
        }
    }
}

impl Bridges {
    /// What a square is to be made of.
    fn ask(world: &World, key: TileId, whole: bool) -> Option<Vec<u8>> {
        let (square, is_long) = ([key.x, key.y], key.z == 1);
        let (corner, side) = TileId { z: ZOOM, ..key }.square();
        let middle = corner + side / 2.;
        let works = world.eye.ways()?.at(middle)?;
        let index = works.bridges.round(square, ROOM)?;
        let mouths = works.mouths.0.get(&square).filter(|_| whole).cloned().unwrap_or_default();
        let pieces = works.bridges.cells[&square].pieces.iter().map(|i| works.bridges.file.pieces[*i].id);
        let of_models = |id: &u32| works.modelled.contains_key(id);
        let swaps: FxHashSet<u32> = pieces.chain(mouths.iter().map(|m| m.house)).filter(of_models).collect();
        let ends = works.ends.iter().filter(|((id, _), _)| swaps.contains(id)).map(|(k, e)| (*k, e.clone())).collect();
        let all = f64::from(1 << DEEPEST) * SIDE as f64;
        // (only near them: the rest would be the most of it)
        let near = works.bridges.under(square, all / f64::from(PART));
        let metre = kante_works::metre(middle.y);
        let rect: Rect = works.bridges.cells[&square].rect.wider(FOOT * metre);
        let land = Heights::near(rect, all, (PART, &near), |p| world.eye.ground(p));
        let tunnels = works.tunnels.round(middle, side / 2. / metre + ROOM);
        bincode::serialize(&Job { square, is_long, whole, swaps, ends, mouths, index, tunnels, land }).ok()
    }

    /// The squares round the eye that have bridges, the nearest first.
    fn look(world: &World, reach: [f64; 2]) -> Vec<Seen> {
        let camera = world.eye.camera;
        let eye = camera.middle + camera.eye().truncate() / camera.world();
        let here = TileId::at(eye, ZOOM);
        let side = here.square().1;
        // (a bridge may well go on beyond its square)
        let across = (reach[0] * kante_works::metre(eye.y) / side).ceil() as i64 + 1;
        let last = (1_i64 << ZOOM) - 1;
        let mut out = vec![];
        let Some(ways) = world.eye.ways() else { return out };
        for (dy, dx) in (-across..=across).flat_map(|y| (-across..=across).map(move |x| (y, x))) {
            let [x, y] = [i64::from(here.x) + dx, i64::from(here.y) + dy].map(|v| v.clamp(0, last) as u32);
            let place = TileId { z: ZOOM, x, y }.square().0 + side / 2.;
            let Some(cell) = ways.at(place).and_then(|w| w.bridges.cells.get(&[x, y])) else { continue };
            let metre = kante_works::metre(place.y);
            let round = |p: DVec2| (p - place) / metre * DVec2::new(1., -1.);
            let (a, b) = (round(cell.rect.low), round(cell.rect.high));
            let ends = [a.min(b).extend(cell.low - PIERS) - 30., a.max(b).extend(cell.high) + 30.];
            let from = world.eye.metres(place).inverse().transform_point3(camera.eye());
            let away = (from - from.clamp(ends[0], ends[1])).length();
            let is_seen = away < reach[0] && world.eye.sees(place, ends);
            for z in (0..2_u8).filter(|z| away < reach[usize::from(*z == 0)]) {
                out.push(Seen { key: TileId { z, x, y }, place, away, is_seen });
            }
        }
        out.sort_by(|a, b| a.away.total_cmp(&b.away));
        out
    }

    /// The pieces of the ground in sight over which all bridges stand: there the map's own lines of them go. Where the short ones
    /// are too far away the long ones are enough.
    fn bridged(world: &World, states: &FxHashMap<TileId, State>) -> FxHashSet<TileId> {
        let is_bridged = |square: TileId| {
            let (corner, side) = square.square();
            let works = world.eye.ways().and_then(|w| w.at(corner + side / 2.));
            let [others, long] = [0, 1].map(|z| states.get(&TileId { z, ..square }).copied());
            works.is_some_and(|w| !w.bridges.cells.contains_key(&[square.x, square.y]))
                || match (long, others) {
                    (None | Some(State::Waits), _) | (_, Some(State::Waits)) => false,
                    (Some(long), None) => long == State::Stands,
                    _ => true,
                }
        };
        let mut known = FxHashMap::default();
        let mut all = |c: &TileId| {
            let down = ZOOM.saturating_sub(c.z);
            let first = if c.z > ZOOM { c.up_to(ZOOM) } else { TileId { z: ZOOM, x: c.x << down, y: c.y << down } };
            let mut squares = (0..1 << down).flat_map(|y| (0..1 << down).map(move |x| (x, y)));
            squares.all(|(x, y)| {
                let square = TileId { z: ZOOM, x: first.x + x, y: first.y + y };
                *known.entry(square).or_insert_with(|| is_bridged(square))
            })
        };
        // (what is larger lies too far away)
        world.cells.iter().filter(|c| c.z + 2 >= ZOOM && all(c)).copied().collect()
    }
    fn squares(&self) -> impl Iterator<Item = (&Shown, &Square)> {
        self.shown.iter().filter_map(|s| Some((s, self.slots.get(&s.key)?.square.as_ref()?)))
    }
}

/// Of a square within reach.
#[derive(Clone, Copy, PartialEq, Eq)]
enum State {
    Waits,
    /// It has none of these.
    Empty,
    Stands,
}

impl Layer for Bridges {
    fn update(&mut self, json: &str) -> bool {
        Told::read(json).map(|told| self.told = told).is_some()
    }
    fn draw(&mut self, _: &mut crate::layers::Frame<'_>) -> bool {
        false
    }
    fn hit(&self, _: DVec2) -> Option<String> {
        None
    }

    fn made(&mut self, what: What, id: TileId, file: Option<&[u8]>, stage: &Stage, now: f64) {
        if what != What::Bridges {
            return;
        }
        let slot = self.slots.entry(id).or_default();
        let since = slot.square.as_ref().map_or(now, |s| s.since);
        let (under, whole) = slot.making.take().unwrap_or_default();
        slot.is_known = true;
        slot.square = file.and_then(Mesh::unpack).map(|mut mesh| {
            let unit = [mesh.step as f32, mesh.base as f32, 0., 0.];
            let (vertices, indices) = (std::mem::take(&mut mesh.vertices), std::mem::take(&mut mesh.indices));
            let solid = stage.large_solid(bytemuck::cast_slice(&vertices), &indices, bytemuck::cast_slice(&unit));
            let (corner, side) = TileId { z: ZOOM, ..id }.square();
            Square { place: corner + side / 2., solid, mesh, under, whole, since }
        });
    }

    fn stand(&mut self, world: &mut World<'_>) -> bool {
        self.frame += 1;
        self.shown.clear();
        (self.waits, self.over_photos) = (0, world.photos.is_some());
        if world.quiet || !world.eye.has_land() || world.rise <= 0. {
            return false;
        }
        let reach = if self.told.lean { LEAN } else { REACH };
        let making = self.slots.values().filter(|s| s.making.is_some()).count();
        let mut is_busy = making >= MADE;
        let (mut moves, mut states) = (false, FxHashMap::default());
        for seen in Self::look(world, reach) {
            let slot = self.slots.entry(seen.key).or_default();
            if seen.is_seen {
                slot.used = self.frame;
                let half = kante_works::metre(seen.place.y) * 700.;
                let corners = [(0., 0.), (-1., -1.), (1., -1.), (-1., 1.), (1., 1.)];
                let at = |(x, y): (f64, f64)| world.eye.under(seen.place + DVec2::new(x, y) * half);
                let under = corners.map(|c| at(c).map_or(0, |t| t.z));
                let (whole, has_land) = (seen.away < WHOLE, under.iter().any(|z| *z > 0));
                // (again once more of it is seen, or its land is known better)
                let is_better =
                    |s: &Square| whole && !s.whole || under.iter().zip(&s.under).any(|(new, old)| new > old);
                let is_new = !slot.is_known || slot.square.as_ref().is_some_and(is_better);
                if is_new && has_land && slot.making.is_none() && !is_busy {
                    let whole = whole || slot.square.as_ref().is_some_and(|s| s.whole);
                    if let Some(job) = Self::ask(world, seen.key, whole) {
                        slot.making = Some((under, whole));
                        // (one a frame: to say what it is made of takes a while, too)
                        is_busy = true;
                        moves = true;
                        world.make_from(What::Bridges, seen.key, job);
                    }
                }
                self.waits += usize::from(!slot.is_known && has_land);
            }
            let Some(s) = &slot.square else {
                states.insert(seen.key, if slot.is_known { State::Empty } else { State::Waits });
                continue;
            };
            let t = if world.calm { 1. } else { ((world.now - s.since) / GROWS).clamp(0., 1.) };
            moves |= t < 1.;
            let lift = world.rise * t * t * (3. - 2. * t);
            states.insert(seen.key, if lift > 0.5 { State::Stands } else { State::Waits });
            let (metres, reach) = (|p: glam::Vec3| p.as_dvec3(), reach[usize::from(seen.key.z == 0)]);
            let ends = [metres(s.mesh.low) - 1., metres(s.mesh.high) + 1.];
            let Some(at) = world.stand(s.place, ends, lift, reach) else { continue };
            // (pixels a metre has that is one away)
            let own = [(world.eye.camera.far() * world.ratio) as f32, 0., 0., 0.];
            world.own(at, own);
            let key = |id: u32| world.eye.ways()?.at(s.place)?.modelled.get(&id).copied();
            let runs = s.mesh.shown(|id| key(id).is_some_and(|k| world.is_replaced(k)));
            let mut laid = vec![];
            for b in runs.iter().filter(|_| self.over_photos).flat_map(|r| &s.mesh.blocks[*r]) {
                for at in world.lie(s.place, [metres(b.low) - 1., metres(b.high) + 1.], lift, reach) {
                    world.own(at, own);
                    laid.push((at, b.parts.clone()));
                }
            }
            let (has_near, has_veil) = (seen.away < NEAR, seen.away < VEIL);
            self.shown.push(Shown { key: seen.key, at, runs, laid, has_near, has_veil });
        }
        world.stage.bridged = Self::bridged(world, &states);
        if !self.shown.is_empty() && self.programs.is_none() {
            self.programs = Some(Programs::new(world.stage));
        }
        self.forget(KEPT);
        moves
    }

    fn solid(&self, pass: &mut Pass<'_, '_>) {
        let Some(programs) = &self.programs else { return };
        pass.with(if self.over_photos { &programs.photo } else { &programs.solid });
        for (shown, s) in self.squares() {
            let mut draw = |at: u32, parts: &[Range<u32>]| {
                pass.at(at);
                let some = parts.iter().take(1 + usize::from(shown.has_near));
                some.filter(|p| !p.is_empty()).for_each(|p| pass.part(&s.solid, p.clone(), 1));
            };
            if self.over_photos {
                shown.laid.iter().for_each(|(at, parts)| draw(*at, parts));
            } else {
                shown.runs.iter().for_each(|r| draw(shown.at, &s.mesh.runs[*r]));
            }
        }
    }
    fn over(&self, pass: &mut Pass<'_, '_>) {
        let Some(programs) = &self.programs else { return };
        for (program, layer) in [(&programs.laid, bridge::Layer::Laid), (&programs.veil, bridge::Layer::Veil)] {
            pass.with(program);
            let is_there = |s: &Shown| if layer == bridge::Layer::Laid { s.has_near } else { s.has_veil };
            for (shown, s) in self.squares().filter(|(s, _)| is_there(s)) {
                pass.at(shown.at);
                let parts = shown.runs.iter().map(|r| &s.mesh.runs[*r][layer as usize]);
                parts.filter(|p| !p.is_empty()).for_each(|p| pass.part(&s.solid, p.clone(), 1));
            }
        }
    }

    /// For measuring, `bridges`: squares drawn and still to be made, triangles, and pieces of the ground without lines of them.
    fn tell(&self, part: &str) -> Option<String> {
        let of = |(shown, s): (&Shown, &Square)| -> usize {
            shown.runs.iter().flat_map(|r| &s.mesh.runs[*r]).map(|r| r.len() / 3).sum()
        };
        let triangles: usize = self.squares().map(of).sum();
        let state = serde_json::json!({ "squares": self.shown.len(), "waits": self.waits, "triangles": triangles });
        (part == "bridges").then(|| state.to_string())
    }
    fn trim(&mut self) {
        self.forget(0);
    }
}
impl Bridges {
    /// Those not seen for the longest time go.
    fn forget(&mut self, most: usize) {
        let mut kept: Vec<_> =
            self.slots.iter().filter(|(_, s)| s.making.is_none()).map(|(k, s)| (s.used, *k)).collect();
        if kept.len() > most {
            kept.sort_unstable_by_key(|(used, k)| (std::cmp::Reverse(*used), k.z, k.x, k.y));
            for (_, key) in kept.split_off(most).into_iter().filter(|(used, _)| *used < self.frame) {
                self.slots.remove(&key);
            }
        }
    }
}

#[cfg(test)]
mod tests;
