//! Official Swiss data the index is built from besides OpenStreetMap, all from swisstopo and all optional:
//!
//! - the **building address register** (read by `kante_link::register` and handed in row by row,
//!   [`Official::add_address`]): every address with its postcode, postal locality, municipality and canton;
//! - the **directory of localities and postcodes** (Amtliches Ortschaftenverzeichnis, [`Official::read_localities`]):
//!   every postcode with its locality, municipality and canton, and a point in it;
//! - **swissNAMES3D**, the names of the national map ([`Official::read_names`]): peaks, passes, lakes, glaciers,
//!   valleys, rivers, hamlets, quarters, areas, and the stations of cable cars and chair lifts. Only the kinds in
//!   [`NAME_KINDS`] are read: the field names (a quarter of a million meadows and woods) and what the index has from
//!   elsewhere (bus, train and boat stops, motorway exits) are not.
//!
//! The places of the last two join OpenStreetMap's places ([`add_places`]) unless OpenStreetMap has the same name
//! close by: they add what it lacks and never a second entry for what it has.

use crate::cats::{CLASS_NATURE, CLASS_PLACE_MINOR, CLASS_POI};
use crate::osm::RawData;
use crate::text;
use anyhow::{bail, Context, Result};
use kante_core::swiss::{lv95_to_wgs84, split_csv, LV95_E, LV95_N};
use kante_core::region::{Region, SearchPolicy};
use kante_core::{BBox, LatLon};
use rustc_hash::{FxHashMap, FxHasher};
use serde::{Deserialize, Serialize};
use std::hash::{Hash, Hasher};
use std::io::{BufReader, Read};
use std::path::Path;

/// The official inputs, as read. Strings are interned (id 0 is "").
pub struct Official {
    pub(crate) region: Option<&'static Region>,
    pub(crate) bounds: Option<BBox>,
    pub(crate) state: u32,
    pub(crate) strs: Vec<Box<str>>,
    ids: FxHashMap<Box<str>, u32>,
    pub(crate) addrs: Vec<OffAddr>,
    pub(crate) localities: Vec<OffLocality>,
    pub(crate) names: Vec<OffName>,
    /// What loaded: "register", "localities", "names" (the index keeps it: `SearchIndex::sources`).
    pub(crate) sources: Vec<&'static str>,
}

