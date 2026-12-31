//! The country's stations and stops as solid things on the land: which are near enough, how finely each piece of them is
//! drawn, and what of the houses and landmarks they stand in for. They are read and meshed in crates/station.
use crate::build::What;
use crate::camera::{mercator, TileId};
use crate::land::Eye;
use crate::landmarks::LIST;
use crate::layers::{Frame, Layer};
use crate::letters::{Letters, Setting, BORDER, EM};
use crate::world::{ramp, Kind, Pass, Program, Solid, Stage, When, World};
use glam::{DVec2, DVec3, Vec3};
use kante_house::tile;
use kante_scenery::landmark::{Entry, List};
use kante_station::detail::{lens, level, tight, Fade, FADE, MOST, REACH};
use kante_station::file::{Head, Row, HEAD};
use kante_station::land::Ground;
use kante_station::mesh::{Bounds, Carrier, Mesh, Mouth, Vertex, Words, MOUTHS};
use kante_station::rails::Rails;
use kante_station::Order;
use rustc_hash::FxHashMap;
use serde::Deserialize;
use std::ops::Range;

/// A file of the app's: its address, how far away what is in it is seen (metres), and how many bytes of meshes are kept.
struct Source {
    address: &'static str,
    reach: f64,
    kept: usize,
    /// It has no heights of its own, and lies on the land.
    on_land: bool,
}
/// Railway stations, and the stops of trams, buses and boats.
const SOURCES: [Source; 2] = [
    Source { address: "app:stations/stations.bin", reach: REACH[2], kept: 28 << 20, on_land: false },
    Source { address: "app:stations/stops.bin", reach: 800., kept: 8 << 20, on_land: true },
];
/// So many are on their way at a time.
const COMING: usize = 3;
/// How much higher than it is a station counts for what hides what (metres): the land's mesh has the platforms in it, one
/// slope with the tracks beside them. More where the land is only roughly known, but no more than the second.
const BEFORE: [f32; 2] = [1.25, 5.];
/// Metres between which the furnishings go, and the ends of tracks.
const DETAIL: [f64; 2] = [240., 300.];
const TAILS: [f64; 2] = [950., 1150.];

/// What the host says of them, all of it each time.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[serde(default, deny_unknown_fields)]
struct Told {
    stations: bool,
    /// How far away they are seen: a share of the usual, up to 1.
    much: f64,
    /// Data or the battery have to last.
    lean: bool,
}
impl Default for Told {
    fn default() -> Self {
        Self { stations: false, much: 1., lean: false }
    }
}

/// Which file, and which line of its table.
type Key = (usize, usize);

/// What is known of a file: nothing yet, its head, or its table too. (`Gone`: it cannot be had.)
#[derive(Default)]
enum Table {
    #[default]
    None,
    Head(Head),
    Here(f32, Vec<Line>),
    Gone,
}
struct Line {
    row: Row,
    place: DVec2,
    /// How much of the world, 0…1, a metre is there.
    metre: f64,
    /// swisstopo's buildings it has itself.
    own: Vec<u64>,
}

/// A landmark a line goes over on rails of its own: where, and metres round it.
struct Bridge {
    key: u64,
    place: DVec2,
    reach: f32,
}
fn bridges(list: &[u8]) -> Vec<Bridge> {
    let all = List::read(list).map(|l| l.landmarks).unwrap_or_default();
    let bridge = |e: &Entry| {
        Some(Bridge { key: tile::key(e.replaces.first()?), place: mercator(e.lon, e.lat), reach: e.rails? })
    };
    all.iter().filter_map(bridge).collect()
}

