//! swisstopo's buildings on the land: which files of them are wanted, where each stands, and what is drawn of them. The
//! files themselves are read in crates/house.
use crate::build::What;
use crate::camera::{lon_lat, mercator, TileId};
use crate::land::Eye;
use crate::layers::Layer;
use crate::world::{ramp, Kind, Pass, Program, Solid, Stage, When, World};
use glam::{DVec2, DVec3};
use kante_house::cells::{self, Cell, Dataset};
use kante_house::mesh::{self, House, HOUSES};
use kante_house::tile::{self, File};
use rustc_hash::{FxHashMap, FxHashSet};
use serde::Deserialize;

/// Metres from the middle of the map to where they end, at zoom 16; further out it is more, between two bounds.
const RADIUS: f64 = 1100.;
const RADII: [f64; 2] = [420., 1500.];
/// So many cells at a time, those that are larger than so many points.
const CELLS: usize = 64;
const LEAST: f64 = 36.;
/// Where data or the battery have to last: metres, and cells.
const LEAN: (f64, usize) = (300., 12);
const TRIANGLES: u32 = 320_000;
/// Files on their way at a time.
const FETCHED: usize = 6;
/// Cells and bytes that are kept, those that are not seen too.
const KEPT: (usize, usize) = (140, 28 << 20);
/// Seconds a house takes to grow.
const GROWS: f64 = 0.45;
/// The base of one that is not there now (shaders/houses.slang).
const GONE: f32 = 1e6;
/// Metres a wall goes down into the ground, which is not flat under it.
const SKIRT: f64 = 15.;

/// What the host says of what stands on the land, all of it each time.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[serde(default, deny_unknown_fields)]
struct Told {
    houses: bool,
    /// How much of them this device can draw in time, up to 1.
    much: f64,
    /// Data or the battery have to last.
    lean: bool,
    /// The buildings (by swisstopo's identifier) in whose place the host has something of its own.
    gone: Vec<String>,
    /// The outlines, longitude and latitude, of what the host shows under the ground: no house stands over it.
    open: Vec<Vec<[f64; 2]>>,
}
impl Default for Told {
    fn default() -> Self {
        Self { houses: false, much: 1., lean: false, gone: vec![], open: vec![] }
    }
}

struct Part {
    solid: Solid,
    houses: Vec<House>,
    /// Metres above the sea each house stands at, or `GONE`.
    bases: Vec<f32>,
}
struct Block {
    /// What everything in it is measured from.
    place: DVec2,
    parts: Vec<Part>,
    /// Its west, south, east and north end, metres.
    ends: [f64; 4],
    /// The elevation tiles its houses stand on, and for how many times the host said what is gone.
    stands: Option<([Option<TileId>; 4], u32)>,
    /// The lowest and the highest it reaches, metres above the sea; `None`: the land under it has not come yet.
    span: Option<[f64; 2]>,
    /// When it was first seen.
    since: Option<f64>,
    triangles: u32,
    bytes: usize,
    used: u64,
}

struct Shown {
    cell: Cell,
    at: u32,
    lift: f64,
}

/// A cell in sight: how far away it is, metres.
struct Seen {
    cell: Cell,
    far: f64,
    /// How much of its height it has, near where houses end.
    share: f64,
}

#[derive(Default)]
pub struct Houses {
    told: Told,
    /// Counts what the host says.
    version: u32,
    gone: FxHashSet<u64>,
    /// In whose place another layer has something.
    replaced: crate::world::Replaced,
    open: Vec<Vec<DVec2>>,
    /// The tilesets, once the first file has named them, and what each says.
    sets: Option<Vec<(String, Option<Option<Dataset>>)>>,
    datasets: Vec<Dataset>,
    /// `None`: there are no buildings there.
    blocks: FxHashMap<Cell, Option<Block>>,
    /// Those a coarser dataset has the buildings of.
    covered: FxHashSet<Cell>,
    program: Option<Program>,
    /// What is drawn, the nearest first.
    shown: Vec<Shown>,
    /// Cells in sight whose files have not come yet.
    waits: usize,
    frame: u64,
}

