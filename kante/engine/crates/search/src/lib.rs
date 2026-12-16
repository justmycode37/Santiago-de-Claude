//! kante-search — the geocoder: stations, street addresses and places behind
//! one type-ahead box. See docs/ARCHITECTURE.md for the contract.
//!
//! # What is indexed
//! - **Stations** from `Timetable::stations`, ranked by `Station::weight`.
//!   Rail stations also answer to "bahnhof", "gare", "stazione" (and "hb" for
//!   a town's main station), so "bern hb" finds the station called "Bern".
//! - **Places** from OSM: localities, amenities, shops, sights, peaks, lakes …
//!   (`cats.rs` decides what counts, what it is called and how prominent it
//!   is; a Wikidata link is the "well-known" signal). Each also answers to its
//!   category in four languages ("apotheke", "pharmacie" …), and a restaurant
//!   to what it serves ("pizza", "sushi", "vegan": `cuisine`, `diet:*`). A place
//!   carries what a map shows with it ([`PoiInfo`]: cuisine, opening hours,
//!   website, phone, a photo, its Wikidata items) and an icon key
//!   (`cats::icon`), and a business with a website, hours or a photo ranks a
//!   little above a bare name.
//! - **Streets**: one entry per street name + locality, merged from address
//!   tags and named `highway` ways, positioned at the house nearest to the
//!   centre of its houses (or the way vertex nearest to the way's centre).
//! - **Houses**: every `addr:housenumber`; reached through their street, so
//!   they cost no tokens.
//! - **Official inputs** (`official.rs`, each optional; [`Official`]):
//!   - the building address register: its addresses join OpenStreetMap's, and
//!     an OSM address with the same street and number within 50 m of one is
//!     dropped as its twin (so its entrances count once). Addresses with no
//!     twin stay (Liechtenstein's, ones the register lacks);
//!   - the directory of localities and postcodes: a place per postcode and
//!     locality ("3011" → "3011 Bern"), and the localities OpenStreetMap has
//!     no place of the same name for within 5 km;
//!   - swissNAMES3D: hamlets, quarters, peaks, passes, lakes, valleys … of the
//!     kinds in `NAME_KINDS`, unless OpenStreetMap or the directory has the
//!     same name nearby. Ranked 12–28, below the stops, addresses and OSM
//!     places they would otherwise crowd out.
//!
//!   Every address, street and place also answers to its municipality and
//!   canton ("Ittigen", "BE", "Bern") as *region* words: they may narrow a
//!   search but cost a little, so the town it is in still ranks first.
//! - **Places by kind** (`tags.rs`): every place's OpenStreetMap tags
//!   ("amenity:pharmacy") and how well known it is, and the places a traveller
//!   looks for by kind only (a cash machine, a toilet, a car park without a
//!   name), which a name typed never finds. Wikidata's photos and brand logos
//!   are filled in when the index is built (`pictures.rs`).
//!
//! # Shape of the index
//! Stations, places and streets are *documents*, numbered by descending
//! prominence, so every posting list is already in ranking order and "the best
//! k" is "the first k". Tokens live in one sorted vocabulary (a prefix is a
//! range of ids); there are two inverted lists per token (name / locality) and
//! a forward list per document for verification and scoring. Prefixes with
//! more than `HEAVY_MIN` postings ("b", "bahnhof") have a precomputed top
//! list. Everything is a flat array; the query path allocates only its result.
//!
//! # Matching and ranking (`query.rs`)
//! Tokens are canonical (`text.rs`): no case, no diacritics, `ae/oe/ue` = the
//! umlaut, `str.` = `strasse`, `st.` = `sankt` = `saint`, plus a small alias
//! table (`hbf`, `genf`, `geneva`, `av.` …). Every typed word must match a
//! word of the name, of another name, or of the locality; the last word (and
//! any word of three letters or more) may be a prefix. A number is also tried
//! as a house number of the streets the other words select.
//!
//! Score = prominence (0…100, stations 45…100 by weight, localities ≤ 74,
//! places ≤ 68, streets ≤ 36) + how the words fit the name (whole name 60,
//! the stop's own name 50, beginning of the name 40, …) + up to 45 for being
//! close to `near` (half of it at 2 km) + 45 for an exact house number.
//! When that finds fewer than three results, words of five letters or more
//! are retried one edit away (insert, delete, substitute, transpose).
//! Results that match only by locality or region words, or only by minor
//! name words, are *weak*: they do not count towards the three.
//!
//! When there are still fewer than three, the query is relaxed: words found
//! nowhere and filler words ("in", "plz", "gemeinde", "adresse" …) are left
//! out, then any one other word, then any two (a word common in the index
//! costs more to leave out than a rare one). Each stage ranks below the
//! results of the stages before it.
//!
//! A town, city or village whose whole name was typed ranks above every
//! result that does not match its whole name (those that only begin with the
//! words or hold them among others), however near or prominent; its own
//! stations and stops ("Bern, Bahnhof") are not lifted over. A country's name
//! after a place ("steg schweiz", `country.rs`) is read both as typed and as a
//! place to search without it: results inside that country (Liechtenstein's
//! border, else Switzerland) rank first, those outside 40 lower, and a place
//! typed by its whole name with the word in it ("Kunstmuseum Liechtenstein")
//! above both.
//!
//! # Missing localities
//! 11 % of the address points in the Swiss extract have no `addr:city` or
//! `addr:postcode` (254 000 of 2.24 million; 8 000 stay incomplete). They
//! inherit them from (1) the usual town of their postcode, (2) the nearest
//! complete address on a street of the same name within about a kilometre,
//! (3) the nearest complete address at all, looked up in grids of 150 m,
//! 600 m, 2.4 km and 9.6 km cells that each remember the majority locality of
//! the cell. Places and street-only ways use the same lookup.
//!
//! # Ids
//! `st:<gtfs id>`; `poi:<OSM id × 4 + element type>` (stable across
//! rebuilds); places from the official inputs `poi:<code>` with the lowest
//! two bits 3, which no OSM element type has (a postcode's or a swissNAMES3D
//! name's is stable across rebuilds); `addr:<2 × house number index>` /
//! `addr:<2 × street + 1>` (valid for one built index).

