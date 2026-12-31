//! What is dug into the ground: tunnels' mouths, galleries, quays and retaining walls, square by square, each with the land it needs
//! round it in place of the map's (crates/works makes both, off the frame's thread).
use crate::build::What;
use crate::camera::TileId;
use crate::cut::Holes;
use crate::land::{DEEPEST, SIDE};
use crate::layers::Layer;
use crate::scenery::Told;
use crate::world::{Kind, Pass, Program, Solid, Stage, When, World};
use glam::{DVec2, DVec3};
use kante_works::dug::{self, Dug, Heights, Vertex, ROOM};
use rustc_hash::FxHashMap;
use std::ops::Range;
use std::sync::Arc;

const ZOOM: u8 = dug::LEVEL as u8;
/// Metres from the eye within which there is any of it, where data or the battery have to last, and within which there are
/// underpasses.
const REACH: f64 = 2600.;
const LEAN: f64 = 1200.;
const SMALL: f64 = 1300.;
/// Metres above and below its middle a square that is not known yet may reach: a cliff may stand in it.
const ROUND: f64 = 250.;
/// Squares that are made at a time, and how many are kept.
const MADE: usize = 3;
const KEPT: usize = 120;
/// Seconds it takes to rise out of the land.
const GROWS: f64 = 0.3;

/// Whose land a square was made on, at its corners.
type Under = [Option<TileId>; 4];
struct Square {
    place: DVec2,
    ends: [DVec3; 2],
    solid: Solid,
    runs: [Range<u32>; dug::LAYERS],
    holes: Arc<Holes>,
    under: Under,
    since: f64,
}
#[derive(Default)]
struct Slot {
    /// Nothing: nothing is dug there.
    square: Option<Square>,
    is_known: bool,
    /// It is being made, on this land.
    making: Option<Under>,
    used: u64,
}
struct Shown {
    square: TileId,
    at: Option<u32>,
    /// A place for each piece of the ground.
    laid: Vec<u32>,
    has_small: bool,
}

#[derive(Default)]
pub struct Works {
    told: Told,
    slots: FxHashMap<TileId, Slot>,
    shown: Vec<Shown>,
    /// What needs no picture, and what has the ground's on it.
    programs: Option<[Program; 2]>,
    frame: u64,
    waits: usize,
}

/// It runs where the tiles are built.
pub(crate) fn read(ask: &[u8]) -> Option<Vec<u8>> {
    let made = Dug::new(&bincode::deserialize(ask).ok()?);
    (!made.is_empty()).then(|| made.pack())
}

const fn at(format: wgpu::VertexFormat, offset: u64, shader_location: u32) -> wgpu::VertexAttribute {
    wgpu::VertexAttribute { format, offset, shader_location }
}
/// (`dug::Vertex`; the tone is the byte after the way it looks)
const CORNER: [wgpu::VertexAttribute; 6] = [
    at(wgpu::VertexFormat::Sint16x4, 0, 0),
    at(wgpu::VertexFormat::Snorm8x4, 8, 1),
    at(wgpu::VertexFormat::Uint8x4, 8, 2),
    at(wgpu::VertexFormat::Snorm8x4, 12, 3),
    at(wgpu::VertexFormat::Sint16x2, 16, 4),
    at(wgpu::VertexFormat::Sint16x2, 20, 5),
];

fn programs(stage: &Stage) -> [Program; 2] {
    ["dug", "laid"].map(|name| {
        let is_laid = name == "laid";
        stage.program(Kind {
            name,
            shader: wgpu::include_wgsl!("dug.wgsl"),
            entries: if is_laid {
                ["dugVertex", "laidFragment", "laidDistance"]
            } else {
                ["dugVertex", "dugFragment", "dugDistance"]
            },
            corner: wgpu::VertexBufferLayout {
                array_stride: size_of::<Vertex>() as u64,
                step_mode: wgpu::VertexStepMode::Vertex,
                attributes: &CORNER,
            },
            when: When::Solid,
            has_image: is_laid,
        })
    })
}

