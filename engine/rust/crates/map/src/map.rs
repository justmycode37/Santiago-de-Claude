//! The map: what it needs, what it has, and what of it is drawn in a frame. It knows neither the network nor the clock
//! nor threads: the host brings files and time, and runs its jobs where it likes.
use crate::build::{build, Built, Run, Sign, SignKind};
use crate::camera::{Camera, TileId};
use crate::gpu::{Draw, Frame, Gpu, Tile, TileMesh};
use crate::letters::{Letters, Range, SHEET};
use crate::look::{Look, Row};
use crate::names::{Names, Quad, Source};
use crate::rule::Unknown;
use crate::sprite::Sprite;
use crate::style::Style;
use crate::tile::EXTENT;
use crate::touch::Touch;
use rustc_hash::{FxHashMap, FxHashSet};
use std::sync::Arc;

/// What the host is asked to do.
#[derive(Debug, PartialEq)]
pub enum Ask {
    Fetch {
        id: u32,
        address: String,
    },
    /// Nobody waits for it any more.
    Drop {
        id: u32,
    },
}

pub enum Answer {
    File(Vec<u8>),
    /// There is no such file, and there will be none.
    Nothing,
    /// It could not be had now.
    Failed,
}

#[derive(Clone, PartialEq, Eq, Hash, Debug)]
enum Need {
    Tile(TileId, usize),
    Photo(TileId),
    SpriteIndex,
    SpriteImage,
    Letters(Range),
}

enum Slot {
    /// The files so far, one for each source.
    Loading(Vec<Option<Option<Vec<u8>>>>),
    Building,
    Here(Box<Ready>),
}

struct Ready {
    mesh: Option<TileMesh>,
    runs: Vec<Run>,
    signs: Vec<Sign>,
    kinds: Vec<Arc<SignKind>>,
    /// The frame it was last seen in.
    used: u64,
}

/// A tile to be built. It may go to another thread, and comes back through `Map::built`.
pub struct Job {
    pub style: Arc<Style>,
    pub stamp: u32,
    pub id: TileId,
    pub files: Vec<Option<Vec<u8>>>,
    pub photo: bool,
}
impl Job {
    pub fn run(&self) -> Built {
        if self.photo {
            let pixels = self.files.first().and_then(Option::as_deref).and_then(crate::photo::decode);
            return Built { photo: Some(pixels.unwrap_or_default()), ..Default::default() };
        }
        build(&self.style, self.id, &self.files)
    }
}

pub struct Map {
    pub camera: Camera,
    pub touch: Touch,
    /// Pixels a point.
    pub ratio: f64,
    style: Arc<Style>,
    /// Another one with each style: what is built for an older one is thrown away.
    stamp: u32,
    tiles: FxHashMap<TileId, Slot>,
    // A present key with no texture is a permanent miss.
    photos: FxHashMap<TileId, (u64, Option<wgpu::BindGroup>)>,
    decoding: FxHashSet<TileId>,
    aerial: Vec<TileId>,
    looks: FxHashMap<Look, u16>,
    look_list: Vec<Look>,
    rows: Vec<Row>,
    /// The zoom the table was written for, and how many looks.
    written: Option<(f64, usize)>,
    letters: Letters,
    sprite: Sprite,
    sprite_files: [Option<Vec<u8>>; 2],
    pub layers: crate::layers::Layers,
    scene: crate::layers::Scene,
    obstacles: Vec<[f64; 6]>,
    reserved: Vec<[f64; 4]>,
    names: Names,
    /// When the signs were last chosen, for which camera, and whether something has changed since.
    chosen: Option<(f64, Camera)>,
    signs_changed: bool,
    quads: Vec<Quad>,
    asks: Vec<Ask>,
    needs: FxHashMap<u32, Need>,
    waiting: FxHashSet<Need>,
    /// Not before: when to ask again, and how often it has failed.
    failed: FxHashMap<Need, (f64, u32)>,
    next: u32,
    jobs: Vec<Job>,
    built: Vec<(TileId, Built)>,
    gpu: Gpu,
    frame: u64,
    now: f64,
}

