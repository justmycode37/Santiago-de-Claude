//! The Draco decoder belongs to the host. From its arrays onwards the glTF
//! transform, projection, ownership and triangle grouping are common. The
//! two output formats correspond to what the renderers cache on the device.
use super::{Reader, Writer};
use kante_house::geo::{normal, sub, Frame, Point, A, CIRCUMFERENCE};
use kante_house::mesh::{feet, groups, nearest, quantize, unique};
use kante_house::tile::{key, kind};
use std::collections::{HashMap, HashSet};
use std::f64::consts::PI;

const FOOT: f64 = 0.3;
type Triangle = [usize; 3];

#[derive(Default)]
struct Tile {
    points: Vec<Point>,
    faces: Vec<Triangle>,
    owners: Vec<usize>,
}
const METAL: usize = 0;
const MERCATOR: usize = 2;

// Header: layout, lon/lat, RTC, primitive count. Per primitive: matrix,
// position count, index count, owner count, then f32 xyz, u32 indices and
// optional batch ids (per-corner i32).
pub(super) fn tile(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let layout = input.count(MERCATOR).filter(|&l| l == METAL || l == MERCATOR)?;
    let frame = Frame::new(input.doubles()?);
    let rtc = input.doubles::<3>()?;
    let mut tile = Tile::default();
    for _ in 0..input.count(4096)? {
        let m = input.doubles::<16>()?;
        let n = input.count(10_000_000)?;
        let count = input.count(10_000_000)?;
        let ids = input.count(10_000_000)?;
        if count % 3 != 0
            || tile.points.len() + n > 10_000_000
            || tile.faces.len() * 3 + count > 10_000_000
            || ids != 0 && ids != count
        {
            return None;
        }
        let mut positions = Reader(input.take(n * 12)?);
        let mut indices = Reader(input.take(count * 4)?);
        let mut batches = Reader(input.take(ids * 4)?);
        let base = tile.points.len();
        let mut min = [f64::INFINITY; 3];
        if layout == MERCATOR {
            let mut scan = Reader(positions.0);
            for _ in 0..n {
                for v in &mut min {
                    *v = v.min(scan.f32()? as f64);
                }
            }
        }
        let mut weld = HashMap::new();
        let mut remap = Vec::with_capacity(n);
        for _ in 0..n {
            let p = [positions.f32()? as f64, positions.f32()? as f64, positions.f32()? as f64];
            if layout == MERCATOR {
                let key = sub(p, min).map(|v| (v * 1000.).round() as i64);
                let id = *weld.entry(key).or_insert(tile.points.len());
                remap.push(id);
                if id < tile.points.len() {
                    continue;
                }
            }
            let row = |i: usize| m[i] * p[0] + m[i + 4] * p[1] + m[i + 8] * p[2] + m[i + 12];
            let ecef = [rtc[0] + row(0), rtc[1] - row(2), rtc[2] + row(1)];
            let point = if layout == MERCATOR { frame.mercator(ecef) } else { frame.local(ecef) };
            if point.iter().any(|v| !v.is_finite() || layout != MERCATOR && v.abs() >= 100_000.) {
                return None;
            }
            tile.points.push(point);
        }
        let mut seen = HashSet::new();
        for _ in 0..count / 3 {
            let mut face = [0; 3];
            for v in &mut face {
                let k = indices.u32()? as usize;
                if k >= n {
                    return None;
                }
                *v = if layout == MERCATOR { remap[k] } else { base + k };
            }
            if layout == MERCATOR {
                if !unique(face, &mut seen) {
                    continue;
                }
            } else {
                let owner = if ids == 0 {
                    0
                } else {
                    let batch = batches.count(65535)?;
                    batches.take(8)?;
                    batch
                };
                tile.owners.push(owner);
            }
            tile.faces.push(face);
        }
    }
    if layout == METAL {
        tile.metal(input, out)
    } else {
        tile.connected(out)
    }
}
#[derive(serde::Deserialize)]
struct MetalTable {
    ground: Vec<Option<f64>>,
    top: Vec<Option<f64>>,
    kind: Vec<Option<String>>,
    name: Vec<Option<String>>,
}