mod build;
mod cats;
mod country;
mod official;
mod osm;
mod pictures;
mod parts;
pub use parts::{save_places, save_stations, PLACES_FILE, PLACES_SCHEMA};
mod query;
mod tags;
mod text;

pub(crate) use kante_core::flat::Arr;
use kante_core::{BBox, LatLon, StationIdx, Timetable};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

pub use country::Country;
pub use cats::{icon, CLASS_NATURE, CLASS_PLACE_MAJOR, CLASS_PLACE_MINOR, CLASS_POI};
pub use official::{Official, PlaceStats};
pub use osm::{read_parts, RawData};
pub use pictures::Pictures;

/// Schema tag of the index file ([`save`], [`load`]). `search-v15` compacts locality ids to `u16`,
/// delta-encodes house coordinates from their street, and interns `PoiInfo` records and brand logos.
/// `search-v14` stores independent regional station vocabularies with rail and name qualifier flags.
/// `search-v13` uses a fixed station prominence scale. `search-v12` routes postcodes by locality.
/// `search-v11` stores the station name masks, separate feed vocabularies and a regional word directory.
/// `search-v5`: tokens drop decomposed marks and fold more letters (ý ž š ł ẞ, č ř …)
/// (`core::text::normalize`), and a stop's town-token count matches its deduplicated tokens. `search-v4`: the official
/// inputs it was built with (`sources`), and what `tags.rs` adds (places by kind, prominence, tags). An index of an older layout is not read:
/// a new schema makes `kante build` build the search step again.
pub const SEARCH_SCHEMA: &str = "search-v15";