struct Standing {
    mesh: Mesh,
    solid: Solid,
    /// What is written on it, once the letters are there.
    words: Written,
    level: f64,
    rails: Rails,
    fades: Vec<Fade>,
    /// It is near enough: all of it is there at once, and the plain buildings it has itself go in the same frame.
    is_up: bool,
    began: f64,
    /// The elevation tiles it stands on.
    under: [Option<TileId>; 5],
    before: f32,
    bytes: usize,
    used: u64,
}
enum Written {
    Waits,
    /// Corners and triangles for the chip.
    Set(Vec<Letter>, Vec<u32>),
    Here(Solid),
    Nothing,
}
/// A corner of a letter: metres, where it looks, and pixels of the sheet.
#[repr(C)]
#[derive(Clone, Copy, bytemuck::Pod, bytemuck::Zeroable)]
struct Letter {
    at: [f32; 3],
    normal: [i8; 4],
    uv: [u16; 2],
}

/// Some triangles of one of them, at a place.
struct Draw {
    key: Key,
    at: u32,
    which: Range<u32>,
}
#[derive(Default)]
struct Shown {
    /// There is a picture from the air on them.
    is_photo: bool,
    faces: Vec<Draw>,
    panes: Vec<Draw>,
    wells: Vec<Draw>,
    tails: Vec<Draw>,
    glass: Vec<Draw>,
    wires: Vec<Draw>,
    /// (what they show of a station is all that is written on it)
    words: Vec<Draw>,
}
impl Shown {
    fn clear(&mut self) {
        let all =
            [&mut self.faces, &mut self.panes, &mut self.wells, &mut self.tails, &mut self.glass, &mut self.wires];
        all.into_iter().chain([&mut self.words]).for_each(Vec::clear);
    }
}

struct Programs {
    face: Program,
    /// The same with a picture from the air on it.
    photo: Program,
    pane: Program,
    well: Program,
    tail: Program,
    shadow: Program,
    glass: Program,
    wire: Program,
    word: Program,
}

/// What a station that is on its way needs besides the file, its level, and the land that is from.
type Coming = (Vec<u8>, f32, [Option<TileId>; 5]);

#[derive(Default)]
pub struct Stations {
    told: Told,
    tables: [Table; 2],
    /// The landmarks with rails of their own; `None`: not known yet.
    bridges: Option<Vec<Bridge>>,
    /// `None`: the file is damaged there.
    standing: FxHashMap<Key, Option<Standing>>,
    coming: FxHashMap<Key, Coming>,
    programs: Option<Programs>,
    shown: Shown,
    tight: f64,
    triangles: usize,
    frame: u64,
}

fn id((file, row): Key) -> TileId {
    TileId { z: file as u8, x: row as u32, y: 0 }
}
fn part(file: usize, bytes: &Range<u64>) -> String {
    format!("{}#{}-{}", SOURCES[file].address, bytes.start, bytes.end)
}

