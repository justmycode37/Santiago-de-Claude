//! The map: what it needs, what it has, and what of it is drawn in a frame. It knows neither the network nor the clock
//! nor threads: the host brings files and time, and runs its jobs where it likes.
use crate::build::{make, Built, House, Run, Sign, SignKind, What};
use crate::camera::{lon_lat, mercator, Camera, TileId};
use crate::gpu::{Aerial, Cell, Draw, Frame, Gpu, Ground, Picture, Tile, TileMesh, CELL};
use crate::land::{self, Eye, Heights, Land, Shade};
use crate::letters::{Letters, Range, SHEET};
use crate::look::{Look, Row};
use crate::names::{Names, Quad, Source};
use crate::photo::{filled, Overlay};
use crate::room::HostSigns;
use crate::rule::Unknown;
use crate::shapes::{self, Shapes};
use crate::sprite::Sprite;
use crate::style::Style;
use crate::tile::EXTENT;
use crate::touch::Touch;
use crate::world::{self, Pass, World};
use glam::{DMat4, DVec2, DVec3};
use kante_rules::vehicles::{self, Live};
use rustc_hash::{FxHashMap, FxHashSet, FxHasher};
use std::hash::{Hash, Hasher};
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
    Overlay(TileId),
    Land(TileId),
    SpriteIndex,
    SpriteImage,
    Letters(Range),
    /// A file of the app's, for its layers.
    File(String),
    /// The same of one that is made ready first, and which of its files.
    Made(What, TileId, usize, String),
    /// One of the live vehicles', and what the engine on the device is asked for them.
    Live(String),
    Call(String),
}
impl Need {
    /// It is the same in every style.
    fn is_of_layers(&self) -> bool {
        matches!(self, Self::File(_) | Self::Made(..) | Self::Overlay(_)) || self.is_live()
    }
    /// The map is whole without it.
    fn is_live(&self) -> bool {
        matches!(self, Self::Live(_) | Self::Call(_))
    }
}

/// What came of what was asked for; nothing: there is none.
type File = Option<Vec<u8>>;

pub(crate) enum Slot {
    /// The files so far, one for each source.
    Loading(Vec<Option<File>>),
    Building,
    Here(Box<Ready>),
}

pub(crate) struct Ready {
    houses: Vec<House>,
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
    pub what: What,
}
impl Job {
    pub fn run(&self) -> Built {
        make(self.what, &self.style, self.id, &self.files)
    }
}

pub(crate) type Tiles = FxHashMap<TileId, Slot>;
/// When each was last seen. (`None`: there is none, and there will be none.)
type Photos = FxHashMap<TileId, (u64, Option<wgpu::BindGroup>)>;

/// A piece of the ground on the land: a picture of it, and what it was drawn from.
struct Laid {
    cell: Cell,
    used: u64,
    holds: u64,
    /// The land has holes in it.
    holed: bool,
    /// Its mesh is the finer one.
    fine: bool,
    zoom: f64,
    /// Whose heights its mesh has, or the height it lies at without any.
    stands: Result<TileId, f64>,
}

/// The host's shapes in a tile, or in a cell of the land.
struct Cut {
    mesh: Option<(TileMesh, u32)>,
    /// Another number for other triangles; 0: none.
    holds: u64,
    version: u32,
    used: u64,
}

pub struct Map {
    pub camera: Camera,
    pub touch: Touch,
    /// The vehicles that go round on it, and the files of the deepest tiles here, which these find their roads in.
    pub live: Live,
    grounds: FxHashMap<[u32; 2], Vec<u8>>,
    /// Pixels a point.
    pub ratio: f64,
    style: Arc<Style>,
    /// Another one with each style: what is built for an older one is thrown away.
    stamp: u32,
    tiles: Tiles,
    photos: Photos,
    decoding: FxHashSet<(What, TileId)>,
    /// The host wants the tilted map on the land's heights.
    has_land: bool,
    /// No map, but a station by itself (src/viewer.rs), what is behind it, and when it wants its next frame.
    alone: Option<Alone>,
    pub(crate) land: Land,
    /// The ground in sight while the map lies on the land, and its pictures.
    cells: Vec<TileId>,
    laid: FxHashMap<TileId, Laid>,
    /// Some of them are drawn from what is not the latest.
    stale: bool,
    aerial: Vec<TileId>,
    shapes: Shapes,
    cuts: FxHashMap<TileId, Cut>,
    /// The host's pictures over the ground; which of them are here; the parts of the ground in sight they lie on; and
    /// another number with each other overlay.
    overlay: Option<Overlay>,
    covers: Photos,
    covered: Vec<TileId>,
    overlays: u32,
    looks: FxHashMap<Look, u16>,
    look_list: Vec<Look>,
    rows: Vec<Row>,
    /// What the table was written for: the zoom, how many looks, whether cableways and the land stand in 3D, and whether it is quiet.
    written: Option<(f64, usize, [bool; 2], bool)>,
    letters: Letters,
    sprite: Sprite,
    sprite_files: [Option<Vec<u8>>; 2],
    pub layers: crate::layers::Layers,
    scene: crate::layers::Scene,
    host_signs: HostSigns,
    reserved: [Vec<[f64; 4]>; 2],
    names: Names,
    /// When the signs were last chosen, for which camera, and whether something has changed since.
    chosen: Option<(f64, Camera)>,
    /// Files of the ground in sight cannot be had now, and when the next one is asked for again.
    held_up: bool,
    again: Option<f64>,
    /// Names are on their way in or out.
    fades: bool,
    signs_changed: bool,
    /// Only what they make way for has moved: vehicles do so all the time, and the picture is whole nevertheless.
    room_changed: bool,
    quads: Vec<Quad>,
    asks: Vec<Ask>,
    needs: FxHashMap<u32, Need>,
    waiting: FxHashSet<Need>,
    /// The files that have come of what is made of several.
    gathered: FxHashMap<(What, TileId), Vec<Option<File>>>,
    /// What layers gave for what is made of the files they wait for (`World::make_with`).
    besides: FxHashMap<(What, TileId), Vec<u8>>,
    /// The buildings in whose place a layer has something: in the last frame, and in this one.
    replaced: [world::Replaced; 2],
    /// Not before: when to ask again, and how often it has failed.
    failed: FxHashMap<Need, (f64, u32)>,
    next: u32,
    jobs: Vec<Job>,
    built: Vec<(TileId, Built)>,
    pub(crate) gpu: Gpu,
    /// What the ground was drawn from last, and whether that was something else than in the frame before.
    pub(crate) ground: Option<u64>,
    pub(crate) ground_changed: bool,
    frame: u64,
    /// The last one that was drawn.
    drawn: u64,
    now: f64,
}

#[derive(Default)]
struct Alone {
    sky: [f32; 4],
    due: Option<f64>,
}

/// The level of the tiles that buses find their roads in, and the layer with these.
const ROADS: (u8, &str) = (14, "transportation");
/// Tiles that are kept though they are not seen.
const KEPT: usize = 48;
/// Seconds between two choices of the signs while the map moves.
const CHOOSE: f64 = 0.25;
/// Elevation tiles and pictures of cells that are kept though they are not seen.
const KEPT_LAND: usize = 24;
const KEPT_CELLS: usize = 8;
/// The deepest cell of the land: its photos are one level deeper.
const DEEPEST_CELL: u8 = 19;
/// Pictures of cells that are drawn again in one frame.
const AGAIN: usize = 4;