impl Tile {
    fn metal(self, input: &mut Reader, out: &mut Writer) -> Option<()> {
        let table: MetalTable = serde_json::from_slice(input.take(input.0.len())?).ok()?;
        let groups: Vec<_> =
            groups(&self.owners).into_iter().enumerate().filter(|(_, tris)| !tris.is_empty()).collect();
        // Metal takes the first measured corner as its ground sample. This
        // also keeps the original tie order for sparse owner identifiers.
        let center = |tris: &[usize]| {
            let [x, y, _] = self.points[self.faces[tris[0]][0]];
            [x, y]
        };
        let ground = |id: usize| table.ground.get(id).copied().flatten();
        let known: Vec<_> = groups.iter().filter_map(|(id, tris)| Some((center(tris), ground(*id)?))).collect();
        let lowest = self.faces.iter().flatten().map(|&i| self.points[i][2]).fold(f64::INFINITY, f64::min);
        let level = (lowest.max(-100.) - 12.).floor();
        out.u32(self.points.len() as u32);
        out.u32(self.faces.len() as u32);
        out.u32(groups.len() as u32);
        out.f64(level);
        // Apple SIMD3 has the stride of a four-vector.
        for &p in &self.points {
            for v in p {
                out.f64(v);
            }
            out.f64(0.);
        }
        for &p in &self.points {
            for v in quantize(p, level) {
                out.i32(v);
            }
            out.i32(0);
        }
        for i in self.faces.iter().flatten() {
            out.u32(*i as u32);
        }
        let mut at = 0;
        out.u32(at);
        for (_, group) in &groups {
            at += group.len() as u32;
            out.u32(at);
        }
        for (id, tris) in &groups {
            let flags = kind(table.kind.get(*id).and_then(Option::as_deref));
            let key = table.name.get(*id).and_then(Option::as_deref).map_or(0, key);
            out.u32(flags);
            out.0.extend(key.to_le_bytes());
            out.f64(table.top.get(*id).copied().flatten().unwrap_or(f64::NAN));
            out.f64(ground(*id).or_else(|| nearest(center(tris), &known)).unwrap_or(f64::NAN));
        }
        for (_, tris) in groups {
            for i in tris {
                out.u32(i as u32);
            }
        }
        Some(())
    }
    fn connected(self, out: &mut Writer) -> Option<()> {
        fn root(mut i: usize, parent: &mut [usize]) -> usize {
            while parent[i] != i {
                parent[i] = parent[parent[i]];
                i = parent[i];
            }
            i
        }
        let n = self.points.len();
        let mut parent: Vec<_> = (0..n).collect();
        for &[a, b, c] in &self.faces {
            let r = root(a, &mut parent);
            for i in [b, c] {
                let j = root(i, &mut parent);
                parent[j] = r;
            }
        }
        let mut labels = HashMap::new();
        let mut members = Vec::<Vec<usize>>::new();
        let mut pieces = Vec::with_capacity(n);
        for i in 0..n {
            let id = *labels.entry(root(i, &mut parent)).or_insert_with(|| {
                members.push(Vec::new());
                members.len() - 1
            });
            pieces.push(id);
            members[id].push(i);
        }
        out.u32(n as u32);
        out.u32((self.faces.len() * 3) as u32);
        out.u32(members.len() as u32);
        for k in 0..3 {
            for p in &self.points {
                out.f64(p[k]);
            }
        }
        for i in self.faces.into_iter().flatten() {
            out.u32(i as u32);
        }
        for id in pieces {
            out.u32(id as u32);
        }
        for list in members {
            let low = list.iter().map(|&i| self.points[i][2]).fold(f64::INFINITY, f64::min);
            out.f64(low);
            let mut ids = Vec::with_capacity(8);
            for i in feet(&list, &self.points, low) {
                if !ids.contains(&i) {
                    ids.push(i);
                }
            }
            out.u32(ids.len() as u32);
            for i in ids {
                out.u32(i as u32);
            }
        }
        Some(())
    }
}

// Grounded non-indexed triangles with per-face shading for the GLES viewer.
pub(super) fn vertices(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let n = input.count(10_000_000)?;
    let count = input.count(10_000_000)?;
    let pieces = input.count(n)?;
    let [oy, sink] = input.doubles()?;
    let mut array = |n: usize| (0..n).map(|_| input.finite()).collect::<Option<Vec<_>>>();
    let x = array(n)?;
    let y = array(n)?;
    let h = array(n)?;
    let min = array(pieces)?;
    let offset = array(pieces)?;
    let ids: Vec<_> = (0..n).map(|_| input.count(pieces).filter(|&i| i < pieces)).collect::<Option<_>>()?;
    let stretch: Vec<_> = y.iter().map(|v| (PI * (1. - 2. * (oy - v / CIRCUMFERENCE))).cosh()).collect();
    if count % 3 != 0 || input.0.len() != count * 4 {
        return None;
    }
    for _ in 0..count / 3 {
        let mut tri = [0; 3];
        for i in &mut tri {
            *i = input.count(n).filter(|&i| i < n)?;
        }
        let points = tri.map(|i| [x[i], y[i], (h[i] + offset[ids[i]]) * stretch[i]]);
        let [nx, ny, nz] = normal(points);
        let roof = nz.abs() > 0.5;
        let light =
            (-0.45 * nx + 0.55 * ny + 0.7 * nz) / (0.45_f64.powi(2) + 0.55_f64.powi(2) + 0.7_f64.powi(2)).sqrt();
        let shade = if roof { 0.70 + 0.38 * (light * nz.signum()).max(0.) } else { 0.62 + 0.38 * light.abs() };
        for (i, [x, y, z]) in tri.into_iter().zip(points) {
            let id = ids[i];
            let bottom = (min[id] + offset[id] - sink) * stretch[i];
            let top = z - if h[i] - min[id] <= FOOT { sink * stretch[i] } else { 0. };
            for v in [x, y, bottom, top - bottom, shade] {
                out.f32(v as f32);
            }
        }
    }
    Some(())
}