impl Table {
    /// The part of the file that is needed next.
    fn wants(&self) -> Option<Range<u64>> {
        match self {
            Self::None => Some(0..HEAD as u64),
            Self::Head(h) => Some(h.tables()),
            _ => None,
        }
    }
    fn next(&self, file: Option<&[u8]>) -> Self {
        let next = file.and_then(|f| match self {
            Self::None => Some(Self::Head(Head::read(f)?)),
            Self::Head(h) => {
                let index = h.index(f)?;
                let mut lines: Vec<Line> = (index.rows.into_iter())
                    .map(|row| Line {
                        place: mercator(row.place[0], row.place[1]),
                        metre: 1. / (kante_house::geo::CIRCUMFERENCE * row.place[1].to_radians().cos()),
                        row,
                        own: vec![],
                    })
                    .collect();
                index.own.into_iter().for_each(|(key, row)| lines[row as usize].own.push(key));
                Some(Self::Here(h.step, lines))
            }
            _ => None,
        });
        next.unwrap_or(Self::Gone)
    }
    fn lines(&self) -> &[Line] {
        match self {
            Self::Here(_, lines) => lines,
            _ => &[],
        }
    }
}
impl Line {
    /// The place so many metres from its middle.
    fn there(&self, [x, y]: [f32; 2]) -> DVec2 {
        self.place + DVec2::new(x.into(), -f64::from(y)) * self.metre
    }
    /// The bridges as near as it reaches, in its metres.
    fn carriers(&self, all: &[Bridge]) -> Vec<Carrier> {
        let carrier = |b: &Bridge| {
            let away = (b.place - self.place) / self.metre;
            Carrier { key: b.key, middle: DVec2::new(away.x, -away.y).as_vec2(), reach: b.reach }
        };
        all.iter().map(carrier).filter(|c| c.middle.length() < self.row.reach + c.reach).collect()
    }
    /// The elevation tiles under its middle and its corners.
    fn under(&self, eye: &Eye) -> [Option<TileId>; 5] {
        let r = self.row.reach;
        [[0., 0.], [-r, -r], [r, -r], [-r, r], [r, r]].map(|p| eye.under(self.there(p)))
    }
    /// What is needed besides the file to make it, and metres above the sea its heights are counted from then.
    /// `None`: the land under it is not known yet.
    fn order(&self, eye: &Eye, step: f32, on_land: bool, bridges: &[Bridge]) -> Option<(Vec<u8>, f32)> {
        let reach = self.row.reach;
        let (mut ground, mut level) = (None, self.row.level);
        if on_land {
            let metres: Option<Vec<f32>> =
                Ground::places(reach).map(|p| eye.ground(self.there(p.into())).map(|h| h as f32)).collect();
            level = metres.as_ref()?.iter().copied().fold(f32::MAX, f32::min).floor();
            ground = Some((Ground { reach, metres: metres? }, level));
        }
        Some((Order { step, reach, ground, carriers: self.carriers(bridges) }.pack(), level))
    }
}

/// Its box: metres round the middle, and above the sea.
fn ends(b: &Bounds, level: f64) -> [DVec3; 2] {
    [b.low, b.high].map(|p| p.as_dvec3() + DVec3::Z * level)
}

impl Standing {
    fn new(mut mesh: Mesh, level: f32, under: [Option<TileId>; 5], stage: &Stage) -> Self {
        let mut values = vec![[mesh.step, 0., 0., 0.]];
        let mut mouths = std::mem::take(&mut mesh.mouths);
        mouths.resize(MOUTHS, Mouth::default());
        values.extend(bytemuck::cast_slice::<Mouth, [f32; 4]>(&mouths));
        let (vertices, indices) = (std::mem::take(&mut mesh.vertices), std::mem::take(&mut mesh.indices));
        let bytes = vertices.len() * size_of::<Vertex>() + indices.len() * 4 + values.len() * 16;
        Self {
            solid: stage.large_solid(bytemuck::cast_slice(&vertices), &indices, bytemuck::cast_slice(&values)),
            words: if mesh.words.is_empty() { Written::Nothing } else { Written::Waits },
            level: level.into(),
            rails: Rails::new(std::mem::take(&mut mesh.rails)),
            fades: vec![Fade::at(None); mesh.pieces.len()],
            is_up: false,
            began: f64::NEG_INFINITY,
            under,
            before: BEFORE[0],
            bytes,
            used: 0,
            mesh,
        }
    }
    /// How far the land that is drawn stands over the rails and the platforms, at most.
    fn settle(&mut self, line: &Line, eye: &Eye) {
        let pieces = self.rails.pieces();
        let over = |[a, b]: &[Vec3; 2]| {
            let p = (*a + *b) / 2.;
            eye.ground(line.there([p.x, p.y])).map_or(0., |g| (g - self.level) as f32 - p.z)
        };
        let most = pieces.iter().step_by(pieces.len() / 64 + 1).map(over).fold(0., f32::max);
        self.before = (most + BEFORE[0] / 2.).clamp(BEFORE[0], BEFORE[1]);
    }
}