/// Tiles that are kept though they are not seen.
const KEPT: usize = 48;
/// Seconds between two choices of the signs while the map moves.
const CHOOSE: f64 = 0.25;

impl Map {
    pub fn new(style: &str, camera: Camera, ratio: f64, gpu: Gpu) -> Result<Self, Unknown> {
        let mut touch = Touch::default();
        let mut start = camera;
        touch.pose(&mut start, camera, 0.);
        Ok(Self {
            camera: start,
            touch,
            ratio,
            style: Arc::new(Style::read(style)?),
            stamp: 0,
            tiles: FxHashMap::default(),
            photos: FxHashMap::default(),
            decoding: FxHashSet::default(),
            aerial: vec![],
            looks: FxHashMap::default(),
            look_list: vec![],
            rows: vec![],
            written: None,
            letters: Letters::new(),
            sprite: Sprite::default(),
            sprite_files: [None, None],
            layers: crate::layers::standard(),
            scene: Default::default(),
            obstacles: vec![],
            reserved: vec![],
            names: Names::default(),
            chosen: None,
            signs_changed: false,
            quads: vec![],
            asks: vec![],
            needs: FxHashMap::default(),
            waiting: FxHashSet::default(),
            failed: FxHashMap::default(),
            next: 0,
            jobs: vec![],
            built: vec![],
            gpu,
            frame: 0,
            now: 0.,
        })
    }

    pub fn update(&mut self, channel: &str, json: &str) -> bool {
        if channel == "obstacles" {
            let Ok(obstacles) = serde_json::from_str(json) else { return false };
            self.obstacles = obstacles;
            return true;
        }
        if channel == "viewport" {
            let Ok((edges, rotate)) = serde_json::from_str::<([f64; 4], bool)>(json) else { return false };
            self.camera.covered = edges;
            self.touch.rotate = rotate;
            return true;
        }
        crate::layers::find(&mut self.layers, channel).is_some_and(|l| l.update(json))
    }

    pub fn hit(&mut self, channel: &str, at: glam::DVec2) -> Option<String> {
        crate::layers::find(&mut self.layers, channel)?.hit(at)
    }

    pub fn set_style(&mut self, style: &str) -> Result<(), Unknown> {
        self.style = Arc::new(Style::read(style)?);
        self.stamp += 1;
        let gone: Vec<u32> = self.needs.keys().copied().collect();
        gone.into_iter().for_each(|id| self.drop_need(id));
        self.tiles.clear();
        self.failed.clear();
        self.photos.clear();
        self.decoding.clear();
        self.aerial.clear();
        self.looks.clear();
        self.look_list.clear();
        self.written = None;
        self.jobs.clear();
        self.built.clear();
        self.sprite_files = [None, None];
        self.sprite = Sprite::default();
        self.names.forget();
        self.chosen = None;
        Ok(())
    }

    pub fn resize(&mut self, width: f64, height: f64, ratio: f64) {
        self.camera.size = glam::DVec2::new(width.max(1.), height.max(1.));
        self.ratio = ratio;
    }

    fn drop_need(&mut self, id: u32) {
        if let Some(need) = self.needs.remove(&id) {
            self.waiting.remove(&need);
            self.asks.push(Ask::Drop { id });
        }
    }

