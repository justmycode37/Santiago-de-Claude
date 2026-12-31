//! On the app's own files, with what the iPhone's tests knew of its renderer.
use super::mesh::BODY;
use super::*;
use crate::{mercator, Goes};
use glam::IVec2;
use rustc_hash::FxHashMap;
use std::sync::LazyLock;

pub fn data(name: &str) -> Vec<u8> {
    let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../apps/ios/Santiago/Resources/Data/Map/");
    std::fs::read(format!("{dir}{name}")).unwrap()
}
static ALL: LazyLock<Index> = LazyLock::new(|| Index::new(File::read(&data("bridges.bin")).unwrap()));

fn mesh(square: Square, is_long: bool, land: &dyn Fn(DVec2) -> Option<f64>) -> Mesh {
    let index = ALL.round(square, 300.).unwrap();
    let ends = FxHashMap::default();
    let ask = Ask {
        square,
        is_long,
        whole: true,
        swaps: FxHashSet::default(),
        without: FxHashSet::default(),
        ends: &ends,
        tunnels: None,
        rough: 0.,
        mouths: vec![],
        land,
    };
    Mesh::new(&index, &ask)
}

#[test]
fn the_tracks_at_zug_stay_up() {
    for y in [47.17277, 47.17281, 47.17287] {
        let s = ALL.on(Ways::RAILS, DVec2::new(8.51282, y), DVec2::new(0.956, 0.292), 1.5).unwrap();
        assert!((s.height - 424.3).abs() < 0.6 && ALL.file.pieces[s.piece].structure == file::Structure::Dam);
    }
}

/// A train goes straight over the road in Zug, and one on the road stays below; the rails there come down to the land softly.
#[test]
fn one_is_on_the_deck_one_runs_on() {
    let p = DVec2::new(8.51651, 47.17995);
    let along = DVec2::new(0.24, 0.97);
    let s = ALL.carries(Goes::Rail.over(), p, along).unwrap();
    assert!((ALL.height(&s, p, &|_| Some(417.6)) - 424.5).abs() < 0.4);
    assert!(ALL.carries(Goes::Road.over(), p, DVec2::new(along.y, -along.x)).is_none());
    let p = DVec2::new(8.510896, 47.172802);
    let s = ALL.on(Ways::RAILS, p, DVec2::new(1., -0.1), 1.5).unwrap();
    let land = |p: DVec2| Some(if p.x < 8.510875 { 423. } else { 420.5 });
    assert!((ALL.height(&s, p, &land) - 423.).abs() < 0.3);
}

#[test]
fn a_mesh_survives_the_way_between_threads() {
    let (square, _) = ALL.cells.iter().next().unwrap();
    let m = [true, false].map(|l| mesh(*square, l, &|_| Some(500.))).into_iter().find(|m| !m.is_empty()).unwrap();
    let back = Mesh::unpack(&m.pack()).unwrap();
    assert!(back.vertices == m.vertices && back.indices == m.indices && back.runs == m.runs && back.step == m.step);
}

/// Drawn block by block it is the same: no triangle is missing, and each is in the box of its block.
#[test]
fn blocks_are_all_of_a_mesh() {
    let m = mesh([8579, 5736], false, &|_| Some(400.));
    assert!(m.blocks.len() == m.runs.len() && m.blocks[0].len() > 8, "{}", m.blocks[0].len());
    for (run, blocks) in m.runs.iter().zip(&m.blocks) {
        for (layer, part) in run.iter().take(2).enumerate() {
            let mut parts: Vec<_> = blocks.iter().map(|b| b.parts[layer].clone()).filter(|p| !p.is_empty()).collect();
            parts.sort_by_key(|p| p.start);
            assert!(parts.windows(2).all(|w| w[0].end == w[1].start));
            assert_eq!(parts.iter().map(|p| p.len()).sum::<usize>(), part.len());
            for b in blocks {
                for i in &m.indices[b.parts[layer].start as usize..b.parts[layer].end as usize] {
                    let p = m.vertices[*i as usize].at.map(|v| v as f32 * m.step as f32);
                    let p = glam::Vec3::from(p) + glam::Vec3::Z * m.base as f32;
                    assert!((p - p.clamp(b.low, b.high)).length() < 0.1);
                }
            }
        }
    }
}

