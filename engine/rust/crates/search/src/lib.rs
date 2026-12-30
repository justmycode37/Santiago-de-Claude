//! Geocoder: stations, street addresses and places behind one type-ahead box.

mod sources;
pub(crate) use kante_core::flat::Arr;
use kante_core::{BBox, LatLon, LocalFrame, StationIdx, Timetable};
use rustc_hash::{FxHashMap, FxHashSet};
use serde::{Deserialize, Serialize};
pub(crate) use sources::{cats, official, osm};
use std::cell::RefCell;
use std::cmp::Ordering;
use std::path::{Path, PathBuf};

pub use pictures::Pictures;
pub use sources::cats::{icon, CLASS_NATURE, CLASS_PLACE_MAJOR, CLASS_PLACE_MINOR, CLASS_POI};
pub use sources::official::{Official, PlaceStats};
pub use sources::osm::RawData;

pub const SEARCH_SCHEMA: &str = "search-v6";
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum HitKind {
    Station,
    Address,
    Poi,
}
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Hit {
    pub kind: HitKind,
    pub id: String,
    pub name: String,
    pub detail: String,
    pub pos: LatLon,
    pub station: Option<StationIdx>,
    pub score: f32,
    #[serde(default)]
    pub icon: String,
    #[serde(default)]
    pub category: String,
    #[serde(default)]
    pub info: Option<Box<PoiInfo>>,
    #[serde(default)]
    pub prominence: Option<u8>,
    #[serde(default)]
    pub tag: String,
}
macro_rules! poi_info {
    ($($f:ident),+ $(,)?) => {
        #[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
        #[serde(rename_all = "camelCase")]
        pub struct PoiInfo { $(#[serde(skip_serializing_if = "String::is_empty", default)] pub $f: String,)+ }
        impl PoiInfo {
            const FIELDS: usize = 11;
            fn fields(&self) -> [&str; Self::FIELDS] { [$(&self.$f),+] }
            fn from_iter(mut it: impl Iterator<Item = String>) -> Self { Self { $($f: it.next().unwrap_or_default()),+ } }
        }
    };
}
poi_info!(cuisine, diet, opening_hours, website, phone, image, wikidata, brand_wikidata, stars, wheelchair, logo);
impl PoiInfo {
    pub fn is_empty(&self) -> bool {
        self.fields().iter().all(|f| f.is_empty())
    }
    pub(crate) fn encode(&self) -> String {
        if self.is_empty() {
            return String::new();
        }
        self.fields().map(|f| f.chars().map(|c| if c.is_control() { ' ' } else { c }).collect::<String>()).join("\x1f")
    }
    pub(crate) fn decode(s: &str) -> Option<PoiInfo> {
        Self::decode_with_logos(s, None)
    }
    fn decode_with_logos(s: &str, logos: Option<&Pool>) -> Option<PoiInfo> {
        if s.is_empty() {
            return None;
        }
        let mut info = Self::from_iter(s.split('\x1f').map(str::to_string));
        if let Some(p) = logos.filter(|_| !info.logo.is_empty()) {
            if let Some(i) = info.logo.parse::<usize>().ok().filter(|&i| i < p.len()) {
                info.logo = p.str(i).into();
            }
        }
        Some(info)
    }
}
fn intern_pool(map: &mut FxHashMap<Box<str>, u32>, pool: &mut Pool, s: &str) -> u32 {
    if let Some(&id) = map.get(s) {
        return id;
    }
    let id = pool.len() as u32;
    pool.push(s.as_bytes());
    map.insert(s.into(), id);
    id
}
struct PoiInfoInterner {
    logo_ids: FxHashMap<Box<str>, u32>,
    info_ids: FxHashMap<Box<str>, u32>,
    infos: Pool,
}
impl PoiInfoInterner {
    fn new(logos: &Pool) -> Self {
        let mut infos = Pool::new();
        infos.push(b"");
        let logo_ids = (0..logos.len()).map(|i| (logos.str(i).into(), i as u32)).collect();
        Self { logo_ids, info_ids: [(Box::from(""), 0)].into_iter().collect(), infos }
    }
    fn intern(&mut self, raw: &str, logos: &mut Pool) -> u32 {
        if raw.is_empty() {
            return 0;
        }
        let mut parts = [""; PoiInfo::FIELDS];
        for (slot, val) in parts.iter_mut().zip(raw.split('\x1f')) {
            *slot = val;
        }
        let logo_buf = (!parts[10].is_empty()).then(|| intern_pool(&mut self.logo_ids, logos, parts[10]).to_string());
        if let Some(ref b) = logo_buf {
            parts[10] = b;
        }
        parts
            .iter()
            .rposition(|p| !p.is_empty())
            .map_or(0, |last| intern_pool(&mut self.info_ids, &mut self.infos, &parts[..=last].join("\x1f")))
    }
}

macro_rules! consts { ($($k:ident: $t:ty = $v:expr),* $(,)?) => { $(const $k: $t = $v;)* }; }
pub(crate) use consts;
macro_rules! push_row { ($($v:expr => $x:expr),* $(,)?) => { $($v.push($x);)* }; }
pub mod near;
pub mod shards;
consts! {
    KIND_STATION: u8 = 0, KIND_POI: u8 = 1, KIND_STREET: u8 = 2, CLS_SHIFT: u32 = 30, CLS_NAME: u32 = 0, CLS_ALT: u32 = 1, CLS_LOC: u32 = 2,
    MINOR: u32 = 1 << 29, ID_MASK: u32 = MINOR - 1, SOLE: u32 = 1 << 31, KEYWORD: u32 = 1 << 30, POST_MASK: u32 = !(SOLE | KEYWORD),
    KEYWORD_MIN_PREFIX: usize = 5, NONE: u32 = u32::MAX, LOC_NONE: u16 = u16::MAX, HOUSE_POS_OUTLIER: i16 = i16::MIN,
    HEAVY_MIN: usize = 6000, HEAVY_TOP: usize = 512, HEAVY_MAX_LEN: usize = 16, MAX_Q: usize = 8,
    Q_FUZZY: u8 = 1, Q_PREFIX: u8 = 2, Q_ALIAS: u8 = 3, Q_EXACT: u8 = 4, TAG_ONLY: u32 = 1 << 31, NO_TAG: u16 = u16::MAX,
    FULL_NAME: u8 = 1, FULL_TOWN: u8 = 2, TOWN_STOP: u8 = 3, MAIN_STATION: u8 = 4,
    STATION_WORDS: &[&[u8]] = &[b"hb", b"hbf", b"bahnhof", b"bhf", b"bf", b"gare", b"stazione", b"sbb", b"cff", b"ffs", b"station"],
}

fn sorted_rank(n: usize, cmp: impl Fn(usize, usize) -> Ordering + Sync) -> (Vec<u32>, Vec<u32>) {
    use rayon::prelude::*;
    let (mut order, mut rank) = ((0..n as u32).collect::<Vec<_>>(), vec![0u32; n]);
    order.par_sort_unstable_by(|&a, &b| cmp(a as usize, b as usize));
    for (r, &old) in order.iter().enumerate() {
        rank[old as usize] = r as u32;
    }
    (order, rank)
}
fn csr_off(n: usize, keys: impl IntoIterator<Item = usize>) -> Vec<u32> {
    let mut off = vec![0u32; n + 1];
    for k in keys {
        off[k + 1] += 1;
    }
    for i in 1..off.len() {
        off[i] += off[i - 1];
    }
    off
}

#[derive(Default, Clone, Serialize, Deserialize)]
struct Pool {
    off: Arr<u32>,
    bytes: Arr<u8>,
}
impl Pool {
    fn new() -> Pool {
        Pool { off: vec![0].into(), bytes: Vec::new().into() }
    }
    fn push(&mut self, s: &[u8]) {
        if self.off.is_empty() {
            self.off.push(0);
        }
        self.bytes.extend_from_slice(s);
        self.off.push(self.bytes.len() as u32);
    }
    #[inline]
    fn len(&self) -> usize {
        self.off.len().saturating_sub(1)
    }
    #[inline]
    fn get(&self, i: usize) -> &[u8] {
        &self.bytes[self.off[i] as usize..self.off[i + 1] as usize]
    }
    #[inline]
    fn str(&self, i: usize) -> &str {
        std::str::from_utf8(self.get(i)).unwrap_or("")
    }
    fn heap(&self) -> usize {
        self.off.len() * 4 + self.bytes.len()
    }
    fn bsearch(&self, mut lo: usize, mut pred: impl FnMut(&[u8]) -> bool) -> usize {
        let mut hi = self.len();
        while lo < hi {
            let mid = (lo + hi) / 2;
            if pred(self.get(mid)) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        lo
    }
}
#[derive(Default, Clone, Serialize, Deserialize)]
struct Grid {
    lat0: i32,
    lon0: i32,
    dlat: i32,
    dlon: i32,
    w: i32,
    h: i32,
    off: Arr<u32>,
    items: Arr<u32>,
}
impl Grid {
    fn build(pts: &[(LatLon, u32)], dlat: i32, dlon: i32) -> Grid {
        let sane =
            |p: &LatLon| (455_000_000..=480_500_000).contains(&p.lat) && (56_000_000..=108_000_000).contains(&p.lon);
        let mut bb = BBox::empty();
        for (p, _) in pts.iter().filter(|(p, _)| sane(p)) {
            bb.extend(p);
        }
        if bb.min.lat > bb.max.lat {
            return Grid { dlat, dlon, off: vec![0].into(), ..Grid::default() };
        }
        let (w, h) = ((bb.max.lon - bb.min.lon) / dlon + 1, (bb.max.lat - bb.min.lat) / dlat + 1);
        let cell =
            |p: &LatLon| ((p.lat - bb.min.lat) / dlat) as usize * w as usize + ((p.lon - bb.min.lon) / dlon) as usize;
        let off = csr_off(w as usize * h as usize, pts.iter().filter(|(p, _)| sane(p)).map(|(p, _)| cell(p)));
        let (mut items, mut cur) = (vec![0; *off.last().unwrap() as usize], off.clone());
        for (p, it) in pts.iter().filter(|(p, _)| sane(p)) {
            let c = cell(p);
            (items[cur[c] as usize], cur[c]) = (*it, cur[c] + 1);
        }
        Grid { lat0: bb.min.lat, lon0: bb.min.lon, dlat, dlon, w, h, off: off.into(), items: items.into() }
    }
    #[inline]
    fn xy(&self, p: LatLon) -> (i32, i32) {
        if self.dlat == 0 {
            return (-1, -1);
        }
        (
            (p.lon as i64 - self.lon0 as i64).div_euclid(self.dlon as i64) as i32,
            (p.lat as i64 - self.lat0 as i64).div_euclid(self.dlat as i64) as i32,
        )
    }
    #[inline]
    fn cell(&self, x: i32, y: i32) -> &[u32] {
        if x < 0 || y < 0 || x >= self.w || y >= self.h {
            return &[];
        }
        let c = y as usize * self.w as usize + x as usize;
        &self.items[self.off[c] as usize..self.off[c + 1] as usize]
    }
    fn for_rings<S>(
        &self,
        p: LatLon,
        max_r: i32,
        mut state: S,
        mut on_item: impl FnMut(&mut S, u32),
        mut stop: impl FnMut(&S, i32) -> bool,
    ) -> S {
        let (cx, cy) = self.xy(p);
        for r in 0..=max_r {
            let mut visit = |x, y| {
                for &it in self.cell(x, y) {
                    on_item(&mut state, it);
                }
            };
            if r == 0 {
                visit(cx, cy);
            } else {
                for d in -r..=r {
                    for (x, y) in [(cx + d, cy - r), (cx + d, cy + r)] {
                        visit(x, y);
                    }
                }
                for d in -r + 1..r {
                    for (x, y) in [(cx - r, cy + d), (cx + r, cy + d)] {
                        visit(x, y);
                    }
                }
            }
            if stop(&state, r) {
                break;
            }
        }
        state
    }
    fn heap(&self) -> usize {
        (self.off.len() + self.items.len()) * 4
    }
}
#[derive(Default, Serialize, Deserialize)]
struct More {
    present: bool,
    tag_names: Vec<String>,
    prom: Arr<u8>,
    tag: Arr<u16>,
    u_code: Arr<u64>,
    u_lat: Arr<i32>,
    u_lon: Arr<i32>,
    u_strs: Pool,
    u_cat: Arr<u16>,
    u_loc: Arr<u16>,
    u_info: Pool,
    u_info_id: Arr<u32>,
    u_prom: Arr<u8>,
    u_tag: Arr<u16>,
    t_off: Arr<u32>,
    t_lat: Arr<i32>,
    t_lon: Arr<i32>,
    t_ref: Arr<u32>,
}
impl More {
    fn heap(&self) -> usize {
        self.tag_names.iter().map(|s| s.len() + 24).sum::<usize>()
            + self.prom.len()
            + self.u_prom.len()
            + (self.tag.len() + self.u_loc.len() + self.u_cat.len() + self.u_tag.len()) * 2
            + (self.u_lat.len()
                + self.u_lon.len()
                + self.u_info_id.len()
                + self.t_off.len()
                + self.t_lat.len()
                + self.t_lon.len()
                + self.t_ref.len())
                * 4
            + self.u_code.len() * 8
            + self.u_strs.heap()
            + self.u_info.heap()
    }
}
#[derive(Default, Serialize, Deserialize)]
pub struct SearchIndex {
    feed_version: String,
    n_stations: u32,
    sources: Vec<String>,
    kind: Arr<u8>,
    stat: Arr<u8>,
    cat: Arr<u16>,
    lat: Arr<i32>,
    lon: Arr<i32>,
    loc: Arr<u16>,
    ext: Arr<u32>,
    strs: Pool,
    cats: Vec<String>,
    locs: Pool,
    vocab: Pool,
    vocab_rev: Arr<u32>,
    npost_off: Arr<u32>,
    npost: Arr<u32>,
    lpost_off: Arr<u32>,
    lpost: Arr<u32>,
    fwd_off: Arr<u32>,
    fwd: Arr<u32>,
    heavy_keys: Pool,
    heavy_off: Arr<u32>,
    heavy: Arr<u32>,
    st_ids: Vec<String>,
    st_doc: Arr<u32>,
    st_sorted: Arr<u32>,
    poi_code: Arr<u64>,
    poi_doc: Arr<u32>,
    poi_info: Pool,
    poi_info_id: Arr<u32>,
    poi_logos: Pool,
    street_doc: Arr<u32>,
    house_off: Arr<u32>,
    h_dpos: Arr<[i16; 2]>,
    h_ov_idx: Arr<u32>,
    h_ov_pos: Arr<LatLon>,
    h_hn: Arr<u32>,
    h_loc: Arr<u16>,
    hn_int: Arr<u32>,
    hn_raw: Pool,
    hn_key: Pool,
    fine: Grid,
    sp_lat: Arr<i32>,
    sp_lon: Arr<i32>,
    sp_street: Arr<u32>,
    dgrid: Grid,
    #[serde(skip)]
    more: More,
}
pub fn save(path: &Path, ix: &SearchIndex) -> anyhow::Result<()> {
    kante_core::io::save(path, SEARCH_SCHEMA, &(ix, &ix.more))
}
pub fn load(path: &Path) -> anyhow::Result<SearchIndex> {
    let (mut ix, more): (SearchIndex, More) = kante_core::io::load(path, SEARCH_SCHEMA)?;
    ix.more = more;
    Ok(ix)
}
#[derive(Clone, Debug, Default, Serialize)]
pub struct Stats {
    pub stations: usize,
    pub places: usize,
    pub streets: usize,
    pub houses: usize,
    pub tokens: usize,
    pub localities: usize,
    pub street_points: usize,
    pub heavy_prefixes: usize,
    pub heap_bytes: usize,
}
pub fn build(tt: &Timetable, pbfs: &[PathBuf], bbox: Option<BBox>) -> anyhow::Result<SearchIndex> {
    build_logged(tt, pbfs, bbox, &mut |_| {})
}
pub fn build_logged(
    tt: &Timetable,
    pbfs: &[PathBuf],
    bbox: Option<BBox>,
    log: &mut dyn FnMut(String),
) -> anyhow::Result<SearchIndex> {
    build_with(tt, pbfs, bbox, &Official::default(), None, log)
}
pub fn build_with(
    tt: &Timetable,
    pbfs: &[PathBuf],
    bbox: Option<BBox>,
    off: &Official,
    pictures: Option<&Path>,
    log: &mut dyn FnMut(String),
) -> anyhow::Result<SearchIndex> {
    let (mut raw, mut complete) =
        (if pbfs.is_empty() { RawData::default() } else { osm::read_pbf(pbfs, bbox, log)? }, false);
    if let Some(path) = pictures {
        match Pictures::read(path) {
            Ok(pics) => {
                let ((missing, wanted), (photos, logos)) =
                    (pictures::missing(&raw, &pics), pictures::apply(&mut raw, &pics));
                complete = missing == 0;
                let tail = if complete { "" } else { ": clients look those up on Wikidata" };
                log(format!(
                    "pictures: {photos} photos and {logos} logos from Wikidata ({} items in {}; {missing} of the {wanted} items wanted not in it{tail})",
                    pics.len(), path.display()
                ));
            }
            Err(e) => log(format!("pictures: none from Wikidata: {e:#}")),
        }
    }
    let mut ix = build_from_raw_with(tt, raw, off, log);
    if complete {
        ix.sources.push("pictures".into());
    }
    if pbfs.iter().any(|p| p.file_name().is_some_and(|n| n.to_string_lossy().starts_with("liechtenstein"))) {
        ix.sources.push("liechtenstein".into());
    }
    Ok(ix)
}
fn assemble(tt: &Timetable, raw: &RawData, off: &Official, log: &mut dyn FnMut(String)) -> SearchIndex {
    let mut ix = build::assemble(tt, raw, off, log);
    attach_tags(&mut ix, raw, log);
    ix
}
pub fn build_from_raw(tt: &Timetable, raw: &RawData) -> SearchIndex {
    assemble(tt, raw, &Official::default(), &mut |_| {})
}
pub fn build_from_raw_with(
    tt: &Timetable,
    mut raw: RawData,
    off: &Official,
    log: &mut dyn FnMut(String),
) -> SearchIndex {
    if !off.localities.is_empty() || !off.names.is_empty() {
        let st = official::add_places(&mut raw, off, &tt.stations.iter().map(|s| s.pos).collect::<Vec<_>>());
        log(format!(
            "official places: {} postcodes; {} localities ({} OpenStreetMap has); {} names ({} OpenStreetMap or the directory has)",
            st.postcodes, st.localities, st.localities_known, st.names, st.names_known
        ));
    }
    assemble(tt, &raw, off, log)
}
pub fn wikidata_wanted(pbfs: &[PathBuf], log: &mut dyn FnMut(String)) -> anyhow::Result<Vec<String>> {
    Ok(pictures::wanted(&osm::read_pbf(pbfs, None, log)?))
}

pub(crate) mod text {
    use kante_core::text::{is_mark, normalize};
    #[derive(Default, Clone)]
    pub struct Toks {
        pub buf: String,
        pub spans: Vec<(u32, u32)>,
    }
    impl Toks {
        pub fn clear(&mut self) {
            self.buf.clear();
            self.spans.clear();
        }
        #[inline]
        pub fn len(&self) -> usize {
            self.spans.len()
        }
        #[inline]
        pub fn get(&self, i: usize) -> &str {
            &self.buf[self.spans[i].0 as usize..self.spans[i].1 as usize]
        }
        pub fn iter(&self) -> impl Iterator<Item = &str> {
            (0..self.len()).map(move |i| self.get(i))
        }
        pub fn push(&mut self, t: &str) {
            self.push_with(|buf| buf.push_str(t));
        }
        fn push_with(&mut self, f: impl FnOnce(&mut String)) {
            let a = self.buf.len() as u32;
            f(&mut self.buf);
            let b = self.buf.len() as u32;
            if b > a {
                self.spans.push((a, b));
            }
        }
    }
    pub fn fold_word(word: &str, out: &mut String) {
        if word.as_bytes().first().is_some_and(u8::is_ascii_digit) {
            return out.push_str(word);
        }
        let mut it = word.chars().peekable();
        while let Some(c) = it.next() {
            out.push(c);
            if matches!(c, 'a' | 'o' | 'u') && it.peek() == Some(&'e') {
                it.next();
            }
        }
    }
    fn canon_in_place(out: &mut String, start: usize) {
        if let Some(rep) = match &out[start..] {
            "sankt" | "saint" => Some("st"),
            "sainte" => Some("ste"),
            "str" => Some("strasse"),
            w if w.len() >= 6 && w.ends_with("str") => return out.push_str("asse"),
            _ => None,
        } {
            out.truncate(start);
            out.push_str(rep);
        }
    }
    fn prep(s: &str) -> std::borrow::Cow<'_, str> {
        const APOS: [char; 4] = ['\'', '’', '`', '´'];
        if !s.contains(APOS) {
            return std::borrow::Cow::Borrowed(s);
        }
        let ch: Vec<char> = s.chars().collect();
        std::borrow::Cow::Owned(
            ch.iter()
                .enumerate()
                .filter(|&(i, &c)| {
                    !(APOS.contains(&c)
                        && ch[..i].iter().rev().find(|&&p| !is_mark(p)).is_some_and(|p| p.is_alphabetic())
                        && matches!(ch.get(i + 1), Some('s' | 'S'))
                        && !ch.get(i + 2).is_some_and(|&n| n.is_alphanumeric() || is_mark(n)))
                })
                .map(|(_, &c)| c)
                .collect(),
        )
    }
    const MINOR_W: &str = "de du des la le les l d der die das den dem von vom zum zur am an im in auf bei of the di del della dei da al alla sur sous en et und e a ob";
    const FILLER_W: &str = "in im bei near nahe pres vicino at adresse address adr indirizzo hausnummer hausnr nr no numero num plz postleitzahl npa cap postcode zip code postal \
        postale ch schweiz suisse svizzera switzerland svizra swiss gemeinde commune comune municipality dorf village villaggio ort ortschaft localite localita \
        stadt ville citta city town quartier quartiere district kanton canton cantone";
    pub fn is_minor(tok: &str) -> bool {
        MINOR_W.split(' ').any(|w| w == tok)
    }
    pub fn is_filler(tok: &str) -> bool {
        FILLER_W.split(' ').any(|w| w == tok)
    }
    fn tokenize_raw(s: &str, out: &mut Toks, skip_last_canon: bool) {
        let n = normalize(&prep(s));
        let last =
            if skip_last_canon { n.split(' ').filter(|w| !w.is_empty()).count().saturating_sub(1) } else { usize::MAX };
        for (i, w) in n.split(' ').filter(|w| !w.is_empty()).enumerate() {
            out.push_with(|buf| {
                let st = buf.len();
                fold_word(w, buf);
                if i != last {
                    canon_in_place(buf, st);
                }
            });
        }
    }
    pub fn tokenize_into(s: &str, out: &mut Toks) {
        tokenize_raw(s, out, false);
    }
    pub fn tokenize_query(s: &str, out: &mut Toks) {
        tokenize_raw(s, out, true);
    }
    pub fn tokens(s: &str) -> Vec<String> {
        let mut t = Toks::default();
        tokenize_into(s, &mut t);
        t.iter().map(str::to_string).collect()
    }
    pub const ALIASES: &str = "sankt=st,saint=st,sainte=ste,str=strasse,hbf=hb,hauptbahnhof=hb,bhf=bahnhof,airport=flughafen,airport=aroport,airport=aroporto,\
        flughafen=aroport,aroport=flughafen,genf=geneve,geneva=geneve,ginevra=geneve,bale=basel,basle=basel,basilea=basel,berne=bern,berna=bern,\
        zurigo=zurich,lucerne=luzern,lucerna=luzern,losanna=lausanne,neunburg=neuchatel,freiburg=fribourg,friburgo=fribourg,sitten=sion,siders=sierre,\
        coira=chur,coire=chur,soleure=solothurn,soletta=solothurn,schaffhouse=schaffhausen,sciaffusa=schaffhausen,delsberg=delemont,pruntrut=porrentruy,\
        morat=murten,martinach=martigny,bienne=biel,winterthour=winterthur,av=avenu,ave=avenu,ch=chemin,rte=route,bd=boulevard,bvd=boulevard,\
        boul=boulevard,pl=place,pl=platz,imp=impasse";
    pub fn within1(q: &[u8], t: &[u8], prefix: bool) -> bool {
        let (n, i) = (q.len(), q.iter().zip(t).take_while(|(a, b)| a == b).count());
        if i == n {
            return prefix || t.len() <= n + 1;
        }
        if (prefix && i + 1 >= n) || i == t.len() {
            return !prefix && n - i <= 1;
        }
        let (qr, tr) = (&q[i..], &t[i..]);
        let eq = |a: &[u8], b: &[u8]| if prefix { b.starts_with(a) } else { a == b };
        eq(&qr[1..], &tr[1..])
            || eq(&qr[1..], tr)
            || eq(qr, &tr[1..])
            || (qr.len() >= 2 && tr.len() >= 2 && qr[0] == tr[1] && qr[1] == tr[0] && eq(&qr[2..], &tr[2..]))
    }
    pub fn is_house_number(t: &str) -> bool {
        let (b, d) = (t.as_bytes(), t.bytes().take_while(u8::is_ascii_digit).count());
        d > 0 && d <= 4 && b.len() <= 7 && b.len() - d <= 3 && b[d..].iter().all(u8::is_ascii_lowercase)
    }
    pub fn outbuilding_of(hn: &str) -> &str {
        let Some((h, n)) = hn.rsplit_once('.') else { return hn };
        let d = h.bytes().take_while(u8::is_ascii_digit).count();
        let t = h[d..].trim_start();
        if d > 0
            && t.len() <= 1
            && t.bytes().all(|c| c.is_ascii_alphabetic())
            && (1..=3).contains(&n.len())
            && n.bytes().all(|c| c.is_ascii_digit())
        {
            h
        } else {
            hn
        }
    }
    pub fn leading_int(s: &str) -> u32 {
        let d = s.bytes().take_while(u8::is_ascii_digit).count();
        if d == 0 || d > 8 {
            u32::MAX
        } else {
            s[..d].parse().unwrap_or(u32::MAX)
        }
    }
}

mod country {
    use kante_core::LatLon;
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub enum Country {
        Switzerland,
        Liechtenstein,
    }
    pub fn named(tok: &str, last: bool) -> Option<Country> {
        let hit = |ws: &str| ws.split(' ').any(|w| w == tok || (last && tok.len() >= 5 && w.starts_with(tok)));
        if hit("schweiz suisse svizzera svizra switzerland") {
            Some(Country::Switzerland)
        } else if hit("liechtenstein furstentum") {
            Some(Country::Liechtenstein)
        } else {
            None
        }
    }
    const LI_BORDER: &[(f64, f64)] = &[
        (47.0633, 9.4717),
        (47.0518, 9.4758),
        (47.0546, 9.4769),
        (47.0561, 9.4823),
        (47.0525, 9.4819),
        (47.0491, 9.4858),
        (47.0562, 9.4913),
        (47.0542, 9.4995),
        (47.0571, 9.5000),
        (47.0568, 9.5121),
        (47.0601, 9.5165),
        (47.0651, 9.5398),
        (47.0588, 9.5516),
        (47.0503, 9.5545),
        (47.0484, 9.5589),
        (47.0528, 9.5729),
        (47.0527, 9.5822),
        (47.0590, 9.5998),
        (47.0618, 9.6035),
        (47.0608, 9.6071),
        (47.0645, 9.6117),
        (47.0668, 9.6111),
        (47.0695, 9.6134),
        (47.0752, 9.6105),
        (47.0794, 9.6115),
        (47.0781, 9.6187),
        (47.0825, 9.6235),
        (47.0834, 9.6335),
        (47.0962, 9.6357),
        (47.1012, 9.6344),
        (47.1055, 9.6282),
        (47.1075, 9.6285),
        (47.1080, 9.6230),
        (47.1105, 9.6208),
        (47.1146, 9.6246),
        (47.1191, 9.6252),
        (47.1281, 9.6350),
        (47.1326, 9.6247),
        (47.1385, 9.6250),
        (47.1414, 9.6226),
        (47.1459, 9.6258),
        (47.1471, 9.6233),
        (47.1516, 9.6207),
        (47.1475, 9.6140),
        (47.1492, 9.6053),
        (47.1568, 9.6002),
        (47.1588, 9.6009),
        (47.1629, 9.5967),
        (47.1711, 9.5794),
        (47.1695, 9.5727),
        (47.1703, 9.5646),
        (47.1732, 9.5673),
        (47.1756, 9.5731),
        (47.1781, 9.5743),
        (47.1908, 9.5726),
        (47.1958, 9.5803),
        (47.2000, 9.5811),
        (47.2053, 9.5849),
        (47.2089, 9.5785),
        (47.2137, 9.5756),
        (47.2198, 9.5685),
        (47.2241, 9.5585),
        (47.2225, 9.5554),
        (47.2238, 9.5554),
        (47.2237, 9.5518),
        (47.2419, 9.5672),
        (47.2505, 9.5595),
        (47.2613, 9.5395),
        (47.2651, 9.5398),
        (47.2660, 9.5364),
        (47.2706, 9.5307),
        (47.2625, 9.5301),
        (47.2440, 9.5205),
        (47.2202, 9.5016),
        (47.2113, 9.4996),
        (47.1965, 9.4898),
        (47.1814, 9.4858),
        (47.1630, 9.4913),
        (47.1498, 9.4997),
        (47.1424, 9.5072),
        (47.1320, 9.5118),
        (47.1055, 9.5189),
        (47.0966, 9.5193),
        (47.0856, 9.5135),
        (47.0738, 9.4923),
        (47.0670, 9.4751),
    ];
    pub fn in_liechtenstein(p: LatLon) -> bool {
        let (lat, lon) = (p.lat_deg(), p.lon_deg());
        (47.04..=47.28).contains(&lat)
            && (9.47..=9.64).contains(&lon)
            && kante_core::geo::planar::in_ring_by((lon, lat), LI_BORDER.len(), |i| (LI_BORDER[i].1, LI_BORDER[i].0))
    }
    pub fn of(p: LatLon) -> Country {
        if in_liechtenstein(p) {
            Country::Liechtenstein
        } else {
            Country::Switzerland
        }
    }
}

mod pictures {
    use crate::{cats, PoiInfo, RawData};
    use rustc_hash::FxHashMap;
    use std::path::Path;
    #[derive(Default)]
    pub struct Pictures {
        items: FxHashMap<String, (String, String)>,
    }
    fn file_name(v: &str) -> String {
        let v = v.trim();
        if v.is_empty() || v.len() > 240 || v.contains(char::is_control) {
            String::new()
        } else {
            v.into()
        }
    }
    impl Pictures {
        pub fn read(path: &Path) -> anyhow::Result<Pictures> {
            let text = match std::fs::read_to_string(path) {
                Ok(t) => t,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Pictures::default()),
                Err(e) => return Err(anyhow::anyhow!("{}: {e}", path.display())),
            };
            Ok(Pictures {
                items: text
                    .lines()
                    .filter_map(|line| {
                        let mut f = line.split('\t');
                        let qid = f.next()?.trim();
                        cats::is_qid(qid).then(|| {
                            (qid.into(), (file_name(f.next().unwrap_or("")), file_name(f.next().unwrap_or(""))))
                        })
                    })
                    .collect(),
            })
        }
        pub fn len(&self) -> usize {
            self.items.len()
        }
        pub fn is_empty(&self) -> bool {
            self.items.is_empty()
        }
        pub fn has(&self, qid: &str) -> bool {
            self.items.contains_key(qid)
        }
    }
    pub fn apply(raw: &mut RawData, pics: &Pictures) -> (usize, usize) {
        if pics.is_empty() {
            return (0, 0);
        }
        let (mut photos, mut logos) = (0, 0);
        for p in raw.pois.iter_mut().chain(raw.extra.iter_mut()) {
            let Some(mut info) = PoiInfo::decode(&raw.text[p.info.off as usize..(p.info.off + p.info.len) as usize])
            else {
                continue;
            };
            let set = |dst: &mut String, qid: &str, f: fn(&(String, String)) -> &str| {
                pics.items
                    .get(qid)
                    .map(f)
                    .filter(|s| !s.is_empty())
                    .is_some_and(|v| (*dst = cats::commons_file(v), true).1)
            };
            let (ph, lg) = (
                info.image.is_empty() && set(&mut info.image, &info.wikidata, |x| &x.0),
                set(&mut info.logo, &info.brand_wikidata, |x| &x.1),
            );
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
        let mut out: Vec<String> = raw
            .pois
            .iter()
            .chain(raw.extra.iter())
            .filter_map(|p| PoiInfo::decode(raw.s(p.info)))
            .flat_map(|info| {
                [
                    (info.image.is_empty() && !info.wikidata.is_empty()).then_some(info.wikidata),
                    (!info.brand_wikidata.is_empty()).then_some(info.brand_wikidata),
                ]
                .into_iter()
                .flatten()
            })
            .collect();
        out.sort_unstable();
        out.dedup();
        out
    }
}

mod build {
    use crate::{
        text::{self, Toks},
        *,
    };
    use kante_core::text::normalize;
    use rayon::prelude::*;
    use std::time::Instant;
    #[derive(Default)]
    struct Interner {
        map: FxHashMap<Box<str>, u32>,
        items: Vec<Box<str>>,
        count: Vec<u32>,
    }
    impl Interner {
        fn with_empty() -> Interner {
            let mut i = Interner::default();
            i.get("");
            i
        }
        fn get(&mut self, s: &str) -> u32 {
            if let Some(&i) = self.map.get(s) {
                return (self.count[i as usize] += 1, i).1;
            }
            let i = self.items.len() as u32;
            self.map.insert(s.into(), i);
            push_row!(self.items => s.into(), self.count => 1);
            i
        }
    }
    struct Keyed {
        raw: Interner,
        key_of: Vec<u32>,
        keys: Interner,
        best: Vec<u32>,
    }
    impl Keyed {
        fn new() -> Keyed {
            let mut k =
                Keyed { raw: Interner::with_empty(), key_of: vec![0], keys: Interner::with_empty(), best: Vec::new() };
            k.raw.count[0] = 0;
            k
        }
        fn get(&mut self, s: &str, keyf: impl Fn(&str) -> String) -> u32 {
            let (n, r) = (self.raw.items.len(), self.raw.get(s) as usize);
            if r == n {
                self.key_of.push(self.keys.get(&keyf(s)));
            }
            self.key_of[r]
        }
        fn finish(&mut self) {
            (self.best, self.raw.count[0]) = (vec![0; self.keys.items.len()], u32::MAX);
            let mut best_n = vec![0u32; self.keys.items.len()];
            for (r, &k) in self.key_of.iter().enumerate() {
                if self.raw.count[r] > best_n[k as usize] {
                    (best_n[k as usize], self.best[k as usize]) = (self.raw.count[r], r as u32);
                }
            }
        }
        fn display(&self, key: u32) -> &str {
            &self.raw.items[self.best[key as usize] as usize]
        }
    }
    fn vote<T: PartialEq>(cur: &mut T, votes: &mut i32, val: T) -> bool {
        if *cur == val {
            *votes += 1;
        } else if *votes <= 1 {
            return ((*cur, *votes) = (val, 1), true).1;
        } else {
            *votes -= 1;
        }
        false
    }
    fn street_key(s: &str) -> String {
        text::tokens(s).join(" ")
    }
    fn clean_postcode(s: &str) -> &str {
        let s = s.trim();
        if s.is_empty() || s.len() > 8 || !s.bytes().all(|b| b.is_ascii_alphanumeric()) {
            ""
        } else {
            s
        }
    }
    fn stat_u8(score: f32) -> u8 {
        (score * 2.0).round().clamp(0.0, 255.0) as u8
    }
    consts! { L0_LAT: i32 = 13_500, L0_LON: i32 = 19_700, KM_LAT: i32 = 90_000, KM_LON: i32 = 131_000 }
    #[derive(Clone, Copy)]
    struct Rep {
        key: (u32, u32),
        pos: LatLon,
        votes: i32,
    }
    #[derive(Clone, Copy)]
    struct A {
        skey: u32,
        hn: u32,
        pid: u32,
        cid: u32,
        pos: LatLon,
    }
    #[derive(Clone, Copy)]
    struct H {
        street: u32,
        hn: u32,
        pos: LatLon,
        loc: u16,
    }
    #[derive(Default)]
    struct StreetB {
        skey: u32,
        cid: u32,
        way_n: u32,
        way_lat: i64,
        way_lon: i64,
        way_pid: u32,
        way_votes: i32,
        way_best: (f32, LatLon),
        pos: LatLon,
        loc: u16,
        n_houses: u32,
        multi_pc: bool,
        pids: Vec<u32>,
    }
    struct Resolver {
        street_cell: FxHashMap<(u32, i32, i32), (u32, u32)>,
        levels: Vec<FxHashMap<(i32, i32), Rep>>,
    }
    impl Resolver {
        fn level_cell(k: usize, p: LatLon) -> (i32, i32) {
            (p.lat.div_euclid(L0_LAT << (2 * k)), p.lon.div_euclid(L0_LON << (2 * k)))
        }
        fn build(addrs: &[A]) -> Resolver {
            let complete = |a: &&A| a.pid != 0 && a.cid != 0;
            let (street_cell, levels) = rayon::join(
                || {
                    addrs.iter().filter(complete).fold(FxHashMap::default(), |mut m, a| {
                        m.entry((a.skey, a.pos.lat.div_euclid(KM_LAT), a.pos.lon.div_euclid(KM_LON)))
                            .or_insert((a.pid, a.cid));
                        m
                    })
                },
                || {
                    (0..4usize)
                        .into_par_iter()
                        .map(|k| {
                            addrs.iter().filter(complete).fold(FxHashMap::<_, Rep>::default(), |mut m, a| {
                                let e = m.entry(Self::level_cell(k, a.pos)).or_insert(Rep {
                                    key: (a.pid, a.cid),
                                    pos: a.pos,
                                    votes: 0,
                                });
                                if vote(&mut e.key, &mut e.votes, (a.pid, a.cid)) {
                                    e.pos = a.pos;
                                }
                                m
                            })
                        })
                        .collect()
                },
            );
            Resolver { street_cell, levels }
        }
        fn locate(&self, p: LatLon) -> Option<(u32, u32)> {
            self.levels.iter().enumerate().find_map(|(k, m)| {
                let (cy, cx) = Self::level_cell(k, p);
                (-1..=1)
                    .flat_map(|dy| (-1..=1).map(move |dx| (cy + dy, cx + dx)))
                    .filter_map(|c| m.get(&c).map(|r| (r.pos.dist_m(&p), r.key)))
                    .min_by(|a, b| a.0.total_cmp(&b.0))
                    .map(|b| b.1)
            })
        }
        fn near(&self, skey: u32, p: LatLon) -> Option<(u32, u32)> {
            let (cy, cx) = (p.lat.div_euclid(KM_LAT), p.lon.div_euclid(KM_LON));
            (skey != 0)
                .then(|| {
                    [(0, 0), (0, 1), (0, -1), (1, 0), (-1, 0), (1, 1), (1, -1), (-1, 1), (-1, -1)]
                        .into_iter()
                        .find_map(|(dy, dx)| self.street_cell.get(&(skey, cy + dy, cx + dx)).copied())
                })
                .flatten()
                .or_else(|| self.locate(p))
        }
    }
    type RegionMaps = (FxHashMap<(u32, u32), (u32, u32)>, FxHashMap<u32, u32>);
    fn cached(cache: &mut [u32], idx: u32, f: impl FnOnce() -> u32) -> u32 {
        let slot = &mut cache[idx as usize];
        if *slot == u32::MAX {
            *slot = f();
        }
        *slot
    }
    fn merge_register(
        off: &Official,
        addrs: &mut Vec<A>,
        streets_k: &mut Keyed,
        cities_k: &mut Keyed,
        pcs: &mut Interner,
        hns: &mut Interner,
        log: &mut dyn FnMut(String),
    ) -> RegionMaps {
        let ((by_loc, by_pc), n, n_osm): (RegionMaps, usize, usize) = (Default::default(), off.strs.len(), addrs.len());
        let (mut c_st, mut c_hn, mut c_pc, mut c_city) =
            (vec![u32::MAX; n], vec![u32::MAX; n], vec![u32::MAX; n], vec![u32::MAX; n]);
        let mut votes: FxHashMap<(u32, u32), ((u32, u32), i32)> = FxHashMap::default();
        for a in &off.addrs {
            let x = A {
                skey: cached(&mut c_st, a.street, || streets_k.get(off.s(a.street), street_key)),
                hn: cached(&mut c_hn, a.hn, || hns.get(off.s(a.hn))),
                pid: cached(&mut c_pc, a.pc, || pcs.get(clean_postcode(off.s(a.pc)))),
                cid: cached(&mut c_city, a.loc, || cities_k.get(off.s(a.loc), normalize)),
                pos: a.pos,
            };
            if x.skey == 0 {
                continue;
            }
            let e = votes.entry((x.pid, x.cid)).or_insert(((a.com, a.canton), 0));
            vote(&mut e.0, &mut e.1, (a.com, a.canton));
            addrs.push(x);
        }
        let (mut share, mut by_loc, mut by_pc): (FxHashMap<(u32, u32), f32>, _, _) =
            (Default::default(), by_loc, by_pc);
        for l in &off.localities {
            let pid = pcs.get(clean_postcode(off.s(l.pc)));
            by_pc.entry(pid).or_insert(l.canton);
            if let Some(&cid) = cities_k.keys.map.get(normalize(off.s(l.name)).as_str()) {
                let s = share.entry((pid, cid)).or_insert(-1.0);
                if l.share > *s {
                    (*s, _) = (l.share, by_loc.insert((pid, cid), (l.com, l.canton)));
                }
            }
        }
        by_loc.extend(votes.into_iter().map(|(k, (v, _))| (k, v)));
        if addrs.len() == n_osm {
            return (by_loc, by_pc);
        }
        let mut norm = Interner::default();
        let hnorm: Vec<u32> = hns.items.iter().map(|s| norm.get(&normalize(s))).collect();
        let (key, mut by_key) =
            (|a: &A| (a.skey, hnorm[a.hn as usize]), (n_osm as u32..addrs.len() as u32).collect::<Vec<_>>());
        by_key.par_sort_unstable_by_key(|&i| key(&addrs[i as usize]));
        let twin: Vec<bool> = addrs[..n_osm]
            .par_iter()
            .map(|a| {
                let (k, lo) = (key(a), by_key.partition_point(|&i| key(&addrs[i as usize]) < key(a)));
                by_key[lo..]
                    .iter()
                    .take_while(|&&i| key(&addrs[i as usize]) == k)
                    .any(|&i| addrs[i as usize].pos.dist_m(&a.pos) < 50.0)
            })
            .collect();
        let (n_twins, mut tw) = (twin.iter().filter(|&&t| t).count(), twin.into_iter());
        addrs.retain(|_| !tw.next().unwrap_or(false));
        log(format!("build: {} addresses from the register; {n_twins} of OpenStreetMap's {n_osm} are among them, {} only in OpenStreetMap",
            addrs.len() - (n_osm - n_twins), n_osm - n_twins));
        (by_loc, by_pc)
    }
    pub(super) fn index_words(ix: &mut SearchIndex, fwd: Vec<u32>, fwd_off: Vec<u32>, n_name_of: &[u8]) {
        let n_vocab = ix.vocab.len();
        let ncount =
            csr_off(n_vocab, fwd.iter().filter(|&&e| e >> CLS_SHIFT != CLS_LOC).map(|&e| (e & ID_MASK) as usize));
        let lcount =
            csr_off(n_vocab, fwd.iter().filter(|&&e| e >> CLS_SHIFT == CLS_LOC).map(|&e| (e & ID_MASK) as usize));
        let (mut npost, mut lpost, mut nc, mut lc) = (
            vec![0u32; ncount[n_vocab] as usize],
            vec![0u32; lcount[n_vocab] as usize],
            ncount.clone(),
            lcount.clone(),
        );
        for (di, &n_name) in n_name_of.iter().enumerate() {
            for &e in &fwd[fwd_off[di] as usize..fwd_off[di + 1] as usize] {
                let (id, cls) = ((e & ID_MASK) as usize, e >> CLS_SHIFT);
                if cls == CLS_LOC {
                    (lpost[lc[id] as usize], lc[id]) = (di as u32, lc[id] + 1);
                } else {
                    let v = di as u32
                        | if cls == CLS_NAME && n_name == 1 { SOLE } else { 0 }
                        | if cls == CLS_ALT && e & MINOR != 0 { KEYWORD } else { 0 };
                    (npost[nc[id] as usize], nc[id]) = (v, nc[id] + 1);
                }
            }
        }
        let mut heavy = Vec::new();
        for l in 1..=HEAVY_MAX_LEN {
            let mut i = 0;
            while i < n_vocab {
                let t = ix.vocab.get(i);
                if t.len() < l {
                    i += 1;
                } else {
                    let (p, mut j) = (&t[..l], i + 1);
                    while j < n_vocab && ix.vocab.get(j).starts_with(p) {
                        j += 1;
                    }
                    let range = &npost[ncount[i] as usize..ncount[j] as usize];
                    if range.len() > HEAVY_MIN {
                        let mut v: Vec<u32> = range
                            .iter()
                            .filter(|&&d| l >= KEYWORD_MIN_PREFIX || d & KEYWORD == 0)
                            .map(|&d| d & POST_MASK)
                            .collect();
                        keep_smallest(&mut v, HEAVY_TOP * 4);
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
            ix.heavy.extend_from_slice(v);
            push_row!(ix.heavy_keys => k, ix.heavy_off => ix.heavy.len() as u32);
        }
        drop(heavy);
        let mut rev: Vec<u32> = (0..n_vocab as u32).collect();
        rev.par_sort_unstable_by(|&a, &b| {
            ix.vocab.get(a as usize).iter().rev().cmp(ix.vocab.get(b as usize).iter().rev())
        });
        (ix.vocab_rev, ix.npost_off, ix.npost, ix.lpost_off, ix.lpost, ix.fwd_off, ix.fwd) =
            (rev.into(), ncount.into(), npost.into(), lcount.into(), lpost.into(), fwd_off.into(), fwd.into());
    }

    pub(crate) fn assemble(tt: &Timetable, raw: &RawData, off: &Official, log: &mut dyn FnMut(String)) -> SearchIndex {
        let t0 = Instant::now();
        let mut ix = SearchIndex {
            feed_version: tt.feed_version.clone(),
            n_stations: tt.stations.len() as u32,
            sources: off.sources.iter().map(|s| s.to_string()).collect(),
            ..Default::default()
        };
        let (mut streets_k, mut cities_k, mut pcs, mut hns) =
            (Keyed::new(), Keyed::new(), Interner::with_empty(), Interner::default());
        let mut addrs: Vec<A> = raw
            .addrs
            .iter()
            .filter(|a| !a.pos.is_none())
            .filter_map(|a| {
                let (hn, skey) = (raw.s(a.hn), streets_k.get(raw.s(a.street), street_key));
                (skey != 0 && !hn.is_empty()).then(|| A {
                    skey,
                    hn: hns.get(hn),
                    pid: pcs.get(clean_postcode(raw.s(a.postcode))),
                    cid: cities_k.get(raw.s(a.city), normalize),
                    pos: a.pos,
                })
            })
            .collect();
        let (reg_by_loc, reg_by_pc) =
            merge_register(off, &mut addrs, &mut streets_k, &mut cities_k, &mut pcs, &mut hns, log);
        let poi_pre: Vec<_> = raw
            .pois
            .iter()
            .map(|p| {
                let skey = if p.street.len > 0 {
                    streets_k.keys.map.get(street_key(raw.s(p.street)).as_str()).copied().unwrap_or(0)
                } else {
                    0
                };
                (skey, pcs.get(clean_postcode(raw.s(p.postcode))), cities_k.get(raw.s(p.city), normalize))
            })
            .collect();
        let res = Resolver::build(&addrs);
        let mut pc_votes: FxHashMap<(u32, u32), u32> = FxHashMap::default();
        for a in addrs.iter().filter(|a| a.pid != 0 && a.cid != 0) {
            *pc_votes.entry((a.pid, a.cid)).or_insert(0) += 1;
        }
        let mut pc_city: FxHashMap<u32, (u32, u32)> = FxHashMap::default();
        for (&(pid, cid), &n) in &pc_votes {
            let e = pc_city.entry(pid).or_insert((cid, n));
            if (n, std::cmp::Reverse(cid)) > (e.1, std::cmp::Reverse(e.0)) {
                *e = (cid, n);
            }
        }
        drop(pc_votes);
        let fill = |skey: u32, pid: u32, cid: u32, pos: LatLon| match (pid != 0, cid != 0) {
            (true, true) => (pid, cid),
            (true, false) => {
                (pid, pc_city.get(&pid).map(|c| c.0).or_else(|| res.near(skey, pos).map(|l| l.1)).unwrap_or(0))
            }
            (false, true) => res
                .near(skey, pos)
                .filter(|&(_, c)| c == cid)
                .or_else(|| res.locate(pos).filter(|&(_, c)| c == cid))
                .unwrap_or((0, cid)),
            (false, false) => res.near(skey, pos).unwrap_or((0, 0)),
        };
        let n_incomplete = addrs.iter().filter(|a| a.pid == 0 || a.cid == 0).count();
        addrs.par_iter_mut().for_each(|a| {
            if a.pid == 0 || a.cid == 0 {
                (a.pid, a.cid) = fill(a.skey, a.pid, a.cid, a.pos);
            }
        });
        log(format!(
            "build: {} address points, {n_incomplete} without city or postcode, {} still incomplete after fill-in ({:.1}s)",
            addrs.len(), addrs.iter().filter(|a| a.pid == 0 || a.cid == 0).count(), t0.elapsed().as_secs_f32()
        ));
        let ((mut st_ids, mut streets), (mut loc_ids, mut loc_list)) =
            ((FxHashMap::default(), Vec::<StreetB>::new()), (FxHashMap::default(), Vec::<(u32, u32)>::new()));
        let mut get_street = |streets: &mut Vec<StreetB>, skey: u32, cid: u32, pos: LatLon| -> u32 {
            let cell =
                if cid == 0 { (pos.lat.div_euclid(KM_LAT * 10), pos.lon.div_euclid(KM_LON * 10)) } else { (0, 0) };
            *st_ids.entry((skey, cid, cell.0, cell.1)).or_insert_with(|| {
                streets.push(StreetB {
                    skey,
                    cid,
                    way_best: (f32::MAX, LatLon::NONE),
                    pos: LatLon::NONE,
                    loc: LOC_NONE,
                    ..Default::default()
                });
                streets.len() as u32 - 1
            })
        };
        let mut get_loc = |loc_list: &mut Vec<(u32, u32)>, pid: u32, cid: u32| -> u16 {
            if pid == 0 && cid == 0 {
                return LOC_NONE;
            }
            *loc_ids.entry((pid, cid)).or_insert_with(|| {
                assert!(loc_list.len() < LOC_NONE as usize, "search localities exceed u16, split the extract");
                loc_list.push((pid, cid));
                (loc_list.len() - 1) as u16
            })
        };
        let hn_keys: Vec<String> = hns.items.iter().map(|s| normalize(s)).collect();
        let hn_key = |i: usize| (text::leading_int(&hn_keys[i]), &hn_keys[i], &hns.items[i]);
        let (hn_order, hn_rank) = sorted_rank(hns.items.len(), |a, b| hn_key(a).cmp(&hn_key(b)));
        (ix.hn_raw, ix.hn_key) = (Pool::new(), Pool::new());
        for &old in &hn_order {
            push_row!(ix.hn_int => text::leading_int(&hn_keys[old as usize]), ix.hn_raw => hns.items[old as usize].as_bytes(), ix.hn_key => hn_keys[old as usize].as_bytes());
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
            if kept
                .last()
                .is_none_or(|l| l.street != h.street || ix.hn_key.get(l.hn as usize) != ix.hn_key.get(h.hn as usize))
            {
                group = kept.len();
            }
            if !kept[group..].iter().any(|k| k.pos.dist_m(&h.pos) < 100.0) {
                kept.push(*h);
            }
        }
        houses = kept;
        let seg_keys: Vec<u32> = raw.segs.iter().map(|s| streets_k.get(raw.s(s.name), street_key)).collect();
        let seg_locs: Vec<_> = raw
            .segs
            .par_iter()
            .zip(seg_keys.par_iter())
            .map(|(s, &skey)| {
                if skey == 0 || s.len == 0 {
                    (0, 0)
                } else {
                    res.near(skey, raw.seg_pts[(s.start + s.len / 2) as usize]).unwrap_or((0, 0))
                }
            })
            .collect();
        let mut seg_street = vec![NONE; raw.segs.len()];
        for (i, s) in raw.segs.iter().enumerate().filter(|&(i, s)| seg_keys[i] != 0 && s.len > 0) {
            let (pts, (pid, cid)) = (&raw.seg_pts[s.start as usize..(s.start + s.len) as usize], seg_locs[i]);
            let si = get_street(&mut streets, seg_keys[i], cid, pts[pts.len() / 2]);
            seg_street[i] = si;
            let st = &mut streets[si as usize];
            for p in pts {
                (st.way_lat, st.way_lon) = (st.way_lat + p.lat as i64, st.way_lon + p.lon as i64);
            }
            st.way_n += pts.len() as u32;
            vote(&mut st.way_pid, &mut st.way_votes, pid);
        }
        drop(seg_locs);
        streets_k.finish();
        cities_k.finish();
        let mut sp = Vec::new();
        for (i, s) in raw.segs.iter().enumerate().filter(|&(i, _)| seg_street[i] != NONE) {
            let (si, pts) = (seg_street[i], &raw.seg_pts[s.start as usize..(s.start + s.len) as usize]);
            let st = &mut streets[si as usize];
            let c = LatLon { lat: (st.way_lat / st.way_n as i64) as i32, lon: (st.way_lon / st.way_n as i64) as i32 };
            for p in pts {
                let d = c.dist_m(p);
                if d < st.way_best.0 {
                    st.way_best = (d, *p);
                }
            }
            sp.push((pts[0], si));
            let mut acc = 0.0f32;
            for w in pts.windows(2) {
                let len = w[0].dist_m(&w[1]);
                if len > 5_000.0 {
                    acc = 40.0;
                } else {
                    let mut at = 40.0 - acc;
                    while at < len {
                        sp.push((w[0].lerp(&w[1], at / len), si));
                        at += 40.0;
                    }
                    acc = (acc + len) % 40.0;
                }
            }
        }
        let house_off = csr_off(streets.len(), houses.iter().map(|h| h.street as usize));
        for (si, st) in streets.iter_mut().enumerate() {
            let hs = &houses[house_off[si] as usize..house_off[si + 1] as usize];
            st.n_houses = hs.len() as u32;
            if hs.is_empty() {
                (st.pos, st.loc) = (st.way_best.1, get_loc(&mut loc_list, st.way_pid, st.cid));
                if st.way_pid != 0 {
                    st.pids.push(st.way_pid);
                }
                continue;
            }
            city_houses[st.cid as usize] += hs.len() as u32;
            let (la, lo) = hs.iter().fold((0i64, 0i64), |(a, b), h| (a + h.pos.lat as i64, b + h.pos.lon as i64));
            let c = LatLon { lat: (la / hs.len() as i64) as i32, lon: (lo / hs.len() as i64) as i32 };
            st.pos = hs.iter().map(|h| h.pos).min_by(|a, b| c.dist_m(a).total_cmp(&c.dist_m(b))).unwrap_or(c);
            let mut hl: Vec<u16> = hs.iter().map(|h| h.loc).filter(|&l| l != LOC_NONE).collect();
            hl.sort_unstable();
            let mut best = (0usize, LOC_NONE);
            for g in hl.chunk_by(|a, b| a == b) {
                let pid = loc_list[g[0] as usize].0;
                if pid != 0 && !st.pids.contains(&pid) && st.pids.len() < 8 {
                    st.pids.push(pid);
                }
                if g.len() > best.0 {
                    best = (g.len(), g[0]);
                }
            }
            (st.loc, st.multi_pc) = (best.1, st.pids.len() > 1);
        }
        ix.house_off = house_off.into();
        log(format!(
            "build: {} streets, {} houses, {} street points ({:.1}s)",
            streets.len(),
            houses.len(),
            sp.len(),
            t0.elapsed().as_secs_f32()
        ));
        let poi_fill: Vec<_> = raw
            .pois
            .par_iter()
            .zip(poi_pre.par_iter())
            .map(|(p, &(skey, pid, cid))| if p.pos.is_none() { (0, 0) } else { fill(skey, pid, cid, p.pos) })
            .collect();
        drop(poi_pre);
        let poi_loc: Vec<u16> = poi_fill.into_iter().map(|(pid, cid)| get_loc(&mut loc_list, pid, cid)).collect();
        let max_w = tt.stations.iter().map(|s| s.weight).max().unwrap_or(0).max(1) as f32;
        let exhibit_cell = |p: &LatLon| (p.lat.div_euclid(L0_LAT * 2), p.lon.div_euclid(L0_LON * 2));
        let is_plain_attr = |p: &osm::RawPoi| !p.wiki && !p.pos.is_none() && raw.s(p.label) == "Attraction";
        let mut attr_cells: FxHashMap<(i32, i32), u32> = FxHashMap::default();
        for p in raw.pois.iter().filter(|p| !p.pos.is_none()) {
            let (y, x) = exhibit_cell(&p.pos);
            if is_plain_attr(p) {
                *attr_cells.entry((y, x)).or_insert(0) += 1;
            } else if matches!(raw.s(p.label), "Theme park" | "Zoo" | "Aquarium") {
                for dy in -1..=1 {
                    for dx in -1..=1 {
                        *attr_cells.entry((y + dy, x + dx)).or_insert(0) += 8;
                    }
                }
            }
        }
        let is_exhibit =
            |p: &osm::RawPoi| is_plain_attr(p) && attr_cells.get(&exhibit_cell(&p.pos)).is_some_and(|&n| n >= 8);
        let mut docs: Vec<(u8, u8, u32)> = Vec::with_capacity(tt.stations.len() + raw.pois.len() + streets.len());
        docs.extend(
            tt.stations
                .iter()
                .enumerate()
                .filter(|(_, s)| !s.name.trim().is_empty())
                .map(|(i, s)| (stat_u8(45.0 + 55.0 * (s.weight as f32 / max_w).powf(0.3)), KIND_STATION, i as u32)),
        );
        docs.extend(
            raw.pois
                .iter()
                .enumerate()
                .filter(|(_, p)| !p.pos.is_none() && p.name.len > 0)
                .map(|(i, p)| (stat_u8(if is_exhibit(p) { 22.0 } else { p.score as f32 }), KIND_POI, i as u32)),
        );
        docs.extend(streets.iter().enumerate().filter(|(_, st)| !st.pos.is_none()).map(|(i, st)| {
            let sc = 12.0
                + (1.2 * (1.0 + st.n_houses as f32).log2()).min(10.0)
                + (0.8 * (1.0 + city_houses[st.cid as usize] as f32).log2()).min(14.0);
            (stat_u8(sc), KIND_STREET, i as u32)
        }));
        docs.par_sort_unstable_by_key(|&(st, k, src)| (std::cmp::Reverse(st), k, src));
        let n_docs = docs.len();
        ix.locs = Pool::new();
        for &(pid, cid) in &loc_list {
            ix.locs.push(format!("{}\x1f{}", pcs.items[pid as usize], cities_k.display(cid)).as_bytes());
        }
        let mut cat_ids: FxHashMap<&str, u16> = [("Place", 0)].into_iter().collect();
        ix.cats.push("Place".into());
        let mut poi_sorted: Vec<(u64, u32)> = docs
            .iter()
            .enumerate()
            .filter(|(_, d)| d.1 == KIND_POI)
            .map(|(di, d)| (raw.pois[d.2 as usize].code, di as u32))
            .collect();
        poi_sorted.par_sort_unstable();
        poi_sorted.dedup_by_key(|p| p.0);
        (ix.poi_code, ix.poi_doc, ix.poi_logos) =
            (poi_sorted.iter().map(|p| p.0).collect(), poi_sorted.iter().map(|p| p.1).collect(), Pool::new());
        let mut info_interner = PoiInfoInterner::new(&ix.poi_logos);
        ix.poi_info_id = poi_sorted
            .iter()
            .map(|&(_, di)| info_interner.intern(raw.s(raw.pois[docs[di as usize].2 as usize].info), &mut ix.poi_logos))
            .collect();
        ix.poi_info = info_interner.infos;
        let mut poi_rank = vec![NONE; n_docs];
        for (r, p) in poi_sorted.iter().enumerate() {
            poi_rank[p.1 as usize] = r as u32;
        }
        drop(poi_sorted);
        ix.st_ids = tt.stations.iter().map(|s| s.gtfs_id.clone()).collect();
        (ix.st_doc, ix.street_doc, ix.strs) =
            (vec![NONE; tt.stations.len()].into(), vec![NONE; streets.len()].into(), Pool::new());
        let (mut vocab, mut fwd, mut fwd_off, mut n_name_of) = (
            Interner::default(),
            Vec::with_capacity(n_docs * 7),
            Vec::with_capacity(n_docs + 1),
            Vec::with_capacity(n_docs),
        );
        let (mut toks, mut name_buf) = (Toks::default(), String::new());
        for (di, &(stat, kind, src)) in docs.iter().enumerate() {
            fwd_off.push(fwd.len() as u32);
            let start = fwd.len();
            let (mut alt, mut keywords, mut serves, mut loc, mut pids, mut extra_loc, mut cat) =
                ("", "", "", LOC_NONE, &[][..], "", 0u16);
            let (pos, ext);
            name_buf.clear();
            match kind {
                KIND_STATION => {
                    let s = &tt.stations[src as usize];
                    name_buf.push_str(s.name.trim());
                    if s.modes & kante_core::Mode::Rail.bit() != 0 && !s.name.contains(',') {
                        let one_word = !s.name.trim().contains(' ')
                            || s.name.ends_with(" SBB")
                            || cities_k.keys.map.contains_key(normalize(s.name.trim()).as_str());
                        keywords =
                            if one_word { "bahnhof gare stazione station hb" } else { "bahnhof gare stazione station" };
                    }
                    (pos, ext, ix.st_doc[src as usize]) = (s.pos, src, di as u32);
                }
                KIND_POI => {
                    let p = &raw.pois[src as usize];
                    name_buf.push_str(raw.s(p.name));
                    (alt, loc, pos, ext, extra_loc, serves) =
                        (raw.s(p.alt), poi_loc[src as usize], p.pos, poi_rank[di], raw.s(p.street), raw.s(p.kw));
                    let label = if is_exhibit(p) { "Exhibit" } else { raw.s(p.label) };
                    keywords = cats::keywords(label);
                    let id = if label.is_empty() {
                        0
                    } else if let Some(&i) = cat_ids.get(label) {
                        i
                    } else if ix.cats.len() < 4000 {
                        ix.cats.push(label.into());
                        *cat_ids.entry(label).or_insert(ix.cats.len() as u16 - 1)
                    } else {
                        0
                    };
                    cat = id | ((p.class as u16) << 12);
                }
                _ => {
                    let st = &streets[src as usize];
                    name_buf.push_str(streets_k.display(st.skey));
                    (loc, pids, pos, ext, cat, ix.street_doc[src as usize]) =
                        (st.loc, &st.pids, st.pos, src, u16::from(st.multi_pc), di as u32);
                }
            }
            let mut push_tok = |fwd: &mut Vec<u32>, t: &str, cls: u32, keyword: bool, cap: usize| {
                if t.len() > 40 || fwd.len() - start >= cap {
                    return;
                }
                let id = vocab.get(t);
                if id < ID_MASK && !fwd[start..].iter().any(|&e| e & ID_MASK == id) {
                    fwd.push(
                        id | if keyword || (cls == CLS_NAME && text::is_minor(t)) { MINOR } else { 0 }
                            | (cls << CLS_SHIFT),
                    );
                }
            };
            toks.clear();
            text::tokenize_into(&name_buf, &mut toks);
            let town_toks = (kind == KIND_STATION)
                .then(|| name_buf.find(',').map(|c| text::tokens(&name_buf[..c]).len()))
                .flatten();
            let mut town_n = None;
            for (i, t) in toks.iter().enumerate() {
                if town_toks == Some(i) {
                    town_n = Some(fwd.len() - start);
                }
                push_tok(&mut fwd, t, CLS_NAME, false, 12);
            }
            let n_name = fwd.len() - start;
            n_name_of.push(n_name as u8);
            if kind == KIND_STATION {
                let sub = match town_toks {
                    Some(_) => town_n.unwrap_or(n_name),
                    None if n_name == 2
                        && name_buf.rsplit(' ').next().is_some_and(|w| !official::canton_names(w).is_empty()) =>
                    {
                        0
                    }
                    None => usize::from(n_name >= 2),
                };
                cat = if sub < n_name { sub as u16 } else { 0 };
            }
            let mut add_str = |fwd: &mut Vec<u32>, s: &str, cls: u32, kw: bool, cap: usize| {
                if s.is_empty() {
                    return;
                }
                toks.clear();
                text::tokenize_into(s, &mut toks);
                for t in toks.iter() {
                    push_tok(fwd, t, cls, kw, cap);
                }
            };
            for (s, cls, kw, cap) in
                [(alt, CLS_ALT, false, 20), (keywords, CLS_ALT, true, 36), (serves, CLS_ALT, true, 36)]
            {
                add_str(&mut fwd, s, cls, kw, cap);
            }
            // The order is part of the index: the town, the postcodes, then the municipality and canton.
            if loc != LOC_NONE {
                let (pid, cid) = loc_list[loc as usize];
                add_str(&mut fwd, cities_k.display(cid), CLS_LOC, false, 44);
                if pids.is_empty() {
                    add_str(&mut fwd, &pcs.items[pid as usize], CLS_LOC, false, 44);
                }
            }
            for &pid in pids {
                add_str(&mut fwd, &pcs.items[pid as usize], CLS_LOC, false, 44);
            }
            add_str(&mut fwd, extra_loc, CLS_LOC, false, 44);
            if loc != LOC_NONE {
                let (pid, cid) = loc_list[loc as usize];
                let (com, canton) = reg_by_loc
                    .get(&(pid, cid))
                    .copied()
                    .unwrap_or_else(|| (0, reg_by_pc.get(&pid).copied().unwrap_or(0)));
                if com != 0 && normalize(off.s(com)) != normalize(cities_k.display(cid)) {
                    add_str(&mut fwd, off.s(com), CLS_LOC, true, 56);
                }
                if canton != 0 {
                    for s in [off.s(canton), official::canton_names(off.s(canton))] {
                        add_str(&mut fwd, s, CLS_LOC, true, 56);
                    }
                }
            }
            push_row!(ix.kind => kind, ix.stat => stat, ix.cat => cat, ix.lat => pos.lat, ix.lon => pos.lon, ix.loc => loc, ix.ext => ext);
            if kind == KIND_POI && raw.pois[src as usize].street.len > 0 {
                let p = &raw.pois[src as usize];
                let hn = if p.hn.len > 0 { format!(" {}", raw.s(p.hn)) } else { String::new() };
                name_buf.push_str(&format!("\x1f{}{hn}", raw.s(p.street)));
            }
            ix.strs.push(name_buf.as_bytes());
        }
        fwd_off.push(fwd.len() as u32);
        drop(poi_rank);
        log(format!(
            "build: {n_docs} documents, {} distinct tokens, {} token occurrences ({:.1}s)",
            vocab.items.len(),
            fwd.len(),
            t0.elapsed().as_secs_f32()
        ));
        let n_vocab = vocab.items.len();
        let (order, new_id) = sorted_rank(n_vocab, |a, b| vocab.items[a].as_bytes().cmp(vocab.items[b].as_bytes()));
        ix.vocab = Pool::new();
        for &old in &order {
            ix.vocab.push(vocab.items[old as usize].as_bytes());
        }
        drop(vocab);
        fwd.par_iter_mut().for_each(|e| *e = new_id[(*e & ID_MASK) as usize] | (*e & !ID_MASK));
        drop(new_id);
        index_words(&mut ix, fwd, fwd_off, &n_name_of);
        let mut st_sorted: Vec<u32> =
            (0..tt.stations.len() as u32).filter(|&i| ix.st_doc[i as usize] != NONE).collect();
        st_sorted.sort_by(|&a, &b| ix.st_ids[a as usize].cmp(&ix.st_ids[b as usize]));
        (ix.st_sorted, ix.h_dpos) = (st_sorted.into(), Arr::with_capacity(houses.len()));
        for (hi, h) in houses.iter().enumerate() {
            let d = ix.street_doc[h.street as usize];
            let dp = (d != NONE)
                .then(|| {
                    let (dlat, dlon) =
                        (h.pos.lat as i64 - ix.lat[d as usize] as i64, h.pos.lon as i64 - ix.lon[d as usize] as i64);
                    ((HOUSE_POS_OUTLIER as i64 + 1..=i16::MAX as i64).contains(&dlat)
                        && (i16::MIN as i64..=i16::MAX as i64).contains(&dlon))
                    .then_some([dlat as i16, dlon as i16])
                })
                .flatten();
            if let Some(dp) = dp {
                ix.h_dpos.push(dp);
            } else {
                push_row!(ix.h_dpos => [HOUSE_POS_OUTLIER, 0], ix.h_ov_idx => hi as u32, ix.h_ov_pos => h.pos);
            }
        }
        (ix.h_hn, ix.h_loc) = (houses.iter().map(|h| h.hn).collect(), houses.iter().map(|h| h.loc).collect());
        let (n_houses, mut pts) = (houses.len() as u32, Vec::with_capacity(houses.len() + sp.len()));
        pts.extend(houses.iter().enumerate().map(|(i, h)| (h.pos, i as u32)));
        drop(houses);
        pts.extend(sp.iter().enumerate().map(|(i, s)| (s.0, n_houses + i as u32)));
        ix.fine = Grid::build(&pts, L0_LAT, L0_LON);
        drop(pts);
        for it in ix.fine.items.iter_mut().filter(|it| **it >= n_houses) {
            let (p, street) = sp[(*it - n_houses) as usize];
            *it = n_houses + ix.sp_lat.len() as u32;
            push_row!(ix.sp_lat => p.lat, ix.sp_lon => p.lon, ix.sp_street => street);
        }
        drop(sp);
        ix.dgrid = Grid::build(
            &(0..n_docs).map(|d| (LatLon { lat: ix.lat[d], lon: ix.lon[d] }, d as u32)).collect::<Vec<_>>(),
            DOC_CELL.0,
            DOC_CELL.1,
        );
        log(format!("build: index assembled in {:.1}s", t0.elapsed().as_secs_f32()));
        ix
    }
}
fn attach_tags<'r>(ix: &mut SearchIndex, raw: &'r RawData, log: &mut dyn FnMut(String)) {
    use rayon::prelude::*;
    let (mut tag_ids, mut names, mut items) =
        (FxHashMap::<&'r str, u32>::default(), Vec::<&'r str>::new(), Vec::<(u32, i32, i32, u32)>::new());
    let mut push_tags = |tags_str: &'r str, lat: i32, lon: i32, rref: u32| -> u32 {
        let mut first = NO_TAG as u32;
        for (k, t) in tags_str.split(' ').filter(|t| !t.is_empty()).enumerate() {
            let id = if let Some(&i) = tag_ids.get(t) {
                i
            } else if names.len() < NO_TAG as usize - 1 {
                names.push(t);
                *tag_ids.entry(t).or_insert(names.len() as u32 - 1)
            } else {
                continue;
            };
            if k == 0 {
                first = id;
            }
            items.push((id, lat, lon, rref));
        }
        first
    };
    let by_code: FxHashMap<u64, u32> = raw
        .pois
        .iter()
        .enumerate()
        .filter(|(_, p)| !p.pos.is_none() && p.name.len > 0)
        .map(|(i, p)| (p.code, i as u32))
        .collect();
    let (n, mut prom, mut own) =
        (ix.poi_code.len(), vec![0u8; ix.poi_code.len()], vec![NO_TAG as u32; ix.poi_code.len()]);
    for r in 0..n {
        let info = ix.poi_info_at(r).unwrap_or_default();
        if let Some(&pi) = by_code.get(&ix.poi_code[r]) {
            let (p, d) = (&raw.pois[pi as usize], ix.poi_doc[r] as usize);
            (prom[r], own[r]) =
                (cats::prominence(&info, p.n_tags as u32), push_tags(raw.s(p.tags), ix.lat[d], ix.lon[d], r as u32));
        } else {
            prom[r] = cats::prominence(&info, 0);
        }
    }
    drop(by_code);
    let mut extra: Vec<u32> = (0..raw.extra.len() as u32).filter(|&i| !raw.extra[i as usize].pos.is_none()).collect();
    extra.sort_by_key(|&i| raw.extra[i as usize].code);
    extra.dedup_by_key(|i| raw.extra[*i as usize].code);
    let (mut m, mut info_interner) =
        (More { u_strs: Pool::new(), ..More::default() }, PoiInfoInterner::new(&ix.poi_logos));
    let mut cat_ids: FxHashMap<String, u16> = ix.cats.iter().enumerate().map(|(i, c)| (c.clone(), i as u16)).collect();
    let (ix_r, n_houses) = (&*ix, ix.h_dpos.len() as u32);
    let locs: Vec<u16> = extra
        .par_iter()
        .map(|&i| {
            let p = raw.extra[i as usize].pos;
            ix_r.fine
                .for_rings(
                    p,
                    6,
                    (f32::MAX, LOC_NONE),
                    |best, it| {
                        if it < n_houses {
                            let d = p.dist_m(&ix_r.house_pos(it as usize));
                            if d < best.0 {
                                *best = (d, ix_r.h_loc[it as usize]);
                            }
                        }
                    },
                    |b, r| b.1 != LOC_NONE && b.0 < r as f32 * 140.0,
                )
                .1
        })
        .collect();
    let mut u_own = Vec::with_capacity(extra.len());
    for (k, &i) in extra.iter().enumerate() {
        let (p, u) = (&raw.extra[i as usize], m.u_code.len() as u32);
        let (label, info) = (raw.s(p.label), raw.s(p.info));
        let hn_s = if p.hn.len > 0 { format!(" {}", raw.s(p.hn)) } else { String::new() };
        let cat = *cat_ids.entry(label.to_string()).or_insert_with(|| {
            ix.cats.push(label.to_string());
            ix.cats.len() as u16 - 1
        });
        push_row!(
            m.u_code => p.code, m.u_lat => p.pos.lat, m.u_lon => p.pos.lon,
            m.u_strs => format!("{}\x1f{}\x1f{}{hn_s}", raw.s(p.name), raw.s(p.alt), raw.s(p.street)).as_bytes(),
            m.u_cat => cat, m.u_loc => locs[k], m.u_info_id => info_interner.intern(info, &mut ix.poi_logos),
            m.u_prom => cats::prominence(&PoiInfo::decode(info).unwrap_or_default(), p.n_tags as u32),
            u_own => push_tags(raw.s(p.tags), p.pos.lat, p.pos.lon, TAG_ONLY | u)
        );
    }
    m.u_info = info_interner.infos;
    let (order, new_id) = sorted_rank(names.len(), |a, b| names[a].cmp(names[b]));
    let remap = |t: u32| if t == NO_TAG as u32 { NO_TAG } else { new_id[t as usize] as u16 };
    (m.tag_names, m.prom, m.tag, m.u_tag) = (
        order.iter().map(|&o| names[o as usize].to_string()).collect(),
        prom.into(),
        own.into_iter().map(remap).collect(),
        u_own.into_iter().map(remap).collect(),
    );
    for it in &mut items {
        it.0 = new_id[it.0 as usize];
    }
    items.sort_unstable();
    let t_off = csr_off(m.tag_names.len(), items.iter().map(|it| it.0 as usize));
    (m.t_off, m.t_lat, m.t_lon, m.t_ref, m.present) = (
        t_off.into(),
        items.iter().map(|it| it.1).collect(),
        items.iter().map(|it| it.2).collect(),
        items.iter().map(|it| it.3).collect(),
        true,
    );
    log(format!(
        "tags: {} tags, {} places by kind, {} of them found by kind only",
        m.tag_names.len(),
        m.t_ref.len(),
        m.u_code.len()
    ));
    ix.more = m;
}

fn has_words<'a>(query: &text::Toks, words: impl Iterator<Item = (&'a str, bool)> + Clone) -> bool {
    (0..query.len()).all(|i| words.clone().any(|(w, minor)| word_matches(query.get(i), i + 1 == query.len(), w, minor)))
}

/// Full and tiled indexes share ordering, name matching, the named quota and
/// near-duplicate suppression. A secondary tag tie must not depend on tile order.
fn category_hits<T: Copy>(
    mut candidates: Vec<(f32, u32, &str, T)>,
    q: &str,
    limit: usize,
    named: usize,
    unnamed: impl Fn(T) -> bool,
    hit: impl Fn(T, f32, &text::Toks) -> Option<Hit>,
) -> Vec<Hit> {
    top_k_sort(&mut candidates, 20_000, |a, b| a.0.total_cmp(&b.0).then(a.1.cmp(&b.1)).then(a.2.cmp(b.2)));
    let mut words = text::Toks::default();
    text::tokenize_query(q, &mut words);
    let (mut seen, mut hits, mut with_name) = (FxHashSet::default(), Vec::with_capacity(limit), 0);
    for (d, id, tag, source) in candidates {
        let unnamed = unnamed(source);
        if (hits.len() >= limit && unnamed) || !seen.insert(id) {
            continue;
        }
        let Some(mut h) = hit(source, d, &words) else { continue };
        h.tag = tag.to_owned();
        let apart = if unnamed { 25.0 } else { 80.0 };
        if !hits.iter().any(|o: &Hit| o.name == h.name && o.category == h.category && o.pos.dist_m(&h.pos) < apart) {
            hits.push(h);
            with_name += usize::from(!unnamed);
            if hits.len() >= limit && with_name >= named {
                break;
            }
        }
    }
    hits
}

fn word_matches(q: &str, last: bool, word: &str, keyword: bool) -> bool {
    word == q
        || (q.len()
            >= if keyword {
                KEYWORD_MIN_PREFIX
            } else if last {
                1
            } else {
                3
            }
            && word.starts_with(q))
}
type Rng = (u32, u32, u8);
#[derive(Default)]
struct Spec {
    ranges: Vec<Rng>,
    exact: u32,
    last: bool,
    pure: bool,
    len: usize,
}
impl Spec {
    #[inline]
    fn quality(&self, id: u32) -> u8 {
        if id == self.exact {
            Q_EXACT
        } else {
            self.ranges.iter().filter(|r| id >= r.0 && id < r.1).map(|r| r.2).max().unwrap_or(0)
        }
    }
}
#[derive(Clone, Copy)]
struct Res {
    score: f32,
    id: u32,
    house: bool,
    weak: bool,
    full: u8,
}
fn lift(res: &mut [Res], src: Option<&[Res]>, fp: impl Fn(&Res) -> bool, lp: impl Fn(&Res) -> bool) {
    let floor = src.unwrap_or(res).iter().filter(|r| fp(r)).map(|r| r.score).fold(f32::NEG_INFINITY, f32::max);
    if floor.is_finite() {
        for r in res.iter_mut().filter(|r| lp(r)) {
            r.score = r.score.max(floor + 0.5 + r.score * 1e-3);
        }
    }
}
fn top_k_sort<T>(v: &mut Vec<T>, k: usize, cmp: impl Fn(&T, &T) -> Ordering) {
    if v.len() > k {
        v.select_nth_unstable_by(k, &cmp);
        v.truncate(k);
    }
    v.sort_unstable_by(cmp);
}
fn keep_smallest(v: &mut Vec<u32>, k: usize) -> bool {
    if v.len() <= k {
        return false;
    }
    v.select_nth_unstable(k);
    v.truncate(k);
    true
}
#[derive(Default)]
struct Buf {
    cand: Vec<u32>,
    streets: Vec<Res>,
    tmp: Vec<u32>,
}
#[derive(Default)]
struct Scratch {
    toks: text::Toks,
    specs: Vec<Spec>,
    buf: Buf,
    res: Vec<Res>,
}
thread_local! { static SCRATCH: RefCell<Scratch> = RefCell::new(Scratch::default()); }
/// The kinds of place that do not give a point its name.
const NOT_PLACES: [&str; 10] =
    ["place", "natural", "waterway", "landuse", "highway", "boundary", "information", "power", "barrier", "route"];
const DOC_CELL: (i32, i32) = (45_000, 65_700);
#[derive(Clone, Copy)]
struct Near(LocalFrame);
impl Near {
    fn new(p: LatLon) -> Near {
        Near(LocalFrame::new(p))
    }
    #[inline]
    fn dist(&self, lat: i32, lon: i32) -> f32 {
        let (dx, dy) = self.0.xy32(LatLon { lat, lon });
        (dx * dx + dy * dy).sqrt()
    }
    #[inline]
    fn boost(&self, lat: i32, lon: i32) -> f32 {
        let d = self.dist(lat, lon);
        45.0 / (1.0 + (d / 2_000.0).powi(2)) + 5.0 / (1.0 + d / 20_000.0)
    }
}
fn hit_base(kind: HitKind, id: String, name: String, detail: String, pos: LatLon, score: f32, icon: &str) -> Hit {
    Hit {
        kind,
        id,
        name,
        detail,
        pos,
        station: None,
        score,
        icon: icon.into(),
        category: String::new(),
        info: None,
        prominence: None,
        tag: String::new(),
    }
}
fn join_detail(label: &str, a: &str, b: &str) -> String {
    match (a.is_empty(), b.is_empty()) {
        (true, true) => label.to_string(),
        (false, true) => format!("{label} · {a}"),
        (true, false) => format!("{label} · {b}"),
        (false, false) => format!("{label} · {a}, {b}"),
    }
}
impl SearchIndex {
    pub fn stats(&self) -> Stats {
        let u4 = [
            &self.ext,
            &self.vocab_rev,
            &self.npost_off,
            &self.npost,
            &self.lpost_off,
            &self.lpost,
            &self.fwd_off,
            &self.fwd,
            &self.heavy_off,
            &self.heavy,
            &self.st_doc,
            &self.st_sorted,
            &self.poi_doc,
            &self.poi_info_id,
            &self.street_doc,
            &self.house_off,
            &self.h_ov_idx,
            &self.h_hn,
            &self.hn_int,
            &self.sp_street,
        ];
        let heap = self.kind.len()
            + self.stat.len()
            + (self.cat.len() + self.loc.len() + self.h_loc.len()) * 2
            + (self.lat.len()
                + self.lon.len()
                + self.sp_lat.len()
                + self.sp_lon.len()
                + self.h_dpos.len()
                + u4.iter().map(|v| v.len()).sum::<usize>())
                * 4
            + (self.poi_code.len() + self.h_ov_pos.len()) * 8
            + self.st_ids.iter().map(|s| s.len() + 24).sum::<usize>()
            + self.strs.heap()
            + self.locs.heap()
            + self.vocab.heap()
            + self.heavy_keys.heap()
            + self.poi_info.heap()
            + self.poi_logos.heap()
            + self.hn_raw.heap()
            + self.hn_key.heap()
            + self.fine.heap()
            + self.dgrid.heap()
            + self.more.heap();
        Stats {
            stations: self.kind.iter().filter(|&&k| k == KIND_STATION).count(),
            places: self.poi_code.len(),
            streets: self.street_doc.len(),
            houses: self.h_dpos.len(),
            tokens: self.vocab.len(),
            localities: self.locs.len(),
            street_points: self.sp_lat.len(),
            heavy_prefixes: self.heavy_keys.len(),
            heap_bytes: heap,
        }
    }
    pub fn feed_version(&self) -> &str {
        &self.feed_version
    }
    pub fn sources(&self) -> &[String] {
        &self.sources
    }
    pub fn station_count(&self) -> u32 {
        self.n_stations
    }
    pub fn doc_count(&self) -> usize {
        self.kind.len()
    }
    pub fn doc_name(&self, i: usize) -> &str {
        self.strs.str(i).split('\x1f').next().unwrap_or("")
    }
    pub fn has_tags(&self) -> bool {
        self.more.present
    }

    #[inline]
    fn house_pos_on(&self, h: usize, base: LatLon) -> LatLon {
        let [dlat, dlon] = self.h_dpos[h];
        if dlat != HOUSE_POS_OUTLIER {
            LatLon { lat: base.lat + dlat as i32, lon: base.lon + dlon as i32 }
        } else {
            self.h_ov_pos[self.h_ov_idx.binary_search(&(h as u32)).expect("house outlier missing")]
        }
    }
    #[inline]
    fn house_pos(&self, h: usize) -> LatLon {
        if self.h_dpos[h][0] == HOUSE_POS_OUTLIER {
            return self.house_pos_on(h, LatLon::NONE);
        }
        self.house_pos_on(
            h,
            self.doc_pos(self.street_doc[self.house_off.partition_point(|&o| o <= h as u32) - 1] as usize),
        )
    }
    #[inline]
    fn poi_info_at(&self, rank: usize) -> Option<PoiInfo> {
        let id = *self.poi_info_id.get(rank)? as usize;
        (id != 0).then(|| PoiInfo::decode_with_logos(self.poi_info.str(id), Some(&self.poi_logos))).flatten()
    }
    fn tag_id(&self, t: &str) -> Option<u16> {
        self.more.tag_names.binary_search_by(|n| n.as_str().cmp(t)).ok().map(|i| i as u16)
    }
    fn tag_name(&self, id: u16) -> &str {
        self.more.tag_names.get(id as usize).map_or("", String::as_str)
    }
    fn doc_words(&self, d: usize) -> impl Iterator<Item = (&str, bool)> + Clone {
        let f = &self.fwd[self.fwd_off[d] as usize..self.fwd_off[d + 1] as usize];
        f.iter()
            .filter(|&&e| e >> CLS_SHIFT != CLS_LOC)
            .map(|&e| (self.vocab.str((e & ID_MASK) as usize), e >> CLS_SHIFT == CLS_ALT && e & MINOR != 0))
    }

    fn extra_words(&self, u: usize) -> Vec<String> {
        let mut p = self.more.u_strs.str(u).split('\x1f');
        let mut words = text::tokens(p.next().unwrap_or(""));
        words.extend(text::tokens(p.next().unwrap_or("")));
        words
    }

    fn unnamed(&self, id: u32) -> bool {
        id & TAG_ONLY != 0 && self.more.u_strs.get((id & !TAG_ONLY) as usize).first() == Some(&0x1f)
    }
    fn extra_hit(&self, u: usize, score: f32) -> Hit {
        let m = &self.more;
        let mut p = m.u_strs.str(u).split('\x1f');
        let (name, op, addr) = (p.next().unwrap_or(""), p.next().unwrap_or(""), p.next().unwrap_or(""));
        let label = self.cats.get(m.u_cat[u] as usize).map_or("Place", String::as_str);
        let name = if !name.is_empty() {
            name.to_string()
        } else if !op.is_empty() && op.len() <= 40 {
            format!("{label} ({op})")
        } else {
            label.to_string()
        };
        let detail = join_detail(label, addr, self.loc_parts(m.u_loc[u]).1);
        let mut h = hit_base(
            HitKind::Poi,
            format!("poi:{}", m.u_code[u]),
            name,
            detail,
            LatLon { lat: m.u_lat[u], lon: m.u_lon[u] },
            score,
            cats::icon(label, CLASS_POI),
        );
        h.category = label.to_string();
        h.info = m
            .u_info_id
            .get(u)
            .copied()
            .filter(|&id| id != 0)
            .and_then(|id| PoiInfo::decode_with_logos(m.u_info.str(id as usize), Some(&self.poi_logos)))
            .map(Box::new);
        (h.prominence, h.tag) = (Some(m.u_prom[u]), self.tag_name(m.u_tag[u]).to_string());
        h
    }

    pub fn search_tags(
        &self,
        tags: &[&str],
        q: &str,
        near: LatLon,
        within: Option<BBox>,
        radius_m: f32,
        limit: usize,
    ) -> Vec<Hit> {
        self.search_tags_named(tags, q, near, within, radius_m, limit, 0)
    }
    #[allow(clippy::too_many_arguments)]
    pub fn search_tags_named(
        &self,
        tags: &[&str],
        q: &str,
        near: LatLon,
        within: Option<BBox>,
        radius_m: f32,
        limit: usize,
        named: usize,
    ) -> Vec<Hit> {
        let m = &self.more;
        if !m.present || limit == 0 || near.is_none() {
            return Vec::new();
        }
        let mut ids: Vec<u16> = tags.iter().filter_map(|t| self.tag_id(t.trim())).collect();
        ids.sort_unstable();
        ids.dedup();
        let (area, nr, mut cand) =
            (within.unwrap_or_else(|| BBox::around(near, radius_m)), Near::new(near), Vec::new());
        for &t in &ids {
            let (a, b) = (m.t_off[t as usize] as usize, m.t_off[t as usize + 1] as usize);
            let from = a + m.t_lat[a..b].partition_point(|&l| l < area.min.lat);
            for k in (from..b)
                .take_while(|&k| m.t_lat[k] <= area.max.lat)
                .filter(|&k| (area.min.lon..=area.max.lon).contains(&m.t_lon[k]))
            {
                let d = nr.dist(m.t_lat[k], m.t_lon[k]);
                if within.is_some() || d <= radius_m {
                    cand.push((d, m.t_ref[k], self.tag_name(t), m.t_ref[k]));
                }
            }
        }
        category_hits(
            cand,
            q,
            limit,
            named,
            |r| self.unnamed(r),
            |r, d, words| {
                if r & TAG_ONLY != 0 {
                    let u = (r & !TAG_ONLY) as usize;
                    if words.len() > 0 && !has_words(words, self.extra_words(u).iter().map(|w| (w.as_str(), false))) {
                        return None;
                    }
                    Some(self.extra_hit(u, d))
                } else {
                    let doc = self.poi_doc[r as usize];
                    has_words(words, self.doc_words(doc as usize)).then(|| self.doc_hit(doc, d))
                }
            },
        )
    }
    fn place_at(&self, pos: LatLon, max_m: f32) -> Option<(u32, f32)> {
        if !self.more.present {
            return None;
        }
        let nr = Near::new(pos);
        self.dgrid.for_rings(
            pos,
            1,
            None::<(u32, f32)>,
            |best, d| {
                let di = d as usize;
                if self.kind[di] != KIND_POI || (self.cat[di] >> 12) as u8 != CLASS_POI {
                    return;
                }
                let dist = nr.dist(self.lat[di], self.lon[di]);
                if dist > max_m || best.is_some_and(|b| b.1 <= dist) {
                    return;
                }
                let key = self
                    .more
                    .tag
                    .get(self.ext[di] as usize)
                    .map_or("", |&t| self.tag_name(t))
                    .split(':')
                    .next()
                    .unwrap_or("");
                if !key.is_empty() && !NOT_PLACES.contains(&key) {
                    *best = Some((d, dist));
                }
            },
            |_, _| false,
        )
    }
    pub fn search(&self, query: &str, near: Option<LatLon>, limit: usize) -> Vec<Hit> {
        self.search_within(query, near, None, limit)
    }
    pub fn search_within(&self, query: &str, near: Option<LatLon>, within: Option<BBox>, limit: usize) -> Vec<Hit> {
        if limit == 0 || self.kind.is_empty() {
            return Vec::new();
        }
        SCRATCH.with(|s| match s.try_borrow_mut() {
            Ok(mut sc) => self.search_in(&mut sc, query, near, within.as_ref(), limit),
            Err(_) => self.search_in(&mut Scratch::default(), query, near, within.as_ref(), limit),
        })
    }
    fn res_pos(&self, r: &Res) -> LatLon {
        if r.house {
            self.house_pos(r.id as usize)
        } else {
            self.doc_pos(r.id as usize)
        }
    }
    fn search_in(
        &self,
        sc: &mut Scratch,
        query: &str,
        near: Option<LatLon>,
        within: Option<&BBox>,
        limit: usize,
    ) -> Vec<Hit> {
        let Scratch { toks, specs, buf, res } = sc;
        toks.clear();
        text::tokenize_query(query, toks);
        let n = toks.len().min(MAX_Q);
        if n == 0 {
            return Vec::new();
        }
        let near = near.filter(|p| !p.is_none()).map(Near::new);
        res.clear();
        let last = |i: usize| i + 1 == toks.len();
        match (n >= 2).then(|| (0..n).find_map(|i| country::named(toks.get(i), last(i)))).flatten() {
            None => self.read(toks, specs, near.as_ref(), buf, true, res),
            Some(c) => {
                self.read(toks, specs, near.as_ref(), buf, false, res);
                let mut rest = text::Toks::default();
                for i in 0..n {
                    if country::named(toks.get(i), last(i)).is_none() {
                        rest.push(toks.get(i));
                    }
                }
                if rest.len() > 0 {
                    let mut more = Vec::new();
                    self.read(&rest, specs, near.as_ref(), buf, true, &mut more);
                    for r in &mut more {
                        r.score -= if country::of(self.res_pos(r)) == c { 3.0 } else { 40.0 };
                    }
                    lift(res, Some(&more), |r| !r.weak, |r| r.full != 0);
                    res.extend(more);
                }
            }
        }
        if let Some(b) = within {
            res.retain(|r| b.contains(&self.res_pos(r)));
        }
        top_k_sort(res, (limit * 2 + 8).min(res.len()), |a, b| {
            b.score.total_cmp(&a.score).then(a.house.cmp(&b.house)).then(a.id.cmp(&b.id))
        });
        res.dedup_by(|b, a| a.house == b.house && a.id == b.id);
        let mut hits = Vec::with_capacity(limit);
        for r in res.iter() {
            let h = if r.house { self.house_hit(r.id, r.score) } else { self.doc_hit(r.id, r.score) };
            if !hits.iter().any(|o: &Hit| {
                o.kind == h.kind && o.name == h.name && o.detail == h.detail && o.pos.dist_m(&h.pos) < 200.0
            }) {
                hits.push(h);
            }
            if hits.len() == limit {
                break;
            }
        }
        hits
    }
    fn read(
        &self,
        toks: &text::Toks,
        specs: &mut Vec<Spec>,
        near: Option<&Near>,
        buf: &mut Buf,
        relax: bool,
        res: &mut Vec<Res>,
    ) {
        let n = toks.len().min(MAX_Q);
        specs.resize_with(specs.len().max(n), Spec::default);
        for (i, spec) in specs.iter_mut().enumerate().take(n) {
            self.make_spec(toks.get(i), i + 1 == n, spec);
        }
        let all: Vec<u8> = (0..n as u8).collect();
        self.run_kept(toks, &specs[..n], &all, near, buf, res);
        let strong = |res: &[Res]| res.iter().filter(|r| !r.weak).count();
        if strong(res) < 3 {
            let empty: Vec<bool> = specs[..n].iter().map(|s| s.ranges.is_empty()).collect();
            let (any_empty, mut changed) = (empty.iter().any(|&e| e), false);
            for (i, &em) in empty.iter().enumerate() {
                let t = toks.get(i);
                if t.len() >= 5 && !t.as_bytes()[0].is_ascii_digit() && (!any_empty || em) {
                    changed |= self.add_fuzzy(t, i + 1 == n, &mut specs[i], &mut buf.tmp);
                }
            }
            if changed {
                self.run_kept(toks, &specs[..n], &all, near, buf, res);
            }
        }
        if relax && strong(res) < 3 && n >= 2 {
            self.relax(toks, &specs[..n], near, buf, res);
        }
        lift(res, None, |r| r.full == TOWN_STOP, |r| r.full == MAIN_STATION);
        lift(res, None, |r| !r.weak && r.full == 0, |r| r.full == FULL_TOWN);
    }
    fn run_kept(
        &self,
        toks: &text::Toks,
        specs: &[Spec],
        keep: &[u8],
        near: Option<&Near>,
        buf: &mut Buf,
        res: &mut Vec<Res>,
    ) {
        self.run(specs, keep, false, near, &mut buf.cand, res);
        if keep.len() < 2 {
            return;
        }
        let mut sel = [0u8; MAX_Q];
        for &tk_u8 in keep.iter().rev().filter(|&&k| text::is_house_number(toks.get(k as usize))).take(3) {
            let (tk, mut m) = (tk_u8 as usize, 0);
            for &i in keep.iter().filter(|&&i| i as usize != tk) {
                (sel[m], m) = (i, m + 1);
            }
            buf.streets.clear();
            self.run(specs, &sel[..m], true, near, &mut buf.cand, &mut buf.streets);
            self.houses(toks.get(tk), tk + 1 == specs.len(), near, &mut buf.streets, res);
        }
    }

    fn relax(&self, toks: &text::Toks, specs: &[Spec], near: Option<&Near>, buf: &mut Buf, res: &mut Vec<Res>) {
        let (mut base, mut base_cost) = (Vec::with_capacity(specs.len()), 0.0);
        for (i, sp) in specs.iter().enumerate() {
            let ((nn, l), t) = (self.counts(sp), toks.get(i));
            if nn + l == 0 && !text::is_house_number(t) {
                base_cost += 6.0;
            } else if text::is_filler(t) {
                base_cost += 3.0;
            } else {
                base.push((nn + l, i as u8));
            }
        }
        let (mut cost, mut by_count) = ([0f32; MAX_Q], base.clone());
        by_count.sort_by_key(|&(c, i)| (std::cmp::Reverse(c), i));
        for (r, &(_, i)) in by_count.iter().enumerate() {
            cost[i as usize] = 10.0 + 15.0 * r as f32;
        }
        let base: Vec<u8> = base.iter().map(|&(_, i)| i).collect();
        let (mut floor, mut found) = (
            res.iter().filter(|r| !r.weak).map(|r| r.score).fold(f32::INFINITY, f32::min),
            res.iter().filter(|r| !r.weak).count(),
        );
        let finish_tier = |at: usize, res: &mut [Res], floor: &mut f32| {
            if floor.is_finite() {
                for r in &mut res[at..] {
                    r.score = r.score.min(*floor - 0.5);
                }
            }
            *floor = res[at..].iter().filter(|r| !r.weak).map(|r| r.score).fold(*floor, f32::min);
            res[at..].iter().filter(|r| !r.weak).count()
        };
        let mut sel = [0u8; MAX_Q];
        let mut run_drop = |buf: &mut Buf, res: &mut Vec<Res>, da: usize, db: usize, pen: f32| {
            let (mut m, a) = (0, res.len());
            for (j, &k) in base.iter().enumerate() {
                if j != da && j != db {
                    (sel[m], m) = (k, m + 1);
                }
            }
            self.run_kept(toks, specs, &sel[..m], near, buf, res);
            for r in &mut res[a..] {
                (r.score, r.full) = (r.score - pen, 0);
            }
        };
        if base.len() < specs.len() && !base.is_empty() {
            let at = res.len();
            run_drop(buf, res, usize::MAX, usize::MAX, base_cost);
            found += finish_tier(at, res, &mut floor);
        }
        if found < 3 && base.len() >= 2 {
            let at = res.len();
            for s in 0..base.len() {
                run_drop(buf, res, s, usize::MAX, base_cost + cost[base[s] as usize]);
            }
            found += finish_tier(at, res, &mut floor);
        }
        if found < 3 && base.len() >= 3 {
            let at = res.len();
            for a in 0..base.len() {
                for b in a + 1..base.len() {
                    run_drop(buf, res, a, b, base_cost + cost[base[a] as usize] + cost[base[b] as usize]);
                }
            }
            finish_tier(at, res, &mut floor);
        }
    }

    fn prefix_range(&self, p: &[u8]) -> (u32, u32) {
        let lo = self.vocab.bsearch(0, |s| s < p);
        (lo as u32, self.vocab.bsearch(lo, |s| s.starts_with(p)) as u32)
    }
    fn vocab_find(&self, t: &[u8]) -> Option<u32> {
        let lo = self.vocab.bsearch(0, |s| s < t);
        (lo < self.vocab.len() && self.vocab.get(lo) == t).then_some(lo as u32)
    }
    fn make_spec(&self, tok: &str, last: bool, spec: &mut Spec) {
        spec.ranges.clear();
        (spec.exact, spec.last, spec.pure, spec.len) = (NONE, last, false, tok.len());
        let (b, digit) = (tok.as_bytes(), tok.as_bytes()[0].is_ascii_digit());
        if last || (b.len() >= 3 && !digit) {
            let (lo, hi) = self.prefix_range(b);
            if lo < hi {
                spec.ranges.push((lo, hi, Q_PREFIX));
                (spec.pure, spec.exact) = (true, if self.vocab.get(lo as usize) == b { lo } else { NONE });
            }
        } else if let Some(id) = self.vocab_find(b) {
            spec.ranges.push((id, id + 1, Q_EXACT));
            spec.exact = id;
        }
        if !digit && b.len() >= 2 {
            for (src, dst) in text::ALIASES.split(',').filter_map(|e| e.split_once('=')) {
                let q = if src == tok {
                    Q_ALIAS
                } else if last && b.len() >= 3 && src.starts_with(tok) {
                    Q_PREFIX
                } else {
                    continue;
                };
                if let Some(id) = self.vocab_find(dst.as_bytes()) {
                    spec.ranges.push((id, id + 1, q));
                }
            }
        }
    }
    fn add_fuzzy(&self, tok: &str, last: bool, spec: &mut Spec, tmp: &mut Vec<u32>) -> bool {
        let (q, n) = (tok.as_bytes(), tok.len());
        tmp.clear();
        let (lo, hi) = self.prefix_range(&q[..if n <= 6 { 1 } else { 2 }]);
        for id in lo..hi {
            let t = self.vocab.get(id as usize);
            if t.len() + 1 >= n
                && ((t.len() <= n + 1 && text::within1(q, t, false)) || (last && text::within1(q, t, true)))
            {
                tmp.push(id);
            }
        }
        if n >= 7 {
            let suf = &q[3..];
            let i0 = self.vocab_rev.partition_point(|&id| {
                self.vocab.get(id as usize).iter().rev().cmp(suf.iter().rev()) == Ordering::Less
            });
            for &id in self.vocab_rev[i0..].iter().take_while(|&&id| self.vocab.get(id as usize).ends_with(suf)) {
                let t = self.vocab.get(id as usize);
                if t.len() + 1 >= n && t.len() <= n + 1 && text::within1(q, t, false) {
                    tmp.push(id);
                }
            }
        }
        tmp.sort_unstable();
        tmp.dedup();
        let (before, mut i) = (spec.ranges.len(), 0);
        while i < tmp.len() && spec.ranges.len() < before + 48 {
            let (lo, mut hi) = (tmp[i], tmp[i] + 1);
            i += 1;
            while i < tmp.len() && tmp[i] == hi {
                (hi, i) = (hi + 1, i + 1);
            }
            if !(lo..hi).all(|id| spec.quality(id) >= Q_PREFIX) {
                spec.ranges.push((lo, hi, Q_FUZZY));
            }
        }
        let added = spec.ranges.len() > before;
        if added {
            spec.pure = spec.pure && before > 0;
        }
        added
    }
    #[inline]
    fn npost(&self, lo: u32, hi: u32) -> &[u32] {
        &self.npost[self.npost_off[lo as usize] as usize..self.npost_off[hi as usize] as usize]
    }
    #[inline]
    fn lpost(&self, lo: u32, hi: u32) -> &[u32] {
        &self.lpost[self.lpost_off[lo as usize] as usize..self.lpost_off[hi as usize] as usize]
    }
    fn counts(&self, spec: &Spec) -> (usize, usize) {
        spec.ranges
            .iter()
            .fold((0, 0), |(n, l), &(lo, hi, _)| (n + self.npost(lo, hi).len(), l + self.lpost(lo, hi).len()))
    }
    fn heavy_list(&self, p: &[u8]) -> Option<&[u32]> {
        if p.len() > HEAVY_MAX_LEN {
            return None;
        }
        let i = self.heavy_keys.bsearch(0, |s| s < p);
        (i < self.heavy_keys.len() && self.heavy_keys.get(i) == p)
            .then(|| &self.heavy[self.heavy_off[i] as usize..self.heavy_off[i + 1] as usize])
    }
    fn run(
        &self,
        specs: &[Spec],
        sel: &[u8],
        streets_only: bool,
        near: Option<&Near>,
        cand: &mut Vec<u32>,
        out: &mut Vec<Res>,
    ) {
        let m = sel.len();
        if m == 0 {
            return;
        }
        let (mut driver, mut driver_n, mut name_n) = (0, usize::MAX, 0);
        for (i, &s) in sel.iter().enumerate() {
            let (n, l) = self.counts(&specs[s as usize]);
            if n + l == 0 {
                return;
            }
            if n + l < driver_n {
                (driver_n, driver, name_n) = (n + l, i, n);
            }
        }
        let spec = &specs[sel[driver] as usize];
        cand.clear();
        let (name_only, need_name) = (m == 1 && name_n >= 200, streets_only || (m == 1 && name_n >= 200));
        let truncated = if m == 1 && name_n > HEAVY_MIN && !streets_only {
            let mut rest = 0;
            if let Some(list) = spec
                .pure
                .then(|| {
                    let (a, b) =
                        (self.vocab.get(spec.ranges[0].0 as usize), self.vocab.get(spec.ranges[0].1 as usize - 1));
                    self.heavy_list(&a[..a.iter().zip(b).take_while(|(x, y)| x == y).count()])
                })
                .flatten()
            {
                cand.extend_from_slice(list);
                rest = 1;
            }
            if spec.exact != NONE {
                let list = self.npost(spec.exact, spec.exact + 1);
                cand.extend(list.iter().take(HEAVY_TOP).map(|&d| d & POST_MASK));
                cand.extend(
                    list.iter()
                        .take(40_000)
                        .skip(HEAVY_TOP)
                        .filter(|&&d| d & SOLE != 0)
                        .take(HEAVY_TOP / 2)
                        .map(|&d| d & POST_MASK),
                );
            }
            for &(lo, hi, _) in &spec.ranges[rest..] {
                let list = self.npost(lo, hi);
                if hi - lo == 1 {
                    cand.extend(list.iter().take(HEAVY_TOP).map(|&d| d & POST_MASK));
                } else {
                    let at = cand.len();
                    cand.extend(list.iter().map(|&d| d & POST_MASK));
                    if cand.len() - at > HEAVY_TOP * 4 {
                        cand[at..].select_nth_unstable(HEAVY_TOP * 4);
                        cand.truncate(at + HEAVY_TOP * 4);
                    }
                }
            }
            true
        } else {
            for &(lo, hi, _) in &spec.ranges {
                cand.extend(self.npost(lo, hi).iter().map(|&d| d & POST_MASK));
                if !name_only {
                    cand.extend_from_slice(self.lpost(lo, hi));
                }
            }
            if streets_only {
                cand.retain(|&d| self.kind[d as usize] == KIND_STREET);
            }
            keep_smallest(cand, 12_000)
        };
        cand.sort_unstable();
        cand.dedup();
        for &d in cand.iter().filter(|&&d| !streets_only || self.kind[d as usize] == KIND_STREET) {
            if let Some((score, weak, full)) = self.score_doc(d, specs, sel, near, need_name) {
                out.push(Res { score, id: d, house: false, weak, full });
            }
        }
        if let (true, Some(nr)) = (truncated, near) {
            self.dgrid.for_rings(
                nr.0.origin,
                8,
                (8_000i32, 0),
                |(budget, found), d| {
                    if streets_only && self.kind[d as usize] != KIND_STREET {
                        return;
                    }
                    *budget -= 1;
                    if cand.binary_search(&d).is_ok() {
                        return;
                    }
                    if let Some((score, weak, full)) = self.score_doc(d, specs, sel, near, need_name) {
                        out.push(Res { score, id: d, house: false, weak, full });
                        *found += 1;
                    }
                },
                |(budget, found), r| *budget <= 0 || (r >= 2 && *found >= 30),
            );
        }
    }
    fn score_doc(
        &self,
        d: u32,
        specs: &[Spec],
        sel: &[u8],
        near: Option<&Near>,
        need_name: bool,
    ) -> Option<(f32, bool, u8)> {
        let di = d as usize;
        let f = &self.fwd[self.fwd_off[di] as usize..self.fwd_off[di + 1] as usize];
        let n_name = f.iter().take_while(|&&e| e >> CLS_SHIFT == CLS_NAME).count();
        let n_alt = f[n_name..].iter().take_while(|&&e| e >> CLS_SHIFT == CLS_ALT).count();
        let ((name, rest), m) = (f.split_at(n_name), sel.len());
        let (alt, loc) = rest.split_at(n_alt);
        let (mut used, mut qual, mut wher, mut at) = (0u32, [0u8; MAX_Q], [0u8; MAX_Q], [0u8; MAX_Q]);
        let (mut shared, mut plain_alt, mut n_region) = (false, false, 0usize);
        for (i, &si) in sel.iter().enumerate() {
            let sp = &specs[si as usize];
            let best_name = |skip: u32| {
                name.iter().enumerate().filter(|&(j, _)| (skip >> j) & 1 == 0).fold((0u8, 0), |b, (j, &e)| {
                    let q = sp.quality(e & ID_MASK);
                    if q > b.0 {
                        (q, j)
                    } else {
                        b
                    }
                })
            };
            let (bq, bj) = best_name(used);
            if bq > 0 {
                (used, qual[i], wher[i], at[i]) = (used | (1 << bj), bq, 1, bj as u8);
            } else {
                let (aq, plain) = alt.iter().fold((0u8, false), |b, &e| {
                    let q = sp.quality(e & ID_MASK);
                    let ok = e & MINOR == 0 || q >= Q_ALIAS || (q >= Q_PREFIX && sp.len >= KEYWORD_MIN_PREFIX);
                    if ok && q > b.0 {
                        (q, e & MINOR == 0)
                    } else {
                        b
                    }
                });
                if aq > 0 {
                    (qual[i], wher[i], plain_alt) = (aq, 2, plain_alt | plain);
                } else {
                    let (lq, reg) = loc.iter().fold((0u8, false), |(bq, reg), &e| {
                        let q = sp.quality(e & ID_MASK);
                        if q > bq || (q == bq && q > 0 && reg && e & MINOR == 0) {
                            (q, e & MINOR != 0)
                        } else {
                            (bq, reg)
                        }
                    });
                    if lq > 0 {
                        (qual[i], wher[i], n_region) = (lq, 3, n_region + usize::from(reg));
                    } else {
                        let (sq, sj) = best_name(0);
                        if sq == 0 {
                            return None;
                        }
                        (qual[i], wher[i], at[i], shared) = (sq, 1, sj as u8, true);
                    }
                }
            }
        }
        let (in_name, in_alt) =
            (wher[..m].iter().filter(|&&w| w == 1).count(), wher[..m].iter().filter(|&&w| w == 2).count());
        let (in_loc, covered) = (m - in_name - in_alt, used.count_ones() as usize);
        let minor_only = in_name > 0
            && in_alt == 0
            && in_loc > 0
            && (0..m).all(|i| wher[i] != 1 || name[at[i] as usize] & MINOR != 0);
        if need_name && in_name + in_alt == 0 {
            return None;
        }
        let (name_exact, in_order) =
            ((0..m).all(|i| wher[i] != 1 || qual[i] >= Q_ALIAS), (0..m).all(|i| wher[i] == 1 && at[i] as usize == i));
        let (sub, class) = (
            if self.kind[di] == KIND_STATION { self.cat[di] as usize } else { 0 },
            if self.kind[di] == KIND_POI { (self.cat[di] >> 12) as u8 } else { 0 },
        );
        let locality = class == CLASS_PLACE_MAJOR || class == CLASS_PLACE_MINOR;
        let (sig, sig_cov) = name
            .iter()
            .enumerate()
            .filter(|(_, &e)| e & MINOR == 0)
            .fold((0usize, 0usize), |(s, c), (j, _)| (s + 1, c + ((used >> j) & 1) as usize));
        let bonus = if minor_only {
            -25.0
        } else if shared {
            19.0
        } else if in_name == m {
            if covered == n_name && name_exact {
                60.0 - if locality { 12.0 } else { 0.0 }
            } else {
                let base: f32 = if in_order {
                    40.0 + if covered == n_name { 5.0 } else { 0.0 }
                } else if sub > 0
                    && name_exact
                    && covered == n_name - sub
                    && used == (((1u32 << n_name) - 1) & !((1u32 << sub) - 1))
                {
                    50.0
                } else if sub > 0 && (0..m).all(|i| at[i] as usize == sub + i) {
                    32.0
                } else if covered == n_name {
                    36.0
                } else {
                    25.0
                };
                let frac = if sig > 0 && sig_cov < sig { sig_cov as f32 / sig as f32 } else { 0.0 };
                base.max(25.0 + 30.0 * frac * frac)
            }
        } else if in_name > 0 {
            let name_full = covered == n_name && name_exact;
            if in_alt == 0 && name_full {
                52.0
            } else if in_loc == 0 && name_full && (0..m).all(|i| qual[i] >= Q_ALIAS) {
                46.0
            } else if in_loc == 0
                || (in_alt == 0 && (0..m).filter(|&i| wher[i] == 1).enumerate().all(|(k, i)| at[i] as usize == k))
            {
                30.0
            } else {
                12.0
            }
        } else if in_alt > 0 {
            if in_loc > 0 {
                12.0
            } else if !plain_alt {
                34.0
            } else if (0..m).all(|i| qual[i] >= Q_ALIAS) {
                24.0
            } else {
                16.0
            }
        } else {
            -25.0
        };
        let mut s = self.stat[di] as f32 * 0.5 + bonus
            - 10.0 * n_region as f32
            - if in_name > 0 { (1.5 * (sig - sig_cov.min(sig)) as f32).min(6.0) } else { 0.0 }
            + near.map_or(0.0, |nr| nr.boost(self.lat[di], self.lon[di]));
        for (i, &si) in sel.iter().enumerate() {
            s += match qual[i] {
                Q_FUZZY => -12.0,
                Q_PREFIX if !specs[si as usize].last => -3.0,
                Q_ALIAS => -3.0,
                Q_EXACT if specs[si as usize].last => 4.0,
                _ => 0.0,
            };
        }
        let whole = !minor_only && !shared && in_name == m && covered == n_name && name_exact;
        let town_stop = sub > 0 && !shared && in_name == m && name_exact && used == (1u32 << sub) - 1;
        let full = if town_stop {
            if name[sub..].iter().all(|&e| STATION_WORDS.contains(&self.vocab.get((e & ID_MASK) as usize))) {
                MAIN_STATION
            } else {
                TOWN_STOP
            }
        } else if !whole {
            0
        } else if locality
            && self
                .cats
                .get((self.cat[di] & 0xfff) as usize)
                .is_some_and(|l| matches!(l.as_str(), "City" | "Town" | "Village"))
        {
            FULL_TOWN
        } else {
            FULL_NAME
        };
        Some((s, minor_only || in_name + in_alt == 0, full))
    }

    fn houses(&self, num: &str, num_is_last: bool, near: Option<&Near>, streets: &mut Vec<Res>, out: &mut Vec<Res>) {
        let n_int = text::leading_int(num);
        if n_int == u32::MAX || streets.is_empty() {
            return;
        }
        if streets.len() > 40 {
            streets.select_nth_unstable_by(40, |a, b| b.score.total_cmp(&a.score));
            streets.truncate(40);
        }
        let pure_digits = num.bytes().all(|b| b.is_ascii_digit());
        let ids_of = |lo: u32, hi: u32| {
            (self.hn_int.partition_point(|&x| x < lo) as u32, self.hn_int.partition_point(|&x| x <= hi) as u32)
        };
        let (same, mut any_exact) = (ids_of(n_int, n_int), false);
        for st in streets.iter_mut() {
            let (di, s) = (st.id as usize, self.ext[st.id as usize] as usize);
            let (a, b) = (self.house_off[s] as usize, self.house_off[s + 1] as usize);
            let (hs, base_pos) = (&self.h_hn[a..b], self.doc_pos(di));
            let base = st.score - near.map_or(0.0, |n| n.boost(base_pos.lat, base_pos.lon));
            let mut push = |h: usize, bonus: f32| {
                let hp = self.house_pos_on(h, base_pos);
                out.push(Res {
                    score: base + bonus + near.map_or(0.0, |n| n.boost(hp.lat, hp.lon)),
                    id: h as u32,
                    house: true,
                    weak: false,
                    full: 0,
                });
            };
            let (mut exact, mut extra, i0) = (false, 0.0f32, hs.partition_point(|&x| x < same.0));
            for (k, &hn) in hs[i0..].iter().take_while(|&&hn| hn < same.1).enumerate() {
                let key = self.hn_key.get(hn as usize);
                if key == num.as_bytes() {
                    exact = true;
                    push(a + i0 + k, 45.0);
                } else if key.starts_with(num.as_bytes()) && extra < 4.0 {
                    extra += 0.5;
                    push(a + i0 + k, 28.0 - extra);
                } else if !pure_digits && key.iter().all(u8::is_ascii_digit) {
                    push(a + i0 + k, 12.0);
                }
            }
            if num_is_last && pure_digits && !num.starts_with('0') {
                let (mut mult, mut shown) = (10u32, 0.0f32);
                while mult <= 1000 && n_int < 10_000 && shown < 3.0 {
                    let r = ids_of(n_int * mult, n_int * mult + mult - 1);
                    let j0 = hs.partition_point(|&x| x < r.0);
                    for k in
                        (0..hs[j0..].iter().take_while(|&&hn| hn < r.1).count()).take(((3.0 - shown) * 2.0) as usize)
                    {
                        shown += 0.5;
                        push(a + j0 + k, 12.0 - shown);
                    }
                    mult *= 10;
                }
            }
            (st.house, any_exact) = (exact, any_exact | exact);
        }
        if !any_exact && num.len() < 4 {
            out.extend(streets.iter().filter(|s| !s.house).map(|st| Res {
                score: st.score - 6.0,
                id: st.id,
                house: false,
                weak: st.weak,
                full: 0,
            }));
        }
    }

    fn loc_parts(&self, loc: u16) -> (&str, &str) {
        if loc == LOC_NONE || loc as usize >= self.locs.len() {
            return ("", "");
        }
        let s = self.locs.str(loc as usize);
        s.split_once('\x1f').unwrap_or((s, ""))
    }
    fn loc_label(&self, loc: u16) -> String {
        match self.loc_parts(loc) {
            ("", c) => c.to_string(),
            (p, "") => p.to_string(),
            (p, c) => format!("{p} {c}"),
        }
    }
    fn doc_pos(&self, d: usize) -> LatLon {
        LatLon { lat: self.lat[d], lon: self.lon[d] }
    }
    fn doc_stat_hit(&self, d: u32) -> Option<Hit> {
        (d != NONE).then(|| self.doc_hit(d, self.stat[d as usize] as f32 * 0.5))
    }
    fn doc_hit(&self, d: u32, score: f32) -> Hit {
        let di = d as usize;
        let (name, sub) = self.strs.str(di).split_once('\x1f').unwrap_or((self.strs.str(di), ""));
        let pos = self.doc_pos(di);
        match self.kind[di] {
            KIND_STATION => {
                let st = self.ext[di];
                Hit {
                    station: Some(st),
                    ..hit_base(
                        HitKind::Station,
                        format!("st:{}", self.st_ids[st as usize]),
                        name.into(),
                        String::new(),
                        pos,
                        score,
                        "station",
                    )
                }
            }
            KIND_POI => {
                let (label, class) = (
                    self.cats.get((self.cat[di] & 0xfff) as usize).map_or("Place", String::as_str),
                    (self.cat[di] >> 12) as u8,
                );
                let (pc, city) = self.loc_parts(self.loc[di]);
                let detail = match class {
                    CLASS_PLACE_MAJOR => label.to_string(),
                    CLASS_PLACE_MINOR => join_detail(
                        label,
                        &if kante_core::text::normalize(city) == kante_core::text::normalize(name) {
                            pc.into()
                        } else {
                            self.loc_label(self.loc[di])
                        },
                        "",
                    ),
                    CLASS_NATURE => join_detail(label, city, ""),
                    _ => join_detail(label, sub, city),
                };
                let rank = self.ext[di] as usize;
                let mut h = hit_base(
                    HitKind::Poi,
                    format!("poi:{}", self.poi_code.get(rank).copied().unwrap_or(0)),
                    name.into(),
                    detail,
                    pos,
                    score,
                    cats::icon(label, class),
                );
                (h.category, h.info) = (label.into(), self.poi_info_at(rank).map(Box::new));
                if self.more.present && rank < self.more.prom.len() {
                    (h.prominence, h.tag) =
                        (Some(self.more.prom[rank]), self.tag_name(self.more.tag[rank]).to_string());
                }
                h
            }
            _ => hit_base(
                HitKind::Address,
                format!("addr:{}", (self.ext[di] as u64) * 2 + 1),
                name.into(),
                if self.cat[di] == 1 {
                    self.loc_parts(self.loc[di]).1.to_string()
                } else {
                    self.loc_label(self.loc[di])
                },
                pos,
                score,
                "address",
            ),
        }
    }
    fn house_hit(&self, h: u32, score: f32) -> Hit {
        let hi = h as usize;
        let d = self.street_doc.get(self.house_off.partition_point(|&o| o <= h) - 1).copied().unwrap_or(NONE);
        let (sname, base) =
            if d == NONE { ("", LatLon::NONE) } else { (self.doc_name(d as usize), self.doc_pos(d as usize)) };
        let hn = text::outbuilding_of(self.hn_raw.str(self.h_hn[hi] as usize));
        hit_base(
            HitKind::Address,
            format!("addr:{}", h as u64 * 2),
            format!("{sname} {hn}"),
            self.loc_label(self.h_loc[hi]),
            self.house_pos_on(hi, base),
            score,
            "address",
        )
    }
    pub fn resolve(&self, id: &str) -> Option<Hit> {
        if let Some(g) = id.strip_prefix("st:") {
            let i = self.st_sorted.binary_search_by(|&s| self.st_ids[s as usize].as_str().cmp(g)).ok()?;
            return self.doc_stat_hit(self.st_doc[self.st_sorted[i] as usize]);
        }
        if let Some(n) = id.strip_prefix("poi:") {
            let code: u64 = n.parse().ok()?;
            return match self.poi_code.binary_search(&code) {
                Ok(i) => self.doc_stat_hit(self.poi_doc[i]),
                Err(_) => self.more.u_code.binary_search(&code).ok().map(|u| self.extra_hit(u, 0.0)),
            };
        }
        let n: u64 = id.strip_prefix("addr:")?.parse().ok()?;
        if n & 1 == 1 {
            return self.doc_stat_hit(*self.street_doc.get((n >> 1) as usize)?);
        }
        let h = n >> 1;
        (h < self.h_dpos.len() as u64).then(|| {
            let d =
                self.street_doc.get(self.house_off.partition_point(|&o| o as u64 <= h) - 1).copied().unwrap_or(NONE);
            self.house_hit(h as u32, if d == NONE { 0.0 } else { self.stat[d as usize] as f32 * 0.5 })
        })
    }
    pub fn reverse(&self, pos: LatLon) -> Option<Hit> {
        if pos.is_none() {
            return None;
        }
        let (nr, n_houses) = (Near::new(pos), self.h_dpos.len() as u32);
        let (house, street) = self.fine.for_rings(
            pos,
            1,
            ((60.0f32, NONE), (150.0f32, NONE)),
            |(house, street), it| {
                if it < n_houses {
                    let hp = self.house_pos(it as usize);
                    let d = nr.dist(hp.lat, hp.lon);
                    if d < house.0 {
                        *house = (d, it);
                    }
                } else {
                    let i = (it - n_houses) as usize;
                    let d = nr.dist(self.sp_lat[i], self.sp_lon[i]);
                    if d < street.0 {
                        *street = (d, self.sp_street[i]);
                    }
                }
            },
            |_, _| false,
        );
        if let Some((d, dist)) = self.place_at(pos, house.0.min(30.0)) {
            return Some(self.doc_hit(d, dist));
        }
        if house.1 != NONE {
            return Some(self.house_hit(house.1, house.0));
        }
        if let Some(d) = (street.1 != NONE).then(|| self.street_doc[street.1 as usize]).filter(|&d| d != NONE) {
            return Some(Hit { pos, ..self.doc_hit(d, street.0) });
        }
        let best = self.dgrid.for_rings(
            pos,
            10,
            (f32::MAX, NONE),
            |best, d| {
                let di = d as usize;
                if self.kind[di] != KIND_POI {
                    return;
                }
                let class = (self.cat[di] >> 12) as u8;
                let eff = nr.dist(self.lat[di], self.lon[di])
                    * if class == CLASS_PLACE_MAJOR || class == CLASS_PLACE_MINOR { 0.4 } else { 1.0 };
                if eff < best.0 {
                    *best = (eff, d);
                }
            },
            |b, r| b.1 != NONE && b.0 < r as f32 * 450.0 * 0.4,
        );
        (best.1 != NONE).then(|| self.doc_hit(best.1, nr.dist(self.lat[best.1 as usize], self.lon[best.1 as usize])))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn aliases_are_folded_words() {
        for w in text::ALIASES.split([',', '=']) {
            let mut folded = String::new();
            text::fold_word(w, &mut folded);
            assert_eq!(folded, w, "words are compared folded: this alias can never match");
        }
    }
    #[test]
    fn text_country_and_pictures() {
        use text::*;
        for (inp, want) in [
            ("Zürich, Bahnhofstr. 3a", &["zurich", "bahnhofstrasse", "3a"][..]),
            ("Zuerich HB", &["zurich", "hb"]),
            ("Sankt Gallen", &["st", "gallen"]),
            ("St. Gallen", &["st", "gallen"]),
            ("Saint-Imier", &["st", "imier"]),
            ("Zürcher Str.", &["zurcher", "strasse"]),
            ("Rue du Mont-Blanc", &["ru", "du", "mont", "blanc"]),
            ("Genève-Aéroport", &["geneve", "aroport"]),
            ("geneve aeroport", &["geneve", "aroport"]),
            ("McDonald's", &["mcdonalds"]),
            ("McDonald’s Bern", &["mcdonalds", "bern"]),
            ("L'Isle d'Or", &["l", "isle", "d", "or"]),
        ] {
            assert_eq!(tokens(inp), want, "{inp}");
        }
        for (a, b) in
            [("Oerlikon", "Örlikon"), ("Zu\u{308}rich", "Zürich"), ("Cafe\u{301}'s", "Café's"), ("L's\u{30c}", "L'š")]
        {
            assert_eq!(tokens(a), tokens(b));
        }
        let mut t = Toks::default();
        tokenize_query("bahnhofstr str", &mut t);
        assert_eq!(t.iter().collect::<Vec<_>>(), ["bahnhofstrasse", "str"]);
        t.clear();
        tokenize_query("zue", &mut t);
        assert_eq!(t.get(0), "zu");
        for (a, b, p, want) in [
            ("hirschengrabn", "hirschengraben", false, true),
            ("hirschengrabenn", "hirschengraben", false, true),
            ("hirschengrabem", "hirschengraben", false, true),
            ("hirschengarben", "hirschengraben", false, true),
            ("xirschengraben", "hirschengraben", false, true),
            ("hirschngrabn", "hirschengraben", false, false),
            ("hirsch", "hirschengraben", false, false),
            ("hirshen", "hirschengraben", true, true),
            ("hirschx", "hirschengraben", true, false),
            ("zurihc", "zurich", false, true),
        ] {
            assert_eq!(within1(a.as_bytes(), b.as_bytes(), p), want, "{a}/{b}");
        }
        assert!(
            ["3", "3a", "12bis", "8001"].into_iter().all(is_house_number)
                && ["a3", "80010"].into_iter().all(|s| !is_house_number(s))
        );
        assert_eq!((leading_int("12a"), leading_int("a")), (12, u32::MAX));
        assert_eq!(
            ["21.1", "4a.2", "4 a.12", "21", "12-14", "1.5.3", "A.1", "3."].map(outbuilding_of),
            ["21", "4a", "4 a", "21", "12-14", "1.5.3", "A.1", "3."]
        );
        let ll = LatLon::from_deg;
        assert!([ll(47.1394, 9.5228), ll(47.2126, 9.5233), ll(47.1126, 9.5767)]
            .into_iter()
            .all(country::in_liechtenstein));
        assert!([ll(47.1690, 9.4780), ll(47.2372, 9.5983), ll(47.0430, 9.4430), ll(46.9480, 7.4474)]
            .into_iter()
            .all(|p| !country::in_liechtenstein(p)));
        assert_eq!(
            (country::of(ll(47.1394, 9.5228)), country::named("liechtenstein", false), country::named("liecht", true)),
            (
                country::Country::Liechtenstein,
                Some(country::Country::Liechtenstein),
                Some(country::Country::Liechtenstein)
            )
        );
        assert_eq!(
            (
                country::named("liecht", false),
                country::named("schweiz", false),
                country::named("schwe", false),
                country::named("bern", true)
            ),
            (None, Some(country::Country::Switzerland), None, None)
        );
        let dir = std::env::temp_dir().join(format!("kante-pictures-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("pictures.tsv");
        let tsv = "qid\tp18\tp154\tfetched\nQ1\tZytglogge Bern.jpg\t\t2026-12-01\nQ2\t\tMigros logo.svg\t2026-12-01\nQ4\t\t\t2026-12-01\nnot an item\nQ05\tx.jpg\t\t2026-12-01\n";
        std::fs::write(&path, tsv).unwrap();
        let pics = Pictures::read(&path).unwrap();
        assert!(pics.len() == 3 && Pictures::read(&dir.join("none.tsv")).unwrap().is_empty());
        let _ = std::fs::remove_dir_all(&dir);
        let mut raw = RawData::default();
        let (p, fp) = (ll(46.95, 7.44), "https://commons.wikimedia.org/wiki/Special:FilePath/");
        let add = |raw: &mut RawData, name, label, sc, code, info: PoiInfo| {
            raw.add_poi(name, "", label, sc, CLASS_POI, "", "", p, code);
            raw.add_poi_info(&info, "");
        };
        add(&mut raw, "Zytglogge", "Attraction", 40, 4, PoiInfo { wikidata: "Q1".into(), ..Default::default() });
        add(
            &mut raw,
            "Migros",
            "Supermarket",
            34,
            8,
            PoiInfo {
                brand_wikidata: "Q2".into(),
                wikidata: "Q1".into(),
                image: "https://x.ch/a.jpg".into(),
                ..Default::default()
            },
        );
        assert!(
            pictures::wanted(&raw) == ["Q1", "Q2"]
                && pics.has("Q1")
                && pics.has("Q2")
                && !pics.has("Q3")
                && pictures::missing(&raw, &pics) == (0, 2)
        );
        add(&mut raw, "Bärengraben", "Attraction", 40, 12, PoiInfo { wikidata: "Q3".into(), ..Default::default() });
        assert_eq!(pictures::missing(&raw, &pics), (1, 3));
        add(&mut raw, "Brunnen", "Fountain", 40, 16, PoiInfo { wikidata: "Q4".into(), ..Default::default() });
        assert_eq!((pictures::missing(&raw, &pics), pictures::apply(&mut raw, &pics)), ((1, 4), (1, 1)));
        let dec = |i: usize| PoiInfo::decode(raw.s(raw.pois[i].info)).unwrap();
        let (p0, p1) = (dec(0), dec(1));
        assert_eq!(
            (p0.image, p1.image.as_str(), p1.logo),
            (
                format!("{fp}Zytglogge_Bern.jpg?width=400"),
                "https://x.ch/a.jpg",
                format!("{fp}Migros_logo.svg?width=400")
            )
        );
        assert!(dec(3).image.is_empty());
    }
    #[test]
    fn compact_house_deltas_outliers_and_interned_poi_info_roundtrip() {
        let ll = LatLon::from_deg;
        let (h1, h2, h99) = (ll(46.9480, 7.4400), ll(46.9481, 7.4401), ll(46.9590, 7.4520));
        let (p1, p2, u1, u2) = (ll(46.9482, 7.4405), ll(46.9485, 7.4410), ll(46.9486, 7.4412), ll(46.9490, 7.4418));
        let mut raw = RawData::default();
        for (n, pos) in [("1", h1), ("2", h2), ("99", h99)] {
            raw.add_addr("Langgasse", n, "3011", "Bern", pos);
        }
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
        for (i, pos) in [u1, u2].into_iter().enumerate() {
            raw.add_tag_only("", "Migros", "Supermarket", "shop:supermarket", "", "", pos, 200 + 4 * i as u64, &info);
        }
        let path = std::env::temp_dir().join(format!("kante-search-compact-{}.bin", std::process::id()));
        save(&path, &build_from_raw(&Timetable::default(), &raw)).unwrap();
        let ix = load(&path).unwrap();
        let _ = std::fs::remove_file(&path);
        assert!(!ix.h_ov_idx.is_empty() && ix.h_ov_idx.len() == ix.h_ov_pos.len());
        assert_eq!((ix.poi_logos.len(), ix.poi_info.len(), ix.more.u_info.len()), (1, 2, 2));
        for (q, want) in [("Langgasse 1", h1), ("Langgasse 99", h99)] {
            let h = &ix.search(q, None, 1)[0];
            assert_eq!(
                (h.pos, ix.resolve(&h.id).unwrap().pos, ix.reverse(want).unwrap().pos, h.detail.as_str()),
                (want, want, want, "3011 Bern"),
                "{q}"
            );
        }
        for (q, want_pos) in [("Migros A", p1), ("Migros B", p2)] {
            let h = &ix.search(q, None, 1)[0];
            assert_eq!((h.pos, h.info.as_deref()), (want_pos, Some(&info)), "{q}");
        }
        let extra: Vec<_> = ix
            .search_tags(&["shop:supermarket"], "", u1, None, 200.0, 10)
            .into_iter()
            .filter(|h| h.id == "poi:200" || h.id == "poi:204")
            .collect();
        assert!(extra.len() == 2 && extra.iter().all(|h| h.info.as_deref() == Some(&info)));
    }
}