    fn need(&mut self, need: Need) {
        if self.waiting.contains(&need) || self.failed.get(&need).is_some_and(|f| f.0 > self.now) {
            return;
        }
        let picture = if self.ratio > 1. { "@2x" } else { "" };
        let address = match &need {
            Need::Photo(t) => self
                .style
                .photos
                .as_ref()
                .unwrap()
                .address
                .replace("{z}", &t.z.to_string())
                .replace("{x}", &t.x.to_string())
                .replace("{y}", &t.y.to_string()),
            Need::Tile(t, source) => self.style.sources[*source]
                .address
                .replace("{z}", &t.z.to_string())
                .replace("{x}", &t.x.to_string())
                .replace("{y}", &t.y.to_string()),
            Need::SpriteIndex => format!("{}{picture}.json", self.style.sprite),
            Need::SpriteImage => format!("{}{picture}.png", self.style.sprite),
            Need::Letters((font, range)) => {
                let from = u32::from(*range) * 256;
                self.style
                    .letters
                    .replace("{fontstack}", &font.replace(' ', "%20"))
                    .replace("{range}", &format!("{from}-{}", from + 255))
            }
        };
        self.next += 1;
        self.needs.insert(self.next, need.clone());
        self.waiting.insert(need);
        self.asks.push(Ask::Fetch { id: self.next, address });
    }

    /// What the host has to do now.
    pub fn asks(&mut self) -> Vec<Ask> {
        std::mem::take(&mut self.asks)
    }

    pub fn answer(&mut self, id: u32, answer: Answer) {
        let Some(need) = self.needs.remove(&id) else { return };
        self.waiting.remove(&need);
        let file = match answer {
            Answer::File(f) => Some(f),
            Answer::Nothing => None,
            Answer::Failed => {
                let times = self.failed.get(&need).map_or(0, |f| f.1) + 1;
                let wait = f64::from(times.min(5)).exp2();
                self.failed.insert(need, (self.now + wait, times));
                return;
            }
        };
        self.failed.remove(&need);
        match need {
            Need::Photo(id) => {
                if file.is_some() {
                    self.decoding.insert(id);
                    self.jobs.push(Job {
                        style: self.style.clone(),
                        stamp: self.stamp,
                        id,
                        files: vec![file],
                        photo: true,
                    });
                } else {
                    self.photos.insert(id, (self.frame, None));
                }
            }
            Need::Tile(t, source) => {
                let Some(Slot::Loading(files)) = self.tiles.get_mut(&t) else { return };
                files[source] = Some(file);
                if files.iter().all(Option::is_some) {
                    let files = std::mem::take(files).into_iter().flatten().collect();
                    self.tiles.insert(t, Slot::Building);
                    self.jobs.push(Job { style: self.style.clone(), stamp: self.stamp, id: t, files, photo: false });
                }
            }
            Need::SpriteIndex => self.sprite_files[0] = Some(file.unwrap_or_default()),
            Need::SpriteImage => self.sprite_files[1] = Some(file.unwrap_or_default()),
            Need::Letters(range) => {
                self.letters.add(range, file.as_deref());
                self.signs_changed = true;
            }
        }
        if let [Some(index), Some(image)] = &self.sprite_files {
            if !self.sprite.is_here {
                self.sprite = Sprite::read(index, image).unwrap_or_else(|| {
                    log::error!("the style's sprite cannot be read: {} and {} bytes", index.len(), image.len());
                    Sprite::none()
                });
                self.gpu.sprite(&self.sprite);
                self.written = None;
                self.signs_changed = true;
            }
        }
    }

    /// The next tile to build, the nearest to the middle first.
    pub fn job(&mut self) -> Option<Job> {
        let far = |j: &Job| {
            let (low, side) = j.id.square();
            (low + side / 2. - self.camera.middle).length_squared()
        };
        let (i, _) = self.jobs.iter().map(far).enumerate().min_by(|a, b| a.1.total_cmp(&b.1))?;
        Some(self.jobs.swap_remove(i))
    }

    pub fn built(&mut self, stamp: u32, id: TileId, built: Built) {
        if stamp == self.stamp
            && (if built.photo.is_some() {
                self.decoding.contains(&id)
            } else {
                matches!(self.tiles.get(&id), Some(Slot::Building))
            })
        {
            self.built.push((id, built));
        }
    }

