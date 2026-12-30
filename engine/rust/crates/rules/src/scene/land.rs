//! Swisstopo terrain. Keep the original irregular triangulation, including its
//! shared border samples. Each tile produces the packed points, index runs and
//! culling bounds consumed by the Metal tile cache.
use super::{terrain, Reader, Writer};
use std::collections::HashSet;
use std::f64::consts::PI;

mod relief;
const MAX: u16 = 32767;
const HANG: u16 = 32768;
type Way = [f32; 2];

#[derive(Clone, Copy)]
struct Point {
    x: u16,
    y: u16,
    h: u16,
    lean: [i8; 2],
}
fn pack(way: Way, wall: u8) -> [i8; 2] {
    std::array::from_fn(|i| {
        let odd = f32::from(wall >> (1 - i) & 1);
        let rounded = ((way[i] * 127. - odd) * 0.5).round() * 2. + odd;
        if rounded.is_nan() {
            odd as i8
        } else {
            rounded.clamp(-126. - odd, 126. + odd) as i8
        }
    })
}
impl Point {
    fn read(input: &mut Reader) -> Option<Self> {
        let (x, y, h) = (input.u16()?, input.u16()?, input.u16()?);
        let lean = input.take(2)?;
        Some(Self { x, y, h, lean: [lean[0] as i8, lean[1] as i8] })
    }
    fn write(self, out: &mut Writer) {
        out.u16(self.x);
        out.u16(self.y);
        out.u16(self.h);
        out.0.extend(self.lean.map(|a| a as u8));
    }
    fn wall(self) -> u8 {
        ((self.lean[0] as u8 & 1) << 1) | (self.lean[1] as u8 & 1)
    }
    fn way(self) -> Way {
        self.lean.map(|v| v as f32 / 127.)
    }
    fn between(self, q: Self, t: f64) -> Self {
        let mix = |a: u16, b: u16| (a as f64 + (b as f64 - a as f64) * t).round() as u16;
        let way =
            std::array::from_fn(|i| (self.lean[i] as f32 + (q.lean[i] as f32 - self.lean[i] as f32) * t as f32) / 127.);
        Self {
            x: mix(self.x, q.x),
            y: mix(self.y, q.y),
            h: mix(self.h, q.h),
            lean: pack(way, mix(self.wall() as u16, q.wall() as u16) as u8),
        }
    }
    fn along(self, edge: usize) -> u16 {
        if edge < 2 {
            self.x
        } else {
            self.y
        }
    }
}
fn edges(points: &[Point]) -> [Vec<usize>; 4] {
    let mut lines: [Vec<usize>; 4] = Default::default();
    for (i, p) in points.iter().enumerate() {
        match p.y {
            0 => lines[0].push(i),
            MAX => lines[1].push(i),
            _ => {}
        }
        match p.x {
            0 => lines[2].push(i),
            MAX => lines[3].push(i),
            _ => {}
        }
    }
    for (edge, line) in lines.iter_mut().enumerate() {
        line.sort_by_key(|&i| points[i].along(edge));
    }
    lines
}

struct Tile {
    low: f32,
    range: f32,
    points: Vec<Point>,
    corners: Vec<u32>,
    parts: Vec<u8>,
    quays: Vec<u32>,
}