impl Works {
    /// What a square is to be made of. - Returns: nothing where there is nothing to dig
    fn ask(world: &World, square: TileId) -> Option<Vec<u8>> {
        let (corner, side) = square.square();
        let middle = corner + side / 2.;
        let works = world.eye.ways()?.at(middle)?;
        let room = side / 2. / kante_works::metre(middle.y) + ROOM;
        let (tunnels, shores) = (works.tunnels.round(middle, room), works.shores.round(middle, room));
        let is_near = |(_, ring): &&(f64, Vec<DVec2>)| {
            let ring = ring.iter().map(|p| (kante_works::mercator(*p) - middle).abs().max_element());
            ring.fold(f64::INFINITY, f64::min) < room * kante_works::metre(middle.y)
        };
        let lowered: Vec<_> = works.lowered.iter().filter(is_near).cloned().collect();
        if tunnels.file.fronts.is_empty()
            && tunnels.file.roofs.is_empty()
            && shores.walls.is_empty()
            && lowered.is_empty()
        {
            return None;
        }
        let all = f64::from(1 << DEEPEST) * SIDE as f64;
        let square = [ZOOM.into(), square.x, square.y];
        // (where it is not known it is not seen either; once it is, the square is made again)
        let plane = world.eye.plane();
        let land = Heights::new(square, all, |p| world.eye.ground(p).unwrap_or(plane));
        bincode::serialize(&dug::Ask { square, tunnels, shores, lowered, land }).ok()
    }
    /// The squares in sight, and how far away each is; the nearest first.
    fn look(&self, world: &World, reach: f64) -> Vec<(TileId, f64)> {
        let camera = world.eye.camera;
        let eye = camera.middle + camera.eye().truncate() / camera.world();
        let here = TileId::at(eye, ZOOM);
        let side = here.square().1;
        let across = (reach * kante_works::metre(eye.y) / side).ceil() as i64;
        let last = (1_i64 << ZOOM) - 1;
        let mut out = vec![];
        for (dy, dx) in (-across..=across).flat_map(|y| (-across..=across).map(move |x| (y, x))) {
            let [x, y] = [i64::from(here.x) + dx, i64::from(here.y) + dy].map(|v| v.clamp(0, last) as u32);
            let square = TileId { z: ZOOM, x, y };
            let place = square.square().0 + side / 2.;
            let slot = self.slots.get(&square);
            if slot.is_some_and(|s| s.is_known && s.square.is_none()) {
                continue;
            }
            let ends = slot.and_then(|s| s.square.as_ref()).map_or_else(
                || {
                    let half = DVec2::splat(side / 2. / kante_works::metre(place.y));
                    let ground = world.eye.ground(place).unwrap_or(world.eye.plane());
                    [(-half).extend(ground - ROUND), half.extend(ground + ROUND)]
                },
                |s| s.ends,
            );
            let from = world.eye.metres(place).inverse().transform_point3(camera.eye());
            let away = (from - from.clamp(ends[0], ends[1])).length();
            if away < reach && world.eye.sees(place, ends) {
                out.push((square, away));
            }
        }
        out.sort_by(|a, b| a.1.total_cmp(&b.1));
        out
    }
    fn squares(&self) -> impl Iterator<Item = (&Shown, &Square)> {
        self.shown.iter().filter_map(|s| Some((s, self.slots.get(&s.square)?.square.as_ref()?)))
    }
}

