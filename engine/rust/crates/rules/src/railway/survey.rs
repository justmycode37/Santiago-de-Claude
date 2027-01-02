use super::geometry::*;
use base64::{engine::general_purpose::STANDARD, Engine};
use flate2::read::DeflateDecoder;
use serde::Serialize;
use std::{collections::HashMap, io::Read, sync::OnceLock};

pub(super) const UNDER: u8 = 2;
pub(super) const TRAM: u8 = 8;
pub(super) const RACK: u8 = 16;
pub(super) const ROPE: u8 = 32;

fn word(bytes: &[u8], at: usize) -> Option<u32> {
    Some(u32::from_le_bytes(bytes.get(at..at + 4)?.try_into().ok()?))
}
fn inflate(bytes: &[u8], size: usize) -> Option<Vec<u8>> {
    if size <= 8 || size >= 64 << 20 {
        return None;
    }
    let mut raw = Vec::new();
    DeflateDecoder::new(bytes).take(size as u64 + 1).read_to_end(&mut raw).ok()?;
    (raw.len() == size).then_some(raw)
}
struct Cursor<'a>(&'a [u8]);
impl<'a> Cursor<'a> {
    fn column(&mut self) -> Option<Cursor<'a>> {
        let n = word(self.0, 0)? as usize;
        let col = self.0.get(4..4 + n)?;
        self.0 = &self.0[4 + n..];
        Some(Cursor(col))
    }
    fn number(&mut self, signed: bool) -> Option<i32> {
        let mut n = 0u64;
        for shift in (0..35).step_by(7) {
            let (&b, rest) = self.0.split_first()?;
            self.0 = rest;
            n |= u64::from(b & 127) << shift;
            if b < 128 {
                let v = i32::try_from(n).ok()?;
                return Some(if signed { (v >> 1) ^ -(v & 1) } else { v });
            }
        }
        None
    }
    fn deltas(&mut self, n: usize, range: std::ops::RangeInclusive<i32>) -> Option<Vec<i32>> {
        let mut col = self.column()?;
        let mut total = 0i32;
        let values = (0..n)
            .map(|_| {
                total = total.checked_add(col.number(true)?)?;
                range.contains(&total).then_some(total)
            })
            .collect::<Option<Vec<_>>>()?;
        col.0.is_empty().then_some(values)
    }
}
#[derive(Clone, Copy, Serialize)]
pub(super) struct Sample(pub i32, pub i32, pub i32);
impl Sample {
    pub fn point(self) -> Point {
        Point(self.0 as f64 / 1e6, self.1 as f64 / 1e6)
    }
    pub fn height(self) -> f64 {
        self.2 as f64 / 20.
    }
}
#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub(super) struct Course {
    pub line: usize,
    pub back: bool,
}
#[derive(Clone, Copy, Serialize, Debug)]
pub(super) struct Place {
    pub line: usize,
    pub point: usize,
    pub t: f64,
    pub away: f64,
    pub toward: Point,
    pub at: Point,
    pub sea: f64,
    pub kind: u8,
    pub index: usize,
}
impl Place {
    pub fn course(self, d: Point) -> Course {
        Course { line: self.line, back: self.toward.dot(d) < 0. }
    }
}

pub(super) struct Graph {
    pub ids: Vec<i32>,
    starts: Vec<usize>,
    kinds: Vec<u8>,
    points: Vec<Sample>,
    cumulative: Vec<f64>,
    cells: HashMap<(i32, i32), Vec<(u32, u32)>>,
    ends: HashMap<(i32, i32, bool), Vec<Course>>,
    pub sides: Vec<OnceLock<i8>>,
    /// How fast trains may go at each point, where the files told (`speeds`).
    pub speeds: Option<Vec<u8>>,
}

