//! What is where, in adaptive quadtree squares: the name of a point of the map, and places by their id, without the whole index.
use super::*;
mod kinds;
use kante_core::Ground;
pub use kinds::Kinds;
use rustc_hash::FxHashSet;
use std::collections::{BTreeMap, BTreeSet};
use std::sync::{Arc, Mutex, OnceLock};

type Cell = (i32, i32);
pub type NearCell = (u8, i32, i32);
/// Zoom-0 square: 5.5 km by 5.7 km (also used by `kinds/`).
const CELL: (i32, i32) = (500_000, 750_000);
/// Adaptive quadtree for `near/`: split down to zoom 3 (~690 m × 710 m) in dense cities.
const MAX_Z: u8 = 3;
const SPLIT_AT: usize = 1200;

fn cell_of(p: LatLon) -> Cell {
    (p.lat.div_euclid(CELL.0), p.lon.div_euclid(CELL.1))
}
fn near_cell_of(p: LatLon, z: u8) -> NearCell {
    (z, p.lat.div_euclid(CELL.0 >> z), p.lon.div_euclid(CELL.1 >> z))
}
pub fn file_of((z, y, x): NearCell) -> String {
    format!("near/{z}_{y}_{x}")
}

#[derive(Clone, Serialize, Deserialize)]
struct Row {
    poi: bool,
    id: String,
    name: String,
    detail: String,
    pos: LatLon,
    icon: String,
    category: String,
    info: String,
    prominence: Option<u8>,
    tag: String,
}
impl Row {
    fn of(h: Hit) -> Row {
        Row {
            poi: h.kind == HitKind::Poi,
            id: h.id,
            name: h.name,
            detail: h.detail,
            pos: h.pos,
            icon: h.icon,
            category: h.category,
            info: h.info.map(|i| i.encode()).unwrap_or_default(),
            prominence: h.prominence,
            tag: h.tag,
        }
    }
    fn hit(&self, score: f32) -> Hit {
        let r = self.clone();
        Hit {
            kind: if r.poi { HitKind::Poi } else { HitKind::Address },
            id: r.id,
            name: r.name,
            detail: r.detail,
            pos: r.pos,
            station: None,
            score,
            icon: r.icon,
            category: r.category,
            info: PoiInfo::decode(&r.info).map(Box::new),
            prominence: r.prominence,
            tag: r.tag,
        }
    }
}

/// Zero-allocation compact row inside a `Near` tile (interned strings + shared text buffer).
#[derive(Clone, Copy, Default)]
struct CompactRow {
    poi: bool,
    id_off: u32,
    id_len: u16,
    name_off: u32,
    name_len: u16,
    detail: u32,
    pos: LatLon,
    icon: u32,
    category: u32,
    info: u32,
    /// 0 = None, v + 1 = Some(v).
    prominence: u8,
    tag: u32,
}

/// Houses, points along streets (and the streets they are of), places with their class, extras.
#[derive(Default)]
pub struct Near {
    text: String,
    pool: Vec<String>,
    houses: Vec<CompactRow>,
    points: Vec<(LatLon, u32)>,
    streets: Vec<CompactRow>,
    places: Vec<(CompactRow, u8)>,
    extras: Vec<CompactRow>,
}

struct NearBuilder {
    near: Near,
    intern: FxHashMap<String, u32>,
}
impl NearBuilder {
    fn new() -> Self {
        let mut intern = FxHashMap::default();
        intern.insert(String::new(), 0);
        Self { near: Near { pool: vec![String::new()], ..Default::default() }, intern }
    }
    fn intern(&mut self, s: String) -> u32 {
        if s.is_empty() {
            return 0;
        }
        if let Some(&i) = self.intern.get(&s) {
            return i;
        }
        let i = self.near.pool.len() as u32;
        self.near.pool.push(s.clone());
        self.intern.insert(s, i);
        i
    }
    fn push_str(&mut self, s: &str) -> (u32, u16) {
        let off = self.near.text.len() as u32;
        let cut = s.floor_char_boundary(u16::MAX as usize);
        self.near.text.push_str(&s[..cut]);
        (off, cut as u16)
    }
    fn row(&mut self, h: Hit) -> CompactRow {
        let (id_off, id_len) = self.push_str(&h.id);
        let (name_off, name_len) = self.push_str(&h.name);
        let detail = self.intern(h.detail);
        let icon = self.intern(h.icon);
        let category = self.intern(h.category);
        let info = self.intern(h.info.map(|i| i.encode()).unwrap_or_default());
        let tag = self.intern(h.tag);
        CompactRow {
            poi: h.kind == HitKind::Poi,
            id_off,
            id_len,
            name_off,
            name_len,
            detail,
            pos: h.pos,
            icon,
            category,
            info,
            prominence: h.prominence.map_or(0, |v| v.saturating_add(1)),
            tag,
        }
    }
}