    /// Takes a built tile in: its looks get their numbers here, and its triangles go to the graphics chip.
    fn take_in(&mut self, id: TileId, mut built: Built) {
        if let Some(rgba) = built.photo {
            self.decoding.remove(&id);
            let image = (rgba.len() == 256 * 256 * 4).then(|| self.gpu.photo(&rgba));
            self.photos.insert(id, (self.frame, image));
            return;
        }
        let numbers: Vec<u16> = built
            .looks
            .drain(..)
            .map(|look| {
                *self.looks.entry(look).or_insert_with_key(|look| {
                    self.look_list.push(look.clone());
                    // (65,536 looks are never reached: a style has some hundreds)
                    (self.look_list.len() - 1).min(usize::from(u16::MAX)) as u16
                })
            })
            .collect();
        for v in &mut built.vertices {
            v.look = numbers[usize::from(v.look)];
        }
        let mesh = (!built.indices.is_empty()).then(|| self.gpu.mesh(&built.vertices, &built.indices));
        let kinds = built.sign_kinds.into_iter().map(Arc::new).collect();
        let ready = Ready { mesh, runs: built.runs, signs: built.signs, kinds, used: self.frame };
        self.tiles.insert(id, Slot::Here(Box::new(ready)));
        self.signs_changed = true;
    }

    /// Goes on to the time `now` (seconds) and says whether another frame has to follow though nobody touches the map.
    pub fn step(&mut self, now: f64) -> bool {
        self.now = now;
        self.frame += 1;
        let mut moves = self.touch.step(&mut self.camera, now);
        // A few at a time, so that no frame waits for all of them.
        for (id, built) in self.built.drain(..self.built.len().min(2)).collect::<Vec<_>>() {
            self.take_in(id, built);
        }
        moves |= !self.built.is_empty();

        let deepest = self.style.sources.iter().map(|s| s.deepest).max().unwrap_or(0);
        let wanted = self.camera.tiles(deepest);
        self.aerial = self.style.photos.as_ref().map(|p| p.tiles(&self.camera)).unwrap_or_default();
        let pictures: FxHashSet<_> = self.aerial.iter().copied().collect();
        let sources = self.style.sources.len();
        // What is on its way and not wanted any more. (While fingers zoom, what they passed by.)
        let is_wanted: FxHashSet<TileId> = wanted.iter().copied().collect();
        let gone: Vec<u32> = (self.needs.iter())
            .filter(|(_, n)| {
                matches!(n, Need::Tile(t, _) if !is_wanted.contains(t))
                    || matches!(n, Need::Photo(t) if !pictures.contains(t))
            })
            .map(|(id, _)| *id)
            .collect();
        gone.into_iter().for_each(|id| self.drop_need(id));
        self.tiles.retain(|t, slot| !matches!(slot, Slot::Loading(_)) || is_wanted.contains(t));
        for t in &wanted {
            let slot = self.tiles.entry(*t).or_insert_with(|| Slot::Loading(vec![None; sources]));
            if let Slot::Loading(files) = slot {
                let missing: Vec<usize> = (0..sources).filter(|i| files[*i].is_none()).collect();
                missing.into_iter().for_each(|i| self.need(Need::Tile(*t, i)));
            }
        }
        for i in 0..self.aerial.len() {
            let id = self.aerial[i];
            if let Some((seen, _)) = self.photos.get_mut(&id) {
                *seen = self.frame;
            } else if !self.decoding.contains(&id) {
                self.need(Need::Photo(id));
            }
        }
        if self.sprite_files[0].is_none() {
            self.need(Need::SpriteIndex);
        }
        if self.sprite_files[1].is_none() {
            self.need(Need::SpriteImage);
        }
        moves
    }