/// In all of Switzerland no joint takes away what lies under the middle of a deck: every half metre of the first and last 40 m of
/// each deck of a road that is joined there, and of a slip road all along its lane beside the carriageway. It is so but at the same
/// few crossings of many roads as on the iPhone.
#[test]
fn no_joint_leaves_a_hole() {
    // (and at the last of these for 15 cm)
    const BARE: [u32; 9] =
        [0x992c74aa, 0x9f3378b1, 0xae254010, 0x127d33fd, 0x4d684a2a, 0x353db4bb, 0xad2a9e98, 0x7db25125, 0x625566d];
    // (Mercator's square in some 1.5 m: what lies in a triangle stays in it)
    const UNIT: f64 = 4e7 / 1.5;
    struct Asked {
        at: DVec2,
        z: f64,
        id: u32,
        is_end: bool,
    }
    let mut asked: Vec<Asked> = vec![];
    for (n, p) in ALL.file.pieces.iter().enumerate().filter(|(_, p)| p.way.is_road()) {
        let led = ALL.led.get(&n);
        let points = led.map_or_else(|| ALL.file.points[p.points.clone()].to_vec(), |l| l.points.clone());
        let far = if led.is_none() { 40. } else { 160. };
        for e in (0..2).filter(|e| p.goes_on[*e]) {
            let line: Vec<DVec3> = points.iter().map(|q| place(*q).extend(f64::from(q.z) / 100.)).collect();
            let line: Vec<DVec3> = if e == 0 { line } else { line.into_iter().rev().collect() };
            let mut run = 0.;
            let mut put = |q: DVec3, is_end| {
                asked.push(Asked { at: mercator(q.xy()) * UNIT, z: q.z, id: p.id, is_end });
            };
            for (k, a) in line.iter().enumerate() {
                if run >= far {
                    break;
                }
                if k > 0 {
                    let l = line[k - 1];
                    let long = Frame::new(l.xy()).metres(a.xy()).length();
                    let mut s = 0.5;
                    while s < long && s <= long.min(far - run).max(0.5) {
                        put(l.lerp(*a, s / long), false);
                        s += 0.5;
                    }
                    run += long;
                }
                if run < far {
                    put(*a, k == 0 || k + 1 == line.len());
                }
            }
        }
    }
    let square = |p: DVec2| (p / 4.).floor().as_ivec2();
    let mut boxes: FxHashMap<IVec2, Vec<usize>> = FxHashMap::default();
    asked.iter().enumerate().for_each(|(n, a)| boxes.entry(square(a.at)).or_default().push(n));
    let squares: Vec<Square> = ALL.cells.keys().copied().collect();
    let look = |squares: &[Square]| {
        let mut found = vec![];
        for s in squares {
            let low = ALL.cells[s].low - 6.;
            for is_long in [true, false] {
                let m = mesh(*s, is_long, &|_| Some(low));
                let frame = Frame::of([LEVEL, s[0], s[1]]);
                let at = |v: &Vertex| {
                    let p = DVec2::new(f64::from(v.at[0]), f64::from(v.at[1])) * f64::from(m.step);
                    (frame.mercator(p) * UNIT).extend(f64::from(m.base) + f64::from(v.at[2]) * f64::from(m.step))
                };
                let solid = m
                    .runs
                    .iter()
                    .take(1)
                    .flat_map(|r| m.indices[r[0].start as usize..r[0].end as usize].chunks_exact(3));
                for t in solid {
                    let v = [0, 1, 2].map(|k| &m.vertices[t[k] as usize]);
                    if v.iter().any(|v| v.normal[2] <= 60) || v[0].tone >= BODY {
                        continue;
                    }
                    let [a, b, c] = v.map(at);
                    let (u, w) = (b - a, c - a);
                    let d = u.x * w.y - u.y * w.x;
                    if d.abs() <= 1e-9 {
                        continue;
                    }
                    let (low, high) = (square(a.min(b).min(c).xy()), square(a.max(b).max(c).xy()));
                    for n in (low.y..=high.y)
                        .flat_map(|y| (low.x..=high.x).map(move |x| IVec2::new(x, y)))
                        .filter_map(|c| boxes.get(&c))
                        .flatten()
                    {
                        let q = asked[*n].at - a.xy();
                        let (s, r) = ((q.x * w.y - q.y * w.x) / d, (u.x * q.y - u.y * q.x) / d);
                        if s > -0.01 && r > -0.01 && s + r < 1.01 && (a.z + u.z * s + w.z * r - asked[*n].z).abs() < 1.5
                        {
                            found.push(*n);
                        }
                    }
                }
            }
        }
        found
    };
    let mut covered = vec![false; asked.len()];
    std::thread::scope(|s| {
        let all: Vec<_> = squares.chunks(squares.len().div_ceil(4)).map(|c| s.spawn(move || look(c))).collect();
        all.into_iter().flat_map(|t| t.join().unwrap()).for_each(|n| covered[n] = true);
    });
    let (mut holes, mut tip): (FxHashMap<u32, usize>, usize) = (FxHashMap::default(), 0);
    for (a, covered) in asked.iter().zip(covered) {
        // (a line that ends past the other edge of the road it comes to, by 2 m at the most, stands out no more: that is no hole)
        tip = if covered {
            0
        } else if a.is_end {
            1
        } else if tip > 0 {
            tip + 1
        } else {
            0
        };
        if !covered && (tip == 0 || tip > 5) {
            *holes.entry(a.id).or_default() += if tip == 6 { 6 } else { 1 };
        }
    }
    let mut bad: Vec<_> = holes.iter().filter(|(id, n)| !BARE.contains(id) || **n > 3).collect();
    bad.sort_by_key(|b| std::cmp::Reverse(*b.1));
    assert!(
        asked.len() > 100_000 && bad.is_empty(),
        "{} of {}: {:x?}",
        bad.len(),
        asked.len(),
        &bad[..bad.len().min(20)]
    );
}