impl Near {
    #[inline]
    fn id_of(&self, r: &CompactRow) -> &str {
        &self.text[r.id_off as usize..r.id_off as usize + r.id_len as usize]
    }
    #[inline]
    fn name_of(&self, r: &CompactRow) -> &str {
        &self.text[r.name_off as usize..r.name_off as usize + r.name_len as usize]
    }
    #[inline]
    fn tag_of(&self, r: &CompactRow) -> &str {
        &self.pool[r.tag as usize]
    }
    fn hit(&self, r: &CompactRow, score: f32) -> Hit {
        let info_s = &self.pool[r.info as usize];
        Hit {
            kind: if r.poi { HitKind::Poi } else { HitKind::Address },
            id: self.id_of(r).to_owned(),
            name: self.name_of(r).to_owned(),
            detail: self.pool[r.detail as usize].clone(),
            pos: r.pos,
            station: None,
            score,
            icon: self.pool[r.icon as usize].clone(),
            category: self.pool[r.category as usize].clone(),
            info: if info_s.is_empty() { None } else { PoiInfo::decode(info_s).map(Box::new) },
            prominence: r.prominence.checked_sub(1),
            tag: self.pool[r.tag as usize].clone(),
        }
    }
    /// Compact binary encoding with zigzag-LEB128 varints and delta coordinates.
    pub fn encode_compact(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(
            self.text.len() + (self.houses.len() + self.streets.len() + self.places.len() + self.extras.len()) * 16,
        );
        fn put_u32(out: &mut Vec<u8>, mut v: u32) {
            while v >= 0x80 {
                out.push((v as u8) | 0x80);
                v >>= 7;
            }
            out.push(v as u8);
        }
        fn put_i32(out: &mut Vec<u8>, v: i32) {
            put_u32(out, ((v << 1) ^ (v >> 31)) as u32);
        }
        fn put_rows(out: &mut Vec<u8>, rows: &[CompactRow]) {
            put_u32(out, rows.len() as u32);
            let (mut llat, mut llon) = (0i32, 0i32);
            let (mut last_off, mut ldet, mut lico, mut lcat, mut ltag) = (0u32, 0u32, 0u32, 0u32, 0u32);
            for r in rows {
                let mut flags = u8::from(r.poi);
                if r.prominence != 0 {
                    flags |= 2;
                }
                if r.info != 0 {
                    flags |= 4;
                }
                if r.detail != ldet {
                    flags |= 8;
                }
                if r.icon != lico {
                    flags |= 16;
                }
                if r.category != lcat {
                    flags |= 32;
                }
                if r.tag != ltag {
                    flags |= 64;
                }
                if r.id_off != last_off || r.name_off != r.id_off + u32::from(r.id_len) {
                    flags |= 128;
                }
                out.push(flags);
                if flags & 128 != 0 {
                    put_u32(out, r.id_off);
                    put_u32(out, r.name_off);
                }
                put_u32(out, u32::from(r.id_len));
                put_u32(out, u32::from(r.name_len));
                last_off = r.name_off + u32::from(r.name_len);
                put_i32(out, r.pos.lat.wrapping_sub(llat));
                put_i32(out, r.pos.lon.wrapping_sub(llon));
                (llat, llon) = (r.pos.lat, r.pos.lon);
                if flags & 8 != 0 {
                    put_u32(out, r.detail);
                    ldet = r.detail;
                }
                if flags & 16 != 0 {
                    put_u32(out, r.icon);
                    lico = r.icon;
                }
                if flags & 32 != 0 {
                    put_u32(out, r.category);
                    lcat = r.category;
                }
                if flags & 4 != 0 {
                    put_u32(out, r.info);
                }
                if flags & 2 != 0 {
                    out.push(r.prominence);
                }
                if flags & 64 != 0 {
                    put_u32(out, r.tag);
                    ltag = r.tag;
                }
            }
        }
        put_u32(&mut out, self.text.len() as u32);
        out.extend_from_slice(self.text.as_bytes());
        put_u32(&mut out, self.pool.len() as u32);
        for s in &self.pool {
            put_u32(&mut out, s.len() as u32);
            out.extend_from_slice(s.as_bytes());
        }
        put_rows(&mut out, &self.houses);
        put_u32(&mut out, self.points.len() as u32);
        let (mut llat, mut llon, mut ls) = (0i32, 0i32, 0i32);
        for &(p, s) in &self.points {
            put_i32(&mut out, p.lat.wrapping_sub(llat));
            put_i32(&mut out, p.lon.wrapping_sub(llon));
            put_i32(&mut out, (s as i32).wrapping_sub(ls));
            (llat, llon, ls) = (p.lat, p.lon, s as i32);
        }
        put_rows(&mut out, &self.streets);
        let place_rows: Vec<CompactRow> = self.places.iter().map(|p| p.0).collect();
        put_rows(&mut out, &place_rows);
        out.extend(self.places.iter().map(|p| p.1));
        put_rows(&mut out, &self.extras);
        out
    }
    pub fn decode_compact(data: &[u8]) -> anyhow::Result<Near> {
        let mut at = 0usize;
        let get_u8 = |at: &mut usize| -> anyhow::Result<u8> {
            anyhow::ensure!(*at < data.len(), "near: truncated");
            let b = data[*at];
            *at += 1;
            Ok(b)
        };
        let get_u32 = |at: &mut usize| -> anyhow::Result<u32> {
            let (mut val, mut shift) = (0u32, 0u32);
            loop {
                let b = get_u8(at)?;
                val |= ((b & 0x7f) as u32) << shift;
                if b < 0x80 {
                    return Ok(val);
                }
                shift += 7;
                anyhow::ensure!(shift < 32, "near: varint overflow");
            }
        };
        let get_i32 = |at: &mut usize| -> anyhow::Result<i32> {
            let u = get_u32(at)?;
            Ok(((u >> 1) as i32) ^ -((u & 1) as i32))
        };
        let get_str = |at: &mut usize| -> anyhow::Result<String> {
            let n = get_u32(at)? as usize;
            anyhow::ensure!(*at + n <= data.len(), "near: truncated str");
            let s = std::str::from_utf8(&data[*at..*at + n])?.to_owned();
            *at += n;
            Ok(s)
        };
        let text = get_str(&mut at)?;
        let n_pool = get_u32(&mut at)? as usize;
        let mut pool = Vec::with_capacity(n_pool);
        for _ in 0..n_pool {
            pool.push(get_str(&mut at)?);
        }
        let get_rows = |at: &mut usize| -> anyhow::Result<Vec<CompactRow>> {
            let n = get_u32(at)? as usize;
            let mut rows = Vec::with_capacity(n);
            let (mut llat, mut llon) = (0i32, 0i32);
            let (mut last_off, mut ldet, mut lico, mut lcat, mut ltag) = (0u32, 0u32, 0u32, 0u32, 0u32);
            for _ in 0..n {
                let flags = get_u8(at)?;
                let (id_off, name_off_opt) =
                    if flags & 128 != 0 { (get_u32(at)?, Some(get_u32(at)?)) } else { (last_off, None) };
                let id_len = get_u32(at)? as u16;
                let name_len = get_u32(at)? as u16;
                let name_off = name_off_opt.unwrap_or(id_off + u32::from(id_len));
                last_off = name_off + u32::from(name_len);
                llat = llat.wrapping_add(get_i32(at)?);
                llon = llon.wrapping_add(get_i32(at)?);
                if flags & 8 != 0 {
                    ldet = get_u32(at)?;
                }
                if flags & 16 != 0 {
                    lico = get_u32(at)?;
                }
                if flags & 32 != 0 {
                    lcat = get_u32(at)?;
                }
                let info = if flags & 4 != 0 { get_u32(at)? } else { 0 };
                let prominence = if flags & 2 != 0 { get_u8(at)? } else { 0 };
                if flags & 64 != 0 {
                    ltag = get_u32(at)?;
                }
                anyhow::ensure!(
                    (id_off as usize) + (id_len as usize) <= text.len()
                        && (name_off as usize) + (name_len as usize) <= text.len()
                        && (ldet as usize) < pool.len()
                        && (lico as usize) < pool.len()
                        && (lcat as usize) < pool.len()
                        && (info as usize) < pool.len()
                        && (ltag as usize) < pool.len(),
                    "near: row out of bounds"
                );
                rows.push(CompactRow {
                    poi: flags & 1 != 0,
                    id_off,
                    id_len,
                    name_off,
                    name_len,
                    detail: ldet,
                    pos: LatLon { lat: llat, lon: llon },
                    icon: lico,
                    category: lcat,
                    info,
                    prominence,
                    tag: ltag,
                });
            }
            Ok(rows)
        };
        let houses = get_rows(&mut at)?;
        let n_pts = get_u32(&mut at)? as usize;
        let mut points = Vec::with_capacity(n_pts);
        let (mut llat, mut llon, mut ls) = (0i32, 0i32, 0i32);
        for _ in 0..n_pts {
            llat = llat.wrapping_add(get_i32(&mut at)?);
            llon = llon.wrapping_add(get_i32(&mut at)?);
            ls = ls.wrapping_add(get_i32(&mut at)?);
            points.push((LatLon { lat: llat, lon: llon }, ls as u32));
        }
        let streets = get_rows(&mut at)?;
        let place_rows = get_rows(&mut at)?;
        let n_places = place_rows.len();
        anyhow::ensure!(at + n_places <= data.len(), "near: truncated classes");
        let places = place_rows.into_iter().zip(&data[at..at + n_places]).map(|(r, &c)| (r, c)).collect();
        at += n_places;
        let extras = get_rows(&mut at)?;
        anyhow::ensure!(at == data.len(), "near: trailing bytes");
        Ok(Near { text, pool, houses, points, streets, places, extras })
    }
}

