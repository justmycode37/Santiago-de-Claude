//! App layers belong to one map and survive style changes. Hosts send data and pick results.
//! Coordinates and font sizes are logical points, colours are straight RGBA bytes.
use crate::land::Eye;
use crate::letters::{Block, Letters, Setting, EM};
use crate::names::Quad;
use crate::world::{Pass, Stage, World};
use crate::{Camera, TileId, Touch, What};
use glam::{DVec2, DVec3};
use rustc_hash::FxHashMap;

/// (it may go to another thread, but in the browser, where the graphics chip cannot)
pub trait Layer: wgpu::WasmNotSend {
    fn update(&mut self, json: &str) -> bool;
    /// Returns true while another frame is needed.
    fn draw(&mut self, frame: &mut Frame<'_>) -> bool;
    fn hit(&self, point: DVec2) -> Option<String>;
    /// What the layer knows besides, as JSON: `part` is what follows the point in a channel (`levels.places`).
    fn tell(&self, _part: &str) -> Option<String> {
        None
    }
    /// Whether one looks into a station by it: the camera that goes along with somebody stays near there.
    fn is_deep(&self) -> bool {
        false
    }
    /// Where trams halt and trains have their sectors, if an app has told of it since this was asked last.
    fn halts(&mut self) -> Option<kante_rules::vehicles::Halts> {
        None
    }
    /// A file asked for with `Frame::ask`; nothing: there is none. A layer keeps what it needs, or adds its pictures.
    fn file(&mut self, _address: &str, _file: Option<&[u8]>, _now: f64) {}

    /// What of it stands on the land in this frame (src/world.rs); it comes before anything of the frame is drawn.
    /// - Returns: whether another frame is needed.
    fn stand(&mut self, _world: &mut World<'_>) -> bool {
        false
    }
    /// Draws that. It may look unlike the frame before only by what was given to the chip (`Stage`) or by where it stands:
    /// else the picture of that frame is shown again.
    fn solid(&self, _pass: &mut Pass<'_, '_>) {}
    /// Draws what of it moves: after all that is solid and all that lies on the ground, so that it hides both.
    fn moving(&self, _pass: &mut Pass<'_, '_>) {}
    /// Draws what of it is mixed with all that is solid (`When::Over`), once that is there.
    fn over(&self, _pass: &mut Pass<'_, '_>) {}
    /// What was asked for with `World::make`, ready to be kept; nothing: there is none.
    fn made(&mut self, _what: What, _id: TileId, _file: Option<&[u8]>, _stage: &Stage, _now: f64) {}
    /// What of it the line of sight `ray` meets first (`Eye::ray`): how much of the line is before it, and what it is.
    fn meets(&self, _eye: &Eye<'_>, _ray: [DVec3; 2]) -> Option<(f64, String)> {
        None
    }
    /// A scene of its own, without a map round it (`station`): it leads the camera itself, before anything of a frame.
    /// - Returns: whether another frame is needed.
    fn lead(&mut self, _reins: &mut Reins<'_>) -> bool {
        false
    }
    /// The device is short of memory: what the last frame was not drawn from goes.
    fn trim(&mut self) {}
}

/// What such a scene has in its hands.
pub struct Reins<'a> {
    pub camera: &'a mut Camera,
    pub touch: &'a mut Touch,
    /// Metres up of what the camera looks at, and how much more it sees than its lens does (0: no more).
    pub height: &'a mut f64,
    pub wider: &'a mut f64,
    /// What is behind everything.
    pub sky: &'a mut [f32; 4],
    /// When the next frame has to come though nothing moves.
    pub due: &'a mut Option<f64>,
    pub now: f64,
    pub dark: bool,
}