fn kind<'a>(name: &'a str, vertex: &'a str, fragment: &'a str, distance: Option<&'a str>) -> Kind<'a> {
    const CORNER: [wgpu::VertexAttribute; 3] = wgpu::vertex_attr_array![0 => Sint16x4, 1 => Snorm8x4, 2 => Sint16x2];
    const LETTER: [wgpu::VertexAttribute; 3] = wgpu::vertex_attr_array![0 => Float32x3, 1 => Snorm8x4, 2 => Uint16x2];
    let is_word = name == "words";
    let has_image = is_word || fragment == "photoStationFragment";
    Kind {
        name,
        shader: wgpu::include_wgsl!("stations.wgsl"),
        entries: [vertex, fragment, distance.unwrap_or(fragment)],
        corner: wgpu::VertexBufferLayout {
            array_stride: if is_word { size_of::<Letter>() } else { size_of::<Vertex>() } as u64,
            step_mode: wgpu::VertexStepMode::Vertex,
            attributes: if is_word { &LETTER } else { &CORNER },
        },
        when: if distance.is_some() { When::Solid } else { When::Over },
        has_image,
    }
}
impl Programs {
    fn new(stage: &Stage) -> Self {
        let over = |name, vertex, fragment| stage.program(kind(name, vertex, fragment, None));
        let solid = |name, vertex, fragment, distance| stage.program(kind(name, vertex, fragment, Some(distance)));
        Self {
            face: solid("stations", "stationVertex", "stationFragment", "stationDistance"),
            photo: solid("stations from the air", "stationVertex", "photoStationFragment", "stationDistance"),
            pane: solid("station roofs", "stationVertex", "paneFragment", "stationDistance"),
            well: solid("stairs", "wellVertex", "wellFragment", "wellDistance"),
            tail: over("tracks' ends", "stationVertex", "tailFragment"),
            shadow: over("roofs' shadows", "shadowVertex", "shadowFragment"),
            glass: over("station glass", "stationVertex", "glassFragment"),
            wire: over("wires", "wireVertex", "wireFragment"),
            word: over("words", "wordVertex", "wordFragment"),
        }
    }
}

/// The corners and triangles of what is written on a station. `None`: letters are still on their way.
fn write(words: &[Words], letters: &mut Letters) -> Option<(Vec<Letter>, Vec<u32>)> {
    let how = Setting { font: "Frutiger Neue Condensed Bold".into(), line: 1.05, widest: 0., apart: 0., justify: 0.5 };
    // (all of them, so that all their letters are asked for at once)
    let blocks: Vec<_> = words.iter().map(|w| letters.set(&w.text, &how)).collect();
    let (mut corners, mut triangles) = (vec![], vec![]);
    for (w, block) in words.iter().zip(blocks) {
        let block = block?;
        let (scale, up) = (w.high / EM, Vec3::Z);
        let normal = w.right.cross(up);
        let normal = [normal.x, normal.y, normal.z, 0.].map(|v| (v * 127.).round() as i8);
        for l in block.letters.iter().filter(|l| l.letter.at[2] > 0) {
            let [x, y, wide, high] = l.letter.at;
            let left = l.x + (l.letter.left - BORDER) * l.scale - block.size[0] / 2.;
            let top = l.y + (-l.letter.top - BORDER) * l.scale - block.size[1] / 2.;
            let first = corners.len() as u32;
            for (i, j) in [(0, 0), (1, 0), (1, 1), (0, 1)] {
                let across = left + f32::from(i * wide) * l.scale;
                let down = top + f32::from(j * high) * l.scale;
                let at = w.at + (w.right * across - up * down) * scale;
                corners.push(Letter { at: at.into(), normal, uv: [x + i * wide, y + j * high] });
            }
            triangles.extend([0, 1, 2, 0, 2, 3].map(|i| first + i));
        }
    }
    Some((corners, triangles))
}

