//! Geocoder: stations, street addresses and places behind one type-ahead box.

mod query;
mod sources;
pub(crate) use kante_core::flat::Arr;
use kante_core::{BBox, LatLon, StationIdx, Timetable};
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};
pub(crate) use sources::{cats, official, osm};
use std::path::{Path, PathBuf};

pub use pictures::Pictures;
pub use sources::cats::{icon, CLASS_NATURE, CLASS_PLACE_MAJOR, CLASS_PLACE_MINOR, CLASS_POI};
pub use sources::official::{Official, PlaceStats};
pub use sources::osm::RawData;

pub const SEARCH_SCHEMA: &str = "search-v6";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum HitKind { Station, Address, Poi }

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Hit {
    pub kind: HitKind, pub id: String, pub name: String, pub detail: String,
    pub pos: LatLon, pub station: Option<StationIdx>, pub score: f32,
    #[serde(default)] pub icon: String,
    #[serde(default)] pub category: String,
    #[serde(default)] pub info: Option<Box<PoiInfo>>,
    #[serde(default)] pub prominence: Option<u8>,
    #[serde(default)] pub tag: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PoiInfo {
    #[serde(skip_serializing_if = "String::is_empty", default)] pub cuisine: String,
    #[serde(skip_serializing_if = "String::is_empty", default)] pub diet: String,
    #[serde(skip_serializing_if = "String::is_empty", default)] pub opening_hours: String,
    #[serde(skip_serializing_if = "String::is_empty", default)] pub website: String,
    #[serde(skip_serializing_if = "String::is_empty", default)] pub phone: String,
    #[serde(skip_serializing_if = "String::is_empty", default)] pub image: String,
    #[serde(skip_serializing_if = "String::is_empty", default)] pub wikidata: String,
    #[serde(skip_serializing_if = "String::is_empty", default)] pub brand_wikidata: String,
    #[serde(skip_serializing_if = "String::is_empty", default)] pub stars: String,
    #[serde(skip_serializing_if = "String::is_empty", default)] pub wheelchair: String,
    #[serde(skip_serializing_if = "String::is_empty", default)] pub logo: String,
}

impl PoiInfo {
    const FIELDS: usize = 11;
    fn fields(&self) -> [&str; Self::FIELDS] {
        [&self.cuisine, &self.diet, &self.opening_hours, &self.website, &self.phone, &self.image, &self.wikidata, &self.brand_wikidata, &self.stars, &self.wheelchair, &self.logo]
    }
    pub fn is_empty(&self) -> bool { self.fields().iter().all(|f| f.is_empty()) }
    pub(crate) fn encode(&self) -> String {
        if self.is_empty() { return String::new(); }
        let mut s = String::new();
        for (i, f) in self.fields().iter().enumerate() {
            if i > 0 { s.push('\x1f'); }
            s.extend(f.chars().map(|c| if c.is_control() { ' ' } else { c }));
        }
        s
    }
    pub(crate) fn decode(s: &str) -> Option<PoiInfo> { Self::decode_with_logos(s, None) }
    pub(crate) fn decode_with_logos(s: &str, logos: Option<&Pool>) -> Option<PoiInfo> {
        if s.is_empty() { return None; }
        let mut f = s.split('\x1f').map(str::to_string);
        let [cuisine, diet, opening_hours, website, phone, image, wikidata, brand_wikidata, stars, wheelchair, raw_logo] =
            std::array::from_fn(|_| f.next().unwrap_or_default());
        let logo = logos
            .filter(|_| !raw_logo.is_empty())
            .and_then(|pool| raw_logo.parse::<usize>().ok().filter(|&i| i < pool.len()).map(|i| pool.str(i).to_string()))
            .unwrap_or(raw_logo);
        Some(PoiInfo { cuisine, diet, opening_hours, website, phone, image, wikidata, brand_wikidata, stars, wheelchair, logo })
    }
}
fn intern_pool(map: &mut FxHashMap<Box<str>, u32>, pool: &mut Pool, s: &str) -> u32 {
    if let Some(&id) = map.get(s) { return id; }
    let id = pool.len() as u32;
    pool.push(s.as_bytes());
    map.insert(s.into(), id);
    id
}
pub(crate) struct PoiInfoInterner { logo_ids: FxHashMap<Box<str>, u32>, info_ids: FxHashMap<Box<str>, u32>, pub(crate) infos: Pool }
impl PoiInfoInterner {
    pub(crate) fn new(logos: &Pool) -> Self {
        let mut infos = Pool::new();
        infos.push(b"");
        Self { logo_ids: (0..logos.len()).map(|i| (logos.str(i).into(), i as u32)).collect(), info_ids: [(Box::from(""), 0)].into_iter().collect(), infos }
    }
    pub(crate) fn intern(&mut self, raw: &str, logos: &mut Pool) -> u32 {
        if raw.is_empty() { return 0; }
        let mut parts = [""; PoiInfo::FIELDS];
        for (slot, val) in parts.iter_mut().zip(raw.split('\x1f')) { *slot = val; }
        let logo_buf;
        if !parts[10].is_empty() {
            logo_buf = intern_pool(&mut self.logo_ids, logos, parts[10]).to_string();
            parts[10] = &logo_buf;
        }
        let Some(last) = parts.iter().rposition(|p| !p.is_empty()) else { return 0 };
        intern_pool(&mut self.info_ids, &mut self.infos, &parts[..=last].join("\x1f"))
    }
}
pub(crate) const KIND_STATION: u8 = 0;
pub(crate) const KIND_POI: u8 = 1;
pub(crate) const KIND_STREET: u8 = 2;
pub(crate) const CLS_SHIFT: u32 = 30;
pub(crate) const CLS_NAME: u32 = 0;
pub(crate) const CLS_ALT: u32 = 1;
pub(crate) const CLS_LOC: u32 = 2;
pub(crate) const MINOR: u32 = 1 << 29;
pub(crate) const ID_MASK: u32 = MINOR - 1;
pub(crate) const SOLE: u32 = 1 << 31;
pub(crate) const KEYWORD: u32 = 1 << 30;
pub(crate) const POST_MASK: u32 = !(SOLE | KEYWORD);
pub(crate) const KEYWORD_MIN_PREFIX: usize = 5;
pub(crate) const NONE: u32 = u32::MAX;
pub(crate) const LOC_NONE: u16 = u16::MAX;
pub(crate) const HOUSE_POS_OUTLIER: i16 = i16::MIN;
pub(crate) const HEAVY_MIN: usize = 6000;
pub(crate) const HEAVY_TOP: usize = 512;
pub(crate) const HEAVY_MAX_LEN: usize = 16;
pub(crate) fn prefix_sum(off: &mut [u32]) { for i in 1..off.len() { off[i] += off[i - 1]; } }

#[derive(Default, Clone, Serialize, Deserialize)]
pub(crate) struct Pool { pub off: Arr<u32>, pub bytes: Arr<u8> }
impl Pool {
    pub fn new() -> Pool { Pool { off: vec![0].into(), bytes: Vec::new().into() } }
    pub fn push(&mut self, s: &[u8]) {
        if self.off.is_empty() { self.off.push(0); }
        self.bytes.extend_from_slice(s);
        self.off.push(self.bytes.len() as u32);
    }
    #[inline] pub fn len(&self) -> usize { self.off.len().saturating_sub(1) }
    #[inline] pub fn get(&self, i: usize) -> &[u8] { &self.bytes[self.off[i] as usize..self.off[i + 1] as usize] }
    #[inline] pub fn str(&self, i: usize) -> &str { std::str::from_utf8(self.get(i)).unwrap_or("") }
    pub fn heap(&self) -> usize { self.off.len() * 4 + self.bytes.len() }
}

#[derive(Default, Clone, Serialize, Deserialize)]
pub(crate) struct Grid { pub lat0: i32, pub lon0: i32, pub dlat: i32, pub dlon: i32, pub w: i32, pub h: i32, pub off: Arr<u32>, pub items: Arr<u32> }
const SANE: (i32, i32, i32, i32) = (455_000_000, 480_500_000, 56_000_000, 108_000_000);

impl Grid {
    pub fn build(pts: &[(LatLon, u32)], dlat: i32, dlon: i32) -> Grid {
        let sane = |p: &LatLon| (SANE.0..=SANE.1).contains(&p.lat) && (SANE.2..=SANE.3).contains(&p.lon);
        let mut bb = BBox::empty();
        for (p, _) in pts.iter().filter(|(p, _)| sane(p)) { bb.extend(p); }
        if bb.min.lat > bb.max.lat { return Grid { dlat, dlon, off: vec![0].into(), ..Grid::default() }; }
        let (w, h) = ((bb.max.lon - bb.min.lon) / dlon + 1, (bb.max.lat - bb.min.lat) / dlat + 1);
        let mut off = vec![0u32; w as usize * h as usize + 1];
        let cell = |p: &LatLon| ((p.lat - bb.min.lat) / dlat) as usize * w as usize + ((p.lon - bb.min.lon) / dlon) as usize;
        for (p, _) in pts.iter().filter(|(p, _)| sane(p)) { off[cell(p) + 1] += 1; }
        prefix_sum(&mut off);
        let (mut items, mut cur) = (vec![0; *off.last().unwrap() as usize], off.clone());
        for (p, it) in pts.iter().filter(|(p, _)| sane(p)) {
            let c = cell(p);
            items[cur[c] as usize] = *it;
            cur[c] += 1;
        }
        Grid { lat0: bb.min.lat, lon0: bb.min.lon, dlat, dlon, w, h, off: off.into(), items: items.into() }
    }
    #[inline]
    pub fn xy(&self, p: LatLon) -> (i32, i32) {
        if self.dlat == 0 { return (-1, -1); }
        ((p.lon as i64 - self.lon0 as i64).div_euclid(self.dlon as i64) as i32, (p.lat as i64 - self.lat0 as i64).div_euclid(self.dlat as i64) as i32)
    }
    #[inline]
    pub fn cell(&self, x: i32, y: i32) -> &[u32] {
        if x < 0 || y < 0 || x >= self.w || y >= self.h { return &[]; }
        let c = y as usize * self.w as usize + x as usize;
        &self.items[self.off[c] as usize..self.off[c + 1] as usize]
    }
    fn heap(&self) -> usize { (self.off.len() + self.items.len()) * 4 }
}