impl Default for Official {
    fn default() -> Official {
        let mut o = Official { region: None, bounds: None, state: 0, strs: Vec::new(), ids: FxHashMap::default(), addrs: Vec::new(), localities: Vec::new(), names: Vec::new(), sources: Vec::new() };
        o.put("");
        o
    }
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
pub(crate) struct OffAddr {
    pub street: u32,
    pub hn: u32,
    pub pc: u32,
    /// The postal locality ("Bern", "Bodio TI").
    pub loc: u32,
    /// The municipality and the canton code ("BE").
    pub com: u32,
    pub canton: u32,
    pub pos: LatLon,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
pub(crate) struct OffLocality {
    pub name: u32,
    pub pc: u32,
    /// The digits after the postcode that tell localities of one postcode apart ("00", "02").
    pub extra: u32,
    pub com: u32,
    pub canton: u32,
    pub pos: LatLon,
    /// Share of the postcode's addresses in this municipality, in percent.
    pub share: f32,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
pub(crate) struct OffName {
    pub name: u32,
    /// Its other names (languages), space separated.
    pub alt: u32,
    /// Index into [`NAME_KINDS`].
    pub kind: u8,
    /// Settlements: swissNAMES3D's population class, 0 (none known) … 8 (over 100 000).
    pub pop: u8,
    pub pos: LatLon,
    /// Stable across builds: from swissNAMES3D's object id.
    pub uuid: u64,
}

/// A kind of swissNAMES3D name the index takes.
pub(crate) struct NameKind {
    /// swissNAMES3D's `OBJEKTART`.
    pub objektart: &'static str,
    /// The file it is read from: P(oint), L(ine) or A(rea).
    pub file: u8,
    /// The category it is listed as (one of `cats.rs`'s labels where there is one).
    pub label: &'static str,
    pub class: u8,
    /// Prominence: below OpenStreetMap's places of the kind, so that these fill in and never lead.
    pub score: f32,
    /// A place of OpenStreetMap's with the same name within this many metres is the same thing.
    pub same_m: f32,
}

const fn k(objektart: &'static str, file: u8, label: &'static str, class: u8, score: f32, same_m: f32) -> NameKind {
    NameKind { objektart, file, label, class, score, same_m }
}

/// The kinds of names read, and how they are listed. Points (P), lines (L), areas (A).
pub(crate) const NAME_KINDS: &[NameKind] = &[
    k("Ort", b'P', "Hamlet", CLASS_PLACE_MINOR, 24.0, 3000.0),
    k("Ortsteil", b'P', "Hamlet", CLASS_PLACE_MINOR, 22.0, 2000.0),
    k("Quartier", b'P', "Quarter", CLASS_PLACE_MINOR, 24.0, 2000.0),
    k("Quartierteil", b'P', "Neighbourhood", CLASS_PLACE_MINOR, 20.0, 1500.0),
    k("Lokalname swisstopo", b'P', "Locality", CLASS_PLACE_MINOR, 14.0, 1500.0),
    k("Hauptgipfel", b'P', "Peak", CLASS_NATURE, 28.0, 1500.0),
    k("Alpiner Gipfel", b'P', "Peak", CLASS_NATURE, 24.0, 1500.0),
    k("Gipfel", b'P', "Peak", CLASS_NATURE, 20.0, 1500.0),
    k("Haupthuegel", b'P', "Peak", CLASS_NATURE, 20.0, 1500.0),
    k("Huegel", b'P', "Peak", CLASS_NATURE, 16.0, 1500.0),
    k("Felskopf", b'P', "Peak", CLASS_NATURE, 14.0, 1000.0),
    k("Pass", b'P', "Mountain pass", CLASS_NATURE, 22.0, 1500.0),
    k("Strassenpass", b'P', "Mountain pass", CLASS_NATURE, 28.0, 2000.0),
    k("Grotte, Hoehle", b'P', "Cave", CLASS_NATURE, 18.0, 1000.0),
    k("Wasserfall", b'P', "Waterfall", CLASS_NATURE, 20.0, 1000.0),
    k("Aussichtspunkt", b'P', "Viewpoint", CLASS_POI, 18.0, 1000.0),
    k("Erratischer Block", b'P', "Boulder", CLASS_NATURE, 12.0, 500.0),
    k("Denkmal", b'P', "Monument", CLASS_POI, 16.0, 500.0),
    k("Kapelle", b'P', "Church", CLASS_POI, 14.0, 500.0),
    k("Sakrales Gebaeude", b'P', "Church", CLASS_POI, 16.0, 500.0),
    k("Turm", b'P', "Tower", CLASS_POI, 16.0, 500.0),
    k("Gebaeude", b'P', "Building", CLASS_POI, 14.0, 500.0),
    k("See", b'A', "Lake", CLASS_NATURE, 28.0, 5000.0),
    k("Seeteil", b'A', "Bay", CLASS_NATURE, 16.0, 3000.0),
    k("Seeinsel", b'A', "Island", CLASS_NATURE, 18.0, 2000.0),
    k("Gletscher", b'A', "Glacier", CLASS_NATURE, 24.0, 5000.0),
    k("Haupttal", b'A', "Valley", CLASS_NATURE, 26.0, 10000.0),
    k("Tal", b'A', "Valley", CLASS_NATURE, 16.0, 5000.0),
    k("Grat", b'A', "Ridge", CLASS_NATURE, 12.0, 3000.0),
    k("Huegelzug", b'A', "Ridge", CLASS_NATURE, 14.0, 3000.0),
    k("Massiv", b'A', "Massif", CLASS_NATURE, 22.0, 10000.0),
    k("Gebiet", b'A', "Area", CLASS_NATURE, 14.0, 5000.0),
    k("Landschaftsname", b'A', "Region", CLASS_NATURE, 24.0, 20000.0),
    k("Grossregion", b'A', "Region", CLASS_NATURE, 26.0, 30000.0),
    k("Schul- und Hochschulareal", b'A', "School", CLASS_POI, 14.0, 500.0),
    k("Historisches Areal", b'A', "Historic site", CLASS_POI, 18.0, 1000.0),
    k("Klosterareal", b'A', "Monastery", CLASS_POI, 18.0, 1000.0),
    k("Oeffentliches Parkareal", b'A', "Park", CLASS_POI, 14.0, 1000.0),
    k("Friedhof", b'A', "Cemetery", CLASS_POI, 12.0, 1000.0),
    k("Schwimmbadareal", b'A', "Swimming pool", CLASS_POI, 14.0, 1000.0),
    k("Campingplatzareal", b'A', "Campsite", CLASS_POI, 14.0, 1000.0),
    k("Spitalareal", b'A', "Hospital", CLASS_POI, 18.0, 1000.0),
    k("Golfplatzareal", b'A', "Golf course", CLASS_POI, 14.0, 1500.0),
    k("Zooareal", b'A', "Zoo", CLASS_POI, 18.0, 1500.0),
    k("Freizeitanlagenareal", b'A', "Sports centre", CLASS_POI, 12.0, 1000.0),
    k("Sportplatzareal", b'A', "Sports pitch", CLASS_POI, 12.0, 1000.0),
    k("Messeareal", b'A', "Exhibition centre", CLASS_POI, 16.0, 1000.0),
    k("Flughafenareal", b'A', "Airport", CLASS_POI, 24.0, 3000.0),
    k("Flugplatzareal", b'A', "Airport", CLASS_POI, 16.0, 3000.0),
    k("Staumauer", b'A', "Dam", CLASS_POI, 18.0, 1500.0),
    k("Staudamm", b'A', "Dam", CLASS_POI, 16.0, 1500.0),
    k("Fliessgewaesser", b'L', "River", CLASS_NATURE, 20.0, 20000.0),
    k("Rodelbahn", b'L', "Toboggan run", CLASS_POI, 12.0, 1000.0),
    k("Skisprungschanze", b'L', "Ski jump", CLASS_POI, 12.0, 1000.0),
    // the stations of cable cars, chair lifts and funiculars: those the timetable does not have (a seasonal one, one
    // with no timetable: "Mörlialp (Talstation)"), as swisstopo's search had them ([`add_places`])
    k(CABLEWAY_STATION, b'P', "Cable car station", CLASS_POI, 18.0, 300.0),
];

/// swissNAMES3D's stations of cable cars and other railways ("Uebrige Bahnen"): left out where the timetable has a
/// stop within [`STOP_SAME_M`].
const CABLEWAY_STATION: &str = "Uebrige Bahnen";
pub(crate) const STOP_SAME_M: f32 = 150.0;

/// The cantons: code and names in the national languages, as people type them after a place ("Wil SG", "Brienz BE",
/// "Riehen Basel-Stadt").
pub(crate) const CANTONS: &[(&str, &str)] = &[
    ("AG", "Aargau Argovie Argovia"),
    ("AI", "Appenzell Innerrhoden"),
    ("AR", "Appenzell Ausserrhoden"),
    ("BE", "Bern Berne Berna"),
    ("BL", "Basel-Landschaft Baselland Bâle-Campagne"),
    ("BS", "Basel-Stadt Bâle-Ville"),
    ("FR", "Freiburg Fribourg Friburgo"),
    ("GE", "Genf Genève Ginevra"),
    ("GL", "Glarus Glaris Glarona"),
    ("GR", "Graubünden Grisons Grigioni Grischun"),
    ("JU", "Jura"),
    ("LU", "Luzern Lucerne Lucerna"),
    ("NE", "Neuenburg Neuchâtel"),
    ("NW", "Nidwalden Nidwald"),
    ("OW", "Obwalden Obwald"),
    ("SG", "St. Gallen Saint-Gall San Gallo"),
    ("SH", "Schaffhausen Schaffhouse Sciaffusa"),
    ("SO", "Solothurn Soleure Soletta"),
    ("SZ", "Schwyz Schwytz Svitto"),
    ("TG", "Thurgau Thurgovie Turgovia"),
    ("TI", "Tessin Ticino"),
    ("UR", "Uri"),
    ("VD", "Waadt Vaud"),
    ("VS", "Wallis Valais Vallese"),
    ("ZG", "Zug Zoug Zugo"),
    ("ZH", "Zürich Zurich Zurigo"),
    // ISO 3166-2. Keep the country prefix in the key (BE, NW and SH are also cantons).
    ("DE-BW", "BW Baden-Württemberg"),
    ("DE-BY", "BY Bayern Bavaria"),
    ("DE-BE", "BE Berlin"),
    ("DE-BB", "BB Brandenburg"),
    ("DE-HB", "HB Bremen"),
    ("DE-HH", "HH Hamburg"),
    ("DE-HE", "HE Hessen Hesse"),
    ("DE-MV", "MV Mecklenburg-Vorpommern"),
    ("DE-NI", "NI Niedersachsen"),
    ("DE-NW", "NW NRW Nordrhein-Westfalen"),
    ("DE-RP", "RP Rheinland-Pfalz"),
    ("DE-SL", "SL Saarland"),
    ("DE-SN", "SN Sachsen Saxony"),
    ("DE-ST", "ST Sachsen-Anhalt"),
    ("DE-SH", "SH Schleswig-Holstein"),
    ("DE-TH", "TH Thüringen Thuringia"),
    ("AT-1", "Burgenland"),
    ("AT-2", "Kärnten Carinthia"),
    ("AT-3", "NÖ Niederösterreich"),
    ("AT-4", "OÖ Oberösterreich"),
    ("AT-5", "Salzburg"),
    ("AT-6", "Stmk Steiermark Styria"),
    ("AT-7", "Tirol Tyrol"),
    ("AT-8", "Vbg Vorarlberg"),
    ("AT-9", "Wien Vienna"),
];

/// The names of a canton by its code ("" for one that is not).
pub(crate) fn canton_names(code: &str) -> &'static str {
    CANTONS.iter().find(|c| c.0.eq_ignore_ascii_case(code)).map_or("", |c| c.1)
}

/// Fewer rows than these and the file is not what it should be (cut short, an error page).
pub const MIN_LOCALITIES: usize = 3_000;
pub const MIN_NAMES: usize = 50_000;

/// What the codes of places not from OpenStreetMap start with (above every OSM id × 4): `poi:<code>` ids; the
/// lowest two bits are 3, which no OSM element type has.
const NS_NAMES: u64 = 1 << 58;
const NS_POSTCODE: u64 = 2 << 58;
const NS_LOCALITY: u64 = 3 << 58;

fn official_code(ns: u64, payload: u64) -> u64 {
    ((ns | (payload & ((1 << 58) - 1))) << 2) | 3
}

fn hash64(s: &str) -> u64 {
    let mut h = FxHasher::default();
    s.hash(&mut h);
    h.finish()
}

impl Official {
    const SPILL_SCHEMA: &str = "search-off-v1";