pub type Layers = Vec<(&'static str, Box<dyn Layer>)>;

/// In the order they are drawn: the last lies over the others and keeps clear of their names.
pub fn standard() -> Layers {
    vec![
        ("scenery", Box::<crate::houses::Houses>::default()),
        ("scenery", Box::<crate::trees::Trees>::default()),
        ("scenery", Box::<crate::dug::Works>::default()),
        ("scenery", Box::<crate::bridges::Bridges>::default()),
        ("scenery", Box::<crate::landmarks::Landmarks>::default()),
        ("scenery", Box::<crate::cableways::Cableways>::default()),
        ("stations", Box::<crate::stations::Stations>::default()),
        ("levels", Box::<crate::levels::Levels>::default()),
        ("transit", Box::<crate::transit::Transit>::default()),
        ("vehicles", Box::new(crate::vehicles::Vehicles::live())),
        ("follow", Box::<crate::vehicles::follow::Traveller>::default()),
        ("hill", Box::<crate::hill::Hill>::default()),
    ]
}

/// Each independent stream can have its own snapshot, e.g. transit.route and transit.stops.
pub(crate) fn is_of(name: &str, channel: &str) -> bool {
    channel.split('.').next() == Some(name)
}

#[derive(Default)]
pub(crate) struct Scene {
    blocks: FxHashMap<String, Block>,
    /// What lies on the ground, and what stands over the map's names.
    pub below: Vec<Quad>,
    pub quads: Vec<Quad>,
    /// What stands over all layers.
    pub top: Vec<Quad>,
    pub taken: Vec<[f64; 4]>,
    /// What makes way for the names of towns and villages, and where these stand.
    pub giving: Vec<[f64; 4]>,
    pub places: Vec<[f64; 4]>,
    /// Those of them that are names of layers.
    pub names: Vec<[f64; 4]>,
    /// Stops that have signs of their own on what is open.
    pub hidden: Vec<String>,
    /// The level of a station one looks into, and what there is to read on it, for the layer of the journey.
    pub open: Option<crate::levels::Open>,
    pub signs: Vec<crate::transit::Hit>,
    /// The platforms the journey is still to leave from, as its boards said them last: they are not signed twice.
    pub boards: Vec<String>,
    /// A journey is looked at as a whole: the map leaves out its names and what is no help on the way.
    pub quiet: bool,
}

impl Scene {
    fn quads(&mut self, below: bool) -> &mut Vec<Quad> {
        if below {
            &mut self.below
        } else {
            &mut self.quads
        }
    }
}

pub struct Frame<'a> {
    pub camera: &'a Camera,
    /// Where places are on the screen, on the land as it is drawn. A copy of it outlives a borrow of the frame.
    pub eye: Eye<'a>,
    /// What is drawn from here on lies on the ground: under the map's names, and under what the host draws over the
    /// ground in 3D (docs/map-engine.md, "Two surfaces"). Else it stands over all of that.
    pub below: bool,
    pub now: f64,
    /// Less motion was asked for.
    pub calm: bool,
    /// Where a finger lies that has not moved the map.
    pub finger: Option<DVec2>,
    pub ratio: f64,
    pub dark: bool,
    pub(crate) letters: &'a mut Letters,
    pub(crate) scene: &'a mut Scene,
    pub(crate) tiles: &'a crate::map::Tiles,
}

