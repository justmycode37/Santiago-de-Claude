//! What is where, in squares: the name of a point of the map, and places by their id, without the whole index.
use super::*;
use kante_core::Ground;
use std::collections::{BTreeMap, BTreeSet};
use std::sync::Arc;

type Cell = (i32, i32);
/// 5.5 km by 5.7 km.
const CELL: (i32, i32) = (500_000, 750_000);
fn cell_of(p: LatLon) -> Cell {
    (p.lat.div_euclid(CELL.0), p.lon.div_euclid(CELL.1))
}
pub fn file_of((y, x): Cell) -> String {
    format!("near/{y}_{x}")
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

/// Houses, points along streets (and the streets they are of), places with their class, places found by kind alone.
#[derive(Default, Serialize, Deserialize)]
pub struct Near {
    houses: Vec<Row>,
    points: Vec<(LatLon, u32)>,
    streets: Vec<Row>,
    places: Vec<(Row, u8)>,
    extras: Vec<Row>,
}

pub struct NearCatalog {
    cells: kante_core::flat::Arr<[i32; 2]>,
    origin: LatLon,
    sources: Vec<String>,
}

impl NearCatalog {
    pub fn from_mapped(cells: kante_core::flat::Arr<[i32; 2]>, origin: LatLon, sources: Vec<String>) -> Self {
        NearCatalog { cells, origin, sources }
    }
    pub fn to_mapped(&self) -> (&kante_core::flat::Arr<[i32; 2]>, LatLon, &[String]) {
        (&self.cells, self.origin, &self.sources)
    }
}

impl Serialize for NearCatalog {
    fn serialize<S: serde::Serializer>(&self, s: S) -> std::result::Result<S::Ok, S::Error> {
        use serde::ser::{SerializeSeq, SerializeStruct};
        struct Cells<'a>(&'a [[i32; 2]]);
        impl Serialize for Cells<'_> {
            fn serialize<S: serde::Serializer>(&self, s: S) -> std::result::Result<S::Ok, S::Error> {
                let mut seq = s.serialize_seq(Some(self.0.len()))?;
                for &[y, x] in self.0 {
                    seq.serialize_element(&(y, x))?;
                }
                seq.end()
            }
        }
        let mut st = s.serialize_struct("NearCatalog", 3)?;
        st.serialize_field("cells", &Cells(self.cells.as_slice()))?;
        st.serialize_field("origin", &self.origin)?;
        st.serialize_field("sources", &self.sources)?;
        st.end()
    }
}

impl<'de> Deserialize<'de> for NearCatalog {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> std::result::Result<Self, D::Error> {
        #[derive(Deserialize)]
        struct Wire {
            cells: BTreeSet<Cell>,
            origin: LatLon,
            sources: Vec<String>,
        }
        let w = Wire::deserialize(d)?;
        Ok(NearCatalog {
            cells: w.cells.into_iter().map(|(y, x)| [y, x]).collect(),
            origin: w.origin,
            sources: w.sources,
        })
    }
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
        let mut cells = BTreeMap::<Cell, Ids>::new();
        for h in 0..self.h_hn.len() {
            cells.entry(cell_of(self.house_pos(h))).or_default().houses.push(h as u32);
        }
        for i in 0..self.sp_lat.len() {
            cells
                .entry(cell_of(LatLon { lat: self.sp_lat[i], lon: self.sp_lon[i] }))
                .or_default()
                .points
                .push(i as u32);
        }
        for d in (0..self.doc_count()).filter(|&d| self.kind[d] == KIND_POI) {
            cells.entry(cell_of(self.doc_pos(d))).or_default().places.push(d as u32);
        }
        for u in 0..self.more.u_code.len() {
            cells
                .entry(cell_of(LatLon { lat: self.more.u_lat[u], lon: self.more.u_lon[u] }))
                .or_default()
                .extras
                .push(u as u32);
        }
        for (&cell, ids) in &cells {
            let mut near = Near {
                houses: ids.houses.iter().map(|&h| Row::of(self.house_hit(h, 0.0))).collect(),
                ..Default::default()
            };
            let mut at = FxHashMap::default();
            for &i in &ids.points {
                let d = self.street_doc[self.sp_street[i as usize] as usize];
                if d == NONE {
                    continue;
                }
                let s = *at.entry(d).or_insert_with(|| {
                    near.streets.push(Row::of(self.doc_hit(d, 0.0)));
                    near.streets.len() as u32 - 1
                });
                near.points.push((LatLon { lat: self.sp_lat[i as usize], lon: self.sp_lon[i as usize] }, s));
            }
            near.places = ids
                .places
                .iter()
                .map(|&d| (Row::of(self.doc_hit(d, 0.0)), (self.cat[d as usize] >> 12) as u8))
                .collect();
            near.extras = ids.extras.iter().map(|&u| Row::of(self.extra_hit(u as usize, 0.0))).collect();
            write(&file_of(cell), &near)?;
        }
        Ok(NearCatalog {
            cells: cells.into_keys().map(|(y, x)| [y, x]).collect(),
            origin: LatLon { lat: self.dgrid.lat0, lon: self.dgrid.lon0 },
            sources: self.sources.clone(),
        })
    }
}

/// `SearchIndex::reverse` and `resolve` over the squares that are loaded.
pub struct NearPlaces {
    catalog: NearCatalog,
    have: FxHashMap<Cell, Near>,
    order: Vec<Cell>,
    ground: Arc<Ground>,
}
const KEPT: usize = 10;