fn root() -> String {
    format!("{}tileset.json", cells::BASE)
}
fn id(c: Cell) -> TileId {
    TileId { z: c.dataset, x: c.x, y: c.y }
}

/// The buildings of a file, ready to be drawn; it runs where the tiles are built.
pub fn read(file: &[u8]) -> Option<Vec<u8>> {
    let file = File::read(file)?;
    let place = file.middle();
    let mut out: Vec<u8> = place.iter().flat_map(|v| v.to_le_bytes()).collect();
    out.extend(mesh::pack(&mesh::parts(&file.at(place)?)));
    Some(out)
}

fn block(bytes: &[u8], stage: &Stage) -> Option<Block> {
    let (place, parts) = bytes.split_at_checked(16)?;
    let [lon, lat] = [&place[..8], &place[8..]].map(|b| f64::from_le_bytes(b.try_into().unwrap_or_default()));
    let mut out = Block {
        place: mercator(lon, lat),
        parts: vec![],
        ends: [f64::MAX, f64::MAX, f64::MIN, f64::MIN],
        stands: None,
        span: None,
        since: None,
        triangles: 0,
        bytes: 0,
        used: 0,
    };
    for p in mesh::unpack(parts)? {
        let bases = vec![GONE; HOUSES];
        let solid = stage.solid(p.vertices, p.indices, p.count, bytemuck::cast_slice(&bases));
        out.triangles += p.count / 3;
        for [w, s, e, n] in p.houses.iter().map(|h| h.ends.map(f64::from)) {
            let [w0, s0, e0, n0] = out.ends;
            out.ends = [w0.min(w), s0.min(s), e0.max(e), n0.max(n)];
        }
        out.bytes += p.vertices.len() + p.indices.len() + bases.len() * 4;
        out.parts.push(Part { solid, houses: p.houses, bases });
    }
    Some(out)
}

impl Block {
    /// The box all of it stands in, once the land is known: metres round its place, and above the sea.
    fn walls(&self) -> Option<[DVec3; 2]> {
        let ([w, s, e, n], [low, high]) = (self.ends, self.span?);
        Some([DVec3::new(w, s, low - SKIRT), DVec3::new(e, n, high)])
    }
    /// How much of the world, 0…1, a metre is.
    fn metre(&self) -> f64 {
        let lat = lon_lat(self.place)[1].to_radians();
        1. / (kante_house::geo::CIRCUMFERENCE * lat.cos())
    }
    /// Puts every house on the ground as it is known now: the lowest of where it meets it.
    fn stand(&mut self, eye: &Eye, gone: impl Fn(u64) -> bool, open: &[Vec<DVec2>], stage: &Stage) {
        let (metre, middle) = (self.metre(), self.place);
        let there = |[x, y]: [f32; 2]| middle + DVec2::new(x.into(), -f64::from(y)) * metre;
        self.span = None;
        for part in &mut self.parts {
            for (house, base) in part.houses.iter().zip(&mut part.bases) {
                let feet = house.feet.map(there);
                let ground = feet.iter().filter_map(|p| eye.ground(*p)).min_by(f64::total_cmp);
                let is_gone = gone(house.key) || meets(open, &feet);
                *base = ground.filter(|_| !is_gone).map_or(GONE, |g| g as f32);
                if let Some(g) = ground {
                    let top = g + f64::from(house.height);
                    self.span = Some(self.span.map_or([g, top], |[low, high]| [low.min(g), high.max(top)]));
                }
            }
            stage.values(&part.solid, bytemuck::cast_slice(&part.bases));
        }
    }
}