#[derive(Default, Serialize, Deserialize)]
pub struct SearchIndex {
    pub(crate) feed_version: String, pub(crate) n_stations: u32, pub(crate) sources: Vec<String>,
    pub(crate) kind: Arr<u8>, pub(crate) stat: Arr<u8>, pub(crate) cat: Arr<u16>,
    pub(crate) lat: Arr<i32>, pub(crate) lon: Arr<i32>, pub(crate) loc: Arr<u16>, pub(crate) ext: Arr<u32>,
    pub(crate) strs: Pool, pub(crate) cats: Vec<String>, pub(crate) locs: Pool,
    pub(crate) vocab: Pool, pub(crate) vocab_rev: Arr<u32>,
    pub(crate) npost_off: Arr<u32>, pub(crate) npost: Arr<u32>,
    pub(crate) lpost_off: Arr<u32>, pub(crate) lpost: Arr<u32>,
    pub(crate) fwd_off: Arr<u32>, pub(crate) fwd: Arr<u32>,
    pub(crate) heavy_keys: Pool, pub(crate) heavy_off: Arr<u32>, pub(crate) heavy: Arr<u32>,
    pub(crate) st_ids: Vec<String>, pub(crate) st_doc: Arr<u32>, pub(crate) st_sorted: Arr<u32>,
    pub(crate) poi_code: Arr<u64>, pub(crate) poi_doc: Arr<u32>, pub(crate) poi_info: Pool, pub(crate) poi_info_id: Arr<u32>, pub(crate) poi_logos: Pool,
    pub(crate) street_doc: Arr<u32>, pub(crate) house_off: Arr<u32>,
    pub(crate) h_dpos: Arr<[i16; 2]>, pub(crate) h_ov_idx: Arr<u32>, pub(crate) h_ov_pos: Arr<LatLon>,
    pub(crate) h_hn: Arr<u32>, pub(crate) h_loc: Arr<u16>,
    pub(crate) hn_int: Arr<u32>, pub(crate) hn_raw: Pool, pub(crate) hn_key: Pool,
    pub(crate) fine: Grid, pub(crate) sp_lat: Arr<i32>, pub(crate) sp_lon: Arr<i32>, pub(crate) sp_street: Arr<u32>, pub(crate) dgrid: Grid,
    #[serde(skip)] pub(crate) more: query::More,
}

pub fn save(path: &Path, ix: &SearchIndex) -> anyhow::Result<()> { kante_core::io::save(path, SEARCH_SCHEMA, &(ix, &ix.more)) }
pub fn load(path: &Path) -> anyhow::Result<SearchIndex> {
    let (mut ix, more): (SearchIndex, query::More) = kante_core::io::load(path, SEARCH_SCHEMA)?;
    ix.more = more;
    Ok(ix)
}

#[derive(Clone, Debug, Default, Serialize)]
pub struct Stats {
    pub stations: usize, pub places: usize, pub streets: usize, pub houses: usize, pub tokens: usize,
    pub localities: usize, pub street_points: usize, pub heavy_prefixes: usize, pub heap_bytes: usize,
}

pub fn build(tt: &Timetable, pbfs: &[PathBuf], bbox: Option<BBox>) -> anyhow::Result<SearchIndex> { build_logged(tt, pbfs, bbox, &mut |_| {}) }
pub fn build_logged(tt: &Timetable, pbfs: &[PathBuf], bbox: Option<BBox>, log: &mut dyn FnMut(String)) -> anyhow::Result<SearchIndex> { build_with(tt, pbfs, bbox, &Official::default(), None, log) }
pub fn build_with(tt: &Timetable, pbfs: &[PathBuf], bbox: Option<BBox>, off: &Official, pictures: Option<&Path>, log: &mut dyn FnMut(String)) -> anyhow::Result<SearchIndex> {
    let mut raw = if pbfs.is_empty() { RawData::default() } else { osm::read_pbf(pbfs, bbox, log)? };
    let mut complete = false;
    if let Some(path) = pictures {
        match Pictures::read(path) {
            Ok(pics) => {
                let (missing, wanted) = pictures::missing(&raw, &pics);
                complete = missing == 0;
                let (photos, logos) = pictures::apply(&mut raw, &pics);
                log(format!(
                    "pictures: {photos} photos and {logos} logos from Wikidata ({} items in {}; {missing} of the {wanted} items wanted not in it{})",
                    pics.len(),
                    path.display(),
                    if complete { "" } else { ": clients look those up on Wikidata" }
                ));
            }
            Err(e) => log(format!("pictures: none from Wikidata: {e:#}")),
        }
    }
    let mut ix = build_from_raw_with(tt, raw, off, log);
    if complete { ix.sources.push("pictures".into()); }
    if pbfs.iter().any(|p| p.file_name().is_some_and(|n| n.to_string_lossy().starts_with("liechtenstein"))) { ix.sources.push("liechtenstein".into()); }
    Ok(ix)
}
fn assemble(tt: &Timetable, raw: &RawData, off: &Official, log: &mut dyn FnMut(String)) -> SearchIndex {
    let mut ix = build::assemble(tt, raw, off, log);
    query::attach_tags(&mut ix, raw, log);
    ix
}
pub fn build_from_raw(tt: &Timetable, raw: &RawData) -> SearchIndex { assemble(tt, raw, &Official::default(), &mut |_| {}) }
pub fn build_from_raw_with(tt: &Timetable, mut raw: RawData, off: &Official, log: &mut dyn FnMut(String)) -> SearchIndex {
    if !off.localities.is_empty() || !off.names.is_empty() {
        let stops: Vec<LatLon> = tt.stations.iter().map(|s| s.pos).collect();
        let st = official::add_places(&mut raw, off, &stops);
        log(format!(
            "official places: {} postcodes; {} localities ({} OpenStreetMap has); {} names ({} OpenStreetMap or the directory has)",
            st.postcodes, st.localities, st.localities_known, st.names, st.names_known
        ));
    }
    assemble(tt, &raw, off, log)
}
pub fn wikidata_wanted(pbfs: &[PathBuf], log: &mut dyn FnMut(String)) -> anyhow::Result<Vec<String>> { Ok(pictures::wanted(&osm::read_pbf(pbfs, None, log)?)) }

impl SearchIndex {
    pub fn stats(&self) -> Stats {
        let u4 = [
            &self.ext, &self.vocab_rev, &self.npost_off, &self.npost, &self.lpost_off, &self.lpost, &self.fwd_off, &self.fwd, &self.heavy_off, &self.heavy,
            &self.st_doc, &self.st_sorted, &self.poi_doc, &self.poi_info_id, &self.street_doc, &self.house_off, &self.h_ov_idx, &self.h_hn, &self.hn_int, &self.sp_street,
        ];
        let heap = self.kind.len() + self.stat.len() + (self.cat.len() + self.loc.len() + self.h_loc.len()) * 2
            + (self.lat.len() + self.lon.len() + self.sp_lat.len() + self.sp_lon.len() + self.h_dpos.len() + u4.iter().map(|v| v.len()).sum::<usize>()) * 4
            + (self.poi_code.len() + self.h_ov_pos.len()) * 8 + self.st_ids.iter().map(|s| s.len() + 24).sum::<usize>()
            + self.strs.heap() + self.locs.heap() + self.vocab.heap() + self.heavy_keys.heap() + self.poi_info.heap() + self.poi_logos.heap() + self.hn_raw.heap() + self.hn_key.heap()
            + self.fine.heap() + self.dgrid.heap() + self.more.heap();
        Stats {
            stations: self.kind.iter().filter(|&&k| k == KIND_STATION).count(),
            places: self.poi_code.len(), streets: self.street_doc.len(), houses: self.h_dpos.len(), tokens: self.vocab.len(),
            localities: self.locs.len(), street_points: self.sp_lat.len(), heavy_prefixes: self.heavy_keys.len(), heap_bytes: heap,
        }
    }
    pub fn feed_version(&self) -> &str { &self.feed_version }
    pub fn sources(&self) -> &[String] { &self.sources }
    pub fn station_count(&self) -> u32 { self.n_stations }
    pub fn doc_count(&self) -> usize { self.kind.len() }
    pub fn doc_name(&self, i: usize) -> &str { self.strs.str(i).split('\x1f').next().unwrap_or("") }
    #[inline]
    pub(crate) fn house_pos_on(&self, h: usize, base: LatLon) -> LatLon {
        let [dlat, dlon] = self.h_dpos[h];
        if dlat != HOUSE_POS_OUTLIER { LatLon { lat: base.lat + dlat as i32, lon: base.lon + dlon as i32 } }
        else { self.h_ov_pos[self.h_ov_idx.binary_search(&(h as u32)).expect("house outlier missing")] }
    }
    #[inline]
    pub(crate) fn house_pos(&self, h: usize) -> LatLon {
        if self.h_dpos[h][0] == HOUSE_POS_OUTLIER { return self.house_pos_on(h, LatLon::NONE); }
        let d = self.street_doc[self.house_off.partition_point(|&o| o <= h as u32) - 1] as usize;
        self.house_pos_on(h, LatLon { lat: self.lat[d], lon: self.lon[d] })
    }
    #[inline]
    pub(crate) fn poi_info_at(&self, rank: usize) -> Option<PoiInfo> {
        let id = *self.poi_info_id.get(rank)? as usize;
        (id != 0).then(|| PoiInfo::decode_with_logos(self.poi_info.str(id), Some(&self.poi_logos))).flatten()
    }
}
pub(crate) mod text {
    use kante_core::text::{is_mark, normalize};

    #[derive(Default, Clone)]
    pub struct Toks { pub buf: String, pub spans: Vec<(u32, u32)> }
    impl Toks {
        pub fn clear(&mut self) {
            self.buf.clear();
            self.spans.clear();
        }
        #[inline] pub fn len(&self) -> usize { self.spans.len() }
        #[inline]
        pub fn get(&self, i: usize) -> &str {
            let (a, b) = self.spans[i];
            &self.buf[a as usize..b as usize]
        }
        pub fn iter(&self) -> impl Iterator<Item = &str> { (0..self.len()).map(move |i| self.get(i)) }
        pub fn push(&mut self, t: &str) { self.push_with(|buf| buf.push_str(t)); }
        fn push_with(&mut self, f: impl FnOnce(&mut String)) {
            let a = self.buf.len() as u32;
            f(&mut self.buf);
            let b = self.buf.len() as u32;
            if b > a { self.spans.push((a, b)); }
        }
    }