impl Stations {
    /// Those near enough that are not there yet, or stand on other land than there is now: the nearest in sight first.
    fn missing(&self, eye: &Eye, far: f64) -> Vec<Key> {
        let camera = eye.camera;
        let from = camera.middle + camera.eye().truncate() / camera.world();
        let mut out = vec![];
        for (file, source) in SOURCES.iter().enumerate() {
            for (i, l) in self.tables[file].lines().iter().enumerate() {
                let flat = ((l.place - from).length() / l.metre - f64::from(l.row.reach)).max(0.);
                let most = source.reach * far;
                if flat >= most || self.coming.contains_key(&(file, i)) {
                    continue;
                }
                let is_here = match self.standing.get(&(file, i)) {
                    None => false,
                    Some(None) => true,
                    Some(Some(s)) => !source.on_land || s.under == l.under(eye),
                };
                let ground = eye.ground(l.place).unwrap_or(l.row.level.into());
                let level = if source.on_land { ground } else { l.row.level.into() };
                let height = eye.metres(l.place).inverse().transform_point3(camera.eye()).z - level;
                if is_here || flat.hypot(height) >= most {
                    continue;
                }
                let r = f64::from(l.row.reach);
                let low = DVec3::new(-r, -r, level + f64::from(l.row.low));
                let is_seen = eye.sees(l.place, [low, DVec3::new(r, r, level + f64::from(l.row.high))]);
                out.push((!is_seen, flat, (file, i)));
            }
        }
        out.sort_by(|a, b| (a.0.cmp(&b.0)).then(a.1.total_cmp(&b.1)));
        out.into_iter().map(|(.., key)| key).collect()
    }

    fn ask(&mut self, world: &mut World, far: f64) {
        for (file, table) in self.tables.iter().enumerate() {
            table.wants().into_iter().for_each(|bytes| world.ask(part(file, &bytes)));
        }
        let room = COMING.saturating_sub(self.coming.len());
        let Some(bridges) = &self.bridges else {
            world.ask(LIST.into());
            return;
        };
        if room > 0 {
            let mut left = room;
            for key in self.missing(&world.eye, far) {
                let Table::Here(step, lines) = &self.tables[key.0] else { continue };
                let line = &lines[key.1];
                if let Some((order, level)) = line.order(&world.eye, *step, SOURCES[key.0].on_land, bridges) {
                    self.coming.insert(key, (order, level, line.under(&world.eye)));
                    left -= 1;
                    if left == 0 {
                        break;
                    }
                }
            }
        }
        for (key, (order, ..)) in &self.coming {
            let line = &self.tables[key.0].lines()[key.1];
            world.make_with(What::Station, id(*key), part(key.0, &line.row.at), order.clone());
        }
    }

    /// Which level each piece has, and what of it is drawn. - Returns: whether something is on its way in or out
    fn choose(&mut self, world: &mut World, lens: f64, far: f64) -> bool {
        let (now, camera) = (world.now, world.eye.camera);
        let tables = &self.tables;
        let line = |key: &Key| &tables[key.0].lines()[key.1];
        let mut measured = vec![];
        let mut aways = vec![];
        for (key, s) in &self.standing {
            let Some(s) = s else { continue };
            let l = line(key);
            let from = world.eye.metres(l.place).inverse().transform_point3(camera.eye());
            let away = |b: &Bounds| {
                let [low, high] = ends(b, s.level);
                (from - from.clamp(low, high)).length()
            };
            let pieces: Vec<f64> = s.mesh.pieces.iter().map(|p| away(&p.bounds)).collect();
            let aside = if s.mesh.aside.is_empty() { f64::MAX } else { away(&s.mesh.aside) };
            let nearest = pieces.iter().copied().fold(aside, f64::min);
            for (p, away) in s.mesh.pieces.iter().zip(&pieces) {
                if *away < SOURCES[key.0].reach * far && world.eye.sees(l.place, ends(&p.bounds, s.level)) {
                    measured.push((*away, p.spans.clone().map(|s| s.len() / 3)));
                }
            }
            aways.push((*key, nearest, pieces));
        }
        let most = (MOST as f64 * self.told.much) as usize;
        self.tight = tight(&measured, lens, most, if self.tight > 0. { self.tight } else { 1. });

        // (the same order in each frame, and the nearest first)
        aways.sort_by(|a, b| a.1.total_cmp(&b.1).then(a.0.cmp(&b.0)));
        let mut moves = false;
        for (key, nearest, pieces) in aways {
            let Some(Some(s)) = self.standing.get_mut(&key) else { continue };
            let (l, most) = (line(&key), SOURCES[key.0].reach * far);
            let stands = nearest <= most * if s.is_up { 1.04 } else { 1. };
            for (fade, away) in s.fades.iter_mut().zip(pieces) {
                let to = stands.then(|| level(away.min(most * 0.9), lens, self.tight, fade.level).unwrap_or(2));
                if stands != s.is_up || world.calm {
                    *fade = Fade::at(to);
                } else {
                    fade.go(to, now);
                }
                moves |= fade.is_moving(now);
            }
            if nearest < most * 1.1 {
                s.used = self.frame;
            }
            if stands && !s.is_up {
                s.began = if world.calm { f64::NEG_INFINITY } else { now };
                s.settle(l, &world.eye);
            }
            s.is_up = stands;
            if !stands {
                continue;
            }
            world.replace(l.own.iter().copied());
            let under = l.under(&world.eye);
            if s.under != under && !SOURCES[key.0].on_land {
                s.under = under;
                s.settle(l, &world.eye);
            }
            moves |= now - s.began < FADE;
            self.triangles += self.shown.add(key, s, l.place, world, lens, most);
        }
        moves
    }