#[derive(Serialize, Deserialize)]
pub struct NearCatalog {
    /// Zoom-0 cells (5.5 km × 5.7 km), used by `kinds/{y}_{x}` and as quadtree roots.
    cells: BTreeSet<Cell>,
    /// Sorted leaf cells `(z, y, x)` (`z = 0..=3`) of the adaptive `near/{z}_{y}_{x}` quadtree.
    near_cells: Vec<NearCell>,
    origin: LatLon,
    sources: Vec<String>,
}

impl SearchIndex {
    pub fn near(&self, mut write: impl FnMut(&str, &Near) -> anyhow::Result<()>) -> anyhow::Result<NearCatalog> {
        #[derive(Default)]
        struct Ids {
            houses: Vec<u32>,
            points: Vec<u32>,
            places: Vec<u32>,
            extras: Vec<u32>,
        }
        impl Ids {
            fn len(&self) -> usize {
                self.houses.len() + self.points.len() + self.places.len() + self.extras.len()
            }
        }
        let mut root_cells = BTreeMap::<Cell, Ids>::new();
        for h in 0..self.h_hn.len() {
            root_cells.entry(cell_of(self.house_pos(h))).or_default().houses.push(h as u32);
        }
        for i in 0..self.sp_lat.len() {
            root_cells
                .entry(cell_of(LatLon { lat: self.sp_lat[i], lon: self.sp_lon[i] }))
                .or_default()
                .points
                .push(i as u32);
        }
        for d in (0..self.doc_count()).filter(|&d| self.kind[d] == KIND_POI) {
            root_cells.entry(cell_of(self.doc_pos(d))).or_default().places.push(d as u32);
        }
        for u in 0..self.more.u_code.len() {
            root_cells
                .entry(cell_of(LatLon { lat: self.more.u_lat[u], lon: self.more.u_lon[u] }))
                .or_default()
                .extras
                .push(u as u32);
        }
        let kinds_cells: BTreeSet<Cell> = root_cells.keys().copied().collect();
        let mut leaves = Vec::<(NearCell, Ids)>::new();
        let mut queue: Vec<(NearCell, Ids)> =
            root_cells.into_iter().map(|((y, x), ids)| ((0u8, y, x), ids)).collect();
        while let Some((cell @ (z, _, _), ids)) = queue.pop() {
            if z < MAX_Z && ids.len() > SPLIT_AT {
                let nz = z + 1;
                let mut kids = BTreeMap::<NearCell, Ids>::new();
                for h in ids.houses {
                    kids.entry(near_cell_of(self.house_pos(h as usize), nz)).or_default().houses.push(h);
                }
                for i in ids.points {
                    let p = LatLon { lat: self.sp_lat[i as usize], lon: self.sp_lon[i as usize] };
                    kids.entry(near_cell_of(p, nz)).or_default().points.push(i);
                }
                for d in ids.places {
                    kids.entry(near_cell_of(self.doc_pos(d as usize), nz)).or_default().places.push(d);
                }
                for u in ids.extras {
                    let p = LatLon { lat: self.more.u_lat[u as usize], lon: self.more.u_lon[u as usize] };
                    kids.entry(near_cell_of(p, nz)).or_default().extras.push(u);
                }
                queue.extend(kids);
            } else {
                leaves.push((cell, ids));
            }
        }
        leaves.sort_unstable_by_key(|x| x.0);
        let mut near_cells = Vec::with_capacity(leaves.len());
        for (cell, ids) in &leaves {
            near_cells.push(*cell);
            let mut b = NearBuilder::new();
            b.near.houses = ids.houses.iter().map(|&h| b.row(self.house_hit(h, 0.0))).collect();
            let mut at = FxHashMap::default();
            for &i in &ids.points {
                let d = self.street_doc[self.sp_street[i as usize] as usize];
                if d == NONE {
                    continue;
                }
                let s = *at.entry(d).or_insert_with(|| {
                    let row = b.row(self.doc_hit(d, 0.0));
                    b.near.streets.push(row);
                    b.near.streets.len() as u32 - 1
                });
                b.near.points.push((LatLon { lat: self.sp_lat[i as usize], lon: self.sp_lon[i as usize] }, s));
            }
            b.near.places = ids
                .places
                .iter()
                .map(|&d| (b.row(self.doc_hit(d, 0.0)), (self.cat[d as usize] >> 12) as u8))
                .collect();
            b.near.extras = ids.extras.iter().map(|&u| b.row(self.extra_hit(u as usize, 0.0))).collect();
            write(&file_of(*cell), &b.near)?;
        }
        Ok(NearCatalog {
            cells: kinds_cells,
            near_cells,
            origin: LatLon { lat: self.dgrid.lat0, lon: self.dgrid.lon0 },
            sources: self.sources.clone(),
        })
    }
}