    /// Spill this partition's official inputs to a temporary file (without its string-interning hash map).
    pub fn save_spill(&self, path: &Path) -> Result<()> {
        kante_core::io::save(path, Self::SPILL_SCHEMA, &(self.bounds, self.state, &self.strs, &self.addrs, &self.localities, &self.names, &self.sources))
    }

    /// Read back an [`Official`] partition spilled by [`Self::save_spill`].
    pub fn load_spill(path: &Path, region: &'static Region) -> Result<Self> {
        type Stored = (Option<BBox>, u32, Vec<Box<str>>, Vec<OffAddr>, Vec<OffLocality>, Vec<OffName>, Vec<String>);
        let (bounds, state, strs, addrs, localities, names, src_names): Stored = kante_core::io::load(path, Self::SPILL_SCHEMA)?;
        let sources = src_names
            .iter()
            .filter_map(|s| match s.as_str() {
                "register" => Some("register"),
                "localities" => Some("localities"),
                "names" => Some("names"),
                _ => None,
            })
            .collect();
        Ok(Official { region: Some(region), bounds, state, strs, ids: FxHashMap::default(), addrs, localities, names, sources })
    }

    /// Use the same source conventions for a regional map and its registers.
    pub fn for_region(region: &'static Region, bounds: BBox) -> Self { Self { region: Some(region), bounds: Some(bounds), ..Self::default() } }
    pub(crate) fn policy(&self) -> &SearchPolicy { self.region.map_or(&SearchPolicy::DEFAULT, |r| &r.search_policy) }
    /// Fallback ISO 3166-2 code where the register has no more specific evidence.
    pub fn set_state(&mut self, state: &str) { self.state = self.put(state); }

    fn put(&mut self, s: &str) -> u32 {
        let s = s.trim();
        if let Some(&i) = self.ids.get(s) {
            return i;
        }
        let i = self.strs.len() as u32;
        let b: Box<str> = s.chars().take(160).map(|c| if c.is_control() { ' ' } else { c }).collect::<String>().into();
        self.ids.insert(s.into(), i);
        self.strs.push(b);
        i
    }

    #[inline]
    pub(crate) fn s(&self, i: u32) -> &str {
        &self.strs[i as usize]
    }

    /// One address of the building address register.
    #[allow(clippy::too_many_arguments)]
    pub fn add_address(&mut self, street: &str, number: &str, postcode: &str, locality: &str, municipality: &str, canton: &str, pos: LatLon) {
        if street.trim().is_empty() || number.trim().is_empty() || pos.is_none() {
            return;
        }
        // zHV and HK-DE sometimes append an administrative title to a
        // German municipality, e.g. "Kiel, Landeshauptstadt".
        let (locality, municipality) = if self.policy().municipal_titles {
            (locality.split_once(',').map_or(locality, |(t, _)| t), municipality.split_once(',').map_or(municipality, |(t, _)| t))
        } else { (locality, municipality) };
        let a = OffAddr {
            street: self.put(street),
            hn: self.put(number),
            pc: self.put(postcode),
            loc: self.put(locality),
            com: self.put(municipality),
            canton: self.put(canton),
            pos,
        };
        self.addrs.push(a);
    }

    /// Keep directory points and names in their owning map partition.
    pub fn retain_places(&mut self, owns: impl Fn(LatLon) -> bool) {
        self.localities.retain(|l| owns(l.pos));
        self.names.retain(|n| owns(n.pos));
    }

    /// Say that the register was read whole (its addresses count: the "search-register" feature).
    pub fn register_loaded(&mut self) {
        if !self.sources.contains(&"register") {
            self.sources.push("register");
        }
    }

    /// What loaded: "register", "localities", "names".
    pub fn sources(&self) -> &[&'static str] {
        &self.sources
    }

    pub fn address_count(&self) -> usize {
        self.addrs.len()
    }

    /// The directory of localities and postcodes (`ortschaftenverzeichnis_plz_4326.csv.zip` or `…_2056.csv.zip`).
    /// Returns its number of rows; fails for a file with fewer than [`MIN_LOCALITIES`].
    pub fn read_localities(&mut self, zip_path: &Path) -> Result<usize> {
        let csv = read_zip_csvs(zip_path, |n| n.to_ascii_lowercase().ends_with(".csv"))?;
        let Some((_, body)) = csv.first() else { bail!("{}: no .csv in it", zip_path.display()) };
        let mut lines = body.lines();
        let head: Vec<&str> = lines.next().unwrap_or("").trim_start_matches('\u{feff}').split(';').collect();
        let col = |c: &str| head.iter().position(|x| x.trim() == c).with_context(|| format!("{}: no column {c}", zip_path.display()));
        let (name, pc, extra, com, canton, share, e, n) =
            (col("Ortschaftsname")?, col("PLZ4")?, col("Zusatzziffer")?, col("Gemeindename")?, col("Kantonskürzel")?, col("Adressenanteil")?, col("E")?, col("N")?);
        let mut r = Vec::new();
        let mut rows = Vec::new();
        for line in lines {
            split_csv(line, b';', &mut r);
            if r.len() != head.len() {
                continue;
            }
            let (Ok(x), Ok(y)) = (r[e].trim().parse::<f64>(), r[n].trim().parse::<f64>()) else { continue };
            // the WGS84 file has degrees, the LV95 one metres
            let pos = if x > 1000.0 {
                if !(LV95_E.contains(&x) && LV95_N.contains(&y)) {
                    continue;
                }
                lv95_to_wgs84(x, y)
            } else {
                LatLon::from_deg(y, x)
            };
            let pcs = r[pc].trim();
            if pcs.len() != 4 || !pcs.bytes().all(|b| b.is_ascii_digit()) || r[name].trim().is_empty() {
                continue;
            }
            let share = r[share].trim().trim_end_matches('%').trim().parse::<f32>().unwrap_or(0.0);
            rows.push((r[name].clone(), pcs.to_string(), r[extra].trim().to_string(), r[com].clone(), r[canton].clone(), pos, share));
        }
        if rows.len() < MIN_LOCALITIES {
            bail!("{}: only {} localities; the file looks cut short or broken", zip_path.display(), rows.len());
        }
        for (name, pc, extra, com, canton, pos, share) in &rows {
            let l = OffLocality { name: self.put(name), pc: self.put(pc), extra: self.put(extra), com: self.put(com), canton: self.put(canton), pos: *pos, share: *share };
            self.localities.push(l);
        }
        self.sources.push("localities");
        Ok(rows.len())
    }

    /// swissNAMES3D (`swissnames3d_<year>_2056.csv.zip`: the point, line and area files), the kinds of
    /// [`NAME_KINDS`] within `bbox` if given. Returns the number of names taken; fails for a file with fewer than
    /// [`MIN_NAMES`].
    pub fn read_names(&mut self, zip_path: &Path, bbox: Option<&BBox>) -> Result<usize> {
        let files = read_zip_csvs(zip_path, |n| {
            let n = n.to_ascii_uppercase();
            n.ends_with("_PKT.CSV") || n.ends_with("_LIN.CSV") || n.ends_with("_PLY.CSV")
        })?;
        let kinds: FxHashMap<(&str, u8), u8> = NAME_KINDS.iter().enumerate().map(|(i, k)| ((k.objektart, k.file), i as u8)).collect();
        // an object's names (languages) are rows of one id: the first is its name, the others its other names
        let mut by_uuid: FxHashMap<u64, usize> = FxHashMap::default();
        let mut alts: Vec<Vec<String>> = Vec::new();
        let mut taken = 0usize;
        let mut r = Vec::new();
        for (fname, body) in &files {
            let file = match fname.to_ascii_uppercase() {
                n if n.ends_with("_PKT.CSV") => b'P',
                n if n.ends_with("_LIN.CSV") => b'L',
                _ => b'A',
            };
            let mut lines = body.lines();
            let head: Vec<&str> = lines.next().unwrap_or("").trim_start_matches('\u{feff}').split(';').collect();
            let col = |c: &str| head.iter().position(|x| x.trim() == c).with_context(|| format!("{}: {fname}: no column {c}", zip_path.display()));
            let (uuid, name, art, e, n) = (col("UUID")?, col("NAME")?, col("OBJEKTART")?, col("E")?, col("N")?);
            let pop = head.iter().position(|x| x.trim() == "EINWOHNERKATEGORIE");
            for line in lines {
                split_csv(line, b';', &mut r);
                if r.len() != head.len() {
                    continue;
                }
                let Some(&kind) = kinds.get(&(r[art].as_str(), file)) else { continue };
                let nm = r[name].trim();
                // named buildings include shooting ranges ("Leuzigen 50/25m")
                if nm.is_empty() || (NAME_KINDS[kind as usize].objektart == "Gebaeude" && nm.bytes().any(|b| b.is_ascii_digit())) {
                    continue;
                }
                let (Ok(x), Ok(y)) = (r[e].trim().parse::<f64>(), r[n].trim().parse::<f64>()) else { continue };
                if !(LV95_E.contains(&x) && LV95_N.contains(&y)) {
                    continue;
                }
                let pos = lv95_to_wgs84(x, y);
                if bbox.is_some_and(|b| !b.contains(&pos)) {
                    continue;
                }
                taken += 1;
                let id = hash64(&r[uuid]) ^ (kind as u64);
                if let Some(&i) = by_uuid.get(&id) {
                    if !alts[i].iter().any(|a| a == nm) && self.s(self.names[i].name) != nm {
                        alts[i].push(nm.to_string());
                    }
                    continue;
                }
                let pop = pop.map_or(0, |c| population_class(&r[c]));
                by_uuid.insert(id, self.names.len());
                alts.push(Vec::new());
                let name = self.put(nm);
                self.names.push(OffName { name, alt: 0, kind, pop, pos, uuid: id });
            }
        }
        if taken < MIN_NAMES {
            bail!("{}: only {taken} names of the kinds searched for; the file looks cut short or broken", zip_path.display());
        }
        for (i, a) in alts.iter().enumerate() {
            if !a.is_empty() {
                self.names[i].alt = self.put(&a.join(" "));
            }
        }
        self.sources.push("names");
        Ok(self.names.len())
    }
}

/// swissNAMES3D's population classes ("< 20" … "> 100'000") as 1…8; 0 when it has none.
fn population_class(s: &str) -> u8 {
    match s.trim() {
        "< 20" => 1,
        "20 bis 49" => 2,
        "50 bis 99" => 3,
        "100 bis 999" => 4,
        "1'000 bis 1'999" => 5,
        "2'000 bis 9'999" => 6,
        "10'000 bis 49'999" => 7,
        "50'000 bis 100'000" | "> 100'000" => 8,
        _ => 0,
    }
}

/// The CSV files of a zip whose names pass `want`, read whole (name, text).
fn read_zip_csvs(zip_path: &Path, want: impl Fn(&str) -> bool) -> Result<Vec<(String, String)>> {
    let f = std::fs::File::open(zip_path).with_context(|| format!("open {}", zip_path.display()))?;
    let mut z = zip::ZipArchive::new(f).with_context(|| format!("{} is not a zip file", zip_path.display()))?;
    let mut out = Vec::new();
    for i in 0..z.len() {
        let mut e = z.by_index(i)?;
        let name = e.name().map(|n| n.to_string()).unwrap_or_default();
        if e.is_dir() || !want(&name) {
            continue;
        }
        let mut s = String::with_capacity(e.size() as usize);
        BufReader::new(&mut e).read_to_string(&mut s).with_context(|| format!("{}: {name}", zip_path.display()))?;
        out.push((name, s));
    }
    Ok(out)
}

/// A place name for matching: its canonical tokens, without a trailing canton code ("Wil SG" is OpenStreetMap's
/// "Wil").
pub(crate) fn match_key(name: &str) -> String {
    let mut t = text::tokens(name);
    if t.len() >= 2 && t.last().is_some_and(|w| w.len() == 2 && !canton_names(w).is_empty()) {
        t.pop();
    }
    t.join(" ")
}

/// In the absence of a postcode directory, group complete addresses by postcode and
/// locality. The point is their mean. Keep leading zeroes and country in the id.
pub(crate) fn postcodes(raw: &mut RawData, off: &Official) {
    let Some((region, digits)) = off.region.and_then(|r| r.search_policy.postcode_digits.map(|d| (r, d))) else { return };
    let country = region.countries.first().copied().unwrap_or(region.id).to_ascii_uppercase();
    let mut groups = FxHashMap::default();
    let osm = raw.addrs.iter().map(|a| (raw.s(a.postcode), raw.s(a.city), a.pos));
    let reg = off.addrs.iter().map(|a| (off.s(a.pc), off.s(a.loc), a.pos));
    for (pc, city, p) in reg.chain(osm) {
        if pc.len() != digits || !pc.bytes().all(|c| c.is_ascii_digit()) || city.is_empty() || p.is_none() { continue; }
        let (lat, lon, n) = groups.entry((pc, city)).or_insert((0i64, 0i64, 0i64));
        (*lat, *lon, *n) = (*lat + i64::from(p.lat), *lon + i64::from(p.lon), *n + 1);
    }
    let mut centres: Vec<_> = groups.into_iter().map(|((pc, city), (lat, lon, n))| (pc.to_owned(), city.to_owned(), LatLon { lat: (lat / n) as i32, lon: (lon / n) as i32 })).collect();
    centres.sort_unstable_by(|a, b| (&a.0, &a.1).cmp(&(&b.0, &b.1)));
    for (pc, city, pos) in centres {
        raw.add_poi(&pc, "", "Postcode", 40, CLASS_POI, &pc, &city, pos, official_code(NS_POSTCODE, hash64(&format!("{country}:{pc}:{city}"))));
        raw.add_poi_info(&crate::PoiInfo::default(), "plz postleitzahl postcode zip");
    }
}

/// How [`add_places`] went.
#[derive(Default, Debug)]
pub struct PlaceStats {
    pub postcodes: usize,
    pub localities: usize,
    pub localities_known: usize,
    pub names: usize,
    pub names_known: usize,
}

/// The official directory's postcodes and localities, and swissNAMES3D's names, as places of `raw`: every postcode;
/// a locality or a name only when OpenStreetMap has no place of that name near it; a cable car's station only when
/// none of the timetable's `stops` is near it.
pub(crate) fn add_places(raw: &mut RawData, off: &Official, stops: &[LatLon]) -> PlaceStats {
    let mut st = PlaceStats::default();
    // Where OpenStreetMap's places of each name are (only names the official data has).
    let mut wanted: FxHashMap<String, Vec<(LatLon, u8)>> = FxHashMap::default();
    for l in &off.localities {
        wanted.entry(match_key(off.s(l.name))).or_default();
    }
    for n in &off.names {
        wanted.entry(match_key(off.s(n.name))).or_default();
    }
    for p in &raw.pois {
        if p.pos.is_none() || p.name.len == 0 {
            continue;
        }
        if let Some(v) = wanted.get_mut(&match_key(raw.s(p.name))) {
            v.push((p.pos, p.class));
        }
    }
    let known = |w: &FxHashMap<String, Vec<(LatLon, u8)>>, key: &str, pos: LatLon, m: f32, places_only: bool| {
        w.get(key).is_some_and(|v| v.iter().any(|(q, c)| (!places_only || *c == crate::cats::CLASS_PLACE_MAJOR || *c == CLASS_PLACE_MINOR) && q.dist_m(&pos) < m))
    };

    // ---- postcodes: one place per postcode and locality, where most of its addresses are
    let mut best: FxHashMap<(u32, u32), usize> = FxHashMap::default();
    for (i, l) in off.localities.iter().enumerate() {
        let e = best.entry((l.pc, l.name)).or_insert(i);
        let b = &off.localities[*e];
        if l.share > b.share || (l.share == b.share && off.s(l.extra) < off.s(b.extra)) {
            *e = i;
        }
    }
    let mut pcs: Vec<usize> = best.into_values().collect();
    pcs.sort_unstable();
    for &i in &pcs {
        let l = &off.localities[i];
        let (pc, name) = (off.s(l.pc), off.s(l.name));
        let code = official_code(NS_POSTCODE, pc.parse::<u64>().unwrap_or(0) * 100_000 + (hash64(name) % 100_000));
        // the postcode is its name, the locality where it is; it answers to "PLZ", "NPA", "CAP"
        raw.add_poi(pc, "", "Postcode", 40, CLASS_POI, pc, name, l.pos, code);
        raw.add_poi_info(&crate::PoiInfo::default(), "plz postleitzahl npa cap postcode zip");
        st.postcodes += 1;
    }

    // ---- localities OpenStreetMap does not have as a place: where the postcode with most of their addresses is
    let mut by_name: FxHashMap<(String, u32), usize> = FxHashMap::default();
    for (i, l) in off.localities.iter().enumerate() {
        let name = off.s(l.name);
        // "Lausanne 25": a postcode of one firm, not a locality
        if name.bytes().any(|b| b.is_ascii_digit()) {
            continue;
        }
        let e = by_name.entry((name.to_string(), l.canton)).or_insert(i);
        if l.share > off.localities[*e].share {
            *e = i;
        }
    }
    let mut locs: Vec<usize> = by_name.into_values().collect();
    locs.sort_unstable();
    let mut added: FxHashMap<String, Vec<LatLon>> = FxHashMap::default();
    for &i in &locs {
        let l = &off.localities[i];
        let name = off.s(l.name);
        let key = match_key(name);
        if known(&wanted, &key, l.pos, 5000.0, true) {
            st.localities_known += 1;
            continue;
        }
        let code = official_code(NS_LOCALITY, hash64(name) ^ (l.canton as u64));
        raw.add_poi(name, "", "Village", 38, CLASS_PLACE_MINOR, off.s(l.pc), name, l.pos, code);
        added.entry(key).or_default().push(l.pos);
        st.localities += 1;
    }

    // ---- swissNAMES3D: what OpenStreetMap (and the directory) do not name there
    for n in &off.names {
        let kind = &NAME_KINDS[n.kind as usize];
        let name = off.s(n.name);
        let key = match_key(name);
        let a_stop = kind.objektart == CABLEWAY_STATION && stops.iter().any(|s| s.dist_m(&n.pos) < STOP_SAME_M);
        if a_stop || known(&wanted, &key, n.pos, kind.same_m, false) || added.get(&key).is_some_and(|v| v.iter().any(|q| q.dist_m(&n.pos) < kind.same_m)) {
            st.names_known += 1;
            continue;
        }
        // a settlement: bigger ones a little higher
        let score = kind.score + if kind.objektart == "Ort" { 2.0 * n.pop.saturating_sub(1) as f32 } else { 0.0 };
        raw.add_poi(name, off.s(n.alt), kind.label, score.round() as u8, kind.class, "", "", n.pos, official_code(NS_NAMES, n.uuid));
        st.names += 1;
    }
    st
}

#[cfg(test)]
mod tests {
    use super::*;

