//! On the app's own files, on land made up for them, with what the iPhone's tests knew of its renderer.
use super::*;
use crate::bridge::tests::data;
use crate::mercator;
use crate::tunnel::mouth::Mouth;
use crate::tunnel::{File, Index};
use glam::Vec2;
use rustc_hash::{FxHashMap, FxHashSet};
use std::sync::LazyLock;

static TUNNELS: LazyLock<Index> = LazyLock::new(|| Index::new(File::read(&data("tunnels.bin")).unwrap()));
static SHORES: LazyLock<Shores> = LazyLock::new(|| {
    let mut all = Shores::default();
    all.read(&data("shores.bin"), false).unwrap();
    all.read(&data("walls.bin"), true).unwrap();
    all
});

fn square(p: DVec2) -> [u32; 3] {
    let at = mercator(p) * f64::from(1 << LEVEL);
    [LEVEL, at.x as u32, at.y as u32]
}
/// - `land`: metres above the sea at metres round the square's middle
fn ask(square: [u32; 3], land: impl Fn(DVec2) -> f64) -> Ask {
    let f = Frame::of(square);
    let room = 0.5 / f.metre * 0.5_f64.powi(LEVEL as i32) + ROOM;
    let heights = |m: DVec2| {
        let v = (m - f.at) / f.metre;
        land(DVec2::new(v.x, -v.y))
    };
    Ask {
        lowered: vec![],
        square,
        tunnels: TUNNELS.round(f.at, room),
        shores: SHORES.round(f.at, room),
        land: Heights::new(square, 4096. * 1024., heights),
    }
}
/// The triangles of some layers, by the metres they lie over.
struct Above {
    cells: FxHashMap<[i32; 2], Vec<[Vec3; 3]>>,
}
impl Above {
    fn new(d: &Dug, layers: &[Layer]) -> Self {
        let mut cells: FxHashMap<_, Vec<_>> = FxHashMap::default();
        let place = |i: &u32| {
            let [x, y, z] = d.vertices[*i as usize].at.map(|v| f64::from(v) * d.step);
            DVec3::new(x, y, z + d.base).as_vec3()
        };
        for run in layers.iter().map(|l| d.runs[*l as usize].clone()) {
            for t in d.indices[run.start as usize..run.end as usize].chunks(3) {
                let t: [Vec3; 3] = std::array::from_fn(|i| place(&t[i]));
                let low = t[0].min(t[1]).min(t[2]).floor().as_ivec3();
                let high = t[0].max(t[1]).max(t[2]).floor().as_ivec3();
                for y in low.y..=high.y {
                    (low.x..=high.x).for_each(|x| cells.entry([x, y]).or_default().push(t));
                }
            }
        }
        Self { cells }
    }
    /// How high everything over or under a place is.
    fn at(&self, p: Vec2) -> Vec<f32> {
        let near = self.cells.get(&p.floor().as_ivec2().to_array()).into_iter().flatten();
        let on = |[a, b, c]: &[Vec3; 3]| {
            let cross = |a: Vec2, b: Vec2| a.x * b.y - a.y * b.x;
            let [u, v, w] = [b.xy() - a.xy(), c.xy() - a.xy(), p - a.xy()];
            let all = cross(u, v);
            let (s, t) = (cross(w, v) / all, cross(u, w) / all);
            let is_in = all.abs() > 1e-7 && s > -1e-3 && t > -1e-3 && s + t < 1.001;
            is_in.then(|| a.z + (b.z - a.z) * s + (c.z - a.z) * t)
        };
        near.filter_map(on).collect()
    }
}
const ALL: [Layer; 3] = [Layer::Solid, Layer::Laid, Layer::Small];

/// Every so many squares of the country that have a front.
fn some(step: usize) -> Vec<[u32; 3]> {
    let all: FxHashSet<_> = TUNNELS.file.fronts.iter().map(|f| square(f.place())).collect();
    let mut all: Vec<_> = all.into_iter().collect();
    all.sort_unstable();
    all.into_iter().step_by(step).collect()
}

/// The country's land is unknown here: it lies some metres over the lowest floor and is full of humps.
fn humps(square: [u32; 3]) -> Ask {
    let f = Frame::of(square);
    let near = TUNNELS.round(f.at, 300.).file.fronts;
    let sea = near.iter().map(|f| f.sea).fold(f64::INFINITY, f64::min);
    ask(square, |p| sea + 4. + 5. * (p.x / 23.).sin() * (p.y / 31.).cos())
}

#[test]
fn nothing_is_open_from_above() {
    let (mut asked, mut fronts, mut triangles) = (0, 0, 0);
    for square in some(90) {
        let ask = humps(square);
        let made = Dug::new(&ask);
        let d = Dug::unpack(&made.pack()).unwrap();
        assert!(d.vertices == made.vertices && d.indices == made.indices && d.runs == made.runs && !d.is_empty());
        fronts += ask.tunnels.file.fronts.len();
        triangles += (d.runs[0].len() + d.runs[2].len()) / 3;
        let above = Above::new(&d, &ALL);
        for (i, t) in d.holes.iter().flat_map(|h| h.chunks(3)).enumerate() {
            let [a, b, c] = std::array::from_fn(|i| Vec2::from(t[i]));
            for k in 0..40_u32 {
                let (s, t) = ((k * 7 + i as u32) % 40, (k * 11 + 3) % 40);
                let (s, t) = (s as f32 / 40., t as f32 / 40.);
                let (s, t) = if s + t > 1. { (1. - s, 1. - t) } else { (s, t) };
                let p = a + (b - a) * s + (c - a) * t;
                // (at the edge the wall may be the next square's)
                if p.abs().max_element() > 180. {
                    continue;
                }
                asked += 1;
                assert!(!above.at(p).is_empty(), "{square:?}: {p} is open");
            }
        }
    }
    // (as light as the iPhone's: `theyAreLight`)
    assert!(asked > 100_000 && fronts > 100 && triangles / fronts < 260, "{asked} {fronts} {triangles}");
}