// A circular search, its bounding square (prefetch), or an ordered convex
// frustum. The result carries dataset indices, never URLs or credentials.
pub(super) fn cells(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let mode = input.count(3)?;
    let n = input.count(64)?;
    let [lon, lat, radius] = input.doubles()?;
    let count = input.count(256)?;
    let corners: Vec<[f64; 2]> = (0..count).map(|_| input.doubles()).collect::<Option<_>>()?;
    let mut hits = Vec::new();
    for dataset in 0..n {
        let [w, s, dx, dy] = input.doubles()?;
        let size = input.count(65536)?;
        if size == 0 || dx <= 0. || dy <= 0. {
            continue;
        }
        let last = size as f64 - 1.;
        let mut add = |x: usize, y: usize, d: f64| {
            if hits.len() >= 4_194_304 {
                return None;
            }
            hits.push((dataset, x, y, d));
            Some(())
        };
        if mode == 3 {
            if count < 3 {
                continue;
            }
            let p: Vec<_> = corners.iter().map(|[x, y]| [(x - w) * (1. / dx), (y - s) * (1. / dy)]).collect();
            let lo = p.iter().map(|v| v[1]).fold(f64::INFINITY, f64::min);
            let hi = p.iter().map(|v| v[1]).fold(f64::NEG_INFINITY, f64::max);
            if hi <= 0. || lo >= size as f64 {
                continue;
            }
            for y in lo.max(0.) as usize..=hi.min(last) as usize {
                let y0 = y as f64;
                let mut left = f64::INFINITY;
                let mut right = f64::NEG_INFINITY;
                let mut touch = |x: f64| {
                    left = left.min(x);
                    right = right.max(x);
                };
                for (a, b) in p.iter().zip(p.iter().cycle().skip(1)) {
                    if a[1] >= y0 && a[1] <= y0 + 1. {
                        touch(a[0]);
                    }
                    for edge in [y0, y0 + 1.] {
                        if (a[1] - edge) * (b[1] - edge) < 0. {
                            touch(a[0] + (b[0] - a[0]) * (edge - a[1]) / (b[1] - a[1]));
                        }
                    }
                }
                if right < 0. || left >= size as f64 || left > right {
                    continue;
                }
                for x in left.max(0.) as usize..=right.min(last) as usize {
                    add(x, y, 0.)?;
                }
            }
            continue;
        }
        let ky = A * PI / 180.;
        let kx = ky * lat.to_radians().cos();
        if kx <= 0. || radius < 0. {
            continue;
        }
        let (east, north) = (radius / kx, radius / ky);
        if lon + east < w
            || lat + north < s
            || lon - east >= w + dx * size as f64
            || lat - north >= s + dy * size as f64
        {
            continue;
        }
        let x0 = ((lon - east - w) / dx).floor().max(0.) as usize;
        let x1 = ((lon + east - w) / dx).floor().min(last) as usize;
        let y0 = ((lat - north - s) / dy).floor().max(0.) as usize;
        let y1 = ((lat + north - s) / dy).floor().min(last) as usize;
        for x in x0..=x1 {
            for y in y0..=y1 {
                let ax = w + x as f64 * dx;
                let ay = s + y as f64 * dy;
                let d =
                    ((ax - lon).max(0.).max(lon - (ax + dx)) * kx).hypot((ay - lat).max(0.).max(lat - (ay + dy)) * ky);
                if mode == 2 || d <= radius {
                    add(x, y, d)?;
                }
            }
        }
    }
    if mode == 1 {
        hits.sort_by(|a, b| a.3.total_cmp(&b.3));
    }
    out.u32(hits.len() as u32);
    for (dataset, x, y, _) in hits {
        out.u32(dataset as u32);
        out.u32(x as u32);
        out.u32(y as u32);
    }
    Some(())
}