/// Low four bits of a station category store the number of town tokens.
const RAIL: u16 = 1 << 4;
const QUALIFIED: u16 = 1 << 5;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum HitKind {
    Station,
    Address,
    Poi,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Hit {
    pub kind: HitKind,
    /// `st:<station gtfs id>`, `addr:<n>`, `poi:<n>`
    pub id: String,
    pub name: String,
    /// Empty for stations; "3011 Bern" for addresses; "Supermarket · Bern" for places.
    pub detail: String,
    pub pos: LatLon,
    /// Station hits: index into `Timetable::stations`.
    pub station: Option<StationIdx>,
    /// Ranking score (higher is better). For `reverse`: distance in metres.
    pub score: f32,
    /// What to draw for it: "station", "address", or for a place one of the keys of [`icon`]
    /// ("restaurant", "cafe", "museum", "city" …).
    #[serde(default)]
    pub icon: String,
    /// Places: their category label ("Restaurant"), the first part of `detail`. Empty otherwise.
    #[serde(default)]
    pub category: String,
    /// Places: what OpenStreetMap knows about them beyond the name, when it knows anything.
    #[serde(default)]
    pub info: Option<Box<PoiInfo>>,
    /// Places: how well known, 0…100 (`cats::prominence`); None for anything else, and from an index without it.
    #[serde(default)]
    pub prominence: Option<u8>,
    /// Places: the OpenStreetMap tag that makes it this kind ("amenity:pharmacy"); in a search by kind, the one
    /// asked for that it has. Empty when not known.
    #[serde(default)]
    pub tag: String,
}

/// What a map shows about a place besides its name and category. Every field is optional (empty = unknown).
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PoiInfo {
    /// What a restaurant serves, readable: "Italian, Pizza".
    #[serde(skip_serializing_if = "String::is_empty", default)]
    pub cuisine: String,
    /// "Vegan", "Vegetarian options" …
    #[serde(skip_serializing_if = "String::is_empty", default)]
    pub diet: String,
    /// The OpenStreetMap `opening_hours` value as mapped ("Mo-Fr 08:00-18:30; Sa 08:00-17:00").
    #[serde(skip_serializing_if = "String::is_empty", default)]
    pub opening_hours: String,
    /// An http(s) URL.
    #[serde(skip_serializing_if = "String::is_empty", default)]
    pub website: String,
    #[serde(skip_serializing_if = "String::is_empty", default)]
    pub phone: String,
    /// A photo of it: an http(s) URL of an image (Wikimedia Commons ones scaled to 400 px wide).
    #[serde(skip_serializing_if = "String::is_empty", default)]
    pub image: String,
    /// Its Wikidata item ("Q72"): a client may look up a photo there (property P18) when `image` is empty.
    #[serde(skip_serializing_if = "String::is_empty", default)]
    pub wikidata: String,
    /// Its brand's Wikidata item (a Migros or a Coop): the brand's logo is property P154 there.
    #[serde(skip_serializing_if = "String::is_empty", default)]
    pub brand_wikidata: String,
    /// Hotels: their stars ("4", "3S").
    #[serde(skip_serializing_if = "String::is_empty", default)]
    pub stars: String,
    /// OpenStreetMap's `wheelchair`: "yes", "limited" or "no".
    #[serde(skip_serializing_if = "String::is_empty", default)]
    pub wheelchair: String,
    /// Its brand's logo (Wikidata P154 of `brand_wikidata`, looked up when the index is built): an https URL.
    #[serde(skip_serializing_if = "String::is_empty", default)]
    pub logo: String,
}

impl PoiInfo {
    const FIELDS: usize = 11;

    fn fields(&self) -> [&str; Self::FIELDS] {
        [
            &self.cuisine,
            &self.diet,
            &self.opening_hours,
            &self.website,
            &self.phone,
            &self.image,
            &self.wikidata,
            &self.brand_wikidata,
            &self.stars,
            &self.wheelchair,
            &self.logo,
        ]
    }

    pub fn is_empty(&self) -> bool {
        self.fields().iter().all(|f| f.is_empty())
    }

    /// One string for the index: the fields in order, separated by 0x1f; "" when all are empty.
    pub(crate) fn encode(&self) -> String {
        if self.is_empty() {
            return String::new();
        }
        let mut s = String::new();
        for (i, f) in self.fields().iter().enumerate() {
            if i > 0 {
                s.push('');
            }
            s.extend(f.chars().map(|c| if c.is_control() { ' ' } else { c }));
        }
        s
    }

    /// (One from an index of the older layout has the first nine fields: the others are empty.)
    pub(crate) fn decode(s: &str) -> Option<PoiInfo> {
        Self::decode_with_logos(s, None)
    }

    /// Decode an interned `PoiInfo` string whose logo field stores an index into `logos`.
    pub(crate) fn decode_with_logos(s: &str, logos: Option<&Pool>) -> Option<PoiInfo> {
        if s.is_empty() {
            return None;
        }
        let mut f = s.split('\x1f').map(str::to_string);
        let mut next = || f.next().unwrap_or_default();
        let cuisine = next();
        let diet = next();
        let opening_hours = next();
        let website = next();
        let phone = next();
        let image = next();
        let wikidata = next();
        let brand_wikidata = next();
        let stars = next();
        let wheelchair = next();
        let raw_logo = next();
        let logo = match (logos, raw_logo.is_empty()) {
            (Some(pool), false) => raw_logo.parse::<usize>().ok().filter(|&i| i < pool.len()).map_or(raw_logo, |i| pool.str(i).to_string()),
            _ => raw_logo,
        };
        Some(PoiInfo { cuisine, diet, opening_hours, website, phone, image, wikidata, brand_wikidata, stars, wheelchair, logo })
    }
}

/// Deduplicates encoded `PoiInfo` records and interns repeated brand logo URLs into a shared pool.
pub(crate) struct PoiInfoInterner {
    logo_ids: rustc_hash::FxHashMap<Box<str>, u32>,
    info_ids: rustc_hash::FxHashMap<Box<str>, u32>,
    pub(crate) infos: Pool,
}

impl PoiInfoInterner {
    pub(crate) fn new(logos: &Pool) -> Self {
        let mut logo_ids = rustc_hash::FxHashMap::default();
        for i in 0..logos.len() {
            logo_ids.insert(logos.str(i).into(), i as u32);
        }
        let mut infos = Pool::new();
        infos.push(b"");
        let mut info_ids = rustc_hash::FxHashMap::default();
        info_ids.insert("".into(), 0);
        Self { logo_ids, info_ids, infos }
    }

    /// Intern `raw` (a `\x1f`-separated `PoiInfo`), replacing any logo URL with its index in `logos`
    /// and stripping trailing empty fields. Empty records always map to id 0.
    pub(crate) fn intern(&mut self, raw: &str, logos: &mut Pool) -> u32 {
        if raw.is_empty() {
            return 0;
        }
        let mut parts = [""; PoiInfo::FIELDS];
        for (slot, val) in parts.iter_mut().zip(raw.split('\x1f')) {
            *slot = val;
        }
        let logo_buf;
        if !parts[10].is_empty() {
            let lid = if let Some(&id) = self.logo_ids.get(parts[10]) {
                id
            } else {
                let id = logos.len() as u32;
                logos.push(parts[10].as_bytes());
                self.logo_ids.insert(parts[10].into(), id);
                id
            };
            logo_buf = lid.to_string();
            parts[10] = &logo_buf;
        }
        let Some(last) = parts.iter().rposition(|p| !p.is_empty()) else {
            return 0;
        };
        let compact = parts[..=last].join("\x1f");
        if let Some(&id) = self.info_ids.get(compact.as_str()) {
            return id;
        }
        let id = self.infos.len() as u32;
        self.infos.push(compact.as_bytes());
        self.info_ids.insert(compact.into_boxed_str(), id);
        id
    }
}

pub(crate) const KIND_STATION: u8 = 0;
pub(crate) const KIND_POI: u8 = 1;
pub(crate) const KIND_STREET: u8 = 2;

/// Forward-list entry: token id in the low 29 bits, a "minor word" flag
/// ("de", "am" …) in bit 29, the class in the top two bits.
pub(crate) const CLS_SHIFT: u32 = 30;
pub(crate) const CLS_NAME: u32 = 0;
pub(crate) const CLS_ALT: u32 = 1;
pub(crate) const CLS_LOC: u32 = 2;
pub(crate) const MINOR: u32 = 1 << 29;
pub(crate) const ID_MASK: u32 = MINOR - 1;
/// Name-posting flag: the token is the document's whole name.
pub(crate) const SOLE: u32 = 1 << 31;
/// Name-posting flag: the token is a category keyword ("bahnhof" on the
/// station "Bern"), which only counts when typed (nearly) in full. On an
/// alternative-name forward entry the `MINOR` bit says the same.
pub(crate) const KEYWORD: u32 = 1 << 30;
pub(crate) const POST_MASK: u32 = !(SOLE | KEYWORD);
/// Typed length from which a prefix may match a category keyword.
pub(crate) const KEYWORD_MIN_PREFIX: usize = 5;
pub(crate) const NONE: u32 = u32::MAX;
pub(crate) const LOC_NONE: u16 = u16::MAX;
/// Sentinel `dlat` in `SearchIndex::h_dpos` for houses farther than ±32767e-7° from their street.
pub(crate) const HOUSE_POS_OUTLIER: i16 = i16::MIN;

/// A prefix whose name postings exceed this gets a precomputed top list.
pub(crate) const HEAVY_MIN: usize = 6000;
pub(crate) const HEAVY_TOP: usize = 512;
pub(crate) const HEAVY_MAX_LEN: usize = 16;

/// Strings stored back to back.
#[derive(Default, Clone, Serialize, Deserialize)]
pub(crate) struct Pool {
    pub off: Arr<u32>,
    pub bytes: Arr<u8>,
}

impl Pool {
    pub fn new() -> Pool {
        Pool { off: vec![0].into(), bytes: Vec::new().into() }
    }
    pub fn push(&mut self, s: &[u8]) {
        if self.off.is_empty() {
            self.off.push(0);
        }
        self.bytes.extend_from_slice(s);
        self.off.push(u32::try_from(self.bytes.len()).expect("search string pool exceeds 4 GiB, split the extract"));
    }
    #[inline]
    pub fn len(&self) -> usize {
        self.off.len().saturating_sub(1)
    }
    #[inline]
    pub fn get(&self, i: usize) -> &[u8] {
        &self.bytes[self.off[i] as usize..self.off[i + 1] as usize]
    }
    #[inline]
    pub fn str(&self, i: usize) -> &str {
        std::str::from_utf8(self.get(i)).unwrap_or("")
    }
    fn heap(&self) -> usize {
        self.off.len() * 4 + self.bytes.len()
    }
}

/// Uniform grid over fixed-point coordinates; `items` of a cell keep build order.
#[derive(Default, Clone, Serialize, Deserialize)]
pub(crate) struct Grid {
    pub lat0: i32,
    pub lon0: i32,
    pub dlat: i32,
    pub dlon: i32,
    // Each row has a sorted slice of occupied x coordinates. No empty-cell offsets.
    rows: Arr<u32>,
    cols: Arr<i32>,
    off: Arr<u32>,
    pub items: Arr<u32>,
}

impl Grid {
    pub fn build(pts: &[(LatLon, u32)], dlat: i32, dlon: i32, bounds: Option<BBox>) -> Grid {
        let valid = |p: &LatLon| !p.is_none() && bounds.is_none_or(|b| b.contains(p));
        let mut bb = BBox::empty();
        for (p, _) in pts.iter().filter(|(p, _)| valid(p)) {
            bb.extend(p);
        }
        if bb.min.lat > bb.max.lat {
            return Grid::default();
        }
        let mut g = Grid { lat0: bb.min.lat, lon0: bb.min.lon, dlat, dlon, ..Grid::default() };
        let mut cells: Vec<_> = pts.iter().filter(|(p, _)| valid(p)).map(|&(p, id)| { let (x, y) = g.xy(p); (y, x, id) }).collect();
        // Both callers supply ids in ascending order, so ties preserve prominence.
        cells.sort_unstable();
        let mut prev = None;
        for (y, x, id) in cells {
            if prev != Some((y, x)) {
                while g.rows.len() <= y as usize { g.rows.push(g.cols.len() as u32); }
                g.cols.push(x);
                g.off.push(g.items.len() as u32);
                prev = Some((y, x));
            }
            g.items.push(id);
        }
        g.rows.push(g.cols.len() as u32);
        g.off.push(g.items.len() as u32);
        g
    }

    /// Cell coordinates of `p`; may lie outside the grid.
    #[inline]
    pub fn xy(&self, p: LatLon) -> (i32, i32) {
        if self.dlat == 0 {
            return (-1, -1);
        }
        ((p.lon as i64 - self.lon0 as i64).div_euclid(self.dlon as i64) as i32, (p.lat as i64 - self.lat0 as i64).div_euclid(self.dlat as i64) as i32)
    }

    #[inline]
    pub fn cell(&self, x: i32, y: i32) -> &[u32] {
        if x < 0 || y < 0 || y as usize + 1 >= self.rows.len() { return &[]; }
        let (a, b) = (self.rows[y as usize] as usize, self.rows[y as usize + 1] as usize);
        let Ok(i) = self.cols[a..b].binary_search(&x) else { return &[]; };
        &self.items[self.off[a + i] as usize..self.off[a + i + 1] as usize]
    }

    fn heap(&self) -> usize {
        (self.rows.len() + self.cols.len() + self.off.len() + self.items.len()) * 4
    }
}

/// The geocoder. Build once with [`build`], store with
/// `kante_core::io::save(path, SEARCH_SCHEMA, &index)`.
#[derive(Default, Serialize, Deserialize)]
pub struct SearchIndex {
    country: Option<Country>,
    bounds: Option<BBox>,
    // Only a station cache refers to its sibling places file. Standalone indexes
    // (including search-cli) remain self-contained.
    split: bool,
    #[serde(skip)] parts: Vec<SearchIndex>,
    // (document, forward token mask) of each complete station alias.
    #[serde(skip)] forms: Arr<u64>,
    #[serde(skip)] address_base: u64,
    // Derived during the map pass. The station pass reads just these small
    // lists to recognise multi-word towns and avoid duplicate cable stations.
    city_keys: kante_core::flat::Strs,
    cable: Arr<u32>,
    hidden: Vec<Arr<u32>>,
    #[serde(skip)] suppressed: Arr<u32>,
    /// `Timetable::feed_version` and station count the station part was built from.
    pub(crate) feed_version: String,
    pub(crate) n_stations: u32,
    /// The official inputs it was built with: "register", "localities", "names" (`Official::sources`); "liechtenstein"
    /// when it read Liechtenstein's extract; and
    /// "pictures" when Wikidata's cache had every item its places could take a picture from ([`build_with`]).
    pub(crate) sources: Vec<String>,

    // ---- documents, ordered by descending prominence ----
    pub(crate) kind: Arr<u8>,
    /// Prominence × 2 (0..=255).
    pub(crate) stat: Arr<u8>,
    /// Station: country in the high byte, number of town tokens in the low byte ("Bern, " = 1).
    /// Place: category id | class << 12. Street: 1 if it spans several postcodes.
    pub(crate) cat: Arr<u16>,
    pub(crate) lat: Arr<i32>,
    pub(crate) lon: Arr<i32>,
    pub(crate) loc: Arr<u16>,
    /// Station: `StationIdx`. Place: index into `poi_code`. Street: street number.
    pub(crate) ext: Arr<u32>,
    /// Display name, for places optionally followed by 0x1f and a street address.
    pub(crate) strs: Pool,
    pub(crate) cats: Vec<String>,
    /// Localities: "postcode\x1fcity".
    pub(crate) locs: Pool,

    // ---- tokens ----
    pub(crate) vocab: Pool,
    /// Token ids sorted by reversed spelling (typo lookups by word ending).
    pub(crate) vocab_rev: Arr<u32>,
    pub(crate) npost_off: Arr<u32>,
    pub(crate) npost: Arr<u32>,
    pub(crate) lpost_off: Arr<u32>,
    pub(crate) lpost: Arr<u32>,
    pub(crate) fwd_off: Arr<u32>,
    pub(crate) fwd: Arr<u32>,
    pub(crate) heavy_keys: Pool,
    pub(crate) heavy_off: Arr<u32>,
    pub(crate) heavy: Arr<u32>,

    // ---- stations ----
    pub(crate) st_ids: kante_core::flat::Strs,
    pub(crate) st_doc: Arr<u32>,
    pub(crate) st_sorted: Arr<u32>,

    // ---- places ----
    pub(crate) poi_code: Arr<u64>,
    pub(crate) poi_doc: Arr<u32>,
    /// Deduplicated encoded [`PoiInfo`] strings (id 0 is empty), indexed by `poi_info_id`.
    pub(crate) poi_info: Pool,
    /// Per place, in `poi_code` order: index into `poi_info`.
    pub(crate) poi_info_id: Arr<u32>,
    /// Interned brand logo URLs referenced by `poi_info` and `more.u_info`.
    pub(crate) poi_logos: Pool,

    // ---- streets and houses ----
    pub(crate) street_doc: Arr<u32>,
    /// Houses of street `s` are `house_off[s]..house_off[s+1]`, sorted by number.
    pub(crate) house_off: Arr<u32>,
    /// House position delta `[dlat, dlon]` from its street's document position (`HOUSE_POS_OUTLIER` -> `h_ov_*`).
    pub(crate) h_dpos: Arr<[i16; 2]>,
    pub(crate) h_ov_idx: Arr<u32>,
    pub(crate) h_ov_pos: Arr<LatLon>,
    pub(crate) h_hn: Arr<u32>,
    pub(crate) h_loc: Arr<u16>,
    /// House-number pool sorted by (leading integer, key): ids compare like numbers.
    pub(crate) hn_int: Arr<u32>,
    pub(crate) hn_raw: Pool,
    pub(crate) hn_key: Pool,

    // ---- space ----
    /// 150 m cells over houses (item < number of houses) and street sample points.
    pub(crate) fine: Grid,
    pub(crate) sp_lat: Arr<i32>,
    pub(crate) sp_lon: Arr<i32>,
    pub(crate) sp_street: Arr<u32>,
    /// 500 m cells over documents, each cell in prominence order.
    pub(crate) dgrid: Grid,

    /// What `tags.rs` adds: [`save`] writes it after the rest.
    #[serde(skip)]
    pub(crate) more: tags::More,
}

/// Write `ix` to `path` ([`SEARCH_SCHEMA`]).
pub fn save(path: &Path, ix: &SearchIndex) -> anyhow::Result<()> {
    let other: Vec<_> = ix.parts.iter().filter(|p| p.split).map(|p| (p, &p.forms)).collect();
    kante_core::io::save(path, SEARCH_SCHEMA, &(ix, &ix.more, &ix.forms, other))
}

/// Read an index [`save`] wrote.
pub fn load(path: &Path) -> anyhow::Result<SearchIndex> {
    type Stored = (SearchIndex, tags::More, Arr<u64>, Vec<(SearchIndex, Arr<u64>)>);
    let (mut ix, more, forms, other): Stored = kante_core::io::load(path, SEARCH_SCHEMA)?;
    (ix.forms, ix.more) = (forms, more);
    if ix.split {
        ix.attach_places(path)?;
        ix.parts.extend(other.into_iter().map(|(mut part, forms)| { part.forms = forms; part }));
    }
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
    /// Bytes held on the heap by the index.
    pub heap_bytes: usize,
}

/// Build the index from the OSM extracts `pbfs` (none gives a stations-only index); `bbox` limits
/// the OSM part to an area (stations are always national).
pub fn build(tt: &Timetable, pbfs: &[PathBuf], bbox: Option<BBox>) -> anyhow::Result<SearchIndex> {
    build_logged(tt, pbfs, bbox, &mut |_| {})
}

/// [`build`] with progress lines handed to `log`.
pub fn build_logged(tt: &Timetable, pbfs: &[PathBuf], bbox: Option<BBox>, log: &mut dyn FnMut(String)) -> anyhow::Result<SearchIndex> {
    build_with(tt, pbfs, bbox, &Official::default(), None, log)
}

/// [`build_logged`] with the official data (`official.rs`: the address register's addresses, the directory's
/// postcodes and localities, swissNAMES3D's names) and the photos and logos of Wikidata's cache at `pictures`
/// (`raw/wikidata/pictures.tsv`, `pictures.rs`). Without the cache, or one that cannot be read, the places have no
/// pictures from Wikidata.
pub fn build_with(
    tt: &Timetable,
    pbfs: &[PathBuf],
    bbox: Option<BBox>,
    off: &Official,
    pictures: Option<&Path>,
    log: &mut dyn FnMut(String),
) -> anyhow::Result<SearchIndex> {
    let raw = osm::read_parts(pbfs, bbox, 1, |_| 0, off.policy().unnamed_services, log)?.pop().unwrap();
    Ok(build_from_map(tt, raw, pbfs, off, pictures, log))
}

/// Finish one partition of a map already read by [`read_parts`]. Pictures
/// and official inputs apply in the same order regardless of map size.
pub fn build_from_map(tt: &Timetable, mut raw: RawData, pbfs: &[PathBuf], off: &Official, pictures: Option<&Path>, log: &mut dyn FnMut(String)) -> SearchIndex {
    // every picture the places could have from Wikidata is in (a client need not ask Wikidata: "pictures")
    let mut complete = false;
    if let Some(path) = pictures {
        match Pictures::read(path) {
            Ok(pics) => {
                let (missing, wanted) = pictures::missing(&raw, &pics);
                complete = missing == 0;
                let (photos, logos) = pictures::apply(&mut raw, &pics);
                log(format!(
                    "pictures: {photos} photos and {logos} logos from Wikidata ({} items in {}; {} of the {} items wanted not in it{})",
                    pics.len(),
                    path.display(),
                    missing,
                    wanted,
                    if complete { "" } else { ": clients look those up on Wikidata" }
                ));
            }
            Err(e) => log(format!("pictures: none from Wikidata: {e:#}")),
        }
    }
    let mut ix = build_from_raw_with(tt, raw, off, log);
    if complete {
        ix.sources.push("pictures".into());
    }
    // Advertise the additional full extracts actually present alongside
    // the primary map. Border cuts alone do not establish coverage.
    if let Some(region) = off.region {
        for s in region.extracts.iter().filter(|s| s.format == "pbf").skip(1) {
            if pbfs.iter().any(|p| p.ends_with(s.path)) { ix.sources.push(s.id.into()); }
        }
    }
    ix
}

fn region_country(region: &kante_core::region::Region) -> Option<Country> {
    region.countries.first().and_then(|c| country::from_code(c))
}

fn assemble(tt: &Timetable, raw: &RawData, off: &Official, log: &mut dyn FnMut(String)) -> SearchIndex {
    let mut ix = build::assemble(tt, raw, off, &[], None, log);
    tags::attach(&mut ix, raw, log);
    ix
}

/// Build from already extracted OSM items (tests, other importers).
pub fn build_from_raw(tt: &Timetable, raw: &RawData) -> SearchIndex {
    assemble(tt, raw, &Official::default(), &mut |_| {})
}

/// [`build_from_raw`] with the official data.
pub fn build_from_raw_with(tt: &Timetable, mut raw: RawData, off: &Official, log: &mut dyn FnMut(String)) -> SearchIndex {
    official::postcodes(&mut raw, off);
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

/// The Wikidata items whose pictures an index of these extracts would show (`pictures.rs`): what
/// `kante/scripts/wikidata.py` fetches. Sorted, each once.
pub fn wikidata_wanted(pbfs: &[PathBuf], log: &mut dyn FnMut(String)) -> anyhow::Result<Vec<String>> {
    Ok(pictures::wanted(&osm::read_pbf(pbfs, None, log)?))
}

impl SearchIndex {
    pub fn stats(&self) -> Stats {
        let v4 = |v: &[u32]| v.len() * 4;
        let i4 = |v: &[i32]| v.len() * 4;
        let heap = self.kind.len()
            + self.stat.len()
            + self.cat.len() * 2
            + i4(&self.lat)
            + i4(&self.lon)
            + self.loc.len() * 2
            + v4(&self.ext)
            + self.strs.heap()
            + self.locs.heap()
            + self.vocab.heap()
            + v4(&self.vocab_rev)
            + v4(&self.npost_off)
            + v4(&self.npost)
            + v4(&self.lpost_off)
            + v4(&self.lpost)
            + v4(&self.fwd_off)
            + v4(&self.fwd)
            + self.heavy_keys.heap()
            + v4(&self.heavy_off)
            + v4(&self.heavy)
            + self.st_ids.heap_bytes()
            + v4(&self.st_doc)
            + v4(&self.st_sorted)
            + self.poi_code.len() * 8
            + v4(&self.poi_doc)
            + self.poi_info.heap()
            + v4(&self.poi_info_id)
            + self.poi_logos.heap()
            + v4(&self.street_doc)
            + v4(&self.house_off)
            + self.h_dpos.len() * 4
            + v4(&self.h_ov_idx)
            + self.h_ov_pos.len() * 8
            + v4(&self.h_hn)
            + self.h_loc.len() * 2
            + v4(&self.hn_int)
            + self.hn_raw.heap()
            + self.hn_key.heap()
            + self.fine.heap()
            + i4(&self.sp_lat)
            + i4(&self.sp_lon)
            + v4(&self.sp_street)
            + self.dgrid.heap()
            + self.more.heap() + self.city_keys.heap_bytes() + v4(&self.cable)
            + self.forms.len() * 8;
        let mut total = Stats {
            stations: self.kind.iter().filter(|&&k| k == KIND_STATION).count(),
            places: self.poi_code.len(),
            streets: self.street_doc.len(),
            houses: self.h_dpos.len(),
            tokens: self.vocab.len(),
            localities: self.locs.len(),
            street_points: self.sp_lat.len(),
            heavy_prefixes: self.heavy_keys.len(),
            heap_bytes: heap,
        };
        for part in &self.parts {
            let st = part.stats();
            total.stations += st.stations;
            total.places += st.places;
            total.streets += st.streets;
            total.houses += st.houses;
            total.tokens += st.tokens;
            total.localities += st.localities;
            total.street_points += st.street_points;
            total.heavy_prefixes += st.heavy_prefixes;
            total.heap_bytes += st.heap_bytes;
        }
        total
    }

    /// Feed version of the timetable the station entries (and `Hit::station`
    /// indices) belong to; compare before pairing a cached index with a timetable.
    pub fn feed_version(&self) -> &str {
        &self.feed_version
    }

    /// The official inputs it was built with: "register" (every address of the building address register),
    /// "localities" (the directory of localities and postcodes), "names" (swissNAMES3D); and "pictures": Wikidata's
    /// cache (`raw/wikidata/pictures.tsv`) held every item whose photo or logo its places could show, so what they
    /// have not is not on Wikidata either.
    pub fn sources(&self) -> &[String] {
        &self.sources
    }

    /// Regional coverage for GetMeta. Only advertise a loaded places index.
    pub fn covers(&self, region: &str) -> bool { self.region_indexes(region).any(|ix| !ix.street_doc.is_empty() || !ix.poi_code.is_empty()) }
    /// Only regions with a register get the corresponding address feature.
    pub fn has_register(&self, region: &str) -> bool { self.region_indexes(region).any(|ix| ix.sources.iter().any(|s| s == "register")) }
    /// The parts of places of `region` (`kante_core::region`): those whose country is one of its countries. A part
    /// without a country (a standalone index, `search-cli`'s) is of no region.
    fn region_indexes<'a>(&'a self, region: &'a str) -> impl Iterator<Item = &'a Self> {
        self.indexes().filter(move |ix| !ix.split && ix.country.and_then(|c| kante_core::region::of_country(c.code())).is_some_and(|r| r.id == region))
    }

    /// Number of timetable stations the index was built from.
    pub fn station_count(&self) -> u32 {
        self.n_stations
    }

    /// Number of searchable documents (stations + places + streets).
    pub fn doc_count(&self) -> usize {
        self.indexes().map(|ix| ix.kind.len()).sum()
    }

    /// Display name of document `i` (for benchmarks and debugging).
    pub fn doc_name(&self, mut i: usize) -> &str {
        for ix in self.indexes() {
            if i < ix.kind.len() { return ix.strs.str(i).split('\x1f').next().unwrap_or(""); }
            i -= ix.kind.len();
        }
        ""
    }

    #[inline]
    pub(crate) fn house_pos_on(&self, h: usize, base: LatLon) -> LatLon {
        let [dlat, dlon] = self.h_dpos[h];
        if dlat != HOUSE_POS_OUTLIER {
            LatLon { lat: base.lat + dlat as i32, lon: base.lon + dlon as i32 }
        } else {
            let i = self.h_ov_idx.binary_search(&(h as u32)).expect("house outlier missing");
            self.h_ov_pos[i]
        }
    }

    #[inline]
    pub(crate) fn house_pos(&self, h: usize) -> LatLon {
        let [dlat, dlon] = self.h_dpos[h];
        if dlat == HOUSE_POS_OUTLIER {
            let i = self.h_ov_idx.binary_search(&(h as u32)).expect("house outlier missing");
            return self.h_ov_pos[i];
        }
        let street = self.house_off.partition_point(|&o| o <= h as u32) - 1;
        let d = self.street_doc[street] as usize;
        LatLon { lat: self.lat[d] + dlat as i32, lon: self.lon[d] + dlon as i32 }
    }

    #[inline]
    pub(crate) fn poi_info_at(&self, rank: usize) -> Option<PoiInfo> {
        let id = *self.poi_info_id.get(rank)? as usize;
        (id != 0).then(|| PoiInfo::decode_with_logos(self.poi_info.str(id), Some(&self.poi_logos))).flatten()
    }
}