impl NearPlaces {
    pub fn new(catalog: NearCatalog, ground: Arc<Ground>) -> Self {
        NearPlaces { catalog, have: Default::default(), order: Vec::new(), ground }
    }
    pub fn sources(&self) -> &[String] {
        &self.catalog.sources
    }
    pub fn add(&mut self, file: &str, near: Near) {
        if let Some(&[y, x]) = self.catalog.cells.iter().find(|&&[y, x]| file_of((y, x)) == file) {
            let cell = (y, x);
            if self.have.insert(cell, near).is_none() {
                self.order.push(cell);
            }
        }
    }
    /// Between two questions: keeps the squares added last.
    pub fn trim(&mut self) {
        for c in self.order.drain(..self.order.len().saturating_sub(KEPT)) {
            self.have.remove(&c);
        }
    }
    /// The squares that touch `b`, or `None` while one of them is missing.
    fn around(&self, b: &BBox) -> Option<Vec<&Near>> {
        let ((y0, x0), (y1, x1)) = (cell_of(b.min), cell_of(b.max));
        let cells = (y0..=y1)
            .flat_map(|y| (x0..=x1).map(move |x| (y, x)))
            .filter(|&(y, x)| self.catalog.cells.binary_search(&[y, x]).is_ok());
        let (mut out, mut whole) = (Vec::new(), true);
        for c in cells {
            match self.have.get(&c) {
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
            self.ground.want(ELSEWHERE.into());
            return None;
        };
        let cells = self.around(&BBox { min: near, max: near })?;
        let row = cells
            .iter()
            .flat_map(|n| n.houses.iter().chain(&n.streets).chain(n.places.iter().map(|p| &p.0)).chain(&n.extras))
            .find(|r| r.id == id);
        if row.is_none() {
            self.ground.want(ELSEWHERE.into());
        }
        row.map(|r| r.hit(0.0))
    }
    pub fn reverse(&self, pos: LatLon) -> Option<Hit> {
        if pos.is_none() {
            return None;
        }
        fn first<'a, T>(it: impl Iterator<Item = &'a T>, max: f32, dist: impl Fn(&T) -> f32) -> Option<(&'a T, f32)> {
            it.fold(None, |best: Option<(&T, f32)>, x| {
                let d = dist(x);
                if d < best.map_or(max, |b| b.1) {
                    Some((x, d))
                } else {
                    best
                }
            })
        }
        let (nr, cells) = (super::Near::new(pos), self.around(&BBox::around(pos, 160.0))?);
        let house = first(cells.iter().flat_map(|n| &n.houses), 60.0, |r| nr.dist(r.pos.lat, r.pos.lon));
        let max = house.map_or(30.0, |h| h.1.min(30.0));
        let named = |r: &Row| {
            let k = r.tag.split(':').next().unwrap_or("");
            !k.is_empty() && !NOT_PLACES.contains(&k)
        };
        let at = cells.iter().flat_map(|n| &n.places).filter(|(r, class)| *class == CLASS_POI && named(r));
        // the first of those nearest: `<=` for the limit, `<` among them
        if let Some((r, d)) = first(at, max.next_up(), |(r, _)| nr.dist(r.pos.lat, r.pos.lon)) {
            return Some(r.0.hit(d));
        }
        if let Some((r, d)) = house {
            return Some(r.hit(d));
        }
        let street = cells.iter().flat_map(|n| n.points.iter().map(move |p| (n, p))).fold(
            None,
            |best: Option<(&Row, f32)>, (n, (p, s))| {
                let d = nr.dist(p.lat, p.lon);
                if d < best.map_or(150.0, |b| b.1) {
                    Some((&n.streets[*s as usize], d))
                } else {
                    best
                }
            },
        );
        if let Some((r, d)) = street {
            return Some(Hit { pos, ..r.hit(d) });
        }
        // far from any house: the squares of the index's own grid, ring by ring, as far as it looks
        let o = self.catalog.origin;
        let grid = |p: &LatLon| ((p.lat - o.lat).div_euclid(DOC_CELL.0), (p.lon - o.lon).div_euclid(DOC_CELL.1));
        let (cy, cx) = grid(&pos);
        let mut best: Option<(&Row, f32)> = None;
        for r in 0..=10 {
            let far = BBox {
                min: LatLon { lat: o.lat + (cy - r) * DOC_CELL.0, lon: o.lon + (cx - r) * DOC_CELL.1 },
                max: LatLon { lat: o.lat + (cy + r + 1) * DOC_CELL.0, lon: o.lon + (cx + r + 1) * DOC_CELL.1 },
            };
            for (row, class) in self.around(&far)?.iter().flat_map(|n| &n.places) {
                let (y, x) = grid(&row.pos);
                if (y - cy).abs().max((x - cx).abs()) != r {
                    continue;
                }
                let eff = nr.dist(row.pos.lat, row.pos.lon)
                    * if *class == CLASS_PLACE_MAJOR || *class == CLASS_PLACE_MINOR { 0.4 } else { 1.0 };
                if eff < best.map_or(f32::MAX, |b| b.1) {
                    best = Some((row, eff));
                }
            }
            if best.is_some_and(|b| b.1 < r as f32 * 450.0 * 0.4) {
                break;
            }
        }
        best.map(|(r, _)| r.hit(nr.dist(r.pos.lat, r.pos.lon)))
    }
}
/// Wanted where only the server can tell.
pub const ELSEWHERE: &str = "server";