    /// The tiles that are drawn, each with the part of it that is seen: those that are wanted, and until one is there
    /// what there is of its place, coarser or finer.
    fn shown(&self, wanted: &[TileId]) -> Vec<(TileId, TileId)> {
        let here = |t: &TileId| matches!(self.tiles.get(t), Some(Slot::Here(_)));
        let mut out = vec![];
        for t in wanted {
            if here(t) {
                out.push((*t, *t));
                continue;
            }
            let children = t.children();
            if children.iter().all(here) {
                out.extend(children.map(|c| (c, c)));
                continue;
            }
            let mut up = t.parent();
            while let Some(p) = up {
                if here(&p) {
                    out.push((p, *t));
                    break;
                }
                up = p.parent();
            }
            // (nothing coarser: the finer ones there are, and the ground between them)
            if up.is_none() {
                out.extend(children.iter().filter(|c| here(c)).map(|c| (*c, *c)));
            }
        }
        out
    }

    /// Draws the map as it is now into `to`. - Returns: whether another frame has to follow.
    pub fn draw(&mut self, to: &wgpu::TextureView, pixels: [u32; 2]) -> bool {
        let camera = self.camera;
        let deepest = self.style.sources.iter().map(|s| s.deepest).max().unwrap_or(0);
        let shown = self.shown(&camera.tiles(deepest));
        let frame = self.frame;
        for (t, _) in &shown {
            if let Some(Slot::Here(r)) = self.tiles.get_mut(t) {
                r.used = frame;
            }
        }
        self.forget_old();

        self.scene.quads.clear();
        self.scene.taken.clear();
        self.scene.stations.clear();
        let clip = camera.clip();
        for &[lon, lat, l, t, r, b] in &self.obstacles {
            if let Some((at, _)) = camera.see(&clip, crate::mercator(lon, lat)) {
                self.scene.taken.push([at.x + l, at.y + t, at.x + r, at.y + b]);
            }
        }
        let mut overlay = crate::layers::Frame {
            camera: &camera,
            ratio: self.ratio,
            now: self.now,
            dark: self.style.ground[1] < 0.5,
            scene: &mut self.scene,
            letters: &mut self.letters,
        };
        let mut moves = false;
        for (_, layer) in &mut self.layers {
            moves |= layer.draw(&mut overlay);
        }
        self.signs_changed |= self.scene.taken != self.reserved;
        moves |= self.signs(&camera, &shown);
        self.quads.extend_from_slice(&self.scene.quads);
        if self.written != Some((camera.zoom, self.look_list.len())) {
            self.written = Some((camera.zoom, self.look_list.len()));
            self.rows.clear();
            self.rows.extend(self.look_list.iter().map(|l| l.row(camera.zoom, &self.sprite)));
            self.gpu.looks(&mut self.rows);
        }
        if let Some(lines) = self.letters.changed.take() {
            self.gpu.letters(&self.letters.pixels, lines);
        }

        let clip = camera.clip();
        let zoom = camera.zoom as f32;
        let mut selected = vec![];
        for part in &self.aerial {
            let mut tile = Some(*part);
            while let Some(id) = tile {
                if let Some((seen, Some(_))) = self.photos.get_mut(&id) {
                    *seen = self.frame;
                    selected.push((id, *part));
                    break;
                }
                tile = id.parent();
            }
        }
        let mut old: Vec<_> =
            self.photos.iter().filter_map(|(id, (seen, _))| (*seen < self.frame).then_some((*seen, *id))).collect();
        old.sort_unstable();
        for (_, id) in old.iter().rev().skip(KEPT) {
            self.photos.remove(id);
        }
        let photos: Vec<_> = selected
            .into_iter()
            .filter_map(|(id, part)| {
                Some(crate::gpu::Aerial {
                    texture: self.photos.get(&id)?.1.as_ref()?,
                    corners: crate::photo::corners(&camera, id, part),
                })
            })
            .collect();
        let draws: Vec<Draw> = shown
            .iter()
            .filter_map(|(t, part)| {
                let Some(Slot::Here(r)) = self.tiles.get(t) else { return None };
                let mesh = r.mesh.as_ref()?;
                let mut runs: Vec<std::ops::Range<u32>> = vec![];
                for run in r.runs.iter().filter(|r| zoom >= r.least && zoom < r.most) {
                    match runs.last_mut() {
                        Some(last) if last.end == run.from => last.end = run.to,
                        _ => runs.push(run.from..run.to),
                    }
                }
                let (low, side) = t.square();
                let (from, wide) = part.square();
                let corner = (from - low) / side * f64::from(EXTENT);
                let end = corner + wide / side * f64::from(EXTENT);
                Some(Draw {
                    mesh,
                    runs,
                    tile: Tile {
                        clip: camera.tile(&clip, *t).as_mat4().to_cols_array_2d(),
                        part: [corner.x as f32, corner.y as f32, end.x as f32, end.y as f32],
                        points: (side * camera.world() / f64::from(EXTENT)) as f32,
                        pad: [0.; 3],
                    },
                })
            })
            .collect();
        let uniforms = Frame {
            size: camera.size.as_vec2().into(),
            ratio: self.ratio as f32,
            middle: camera.far() as f32,
            sprite: self.sprite.size.map(|s| s.max(1) as f32),
            letters: [SHEET as f32; 2],
        };
        self.gpu.draw(to, pixels, self.style.ground, &uniforms, &photos, &draws, &self.quads);
        moves
    }

