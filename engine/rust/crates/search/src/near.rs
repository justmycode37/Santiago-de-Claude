//! What is where, in squares: the name of a point of the map, and places by their id, without the whole index.
use super::*;
use kante_core::flat::{Aside, Strs};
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

/// A `Near` as it is kept: a few arrays, in which each text is there once.
#[derive(Serialize, Deserialize)]
struct Kept {
    /// Houses, streets, places, places found by kind alone; `ends`: where the first three of these end.
    rows: Arr<KeptRow>,
    ends: [u32; 3],
    points: Arr<Point>,
    texts: Strs,
}
#[derive(Clone, Copy, Serialize, Deserialize)]
#[repr(C)]
struct KeptRow {
    pos: LatLon,
    /// id, name, detail, icon, category, info, tag
    texts: [u32; 7],
    /// `NO_PROMINENCE`: none.
    prominence: u16,
    poi: u8,
    class: u8,
}
#[derive(Clone, Copy, Serialize, Deserialize)]
#[repr(C)]
struct Point {
    pos: LatLon,
    street: u32,
}
kante_core::flat_struct!(KeptRow: LatLon, [u32; 7], u16, u8, u8);
kante_core::flat_struct!(Point: LatLon, u32);
const NO_PROMINENCE: u16 = u16::MAX;

impl Kept {
    fn of(near: &Near) -> Kept {
        let (mut texts, mut at) = (Strs::new(), FxHashMap::<&str, u32>::default());
        let mut text = |s| {
            *at.entry(s).or_insert_with(|| {
                texts.push(s);
                texts.len() as u32 - 1
            })
        };
        let (houses, streets, extras) = (near.houses.iter(), near.streets.iter(), near.extras.iter());
        let rows: Vec<KeptRow> = houses
            .chain(streets)
            .map(|r| (r, 0))
            .chain(near.places.iter().map(|(r, class)| (r, *class)))
            .chain(extras.map(|r| (r, 0)))
            .map(|(r, class)| KeptRow {
                pos: r.pos,
                texts: [&r.id, &r.name, &r.detail, &r.icon, &r.category, &r.info, &r.tag].map(|s| text(s.as_str())),
                prominence: r.prominence.map_or(NO_PROMINENCE, u16::from),
                poi: r.poi.into(),
                class,
            })
            .collect();
        let (houses, streets) = (near.houses.len(), near.streets.len());
        let points: Vec<Point> = near.points.iter().map(|&(pos, street)| Point { pos, street }).collect();
        Kept {
            rows: rows.into(),
            ends: [houses, houses + streets, houses + streets + near.places.len()].map(|n| n as u32),
            points: points.into(),
            texts,
        }
    }
    fn some(&self, rows: std::ops::Range<usize>) -> impl Iterator<Item = Place<'_>> {
        self.rows[rows].iter().map(|row| Place { row, texts: &self.texts })
    }
    fn houses(&self) -> impl Iterator<Item = Place<'_>> {
        self.some(0..self.ends[0] as usize)
    }
    fn places(&self) -> impl Iterator<Item = Place<'_>> {
        self.some(self.ends[1] as usize..self.ends[2] as usize)
    }
    /// `None`: a file that says of a point that it is along a street which is not there.
    fn street(&self, n: u32) -> Option<Place<'_>> {
        let at = self.ends[0].checked_add(n).filter(|&at| at < self.ends[1])?;
        Some(Place { row: &self.rows[at as usize], texts: &self.texts })
    }
}
#[derive(Clone, Copy)]
struct Place<'a> {
    row: &'a KeptRow,
    texts: &'a Strs,
}
impl Place<'_> {
    fn text(&self, n: usize) -> &str {
        &self.texts[self.row.texts[n] as usize]
    }
    fn id(&self) -> &str {
        self.text(0)
    }
    fn tag(&self) -> &str {
        self.text(6)
    }
    fn hit(&self, score: f32) -> Hit {
        let text = |n| self.text(n).to_owned();
        Hit {
            kind: if self.row.poi != 0 { HitKind::Poi } else { HitKind::Address },
            id: text(0),
            name: text(1),
            detail: text(2),
            pos: self.row.pos,
            station: None,
            score,
            icon: text(3),
            category: text(4),
            info: PoiInfo::decode(self.text(5)).map(Box::new),
            prominence: u8::try_from(self.row.prominence).ok(),
            tag: text(6),
        }
    }
}