impl Graph {
    /// SNRL numbers lines implicitly. SNRT tiles may repeat a complete line on either side of a tile boundary, and end with the speed limits of their points.
    pub fn load(files: Vec<String>) -> Option<Self> {
        Self::read(&files.iter().map(|f| STANDARD.decode(f).ok()).collect::<Option<Vec<_>>>()?)
    }
    pub fn read(files: &[impl AsRef<[u8]>]) -> Option<Self> {
        let mut seen = std::collections::HashSet::new();
        let mut points = Vec::new();
        let mut lines = Vec::new();
        let mut limits = Vec::new();
        for bytes in files.iter().map(AsRef::as_ref) {
            let tile = match bytes.get(..4)? {
                b"SNRL" => false,
                b"SNRT" => true,
                _ => return None,
            };
            if word(bytes, 4)? != 1 {
                return None;
            }
            let raw = inflate(bytes.get(12..)?, word(bytes, 8)? as usize)?;
            let n = word(&raw, 0)? as usize;
            let m = word(&raw, 4)? as usize;
            if !(1..1 << 20).contains(&n) || !(2 * n..1 << 23).contains(&m) {
                return None;
            }
            let mut data = Cursor(raw.get(8..)?);
            let ids = if tile { data.deltas(n, 0..=(1 << 20) - 1)? } else { (0..n as i32).collect() };
            let mut sizes = data.column()?;
            let kinds = data.column()?.0;
            if kinds.len() != n {
                return None;
            }
            let x = data.deltas(m, 5_000_000..=12_000_000)?;
            let y = data.deltas(m, 45_000_000..=48_500_000)?;
            let z = data.deltas(m, 0..=100_000)?;
            let speeds = if tile && !data.0.is_empty() { data.column()?.0 } else { &[] };
            if !speeds.is_empty() && speeds.len() != m {
                return None;
            }
            let mut start = 0;
            for (i, id) in ids.into_iter().enumerate() {
                let count = sizes.number(!tile)? as usize;
                if count < 2 || count > m - start {
                    return None;
                }
                if seen.insert(id) {
                    lines.push((id, kinds[i], points.len()));
                    points.extend((start..start + count).map(|k| Sample(x[k], y[k], z[k])));
                    if let Some(some) = speeds.get(start..start + count) {
                        limits.resize(points.len() - count, 0);
                        limits.extend_from_slice(some)
                    }
                }
                start += count;
            }
            if start != m || !data.0.is_empty() || !sizes.0.is_empty() || points.len() >= 1 << 23 {
                return None;
            }
        }
        let mut g = Self::index(points, lines)?;
        g.speeds = (!limits.is_empty()).then_some(limits);
        Some(g)
    }
    pub fn index(points: Vec<Sample>, lines: Vec<(i32, u8, usize)>) -> Option<Self> {
        if lines.is_empty() {
            return None;
        }
        let mut cells = HashMap::<_, Vec<_>>::new();
        let mut ends = HashMap::<_, Vec<_>>::new();
        let mut starts: Vec<_> = lines.iter().map(|l| l.2).collect();
        starts.push(points.len());
        let mut budget = points.len() * 4 + 100;
        let mut cumulative = vec![0.; points.len()];
        for (i, &(_, kind, begin)) in lines.iter().enumerate() {
            let last = starts[i + 1] - 1;
            for (back, p) in [(false, points[begin]), (true, points[last])] {
                ends.entry((p.0, p.1, kind & ROPE != 0)).or_default().push(Course { line: i, back });
            }
            let origin = points[begin].point();
            for j in begin..last {
                let (a, b) = (points[j], points[j + 1]);
                cumulative[j + 1] = cumulative[j] + (origin.local(b.point()) - origin.local(a.point())).norm();
                let xs = a.0.min(b.0) / 3000..=a.0.max(b.0) / 3000;
                let ys = a.1.min(b.1) / 2000..=a.1.max(b.1) / 2000;
                budget = budget.checked_sub(xs.clone().count() * ys.clone().count())?;
                for x in xs {
                    for y in ys.clone() {
                        cells.entry((x, y)).or_default().push((i as u32, j as u32));
                    }
                }
            }
        }
        let sides = (0..lines.len()).map(|_| OnceLock::new()).collect();
        let (ids, kinds) = lines.into_iter().map(|(id, k, _)| (id, k)).unzip();
        Some(Self { ids, starts, kinds, points, cumulative, cells, ends, sides, speeds: None })
    }
    pub fn count(&self) -> usize {
        self.points.len()
    }
    pub fn samples(&self, i: usize) -> &[Sample] {
        &self.points[self.starts[i]..self.starts[i + 1]]
    }
    pub fn kind(&self, i: usize) -> u8 {
        self.kinds[i]
    }
    pub fn cum(&self, i: usize) -> &[f64] {
        &self.cumulative[self.starts[i]..self.starts[i + 1]]
    }
    pub fn length(&self, c: Course) -> f64 {
        self.cumulative[self.starts[c.line + 1] - 1]
    }
    pub fn near(&self, p: Point, room: f64) -> Vec<Place> {
        let mut out = Vec::<Place>::new();
        if !(0.0..10000.).contains(&room) || p.1.abs() >= 80. || p.0.abs() >= 180. {
            return out;
        }
        let (mx, my) = (0.11132 * p.1.to_radians().cos(), 0.11132);
        let q = p * 1e6;
        let range = |v: f64, r: f64, w: f64| ((v - r) / w).floor() as i32..=((v + r) / w).floor() as i32;
        for x in range(q.0, room / mx, 3000.) {
            for y in range(q.1, room / my, 2000.) {
                let Some(cell) = self.cells.get(&(x, y)) else { continue };
                for &(line, j) in cell {
                    let (line, j) = (line as usize, j as usize);
                    let (a, b) = (self.points[j], self.points[j + 1]);
                    let u = Point((a.0 as f64 - q.0) * mx, (a.1 as f64 - q.1) * my);
                    let v = Point((b.0 - a.0) as f64 * mx, (b.1 - a.1) as f64 * my);
                    let l = v.dot(v);
                    if l <= 0. {
                        continue;
                    }
                    let t = (-u.dot(v) / l).clamp(0., 1.);
                    let away = (u + v * t).norm();
                    if away > room {
                        continue;
                    }
                    let hit = Place {
                        line,
                        point: j - self.starts[line],
                        index: j,
                        t,
                        away,
                        toward: v.unit(),
                        at: a.point().mix(b.point(), t),
                        sea: a.height() + (b.height() - a.height()) * t,
                        kind: self.kind(line),
                    };
                    if let Some(prev) = out.iter_mut().find(|p| p.line == line) {
                        if away < prev.away {
                            *prev = hit
                        }
                    } else {
                        out.push(hit)
                    }
                }
            }
        }
        out.sort_by(|a, b| a.away.total_cmp(&b.away));
        out
    }