/// Whether a point is inside rings: in an odd number of them, so what one leaves out of another is outside.
fn holds<'a>(rings: impl IntoIterator<Item = &'a [DVec2]>, p: DVec2) -> bool {
    let crosses =
        |a: DVec2, b: DVec2| (a.y > p.y) != (b.y > p.y) && p.x < a.x + (p.y - a.y) / (b.y - a.y) * (b.x - a.x);
    let count = |r: &[DVec2]| (0..r.len()).filter(|&i| crosses(r[i], r[(i + 1) % r.len()])).count();
    rings.into_iter().map(count).sum::<usize>() % 2 == 1
}
/// Whether a house stands over an opening, or part of it: a corner of either lies in the other, or the house's middle does.
fn meets(open: &[Vec<DVec2>], feet: &[DVec2; 8]) -> bool {
    let is_open = |p: DVec2| holds(open.iter().map(Vec::as_slice), p);
    is_open(feet.iter().sum::<DVec2>() / 8.)
        || feet.iter().any(|p| is_open(*p))
        || open.iter().flatten().any(|p| holds([feet.as_slice()], *p))
}

impl Houses {
    fn wants(&self, world: &World) -> bool {
        self.told.houses && !world.quiet && world.eye.has_land() && world.rise > 0.
    }

    /// The datasets, as soon as their files are here. They do not change while the map is there.
    fn is_ready(&mut self, world: &mut World) -> bool {
        match &self.sets {
            _ if !self.datasets.is_empty() => return true,
            None => world.ask(root()),
            Some(sets) if sets.iter().all(|(_, d)| d.is_some()) => {
                self.datasets = sets.iter().filter_map(|(_, d)| d.clone().flatten()).collect();
                cells::order(&mut self.datasets);
            }
            Some(sets) => {
                sets.iter().filter(|(_, d)| d.is_none()).for_each(|(address, _)| world.ask(address.clone()));
            }
        }
        !self.datasets.is_empty()
    }

    /// The cells in sight that are worth it, the nearest first.
    fn seen(&self, eye: &Eye, radius: f64, most: usize) -> Vec<Seen> {
        let camera = eye.camera;
        let plane = eye.ground(camera.middle).unwrap_or_default();
        let mut out = vec![];
        for (cell, from) in cells::around(&self.datasets, lon_lat(camera.middle), radius) {
            let block = self.blocks.get(&cell);
            if matches!(block, Some(None)) || self.covered.contains(&cell) {
                continue;
            }
            let (place, half) = self.middle(cell);
            let known = block.and_then(|b| b.as_ref().and_then(|b| Some((b.place, b.walls()?))));
            let (place, ends) = known.unwrap_or_else(|| {
                let ground = eye.ground(place).unwrap_or(plane);
                (place, [(-half).extend(ground - half.x), half.extend(ground + half.x)])
            });
            let from_eye = eye.metres(place).inverse().transform_point3(camera.eye());
            let far = (from_eye - from_eye.clamp(ends[0], ends[1])).length();
            if 2. * half.x * camera.far() / far.max(1.) >= LEAST && eye.sees(place, ends) {
                let share = 1. - ramp(from, [radius * 0.85, radius * 1.1]);
                out.push(Seen { cell, far: if self.told.lean { from } else { far }, share });
            }
        }
        out.sort_by(|a, b| a.far.total_cmp(&b.far));
        out.truncate(most);
        out
    }
    /// The middle of a cell, and metres from there to its edges.
    fn middle(&self, cell: Cell) -> (DVec2, DVec2) {
        let [w, s, e, n] = self.datasets[usize::from(cell.dataset)].ends(cell);
        let (low, high) = (mercator(w, n), mercator(e, s));
        let metres = kante_house::geo::CIRCUMFERENCE * ((s + n) / 2.).to_radians().cos();
        ((low + high) / 2., (high - low) / 2. * metres)
    }

    fn shown(&self) -> impl Iterator<Item = (&Shown, &Block)> {
        self.shown.iter().filter_map(|s| Some((s, self.blocks.get(&s.cell)?.as_ref()?)))
    }

