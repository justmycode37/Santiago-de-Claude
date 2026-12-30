//! The Draco decoder belongs to the host. From its arrays onwards the glTF
//! transform, projection, ownership and triangle grouping are common. The
//! three output formats correspond to what the renderers cache on the device.
use super::{Reader, Writer};
use std::collections::{HashMap, HashSet};
use std::f64::consts::PI;

const A: f64 = 6_378_137.;
const F: f64 = 1. / 298.257223563;
const E2: f64 = F * (2. - F);
const CIRCUMFERENCE: f64 = 40_075_016.685_578_5;
const FOOT: f64 = 0.3;
type Point = [f64; 3];
type Triangle = [usize; 3];

struct Frame {
    origin: Point,
    axes: [Point; 3],
    world: [f64; 2],
}
impl Frame {
    fn new([lon, lat]: [f64; 2]) -> Self {
        let (sl, cl) = lon.to_radians().sin_cos();
        let (s, c) = lat.to_radians().sin_cos();
        let w = 1. - E2 * s * s;
        let n = A / w.sqrt();
        let k = w * w.sqrt() / (1. - E2);
        Self {
            origin: [n * c * cl, n * c * sl, n * (1. - E2) * s],
            axes: [[-sl * w.sqrt(), cl * w.sqrt(), 0.], [-s * cl * k, -s * sl * k, c * k], [c * cl, c * sl, s]],
            world: [(lon + 180.) / 360., mercator_y(lat.to_radians())],
        }
    }
    fn local(&self, p: Point) -> Point {
        let [x, y, z] = sub(p, self.origin);
        let [e, n, h] = self.axes.map(|[a, b, c]| a * x + b * y + c * z);
        [e, n, h + (e * e + n * n) / (2. * A)]
    }
    fn mercator(&self, [x, y, z]: Point) -> Point {
        let b = A * (1. - F);
        let p = (x * x + y * y).sqrt();
        let (s, c) = (z * A).atan2(p * b).sin_cos();
        let lat = (z + (A * A - b * b) / (b * b) * b * s * s * s).atan2(p - E2 * A * c * c * c);
        let h = p / lat.cos() - A / (1. - E2 * lat.sin().powi(2)).sqrt();
        [
            ((y.atan2(x).to_degrees() + 180.) / 360. - self.world[0]) * CIRCUMFERENCE,
            (self.world[1] - mercator_y(lat)) * CIRCUMFERENCE,
            h,
        ]
    }
}
fn mercator_y(lat: f64) -> f64 {
    let phi = lat.clamp(-85.05112878_f64.to_radians(), 85.05112878_f64.to_radians());
    (1. - (phi.tan() + 1. / phi.cos()).ln() / PI) / 2.
}
fn sub(a: Point, b: Point) -> Point {
    [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
}
fn normal([a, b, c]: [Point; 3]) -> Point {
    let [x, y, z] = sub(b, a);
    let [u, v, w] = sub(c, a);
    let n = [y * w - z * v, z * u - x * w, x * v - y * u];
    let l = n.iter().map(|v| v * v).sum::<f64>().sqrt();
    if l > 1e-12 {
        n.map(|v| v / l)
    } else {
        [0.; 3]
    }
}
fn quantize([x, y, z]: Point, level: f64) -> [i32; 3] {
    [x, y, z - level].map(|v| (v * 10.).round().clamp(-32767., 32767.) as i32)
}

#[derive(Default)]
struct Tile {
    points: Vec<Point>,
    faces: Vec<Triangle>,
    owners: Vec<usize>,
    // Only needed by the browser, where batch ids belong to positions.
    point_owners: Vec<usize>,
}
const METAL: usize = 0;
const WEB: usize = 1;
const MERCATOR: usize = 2;

// Header: layout, lon/lat, RTC, primitive count. Per primitive: matrix,
// position count, index count, owner count, then f32 xyz, u32 indices and
// optional batch ids (per-corner i32 or per-position Draco f32).
pub(super) fn tile(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let layout = input.count(MERCATOR)?;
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
            || ids != 0 && ids != if layout == WEB { n } else { count }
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
            if layout == WEB {
                let id = if ids == 0 { 0. } else { batches.f32()?.round() };
                if !(0.0..65536.).contains(&id) {
                    return None;
                }
                tile.point_owners.push(id as usize);
            }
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
                let owner = if layout == WEB {
                    tile.point_owners[face[0]]
                } else if ids == 0 {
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
    match layout {
        METAL => tile.metal(input, out),
        MERCATOR => tile.connected(out),
        _ => tile.web(input, out),
    }
}
fn unique<T: Ord + std::hash::Hash>(mut face: [T; 3], seen: &mut HashSet<[T; 3]>) -> bool {
    face.sort_unstable();
    face[0] != face[1] && face[1] != face[2] && seen.insert(face)
}

// Extreme ground-contact points in eight directions, in deterministic order.
fn feet(indices: &[usize], points: &[Point], low: f64) -> [usize; 8] {
    let mut best = [0; 8];
    let mut far = [f64::NEG_INFINITY; 8];
    for &i in indices {
        let [x, y, h] = points[i];
        if h > low + FOOT {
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
/// The high 48 bits of swisstopo's identifier are also used by station
/// landmarks when replacing a surveyed house with a detailed model.
pub(super) fn key(id: &str) -> u64 {
    let id = id.strip_prefix("ID_").unwrap_or(id);
    let id = id.strip_prefix('{').unwrap_or(id).as_bytes();
    if id.len() < 13 || id[8] != b'-' {
        return 0;
    }
    let mut result = 0;
    for &b in id[..8].iter().chain(&id[9..13]) {
        let Some(v) = (b as char).to_digit(16) else { return 0 };
        result = result * 16 + u64::from(v);
    }
    result
}
fn kind(value: Option<&str>) -> u32 {
    match value {
        Some("Offenes Gebaeude" | "Flugdach") => 1,
        Some("Verbindungsbrücke" | "Verbindungsbruecke" | "Bruecke gedeckt" | "Brücke gedeckt") => 2,
        _ => 0,
    }
}
fn nearest([x, y]: [f64; 2], known: &[([f64; 2], f64)]) -> Option<f64> {
    let distance = |[u, v]: [f64; 2]| (x - u).powi(2) + (y - v).powi(2);
    known.iter().min_by(|a, b| distance(a.0).total_cmp(&distance(b.0))).map(|v| v.1)
}

#[derive(serde::Deserialize)]
struct MetalTable {
    ground: Vec<Option<f64>>,
    top: Vec<Option<f64>>,
    kind: Vec<Option<String>>,
    name: Vec<Option<String>>,
}

impl Tile {
    fn groups(&self) -> Vec<Vec<usize>> {
        let mut groups = vec![Vec::new(); self.owners.iter().max().map_or(0, |x| *x + 1)];
        for (k, &id) in self.owners.iter().enumerate() {
            groups[id].push(k);
        }
        groups
    }
    fn metal(self, input: &mut Reader, out: &mut Writer) -> Option<()> {
        let table: MetalTable = serde_json::from_slice(input.take(input.0.len())?).ok()?;
        let groups: Vec<_> = self.groups().into_iter().enumerate().filter(|(_, tris)| !tris.is_empty()).collect();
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

#[derive(Default)]
struct Part {
    vertices: Vec<[i16; 4]>,
    indices: Vec<u16>,
    centers: Vec<[f32; 2]>,
    lowest: Vec<[f32; 2]>,
    heights: Vec<f32>,
    keys: Vec<f64>,
}
impl Part {
    fn write(&self, out: &mut Writer) {
        out.u32(self.vertices.len() as u32);
        out.u32(self.indices.len() as u32);
        out.u32(self.centers.len() as u32);
        for v in self.vertices.iter().flatten() {
            out.u16(*v as u16);
        }
        for i in &self.indices {
            out.u16(*i);
        }
        for p in self.centers.iter().chain(&self.lowest).flatten() {
            out.f32(*p);
        }
        for v in &self.heights {
            out.f32(*v);
        }
        for v in &self.keys {
            out.f64(*v);
        }
    }
}

type Key = [i32; 3];
// Decide which walls should extend down a slope. Keep exposed horizontal
// ledges in place. A covered floor under a wing is not an exposed ledge.
fn wall_feet(faces: &[[Point; 3]], level: f64) -> HashSet<Key> {
    let mut columns = HashMap::new();
    let mut flat = Vec::new();
    let mut roofs = Vec::new();
    for &f in faces {
        let n = normal(f);
        if n == [0.; 3] {
            continue;
        }
        let corners = f.map(|p| quantize(p, level));
        for [x, y, z] in corners {
            if x.abs() >= 4096 || y.abs() >= 4096 {
                continue;
            }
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
    let mut feet: HashSet<_> =
        columns.into_iter().filter(|(_, (z, t))| t - z >= 25).map(|([x, y], (z, _))| [x, y, z]).collect();
    let mut exposed = HashSet::new();
    for (corners, [a, b, c]) in flat {
        if corners.iter().all(|p| feet.contains(p)) {
            let center = std::array::from_fn::<_, 3, _>(|i| 0.3141 * a[i] + 0.3359 * b[i] + 0.35 * c[i]);
            if roofs.iter().any(|&[a, b, c]| {
                let [x, y, z] = sub(center, c);
                let [ax, ay, az] = sub(a, c);
                let [bx, by, bz] = sub(b, c);
                let d = ax * by - ay * bx;
                if d.abs() < 1e-12 {
                    return false;
                }
                let s = (x * by - y * bx) / d;
                let t = (ax * y - ay * x) / d;
                s >= 0. && t >= 0. && s + t <= 1. && s * az + t * bz > z + 0.05
            }) {
                continue;
            }
        }
        exposed.extend(corners);
    }
    feet.retain(|p| !exposed.contains(p));
    feet
}

impl Tile {
    fn web(self, input: &mut Reader, out: &mut Writer) -> Option<()> {
        let table: serde_json::Value = serde_json::from_slice(input.take(input.0.len())?).ok()?;
        let attr = |name: &str, id: usize| {
            let v = table.get(name)?.get(id)?;
            v.as_f64().or_else(|| v.as_str()?.parse().ok()).filter(|v| v.is_finite() && *v > 0.)
        };
        let groups = self.groups();
        let mut members = vec![Vec::new(); self.point_owners.iter().max().map_or(0, |x| x + 1)];
        for (i, &id) in self.point_owners.iter().enumerate() {
            members[id].push(i);
        }
        let centers: Vec<[f64; 2]> = members
            .iter()
            .map(|ids| {
                std::array::from_fn(|k| ids.iter().map(|&i| self.points[i][k]).sum::<f64>() / ids.len().max(1) as f64)
            })
            .collect();
        let known: Vec<_> =
            centers.iter().enumerate().filter_map(|(id, &p)| Some((p, attr("GELAENDEPUNKT", id)?))).collect();
        let mut part = Part::default();
        let mut top = 0_f64;
        let mut parts = Vec::new();
        for (id, tris) in groups.iter().enumerate() {
            let ids = &members[id];
            if tris.is_empty() || ids.len() >= 65536 {
                continue;
            }
            if part.centers.len() >= 960 || part.vertices.len() + ids.len() >= 65536 {
                if !part.indices.is_empty() {
                    parts.push(part);
                }
                part = Part::default();
            }
            let mut lo = [f64::INFINITY; 3];
            let mut hi = [f64::NEG_INFINITY; 3];
            for &i in ids {
                for k in 0..3 {
                    lo[k] = lo[k].min(self.points[i][k]);
                    hi[k] = hi[k].max(self.points[i][k]);
                }
            }
            let ground = attr("GELAENDEPUNKT", id).or_else(|| nearest(centers[id], &known));
            let clearance = attr("DACH_MAX", id).zip(ground).map_or(0., |(roof, g)| roof - (hi[2] - lo[2]) - g);
            let level = lo[2] - if clearance > FOOT { clearance.min(40.) } else { 0. };
            let height = (hi[2] - level).max(0.);
            top = top.max(height);
            let skip = kind(table.get("OBJEKTART").and_then(|a| a.get(id)).and_then(|v| v.as_str())) != 0;
            let walls = if skip || level < lo[2] - 0.01 {
                HashSet::new()
            } else {
                let faces: Vec<_> = tris.iter().map(|&i| self.faces[i].map(|k| self.points[k])).collect();
                wall_feet(&faces, level)
            };
            let index = part.centers.len() as i16;
            part.centers.push([(0.5 * (lo[0] + hi[0])) as f32, (0.5 * (lo[1] + hi[1])) as f32]);
            let mut seen = Vec::new();
            for i in feet(ids, &self.points, lo[2]) {
                let [x, y, _] = self.points[i];
                let p = if seen.contains(&[x, y]) {
                    seen[0]
                } else {
                    seen.push([x, y]);
                    [x, y]
                };
                part.lowest.push(p.map(|v| v as f32));
            }
            part.heights.push(height as f32);
            part.keys.push(attr("keys", id).unwrap_or_default());
            let mut weld = HashMap::new();
            let mut seen = HashSet::new();
            for &t in tris {
                let mut face = [0; 3];
                for (v, i) in face.iter_mut().zip(self.faces[t]) {
                    let p @ [x, y, z] = quantize(self.points[i], level);
                    let key = if x.abs() < 4096 && y.abs() < 4096 { (p, 0) } else { (p, i + 1) };
                    let w = index + if z <= 3 || walls.contains(&p) { 1024 } else { 0 };
                    let id = *weld.entry(key).or_insert_with(|| {
                        let id = part.vertices.len();
                        part.vertices.push([x as i16, y as i16, z as i16, w]);
                        id
                    });
                    *v = u16::try_from(id).ok()?;
                }
                if unique(face, &mut seen) {
                    part.indices.extend(face);
                }
            }
        }
        if !part.indices.is_empty() {
            parts.push(part);
        }
        out.u32(members.iter().filter(|v| !v.is_empty()).count() as u32);
        out.u32(parts.len() as u32);
        out.f64(top);
        for part in parts {
            part.write(out);
        }
        Some(())
    }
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
