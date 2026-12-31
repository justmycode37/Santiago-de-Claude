//! How high the rails of a station lie, for a journey's line and the vehicles on them: the drawn land is flatter there
//! than it is.
use crate::file::Track;
use glam::{Vec2, Vec3};
use rustc_hash::FxHashMap;

const CELL: f32 = 16.;
/// How far beside the middle of a track something still is on it, metres: the next one is 3.8 m away or more.
pub const BESIDE: f32 = 1.8;

#[derive(Clone, Debug, Default)]
pub struct Rails {
    /// Metres round the station's middle, heights over its level.
    pieces: Vec<[Vec3; 2]>,
    cells: FxHashMap<[i32; 2], Vec<u32>>,
}

fn cell(p: Vec2) -> [i32; 2] {
    (p / CELL).floor().as_ivec2().into()
}

impl Rails {
    pub fn new(pieces: Vec<[Vec3; 2]>) -> Self {
        let mut cells = FxHashMap::<_, Vec<u32>>::default();
        for (n, [a, b]) in pieces.iter().enumerate() {
            let from = cell(a.min(*b).truncate() - BESIDE);
            let to = cell(a.max(*b).truncate() + BESIDE);
            for (x, y) in (from[0]..=to[0]).flat_map(|x| (from[1]..=to[1]).map(move |y| (x, y))) {
                cells.entry([x, y]).or_default().push(n as u32);
            }
        }
        Self { pieces, cells }
    }
    pub fn pieces(&self) -> &[[Vec3; 2]] {
        &self.pieces
    }
    pub fn of(tracks: &[Track]) -> Vec<[Vec3; 2]> {
        tracks.iter().flat_map(|t| t.line.windows(2)).map(|w| [w[0], w[1]]).filter(|[a, b]| a != b).collect()
    }
    /// Metres over the station's level of the nearest rail; `None` beside the tracks.
    pub fn height(&self, at: Vec2) -> Option<f32> {
        let mut best = (BESIDE, None);
        for &i in self.cells.get(&cell(at))? {
            let [a, b] = self.pieces[i as usize];
            let (from, d) = (a.truncate(), (b - a).truncate());
            let t = ((at - from).dot(d) / d.length_squared().max(1e-9)).clamp(0., 1.);
            let off = at.distance(from + d * t);
            if off < best.0 {
                best = (off, Some(a.z + (b.z - a.z) * t));
            }
        }
        best.1
    }
}
