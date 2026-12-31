//! What a renderer draws of a tile: small vertices in parts of up to 960 buildings, and where each building meets the ground.
use crate::geo::{normal, sub, Point};
use crate::tile::Tile;
use rustc_hash::{FxHashMap, FxHashSet};

/// The most buildings of a part: their heights fit into one block of a shader's values on every phone.
pub const HOUSES: usize = 960;
/// Added to a vertex's number of the building: it stands on the ground, and goes down into it.
pub const FOOT: i16 = 1024;
const NEAR_GROUND: f64 = 0.3;

#[derive(Default)]
pub struct Part {
    /// x, y and z in decimetres, z from the building's lowest point; then its number in this part, and `FOOT`.
    pub vertices: Vec<[i16; 4]>,
    pub indices: Vec<u16>,
    pub houses: Vec<House>,
}
#[repr(C)]
#[derive(Clone, Copy, Default, Debug, PartialEq, bytemuck::Pod, bytemuck::Zeroable)]
pub struct House {
    pub key: u64,
    /// The west, south, east and north end.
    pub ends: [f32; 4],
    pub height: f32,
    /// Outermost points where it meets the ground, in eight directions. It stands on the lowest ground of them.
    pub feet: [[f32; 2]; 8],
    pad: u32,
}
/// A part as it goes from one thread to another, and on to the graphics chip: the bytes of its vertices and indices.
pub struct Packed<'a> {
    pub houses: Vec<House>,
    pub vertices: &'a [u8],
    /// A multiple of four bytes; `count` of them are meant.
    pub indices: &'a [u8],
    pub count: u32,
}
pub fn pack(parts: &[Part]) -> Vec<u8> {
    let mut out = Vec::new();
    for p in parts {
        for n in [p.houses.len(), p.vertices.len(), p.indices.len()] {
            out.extend((n as u32).to_le_bytes());
        }
        out.extend_from_slice(bytemuck::cast_slice(&p.houses));
        out.extend_from_slice(bytemuck::cast_slice(&p.vertices));
        out.extend_from_slice(bytemuck::cast_slice(&p.indices));
        out.resize(out.len().next_multiple_of(4), 0);
    }
    out
}
pub fn unpack(mut bytes: &[u8]) -> Option<Vec<Packed<'_>>> {
    let mut take = |n: usize| {
        let (head, rest) = bytes.split_at_checked(n)?;
        bytes = rest;
        Some(head)
    };
    let mut out = Vec::new();
    while let Some(head) = take(12) {
        let [houses, vertices, count] =
            std::array::from_fn(|k| u32::from_le_bytes(std::array::from_fn(|i| head[4 * k + i])));
        // (copied: bytes from elsewhere need not lie on a whole number)
        let mut list = vec![House::default(); houses as usize];
        bytemuck::cast_slice_mut(&mut list).copy_from_slice(take(houses as usize * size_of::<House>())?);
        let (vertices, indices) = (take(vertices as usize * 8)?, take((count as usize * 2).next_multiple_of(4))?);
        out.push(Packed { houses: list, vertices, indices, count });
    }
    Some(out)
}

/// Whole decimetres, as a vertex has them.
pub fn quantize([x, y, z]: Point, level: f64) -> [i32; 3] {
    [x, y, z - level].map(|v| (v * 10.).round().clamp(-32767., 32767.) as i32)
}
/// The outermost of the points near the ground in eight directions, in a fixed order.
pub fn feet(indices: &[usize], points: &[Point], low: f64) -> [usize; 8] {
    let mut best = [0; 8];
    let mut far = [f64::NEG_INFINITY; 8];
    for &i in indices {
        let [x, y, h] = points[i];
        if h > low + NEAR_GROUND {
            continue;
        }
        for (k, d) in [x, x + y, y, y - x, -x, -x - y, -y, x - y].into_iter().enumerate() {
            if d > far[k] {
                best[k] = i;
                far[k] = d;
            }
        }
    }
    best
}
/// What is known of the closest one it is known of.
pub fn nearest([x, y]: [f64; 2], known: &[([f64; 2], f64)]) -> Option<f64> {
    let distance = |[u, v]: [f64; 2]| (x - u).powi(2) + (y - v).powi(2);
    known.iter().min_by(|a, b| distance(a.0).total_cmp(&distance(b.0))).map(|v| v.1)
}
/// A triangle that is one, for the first time.
pub fn unique<T: Ord + std::hash::Hash, S: std::hash::BuildHasher>(
    mut face: [T; 3],
    seen: &mut std::collections::HashSet<[T; 3], S>,
) -> bool {
    face.sort_unstable();
    face[0] != face[1] && face[1] != face[2] && seen.insert(face)
}
/// The faces of each building.
pub fn groups(owners: &[usize]) -> Vec<Vec<usize>> {
    let mut groups = vec![Vec::new(); owners.iter().max().map_or(0, |x| *x + 1)];
    for (k, &id) in owners.iter().enumerate() {
        groups[id].push(k);
    }
    groups
}