    pub fn fold_word(word: &str, out: &mut String) {
        if word.as_bytes().first().is_some_and(u8::is_ascii_digit) { return out.push_str(word); }
        let mut it = word.chars().peekable();
        while let Some(c) = it.next() {
            out.push(c);
            if matches!(c, 'a' | 'o' | 'u') && it.peek() == Some(&'e') { it.next(); }
        }
    }
    fn canon_in_place(out: &mut String, start: usize) {
        let rep = match &out[start..] {
            "sankt" | "saint" => "st",
            "sainte" => "ste",
            "str" => "strasse",
            w if w.len() >= 6 && w.ends_with("str") => return out.push_str("asse"),
            _ => return,
        };
        out.truncate(start);
        out.push_str(rep);
    }
    fn prep(s: &str) -> std::borrow::Cow<'_, str> {
        const APOS: [char; 4] = ['\'', '’', '`', '´'];
        if !s.contains(APOS) { return std::borrow::Cow::Borrowed(s); }
        let chars: Vec<char> = s.chars().collect();
        let mut out = String::with_capacity(s.len());
        for (i, &c) in chars.iter().enumerate() {
            let genitive = APOS.contains(&c)
                && chars[..i].iter().rev().find(|&&p| !is_mark(p)).is_some_and(|p| p.is_alphabetic())
                && matches!(chars.get(i + 1), Some('s' | 'S'))
                && !chars.get(i + 2).is_some_and(|&n| n.is_alphanumeric() || is_mark(n));
            if !genitive { out.push(c); }
        }
        std::borrow::Cow::Owned(out)
    }
    pub fn is_minor(tok: &str) -> bool {
        matches!(
            tok,
            "de" | "du" | "des" | "la" | "le" | "les" | "l" | "d" | "der" | "die" | "das" | "den" | "dem" | "von" | "vom" | "zum" | "zur" | "am" | "an"
                | "im" | "in" | "auf" | "bei" | "of" | "the" | "di" | "del" | "della" | "dei" | "da" | "al" | "alla" | "sur" | "sous" | "en" | "et" | "und" | "e" | "a" | "ob"
        )
    }
    pub fn is_filler(tok: &str) -> bool {
        matches!(
            tok,
            "in" | "im" | "bei" | "near" | "nahe" | "pres" | "vicino" | "at" | "adresse" | "address" | "adr" | "indirizzo" | "hausnummer" | "hausnr"
                | "nr" | "no" | "numero" | "num" | "plz" | "postleitzahl" | "npa" | "cap" | "postcode" | "zip" | "code" | "postal" | "postale"
                | "ch" | "schweiz" | "suisse" | "svizzera" | "switzerland" | "svizra" | "swiss" | "gemeinde" | "commune" | "comune" | "municipality"
                | "dorf" | "village" | "villaggio" | "ort" | "ortschaft" | "localite" | "localita" | "stadt" | "ville" | "citta" | "city" | "town"
                | "quartier" | "quartiere" | "district" | "kanton" | "canton" | "cantone"
        )
    }
    fn tokenize_raw(s: &str, out: &mut Toks, skip_last_canon: bool) {
        let n = normalize(&prep(s));
        let last = if skip_last_canon { n.split(' ').filter(|w| !w.is_empty()).count().saturating_sub(1) } else { usize::MAX };
        for (i, w) in n.split(' ').filter(|w| !w.is_empty()).enumerate() {
            out.push_with(|buf| {
                let st = buf.len();
                fold_word(w, buf);
                if i != last { canon_in_place(buf, st); }
            });
        }
    }
    pub fn tokenize_into(s: &str, out: &mut Toks) { tokenize_raw(s, out, false); }
    pub fn tokenize_query(s: &str, out: &mut Toks) { tokenize_raw(s, out, true); }
    pub fn tokens(s: &str) -> Vec<String> {
        let mut t = Toks::default();
        tokenize_into(s, &mut t);
        t.iter().map(str::to_string).collect()
    }
    pub const ALIASES: &[(&str, &str)] = &[
        ("sankt", "st"), ("saint", "st"), ("sainte", "ste"), ("str", "strasse"), ("hbf", "hb"), ("hauptbahnhof", "hb"), ("bhf", "bahnhof"),
        ("airport", "flughafen"), ("airport", "aroport"), ("airport", "aroporto"), ("flughafen", "aroport"), ("aroport", "flughafen"),
        ("genf", "geneve"), ("geneva", "geneve"), ("ginevra", "geneve"), ("bale", "basel"), ("basle", "basel"), ("basilea", "basel"),
        ("berne", "bern"), ("berna", "bern"), ("zurigo", "zurich"), ("lucerne", "luzern"), ("lucerna", "luzern"), ("losanna", "lausanne"),
        ("nunburg", "neuchatel"), ("freiburg", "fribourg"), ("friburgo", "fribourg"), ("sitten", "sion"), ("siders", "sierre"),
        ("coira", "chur"), ("coire", "chur"), ("soleure", "solothurn"), ("soletta", "solothurn"), ("schaffhouse", "schaffhausen"),
        ("sciaffusa", "schaffhausen"), ("delsberg", "delemont"), ("pruntrut", "porrentruy"), ("morat", "murten"), ("martinach", "martigny"),
        ("bienne", "biel"), ("winterthour", "winterthur"), ("av", "avenu"), ("ave", "avenu"), ("ch", "chemin"), ("rte", "route"),
        ("bd", "boulevard"), ("bvd", "boulevard"), ("boul", "boulevard"), ("pl", "place"), ("pl", "platz"), ("imp", "impasse"),
    ];
    pub fn within1(q: &[u8], t: &[u8], prefix: bool) -> bool {
        let (n, mut i) = (q.len(), 0);
        while i < n && i < t.len() && q[i] == t[i] { i += 1; }
        if i == n { return prefix || t.len() <= n + 1; }
        if prefix && i + 1 >= n { return false; }
        if i == t.len() { return n - i <= 1; }
        let (qr, tr) = (&q[i..], &t[i..]);
        let eq = |a: &[u8], b: &[u8]| if prefix { b.len() >= a.len() && &b[..a.len()] == a } else { a == b };
        eq(&qr[1..], &tr[1..]) || eq(&qr[1..], tr) || eq(qr, &tr[1..]) || (qr.len() >= 2 && tr.len() >= 2 && qr[0] == tr[1] && qr[1] == tr[0] && eq(&qr[2..], &tr[2..]))
    }
    pub fn is_house_number(t: &str) -> bool {
        let b = t.as_bytes();
        if b.is_empty() || b.len() > 7 || !b[0].is_ascii_digit() { return false; }
        let digits = b.iter().take_while(|c| c.is_ascii_digit()).count();
        digits <= 4 && b.len() - digits <= 3 && b[digits..].iter().all(u8::is_ascii_lowercase)
    }
    pub fn outbuilding_of(hn: &str) -> &str {
        let Some((house, n)) = hn.rsplit_once('.') else { return hn };
        let digits = house.bytes().take_while(u8::is_ascii_digit).count();
        let tail = house[digits..].trim_start();
        let plain = digits > 0 && tail.len() <= 1 && tail.bytes().all(|c| c.is_ascii_alphabetic());
        if plain && !n.is_empty() && n.len() <= 3 && n.bytes().all(|c| c.is_ascii_digit()) { house } else { hn }
    }
    pub fn leading_int(s: &str) -> u32 {
        let d = s.bytes().take_while(u8::is_ascii_digit).count();
        if d == 0 || d > 8 { u32::MAX } else { s[..d].parse().unwrap_or(u32::MAX) }
    }
}
pub(crate) mod country {
    use kante_core::LatLon;

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub enum Country { Switzerland, Liechtenstein }
    const WORDS: &[(&str, Country)] = &[
        ("schweiz", Country::Switzerland), ("suisse", Country::Switzerland), ("svizzera", Country::Switzerland),
        ("svizra", Country::Switzerland), ("switzerland", Country::Switzerland),
        ("liechtenstein", Country::Liechtenstein), ("furstentum", Country::Liechtenstein),
    ];

    pub fn named(tok: &str, last: bool) -> Option<Country> {
        WORDS.iter().find(|&&(w, _)| w == tok || (last && tok.len() >= 5 && w.starts_with(tok))).map(|&(_, c)| c)
    }
    const LI_BORDER: &[(f64, f64)] = &[
        (47.0633, 9.4717), (47.0518, 9.4758), (47.0546, 9.4769), (47.0561, 9.4823), (47.0525, 9.4819), (47.0491, 9.4858), (47.0562, 9.4913), (47.0542, 9.4995),
        (47.0571, 9.5000), (47.0568, 9.5121), (47.0601, 9.5165), (47.0651, 9.5398), (47.0588, 9.5516), (47.0503, 9.5545), (47.0484, 9.5589), (47.0528, 9.5729),
        (47.0527, 9.5822), (47.0590, 9.5998), (47.0618, 9.6035), (47.0608, 9.6071), (47.0645, 9.6117), (47.0668, 9.6111), (47.0695, 9.6134), (47.0752, 9.6105),
        (47.0794, 9.6115), (47.0781, 9.6187), (47.0825, 9.6235), (47.0834, 9.6335), (47.0962, 9.6357), (47.1012, 9.6344), (47.1055, 9.6282), (47.1075, 9.6285),
        (47.1080, 9.6230), (47.1105, 9.6208), (47.1146, 9.6246), (47.1191, 9.6252), (47.1281, 9.6350), (47.1326, 9.6247), (47.1385, 9.6250), (47.1414, 9.6226),
        (47.1459, 9.6258), (47.1471, 9.6233), (47.1516, 9.6207), (47.1475, 9.6140), (47.1492, 9.6053), (47.1568, 9.6002), (47.1588, 9.6009), (47.1629, 9.5967),
        (47.1711, 9.5794), (47.1695, 9.5727), (47.1703, 9.5646), (47.1732, 9.5673), (47.1756, 9.5731), (47.1781, 9.5743), (47.1908, 9.5726), (47.1958, 9.5803),
        (47.2000, 9.5811), (47.2053, 9.5849), (47.2089, 9.5785), (47.2137, 9.5756), (47.2198, 9.5685), (47.2241, 9.5585), (47.2225, 9.5554), (47.2238, 9.5554),
        (47.2237, 9.5518), (47.2419, 9.5672), (47.2505, 9.5595), (47.2613, 9.5395), (47.2651, 9.5398), (47.2660, 9.5364), (47.2706, 9.5307), (47.2625, 9.5301),
        (47.2440, 9.5205), (47.2202, 9.5016), (47.2113, 9.4996), (47.1965, 9.4898), (47.1814, 9.4858), (47.1630, 9.4913), (47.1498, 9.4997), (47.1424, 9.5072),
        (47.1320, 9.5118), (47.1055, 9.5189), (47.0966, 9.5193), (47.0856, 9.5135), (47.0738, 9.4923), (47.0670, 9.4751),
    ];