impl Map {
    pub fn new(style: &str, camera: Camera, ratio: f64, gpu: Gpu) -> Result<Self, Unknown> {
        let (camera, touch) = Self::begin(camera);
        Ok(Self::resume(Arc::new(Style::read(style)?), camera, (touch, Live::default()), ratio, gpu))
    }
    /// The camera as it can be, and what moves it.
    pub(crate) fn begin(camera: Camera) -> (Camera, Touch) {
        let (mut start, mut touch) = (camera, Touch::default());
        touch.pose(&mut start, camera, 0.);
        (start, touch)
    }
    /// The map in place of one that was lost, with its camera as it moves and its vehicles as they go.
    pub(crate) fn resume(
        style: Arc<Style>,
        camera: Camera,
        (touch, mut live): (Touch, Live),
        ratio: f64,
        gpu: Gpu,
    ) -> Self {
        live.resume();
        Self {
            camera,
            touch,
            live,
            grounds: FxHashMap::default(),
            ratio,
            style,
            stamp: 0,
            tiles: FxHashMap::default(),
            photos: FxHashMap::default(),
            decoding: FxHashSet::default(),
            has_land: false,
            alone: None,
            land: Land::default(),
            cells: vec![],
            laid: FxHashMap::default(),
            stale: false,
            aerial: vec![],
            shapes: Shapes::default(),
            cuts: FxHashMap::default(),
            overlay: None,
            covers: FxHashMap::default(),
            covered: vec![],
            overlays: 0,
            looks: FxHashMap::default(),
            look_list: vec![],
            rows: vec![],
            written: None,
            letters: Letters::new(),
            sprite: Sprite::default(),
            sprite_files: [None, None],
            layers: crate::layers::standard(),
            scene: Default::default(),
            host_signs: HostSigns::default(),
            reserved: Default::default(),
            names: Names::default(),
            chosen: None,
            held_up: false,
            again: None,
            fades: false,
            signs_changed: false,
            room_changed: false,
            quads: vec![],
            asks: vec![],
            needs: FxHashMap::default(),
            waiting: FxHashSet::default(),
            gathered: FxHashMap::default(),
            besides: FxHashMap::default(),
            replaced: Default::default(),
            failed: FxHashMap::default(),
            next: 0,
            jobs: vec![],
            built: vec![],
            gpu,
            ground: None,
            ground_changed: true,
            frame: 0,
            drawn: 0,
            now: 0.,
        }
    }

    pub fn update(&mut self, channel: &str, json: &str) -> bool {
        if self.alone.is_none() && crate::layers::is_of("station", channel) {
            self.be_alone();
        }
        if channel == "signs" {
            return self.host_signs.update(json);
        }
        if channel == "land" {
            let Ok(on) = serde_json::from_str(json) else { return false };
            self.has_land = on;
            return true;
        }
        if let Some(set) = channel.strip_prefix("shapes.") {
            return self.shapes.update(set, json);
        }
        if channel == "overlay" {
            return self.set_overlay(json);
        }
        if channel == VIEWPORT {
            return viewport(&mut self.camera, &mut self.touch, json);
        }
        if channel == ALONG {
            return self.touch.hear(&self.camera, json);
        }
        if channel == LIVE {
            return self.live.hear(json);
        }
        // (several may share a channel: each takes its own from it)
        let layers = self.layers.iter_mut().filter(|(name, _)| crate::layers::is_of(name, channel));
        let is_known = layers.fold(false, |known, (_, l)| l.update(json) | known);
        if let Some(halts) = self.layers.iter_mut().find_map(|(_, l)| l.halts()) {
            *self.live.halts() = halts
        }
        is_known
    }

    fn set_overlay(&mut self, json: &str) -> bool {
        let overlay: Option<Overlay> = match serde_json::from_str(json) {
            Ok(o) => o,
            Err(e) => {
                log::error!("the overlay cannot be read: {e}");
                return false;
            }
        };
        if overlay == self.overlay {
            return true;
        }
        self.overlay = overlay;
        self.overlays += 1;
        let of_it = |(id, need): (&u32, &Need)| matches!(need, Need::Overlay(_)).then_some(*id);
        let gone: Vec<u32> = self.needs.iter().filter_map(of_it).collect();
        gone.into_iter().for_each(|id| self.drop_need(id));
        self.failed.retain(|n, _| !matches!(n, Need::Overlay(_)));
        self.decoding.retain(|(what, _)| *what != What::Overlay);
        self.jobs.retain(|j| j.what != What::Overlay);
        self.built.retain(|(_, b)| !matches!(b.raw, Some((What::Overlay, _))));
        self.covers.clear();
        self.covered.clear();
        true
    }

    /// Where the traveller is seen: where the camera has them that goes along with them, else in the vehicle that carries them.
    fn traveller(&self) -> Option<[f64; 2]> {
        let glides = self.touch.along.traveller().map(|at| lon_lat(at)).map(|[lon, lat]| [lat, lon]);
        glides.or_else(|| self.live.seat())
    }
    pub fn hit(&mut self, channel: &str, at: glam::DVec2) -> Option<String> {
        if channel == "along" {
            let [lat, lon] = self.traveller()?;
            return Some(format!("[{lat},{lon}]"));
        }
        if channel == "shapes" {
            return self.shapes.hit(&self.eye(), at);
        }
        if channel == "signs" {
            let mut signs = std::mem::take(&mut self.host_signs);
            let given = signs.lay(&self.eye());
            self.host_signs = signs;
            return Some(given);
        }
        let mut layers = self.layers.iter().filter(|(name, _)| crate::layers::is_of(name, channel)).map(|(_, l)| l);
        if let Some((_, part)) = channel.split_once('.') {
            return layers.find_map(|l| l.tell(part)).or_else(|| of_live(&self.live, channel, at));
        }
        layers.find_map(|l| l.hit(at)).or_else(|| self.meets(channel, at))
    }
    /// What of a layer stands under a point of the screen, before all land.
    fn meets(&self, channel: &str, at: DVec2) -> Option<String> {
        let eye = self.eye();
        let ray = eye.ray(at);
        let layers = self.layers.iter().filter(|(name, _)| *name == channel);
        let (far, what) = layers.filter_map(|(_, l)| l.meets(&eye, ray)).min_by(|a, b| a.0.total_cmp(&b.0))?;
        let line = ray[1] - ray[0];
        let ground = eye.place(at).map(|p| (eye.round(p) - ray[0]).dot(line) / line.length_squared());
        // (a house in a slope begins a little under it)
        ground.is_none_or(|g| far < g * 1.02).then_some(what)
    }

    pub fn set_style(&mut self, style: &str) -> Result<(), Unknown> {
        self.dress(Arc::new(Style::read(style)?));
        Ok(())
    }
    pub(crate) fn dress(&mut self, style: Arc<Style>) {
        self.style = style;
        self.stamp += 1;
        let of_style = |(id, need): (&u32, &Need)| (!need.is_of_layers()).then_some(*id);
        let gone: Vec<u32> = self.needs.iter().filter_map(of_style).collect();
        gone.into_iter().for_each(|id| self.drop_need(id));
        self.tiles.clear();
        self.failed.clear();
        self.photos.clear();
        self.laid.clear();
        // (the land is the same in every style)
        self.decoding.retain(|(what, _)| what.is_of_layers());
        self.aerial.clear();
        // (they have the numbers of looks in them)
        self.cuts.clear();
        self.looks.clear();
        self.look_list.clear();
        self.written = None;
        self.jobs.retain(|j| j.what.is_of_layers());
        self.built.retain(|(_, b)| b.is_of_layers());
        self.sprite_files = [None, None];
        self.sprite = Sprite::default();
        self.names.forget();
        self.chosen = None;
    }

    pub fn resize(&mut self, width: f64, height: f64, ratio: f64) {
        self.touch.resized(&mut self.camera, glam::DVec2::new(width.max(1.), height.max(1.)));
        self.ratio = ratio;
    }

    fn deepest(&self) -> u8 {
        self.style.sources.iter().map(|s| s.deepest).max().unwrap_or(0)
    }
    /// The map lies on the land: seen from straight above it is as flat as ever.
    fn is_on_land(&self) -> bool {
        self.alone.is_some() || self.has_land && self.camera.pitch > 0.
    }
    /// From now on a station by itself is all there is.
    fn be_alone(&mut self) {
        let map: Vec<u32> = self.needs.keys().copied().collect();
        map.into_iter().for_each(|id| self.drop_need(id));
        (self.has_land, self.land) = (false, Land::default());
        self.cells.clear();
        self.aerial.clear();
        self.tiles.clear();
        self.jobs.clear();
        self.built.clear();
        self.decoding.clear();
        self.layers = vec![("station", Box::<crate::viewer::Viewer>::default())];
        self.names.forget();
        self.alone = Some(Alone::default());
    }
    /// The same as `step` without a map.
    fn step_alone(&mut self, mut alone: Alone, now: f64) -> bool {
        let mut moves = false;
        alone.due = None;
        for (_, layer) in &mut self.layers {
            moves |= layer.lead(&mut crate::layers::Reins {
                camera: &mut self.camera,
                touch: &mut self.touch,
                height: &mut self.land.elevation,
                wider: &mut self.land.wider,
                sky: &mut alone.sky,
                due: &mut alone.due,
                now,
                dark: self.style.ground[1] < 0.5,
            });
        }
        self.alone = Some(alone);
        let wanted: Vec<Range> = self.letters.wanted.iter().cloned().collect();
        wanted.into_iter().for_each(|r| self.need(Need::Letters(r)));
        moves | self.stand()
    }
    /// Metres above the sea of the ground the camera turns about; 0 while the map is flat.
    pub fn elevation(&self) -> f64 {
        if self.is_on_land() {
            self.land.elevation
        } else {
            0.
        }
    }