/// Whatever the map's land says there: before a front the way in is free, and behind it there is earth up to its top.
#[test]
fn the_land_goes_by_the_front() {
    let mut fronts = 0;
    for square in some(60) {
        let ask = humps(square);
        let file = &ask.tunnels.file;
        let d = Dug::new(&ask);
        let (land, frame) = (Above::new(&d, &[Layer::Laid]), Frame::of(square));
        for f in &file.fronts {
            let (at, scale) = (frame.metres(f.place()), Frame::new(f.place()).metre / frame.metre);
            // (another one may stand or go in right beside it, and has its say, too)
            let is_alone = file.fronts.iter().all(|o| {
                let away = frame.metres(o.place()).distance(at);
                away == 0. || away > 50.
            });
            let mouths = Mouth::all(file, f);
            let quays = &ask.shores.walls;
            if at.abs().max_element() > 180. || !is_alone || !quays.is_empty() || !file.roofs.is_empty() {
                continue;
            }
            fronts += 1;
            let height = |p: DVec2| {
                let all = land.at((at + p * scale).as_vec2());
                all.into_iter().map(f64::from).reduce(f64::max).map(|z| z - f.sea)
            };
            for m in &mouths {
                let out = m.hole.before.xy() - m.line[0].xy();
                let out = if out.length() > 1. { out.normalize() } else { -m.way };
                for (s, v) in [(0.5, 0.), (0.5, 0.7), (1.5, -0.7), (2., 0.)] {
                    let p = m.line[0].xy() + out * s + f.right * (m.half * v);
                    let floor = m.line[0].z + m.slope() * s;
                    let z = height(p).unwrap();
                    assert!((z - floor).abs() < 0.35, "{:?}: {z} at {s}, {v} before {m:?}", f.place(), m = m.hole);
                }
            }
            if !mouths[0].is_free() {
                let p = f.right * ((f.ends[1] - f.ends[0]) / 2.).clamp(-1., 1.) + f.inward() * 1.4;
                let z = height(p).unwrap();
                assert!(z > f.top - 0.7 && z < f.top + 1.5, "{:?}: {z} behind {}", f.place(), f.top);
            }
        }
    }
    assert!(fronts > 20, "{fronts}");
}

/// A quay of the Limmat in Zürich: the water lies at its foot, the street on its head.
#[test]
fn a_quay_is_a_wall() {
    let square = square(DVec2::new(8.5432, 47.37));
    let d = Dug::new(&ask(square, |_| 407.5));
    let (land, walls) = (Above::new(&d, &[Layer::Laid]), Above::new(&d, &[Layer::Solid]));
    let frame = Frame::of(square);
    let (mut asked, mut fit) = (0, 0);
    for w in SHORES.round(frame.at, 250.).walls.iter().filter(|w| !w.is_dry) {
        for q in w.points.windows(2) {
            let [a, b] = [q[0], q[1]].map(|p| frame.metres(crate::degrees(p.at())));
            let (p, side) = ((a + b) / 2., crate::right((b - a).normalize_or_zero()));
            let mean = |f: fn(&crate::shore::Point) -> f32| f64::from(f(&q[0]) + f(&q[1])) / 2.;
            let (foot, head) = (mean(|p| p.level), mean(|p| p.level + p.high));
            // (where it is about as high as the made up land)
            if a.distance(b) < 3. || p.abs().max_element() > 180. || !(407.0..409.).contains(&head) {
                continue;
            }
            let at = |of: &Above, by: f64| of.at((p + side * by).as_vec2()).into_iter().reduce(f32::max);
            let [water, street, top] = [at(&land, -1.), at(&land, 0.8), at(&walls, 0.2)].map(|z| z.map(f64::from));
            let is = |z: Option<f64>, told: f64, by: f64| z.is_some_and(|z| (z - told).abs() < by);
            let fits = is(water, foot, 0.1) && is(street, head, 0.3) && is(top, head, 0.1);
            fit += usize::from(fits);
            asked += 1;
        }
    }
    assert!(asked > 7 && fit == asked, "{fit} of {asked}");
}

/// Under a landmark the land goes down as far as that needs, up to the edge, and beside it is as it was.
#[test]
fn a_landmark_lowers_the_land() {
    let at = DVec2::new(8.54884, 47.36673);
    let (square, frame) = (square(at), Frame::of(square(at)));
    let middle = frame.metres(at);
    let ring =
        [[-15., -8.], [15., -8.], [15., 8.], [0., 2.], [-15., 8.]].map(|p| frame.degrees(middle + DVec2::from(p)));
    let mut ask = ask(square, |_| 415.);
    (ask.tunnels, ask.shores, ask.lowered) = (Default::default(), Default::default(), vec![(409.6, ring.to_vec())]);
    let land = Above::new(&Dug::new(&ask), &[Layer::Laid]);
    let z = |x: f64, y: f64| land.at((middle + DVec2::new(x, y)).as_vec2());
    for p in [(0., 0.), (-14.9, -7.9), (14.9, 7.5), (0., 1.8), (7., -7.8)] {
        assert!(
            z(p.0, p.1).iter().all(|z| (z - 409.6).abs() < 0.1) && !z(p.0, p.1).is_empty(),
            "{p:?}: {:?}",
            z(p.0, p.1)
        );
    }
    assert!([(18.5, 0.), (0., -11.5)].iter().all(|p| z(p.0, p.1).iter().all(|z| (z - 415.).abs() < 0.1)));
}
