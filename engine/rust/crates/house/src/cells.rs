//! Which files there are: every dataset is a regular grid, so that its tree of tilesets need not be read. A cell without
//! buildings has no file.
use crate::geo::A;
use serde::Deserialize;

pub const BASE: &str = "https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/";

#[derive(Clone, Debug, PartialEq)]
pub struct Dataset {
    base: String,
    level: u32,
    /// Degrees: the south-west corner, and how large a cell is.
    from: [f64; 2],
    step: [f64; 2],
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct Cell {
    pub dataset: u8,
    pub x: u32,
    pub y: u32,
}

#[derive(Deserialize)]
struct Tileset {
    root: Node,
}
#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Node {
    bounding_volume: Volume,
    children: Vec<Node>,
    content: Option<Content>,
}
#[derive(Default, Deserialize)]
#[serde(default)]
struct Volume {
    region: Vec<f64>,
}
#[derive(Deserialize)]
struct Content {
    uri: String,
}

/// The tilesets of the datasets, of the root's `tileset.json`.
pub fn tilesets(json: &[u8]) -> Option<Vec<String>> {
    let root = serde_json::from_slice::<Tileset>(json).ok()?.root;
    let uris = root.children.into_iter().filter_map(|c| c.content).map(|c| c.uri);
    let full = |u: String| if u.starts_with("https://") { u } else { format!("{BASE}{}", u.trim_start_matches("./")) };
    Some(uris.map(full).filter(|u| level(u).is_some()).collect())
}
/// Where the files with the buildings themselves are, by the dataset's name.
fn level(url: &str) -> Option<u32> {
    match url.strip_suffix("/tileset.json")?.rsplit('/').next()? {
        "sb2_0" => Some(9),
        "sb3_0" => Some(11),
        _ => None,
    }
}

impl Dataset {
    /// From its own `tileset.json`.
    pub fn read(url: &str, json: &[u8]) -> Option<Self> {
        let level = level(url)?;
        let region = serde_json::from_slice::<Tileset>(json).ok()?.root.bounding_volume.region;
        let [w, s, e, n] = <[f64; 4]>::try_from(region.get(..4)?).ok()?.map(f64::to_degrees);
        let cells = f64::from(1_u32 << level);
        let step = [(e - w) / cells, (n - s) / cells];
        let base = url.strip_suffix("tileset.json")?.to_owned();
        (step[0] > 0. && step[1] > 0.).then_some(Self { base, level, from: [w, s], step })
    }
    pub fn url(&self, c: Cell) -> String {
        format!("{}{}/{}/{}.b3dm", self.base, self.level, c.x, c.y)
    }
    /// West, south, east, north.
    pub fn ends(&self, c: Cell) -> [f64; 4] {
        let at =
            |x: u32, y: u32| [self.from[0] + f64::from(x) * self.step[0], self.from[1] + f64::from(y) * self.step[1]];
        let ([w, s], [e, n]) = (at(c.x, c.y), at(c.x + 1, c.y + 1));
        [w, s, e, n]
    }
    fn at(&self, [lon, lat]: [f64; 2]) -> [f64; 2] {
        [(lon - self.from[0]) / self.step[0], (lat - self.from[1]) / self.step[1]].map(f64::floor)
    }
}

/// The cells of all datasets that reach nearer to a place than so many metres, and how near each is.
pub fn around(datasets: &[Dataset], [lon, lat]: [f64; 2], radius: f64) -> Vec<(Cell, f64)> {
    let ky = A.to_radians();
    let kx = ky * lat.to_radians().cos();
    let mut out = Vec::new();
    for (k, d) in datasets.iter().enumerate() {
        let [x0, y0] = d.at([lon - radius / kx, lat - radius / ky]).map(|v| v.max(0.) as u32);
        let last = f64::from((1_u32 << d.level) - 1);
        let [x1, y1] = d.at([lon + radius / kx, lat + radius / ky]).map(|v| v.min(last));
        for x in x0..(x1 + 1.).max(0.) as u32 {
            for y in y0..(y1 + 1.).max(0.) as u32 {
                let cell = Cell { dataset: k as u8, x, y };
                let [w, s, e, n] = d.ends(cell);
                let far = (kx * (w - lon).max(lon - e).max(0.)).hypot(ky * (s - lat).max(lat - n).max(0.));
                if far <= radius {
                    out.push((cell, far));
                }
            }
        }
    }
    out
}
/// Where a finer dataset would have what lies here. The one with larger files has the older survey, and no building twice.
pub fn finer(datasets: &[Dataset], than: Cell, place: [f64; 2]) -> impl Iterator<Item = Cell> + '_ {
    let level = datasets.get(than.dataset as usize).map_or(u32::MAX, |d| d.level);
    datasets.iter().enumerate().filter(move |(_, d)| d.level > level).filter_map(move |(k, d)| {
        let at = d.at(place);
        at.iter().all(|&v| v >= 0. && v < f64::from(1_u32 << d.level)).then(|| Cell {
            dataset: k as u8,
            x: at[0] as u32,
            y: at[1] as u32,
        })
    })
}
/// The coarser datasets first: what they have is not asked for twice.
pub fn order(datasets: &mut [Dataset]) {
    datasets.sort_by_key(|d| d.level);
}