fn axes(lon: f64, lat: f64) -> [[f32; 3]; 2] {
    let (s, c) = (lon * PI / 180.).sin_cos();
    let (a, b) = (lat * PI / 180.).sin_cos();
    [[-s, c, 0.], [-a * c, -a * s, b]].map(|row| row.map(|v| v as f32))
}
fn mercator(lat: f64) -> f64 {
    let s = (lat * PI / 180.).sin();
    0.5 - ((1. + s) / (1. - s)).ln() / (4. * PI)
}
fn indices(input: &mut Reader, n: usize, count: usize) -> Option<Vec<u32>> {
    if !count.is_multiple_of(3) || count > input.0.len() / 4 {
        return None;
    }
    (0..count).map(|_| input.u32().filter(|&i| (i as usize) < n)).collect()
}
impl Tile {
    fn project(input: &mut Reader) -> Option<Self> {
        let level = input.count(30)?;
        let degree = 180. / (1u32 << level) as f64;
        let west = input.u32()? as f64 * degree - 180.;
        let south = input.u32()? as f64 * degree - 90.;
        let north = mercator(south + degree);
        let height = mercator(south) - north;
        let rows: [f64; 65] =
            std::array::from_fn(|i| (mercator(south + degree * i as f64 / 64.) - north) / height * 32767.);
        let middle = axes(west + degree / 2., south + degree / 2.);
        let terrain::Quantized { low, high, positions, corners, normals, .. } = terrain::decode(input)?;
        let range = (high - low).max(0.01);
        let mut points = Vec::with_capacity(positions.len() + 1024);
        for (i, [x, row, h]) in positions.into_iter().enumerate() {
            let t = row as f64 / 32767. * 64.;
            let k = (t as usize).min(63);
            let f = t - k as f64;
            let j = k.min(62);
            let bend = (rows[j + 2] - 2. * rows[j + 1] + rows[j]) / 2.;
            let y = (rows[k] + (rows[k + 1] - rows[k]) * f + bend * f * (f - 1.)).round().clamp(0., 32767.) as u16;
            let h = (h as f32 / 32767. * 65535.).round() as u16;
            let lean = if let Some(&[a, b, c]) = normals.get(i) {
                let basis = if level > 8 {
                    middle
                } else {
                    axes(west + degree * x as f64 / 32767., south + degree * row as f64 / 32767.)
                };
                pack(basis.map(|[i, j, k]| a * i + b * j + c * k), 0)
            } else {
                [0; 2]
            };
            points.push(Point { x, y, h, lean });
        }
        if !normals.is_empty() && level >= 10 {
            let metre = 1. / (40_075_016.685_578_49 * ((south + degree / 2.) * PI / 180.).cos());
            relief::calm(&mut points, &corners, range, degree / 360. / metre, height / metre);
        }
        Some(Self { low, range, points, corners, parts: Vec::new(), quays: Vec::new() })
    }
    fn surface(input: &mut Reader) -> Option<Self> {
        let low = input.f32()?;
        let range = input.f32()?;
        let n = input.count(input.0.len() / 8)?;
        let points =
            (0..n).map(|_| Point::read(input).filter(|p| p.x <= MAX && p.y <= MAX)).collect::<Option<Vec<_>>>()?;
        let count = input.u32()? as usize;
        let corners = indices(input, n, count)?;
        Some(Self { low, range, points, corners, parts: Vec::new(), quays: Vec::new() })
    }
    fn partition(&mut self) {
        let mut groups: [Vec<u32>; 16] = Default::default();
        for tri in self.corners.as_chunks::<3>().0 {
            let (mut x, mut y) = (0, 0);
            for &i in tri {
                let p = self.points[i as usize];
                x += p.x as usize;
                y += p.y as usize;
            }
            groups[y / 24576 * 4 + x / 24576].extend_from_slice(tri);
        }
        self.corners.clear();
        let mut parts = Writer::default();
        for group in groups {
            let (mut w, mut n, mut e, mut s, mut low, mut high) = (MAX, MAX, 0, 0, f32::INFINITY, f32::NEG_INFINITY);
            for &i in &group {
                let p = self.points[i as usize];
                w = w.min(p.x);
                n = n.min(p.y);
                e = e.max(p.x);
                s = s.max(p.y);
                let h = self.low + p.h as f32 * (self.range / 65535.);
                low = low.min(h);
                high = high.max(h);
            }
            parts.u32(self.corners.len() as u32);
            parts.u32(group.len() as u32);
            for v in [w as f32, n as f32, e as f32, s as f32, low, high] {
                parts.f32(v)
            }
            self.corners.extend(group);
        }
        self.parts = parts.0;
    }
    fn write(self, out: &mut Writer) {
        out.f32(self.low);
        out.f32(self.range);
        out.u32(self.points.len() as u32);
        out.u32(self.corners.len() as u32);
        out.u32(self.quays.len() as u32);
        out.0.extend(self.parts);
        for p in self.points {
            p.write(out)
        }
        for i in self.corners.into_iter().chain(self.quays) {
            out.u32(i)
        }
    }
}