    /// What was not near for the longest time goes.
    fn forget(&mut self, lean: bool) {
        for (file, source) in SOURCES.iter().enumerate() {
            let all = self.standing.iter().filter(|(k, _)| k.0 == file);
            let mut all: Vec<(Key, u64, usize)> =
                all.filter_map(|(k, s)| Some((*k, s.as_ref()?.used, s.as_ref()?.bytes))).collect();
            all.sort_by_key(|(_, used, _)| std::cmp::Reverse(*used));
            let mut sum = 0;
            for (key, used, bytes) in all {
                sum += bytes;
                if used < self.frame && (lean || sum > source.kept) {
                    self.standing.remove(&key);
                }
            }
        }
    }
}

impl Shown {
    /// - Returns: how many triangles
    fn add(&mut self, key: Key, s: &Standing, place: DVec2, world: &mut World, lens: f64, reach: f64) -> usize {
        let now = world.now;
        // (all of it comes in with the tilt, as houses grow)
        let rise = world.rise as f32;
        let before = s.before;
        let focal = world.eye.camera.far() as f32;
        let stand = |world: &mut World, b: &Bounds, shown: f32| {
            let at = world.stand(place, ends(b, s.level), 1., reach)?;
            world.own(at, [shown, before, s.level as f32, focal]);
            Some(at)
        };
        let from = world.eye.metres(place).inverse().transform_point3(world.eye.camera.eye());
        let mut nearest = f64::MAX;
        let mut triangles = 0;
        for (i, (piece, fade)) in s.mesh.pieces.iter().zip(&s.fades).enumerate() {
            let [low, high] = ends(&piece.bounds, s.level);
            nearest = nearest.min((from - from.clamp(low, high)).length());
            let t = fade.share(now) as f32;
            let moves = fade.is_moving(now);
            for (level, shown) in [(fade.level, if moves { t } else { 1. }), (fade.before.filter(|_| moves), t - 1.)] {
                let Some(level) = level.filter(|l| !piece.spans[*l].is_empty()) else { continue };
                let own = [shown * rise, before, s.level as f32, focal];
                let ends = ends(&piece.bounds, s.level);
                let places = match self.is_photo {
                    true => world.lie(place, ends, 1., reach),
                    false => world.stand(place, ends, 1., reach).into_iter().collect(),
                };
                places.iter().for_each(|at| world.own(*at, own));
                let gone = s.mesh.parts.iter().filter(|p| p.piece == i && world.is_replaced(p.key));
                for which in without(&piece.spans[level], gone.map(|p| &p.spans[level])) {
                    triangles += which.len() / 3 * places.len();
                    self.faces.extend(places.iter().map(|at| Draw { key, at: *at, which: which.clone() }));
                }
            }
        }
        if !s.mesh.aside.is_empty() {
            let [low, high] = ends(&s.mesh.aside, s.level);
            nearest = nearest.min((from - from.clamp(low, high)).length());
        }
        let comes = (((now - s.began) / FADE).clamp(0., 1.) * world.rise) as f32;
        let detail = comes * (1. - ramp(nearest / lens, DETAIL)) as f32;
        let tails = comes * (1. - ramp(nearest / lens, TAILS)) as f32;
        let m = &s.mesh;
        if !m.panes.is_empty() {
            if let Some(at) = stand(world, &m.aside, rise) {
                let gone = m.parts.iter().filter(|p| !p.panes.is_empty() && world.is_replaced(p.key));
                for which in without(&m.panes, gone.map(|p| &p.panes)) {
                    triangles += which.len() / 3;
                    self.panes.push(Draw { key, at, which });
                }
            }
        }
        let all = [
            (&mut self.wells, &m.wells, &m.aside, detail),
            (&mut self.glass, &m.glass, &m.aside, detail),
            (&mut self.wires, &m.wires, &m.bounds, detail),
            (&mut self.tails, &m.tails, &m.bounds, tails),
        ];
        for (to, which, bounds, shown) in all {
            if which.is_empty() || shown <= 0. {
                continue;
            }
            if let Some(at) = stand(world, bounds, shown) {
                triangles += which.len() / 3;
                to.push(Draw { key, at, which: which.clone() });
            }
        }
        if let (Written::Here(solid), true) = (&s.words, detail > 0.) {
            if let Some(at) = stand(world, &m.aside, detail) {
                triangles += solid.count() as usize / 3;
                self.words.push(Draw { key, at, which: 0..solid.count() });
            }
        }
        triangles
    }
}