    fn signs(&mut self, camera: &Camera, shown: &[(TileId, TileId)]) -> bool {
        let moved = self.chosen.is_none_or(|(_, c)| c != *camera);
        let is_due = self.chosen.is_none_or(|(at, _)| self.now - at >= CHOOSE || self.now < at);
        if (moved || self.signs_changed) && is_due {
            let mut seen = FxHashSet::default();
            let sources: Vec<Source> = shown
                .iter()
                .filter(|(t, _)| seen.insert(*t))
                .filter_map(|(t, _)| match self.tiles.get(t) {
                    Some(Slot::Here(r)) => Some(Source { id: *t, signs: &r.signs, kinds: &r.kinds }),
                    _ => None,
                })
                .collect();
            self.reserved.clone_from(&self.scene.taken);
            self.names.choose(&sources, camera, &mut self.letters, &self.sprite, &self.reserved);
            self.chosen = Some((self.now, *camera));
            self.signs_changed = false;
        }
        let wanted: Vec<Range> = self.letters.wanted.iter().cloned().collect();
        wanted.into_iter().for_each(|r| self.need(Need::Letters(r)));
        self.quads.clear();
        let fades = self.names.draw(camera, &self.sprite, self.ratio, self.now, &mut self.quads);
        // (chosen for a camera that has moved on: once more when it is due)
        fades || self.signs_changed || self.chosen.is_none_or(|(_, c)| c != *camera)
    }

    fn forget_old(&mut self) {
        let mut old: Vec<(u64, TileId)> = (self.tiles.iter())
            .filter_map(|(t, s)| match s {
                Slot::Here(r) if r.used < self.frame => Some((r.used, *t)),
                _ => None,
            })
            .collect();
        if old.len() > KEPT {
            old.sort_unstable();
            for (_, t) in &old[..old.len() - KEPT] {
                self.tiles.remove(t);
            }
        }
    }

    /// Nothing is on its way, and all that can be drawn is.
    pub fn is_whole(&self) -> bool {
        self.waiting.is_empty()
            && self.decoding.is_empty()
            && self.jobs.is_empty()
            && self.built.is_empty()
            && !self.signs_changed
            && self.tiles.values().all(|s| matches!(s, Slot::Here(_)))
    }

    /// For measuring: tiles drawn from, corners and looks there are, signs in sight, quads of the last frame.
    pub fn numbers(&self) -> [usize; 4] {
        let here = self.tiles.values().filter(|s| matches!(s, Slot::Here(_))).count();
        [here, self.look_list.len(), self.names.count(), self.quads.len()]
    }
}