    /// Follow a camera track both ways from the same interpolated point. At switches
    /// continue on the straightest branch, using the survey's endpoint index.
    pub fn trace(&self, at: Point, toward: Point, reach: f64) -> Option<[Vec<[f64; 3]>; 2]> {
        if !(0.0..=100_000.).contains(&reach) {
            return None;
        }
        let first = self.near(at, 120.).into_iter().find(|p| p.kind & ROPE == 0 && p.toward.dot(toward).abs() > 0.5)?;
        let walk = |dir: Point| {
            let mut c = first.course(dir);
            let mut start = if c.back { self.samples(c.line).len() - first.point - 1 } else { first.point + 1 };
            let mut length = 0.;
            let mut line = vec![[first.at.0, first.at.1, first.sea]];
            while length < reach {
                let pts = self.samples(c.line);
                let before = line.len();
                for i in start..pts.len() {
                    let p = pts[if c.back { pts.len() - 1 - i } else { i }];
                    let q = p.point();
                    let [x, y, z] = *line.last().unwrap();
                    let d = Point(x, y).local(q).norm().hypot(p.height() - z);
                    if d > 0.05 {
                        length += d;
                        line.push([q.0, q.1, p.height()]);
                    }
                }
                if line.len() == before {
                    break;
                }
                let end = if c.back { pts[0] } else { pts[pts.len() - 1] };
                let [x, y, z] = line[line.len() - 2];
                let going = Point(x, y).local(end.point());
                let dz = end.height() - z;
                let mut best = 0.8;
                let mut found = None;
                for &next in &self.ends[&(end.0, end.1, false)] {
                    if next.line == c.line {
                        continue;
                    }
                    let pts = self.samples(next.line);
                    let (a, b) = if next.back { (pts[pts.len() - 1], pts[pts.len() - 2]) } else { (pts[0], pts[1]) };
                    let out = a.point().local(b.point());
                    let rise = b.height() - a.height();
                    let dot = (going.dot(out) + dz * rise) / (going.norm().hypot(dz) * out.norm().hypot(rise));
                    if dot > best {
                        best = dot;
                        found = Some(next);
                    }
                }
                let Some(next) = found else { break };
                c = next;
                start = 1;
            }
            line
        };
        let result = [walk(toward * -1.), walk(toward)];
        (result[0].len() + result[1].len() > 3).then_some(result)
    }