struct Gap {
    from: f64,
    to: f64,
    top: [f64; 2],
}
fn gaps(input: &mut Reader) -> Option<[Vec<Gap>; 4]> {
    let mut edges: [Vec<Gap>; 4] = Default::default();
    for _ in 0..input.count(input.0.len() / 44)? {
        let [top, x, y, sx, sy] = [input.f64()?, input.f64()?, input.f64()?, input.f64()?, input.f64()?];
        let n = input.count(input.0.len() / 16)?;
        let ring = (0..n).map(|_| Some([input.f64()?, input.f64()?])).collect::<Option<Vec<_>>>()?;
        for (edge, gaps) in edges.iter_mut().enumerate() {
            let at = if edge % 2 == 0 { 0. } else { 32767. };
            let along = edge / 2;
            let across = 1 - along;
            let mut hits = Vec::new();
            for (a, b) in ring.iter().zip(ring.iter().cycle().skip(1)) {
                if (a[across] > at) != (b[across] > at) {
                    hits.push(a[along] + (b[along] - a[along]) * (at - a[across]) / (b[across] - a[across]));
                }
            }
            if !hits.iter().all(|v| v.is_finite()) {
                continue;
            }
            hits.sort_unstable_by(f64::total_cmp);
            for ab in hits.as_chunks::<2>().0 {
                let top = [ab[0], ab[1]].map(|v| {
                    let (u, v) = if edge < 2 { (v, at) } else { (at, v) };
                    top + ((u - x) * sx + (v - y) * sy)
                });
                if top.iter().all(|v| v.is_finite()) {
                    gaps.push(Gap { from: ab[0], to: ab[1], top });
                }
            }
        }
    }
    Some(edges)
}
impl Tile {
    // A skirt must stop at each tunnel ceiling, even where the edge crosses
    // that ceiling between adjacent terrain samples.
    fn split(&mut self, edge: usize, p: Point, q: Point, gaps: &[Gap]) -> bool {
        let (u, v) = (p.along(edge) as f64, q.along(edge) as f64);
        let here: Vec<_> = gaps.iter().filter(|gap| gap.from < v && gap.to > u).collect();
        if here.is_empty() {
            return false;
        }
        let mut ends = vec![u, v];
        ends.extend(here.iter().flat_map(|g| [g.from, g.to]).filter(|&a| a > u && a < v));
        ends.sort_unstable_by(f64::total_cmp);
        for ab in ends.windows(2) {
            let (s, t) = (ab[0], ab[1]);
            if t - s < 1. {
                continue;
            }
            let mid = (s + t) * 0.5;
            let (low, range) = (self.low as f64, self.range as f64);
            let ceiling = |at: f64| {
                here.iter()
                    .filter(|g| g.from < mid && g.to > mid)
                    .map(|g| {
                        let h = g.top[0] + (g.top[1] - g.top[0]) * (at - g.from) / (g.to - g.from).max(1e-9);
                        (h - low) / range * 65535.
                    })
                    .reduce(f64::max)
            };
            let mut spans = vec![s, t];
            if let (Some(a), Some(b)) = (ceiling(s), ceiling(t)) {
                let height = |x: f64| p.h as f64 + (q.h as f64 - p.h as f64) * (x - u) / (v - u);
                let (c, d) = (height(s) - a, height(t) - b);
                if c * d < 0. {
                    spans.insert(1, s + (t - s) * c / (c - d));
                }
            }
            for pair in spans.windows(2) {
                let n = self.points.len() as u32;
                for &at in pair {
                    let mut m = p.between(q, (at - u) / (v - u));
                    self.points.push(m);
                    if let Some(h) = ceiling(at) {
                        m.h = m.h.min(h.round() as u16)
                    } else {
                        m.x |= HANG
                    }
                    self.points.push(m);
                }
                self.corners.extend([n, n + 1, n + 2, n + 2, n + 1, n + 3]);
            }
        }
        true
    }
    fn skirt(&mut self, gaps: [Vec<Gap>; 4]) {
        let first = self.corners.len();
        let quay: HashSet<_> = self.quays.iter().copied().collect();
        for (edge, line) in edges(&self.points).into_iter().enumerate() {
            if line.len() < 2 {
                continue;
            }
            let base = self.points.len() as u32;
            for &i in &line {
                let mut p = self.points[i];
                p.x |= HANG;
                if !quay.is_empty() && quay.contains(&(i as u32)) {
                    self.quays.push(self.points.len() as u32)
                }
                self.points.push(p);
            }
            for (j, pair) in line.windows(2).enumerate() {
                if !gaps[edge].is_empty() && self.split(edge, self.points[pair[0]], self.points[pair[1]], &gaps[edge]) {
                    continue;
                }
                let (a, b, c) = (pair[0] as u32, pair[1] as u32, base + j as u32);
                self.corners.extend([a, c, b, b, c, c + 1]);
            }
        }
        let mut parts = Writer(std::mem::take(&mut self.parts));
        parts.u32(first as u32);
        parts.u32((self.corners.len() - first) as u32);
        for v in [0., 0., 32767., 32767., self.low, self.low + self.range] {
            parts.f32(v)
        }
        self.parts = parts.0;
    }
}

pub(super) fn prepare(input: &mut Reader, out: &mut Writer) -> Option<()> {
    let mode = input.u32()?;
    if mode == 4 {
        let len = input.f32()?;
        let mut line = Vec::new();
        while !input.0.is_empty() {
            line.push((input.f32()?, [input.f32()?, input.f32()?]))
        }
        for [x, y] in relief::even(&line, len) {
            out.f32(x);
            out.f32(y)
        }
        return Some(());
    }
    let mut tile = match mode {
        0 => Tile::project(input)?,
        1..=3 => Tile::surface(input)?,
        _ => return None,
    };
    if mode == 3 {
        let [w, h] = input.doubles()?;
        relief::calm(&mut tile.points, &tile.corners, tile.range, w, h);
        for p in tile.points {
            p.write(out)
        }
        return Some(());
    }
    if mode == 2 {
        tile.parts = input.take(16 * 32)?.to_vec();
        let n = input.count(input.0.len() / 4)?;
        tile.quays = (0..n).map(|_| input.u32()).collect::<Option<_>>()?;
        tile.skirt(gaps(input)?);
        let offset = tile.points.len() as u32;
        let n = input.count(input.0.len() / 8)?;
        for _ in 0..n {
            tile.points.push(Point::read(input)?)
        }
        let count = input.u32()? as usize;
        tile.corners.extend(indices(input, n, count)?.into_iter().map(|i| i + offset));
    } else {
        tile.partition();
        tile.skirt(Default::default());
    }
    tile.write(out);
    Some(())
}
