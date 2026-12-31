//! What the levels need of an open station's records, in the model's metres.
use super::*;

#[derive(Deserialize)]
pub(super) struct Floor {
    pub id: f64,
    pub z: f64,
    #[serde(default)]
    pub name: String,
    number: Option<f64>,
}
impl Floor {
    /// As the platforms' signs and the timetable count it.
    pub fn number(&self) -> f64 {
        self.number.unwrap_or(self.id)
    }
}
#[derive(Deserialize)]
pub(super) struct Slab {
    pub level: f64,
    pub rings: Vec<Line>,
}
#[derive(Deserialize, Clone)]
pub(super) struct Track {
    pub line: Line,
    pub level: f64,
    pub z: f64,
    #[serde(default)]
    pub kind: Option<String>,
}
impl Track {
    pub fn is_tram(&self) -> bool {
        self.kind.as_deref() == Some("tram")
    }
}
#[derive(Deserialize)]
#[serde(default)]
#[derive(Default)]
pub(super) struct Connector {
    pub kind: String,
    pub pts: Vec<[f64; 3]>,
    width: Option<f64>,
    pub steps: Option<f64>,
    pub dir: Option<String>,
    pub xy: Option<Point>,
    pub zs: Vec<f64>,
}
impl Connector {
    pub fn is_lift(&self) -> bool {
        self.kind == "elevator"
    }
    pub fn wide(&self) -> f64 {
        self.width.filter(|&w| w != 0.).unwrap_or(1.5).clamp(1., 2.6)
    }
    /// A flight, a belt or a ramp that ends or bends about at this height.
    pub fn meets(&self, z: f64) -> bool {
        self.pts.iter().any(|p| (p[2] - z).abs() < 0.8)
    }
    pub fn line(&self) -> Line {
        self.pts.iter().map(|&[x, y, _]| [x, y]).collect()
    }
}
#[derive(Deserialize)]
pub(super) struct Room {
    pub ring: Line,
    pub level: f64,
    #[serde(default)]
    pub name: Option<String>,
}
#[derive(Deserialize)]
pub(super) struct Wall {
    #[serde(default)]
    pub kind: String,
    pub level: f64,
    pub line: Line,
}
#[derive(Deserialize)]
pub(super) struct Block {
    pub level: f64,
    pub ring: Line,
}
#[derive(Deserialize, Default)]
#[serde(default)]
pub(super) struct Inside {
    pub walls: Vec<Wall>,
    pub fills: Vec<Block>,
    pub pillars: Vec<Block>,
}
#[derive(Deserialize)]
pub(super) struct Label {
    pub kind: String,
    #[serde(default)]
    pub text: String,
    pub x: f64,
    pub y: f64,
    pub z: f64,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Solid {
    pub key: String,
    pub name: String,
    #[serde(default)]
    pub attribution: Vec<String>,
    pub street: Option<f64>,
    /// The lowest first.
    pub levels: Vec<Floor>,
    pub offered: Vec<f64>,
    pub slabs: Vec<Slab>,
    pub tracks: Vec<Track>,
    pub connectors: Vec<Connector>,
    pub rooms: Vec<Room>,
    pub walls: Vec<Wall>,
    #[serde(default)]
    pub labels: Vec<Label>,
    #[serde(default)]
    track_bed_depths: HashMap<String, f64>,
    #[serde(default)]
    pub av: Option<Inside>,
}

#[derive(Deserialize)]
pub(super) struct Stop {
    #[serde(default)]
    pub uic: String,
    #[serde(rename = "ref", default)]
    pub platform: Option<String>,
    #[serde(default)]
    pub mode: String,
    pub level: f64,
    pub xy: Point,
    #[serde(default)]
    pub nodes: Vec<i64>,
}
impl Stop {
    /// The platform a train stops at.
    pub fn train(&self) -> Option<&str> {
        self.platform.as_deref().filter(|p| self.mode == "train" && !p.is_empty())
    }
}
#[derive(Deserialize)]
pub(super) struct Entrance {
    #[serde(default)]
    pub name: Option<String>,
    pub level: f64,
    pub xy: Point,
}
#[derive(Deserialize)]
pub(super) struct Sector {
    #[serde(rename = "ref", default)]
    pub platform: Option<String>,
    #[serde(default)]
    pub name: Option<String>,
    pub xy: Option<Point>,
}
#[derive(Deserialize)]
pub(super) struct Poi {
    pub kind: String,
    pub level: f64,
    #[serde(default)]
    pub name: Option<String>,
    pub xy: Point,
}
#[derive(Deserialize)]
struct Area {
    kind: String,
    level: f64,
    ring: Line,
}
#[derive(Deserialize)]
#[serde(default)]
#[derive(Default)]
pub(super) struct Model {
    #[serde(default)]
    pub attribution: Vec<String>,
    /// Longitude and latitude.
    pub origin: Point,
    pub uics: Vec<String>,
    pub stops: Vec<Stop>,
    pub entrances: Vec<Entrance>,
    pub sectors: Vec<Sector>,
    pub pois: Vec<Poi>,
    areas: Vec<Area>,
    /// Metres over the street by level.
    heights: Vec<Point>,
}
impl Model {
    pub fn height(&self, level: f64) -> f64 {
        let rows: Vec<_> = self.heights.iter().map(|&[l, z]| (l, z)).collect();
        kante_ways::level_height(&rows, level)
    }
    pub fn trains(&self) -> impl Iterator<Item = (&Stop, &str)> {
        self.stops.iter().filter_map(|s| Some((s, s.train()?)))
    }
    pub fn platforms(&self, level: f64) -> impl Iterator<Item = &Line> {
        self.areas.iter().filter(move |a| a.level == level && a.kind == "platform").map(|a| &a.ring)
    }
}

pub(super) struct Plan {
    pub model: Model,
    pub solid: Solid,
    /// What tells its floors from the numbers of its signs, if they differ.
    pub signs: Option<kante_ways::Signs>,
    /// The walls of each floor with their doorways, as the eye-height view has them.
    walls: Vec<(f64, Vec<Line>)>,
}
impl Plan {
    pub fn open(id: u64) -> Result<Self, String> {
        let station = crate::library::get(id).ok_or("unknown station")?;
        let (model, solid) = station.records();
        let walls = viewer::Handle::try_from(id)?.walls();
        Ok(Self {
            model: serde_json::from_value(model).map_err(|e| format!("station model: {e}"))?,
            solid: serde_json::from_value(solid.ok_or("a station without its floors")?)
                .map_err(|e| format!("solid: {e}"))?,
            signs: station.graph.signs(),
            walls: walls.into_iter().map(|(l, s)| (l, s.into_iter().map(|s| s.to_vec()).collect())).collect(),
        })
    }
    /// The floors one can look at, the lowest first. None: there is nothing to choose, and no button.
    pub fn offered(&self) -> Vec<&Floor> {
        self.solid.levels.iter().filter(|l| self.solid.offered.contains(&l.id)).collect()
    }
    pub fn bed_depth(&self, level: f64) -> f64 {
        self.solid.track_bed_depths.get(&(level.round() as i64).to_string()).copied().unwrap_or(1.1)
    }
    /// Trains stop at it.
    pub fn has_tracks(&self, level: f64) -> bool {
        self.solid.tracks.iter().any(|t| !t.is_tram() && t.level == level)
    }
    pub fn slabs(&self, level: f64) -> impl Iterator<Item = &Slab> {
        self.solid.slabs.iter().filter(move |s| s.level == level && !s.rings.is_empty())
    }
    pub fn walls(&self, level: f64) -> &[Line] {
        self.walls.iter().find(|w| w.0 == level).map_or(&[], |w| &w.1)
    }
    pub fn is_on_floor(&self, level: f64, p: Point) -> bool {
        self.slabs(level).any(|s| inside(p, &s.rings[0]))
    }
    /// The edges of the platforms, where the white line goes along: pieces of about 2 m.
    pub fn platform_edges(&self, level: f64) -> Vec<Segment> {
        const NEAR: f64 = 3.2;
        let tracks = || self.solid.tracks.iter().filter(|t| t.level == level);
        let rails: Vec<(Segment, [f64; 4])> =
            tracks().flat_map(|t| t.line.windows(2)).map(|s| ([s[0], s[1]], bounds(s))).collect();
        let is_near = |p: Point| {
            rails.iter().any(|&(s, [l, b, r, t])| {
                p[0] > l - NEAR && p[0] < r + NEAR && p[1] > b - NEAR && p[1] < t + NEAR && distance(p, s) < NEAR
            })
        };
        let mut out = vec![];
        for [a, b] in self.slabs(level).flat_map(|s| edges(&s.rings[0])) {
            let v = sub(b, a);
            let l = len(v);
            if l < 0.05 {
                continue;
            }
            let n = (l / 2.).ceil().max(1.);
            for j in 0..n as usize {
                let at = |f: f64| add(a, v, (j as f64 + f) / n);
                if is_near(at(0.5)) {
                    out.push([at(0.), at(1.)]);
                }
            }
        }
        out
    }
}