    /// What was not seen for the longest time goes.
    fn forget(&mut self, (most, bytes): (usize, usize)) {
        let mut kept: Vec<_> = self.blocks.iter().filter_map(|(c, b)| Some((*c, b.as_ref()?))).collect();
        kept.sort_by_key(|(_, b)| std::cmp::Reverse(b.used));
        let mut sum = 0;
        let mut old = vec![];
        for (i, (cell, b)) in kept.into_iter().enumerate() {
            sum += b.bytes;
            if b.used < self.frame && (i >= most || sum > bytes) {
                old.push(cell);
            }
        }
        old.iter().for_each(|c| drop(self.blocks.remove(c)));
    }
}

impl Layer for Houses {
    fn update(&mut self, json: &str) -> bool {
        let Ok(told) = serde_json::from_str::<Told>(json) else { return false };
        if (&told.gone, &told.open) != (&self.told.gone, &self.told.open) {
            self.version += 1;
            self.gone = told.gone.iter().map(|id| tile::key(id)).filter(|k| *k != 0).collect();
            self.open = told.open.iter().map(|r| r.iter().map(|[lon, lat]| mercator(*lon, *lat)).collect()).collect();
        }
        self.told = told;
        true
    }
    fn draw(&mut self, _: &mut crate::layers::Frame<'_>) -> bool {
        false
    }
    fn hit(&self, _: DVec2) -> Option<String> {
        None
    }

    fn file(&mut self, address: &str, file: Option<&[u8]>, _: &mut crate::art::Art, _: f64) {
        if address == root() {
            let sets = file.and_then(cells::tilesets).unwrap_or_default();
            self.sets = Some(sets.into_iter().map(|a| (a, None)).collect());
        } else if let Some((_, set)) = self.sets.iter_mut().flatten().find(|(a, _)| a == address) {
            *set = Some(file.and_then(|f| Dataset::read(address, f)));
        }
    }

    fn made(&mut self, what: What, id: TileId, file: Option<&[u8]>, stage: &Stage) {
        if what != What::Houses {
            return;
        }
        let cell = Cell { dataset: id.z, x: id.x, y: id.y };
        let block = file.and_then(|f| block(f, stage));
        if let Some(b) = &block {
            let metre = b.metre();
            for house in b.parts.iter().flat_map(|p| &p.houses) {
                let [w, s, e, n] = house.ends.map(f64::from);
                let middle = b.place + DVec2::new(w + e, -(s + n)) / 2. * metre;
                self.covered.extend(cells::finer(&self.datasets, cell, lon_lat(middle)));
            }
        }
        self.blocks.insert(cell, block);
    }

    fn stand(&mut self, world: &mut World<'_>) -> bool {
        self.frame += 1;
        self.shown.clear();
        self.waits = 0;
        if !self.wants(world) || !self.is_ready(world) {
            return false;
        }
        if *world.replaced != self.replaced {
            self.replaced.clone_from(world.replaced);
            self.version += 1;
        }
        let zoom = world.eye.camera.zoom;
        let (radius, most) = if self.told.lean {
            LEAN
        } else {
            ((RADIUS * (16. - zoom).exp2()).clamp(RADII[0], RADII[1]) * self.told.much, CELLS)
        };
        let mut grows = false;
        let mut triangles = 0;
        let mut missing = vec![];
        for Seen { cell, share, .. } in self.seen(&world.eye, radius, most) {
            let Some(Some(b)) = self.blocks.get_mut(&cell) else {
                missing.push(cell);
                continue;
            };
            b.used = self.frame;
            let ([w, s, e, n], metre) = (b.ends, b.metre());
            let corners = [(w, s), (e, s), (w, n), (e, n)];
            let corners = corners.map(|(x, y)| world.eye.under(b.place + DVec2::new(x, -y) * metre));
            let stands = Some((corners, self.version));
            if b.stands != stands {
                b.stand(
                    &world.eye,
                    |k| self.gone.contains(&k) || self.replaced.contains_key(&k),
                    &self.open,
                    world.stage,
                );
                b.stands = stands;
            }
            let Some(walls) = b.walls() else { continue };
            triangles += b.triangles;
            if share < 0.01 || f64::from(triangles) > f64::from(TRIANGLES) * self.told.much {
                continue;
            }
            let age = if world.calm { 1. } else { (world.now - *b.since.get_or_insert(world.now)) / GROWS };
            let t = age.clamp(0., 1.);
            grows |= t < 1.;
            let lift = world.rise * share * t * t * (3. - 2. * t);
            if let Some(at) = world.stand(b.place, walls, lift, radius) {
                self.shown.push(Shown { cell, at, lift });
            }
        }
        if !self.shown.is_empty() && self.program.is_none() {
            self.program = Some(world.stage.program(Kind {
                name: "houses",
                shader: wgpu::include_wgsl!("houses.wgsl"),
                entries: ["houseVertex", "houseFragment", "houseDistance"],
                corner: wgpu::VertexBufferLayout {
                    array_stride: 8,
                    step_mode: wgpu::VertexStepMode::Vertex,
                    attributes: &wgpu::vertex_attr_array![0 => Sint16x4],
                },
                when: When::Solid,
                has_image: false,
            }));
        }
        self.waits = missing.len();
        // (what a coarser file has is not asked for twice)
        missing.sort_by_key(|c| c.dataset);
        for cell in missing.into_iter().take(FETCHED) {
            world.make(What::Houses, id(cell), self.datasets[usize::from(cell.dataset)].url(cell));
        }
        self.forget(KEPT);
        grows
    }