#[derive(Serialize, Deserialize)]
pub struct NearCatalog {
    cells: BTreeSet<Cell>,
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
            cells: cells.into_keys().collect(),
            origin: LatLon { lat: self.dgrid.lat0, lon: self.dgrid.lon0 },
            sources: self.sources.clone(),
        })
    }
}

/// `SearchIndex::reverse` and `resolve` over the squares that are loaded.
pub struct NearPlaces {
    catalog: NearCatalog,
    have: FxHashMap<Cell, Kept>,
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
    /// `aside`: where it lies.
    pub fn add(&mut self, file: &str, near: Near, aside: &Aside) {
        if let Some(&cell) = self.catalog.cells.iter().find(|&&c| file_of(c) == file) {
            if self.have.insert(cell, aside.keep(Kept::of(&near))).is_none() {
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
    fn around(&self, b: &BBox) -> Option<Vec<&Kept>> {
        let ((y0, x0), (y1, x1)) = (cell_of(b.min), cell_of(b.max));
        let cells = (y0..=y1).flat_map(|y| (x0..=x1).map(move |x| (y, x))).filter(|c| self.catalog.cells.contains(c));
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
        let row = cells.iter().flat_map(|n| n.some(0..n.rows.len())).find(|r| r.id() == id);
        if row.is_none() {
            self.ground.want(ELSEWHERE.into());
        }
        row.map(|r| r.hit(0.0))
    }
    pub fn reverse(&self, pos: LatLon) -> Option<Hit> {
        if pos.is_none() {
            return None;
        }
        fn first<'a>(
            it: impl Iterator<Item = Place<'a>>,
            max: f32,
            dist: impl Fn(LatLon) -> f32,
        ) -> Option<(Place<'a>, f32)> {
            it.fold(None, |best: Option<(Place<'a>, f32)>, x| {
                let d = dist(x.row.pos);
                if d < best.map_or(max, |b| b.1) {
                    Some((x, d))
                } else {
                    best
                }
            })
        }
        let (nr, cells) = (super::Near::new(pos), self.around(&BBox::around(pos, 160.0))?);
        let dist = |p: LatLon| nr.dist(p.lat, p.lon);
        let house = first(cells.iter().flat_map(|n| n.houses()), 60.0, dist);
        let max = house.map_or(30.0, |h| h.1.min(30.0));
        let named = |r: &Place<'_>| {
            let k = r.tag().split(':').next().unwrap_or("");
            !k.is_empty() && !NOT_PLACES.contains(&k)
        };
        let at = cells.iter().flat_map(|n| n.places()).filter(|r| r.row.class == CLASS_POI && named(r));
        // the first of those nearest: `<=` for the limit, `<` among them
        if let Some((r, d)) = first(at, max.next_up(), dist) {
            return Some(r.hit(d));
        }
        if let Some((r, d)) = house {
            return Some(r.hit(d));
        }
        let street = cells.iter().flat_map(|n| n.points.iter().map(move |p| (n, p))).fold(
            None,
            |best: Option<(&Kept, u32, f32)>, (n, p)| {
                let d = dist(p.pos);
                if d < best.map_or(150.0, |b| b.2) {
                    Some((n, p.street, d))
                } else {
                    best
                }
            },
        );
        let street = street.and_then(|(n, s, d)| Some((n.street(s)?, d)));
        if let Some((r, d)) = street {
            return Some(Hit { pos, ..r.hit(d) });
        }
        // far from any house: the squares of the index's own grid, ring by ring, as far as it looks
        let o = self.catalog.origin;
        let grid = |p: &LatLon| ((p.lat - o.lat).div_euclid(DOC_CELL.0), (p.lon - o.lon).div_euclid(DOC_CELL.1));
        let (cy, cx) = grid(&pos);
        let mut best: Option<(Place<'_>, f32)> = None;
        for r in 0..=10 {
            let far = BBox {
                min: LatLon { lat: o.lat + (cy - r) * DOC_CELL.0, lon: o.lon + (cx - r) * DOC_CELL.1 },
                max: LatLon { lat: o.lat + (cy + r + 1) * DOC_CELL.0, lon: o.lon + (cx + r + 1) * DOC_CELL.1 },
            };
            for place in self.around(&far)?.iter().flat_map(|n| n.places()) {
                let (row, class) = (place.row, place.row.class);
                let (y, x) = grid(&row.pos);
                if (y - cy).abs().max((x - cx).abs()) != r {
                    continue;
                }
                let eff = nr.dist(row.pos.lat, row.pos.lon)
                    * if class == CLASS_PLACE_MAJOR || class == CLASS_PLACE_MINOR { 0.4 } else { 1.0 };
                if eff < best.map_or(f32::MAX, |b| b.1) {
                    best = Some((place, eff));
                }
            }
            if best.is_some_and(|b| b.1 < r as f32 * 450.0 * 0.4) {
                break;
            }
        }
        best.map(|(r, _)| r.hit(dist(r.row.pos)))
    }
}
/// Wanted where only the server can tell.
pub const ELSEWHERE: &str = "server";

#[cfg(test)]
mod tests {
    use super::*;

    fn row(id: &str, pos: (i32, i32), poi: bool, tag: &str) -> Row {
        let text = |s: &str| s.to_owned();
        Row {
            poi,
            id: text(id),
            name: format!("name of {id}"),
            detail: text("Bern"),
            pos: LatLon { lat: 469_480_000 + pos.0, lon: 74_390_000 + pos.1 },
            icon: text("house"),
            category: text(""),
            info: text(""),
            prominence: poi.then_some(7),
            tag: text(tag),
        }
    }
    #[test]
    fn what_is_kept_says_the_same() {
        let near = Near {
            houses: vec![row("h1", (0, 0), false, ""), row("h2", (4_000, 0), false, "")],
            points: vec![(row("", (30_000, 0), false, "").pos, 1), (row("", (60_000, 0), false, "").pos, 9)],
            streets: vec![row("s1", (0, 9_000), false, ""), row("s2", (0, 8_000), false, "")],
            places: vec![(row("p1", (4_100, 0), true, "amenity:cafe"), CLASS_POI)],
            extras: vec![row("x1", (0, 1), true, "amenity:bench")],
        };
        let of = |r: &Row| cell_of(r.pos);
        let cell = of(&near.houses[0]);
        assert!([&near.houses[1], &near.places[0].0, &near.streets[0]].iter().all(|r| of(r) == cell));
        let folder = std::env::temp_dir().join(format!("kante-near-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        for aside in [Aside::default(), Aside::new(Some(&folder))] {
            let catalog = NearCatalog { cells: [cell].into(), origin: LatLon { lat: 0, lon: 0 }, sources: Vec::new() };
            let mut places = NearPlaces::new(catalog, Arc::new(Ground::new([])));
            let again = Near {
                houses: near.houses.clone(),
                points: near.points.clone(),
                streets: near.streets.clone(),
                places: near.places.clone(),
                extras: near.extras.clone(),
            };
            places.add(&file_of(cell), again, &aside);
            for r in near.houses.iter().chain(&near.streets).chain(&near.extras).chain(near.places.iter().map(|p| &p.0))
            {
                let h = places.resolve(&r.id, Some(r.pos)).unwrap();
                let poi = h.kind == HitKind::Poi;
                assert_eq!((&h.id, &h.name, &h.detail, h.pos, poi), (&r.id, &r.name, &r.detail, r.pos, r.poi));
                assert_eq!((&h.icon, &h.category, h.prominence, &h.tag), (&r.icon, &r.category, r.prominence, &r.tag));
            }
            let at = |lat: i32| places.reverse(row("", (lat, 0), false, "").pos).map(|h| h.id);
            assert_eq!(at(10).as_deref(), Some("h1"));
            assert_eq!(at(4_090).as_deref(), Some("p1"));
            assert_eq!(at(30_010).as_deref(), Some("s2"));
        }
        std::fs::remove_dir_all(folder).unwrap();
    }
}