struct LazyNear {
    raw: Mutex<Option<(Box<[u8]>, fn(&[u8]) -> anyhow::Result<Near>)>>,
    ready: OnceLock<Option<Near>>,
}
impl LazyNear {
    fn ready(near: Near) -> Self {
        let ready = OnceLock::new();
        let _ = ready.set(Some(near));
        Self { raw: Mutex::new(None), ready }
    }
    fn raw(bytes: Box<[u8]>, decode: fn(&[u8]) -> anyhow::Result<Near>) -> Self {
        Self { raw: Mutex::new(Some((bytes, decode))), ready: OnceLock::new() }
    }
    #[inline]
    fn get(&self) -> Option<&Near> {
        self.ready
            .get_or_init(|| {
                let (bytes, decode) = self.raw.lock().unwrap().take()?;
                decode(&bytes).ok()
            })
            .as_ref()
    }
}

/// `SearchIndex::reverse` and `resolve` over the squares that are loaded.
pub struct NearPlaces {
    catalog: NearCatalog,
    /// Internal quadtree nodes that have at least one leaf descendant.
    internal: FxHashSet<NearCell>,
    have: FxHashMap<NearCell, LazyNear>,
    kinds: FxHashMap<Cell, Kinds>,
    order: Vec<NearCell>,
    ground: Arc<Ground>,
}
const KEPT: usize = 48;