    fn is_gazetteer_code(code: u64) -> bool {
        code & 3 == 3 && (code >> 2) & (3 << 58) == NS_NAMES
    }

    #[test]
    fn codes_are_apart_from_osm_ones() {
        let c = official_code(NS_NAMES, 12345);
        assert_eq!(c & 3, 3);
        assert!(is_gazetteer_code(c));
        assert!(!is_gazetteer_code(official_code(NS_POSTCODE, 3011)));
        assert!(!is_gazetteer_code(1234 * 4 + 1));
    }

    #[test]
    fn postcode_places_follow_the_source_even_without_a_country_enum_value() {
        static SOURCE: Region = Region { id: "sample", countries: &["zz"], search_policy: SearchPolicy { postcode_digits: Some(5), municipal_titles: true, ..SearchPolicy::DEFAULT }, ..kante_core::region::CH };
        let pos = LatLon::from_deg(47., 8.);
        let mut off = Official::for_region(&SOURCE, BBox::around(pos, 500.));
        off.add_address("A", "1", "01234", "Hafen, Stadt", "", "", pos);
        off.add_address("B", "2", "1234", "Dorf", "", "", pos);
        let mut raw = RawData::default();
        postcodes(&mut raw, &off);
        assert_eq!((raw.pois.len(), raw.s(raw.pois[0].name), raw.s(raw.pois[0].city), raw.pois[0].code), (1, "01234", "Hafen", official_code(NS_POSTCODE, hash64("ZZ:01234:Hafen"))));
    }