impl Layer for Works {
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
        if what != What::Dug {
            return;
        }
        let slot = self.slots.entry(id).or_default();
        let since = slot.square.as_ref().map_or(now, |s| s.since);
        let (corner, side) = id.square();
        let place = corner + side / 2.;
        let under = slot.making.take().unwrap_or_default();
        slot.is_known = true;
        slot.square = file.and_then(Dug::unpack).map(|d| {
            let unit = [d.step as f32, d.base as f32, 0., 0.];
            Square {
                place,
                ends: [d.low.as_dvec3() - 1., d.high.as_dvec3() + 1.],
                solid: stage.large_solid(bytemuck::cast_slice(&d.vertices), &d.indices, bytemuck::cast_slice(&unit)),
                holes: Arc::new(Holes::new(place, &d.holes)),
                runs: d.runs,
                under,
                since,
            }
        });
    }

    fn stand(&mut self, world: &mut World<'_>) -> bool {
        self.frame += 1;
        self.shown.clear();
        self.waits = 0;
        if world.quiet || !world.eye.has_land() || world.rise <= 0. {
            return false;
        }
        let reach = if self.told.lean { LEAN } else { REACH };
        let mut moves = false;
        for (id, away) in self.look(world, reach) {
            let making = self.slots.values().filter(|s| s.making.is_some()).count();
            let slot = self.slots.entry(id).or_default();
            slot.used = self.frame;
            let (corner, side) = id.square();
            let corners = [(0.01, 0.01), (0.99, 0.01), (0.01, 0.99), (0.99, 0.99)];
            let under = corners.map(|(x, y)| world.eye.under(corner + DVec2::new(x, y) * side));
            // (it is made on the land as the map has it at best, and again once that is known in another corner of it)
            let is_best = |u: &Option<TileId>| u.is_some_and(|t| t.z == DEEPEST);
            let is_better = |s: &Square| under.iter().zip(&s.under).any(|(new, old)| is_best(new) && !is_best(old));
            let is_new = !slot.is_known || slot.square.as_ref().is_some_and(is_better);
            if is_new && slot.making.is_none() {
                let has_ways = world.eye.ways().is_some_and(|w| w.at(corner + side / 2.).is_some());
                if under.iter().any(is_best) && has_ways && making < MADE {
                    match Self::ask(world, id) {
                        Some(ask) => {
                            slot.making = Some(under);
                            world.make_from(What::Dug, id, ask);
                        }
                        None => slot.is_known = true,
                    }
                }
                self.waits += usize::from(!slot.is_known);
            }
            let Some(s) = &slot.square else { continue };
            let t = if world.calm { 1. } else { ((world.now - s.since) / GROWS).clamp(0., 1.) };
            moves |= t < 1.;
            let lift = world.rise * t * t * (3. - 2. * t);
            let at = world.stand(s.place, s.ends, lift, reach);
            let laid = world.lie(s.place, s.ends, lift, reach);
            if at.is_none() && laid.is_empty() {
                continue;
            }
            world.leave(&s.holes);
            self.shown.push(Shown { square: id, at, laid, has_small: away < SMALL });
        }
        if !self.shown.is_empty() && self.programs.is_none() {
            self.programs = Some(programs(world.stage));
        }
        self.forget(KEPT);
        moves
    }

    fn solid(&self, pass: &mut Pass<'_, '_>) {
        let Some([bare, laid]) = &self.programs else { return };
        let [solid, land, small] = [dug::Layer::Solid, dug::Layer::Laid, dug::Layer::Small].map(|l| l as usize);
        pass.with(bare);
        for (shown, s) in self.squares() {
            let Some(at) = shown.at else { continue };
            pass.at(at);
            for run in [Some(solid), shown.has_small.then_some(small)].into_iter().flatten() {
                if !s.runs[run].is_empty() {
                    pass.part(&s.solid, s.runs[run].clone(), 1);
                }
            }
        }
        pass.with(laid);
        for (shown, s) in self.squares() {
            for at in &shown.laid {
                pass.at(*at);
                pass.part(&s.solid, s.runs[land].clone(), 1);
            }
        }
    }

    /// For measuring, `dug`: squares drawn and still to be made, and triangles.
    fn tell(&self, part: &str) -> Option<String> {
        let triangles: usize = self.squares().flat_map(|(_, s)| &s.runs).map(|r| r.len() / 3).sum();
        let state = serde_json::json!({ "squares": self.shown.len(), "waits": self.waits, "triangles": triangles });
        (part == "dug").then(|| state.to_string())
    }
    fn trim(&mut self) {
        self.forget(0);
    }
}
impl Works {
    /// Those not seen for the longest time go.
    fn forget(&mut self, most: usize) {
        let old = |s: &Slot| s.used < self.frame && s.making.is_none();
        let mut kept: Vec<_> = self.slots.iter().map(|(id, s)| (s.used, *id)).collect();
        if kept.len() > most {
            kept.sort_unstable_by_key(|(used, id)| (std::cmp::Reverse(*used), id.x, id.y));
            let gone: Vec<_> = kept.split_off(most).into_iter().filter(|(_, id)| old(&self.slots[id])).collect();
            gone.iter().for_each(|(_, id)| drop(self.slots.remove(id)));
        }
    }
}

#[cfg(test)]
mod tests;