/// What is left of a range without others in it.
fn without<'a>(all: &Range<u32>, gone: impl Iterator<Item = &'a Range<u32>>) -> Vec<Range<u32>> {
    let mut gone: Vec<_> = gone.filter(|g| !g.is_empty()).collect();
    gone.sort_by_key(|g| g.start);
    let (mut out, mut at) = (vec![], all.start);
    for g in gone {
        out.push(at..g.start);
        at = at.max(g.end);
    }
    out.push(at..all.end);
    out.retain(|r| r.start < r.end);
    out
}

impl Layer for Stations {
    fn update(&mut self, json: &str) -> bool {
        let Ok(told) = serde_json::from_str(json) else { return false };
        self.told = told;
        true
    }
    /// (nothing of it is flat; but what is written on them needs the map's letters)
    fn draw(&mut self, frame: &mut Frame<'_>) -> bool {
        let mut again = false;
        for d in &self.shown.faces {
            let Some(Some(s)) = self.standing.get_mut(&d.key) else { continue };
            if matches!(s.words, Written::Waits) {
                if let Some((corners, triangles)) = write(&s.mesh.words, frame.letters) {
                    s.words = Written::Set(corners, triangles);
                    again = true;
                }
            }
        }
        again
    }
    fn hit(&self, _: DVec2) -> Option<String> {
        None
    }

    fn file(&mut self, address: &str, file: Option<&[u8]>, _: f64) {
        if address == LIST {
            self.bridges = Some(bridges(file.unwrap_or_default()));
        }
        for (i, table) in self.tables.iter_mut().enumerate() {
            if table.wants().is_some_and(|bytes| part(i, &bytes) == address) {
                *table = table.next(file);
            }
        }
    }
    fn made(&mut self, what: What, id: TileId, file: Option<&[u8]>, stage: &Stage, _: f64) {
        let key = (usize::from(id.z), id.x as usize);
        if what != What::Station {
            return;
        }
        let Some((_, level, under)) = self.coming.remove(&key) else { return };
        let mut new = file.and_then(Mesh::unpack).map(|m| Standing::new(m, level, under, stage));
        // (on finer land now: it stays as far as it was)
        if let (Some(new), Some(Some(old))) = (&mut new, self.standing.get(&key)) {
            (new.is_up, new.began, new.used) = (old.is_up, old.began, old.used);
            if new.fades.len() == old.fades.len() {
                new.fades.clone_from(&old.fades);
            }
        }
        self.standing.insert(key, new);
    }