    /// A two-way join can be a tight tram curve. At a crossing, prefer the straight exit to a possible double slip.
    pub fn exits(&self, c: Course, matching: bool) -> Vec<(Course, f64)> {
        let endpoint = |c: Course| {
            let p = self.samples(c.line);
            if c.back {
                (p[0], p[1])
            } else {
                (p[p.len() - 1], p[p.len() - 2])
            }
        };
        let (end, last) = endpoint(c);
        let all = &self.ends[&(end.0, end.1, self.kind(c.line) & ROPE != 0)];
        let origin = end.point();
        let dir = origin.local(last.point()).unit() * -1.;
        let threshold = if matching && all.len() == 2 { 0.7 } else { 0.93 };
        let mut exits: Vec<_> = all
            .iter()
            .filter_map(|&next| {
                if next.line == c.line {
                    return None;
                }
                let q = endpoint(Course { back: !next.back, ..next }).1.point();
                let dot = dir.dot(origin.local(q).unit());
                (dot > threshold).then_some((next, dot))
            })
            .collect();
        let best = exits.iter().map(|x| x.1).fold(-1., f64::max);
        for (_, dot) in &mut exits {
            *dot = if all.len() > 3 && *dot < best {
                if matching {
                    1.
                } else {
                    100.
                }
            } else {
                0.
            };
        }
        exits
    }
}
#[derive(Default)]
pub(super) struct Platforms(HashMap<(i32, i32), Vec<i32>>);
impl Platforms {
    pub fn load(file: String, points: Option<usize>, lines: Option<usize>) -> Option<Self> {
        Self::read(&STANDARD.decode(file).ok()?, points, lines)
    }
    pub fn read(bytes: &[u8], points: Option<usize>, lines: Option<usize>) -> Option<Self> {
        if bytes.get(..4)? != b"SNPT"
            || word(bytes, 4)? != 2
            || points.is_some_and(|n| word(bytes, 8) != Some(n as u32))
        {
            return None;
        }
        let n = word(bytes, 12)? as usize;
        if !(1..1 << 20).contains(&n) {
            return None;
        }
        let raw = inflate(bytes.get(20..)?, n * 16)?;
        let mut out = Self::default();
        let (mut x, mut y) = (0i32, 0i32);
        for i in 0..n {
            let value = |col: usize| word(&raw, (i + n * col) * 4).map(|v| v as i32);
            x = x.checked_add(value(0)?)?;
            y = y.checked_add(value(1)?)?;
            let ids: Vec<_> = [value(2)?, value(3)?].into_iter().filter(|&id| id >= 0).collect();
            if lines.is_some_and(|n| ids.iter().any(|&id| id as usize >= n)) {
                return None;
            }
            out.0.insert((x, y), ids);
        }
        Some(out)
    }
    pub fn get(&self, p: Point) -> &[i32] {
        if p.0.abs() >= 180. || p.1.abs() >= 80. {
            return &[];
        }
        let (x, y) = ((p.0 * 1e5).round() as i32, (p.1 * 1e5).round() as i32);
        for (dx, dy) in [(0, 0), (1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (1, -1), (-1, 1), (-1, -1)] {
            if let Some(ids) = self.0.get(&(x + dx, y + dy)) {
                return ids;
            }
        }
        &[]
    }
}

pub(super) fn speeds(file: String, points: usize) -> Option<Vec<u8>> {
    limits(&STANDARD.decode(file).ok()?, points)
}
pub(super) fn limits(bytes: &[u8], points: usize) -> Option<Vec<u8>> {
    if bytes.get(..4)? != b"SNRV"
        || word(bytes, 4)? != 1
        || word(bytes, 8)? as usize != points
        || word(bytes, 12)? as usize != points
    {
        return None;
    }
    inflate(bytes.get(16..)?, points)
}