    /// Where a place is on the screen, on the land as it is drawn; and whether a hill lies before it, or the ground is open there. `None`: behind the eye.
    /// (On the level of a station one looks into it is on that floor.)
    pub fn spot(&self, place: DVec2) -> Option<(DVec2, bool)> {
        let eye = self.eye();
        if self.gpu.stage.is_open(place) {
            let on_floor = self.scene.open.as_ref().map(|o| eye.at(place, o.height(o.shown())));
            return Some((on_floor.unwrap_or_else(|| eye.spot(place))?.0, true));
        }
        Some((eye.spot(place)?.0, eye.is_hidden(place)))
    }
    /// The place that is seen at a point of the screen; over the horizon `None`.
    pub fn place(&self, at: DVec2) -> Option<DVec2> {
        self.eye().place(at)
    }
    fn eye(&self) -> Eye<'_> {
        Eye::new(&self.camera, self.is_on_land().then_some(&self.land))
    }

    /// Files of the ground in sight cannot be had now. They are asked for again.
    pub fn is_held_up(&self) -> bool {
        self.held_up
    }
    /// When a frame has to follow though nothing moves and nobody touches the map.
    pub fn due(&self) -> Option<f64> {
        let alone = self.alone.as_ref().and_then(|a| a.due);
        let live = self.live.due().filter(|_| self.alone.is_none());
        self.again.into_iter().chain(self.touch.due()).chain(alone).chain(live).min_by(f64::total_cmp)
    }

    fn drop_need(&mut self, id: u32) {
        if let Some(need) = self.needs.remove(&id) {
            self.waiting.remove(&need);
            self.asks.push(Ask::Drop { id });
        }
    }

    fn need(&mut self, need: Need) {
        let failed = self.failed.get(&need).map(|f| f.0);
        self.held_up |= failed.is_some() && !need.is_of_layers();
        if self.waiting.contains(&need) {
            return;
        }
        if let Some(at) = failed.filter(|at| *at > self.now) {
            self.again = Some(self.again.map_or(at, |a| a.min(at)));
            return;
        }
        let picture = if self.ratio > 1. { "@2x" } else { "" };
        let address = match &need {
            Need::Photo(t) => filled(&self.style.photos.as_ref().unwrap().address, *t),
            Need::Overlay(t) => self.overlay.as_ref().map(|o| o.address(*t)).unwrap_or_default(),
            Need::Tile(t, source) => filled(&self.style.sources[*source].address, *t),
            Need::Land(t) => land::address(*t),
            Need::SpriteIndex => format!("{}{picture}.json", self.style.sprite),
            Need::SpriteImage => format!("{}{picture}.png", self.style.sprite),
            Need::Letters((font, range)) => {
                let from = u32::from(*range) * 256;
                self.style
                    .letters
                    .replace("{fontstack}", &font.replace(' ', "%20"))
                    .replace("{range}", &format!("{from}-{}", from + 255))
            }
            Need::File(address) | Need::Made(_, _, _, address) | Need::Live(address) | Need::Call(address) => {
                address.clone()
            }
        };
        self.next += 1;
        self.needs.insert(self.next, need.clone());
        self.waiting.insert(need);
        self.asks.push(Ask::Fetch { id: self.next, address });
    }

    /// What was asked for and has not come yet.
    #[cfg(not(target_arch = "wasm32"))]
    pub(crate) fn waited(&self) -> Vec<u32> {
        self.needs.keys().copied().collect()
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
            Answer::Failed if matches!(need, Need::Call(_)) => None,
            Answer::Failed => {
                let times = self.failed.get(&need).map_or(0, |f| f.1) + 1;
                let wait = f64::from(times.min(5)).exp2();
                self.failed.insert(need, (self.now + wait, times));
                return;
            }
        };
        self.failed.remove(&need);
        match need {
            Need::Photo(id) if file.is_none() => {
                self.photos.insert(id, (self.frame, None));
            }
            Need::Land(id) if file.is_none() => {
                self.land.tiles.insert(id, None);
            }
            Need::Overlay(id) if file.is_none() => {
                self.covers.insert(id, (self.frame, None));
            }
            Need::Photo(id) => self.decode(What::Photo, id, vec![file]),
            Need::Overlay(id) => self.decode(What::Overlay, id, vec![file]),
            Need::Land(id) => self.decode(What::Land, id, vec![file]),
            Need::Made(what, id, n, _) => self.gather(what, id, n, file),
            Need::Tile(t, source) => {
                let Some(Slot::Loading(files)) = self.tiles.get_mut(&t) else { return };
                if (t.z, Some(source))
                    == (ROADS.0, self.style.layers.iter().find(|l| l.from == ROADS.1).map(|l| l.source))
                {
                    self.grounds.extend(file.clone().map(|f| ([t.x, t.y], f)))
                }
                files[source] = Some(file);
                if files.iter().all(Option::is_some) {
                    let files = std::mem::take(files).into_iter().flatten().collect();
                    self.tiles.insert(t, Slot::Building);
                    self.jobs.push(Job {
                        style: self.style.clone(),
                        stamp: self.stamp,
                        id: t,
                        files,
                        what: What::Ground,
                    });
                }
            }
            Need::File(address) => {
                for (_, layer) in &mut self.layers {
                    layer.file(&address, file.as_deref(), self.now);
                }
            }
            Need::Live(address) => self.live.file(&address, file.as_deref()),
            Need::Call(address) => self.live.called(&address, file.as_deref()),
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

    /// The next file of those something is made of; it is made as soon as all are there.
    fn gather(&mut self, what: What, id: TileId, n: usize, file: Option<Vec<u8>>) {
        let Some(files) = self.gathered.get_mut(&(what, id)) else { return };
        if n == 0 && file.is_none() {
            self.gathered.remove(&(what, id));
            let rest = |need: &Need| matches!(need, Need::Made(w, i, ..) if (*w, *i) == (what, id));
            let rest: Vec<u32> = self.needs.iter().filter(|(_, need)| rest(need)).map(|(id, _)| *id).collect();
            rest.into_iter().for_each(|id| self.drop_need(id));
            return self.made(what, id, None);
        }
        files[n] = Some(file);
        if files.iter().all(Option::is_some) {
            let files = self.gathered.remove(&(what, id)).into_iter().flatten().flatten();
            let files = files.chain(self.besides.remove(&(what, id)).map(Some)).collect();
            self.decode(what, id, files);
        }
    }
    fn decode(&mut self, what: What, id: TileId, files: Vec<Option<Vec<u8>>>) {
        self.decoding.insert((what, id));
        let stamp = if what == What::Overlay { self.overlays } else { self.stamp };
        self.jobs.push(Job { style: self.style.clone(), stamp, id, files, what });
    }

    fn made(&mut self, what: What, id: TileId, file: Option<&[u8]>) {
        if what == What::Ways {
            self.land.ways.take(id, file);
            self.signs_changed = true;
            return;
        }
        if what == What::Lines {
            return self.live.made(file);
        }
        for (_, layer) in &mut self.layers {
            layer.made(what, id, file, &self.gpu.stage, self.now);
        }
    }

    /// The next tile to build, the nearest to the middle first; what stands on them comes after them.
    pub fn job(&mut self) -> Option<Job> {
        self.job_of(|_| true)
    }
    /// The same for a worker that can do only some of them: the tracks and roads of the vehicles are kept by who is given them first.
    pub fn job_of(&mut self, can: impl Fn(What) -> bool) -> Option<Job> {
        let far = |j: &Job| {
            if j.what.is_of_layers() {
                return f64::MAX;
            }
            let (low, side) = j.id.square();
            (low + side / 2. - self.camera.middle).length_squared()
        };
        let jobs = self.jobs.iter().enumerate().filter(|(_, j)| can(j.what)).map(|(i, j)| (i, far(j)));
        let (i, _) = jobs.min_by(|a, b| a.1.total_cmp(&b.1))?;
        Some(self.jobs.swap_remove(i))
    }

    pub fn built(&mut self, stamp: u32, id: TileId, built: Built) {
        let is_latest = match built.raw {
            Some((What::Overlay, _)) => stamp == self.overlays,
            _ => stamp == self.stamp || built.is_of_layers(),
        };
        if is_latest
            && (if let Some((what, _)) = &built.raw {
                self.decoding.contains(&(*what, id))
            } else {
                matches!(self.tiles.get(&id), Some(Slot::Building))
            })
        {
            self.built.push((id, built));
        }
    }

    /// Takes a built tile in: its looks get their numbers here, and its triangles go to the graphics chip.
    fn take_in(&mut self, id: TileId, mut built: Built) {
        if let Some((what, bytes)) = built.raw {
            self.decoding.remove(&(what, id));
            if what == What::Overlay {
                let alpha = self.overlay.as_ref().map_or(1., |o| o.alpha.clamp(0., 1.));
                let bytes: Vec<u8> = bytes.iter().map(|b| (f64::from(*b) * alpha).round() as u8).collect();
                let image = (bytes.len() == 256 * 256 * 4).then(|| self.gpu.photo(&bytes));
                self.covers.insert(id, (self.frame, image));
            } else if what.is_of_layers() {
                self.made(what, id, Some(&bytes).filter(|b| !b.is_empty()).map(|b| &b[..]));
            } else if what == What::Land {
                let heights = land::parts(&bytes)
                    .map(|(metres, slopes)| Heights::new(metres, self.gpu.slopes(slopes), self.frame));
                self.land.tiles.insert(id, heights);
                self.signs_changed = true;
            } else {
                let image = (bytes.len() == 256 * 256 * 4).then(|| self.gpu.photo(&bytes));
                self.photos.insert(id, (self.frame, image));
            }
            return;
        }
        let numbers: Vec<u16> =
            built.looks.drain(..).map(|look| number_of(&mut self.looks, &mut self.look_list, &look)).collect();
        for v in &mut built.vertices {
            v.look = numbers[usize::from(v.look)];
        }
        let mesh = (!built.indices.is_empty()).then(|| self.gpu.mesh(&built.vertices, &built.indices));
        let kinds = built.sign_kinds.into_iter().map(Arc::new).collect();
        let ready = Ready { houses: built.houses, mesh, runs: built.runs, signs: built.signs, kinds, used: self.frame };
        self.tiles.insert(id, Slot::Here(Box::new(ready)));
        self.signs_changed = true;
    }

    /// Goes on to the time `now` (seconds) and says whether another frame has to follow though nobody touches the map.
    pub fn step(&mut self, now: f64) -> bool {
        self.now = now;
        self.frame += 1;
        if self.alone.is_none() {
            self.live.step(&self.view());
        }
        (self.held_up, self.again) = (false, None);
        if self.touch.is_following() {
            // (the traveller is at their seat)
            let at = self.touch.along.vehicle().map_or_else(|| self.live.seat(), |id| self.live.place(id));
            self.touch.along.drawn = at.map(|[lat, lon]| mercator(lon, lat));
            self.touch.along.is_deep = self.layers.iter().any(|(_, l)| l.is_deep());
        }
        let mut moves = self.touch.step(&mut self.camera, now);
        // A few at a time, so that no frame waits for all of them.
        for (id, built) in self.built.drain(..self.built.len().min(2)).collect::<Vec<_>>() {
            self.take_in(id, built);
        }
        moves |= !self.built.is_empty();
        if let Some(alone) = self.alone.take() {
            return moves | self.step_alone(alone, now);
        }

        let deepest = self.deepest();
        moves |= self.follow_land(now);
        let camera = self.camera;
        self.cut_shapes(&camera);
        let eye = Eye::new(&camera, self.is_on_land().then_some(&self.land));
        let photos = self.style.photos.as_ref();
        let wanted = if eye.has_land() {
            self.cells = eye.cells(DEEPEST_CELL);
            self.aerial = photos.map(|p| p.tiles(&self.cells)).unwrap_or_default();
            let mut seen = FxHashSet::default();
            self.cells.iter().map(|c| c.up_to(deepest)).filter(|t| seen.insert(*t)).collect()
        } else {
            self.cells.clear();
            self.aerial = photos.map(|p| p.tiles(&eye.cells(p.deepest - 1))).unwrap_or_default();
            camera.tiles(deepest)
        };
        self.covered = self.overlay.as_ref().map_or(vec![], |o| match &self.cells[..] {
            [] => o.parts(&camera.tiles(DEEPEST_CELL), camera.zoom),
            cells => o.parts(cells, camera.zoom),
        });
        let deepest_cover = self.overlay.as_ref().map_or(0, |o| o.deepest);
        let covers: FxHashSet<_> = self.covered.iter().map(|t| t.up_to(deepest_cover)).collect();
        let pictures: FxHashSet<_> = self.aerial.iter().copied().collect();
        let heights: FxHashSet<_> = self.cells.iter().map(|c| land::of(*c)).collect();
        let sources = self.style.sources.len();
        // What is on its way and not wanted any more. (While fingers zoom, what they passed by.)
        let is_wanted: FxHashSet<TileId> = wanted.iter().copied().collect();
        let gone: Vec<u32> = (self.needs.iter())
            .filter(|(_, n)| {
                matches!(n, Need::Tile(t, _) if !is_wanted.contains(t))
                    || matches!(n, Need::Photo(t) if !pictures.contains(t))
                    || matches!(n, Need::Overlay(t) if !covers.contains(t))
                    || matches!(n, Need::Land(t) if !heights.contains(t))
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
            } else if !self.decoding.contains(&(What::Photo, id)) {
                self.need(Need::Photo(id));
            }
        }
        for id in covers {
            if let Some((seen, _)) = self.covers.get_mut(&id) {
                *seen = self.frame;
            } else if !self.decoding.contains(&(What::Overlay, id)) {
                self.need(Need::Overlay(id));
            }
        }
        for id in heights {
            if !self.land.tiles.contains_key(&id) && !self.decoding.contains(&(What::Land, id)) {
                self.need(Need::Land(id));
            }
        }
        if self.sprite_files[0].is_none() {
            self.need(Need::SpriteIndex);
        }
        if self.sprite_files[1].is_none() {
            self.need(Need::SpriteImage);
        }
        self.lie();
        self.bring();
        moves | self.stand()
    }

    /// What the live vehicles have to know of the map.
    fn view(&self) -> vehicles::View {
        let c = &self.camera;
        let around = |[w, s, e, n]: [f64; 4]| [s, w, n, e];
        let [lon, lat] = lon_lat(c.middle);
        let is_tilted = c.pitch > 0.;
        // (far enough round it for what is long, and on land for what stands high)
        let far = DVec2::splat(1.5 * c.size.length() * if is_tilted { 3. } else { 1. } / c.world());
        let ([w, n], [e, s]) = (lon_lat(c.middle - far), lon_lat(c.middle + far));
        vehicles::View {
            now: self.now,
            bounds: around(c.bounds()),
            wide: [s, w, n, e],
            middle: [lat, lon],
            zoom: c.zoom,
            tilted: is_tilted,
            scale: c.world() / (ROUND * lat.to_radians().cos()),
            rests: !self.touch.is_moving(),
            calm: self.touch.is_calm(),
            follows: self.touch.along.vehicle().map(Into::into),
            is_whole: self.held_up || self.is_whole(),
        }
    }
    /// Where the vehicles in view are, for the camera of this frame.
    fn lie(&mut self) {
        let view = self.view();
        let (camera, is_on_land) = (self.camera, self.is_on_land());
        let eye = Eye::new(&camera, is_on_land.then_some(&self.land));
        let size = camera.size;
        self.live.lie(&view, &|[lat, lon], metres| {
            let (at, round) = (mercator(lon, lat), metres * view.scale);
            let Some((p, depth)) = eye.spot(at) else {
                // (what is behind the eye may be long enough to be seen)
                let far = (at - camera.middle).length() * camera.world();
                return if far < round + size.y { 2 } else { 0 };
            };
            let off = (-p).max(p - size).max(DVec2::ZERO) - round / depth;
            match off.max_element() {
                d if d <= 0. => 2,
                d if d <= size.max_element() => 1,
                _ => 0,
            }
        });
    }
    /// Has done for them what they wait for.
    fn bring(&mut self) {
        let call = self.live.call().map(|c| Need::Call(c.into()));
        let is_old = |n: &Need| matches!(n, Need::Call(_)) && Some(n) != call.as_ref();
        let old: Vec<u32> = self.needs.iter().filter(|(_, n)| is_old(n)).map(|(id, _)| *id).collect();
        old.into_iter().for_each(|id| self.drop_need(id));
        let files = self.live.files();
        call.into_iter().chain(files.into_iter().map(Need::Live)).for_each(|n| self.need(n));
        for [x, y] in self.live.tiles() {
            let id = TileId { z: ROADS.0, x, y };
            let waits = match self.tiles.get(&id) {
                Some(Slot::Loading(files)) => (0..files.len()).all(|n| !self.failed.contains_key(&Need::Tile(id, n))),
                _ => false,
            };
            if !waits {
                self.live.tile([x, y], self.grounds.get(&[x, y]).map(Vec::as_slice))
            }
        }
        if let Some(files) = self.live.job() {
            self.next += 1;
            self.decode(What::Lines, TileId { z: 0, x: self.next, y: 0 }, files)
        }
    }

    /// Finds out what stands on the land in this frame.
    fn stand(&mut self) -> bool {
        let (mut files, mut makes) = (vec![], vec![]);
        let camera = self.camera;
        let ways = self.land.ways.step(if self.has_land { &self.cells } else { &[] });
        let eye = Eye::new(&camera, (self.alone.is_some() || self.has_land && camera.pitch > 0.).then_some(&self.land));
        // (further out no way is seen to be off the land; the ropes of lifts begin there, `ways::hangs`)
        if world::tilted(&eye) > 0. && camera.zoom > 13. {
            makes.extend(ways.into_iter().map(|(id, files)| (What::Ways, id, files, None)));
        }
        self.gpu.stage.begin();
        let traveller = self.traveller();
        let [replaced, replaces] = &mut self.replaced;
        replaces.clear();
        let mut world = World {
            eye,
            now: self.now,
            calm: self.touch.is_calm(),
            ratio: self.ratio,
            quiet: self.scene.quiet,
            rise: world::rise(&eye),
            dark: self.style.ground[1] < 0.5,
            photos: self.style.photos.as_ref(),
            style: &self.style,
            stage: &mut self.gpu.stage,
            cells: &self.cells,
            replaced,
            replaces,
            layer: 1,
            files: &mut files,
            makes: &mut makes,
            live: &self.live,
            traveller,
        };
        let mut moves = false;
        for (_, layer) in &mut self.layers {
            moves |= layer.stand(&mut world);
            world.layer <<= 1;
        }
        moves |= self.replaced[0] != self.replaced[1];
        self.replaced.swap(0, 1);
        let flat = [self.land.elevation; 2];
        let spans = self.cells.iter().map(|c| self.land.under(*c).map_or(flat, |(_, h)| h.span.map(f64::from)));
        let spans: Vec<_> = spans.collect();
        let (dark, photo) = (self.style.ground[1] < 0.5, self.style.photos.is_some());
        self.gpu.stage.light((&eye, self.ratio), &self.cells, &spans, [dark, photo]);
        let wanted: FxHashSet<_> = makes.iter().map(|(what, id, ..)| (*what, *id)).collect();
        let is_gone = |n: &Need| matches!(n, Need::Made(what, id, ..) if !wanted.contains(&(*what, *id)));
        let gone: Vec<u32> = self.needs.iter().filter(|(_, n)| is_gone(n)).map(|(id, _)| *id).collect();
        gone.into_iter().for_each(|id| self.drop_need(id));
        files.into_iter().for_each(|f| self.need(Need::File(f)));
        self.besides.retain(|key, _| wanted.contains(key));
        self.gathered.retain(|key, _| wanted.contains(key));
        for (what, id, addresses, besides) in makes {
            if !self.decoding.contains(&(what, id)) {
                if let Some(besides) = besides {
                    if addresses.is_empty() {
                        self.decode(what, id, vec![Some(besides)]);
                        continue;
                    }
                    self.besides.insert((what, id), besides);
                }
                let files = self.gathered.entry((what, id)).or_insert_with(|| vec![None; addresses.len()]);
                let missing: Vec<_> =
                    (files.iter().enumerate()).filter_map(|(n, f)| f.is_none().then_some(n)).collect();
                for (n, address) in addresses.into_iter().enumerate().filter(|(n, _)| missing.contains(n)) {
                    self.need(Need::Made(what, id, n, address));
                }
            }
        }
        moves
    }

    /// Keeps the camera's plane at the ground under its middle. - Returns: whether it is still on its way there.
    fn follow_land(&mut self, now: f64) -> bool {
        if !self.is_on_land() {
            // (tilted again, it starts from the ground there)
            self.land.since = None;
            return false;
        }
        let Some(ground) = self.land.height(self.camera.middle) else { return false };
        // (before a steep slope the eye would be inside it: all of it goes up as far as it takes)
        let eye = Eye::new(&self.camera, Some(&self.land));
        let ground = ground + eye.lift(ground);
        let since = self.land.since.replace(now);
        let left = ground - self.land.elevation;
        let share = since.map_or(1., |at| 1. - (-(now - at).max(0.) * 8.).exp());
        self.land.elevation = if left.abs() < 0.2 { ground } else { self.land.elevation + left * share };
        self.land.elevation != ground
    }

    /// Whether what this frame needs of the chip is there. If not, it is being made, and another frame has to follow.
    pub fn can_draw(&mut self) -> bool {
        let photo = self.style.photos.is_some() || self.overlay.is_some();
        let ground = self.alone.is_none().then(|| self.is_on_land());
        self.gpu.is_ready(ground, photo, self.style.relief != usize::MAX)
    }

    /// Draws the map as it is now into `to`. - Returns: whether another frame has to follow.
    pub fn draw(&mut self, to: &wgpu::TextureView, pixels: [u32; 2]) -> bool {
        self.drawn = self.frame;
        let before = self.gpu.stage.maker.made();
        let camera = self.camera;
        let deepest = self.deepest();
        let is_on_land = self.is_on_land();
        let mut wanted =
            if is_on_land { self.cells.iter().map(|c| c.up_to(deepest)).collect() } else { camera.tiles(deepest) };
        let mut seen = FxHashSet::default();
        wanted.retain(|t| seen.insert(*t));
        let shown = shown(&self.tiles, &wanted);
        for (t, _) in &shown {
            if let Some(Slot::Here(r)) = self.tiles.get_mut(t) {
                r.used = self.frame;
            }
        }
        self.forget_old();

        // (borrowed while the rest of the map changes)
        let land = std::mem::take(&mut self.land);
        let eye = Eye::new(&camera, is_on_land.then_some(&land));
        self.scene.below.clear();
        self.scene.quads.clear();
        self.scene.top.clear();
        self.scene.taken.clear();
        self.scene.giving.clear();
        self.scene.places = self.names.places(&eye, &self.sprite);
        self.scene.names.clear();
        self.scene.hidden.clear();
        self.scene.open = None;
        self.scene.signs.clear();
        let was_quiet = std::mem::take(&mut self.scene.quiet);
        self.scene.taken.extend(self.host_signs.seen(&eye).map(|r| r.0));
        let mut moves = false;
        for (_, layer) in &mut self.layers {
            // (each begins above the names)
            let mut frame = crate::layers::Frame {
                camera: &camera,
                eye,
                below: false,
                ratio: self.ratio,
                now: self.now,
                calm: self.touch.is_calm(),
                finger: self.touch.resting(),
                dark: self.style.ground[1] < 0.5,
                tiles: &self.tiles,
                scene: &mut self.scene,
                letters: &mut self.letters,
            };
            moves |= layer.draw(&mut frame);
        }
        let quiet = self.scene.quiet;
        self.signs_changed |= quiet != was_quiet;
        self.room_changed = [&self.scene.taken, &self.scene.giving] != self.reserved.each_ref();
        // (what stands on the land was found before that was known)
        moves |= quiet != was_quiet;
        moves |= self.signs(&eye, &shown);
        self.land = land;

        let stood = [self.gpu.stage.has_ropes, is_on_land];
        let written = Some((camera.zoom, self.look_list.len(), stood, quiet));
        if self.written != written {
            self.written = written;
            self.rows.clear();
            let row = |l: &Look| l.row(camera.zoom, &self.sprite, stood, quiet);
            self.rows.extend(self.look_list.iter().map(row));
            self.gpu.looks(&mut self.rows);
        }
        if let Some(lines) = self.letters.changed.take() {
            self.gpu.letters(&self.letters.pixels, lines);
        }

        let selected = selected(&self.photos, &self.aerial);
        let overlaid = crate::map::selected(&self.covers, &self.covered);
        keep(&mut self.photos, &selected, self.frame);
        keep(&mut self.covers, &overlaid, self.frame);
        if is_on_land {
            self.keep_land();
        }
        let anew = if is_on_land { self.lay(&camera) } else { vec![] };
        self.forget_land();
        self.stale &= is_on_land;
        moves |= self.stale;

        let flat = if is_on_land || self.shapes.is_empty() { vec![] } else { camera.tiles(shapes::DEEPEST) };
        // (cells that are drawn anew have a reason to look unlike before)
        let ground = anew.is_empty().then(|| {
            let mut h = FxHasher::default();
            let place = [camera.middle.x, camera.middle.y, camera.zoom, camera.bearing, camera.pitch];
            place.map(f64::to_bits).hash(&mut h);
            (camera.size.to_array().map(f64::to_bits), camera.covered.map(f64::to_bits), pixels).hash(&mut h);
            (self.stamp, self.sprite.is_here, self.look_list.len(), quiet, &shown, &selected).hash(&mut h);
            (&overlaid, self.overlays).hash(&mut h);
            flat.iter().for_each(|t| self.cuts.get(t).map(|c| c.holds).hash(&mut h));
            if is_on_land {
                self.land.elevation.to_bits().hash(&mut h);
                self.land.span.map(|s| s.map(f64::to_bits)).hash(&mut h);
                for c in &self.cells {
                    let stands = self.laid.get(c).map(|l| l.stands.map_err(f64::to_bits));
                    (c, stands).hash(&mut h);
                }
            }
            bytemuck::cast_slice::<Quad, u8>(&self.scene.below).hash(&mut h);
            self.gpu.stage.state().hash(&mut h);
            h.finish()
        });
        self.ground_changed = ground.is_none() || ground != self.ground;
        self.ground = ground;

        let shade = Shade::of(self.style.ground[1] < 0.5);
        let layers = &self.layers;
        let stands = !self.gpu.stage.is_empty();
        let solids = |pass: &mut Pass| layers.iter().for_each(|(_, l)| l.solid(pass));
        let movers = |pass: &mut Pass| layers.iter().for_each(|(_, l)| l.moving(pass));
        let overs = |pass: &mut Pass| layers.iter().for_each(|(_, l)| l.over(pass));
        let mut picture = Picture {
            colour: self.alone.as_ref().map_or(self.style.ground, |a| a.sky),
            frame: Frame { shade: shade.colours, relief: shade.at(camera.zoom), ..self.sizes() },
            below: &self.scene.below,
            quads: vec![&self.quads[..], &self.scene.quads, &self.scene.top],
            solids: stands.then_some(&solids),
            movers: stands.then_some(&movers),
            overs: stands.then_some(&overs),
            is_still: !self.ground_changed,
            ..Default::default()
        };
        let (world, zoom) = (camera.world(), camera.zoom as f32);
        if is_on_land {
            for c in &anew {
                let (low, side) = c.square();
                let to = DMat4::from_translation(DVec3::new(-1., 1., 0.))
                    * DMat4::from_scale(DVec3::new(2. / side, -2. / side, 1.))
                    * DMat4::from_translation(-low.extend(0.));
                let parts = ground_of(&self.tiles, *c, deepest);
                let quarters = self.style.photos.as_ref().map(|p| p.tiles(&[*c])).unwrap_or_default();
                let ratio = f64::from(CELL) / (side * world);
                let relief = self.land.under(*c).filter(|_| self.style.relief != usize::MAX && !quiet).map(|(t, h)| {
                    let (from, wide) = t.square();
                    let (a, b) = ((low - from) / wide, (low + side - from) / wide);
                    (&h.slopes, [a.x as f32, a.y as f32, b.x as f32, b.y as f32])
                });
                let tile = |t: TileId| Tile {
                    clip: matrix(&to, t),
                    points: (t.square().1 * world / f64::from(EXTENT)) as f32,
                    ratio: ratio as f32,
                    middle: 1.,
                    bridged: f32::from(u8::from(self.gpu.stage.bridged.contains(c))),
                    ..Default::default()
                };
                let covered = self.overlay.as_ref().map(|o| o.parts(&[*c], camera.zoom)).unwrap_or_default();
                let ground = Ground {
                    photos: aerials(&self.photos, &to, &quarters),
                    draws: draws(&self.tiles, &parts, zoom, tile),
                    relief,
                    holes: (self.gpu.stage.holes.iter())
                        .flat_map(|h| h.within(low, side).flat_map(|(_, corners)| corners))
                        .map(|p| to.transform_point3(p.extend(0.)).truncate().as_vec2().into())
                        .collect(),
                    overlay: aerials(&self.covers, &to, &covered),
                    shapes: cut_draws(&self.cuts, &[*c], tile),
                };
                picture.anew.push((&self.laid[c].cell, ground));
            }
            for c in &self.cells {
                let laid = &self.laid[c];
                picture.land.push((&laid.cell, laid.holed, laid.fine));
            }
        } else {
            let to = camera.clip()
                * DMat4::from_scale(DVec3::new(world, world, 1.))
                * DMat4::from_translation(-camera.middle.extend(0.));
            let tile = |t: TileId| Tile {
                clip: matrix(&to, t),
                points: (t.square().1 * world / f64::from(EXTENT)) as f32,
                ratio: self.ratio as f32,
                middle: camera.far() as f32,
                ..Default::default()
            };
            picture.ground = Ground {
                photos: aerials(&self.photos, &to, &self.aerial),
                draws: draws(&self.tiles, &shown, zoom, tile),
                relief: None,
                overlay: aerials(&self.covers, &to, &self.covered),
                shapes: cut_draws(&self.cuts, &flat, tile),
                ..Default::default()
            };
        }
        self.gpu.draw(to, pixels, &picture);
        moves | self.gpu.stage.maker.is_more_than(before)
    }

    fn sizes(&self) -> Frame {
        Frame {
            size: self.camera.size.as_vec2().into(),
            sprite: self.sprite.size.map(|s| s.max(1) as f32),
            letters: [SHEET as f32; 2],
            ..Default::default()
        }
    }

    /// Cuts the host's shapes into the tiles in sight, or into the cells of the land.
    fn cut_shapes(&mut self, camera: &Camera) {
        let frame = self.frame;
        self.shapes.hang(&mut self.land.ways);
        if self.shapes.is_empty() {
            self.cuts.clear();
            return;
        }
        let eye = Eye::new(camera, self.is_on_land().then_some(&self.land));
        let wanted = if eye.has_land() { eye.cells(DEEPEST_CELL) } else { camera.tiles(shapes::DEEPEST) };
        let version = self.shapes.version;
        let mut anew = vec![];
        for t in wanted {
            match self.cuts.get_mut(&t) {
                Some(c) if c.version == version => c.used = frame,
                _ => anew.push(t),
            }
        }
        let (looks, list) = (&mut self.looks, &mut self.look_list);
        let (cuts, gpu) = (&mut self.cuts, &self.gpu);
        let number = |l: &Look| number_of(looks, list, l);
        self.shapes.cut(anew.into_iter(), number, |t, holds, vertices, indices| {
            match cuts.get_mut(&t).filter(|c| c.holds == holds) {
                Some(c) => (c.version, c.used) = (version, frame),
                None => {
                    let mesh = (holds != 0).then(|| (gpu.mesh(vertices, indices), indices.len() as u32));
                    cuts.insert(t, Cut { mesh, holds, version, used: frame });
                }
            }
        });
        let old = cuts.iter().filter(|(_, c)| c.used < frame).map(|(t, c)| (c.used, *t)).collect();
        for t in oldest(old, KEPT) {
            cuts.remove(&t);
        }
    }

    /// Brings the cells of the land in sight up to date. - Returns: those whose pictures have to be drawn now.
    fn lay(&mut self, camera: &Camera) -> Vec<TileId> {
        let deepest = self.deepest();
        let mut anew = vec![];
        let mut again = vec![];
        for c in &self.cells {
            let under = self.land.under(*c);
            let stands = under.map_or(Err(self.land.elevation), |(t, _)| Ok(t));
            let quarters = self.style.photos.as_ref().map(|p| p.tiles(&[*c])).unwrap_or_default();
            let mut holds = FxHasher::default();
            ground_of(&self.tiles, *c, deepest).hash(&mut holds);
            selected(&self.photos, &quarters).hash(&mut holds);
            (
                stands.ok(),
                self.sprite.is_here,
                self.gpu.stage.bridged.contains(c),
                self.gpu.stage.has_ropes,
                self.scene.quiet,
            )
                .hash(&mut holds);
            let mut holed = false;
            let (low, side) = c.square();
            for (id, _) in self.gpu.stage.holes.iter().flat_map(|h| h.within(low, side)) {
                id.hash(&mut holds);
                holed = true;
            }
            if let Some(o) = &self.overlay {
                (selected(&self.covers, &o.parts(&[*c], camera.zoom)), self.overlays).hash(&mut holds);
            }
            self.cuts.get(c).map_or(0, |c| c.holds).hash(&mut holds);
            let holds = holds.finish();
            // (from there on its squares are smaller than the land's anyway)
            let fine = holed && c.z + 1 < DEEPEST_CELL;
            let new = |stands| {
                let cell = self.gpu.cell(&self.land.mesh(*c, fine));
                Laid { cell, used: self.frame, holds, holed, fine, zoom: camera.zoom, stands }
            };
            match self.laid.entry(*c) {
                std::collections::hash_map::Entry::Vacant(e) => {
                    e.insert(new(stands));
                    anew.push(*c);
                }
                std::collections::hash_map::Entry::Occupied(mut e) => {
                    let l = e.get_mut();
                    l.used = self.frame;
                    if l.stands != stands || l.fine != fine {
                        self.gpu.stand(&mut l.cell, &self.land.mesh(*c, fine));
                        (l.stands, l.fine) = (stands, fine);
                    }
                    if l.holds != holds {
                        again.push((f64::MAX, *c, holds, holed));
                    } else if l.zoom != camera.zoom {
                        again.push(((l.zoom - camera.zoom).abs(), *c, holds, holed));
                    }
                }
            }
        }
        // What has changed most first; what is nearest to the middle where it is the same.
        again.sort_by(|a, b| b.0.total_cmp(&a.0));
        self.stale = again.len() > AGAIN;
        for (_, c, holds, holed) in again.into_iter().take(AGAIN) {
            if let Some(l) = self.laid.get_mut(&c) {
                (l.holds, l.holed, l.zoom) = (holds, holed, camera.zoom);
                anew.push(c);
            }
        }
        anew
    }

    /// Between which heights the land in sight lies.
    fn keep_land(&mut self) {
        let mut span = None::<[f64; 2]>;
        for c in &self.cells {
            if let Some((_, h)) = self.land.under(*c) {
                let [low, high] = h.span.map(f64::from);
                span = Some(span.map_or([low, high], |s| [s[0].min(low), s[1].max(high)]));
            }
        }
        self.land.span = span;
        for c in &self.cells {
            if let Some(Some(h)) = self.land.tiles.get_mut(&land::of(*c)) {
                h.used = self.frame;
            }
        }
    }

    /// Heights and pictures of cells that are not seen go: also while the map is flat, or the host has a land of its own.
    fn forget_land(&mut self) {
        let frame = self.frame;
        let old = self.laid.iter().filter(|(_, l)| l.used < frame).map(|(c, l)| (l.used, *c)).collect();
        for c in oldest(old, KEPT_CELLS) {
            self.laid.remove(&c);
        }
        let old = (self.land.tiles.iter())
            .filter_map(|(t, h)| h.as_ref().filter(|h| h.used < frame).map(|h| (h.used, *t)))
            .collect();
        for t in oldest(old, KEPT_LAND) {
            self.land.tiles.remove(&t);
        }
    }

    /// Keeps what room was taken when the names were chosen.
    fn reserve(&mut self) {
        self.reserved[0].clone_from(&self.scene.taken);
        self.reserved[1].clone_from(&self.scene.giving);
    }

    fn signs(&mut self, eye: &Eye, shown: &[(TileId, TileId)]) -> bool {
        let camera = eye.camera;
        let moved = self.chosen.is_none_or(|(_, c)| c != *camera);
        let is_due = self.chosen.is_none_or(|(at, _)| self.now - at >= CHOOSE || self.now < at);
        if (moved || self.signs_changed || self.room_changed) && is_due {
            let mut seen = FxHashSet::default();
            let sources: Vec<Source> = shown
                .iter()
                .filter(|(t, _)| !self.scene.quiet && seen.insert(*t))
                .filter_map(|(t, _)| match self.tiles.get(t) {
                    Some(Slot::Here(r)) => Some(Source { id: *t, signs: &r.signs, kinds: &r.kinds }),
                    _ => None,
                })
                .collect();
            let room = [&self.scene.taken[..], &self.scene.giving];
            self.names.choose(&sources, eye, &mut self.letters, &self.sprite, room);
            self.reserve();
            self.chosen = Some((self.now, *camera));
            (self.signs_changed, self.room_changed) = (false, false);
        }
        let wanted: Vec<Range> = self.letters.wanted.iter().cloned().collect();
        wanted.into_iter().for_each(|r| self.need(Need::Letters(r)));
        self.quads.clear();
        self.fades = self.names.draw(eye, &self.sprite, self.ratio, self.now, &mut self.quads);
        // (chosen for a camera that has moved on: once more when it is due)
        self.fades || self.signs_changed || self.room_changed || self.chosen.is_none_or(|(_, c)| c != *camera)
    }

    fn forget_old(&mut self) {
        let old = (self.tiles.iter())
            .filter_map(|(t, s)| match s {
                Slot::Here(r) if r.used < self.frame => Some((r.used, *t)),
                _ => None,
            })
            .collect();
        for t in oldest(old, KEPT) {
            self.tiles.remove(&t);
        }
        self.forget_grounds();
    }
    fn forget_grounds(&mut self) {
        self.grounds.retain(|[x, y], _| self.tiles.contains_key(&TileId { z: ROADS.0, x: *x, y: *y }));
    }

    /// The device is short of memory, or nobody sees the map: what the last picture was not drawn from goes, and what
    /// each frame is drawn on. All of it is made or asked for again when it is needed.
    pub fn trim(&mut self) {
        let last = self.drawn;
        self.tiles.retain(|_, s| !matches!(s, Slot::Here(r) if r.used < last));
        self.forget_grounds();
        self.photos.retain(|_, (seen, _)| *seen >= last);
        self.covers.retain(|_, (seen, _)| *seen >= last);
        self.cuts.retain(|_, c| c.used >= last);
        self.laid.retain(|_, l| l.used >= last);
        // (heights are farther than their cell where the nearer ones are not there yet)
        let under: FxHashSet<_> = self.cells.iter().filter_map(|c| self.land.under(*c)).map(|(t, _)| t).collect();
        self.land.tiles.retain(|t, h| h.is_none() || under.contains(t));
        self.layers.iter_mut().for_each(|(_, l)| l.trim());
        self.gpu.trim();
    }

    /// Nothing is on its way, and all that can be drawn is.
    pub fn is_whole(&self) -> bool {
        self.waiting.iter().all(Need::is_live)
            && self.decoding.iter().all(|d| d.0 == What::Lines)
            && self.jobs.iter().all(|j| j.what == What::Lines)
            && self.built.iter().all(|(_, b)| matches!(b.raw, Some((What::Lines, _))))
            && !self.signs_changed
            && !self.fades
            && !self.stale
            && !self.held_up
            && self.tiles.values().all(|s| matches!(s, Slot::Here(_)))
    }

    /// For measuring: how many tiles, photos, heights and pictures of cells there are, seen or not.
    pub fn held(&self) -> [usize; 4] {
        let photos = self.photos.values().filter(|(_, image)| image.is_some()).count();
        [self.numbers()[0], photos, self.land.tiles.values().flatten().count(), self.laid.len()]
    }

    /// For measuring: tiles drawn from, corners and looks there are, signs in sight, quads of the last frame.
    pub fn numbers(&self) -> [usize; 4] {
        let here = self.tiles.values().filter(|s| matches!(s, Slot::Here(_))).count();
        [here, self.look_list.len(), self.names.count(), self.quads.len()]
    }
}