impl Frame<'_> {
    /// Points of the screen, and how far away it is (1: as the middle); `None` behind the eye or behind a hill.
    pub fn see(&self, p: DVec2) -> Option<(DVec2, f64)> {
        self.eye.see(p)
    }
    /// Metres above the plane of the map's middle; 0 on the flat map.
    pub fn height(&self, p: DVec2) -> f64 {
        self.eye.height(p)
    }

    pub fn triangle(&mut self, points: [[f32; 2]; 3], colour: [u8; 4]) {
        self.scene.quads(self.below).push(Quad::triangle(points, colour));
    }

    /// Reserve a rectangle (left, top, right, bottom) before ground labels compete.
    pub fn reserve(&mut self, rect: [f32; 4]) {
        self.scene.taken.push(rect.map(f64::from));
    }

    /// The same for what makes way for the names of towns and villages (`places`).
    pub fn give(&mut self, rect: [f32; 4]) {
        self.scene.giving.push(rect.map(f64::from));
    }
    /// Where the names of towns and villages stand: left, top, right, bottom.
    pub fn places(&self) -> &[[f64; 4]] {
        &self.scene.places
    }

    /// The same for a name, which the layers after this one keep clear of too (`names`): a station's under a train's badge.
    pub fn reserve_name(&mut self, rect: [f32; 4]) {
        self.reserve(rect);
        self.scene.names.push(rect.map(f64::from));
    }
    /// The names of the layers before this one in `standard`, in this frame: left, top, right, bottom.
    pub fn names(&self) -> &[[f64; 4]] {
        &self.scene.names
    }

    /// The layers after this one show nothing of these stops in this frame (UIC): they have signs of their own.
    pub fn hide_stops(&mut self, stops: &[String]) {
        self.scene.hidden.extend_from_slice(stops);
    }

    /// Whether a house of the map stands at a place; a roof on pillars, as over platforms, is none. `None`: not known yet.
    /// (It looks through a town's plans: ask once for each place and keep the answer.)
    pub fn is_house(&self, p: DVec2) -> Option<bool> {
        crate::map::is_house(self.tiles, p)
    }

    fn prepare(&mut self, text: &str) {
        if self.scene.blocks.contains_key(text) {
            return;
        }
        let how =
            Setting { font: "Frutiger Neue Condensed Bold".into(), line: 1.05, widest: 0., apart: 0., justify: 0.5 };
        if let Some(block) = self.letters.set(text, &how) {
            if self.scene.blocks.len() >= 4096 {
                self.scene.blocks.clear();
            }
            self.scene.blocks.insert(text.to_owned(), block);
        }
    }

    pub fn measure(&mut self, text: &str, size: f32) -> [f32; 2] {
        self.prepare(text);
        self.scene.blocks.get(text).map_or_else(
            || [text.chars().count() as f32 * size * 0.55, size],
            |block| block.size.map(|s| s * size / EM),
        )
    }

    /// Writes along a line of the world, with the middle at `share` of its length, if it is long and straight enough
    /// there and nothing else is written or stands there; it makes way for the names of towns and villages. - Returns: whether it did.
    pub fn along(
        &mut self,
        (line, share): (&[DVec2], f64),
        text: &str,
        size: f32,
        colour: [u8; 4],
        halo: [u8; 4],
        width: f32,
    ) -> bool {
        self.prepare(text);
        let Some(block) = self.scene.blocks.get(text) else { return false };
        let scale = size / EM;
        let Some(places) = crate::names::follow(line, share, block, scale, &self.eye) else { return false };
        let r = f64::from(size) * 0.6;
        let rooms: Vec<[f64; 4]> = places.iter().map(|(p, _)| [p.x - r, p.y - r, p.x + r, p.y + r]).collect();
        let meets = |a: &[f64; 4], b: &[f64; 4]| a[0] < b[2] && b[0] < a[2] && a[1] < b[3] && b[1] < a[3];
        let s = &self.scene;
        if rooms.iter().any(|a| [&s.taken, &s.giving, &s.places].into_iter().flatten().any(|b| meets(a, b))) {
            return false;
        }
        let letters: Vec<_> = places
            .into_iter()
            .zip(&block.letters)
            .map(|((p, angle), l)| {
                let off = [-l.letter.wide * l.scale / 2., l.y - block.size[1] / 2.].map(|v| f64::from(v * scale));
                (p + DVec2::from_angle(angle).rotate(off.into()), angle, l)
            })
            .collect();
        let out = if self.below { &mut self.scene.below } else { &mut self.scene.quads };
        crate::names::write_letters(out, &letters, scale, self.ratio, colour, halo, width, 0.);
        self.scene.giving.extend(rooms);
        true
    }

    pub fn text(&mut self, center: [f32; 2], text: &str, size: f32, colour: [u8; 4], halo: [u8; 4], width: f32) {
        if size <= 0. || text.is_empty() {
            return;
        }
        self.prepare(text);
        let Some(block) = self.scene.blocks.get(text) else { return };
        let scale = size / EM;
        let corner = DVec2::from(center.map(f64::from)) - DVec2::from(block.size.map(|v| f64::from(v * scale / 2.)));
        let letters = block
            .letters
            .iter()
            .map(|l| (corner + DVec2::new((l.x * scale).into(), (l.y * scale).into()), 0., l))
            .collect::<Vec<_>>();
        let out = if self.below { &mut self.scene.below } else { &mut self.scene.quads };
        crate::names::write_letters(out, &letters, scale, self.ratio, colour, halo, width, 0.);
    }
}