    pub fn in_liechtenstein(p: LatLon) -> bool {
        let (lat, lon) = (p.lat_deg(), p.lon_deg());
        (47.04..=47.28).contains(&lat) && (9.47..=9.64).contains(&lon)
            && kante_core::geo::planar::in_ring_by((lon, lat), LI_BORDER.len(), |i| (LI_BORDER[i].1, LI_BORDER[i].0))
    }
    pub fn of(p: LatLon) -> Country { if in_liechtenstein(p) { Country::Liechtenstein } else { Country::Switzerland } }
}
pub(crate) mod pictures {
    use crate::{cats, PoiInfo, RawData};
    use rustc_hash::FxHashMap;
    use std::path::Path;

    #[derive(Default)]
    pub struct Pictures { items: FxHashMap<String, (String, String)> }
    fn file_name(v: &str) -> String {
        let v = v.trim();
        if v.is_empty() || v.len() > 240 || v.contains(char::is_control) { String::new() } else { v.to_string() }
    }

    impl Pictures {
        pub fn read(path: &Path) -> anyhow::Result<Pictures> {
            let mut p = Pictures::default();
            let text = match std::fs::read_to_string(path) {
                Ok(t) => t,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(p),
                Err(e) => return Err(anyhow::anyhow!("{}: {e}", path.display())),
            };
            for line in text.lines() {
                let mut f = line.split('\t');
                let qid = f.next().unwrap_or("").trim();
                if cats::is_qid(qid) {
                    p.items.insert(qid.to_string(), (file_name(f.next().unwrap_or("")), file_name(f.next().unwrap_or(""))));
                }
            }
            Ok(p)
        }
        pub fn len(&self) -> usize { self.items.len() }
        pub fn is_empty(&self) -> bool { self.items.is_empty() }
        pub fn has(&self, qid: &str) -> bool { self.items.contains_key(qid) }
    }

    pub fn apply(raw: &mut RawData, pics: &Pictures) -> (usize, usize) {
        if pics.is_empty() { return (0, 0); }
        let (mut photos, mut logos) = (0, 0);
        for p in raw.pois.iter_mut().chain(raw.extra.iter_mut()) {
            let Some(mut info) = PoiInfo::decode(&raw.text[p.info.off as usize..(p.info.off + p.info.len) as usize]) else { continue };
            let (mut ph, mut lg) = (false, false);
            if info.image.is_empty() && !info.wikidata.is_empty() {
                if let Some((f, _)) = pics.items.get(&info.wikidata).filter(|(f, _)| !f.is_empty()) { (info.image, ph) = (cats::commons_file(f), true); }
            }
            if !info.brand_wikidata.is_empty() {
                if let Some((_, f)) = pics.items.get(&info.brand_wikidata).filter(|(_, f)| !f.is_empty()) { (info.logo, lg) = (cats::commons_file(f), true); }
            }
            if ph || lg {
                (photos, logos) = (photos + usize::from(ph), logos + usize::from(lg));
                p.info = crate::osm::put_verbatim_in(&mut raw.text, &info.encode());
            }
        }
        (photos, logos)
    }
    pub fn missing(raw: &RawData, pics: &Pictures) -> (usize, usize) {
        let w = wanted(raw);
        (w.iter().filter(|q| !pics.has(q)).count(), w.len())
    }
    pub fn wanted(raw: &RawData) -> Vec<String> {
        let mut out = Vec::new();
        for p in raw.pois.iter().chain(raw.extra.iter()) {
            let Some(info) = PoiInfo::decode(raw.s(p.info)) else { continue };
            if info.image.is_empty() && !info.wikidata.is_empty() { out.push(info.wikidata); }
            if !info.brand_wikidata.is_empty() { out.push(info.brand_wikidata); }
        }
        out.sort_unstable();
        out.dedup();
        out
    }
}

mod build {
    use crate::text::{self, Toks};
    use crate::*;
    use kante_core::text::normalize;
    use rayon::prelude::*;
    use rustc_hash::FxHashMap;
    use std::time::Instant;

    #[derive(Default)]
    struct Interner { map: FxHashMap<Box<str>, u32>, items: Vec<Box<str>>, count: Vec<u32> }
    impl Interner {
        fn with_empty() -> Interner {
            let mut i = Interner::default();
            i.get("");
            i
        }
        fn get(&mut self, s: &str) -> u32 {
            if let Some(&i) = self.map.get(s) {
                self.count[i as usize] += 1;
                return i;
            }
            let i = self.items.len() as u32;
            self.map.insert(s.into(), i);
            self.items.push(s.into());
            self.count.push(1);
            i
        }
    }
    struct Keyed { raw: Interner, key_of: Vec<u32>, keys: Interner, best: Vec<u32> }
    impl Keyed {
        fn new() -> Keyed {
            let mut k = Keyed { raw: Interner::with_empty(), key_of: vec![0], keys: Interner::with_empty(), best: Vec::new() };
            k.raw.count[0] = 0;
            k
        }
        fn get(&mut self, s: &str, keyf: impl Fn(&str) -> String) -> u32 {
            let (n, r) = (self.raw.items.len(), self.raw.get(s) as usize);
            if r == n { self.key_of.push(self.keys.get(&keyf(s))); }
            self.key_of[r]
        }
        fn finish(&mut self) {
            self.best = vec![0; self.keys.items.len()];
            self.raw.count[0] = u32::MAX;
            let mut best_n = vec![0u32; self.keys.items.len()];
            for (r, &k) in self.key_of.iter().enumerate() {
                if self.raw.count[r] > best_n[k as usize] { (best_n[k as usize], self.best[k as usize]) = (self.raw.count[r], r as u32); }
            }
        }
        fn display(&self, key: u32) -> &str { &self.raw.items[self.best[key as usize] as usize] }
    }
    fn vote<T: PartialEq>(cur: &mut T, votes: &mut i32, val: T) -> bool {
        if *cur == val {
            *votes += 1;
            false
        } else if *votes <= 1 {
            (*cur, *votes) = (val, 1);
            true
        } else {
            *votes -= 1;
            false
        }
    }
    fn street_key(s: &str) -> String { text::tokens(s).join(" ") }
    fn clean_postcode(s: &str) -> &str {
        let s = s.trim();
        if s.is_empty() || s.len() > 8 || !s.bytes().all(|b| b.is_ascii_alphanumeric()) { "" } else { s }
    }
    fn stat_u8(score: f32) -> u8 { (score * 2.0).round().clamp(0.0, 255.0) as u8 }
    const L0_LAT: i32 = 13_500;
    const L0_LON: i32 = 19_700;
    const KM_LAT: i32 = 90_000;
    const KM_LON: i32 = 131_000;

    #[derive(Clone, Copy)]
    struct Rep { key: (u32, u32), pos: LatLon, votes: i32 }
    struct Resolver { street_cell: FxHashMap<(u32, i32, i32), (u32, u32)>, levels: Vec<FxHashMap<(i32, i32), Rep>> }
    #[derive(Clone, Copy)]
    struct A { skey: u32, hn: u32, pid: u32, cid: u32, pos: LatLon }