/// Who the camera goes along with (src/along.rs): what happens there, and no picture of how it stands.
pub(crate) const ALONG: &str = "along";
/// What the live vehicles have to know (`kante_rules::vehicles::Live::hear`): it is heard once, and no picture of how it stands either.
pub(crate) const LIVE: &str = "live";
/// What they say of themselves: `vehicles.near` of those round a longitude and latitude, else `Live::tell`.
pub(crate) fn of_live(live: &Live, channel: &str, at: DVec2) -> Option<String> {
    match channel.strip_prefix("vehicles.")? {
        "near" => live.near([at.y, at.x]),
        part => live.tell(part),
    }
}
const ROUND: f64 = 40_075_016.686;
pub(crate) const VIEWPORT: &str = "viewport";
/// What covers the map at its edges (null: as before), and whether two fingers turn it.
pub(crate) fn viewport(camera: &mut Camera, touch: &mut Touch, json: &str) -> bool {
    let Ok((edges, rotate)) = serde_json::from_str::<(Option<[f64; 4]>, bool)>(json) else { return false };
    if let Some(edges) = edges {
        touch.cover(camera, edges);
    }
    touch.rotate = rotate;
    true
}

/// The number a look has in the table, a new one if it has none.
fn number_of(looks: &mut FxHashMap<Look, u16>, list: &mut Vec<Look>, look: &Look) -> u16 {
    if let Some(n) = looks.get(look) {
        return *n;
    }
    list.push(look.clone());
    // (65,536 looks are never reached: a style has some hundreds)
    let n = (list.len() - 1).min(usize::from(u16::MAX)) as u16;
    looks.insert(look.clone(), n);
    n
}