/// Which walls go down a slope. Ledges in the open stay where they are; a floor covered by a wing is no ledge.
fn wall_feet(faces: &[[Point; 3]], level: f64) -> FxHashSet<[i32; 3]> {
    let mut columns = FxHashMap::default();
    let mut flat = Vec::new();
    let mut roofs = Vec::new();
    for &f in faces {
        let n = normal(f);
        if n == [0.; 3] {
            continue;
        }
        let corners = f.map(|p| quantize(p, level));
        for [x, y, z] in corners {
            let r = columns.entry([x, y]).or_insert((z, z));
            r.0 = r.0.min(z);
            r.1 = r.1.max(z);
        }
        if n[2].abs() >= 0.2 {
            flat.push((corners, f));
        }
        if n[2].abs() > 0.01 {
            roofs.push(f);
        }
    }
    let mut feet: FxHashSet<_> =
        columns.into_iter().filter(|(_, (z, t))| t - z >= 25).map(|([x, y], (z, _))| [x, y, z]).collect();
    let mut exposed = FxHashSet::default();
    for (corners, [a, b, c]) in flat {
        if corners.iter().all(|p| feet.contains(p)) {
            let center = std::array::from_fn::<_, 3, _>(|i| 0.3141 * a[i] + 0.3359 * b[i] + 0.35 * c[i]);
            let is_over = |&[a, b, c]: &[Point; 3]| {
                let [x, y, z] = sub(center, c);
                let [ax, ay, az] = sub(a, c);
                let [bx, by, bz] = sub(b, c);
                let d = ax * by - ay * bx;
                let s = (x * by - y * bx) / d;
                let t = (ax * y - ay * x) / d;
                d.abs() >= 1e-12 && s >= 0. && t >= 0. && s + t <= 1. && s * az + t * bz > z + 0.05
            };
            if roofs.iter().any(is_over) {
                continue;
            }
        }
        exposed.extend(corners);
    }
    feet.retain(|p| !exposed.contains(p));
    feet
}