    impl Resolver {
        fn level_cell(k: usize, p: LatLon) -> (i32, i32) { (p.lat.div_euclid(L0_LAT << (2 * k)), p.lon.div_euclid(L0_LON << (2 * k))) }
        fn build(addrs: &[A]) -> Resolver {
            let complete = |a: &&A| a.pid != 0 && a.cid != 0;
            let (street_cell, levels) = rayon::join(
                || {
                    let mut m = FxHashMap::default();
                    for a in addrs.iter().filter(complete) {
                        m.entry((a.skey, a.pos.lat.div_euclid(KM_LAT), a.pos.lon.div_euclid(KM_LON))).or_insert((a.pid, a.cid));
                    }
                    m
                },
                || (0..4usize).into_par_iter().map(|k| {
                    let mut m: FxHashMap<(i32, i32), Rep> = FxHashMap::default();
                    for a in addrs.iter().filter(complete) {
                        let e = m.entry(Self::level_cell(k, a.pos)).or_insert(Rep { key: (a.pid, a.cid), pos: a.pos, votes: 0 });
                        if vote(&mut e.key, &mut e.votes, (a.pid, a.cid)) { e.pos = a.pos; }
                    }
                    m
                }).collect(),
            );
            Resolver { street_cell, levels }
        }
        fn locate(&self, p: LatLon) -> Option<(u32, u32)> {
            for (k, m) in self.levels.iter().enumerate() {
                let (cy, cx) = Self::level_cell(k, p);
                if let Some(best) = (-1..=1).flat_map(|dy| (-1..=1).map(move |dx| (cy + dy, cx + dx)))
                    .filter_map(|c| m.get(&c).map(|r| (r.pos.dist_m(&p), r.key)))
                    .min_by(|a, b| a.0.total_cmp(&b.0))
                {
                    return Some(best.1);
                }
            }
            None
        }
        fn near(&self, skey: u32, p: LatLon) -> Option<(u32, u32)> {
            (skey != 0).then(|| {
                let (cy, cx) = (p.lat.div_euclid(KM_LAT), p.lon.div_euclid(KM_LON));
                [(0, 0), (0, 1), (0, -1), (1, 0), (-1, 0), (1, 1), (1, -1), (-1, 1), (-1, -1)].into_iter().find_map(|(dy, dx)| self.street_cell.get(&(skey, cy + dy, cx + dx)).copied())
            }).flatten().or_else(|| self.locate(p))
        }
    }
    struct StreetB {
        skey: u32, cid: u32, way_n: u32, way_lat: i64, way_lon: i64, way_pid: u32, way_votes: i32,
        way_best: (f32, LatLon), pos: LatLon, loc: u16, n_houses: u32, multi_pc: bool, pids: Vec<u32>,
    }
    #[derive(Clone, Copy)]
    struct H { street: u32, hn: u32, pos: LatLon, loc: u16 }
    struct DocB { stat: u8, kind: u8, src: u32 }
    type RegionMaps = (FxHashMap<(u32, u32), (u32, u32)>, FxHashMap<u32, u32>);
    fn cached(cache: &mut [u32], idx: u32, f: impl FnOnce() -> u32) -> u32 {
        let slot = &mut cache[idx as usize];
        if *slot == u32::MAX { *slot = f(); }
        *slot
    }
    fn merge_register(off: &Official, addrs: &mut Vec<A>, streets_k: &mut Keyed, cities_k: &mut Keyed, pcs: &mut Interner, hns: &mut Interner, log: &mut dyn FnMut(String)) -> RegionMaps {
        let (mut by_loc, mut by_pc): RegionMaps = Default::default();
        let (n, n_osm) = (off.strs.len(), addrs.len());
        let (mut c_st, mut c_hn, mut c_pc, mut c_city) = (vec![u32::MAX; n], vec![u32::MAX; n], vec![u32::MAX; n], vec![u32::MAX; n]);
        let mut votes: FxHashMap<(u32, u32), ((u32, u32), i32)> = FxHashMap::default();
        for a in &off.addrs {
            let x = A {
                skey: cached(&mut c_st, a.street, || streets_k.get(off.s(a.street), street_key)),
                hn: cached(&mut c_hn, a.hn, || hns.get(off.s(a.hn))),
                pid: cached(&mut c_pc, a.pc, || pcs.get(clean_postcode(off.s(a.pc)))),
                cid: cached(&mut c_city, a.loc, || cities_k.get(off.s(a.loc), normalize)),
                pos: a.pos,
            };
            if x.skey == 0 { continue; }
            let e = votes.entry((x.pid, x.cid)).or_insert(((a.com, a.canton), 0));
            vote(&mut e.0, &mut e.1, (a.com, a.canton));
            addrs.push(x);
        }
        let mut share: FxHashMap<(u32, u32), f32> = FxHashMap::default();
        for l in &off.localities {
            let pid = pcs.get(clean_postcode(off.s(l.pc)));
            by_pc.entry(pid).or_insert(l.canton);
            if let Some(&cid) = cities_k.keys.map.get(normalize(off.s(l.name)).as_str()) {
                let s = share.entry((pid, cid)).or_insert(-1.0);
                if l.share > *s {
                    *s = l.share;
                    by_loc.insert((pid, cid), (l.com, l.canton));
                }
            }
        }
        for (k, (v, _)) in votes { by_loc.insert(k, v); }
        if addrs.len() == n_osm { return (by_loc, by_pc); }
        let mut norm = Interner::default();
        let hnorm: Vec<u32> = hns.items.iter().map(|s| norm.get(&normalize(s))).collect();
        let key = |a: &A| (a.skey, hnorm[a.hn as usize]);
        let mut by_key: Vec<u32> = (n_osm as u32..addrs.len() as u32).collect();
        by_key.par_sort_unstable_by_key(|&i| key(&addrs[i as usize]));
        let twin: Vec<bool> = addrs[..n_osm].par_iter().map(|a| {
            let k = key(a);
            let lo = by_key.partition_point(|&i| key(&addrs[i as usize]) < k);
            by_key[lo..].iter().take_while(|&&i| key(&addrs[i as usize]) == k).any(|&i| addrs[i as usize].pos.dist_m(&a.pos) < 50.0)
        }).collect();
        let (n_twins, mut i) = (twin.iter().filter(|&&t| t).count(), 0);
        addrs.retain(|_| {
            let keep = i >= n_osm || !twin[i];
            i += 1;
            keep
        });
        log(format!("build: {} addresses from the register; {n_twins} of OpenStreetMap's {n_osm} are among them, {} only in OpenStreetMap", addrs.len() - (n_osm - n_twins), n_osm - n_twins));
        (by_loc, by_pc)
    }
    pub(crate) fn assemble(tt: &Timetable, raw: &RawData, off: &Official, log: &mut dyn FnMut(String)) -> SearchIndex {
        let t0 = Instant::now();
        let mut ix = SearchIndex {
            feed_version: tt.feed_version.clone(),
            n_stations: tt.stations.len() as u32,
            sources: off.sources.iter().map(|s| s.to_string()).collect(),
            ..SearchIndex::default()
        };
        let (mut streets_k, mut cities_k, mut pcs, mut hns) = (Keyed::new(), Keyed::new(), Interner::with_empty(), Interner::default());
        let mut addrs: Vec<A> = Vec::with_capacity(raw.addrs.len());
        for a in raw.addrs.iter().filter(|a| !a.pos.is_none()) {
            let (hn, skey) = (raw.s(a.hn), streets_k.get(raw.s(a.street), street_key));
            if skey != 0 && !hn.is_empty() {
                addrs.push(A { skey, hn: hns.get(hn), pid: pcs.get(clean_postcode(raw.s(a.postcode))), cid: cities_k.get(raw.s(a.city), normalize), pos: a.pos });
            }
        }
        let (reg_by_loc, reg_by_pc) = merge_register(off, &mut addrs, &mut streets_k, &mut cities_k, &mut pcs, &mut hns, log);
        let poi_pre: Vec<(u32, u32, u32)> = raw.pois.iter().map(|p| {
            let skey = if p.street.len > 0 { streets_k.keys.map.get(street_key(raw.s(p.street)).as_str()).copied().unwrap_or(0) } else { 0 };
            (skey, pcs.get(clean_postcode(raw.s(p.postcode))), cities_k.get(raw.s(p.city), normalize))
        }).collect();
        let res = Resolver::build(&addrs);
        let mut pc_votes: FxHashMap<(u32, u32), u32> = FxHashMap::default();
        for a in addrs.iter().filter(|a| a.pid != 0 && a.cid != 0) { *pc_votes.entry((a.pid, a.cid)).or_insert(0) += 1; }
        let mut pc_city: FxHashMap<u32, (u32, u32)> = FxHashMap::default();
        for (&(pid, cid), &n) in &pc_votes {
            let e = pc_city.entry(pid).or_insert((cid, n));
            if n > e.1 || (n == e.1 && cid < e.0) { *e = (cid, n); }
        }
        drop(pc_votes);
        let fill = |skey: u32, pid: u32, cid: u32, pos: LatLon| match (pid != 0, cid != 0) {
            (true, true) => (pid, cid),
            (true, false) => (pid, pc_city.get(&pid).map(|c| c.0).or_else(|| res.near(skey, pos).map(|l| l.1)).unwrap_or(0)),
            (false, true) => match res.near(skey, pos) {
                Some((p, c)) if c == cid => (p, cid),
                _ => match res.locate(pos) { Some((p, c)) if c == cid => (p, cid), _ => (0, cid) },
            },
            (false, false) => res.near(skey, pos).unwrap_or((0, 0)),
        };
        let n_incomplete = addrs.iter().filter(|a| a.pid == 0 || a.cid == 0).count();
        addrs.par_iter_mut().for_each(|a| if a.pid == 0 || a.cid == 0 { (a.pid, a.cid) = fill(a.skey, a.pid, a.cid, a.pos); });
        log(format!(
            "build: {} address points, {n_incomplete} without city or postcode, {} still incomplete after fill-in ({:.1}s)",
            addrs.len(), addrs.iter().filter(|a| a.pid == 0 || a.cid == 0).count(), t0.elapsed().as_secs_f32()
        ));
        let (mut st_ids, mut streets) = (FxHashMap::default(), Vec::<StreetB>::new());
        let (mut loc_ids, mut loc_list) = (FxHashMap::default(), Vec::<(u32, u32)>::new());
        let mut get_street = |streets: &mut Vec<StreetB>, skey: u32, cid: u32, pos: LatLon| -> u32 {
            let cell = if cid == 0 { (pos.lat.div_euclid(KM_LAT * 10), pos.lon.div_euclid(KM_LON * 10)) } else { (0, 0) };
            *st_ids.entry((skey, cid, cell.0, cell.1)).or_insert_with(|| {
                streets.push(StreetB {
                    skey, cid, way_n: 0, way_lat: 0, way_lon: 0, way_pid: 0, way_votes: 0,
                    way_best: (f32::MAX, LatLon::NONE), pos: LatLon::NONE, loc: LOC_NONE,
                    n_houses: 0, multi_pc: false, pids: Vec::new(),
                });
                streets.len() as u32 - 1
            })
        };
        let mut get_loc = |loc_list: &mut Vec<(u32, u32)>, pid: u32, cid: u32| -> u16 {
            if pid == 0 && cid == 0 { return LOC_NONE; }
            *loc_ids.entry((pid, cid)).or_insert_with(|| {
                assert!(loc_list.len() < LOC_NONE as usize, "search localities exceed u16, split the extract");
                loc_list.push((pid, cid));
                (loc_list.len() - 1) as u16
            })
        };
        let hn_keys: Vec<String> = hns.items.iter().map(|s| normalize(s)).collect();
        let mut hn_order: Vec<u32> = (0..hns.items.len() as u32).collect();
        hn_order.sort_by(|&a, &b| {
            let (ka, kb) = (&hn_keys[a as usize], &hn_keys[b as usize]);
            (text::leading_int(ka), ka, &hns.items[a as usize]).cmp(&(text::leading_int(kb), kb, &hns.items[b as usize]))
        });
        let mut hn_rank = vec![0u32; hn_order.len()];
        (ix.hn_raw, ix.hn_key) = (Pool::new(), Pool::new());
        for (rank, &old) in hn_order.iter().enumerate() {
            hn_rank[old as usize] = rank as u32;
            ix.hn_int.push(text::leading_int(&hn_keys[old as usize]));
            ix.hn_raw.push(hns.items[old as usize].as_bytes());
            ix.hn_key.push(hn_keys[old as usize].as_bytes());
        }
        let mut houses: Vec<H> = addrs
            .iter()
            .map(|a| H {
                street: get_street(&mut streets, a.skey, a.cid, a.pos),
                hn: hn_rank[a.hn as usize],
                pos: a.pos,
                loc: get_loc(&mut loc_list, a.pid, a.cid),
            })
            .collect();
        let mut city_houses = vec![0u32; cities_k.keys.items.len()];
        drop(addrs);
        houses.par_sort_unstable_by_key(|h| (h.street, h.hn, h.pos.lat, h.pos.lon));
        let (mut kept, mut group) = (Vec::<H>::with_capacity(houses.len()), 0usize);
        for h in &houses {
            if kept.last().is_none_or(|l| l.street != h.street || ix.hn_key.get(l.hn as usize) != ix.hn_key.get(h.hn as usize)) { group = kept.len(); }
            if !kept[group..].iter().any(|k| k.pos.dist_m(&h.pos) < 100.0) { kept.push(*h); }
        }
        houses = kept;
        let seg_keys: Vec<u32> = raw.segs.iter().map(|s| streets_k.get(raw.s(s.name), street_key)).collect();
        let seg_locs: Vec<(u32, u32)> = raw.segs.par_iter().zip(seg_keys.par_iter()).map(|(s, &skey)| {
            if skey == 0 || s.len == 0 { (0, 0) } else { res.near(skey, raw.seg_pts[(s.start + s.len / 2) as usize]).unwrap_or((0, 0)) }
        }).collect();
        let mut seg_street = vec![NONE; raw.segs.len()];
        for (i, s) in raw.segs.iter().enumerate() {
            if seg_keys[i] == 0 || s.len == 0 { continue; }
            let pts = &raw.seg_pts[s.start as usize..(s.start + s.len) as usize];
            let (pid, cid) = seg_locs[i];
            let si = get_street(&mut streets, seg_keys[i], cid, pts[pts.len() / 2]);
            seg_street[i] = si;
            let st = &mut streets[si as usize];
            for p in pts { (st.way_lat, st.way_lon) = (st.way_lat + p.lat as i64, st.way_lon + p.lon as i64); }
            st.way_n += pts.len() as u32;
            vote(&mut st.way_pid, &mut st.way_votes, pid);
        }
        drop(seg_locs);
        streets_k.finish();
        cities_k.finish();
        let mut sp = Vec::new();
        for (i, s) in raw.segs.iter().enumerate() {
            let si = seg_street[i];
            if si == NONE { continue; }
            let (pts, st) = (&raw.seg_pts[s.start as usize..(s.start + s.len) as usize], &mut streets[si as usize]);
            let c = LatLon { lat: (st.way_lat / st.way_n as i64) as i32, lon: (st.way_lon / st.way_n as i64) as i32 };
            let mut acc = 40.0f32;
            for (j, p) in pts.iter().enumerate() {
                let d = c.dist_m(p);
                if d < st.way_best.0 { st.way_best = (d, *p); }
                if j == 0 {
                    sp.push((*p, si));
                    acc = 0.0;
                } else {
                    let len = pts[j - 1].dist_m(p);
                    if len > 5_000.0 {
                        acc = 40.0;
                    } else {
                        let mut at = 40.0 - acc;
                        while at < len {
                            sp.push((pts[j - 1].lerp(p, at / len), si));
                            at += 40.0;
                        }
                        acc = (acc + len) % 40.0;
                    }
                }
            }
        }
        let mut house_off = vec![0u32; streets.len() + 1];
        for h in &houses { house_off[h.street as usize + 1] += 1; }
        prefix_sum(&mut house_off);
        for (si, st) in streets.iter_mut().enumerate() {
            let hs = &houses[house_off[si] as usize..house_off[si + 1] as usize];
            st.n_houses = hs.len() as u32;
            if hs.is_empty() {
                (st.pos, st.loc) = (st.way_best.1, get_loc(&mut loc_list, st.way_pid, st.cid));
                if st.way_pid != 0 { st.pids.push(st.way_pid); }
                continue;
            }
            city_houses[st.cid as usize] += hs.len() as u32;
            let (la, lo) = hs.iter().fold((0i64, 0i64), |(a, b), h| (a + h.pos.lat as i64, b + h.pos.lon as i64));
            let c = LatLon { lat: (la / hs.len() as i64) as i32, lon: (lo / hs.len() as i64) as i32 };
            st.pos = hs.iter().map(|h| h.pos).min_by(|a, b| c.dist_m(a).total_cmp(&c.dist_m(b))).unwrap_or(c);
            let mut hl: Vec<u16> = hs.iter().map(|h| h.loc).collect();
            hl.sort_unstable();
            let (mut best, mut best_n, mut i) = (LOC_NONE, 0, 0);
            while i < hl.len() {
                let j = i + hl[i..].iter().take_while(|&&l| l == hl[i]).count();
                if hl[i] != LOC_NONE {
                    let pid = loc_list[hl[i] as usize].0;
                    if pid != 0 && !st.pids.contains(&pid) && st.pids.len() < 8 { st.pids.push(pid); }
                    if j - i > best_n { (best_n, best) = (j - i, hl[i]); }
                }
                i = j;
            }
            (st.loc, st.multi_pc) = (best, st.pids.len() > 1);
        }
        ix.house_off = house_off.into();
        log(format!("build: {} streets, {} houses, {} street points ({:.1}s)", streets.len(), houses.len(), sp.len(), t0.elapsed().as_secs_f32()));
        let poi_fill: Vec<_> = raw.pois.par_iter().zip(poi_pre.par_iter()).map(|(p, &(skey, pid, cid))| if p.pos.is_none() { (0, 0) } else { fill(skey, pid, cid, p.pos) }).collect();
        drop(poi_pre);
        let poi_loc: Vec<u16> = poi_fill.into_iter().map(|(pid, cid)| get_loc(&mut loc_list, pid, cid)).collect();
        let max_w = tt.stations.iter().map(|s| s.weight).max().unwrap_or(0).max(1) as f32;
        let mut docs: Vec<DocB> = Vec::with_capacity(tt.stations.len() + raw.pois.len() + streets.len());
        for (i, s) in tt.stations.iter().enumerate() {
            if !s.name.trim().is_empty() { docs.push(DocB { stat: stat_u8(45.0 + 55.0 * (s.weight as f32 / max_w).powf(0.3)), kind: KIND_STATION, src: i as u32 }); }
        }
        let exhibit_cell = |p: &LatLon| (p.lat.div_euclid(L0_LAT * 2), p.lon.div_euclid(L0_LON * 2));
        let is_plain_attraction = |p: &osm::RawPoi| !p.wiki && !p.pos.is_none() && raw.s(p.label) == "Attraction";
        let mut attraction_cells: FxHashMap<(i32, i32), u32> = FxHashMap::default();
        for p in raw.pois.iter().filter(|p| !p.pos.is_none()) {
            let (y, x) = exhibit_cell(&p.pos);
            if is_plain_attraction(p) {
                *attraction_cells.entry((y, x)).or_insert(0) += 1;
            } else if matches!(raw.s(p.label), "Theme park" | "Zoo" | "Aquarium") {
                for dy in -1..=1 { for dx in -1..=1 { *attraction_cells.entry((y + dy, x + dx)).or_insert(0) += 8; } }
            }
        }
        let is_exhibit = |p: &osm::RawPoi| is_plain_attraction(p) && attraction_cells.get(&exhibit_cell(&p.pos)).is_some_and(|&n| n >= 8);
        for (i, p) in raw.pois.iter().enumerate() {
            if !p.pos.is_none() && p.name.len > 0 { docs.push(DocB { stat: stat_u8(if is_exhibit(p) { 22.0 } else { p.score as f32 }), kind: KIND_POI, src: i as u32 }); }
        }
        for (i, st) in streets.iter().enumerate() {
            if !st.pos.is_none() {
                let sc = 12.0 + (1.2 * (1.0 + st.n_houses as f32).log2()).min(10.0) + (0.8 * (1.0 + city_houses[st.cid as usize] as f32).log2()).min(14.0);
                docs.push(DocB { stat: stat_u8(sc), kind: KIND_STREET, src: i as u32 });
            }
        }
        docs.par_sort_unstable_by_key(|d| (std::cmp::Reverse(d.stat), d.kind, d.src));
        let n_docs = docs.len();
        ix.locs = Pool::new();
        for &(pid, cid) in &loc_list { ix.locs.push(format!("{}\x1f{}", pcs.items[pid as usize], cities_k.display(cid)).as_bytes()); }
        let mut cat_ids: FxHashMap<&str, u16> = [("Place", 0)].into_iter().collect();
        ix.cats.push("Place".to_string());
        let mut poi_sorted: Vec<(u64, u32)> = docs.iter().enumerate().filter(|(_, d)| d.kind == KIND_POI).map(|(di, d)| (raw.pois[d.src as usize].code, di as u32)).collect();
        poi_sorted.par_sort_unstable();
        poi_sorted.dedup_by_key(|p| p.0);
        (ix.poi_code, ix.poi_doc, ix.poi_logos) = (poi_sorted.iter().map(|p| p.0).collect(), poi_sorted.iter().map(|p| p.1).collect(), Pool::new());
        let mut info_interner = PoiInfoInterner::new(&ix.poi_logos);
        ix.poi_info_id = poi_sorted.iter().map(|&(_, di)| info_interner.intern(raw.s(raw.pois[docs[di as usize].src as usize].info), &mut ix.poi_logos)).collect();
        ix.poi_info = info_interner.infos;
        let mut poi_rank = vec![NONE; n_docs];
        for (r, p) in poi_sorted.iter().enumerate() { poi_rank[p.1 as usize] = r as u32; }
        drop(poi_sorted);
        ix.st_ids = tt.stations.iter().map(|s| s.gtfs_id.clone()).collect();
        (ix.st_doc, ix.street_doc, ix.strs) = (vec![NONE; tt.stations.len()].into(), vec![NONE; streets.len()].into(), Pool::new());
        let (mut vocab, mut fwd, mut fwd_off, mut n_name_of) = (Interner::default(), Vec::with_capacity(n_docs * 7), Vec::with_capacity(n_docs + 1), Vec::with_capacity(n_docs));
        let (mut toks, mut name_buf) = (Toks::default(), String::new());
        for (di, d) in docs.iter().enumerate() {
            fwd_off.push(fwd.len() as u32);
            let start = fwd.len();
            let (mut alt, mut keywords, mut serves, mut loc, mut pids, mut extra_loc, mut cat) = ("", "", "", LOC_NONE, &[][..], "", 0u16);
            let (pos, ext);
            name_buf.clear();
            match d.kind {
                KIND_STATION => {
                    let s = &tt.stations[d.src as usize];
                    name_buf.push_str(s.name.trim());
                    if s.modes & kante_core::Mode::Rail.bit() != 0 && !s.name.contains(',') {
                        let one_word = !s.name.trim().contains(' ') || s.name.ends_with(" SBB") || cities_k.keys.map.contains_key(normalize(s.name.trim()).as_str());
                        keywords = if one_word { "bahnhof gare stazione station hb" } else { "bahnhof gare stazione station" };
                    }
                    (pos, ext, ix.st_doc[d.src as usize]) = (s.pos, d.src, di as u32);
                }
                KIND_POI => {
                    let p = &raw.pois[d.src as usize];
                    name_buf.push_str(raw.s(p.name));
                    (alt, loc, pos, ext, extra_loc, serves) = (raw.s(p.alt), poi_loc[d.src as usize], p.pos, poi_rank[di], raw.s(p.street), raw.s(p.kw));
                    let label = if is_exhibit(p) { "Exhibit" } else { raw.s(p.label) };
                    keywords = cats::keywords(label);
                    let id = if label.is_empty() { 0 } else if let Some(&i) = cat_ids.get(label) { i } else if ix.cats.len() < 4000 {
                        ix.cats.push(label.to_string());
                        let id = ix.cats.len() as u16 - 1;
                        cat_ids.insert(label, id);
                        id
                    } else { 0 };
                    cat = id | ((p.class as u16) << 12);
                }
                _ => {
                    let st = &streets[d.src as usize];
                    name_buf.push_str(streets_k.display(st.skey));
                    (loc, pids, pos, ext, cat, ix.street_doc[d.src as usize]) = (st.loc, &st.pids, st.pos, d.src, u16::from(st.multi_pc), di as u32);
                }
            }
            toks.clear();
            text::tokenize_into(&name_buf, &mut toks);
            let mut add = |fwd: &mut Vec<u32>, t: &str, cls: u32, keyword: bool, cap: usize| {
                if t.len() > 40 || fwd.len() - start >= cap { return; }
                let id = vocab.get(t);
                if id < ID_MASK && !fwd[start..].iter().any(|&e| e & ID_MASK == id) {
                    fwd.push(id | if keyword || (cls == CLS_NAME && text::is_minor(t)) { MINOR } else { 0 } | (cls << CLS_SHIFT));
                }
            };
            let town_toks = (d.kind == KIND_STATION).then(|| name_buf.find(',').map(|c| text::tokens(&name_buf[..c]).len())).flatten();
            let mut town_n = None;
            for (i, t) in toks.iter().enumerate() {
                if town_toks == Some(i) { town_n = Some(fwd.len() - start); }
                add(&mut fwd, t, CLS_NAME, false, 12);
            }
            let n_name = fwd.len() - start;
            n_name_of.push(n_name as u8);
            if d.kind == KIND_STATION {
                let sub = match town_toks {
                    Some(_) => town_n.unwrap_or(n_name),
                    None if n_name == 2 && name_buf.rsplit(' ').next().is_some_and(|w| !official::canton_names(w).is_empty()) => 0,
                    None => usize::from(n_name >= 2),
                };
                cat = if sub < n_name { sub as u16 } else { 0 };
            }
            if !alt.is_empty() {
                toks.clear();
                text::tokenize_into(alt, &mut toks);
                for t in toks.iter() { add(&mut fwd, t, CLS_ALT, false, 20); }
            }
            if !keywords.is_empty() || !serves.is_empty() {
                toks.clear();
                text::tokenize_into(keywords, &mut toks);
                text::tokenize_into(serves, &mut toks);
                for t in toks.iter() { add(&mut fwd, t, CLS_ALT, true, 36); }
            }
            toks.clear();
            if loc != LOC_NONE {
                let (pid, cid) = loc_list[loc as usize];
                text::tokenize_into(cities_k.display(cid), &mut toks);
                if pids.is_empty() && !pcs.items[pid as usize].is_empty() { text::tokenize_into(&pcs.items[pid as usize], &mut toks); }
            }
            for &pid in pids { text::tokenize_into(&pcs.items[pid as usize], &mut toks); }
            if !extra_loc.is_empty() { text::tokenize_into(extra_loc, &mut toks); }
            for t in toks.iter() { add(&mut fwd, t, CLS_LOC, false, 44); }
            if loc != LOC_NONE {
                let (pid, cid) = loc_list[loc as usize];
                let (com, canton) = reg_by_loc.get(&(pid, cid)).copied().unwrap_or_else(|| (0, reg_by_pc.get(&pid).copied().unwrap_or(0)));
                if com != 0 || canton != 0 {
                    toks.clear();
                    if com != 0 && normalize(off.s(com)) != normalize(cities_k.display(cid)) { text::tokenize_into(off.s(com), &mut toks); }
                    if canton != 0 {
                        text::tokenize_into(off.s(canton), &mut toks);
                        text::tokenize_into(official::canton_names(off.s(canton)), &mut toks);
                    }
                    for t in toks.iter() { add(&mut fwd, t, CLS_LOC, true, 56); }
                }
            }
            ix.kind.push(d.kind);
            ix.stat.push(d.stat);
            ix.cat.push(cat);
            ix.lat.push(pos.lat);
            ix.lon.push(pos.lon);
            ix.loc.push(loc);
            ix.ext.push(ext);
            if d.kind == KIND_POI && raw.pois[d.src as usize].street.len > 0 {
                let p = &raw.pois[d.src as usize];
                name_buf.push('\x1f');
                name_buf.push_str(raw.s(p.street));
                if p.hn.len > 0 {
                    name_buf.push(' ');
                    name_buf.push_str(raw.s(p.hn));
                }
            }
            ix.strs.push(name_buf.as_bytes());
        }
        fwd_off.push(fwd.len() as u32);
        drop(poi_rank);
        log(format!("build: {n_docs} documents, {} distinct tokens, {} token occurrences ({:.1}s)", vocab.items.len(), fwd.len(), t0.elapsed().as_secs_f32()));
        let n_vocab = vocab.items.len();
        let mut order: Vec<u32> = (0..n_vocab as u32).collect();
        order.par_sort_unstable_by(|&a, &b| vocab.items[a as usize].as_bytes().cmp(vocab.items[b as usize].as_bytes()));
        let mut new_id = vec![0u32; n_vocab];
        ix.vocab = Pool::new();
        for (rank, &old) in order.iter().enumerate() {
            new_id[old as usize] = rank as u32;
            ix.vocab.push(vocab.items[old as usize].as_bytes());
        }
        drop(vocab);
        fwd.par_iter_mut().for_each(|e| *e = new_id[(*e & ID_MASK) as usize] | (*e & !ID_MASK));
        drop(new_id);
        let (mut ncount, mut lcount) = (vec![0u32; n_vocab + 1], vec![0u32; n_vocab + 1]);
        for &e in &fwd {
            if e >> CLS_SHIFT == CLS_LOC { lcount[(e & ID_MASK) as usize + 1] += 1; } else { ncount[(e & ID_MASK) as usize + 1] += 1; }
        }
        prefix_sum(&mut ncount);
        prefix_sum(&mut lcount);
        let (mut npost, mut lpost) = (vec![0u32; ncount[n_vocab] as usize], vec![0u32; lcount[n_vocab] as usize]);
        let (mut nc, mut lc) = (ncount.clone(), lcount.clone());
        for (di, &n_name) in n_name_of.iter().enumerate() {
            for &e in &fwd[fwd_off[di] as usize..fwd_off[di + 1] as usize] {
                let id = (e & ID_MASK) as usize;
                let cls = e >> CLS_SHIFT;
                if cls == CLS_LOC {
                    (lpost[lc[id] as usize], lc[id]) = (di as u32, lc[id] + 1);
                } else {
                    let v = di as u32 | if cls == CLS_NAME && n_name == 1 { SOLE } else { 0 } | if cls == CLS_ALT && e & MINOR != 0 { KEYWORD } else { 0 };
                    (npost[nc[id] as usize], nc[id]) = (v, nc[id] + 1);
                }
            }
        }
        let mut heavy = Vec::new();
        for l in 1..=HEAVY_MAX_LEN {
            let mut i = 0;
            while i < n_vocab {
                let t = ix.vocab.get(i);
                if t.len() < l { i += 1; } else {
                    let p = &t[..l];
                    let mut j = i + 1;
                    while j < n_vocab && ix.vocab.get(j).starts_with(p) { j += 1; }
                    let range = &npost[ncount[i] as usize..ncount[j] as usize];
                    if range.len() > HEAVY_MIN {
                        let mut v: Vec<u32> = range.iter().filter(|&&d| l >= KEYWORD_MIN_PREFIX || d & KEYWORD == 0).map(|&d| d & POST_MASK).collect();
                        if v.len() > HEAVY_TOP * 4 {
                            v.select_nth_unstable(HEAVY_TOP * 4);
                            v.truncate(HEAVY_TOP * 4);
                        }
                        v.sort_unstable();
                        v.dedup();
                        v.truncate(HEAVY_TOP);
                        heavy.push((p.to_vec(), v));
                    }
                    i = j;
                }
            }
        }
        heavy.sort();
        (ix.heavy_keys, ix.heavy_off) = (Pool::new(), vec![0].into());
        for (k, v) in &heavy {
            ix.heavy_keys.push(k);
            ix.heavy.extend_from_slice(v);
            ix.heavy_off.push(ix.heavy.len() as u32);
        }
        drop(heavy);
        let mut rev: Vec<u32> = (0..n_vocab as u32).collect();
        rev.par_sort_unstable_by(|&a, &b| ix.vocab.get(a as usize).iter().rev().cmp(ix.vocab.get(b as usize).iter().rev()));
        (ix.vocab_rev, ix.npost_off, ix.npost, ix.lpost_off, ix.lpost, ix.fwd_off, ix.fwd) = (rev.into(), ncount.into(), npost.into(), lcount.into(), lpost.into(), fwd_off.into(), fwd.into());
        let mut st_sorted: Vec<u32> = (0..tt.stations.len() as u32).filter(|&i| ix.st_doc[i as usize] != NONE).collect();
        st_sorted.sort_by(|&a, &b| ix.st_ids[a as usize].cmp(&ix.st_ids[b as usize]));
        ix.st_sorted = st_sorted.into();
        ix.h_dpos = Arr::with_capacity(houses.len());
        for (hi, h) in houses.iter().enumerate() {
            let d = ix.street_doc[h.street as usize];
            if let Some(dp) = (d != NONE).then(|| {
                let (dlat, dlon) = (h.pos.lat as i64 - ix.lat[d as usize] as i64, h.pos.lon as i64 - ix.lon[d as usize] as i64);
                ((HOUSE_POS_OUTLIER as i64 + 1..=i16::MAX as i64).contains(&dlat) && (i16::MIN as i64..=i16::MAX as i64).contains(&dlon)).then_some([dlat as i16, dlon as i16])
            }).flatten() {
                ix.h_dpos.push(dp);
            } else {
                ix.h_dpos.push([HOUSE_POS_OUTLIER, 0]);
                ix.h_ov_idx.push(hi as u32);
                ix.h_ov_pos.push(h.pos);
            }
        }
        (ix.h_hn, ix.h_loc) = (houses.iter().map(|h| h.hn).collect(), houses.iter().map(|h| h.loc).collect());
        let n_houses = houses.len() as u32;
        let mut pts: Vec<(LatLon, u32)> = Vec::with_capacity(houses.len() + sp.len());
        pts.extend(houses.iter().enumerate().map(|(i, h)| (h.pos, i as u32)));
        drop(houses);
        pts.extend(sp.iter().enumerate().map(|(i, s)| (s.0, n_houses + i as u32)));
        ix.fine = Grid::build(&pts, L0_LAT, L0_LON);
        drop(pts);
        for it in ix.fine.items.iter_mut() {
            if *it >= n_houses {
                let (p, street) = sp[(*it - n_houses) as usize];
                *it = n_houses + ix.sp_lat.len() as u32;
                ix.sp_lat.push(p.lat);
                ix.sp_lon.push(p.lon);
                ix.sp_street.push(street);
            }
        }
        drop(sp);
        let dpts: Vec<_> = (0..n_docs).map(|d| (LatLon { lat: ix.lat[d], lon: ix.lon[d] }, d as u32)).collect();
        ix.dgrid = Grid::build(&dpts, 45_000, 65_700);
        log(format!("build: index assembled in {:.1}s", t0.elapsed().as_secs_f32()));
        ix
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn text_country_and_pictures() {
        use text::*;
        for (inp, want) in [
            ("Zürich, Bahnhofstr. 3a", &["zurich", "bahnhofstrasse", "3a"][..]), ("Zuerich HB", &["zurich", "hb"]),
            ("Sankt Gallen", &["st", "gallen"]), ("St. Gallen", &["st", "gallen"]), ("Saint-Imier", &["st", "imier"]),
            ("Zürcher Str.", &["zurcher", "strasse"]), ("Rue du Mont-Blanc", &["ru", "du", "mont", "blanc"]),
            ("Genève-Aéroport", &["geneve", "aroport"]), ("geneve aeroport", &["geneve", "aroport"]),
            ("McDonald's", &["mcdonalds"]), ("McDonald’s Bern", &["mcdonalds", "bern"]), ("L'Isle d'Or", &["l", "isle", "d", "or"]),
        ] { assert_eq!(tokens(inp), want, "{inp}"); }
        for (a, b) in [("Oerlikon", "Örlikon"), ("Zu\u{308}rich", "Zürich"), ("Cafe\u{301}'s", "Café's"), ("L's\u{30c}", "L'š")] { assert_eq!(tokens(a), tokens(b)); }
        let mut t = Toks::default();
        tokenize_query("bahnhofstr str", &mut t);
        assert_eq!(t.iter().collect::<Vec<_>>(), ["bahnhofstrasse", "str"]);
        t.clear();
        tokenize_query("zue", &mut t);
        assert_eq!(t.get(0), "zu");
        for (a, b, p, want) in [
            ("hirschengrabn", "hirschengraben", false, true), ("hirschengrabenn", "hirschengraben", false, true),
            ("hirschengrabem", "hirschengraben", false, true), ("hirschengarben", "hirschengraben", false, true),
            ("xirschengraben", "hirschengraben", false, true), ("hirschngrabn", "hirschengraben", false, false),
            ("hirsch", "hirschengraben", false, false), ("hirshen", "hirschengraben", true, true),
            ("hirschx", "hirschengraben", true, false), ("zurihc", "zurich", false, true),
        ] { assert_eq!(within1(a.as_bytes(), b.as_bytes(), p), want, "{a}/{b}"); }
        assert!(["3", "3a", "12bis", "8001"].into_iter().all(is_house_number) && ["a3", "80010"].into_iter().all(|s| !is_house_number(s)));
        assert_eq!((leading_int("12a"), leading_int("a")), (12, u32::MAX));
        for (a, b) in [("21.1", "21"), ("4a.2", "4a"), ("4 a.12", "4 a"), ("21", "21"), ("12-14", "12-14"), ("1.5.3", "1.5.3"), ("A.1", "A.1"), ("3.", "3.")] { assert_eq!(outbuilding_of(a), b); }
        let ll = LatLon::from_deg;
        assert!([ll(47.1394, 9.5228), ll(47.2126, 9.5233), ll(47.1126, 9.5767)].into_iter().all(country::in_liechtenstein));
        assert!([ll(47.1690, 9.4780), ll(47.2372, 9.5983), ll(47.0430, 9.4430), ll(46.9480, 7.4474)].into_iter().all(|p| !country::in_liechtenstein(p)));
        assert_eq!(
            (country::of(ll(47.1394, 9.5228)), country::named("liechtenstein", false), country::named("liecht", true)),
            (country::Country::Liechtenstein, Some(country::Country::Liechtenstein), Some(country::Country::Liechtenstein))
        );
        assert_eq!(
            (country::named("liecht", false), country::named("schweiz", false), country::named("schwe", false), country::named("bern", true)),
            (None, Some(country::Country::Switzerland), None, None)
        );
        let dir = std::env::temp_dir().join(format!("kante-pictures-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("pictures.tsv");
        std::fs::write(&path, "qid\tp18\tp154\tfetched\nQ1\tZytglogge Bern.jpg\t\t2026-12-01\nQ2\t\tMigros logo.svg\t2026-12-01\nQ4\t\t\t2026-12-01\nnot an item\nQ05\tx.jpg\t\t2026-12-01\n").unwrap();
        let pics = Pictures::read(&path).unwrap();
        assert_eq!(pics.len(), 3);
        assert!(Pictures::read(&dir.join("none.tsv")).unwrap().is_empty());
        let _ = std::fs::remove_dir_all(&dir);
        let (mut raw, p) = (RawData::default(), ll(46.95, 7.44));
        raw.add_poi("Zytglogge", "", "Attraction", 40, CLASS_POI, "", "", p, 4);
        raw.add_poi_info(&PoiInfo { wikidata: "Q1".into(), ..Default::default() }, "");
        raw.add_poi("Migros", "", "Supermarket", 34, CLASS_POI, "", "", p, 8);
        raw.add_poi_info(&PoiInfo { brand_wikidata: "Q2".into(), wikidata: "Q1".into(), image: "https://x.ch/a.jpg".into(), ..Default::default() }, "");
        assert_eq!(pictures::wanted(&raw), vec!["Q1", "Q2"]);
        assert!(pics.has("Q1") && pics.has("Q2") && !pics.has("Q3") && pictures::missing(&raw, &pics) == (0, 2));
        raw.add_poi("Bärengraben", "", "Attraction", 40, CLASS_POI, "", "", p, 12);
        raw.add_poi_info(&PoiInfo { wikidata: "Q3".into(), ..Default::default() }, "");
        assert_eq!(pictures::missing(&raw, &pics), (1, 3));
        raw.add_poi("Brunnen", "", "Fountain", 40, CLASS_POI, "", "", p, 16);
        raw.add_poi_info(&PoiInfo { wikidata: "Q4".into(), ..Default::default() }, "");
        assert_eq!((pictures::missing(&raw, &pics), pictures::apply(&mut raw, &pics)), ((1, 4), (1, 1)));
        assert!(PoiInfo::decode(raw.s(raw.pois[3].info)).unwrap().image.is_empty());
        assert_eq!(PoiInfo::decode(raw.s(raw.pois[0].info)).unwrap().image, "https://commons.wikimedia.org/wiki/Special:FilePath/Zytglogge_Bern.jpg?width=400");
        let b = PoiInfo::decode(raw.s(raw.pois[1].info)).unwrap();
        assert_eq!((b.image.as_str(), b.logo.as_str()), ("https://x.ch/a.jpg", "https://commons.wikimedia.org/wiki/Special:FilePath/Migros_logo.svg?width=400"));
    }

    #[test]
    fn compact_house_deltas_outliers_and_interned_poi_info_roundtrip() {
        let ll = LatLon::from_deg;
        let (h1, h2, h99) = (ll(46.9480, 7.4400), ll(46.9481, 7.4401), ll(46.9590, 7.4520));
        let (p1, p2, u1, u2) = (ll(46.9482, 7.4405), ll(46.9485, 7.4410), ll(46.9486, 7.4412), ll(46.9490, 7.4418));
        let mut raw = RawData::default();
        for (n, pos) in [("1", h1), ("2", h2), ("99", h99)] { raw.add_addr("Langgasse", n, "3011", "Bern", pos); }
        let info = PoiInfo {
            website: "https://migros.ch".into(),
            phone: "+41 58 570 00 00".into(),
            opening_hours: "Mo-Sa 07:30-20:00".into(),
            logo: "https://upload.wikimedia.org/migros.svg".into(),
            ..Default::default()
        };
        for (i, (name, pos)) in [("Migros A", p1), ("Migros B", p2)].into_iter().enumerate() {
            raw.add_poi(name, "", "Supermarket", 30, CLASS_POI, "3011", "Bern", pos, 100 + 4 * i as u64);
            raw.add_poi_tags("shop:supermarket", 20);
            raw.add_poi_info(&info, "");
        }
        for (i, pos) in [u1, u2].into_iter().enumerate() { raw.add_tag_only("", "Migros", "Supermarket", "shop:supermarket", "", "", pos, 200 + 4 * i as u64, &info); }
        let built = build_from_raw(&Timetable::default(), &raw);
        let path = std::env::temp_dir().join(format!("kante-search-compact-{}.bin", std::process::id()));
        save(&path, &built).unwrap();
        let ix = load(&path).unwrap();
        let _ = std::fs::remove_file(&path);
        assert!(!ix.h_ov_idx.is_empty() && ix.h_ov_idx.len() == ix.h_ov_pos.len());
        assert_eq!((ix.poi_logos.len(), ix.poi_info.len(), ix.more.u_info.len()), (1, 2, 2));
        for (q, want) in [("Langgasse 1", h1), ("Langgasse 99", h99)] {
            let h = &ix.search(q, None, 1)[0];
            assert_eq!((h.pos, ix.resolve(&h.id).unwrap().pos, ix.reverse(want).unwrap().pos, h.detail.as_str()), (want, want, want, "3011 Bern"), "{q}");
        }
        for (q, want_pos) in [("Migros A", p1), ("Migros B", p2)] {
            let h = &ix.search(q, None, 1)[0];
            assert_eq!((h.pos, h.info.as_deref()), (want_pos, Some(&info)), "{q}");
        }
        let extra: Vec<_> = ix.search_tags(&["shop:supermarket"], "", u1, None, 200.0, 10).into_iter().filter(|h| h.id == "poi:200" || h.id == "poi:204").collect();
        assert!(extra.len() == 2 && extra.iter().all(|h| h.info.as_deref() == Some(&info)));
    }
}