    fn stand(&mut self, world: &mut World<'_>) -> bool {
        self.frame += 1;
        self.triangles = 0;
        self.shown.clear();
        self.shown.is_photo = world.photos.is_some();
        if !self.told.stations || world.quiet || !world.eye.has_land() || world.rise <= 0. {
            self.coming.clear();
            self.standing.values_mut().flatten().for_each(|s| s.is_up = false);
            return false;
        }
        let lens = lens(world.eye.camera.far());
        let far = lens * self.told.much * if self.told.lean { 0.6 } else { 1. };
        self.ask(world, far);
        for s in self.standing.values_mut().flatten() {
            if let Written::Set(corners, triangles) = &s.words {
                let corners: &[u8] = bytemuck::cast_slice(corners);
                s.bytes += corners.len() + triangles.len() * 4;
                s.words = match triangles.is_empty() {
                    true => Written::Nothing,
                    false => Written::Here(world.stage.large_solid(corners, triangles, &[0; 16])),
                };
            }
        }
        let moves = self.choose(world, lens, far);
        if self.programs.is_none() && !self.shown.faces.is_empty() {
            self.programs = Some(Programs::new(world.stage));
        }
        self.forget(false);
        moves
    }

    fn solid(&self, pass: &mut Pass<'_, '_>) {
        let Some(p) = &self.programs else { return };
        let face = if self.shown.is_photo { &p.photo } else { &p.face };
        for (program, draws) in [(face, &self.shown.faces), (&p.well, &self.shown.wells), (&p.pane, &self.shown.panes)]
        {
            self.put(pass, program, draws, 1);
        }
    }
    fn over(&self, pass: &mut Pass<'_, '_>) {
        let (Some(p), s) = (&self.programs, &self.shown) else { return };
        self.put(pass, &p.shadow, &s.panes, 4);
        self.put(pass, &p.tail, &s.tails, 1);
        if !s.words.is_empty() {
            pass.with(&p.word);
            pass.letters();
            for d in &s.words {
                if let Some(Some(Standing { words: Written::Here(solid), .. })) = self.standing.get(&d.key) {
                    pass.at(d.at);
                    pass.draw(solid);
                }
            }
        }
        self.put(pass, &p.glass, &s.glass, 1);
        self.put(pass, &p.wire, &s.wires, 1);
    }

    /// For measuring, `state`: how many are drawn, are there and are on their way, their triangles, draws and bytes.
    fn tell(&self, part: &str) -> Option<String> {
        let s = &self.shown;
        let details = s.wells.len() + s.panes.len() * 2 + s.tails.len() + s.words.len() + s.glass.len() + s.wires.len();
        let here = || self.standing.values().flatten();
        let state = serde_json::json!({
            "up": here().filter(|s| s.is_up).count(), "here": here().count(), "coming": self.coming.len(),
            "triangles": self.triangles, "draws": s.faces.len() + details,
            "bytes": here().map(|s| s.bytes).sum::<usize>(),
        });
        (part == "state").then(|| state.to_string())
    }

    fn trim(&mut self) {
        self.forget(true);
    }
}
impl Stations {
    fn put(&self, pass: &mut Pass, program: &Program, draws: &[Draw], times: u32) {
        if draws.is_empty() {
            return;
        }
        pass.with(program);
        for d in draws {
            if let Some(Some(s)) = self.standing.get(&d.key) {
                pass.at(d.at);
                pass.part(&s.solid, d.which.clone(), times);
            }
        }
    }
}

#[cfg(test)]
mod tests;