    fn solid(&self, pass: &mut Pass<'_, '_>) {
        let Some(program) = &self.program else { return };
        pass.with(program);
        for (shown, b) in self.shown() {
            pass.at(shown.at);
            b.parts.iter().for_each(|p| pass.draw(&p.solid));
        }
    }

    /// The first building: `{"house": swisstopo's identifier, as much of it as is kept, "at": [longitude, latitude]}`.
    fn meets(&self, eye: &Eye<'_>, ray: [DVec3; 2]) -> Option<(f64, String)> {
        let mut first = None::<(f64, u64, DVec2)>;
        for (shown, b) in self.shown() {
            let back = eye.metres(b.place).inverse();
            let [from, to] = ray.map(|p| back.transform_point3(p));
            let first_in = |[low, high]: [DVec3; 2]| {
                let (a, b) = ((low - from) / (to - from), (high - from) / (to - from));
                let (enters, leaves) = (a.min(b).max_element(), a.max(b).min_element());
                (enters <= leaves && leaves > 0.).then_some(enters.max(0.))
            };
            if b.walls().and_then(first_in).is_none() {
                continue;
            }
            for (house, base) in b.parts.iter().flat_map(|p| p.houses.iter().zip(&p.bases)).filter(|h| *h.1 < GONE) {
                let ([w, s, e, n], base) = (house.ends.map(f64::from), f64::from(*base));
                let top = base + f64::from(house.height) * shown.lift;
                let Some(far) = first_in([DVec3::new(w, s, base), DVec3::new(e, n, top)]) else { continue };
                if first.is_none_or(|f| far < f.0) {
                    first = Some((far, house.key, b.place + DVec2::new(w + e, -(s + n)) / 2. * b.metre()));
                }
            }
        }
        let (far, key, at) = first?;
        let name = format!("{:08x}-{:04x}", key >> 16, key & 0xffff);
        Some((far, serde_json::json!({ "house": name, "at": lon_lat(at) }).to_string()))
    }

    /// For measuring, `state`: cells drawn and in sight without their file yet, triangles, and bytes of all that are kept.
    fn tell(&self, part: &str) -> Option<String> {
        let triangles: u32 = self.shown().map(|(_, b)| b.triangles).sum();
        let bytes: usize = self.blocks.values().flatten().map(|b| b.bytes).sum();
        let state = serde_json::json!({
            "cells": self.shown.len(), "waits": self.waits, "triangles": triangles, "bytes": bytes,
        });
        (part == "state").then(|| state.to_string())
    }

    fn trim(&mut self) {
        self.forget((0, 0));
    }
}

#[cfg(test)]
pub(crate) mod tests;