    #[test]
    fn cable_car_stations_the_timetable_lacks() {
        let mut off = Official::default();
        let kind = NAME_KINDS.iter().position(|k| k.objektart == CABLEWAY_STATION).unwrap() as u8;
        let talstation = LatLon::from_deg(46.82545, 8.10920);
        let served = LatLon::from_deg(46.0200, 8.8500);
        for (i, (name, pos)) in [("Mörlialp (Talstation)", talstation), ("Monte Lema", served)].into_iter().enumerate() {
            let name = off.put(name);
            off.names.push(OffName { name, alt: 0, kind, pop: 0, pos, uuid: i as u64 });
        }
        let mut raw = RawData::default();
        // the timetable has a stop at Monte Lema's station (under another name), none at Mörlialp's
        let st = add_places(&mut raw, &off, &[LatLon::from_deg(46.0203, 8.8502), LatLon::from_deg(46.8290, 8.1130)]);
        assert_eq!((st.names, st.names_known), (1, 1));
        assert_eq!(raw.s(raw.pois[0].name), "Mörlialp (Talstation)");
    }

    #[test]
    fn keys_drop_a_canton() {
        assert_eq!(match_key("Wil SG"), "wil");
        assert_eq!(match_key("Brienz BE"), "brienz");
        assert_eq!(match_key("Biel/Bienne"), "biel bienne");
        assert_eq!(match_key("Bern"), "bern");
    }
}