/// Pictures that are drawn stay, and of the others those that were seen last.
fn keep(photos: &mut Photos, drawn: &[(TileId, TileId)], frame: u64) {
    for (id, _) in drawn {
        if let Some((seen, _)) = photos.get_mut(id) {
            *seen = frame;
        }
    }
    let old = photos.iter().filter_map(|(id, (seen, _))| (*seen < frame).then_some((*seen, *id))).collect();
    for id in oldest(old, KEPT) {
        photos.remove(&id);
    }
}

/// All but the `kept` that were used last.
fn oldest(mut all: Vec<(u64, TileId)>, kept: usize) -> impl Iterator<Item = TileId> {
    all.sort_unstable();
    all.truncate(all.len().saturating_sub(kept));
    all.into_iter().map(|(_, t)| t)
}

/// The tiles that are drawn, each with the part of it that is seen: those that are wanted, and until one is there
/// what there is of its place, coarser or finer.
fn shown(tiles: &Tiles, wanted: &[TileId]) -> Vec<(TileId, TileId)> {
    let here = |t: &TileId| matches!(tiles.get(t), Some(Slot::Here(_)));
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

/// Whether a house stands at a place; `None`: the tile there has not come yet. A style without houses has none.
pub(crate) fn is_house(tiles: &Tiles, p: DVec2) -> Option<bool> {
    let deepest = tiles.keys().map(|t| t.z).max()?;
    let side = f64::from(deepest).exp2();
    let at = (p * side).max(DVec2::ZERO).as_uvec2();
    let mut t = TileId { z: deepest, x: at.x, y: at.y };
    loop {
        if let Some(Slot::Here(r)) = tiles.get(&t) {
            let (low, side) = t.square();
            let spot = ((p - low) / side * f64::from(EXTENT)).as_vec2().into();
            return Some(r.houses.iter().any(|h| h.holds(spot)));
        }
        t = t.parent()?;
    }
}

/// The same of a cell of the land, which can be a part of the deepest tile there is.
fn ground_of(tiles: &Tiles, cell: TileId, deepest: u8) -> Vec<(TileId, TileId)> {
    let mut out = shown(tiles, &[cell.up_to(deepest)]);
    for (_, part) in out.iter_mut().filter(|(_, part)| cell.is_in(*part)) {
        *part = cell;
    }
    out
}

/// The photos there are for places, each as fine as it is.
fn selected(photos: &Photos, places: &[TileId]) -> Vec<(TileId, TileId)> {
    let here = |t: &TileId| matches!(photos.get(t), Some((_, Some(_))));
    places.iter().filter_map(|p| Some((std::iter::successors(Some(*p), |t| t.parent()).find(here)?, *p))).collect()
}

/// - `to`: from the world, 0…1, to the clip space
fn aerials<'a>(photos: &'a Photos, to: &DMat4, places: &[TileId]) -> Vec<Aerial<'a>> {
    let at = |p: DVec2| *to * p.extend(0.).extend(1.);
    (selected(photos, places).into_iter())
        .filter_map(|(id, part)| {
            let texture = photos.get(&id)?.1.as_ref()?;
            Some(Aerial { texture, corners: crate::photo::corners(at, id, part) })
        })
        .collect()
}