pub fn parts(tile: &Tile) -> Vec<Part> {
    let groups = groups(&tile.owners);
    // The points of each building, once each, in the order of its faces.
    let mut last = vec![usize::MAX; tile.points.len()];
    let members: Vec<Vec<usize>> = groups
        .iter()
        .enumerate()
        .map(|(id, faces)| {
            let points = faces.iter().flat_map(|&f| tile.faces[f]);
            points.filter(|&i| std::mem::replace(&mut last[i], id) != id).collect()
        })
        .collect();
    let middle = |ids: &[usize]| {
        std::array::from_fn(|k| ids.iter().map(|&i| tile.points[i][k]).sum::<f64>() / ids.len().max(1) as f64)
    };
    let known: Vec<_> =
        members.iter().enumerate().filter_map(|(id, ids)| Some((middle(ids), tile.table.ground(id)?))).collect();
    let mut out = Vec::new();
    let mut part = Part::default();
    for (id, (faces, ids)) in groups.iter().zip(&members).enumerate() {
        if faces.is_empty() || ids.len() >= 65536 {
            continue;
        }
        if part.houses.len() >= HOUSES || part.vertices.len() + ids.len() >= 65536 {
            out.push(std::mem::take(&mut part));
        }
        let [mut lo, mut hi] = [[f64::INFINITY; 3], [f64::NEG_INFINITY; 3]];
        for &i in ids {
            for k in 0..3 {
                lo[k] = lo[k].min(tile.points[i][k]);
                hi[k] = hi[k].max(tile.points[i][k]);
            }
        }
        // (a roof on posts, and a part of a house over a passage, start above the ground)
        let ground = tile.table.ground(id).or_else(|| nearest(middle(ids), &known));
        let clearance = tile.table.top(id).zip(ground).map_or(0., |(roof, g)| roof - (hi[2] - lo[2]) - g);
        let level = lo[2] - if clearance > NEAR_GROUND { clearance.min(40.) } else { 0. };
        let walls = if tile.table.kind(id) != 0 || level < lo[2] - 0.01 {
            FxHashSet::default()
        } else {
            let faces: Vec<_> = faces.iter().map(|&i| tile.faces[i].map(|k| tile.points[k])).collect();
            wall_feet(&faces, level)
        };
        let index = part.houses.len() as i16;
        part.houses.push(House {
            key: tile.table.key(id),
            ends: [lo[0], lo[1], hi[0], hi[1]].map(|v| v as f32),
            height: (hi[2] - level) as f32,
            feet: feet(ids, &tile.points, lo[2]).map(|i| [tile.points[i][0] as f32, tile.points[i][1] as f32]),
            pad: 0,
        });
        let mut weld = FxHashMap::default();
        let mut seen = FxHashSet::default();
        for &f in faces {
            let face = tile.faces[f].map(|i| {
                let p = quantize(tile.points[i], level);
                *weld.entry(p).or_insert_with(|| {
                    let foot = if p[2] <= 3 || walls.contains(&p) { FOOT } else { 0 };
                    let [x, y, z] = p.map(|v| v as i16);
                    part.vertices.push([x, y, z, index + foot]);
                    part.vertices.len() - 1
                }) as u16
            });
            if unique(face, &mut seen) {
                part.indices.extend(face);
            }
        }
    }
    out.push(part);
    out.retain(|p| !p.indices.is_empty());
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    type Quad = [Point; 4];
    /// A box without the sides named: bottom, top, west, east, south, north.
    fn block([x0, x1]: [f64; 2], [y0, y1]: [f64; 2], [z0, z1]: [f64; 2], without: &str) -> Vec<Quad> {
        let flat = |z| [[x0, y0, z], [x1, y0, z], [x1, y1, z], [x0, y1, z]];
        let across = |x| [[x, y0, z0], [x, y1, z0], [x, y1, z1], [x, y0, z1]];
        let along = |y| [[x0, y, z0], [x1, y, z0], [x1, y, z1], [x0, y, z1]];
        let sides = [
            ('b', flat(z0)),
            ('t', flat(z1)),
            ('w', across(x0)),
            ('e', across(x1)),
            ('s', along(y0)),
            ('n', along(y1)),
        ];
        sides.into_iter().filter(|(k, _)| !without.contains(*k)).map(|s| s.1).collect()
    }
    fn floor(x: [f64; 2], y: [f64; 2], z: f64) -> Vec<Quad> {
        block(x, y, [z, z], "twesn")
    }
    fn house(quads: &[Vec<Quad>], table: &str) -> Part {
        let points: Vec<Point> = quads.iter().flatten().flatten().copied().collect();
        // (each twice, as in the files: once from either side)
        let faces: Vec<_> = (0..points.len())
            .step_by(4)
            .flat_map(|i| [[i, i + 1, i + 2], [i, i + 2, i + 3], [i, i + 2, i + 1], [i, i + 3, i + 2]])
            .collect();
        let tile = Tile { owners: vec![0; faces.len()], points, faces, table: serde_json::from_str(table).unwrap() };
        let mut parts = parts(&tile);
        assert_eq!(parts.len(), 1);
        parts.remove(0)
    }
    fn on_the_ground(part: &Part) -> Vec<[i16; 3]> {
        let feet = part.vertices.iter().filter(|v| v[3] >= FOOT);
        let mut out: Vec<_> = feet.map(|&[x, y, z, _]| [x, y, z].map(|v| v / 10)).collect();
        out.sort_unstable();
        out
    }

    #[test]
    fn a_box_is_twelve_triangles_that_stand_on_four_corners() {
        let part =
            house(&[block([-5., 5.], [-5., 5.], [400., 408.], "")], r#"{"GELAENDEPUNKT":[352],"DACH_MAX":["360"]}"#);
        assert_eq!((part.vertices.len(), part.indices.len()), (8, 36));
        assert!(part.vertices.iter().all(|v| v[0].abs() == 50 && v[1].abs() == 50 && [0, 80].contains(&v[2])));
        assert!(part.vertices.iter().all(|v| (v[3] == FOOT) == (v[2] == 0)));
        assert_eq!((part.houses[0].height, part.houses[0].ends), (8., [-5., -5., 5., 5.]));
        let corners: FxHashSet<_> = part.houses[0].feet.iter().map(|p| p.map(|v| v as i32)).collect();
        assert_eq!(corners.len(), 4);
    }

    #[test]
    fn walls_go_down_to_the_ground_but_ledges_in_the_open_stay() {
        let ground = vec![[-10, -5, 0], [-10, 5, 0], [0, -5, 0], [0, 5, 0]];
        let tower = block([-10., 0.], [-5., 5.], [0., 20.], "b");
        let wing = block([0., 10.], [-4., 4.], [12., 20.], "w");
        let winged = [tower, wing];
        let mut both = ground.clone();
        both.extend([[0, -4, 12], [0, 4, 12], [10, -4, 12], [10, 4, 12]]);
        both.sort_unstable();
        assert_eq!(on_the_ground(&house(&winged, "{}")), both);
        for kind in ["Flugdach", "Verbindungsbrücke", "Verbindungsbruecke"] {
            assert_eq!(on_the_ground(&house(&winged, &format!(r#"{{"OBJEKTART":["{kind}"]}}"#))), ground);
        }
        // A roof twelve metres above the ground that is known.
        let roof = house(&[block([0., 10.], [-4., 4.], [0., 8.], "")], r#"{"DACH_MAX":[520],"GELAENDEPUNKT":[500]}"#);
        assert_eq!(on_the_ground(&roof), [[0; 3]; 0]);
        assert_eq!(roof.houses[0].height, 20.);
        let yard = [
            block([-10., 10.], [-10., 10.], [0., 20.], "bt"),
            block([-3., 3.], [-3., 3.], [5., 20.], "t"),
            floor([-10., 10.], [3., 10.], 20.),
            floor([-10., 10.], [-10., -3.], 20.),
            floor([-10., -3.], [-3., 3.], 20.),
            floor([3., 10.], [-3., 3.], 20.),
        ];
        assert_eq!(on_the_ground(&house(&yard, "{}")), [[-10, -10, 0], [-10, 10, 0], [10, -10, 0], [10, 10, 0]]);
        let bay = [
            block([-10., 0.], [-5., 5.], [0., 10.], "bt"),
            block([-10., 5.], [-5., 5.], [10., 20.], "b"),
            floor([0., 5.], [-5., 5.], 10.),
        ];
        assert_eq!(on_the_ground(&house(&bay, "{}")), ground);
        let eaves = [block([-10., 0.], [-5., 5.], [0., 8.], "bt"), block([-11., 1.], [-6., 6.], [8., 8.3], "")];
        assert_eq!(on_the_ground(&house(&eaves, "{}")), ground);
    }

    #[test]
    fn a_part_has_no_more_houses_than_a_shader_can_hold() {
        let n = HOUSES + 1;
        let quads: Vec<_> = (0..n).map(|k| block([k as f64, k as f64 + 0.5], [0., 1.], [0., 3.], "")).collect();
        let points: Vec<Point> = quads.iter().flatten().flatten().copied().collect();
        let faces = (0..points.len()).step_by(4).map(|i| [i, i + 1, i + 2]).collect();
        let tile = Tile { points, faces, owners: (0..n * 6).map(|f| f / 6).collect(), ..Tile::default() };
        let parts = parts(&tile);
        assert_eq!(parts.iter().map(|p| p.houses.len()).collect::<Vec<_>>(), [HOUSES, 1]);
        let bytes = pack(&parts);
        let back = unpack(&bytes).unwrap();
        assert!(back.len() == 2 && back[0].houses == parts[0].houses);
        assert_eq!(back[1].vertices, bytemuck::cast_slice::<_, u8>(&parts[1].vertices));
        assert_eq!((back[1].count, back[1].indices.len()), (18, 36));
        assert!(unpack(&bytes[..bytes.len() - 1]).is_none());
    }
}