impl NearPlaces {
    pub fn new(catalog: NearCatalog, ground: Arc<Ground>) -> Self {
        let mut internal = FxHashSet::default();
        for &(mut z, mut y, mut x) in &catalog.near_cells {
            while z > 0 {
                z -= 1;
                y = y.div_euclid(2);
                x = x.div_euclid(2);
                if !internal.insert((z, y, x)) {
                    break;
                }
            }
        }
        NearPlaces {
            catalog,
            internal,
            kinds: Default::default(),
            have: Default::default(),
            order: Vec::new(),
            ground,
        }
    }
    pub fn sources(&self) -> &[String] {
        &self.catalog.sources
    }
    fn parse_cell(&self, file: &str) -> Option<NearCell> {
        let rest = file.strip_prefix("near/")?;
        let mut it = rest.split('_');
        let (Some(z), Some(y), Some(x), None) = (it.next(), it.next(), it.next(), it.next()) else { return None };
        let cell = (z.parse::<u8>().ok()?, y.parse::<i32>().ok()?, x.parse::<i32>().ok()?);
        self.catalog.near_cells.binary_search(&cell).ok().map(|_| cell)
    }
    pub fn add(&mut self, file: &str, near: Near) {
        if let Some(cell) = self.parse_cell(file) {
            if self.have.insert(cell, LazyNear::ready(near)).is_none() {
                self.order.push(cell);
            }
        }
    }
    pub fn add_raw(&mut self, file: &str, bytes: Box<[u8]>, decode: fn(&[u8]) -> anyhow::Result<Near>) {
        if let Some(cell) = self.parse_cell(file) {
            if !self.have.contains_key(&cell) {
                self.have.insert(cell, LazyNear::raw(bytes, decode));
                self.order.push(cell);
            }
        }
    }
    /// Between two questions: keeps the squares added last.
    pub fn trim(&mut self) {
        // Never evict a partial set between rounds of the same query.
        if self.kinds.len() > 10 {
            self.kinds.clear();
        }
        for c in self.order.drain(..self.order.len().saturating_sub(KEPT)) {
            self.have.remove(&c);
        }
    }
    /// Collect all leaf cells touching `b`.
    pub fn leaves_in(&self, b: &BBox, out: &mut Vec<NearCell>) {
        if b.min.lat > b.max.lat || b.min.lon > b.max.lon {
            return;
        }
        let ((y0, x0), (y1, x1)) = (cell_of(b.min), cell_of(b.max));
        let mut stack = Vec::new();
        for y in y0..=y1 {
            for x in x0..=x1 {
                if self.catalog.cells.contains(&(y, x)) {
                    stack.push((0u8, y, x));
                }
            }
        }
        while let Some(c @ (z, cy, cx)) = stack.pop() {
            if self.catalog.near_cells.binary_search(&c).is_ok() {
                out.push(c);
            } else if z < MAX_Z && self.internal.contains(&c) {
                let nz = z + 1;
                let (sy, sx) = (CELL.0 >> nz, CELL.1 >> nz);
                for dy in 0..=1 {
                    let ny = cy * 2 + dy;
                    let lat0 = ny * sy;
                    let lat1 = lat0 + sy - 1;
                    if b.max.lat < lat0 || b.min.lat > lat1 {
                        continue;
                    }
                    for dx in 0..=1 {
                        let nx = cx * 2 + dx;
                        let lon0 = nx * sx;
                        let lon1 = lon0 + sx - 1;
                        if b.max.lon < lon0 || b.min.lon > lon1 {
                            continue;
                        }
                        stack.push((nz, ny, nx));
                    }
                }
            }
        }
        out.sort_unstable();
    }
    /// Collect file names (`near/{z}_{y}_{x}`) of unloaded leaf cells touching `b`.
    pub fn missing_in(&self, b: &BBox, out: &mut Vec<String>) {
        let mut cells = Vec::new();
        self.leaves_in(b, &mut cells);
        for c in cells {
            if !self.have.contains_key(&c) {
                out.push(file_of(c));
            }
        }
    }
    /// The squares that touch `b`, or `None` while one of them is missing.
    fn around(&self, b: &BBox) -> Option<Vec<&Near>> {
        let mut cells = Vec::new();
        self.leaves_in(b, &mut cells);
        let (mut out, mut whole) = (Vec::with_capacity(cells.len()), true);
        for c in cells {
            match self.have.get(&c).and_then(LazyNear::get) {
                Some(n) => out.push(n),
                None => {
                    self.ground.want(file_of(c));
                    whole = false;
                }
            }
        }
        whole.then_some(out)
    }
    /// `near`: where the place was when its id was given out.
    pub fn resolve(&self, id: &str, near: Option<LatLon>) -> Option<Hit> {
        let Some(near) = near else {
            self.ground.want(OUTSIDE_COVERAGE.into());
            return None;
        };
        let find_in = |cells: &[&Near]| {
            cells.iter().find_map(|n| {
                n.houses
                    .iter()
                    .chain(&n.streets)
                    .chain(n.places.iter().map(|p| &p.0))
                    .chain(&n.extras)
                    .find(|r| n.id_of(r) == id)
                    .map(|r| n.hit(r, 0.0))
            })
        };
        let cells = self.around(&BBox { min: near, max: near })?;
        if let Some(hit) = find_in(&cells) {
            return Some(hit);
        }
        // Handle slight coordinate jitter across an adaptive tile edge.
        let wide = self.around(&BBox::around(near, 100.0))?;
        if let Some(hit) = find_in(&wide) {
            return Some(hit);
        }
        self.ground.want(OUTSIDE_COVERAGE.into());
        None
    }
    pub fn reverse(&self, pos: LatLon) -> Option<Hit> {
        if pos.is_none() {
            return None;
        }
        fn first<'a, T>(
            it: impl Iterator<Item = (&'a Near, &'a T)>,
            max: f32,
            dist: impl Fn(&T) -> f32,
        ) -> Option<(&'a Near, &'a T, f32)> {
            it.fold(None, |best: Option<(&'a Near, &'a T, f32)>, (n, x)| {
                let d = dist(x);
                if d < best.map_or(max, |b| b.2) {
                    Some((n, x, d))
                } else {
                    best
                }
            })
        }
        let (nr, cells) = (super::Near::new(pos), self.around(&BBox::around(pos, 160.0))?);
        let house = first(
            cells.iter().flat_map(|n| n.houses.iter().map(move |r| (*n, r))),
            60.0,
            |r| nr.dist(r.pos.lat, r.pos.lon),
        );
        let max = house.map_or(30.0, |h| h.2.min(30.0));
        let named = |n: &Near, r: &CompactRow| {
            let k = n.tag_of(r).split(':').next().unwrap_or("");
            !k.is_empty() && !NOT_PLACES.contains(&k)
        };
        let at = cells.iter().flat_map(|n| {
            n.places.iter().filter(move |(r, class)| *class == CLASS_POI && named(n, r)).map(move |p| (*n, &p.0))
        });
        if let Some((n, r, d)) = first(at, max.next_up(), |r| nr.dist(r.pos.lat, r.pos.lon)) {
            return Some(n.hit(r, d));
        }
        if let Some((n, r, d)) = house {
            return Some(n.hit(r, d));
        }
        let street = cells.iter().flat_map(|n| n.points.iter().map(move |p| (*n, p))).fold(
            None,
            |best: Option<(&Near, &CompactRow, f32)>, (n, (p, s))| {
                let d = nr.dist(p.lat, p.lon);
                if d < best.map_or(150.0, |b| b.2) {
                    Some((n, &n.streets[*s as usize], d))
                } else {
                    best
                }
            },
        );
        if let Some((n, r, d)) = street {
            return Some(Hit { pos, ..n.hit(r, d) });
        }
        // far from any house: the squares of the index's own grid, ring by ring, as far as it looks
        let o = self.catalog.origin;
        let grid = |p: &LatLon| ((p.lat - o.lat).div_euclid(DOC_CELL.0), (p.lon - o.lon).div_euclid(DOC_CELL.1));
        let (cy, cx) = grid(&pos);
        let mut best: Option<(&Near, &CompactRow, f32)> = None;
        for r in 0..=10 {
            let far = BBox {
                min: LatLon { lat: o.lat + (cy - r) * DOC_CELL.0, lon: o.lon + (cx - r) * DOC_CELL.1 },
                max: LatLon { lat: o.lat + (cy + r + 1) * DOC_CELL.0, lon: o.lon + (cx + r + 1) * DOC_CELL.1 },
            };
            for (n, (row, class)) in self.around(&far)?.into_iter().flat_map(|n| n.places.iter().map(move |p| (n, p)))
            {
                let (y, x) = grid(&row.pos);
                if (y - cy).abs().max((x - cx).abs()) != r {
                    continue;
                }
                let eff = nr.dist(row.pos.lat, row.pos.lon)
                    * if *class == CLASS_PLACE_MAJOR || *class == CLASS_PLACE_MINOR { 0.4 } else { 1.0 };
                if eff < best.map_or(f32::MAX, |b| b.2) {
                    best = Some((n, row, eff));
                }
            }
            if best.is_some_and(|b| b.2 < r as f32 * 450.0 * 0.4) {
                break;
            }
        }
        best.map(|(n, r, _)| n.hit(r, nr.dist(r.pos.lat, r.pos.lon)))
    }
}
/// Terminal result when no local tile can supply this answer.
pub const OUTSIDE_COVERAGE: &str = "!outside-coverage";