fn matrix(to: &DMat4, t: TileId) -> [[f32; 4]; 4] {
    let (low, side) = t.square();
    let scale = side / f64::from(EXTENT);
    let all = *to * DMat4::from_translation(low.extend(0.)) * DMat4::from_scale(DVec3::new(scale, scale, 1.));
    all.as_mat4().to_cols_array_2d()
}

fn draws<'a>(tiles: &'a Tiles, shown: &[(TileId, TileId)], zoom: f32, tile: impl Fn(TileId) -> Tile) -> Vec<Draw<'a>> {
    let one = |(t, part): &(TileId, TileId)| {
        let Some(Slot::Here(r)) = tiles.get(t) else { return None };
        let mesh = r.mesh.as_ref()?;
        let mut runs: [Vec<std::ops::Range<u32>>; 2] = Default::default();
        for run in r.runs.iter().filter(|r| zoom >= r.least && zoom < r.most) {
            let runs = &mut runs[usize::from(run.over)];
            match runs.last_mut() {
                Some(last) if last.end == run.from => last.end = run.to,
                _ => runs.push(run.from..run.to),
            }
        }
        let (low, side) = t.square();
        let (from, wide) = part.square();
        let corner = (from - low) / side * f64::from(EXTENT);
        let end = corner + wide / side * f64::from(EXTENT);
        let part = [corner.x as f32, corner.y as f32, end.x as f32, end.y as f32];
        Some(Draw { mesh, runs, tile: Tile { part, ..tile(*t) } })
    };
    shown.iter().filter_map(one).collect()
}

/// The host's shapes on tiles, or on cells.
fn cut_draws<'a>(cuts: &'a FxHashMap<TileId, Cut>, places: &[TileId], tile: impl Fn(TileId) -> Tile) -> Vec<Draw<'a>> {
    let all = [0., 0., EXTENT, EXTENT];
    let one = |t: &TileId| {
        let (mesh, count) = cuts.get(t)?.mesh.as_ref()?;
        Some(Draw { mesh, runs: [vec![], std::iter::once(0..*count).collect()], tile: Tile { part: all, ..tile(*t) } })
    };
    places.iter().filter_map(one).collect()
}
