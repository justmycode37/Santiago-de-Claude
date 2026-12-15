//! A country's registry of stops and boarding points, as the importer asks it: ATLAS for Switzerland
//! ([`crate::atlas::Atlas`]), zHV for Germany ([`Zhv`]). A feed names a boarding point by the registry's id
//! (`Stop::sloid`: SLOID, DHID), and the registry says where it is and what its sign reads.
//!
//! Austria's is the stop register of Mobilitätsverbünde Österreich ([`Zhv::parse_at`]): the national feeds are made
//! from it and carry its quays and their places themselves, so what it adds is a station's locality, its name
//! where no row of the feed is the station, and which stations have tracks. A feed without a registry: [`NoRegistry`].

use crate::atlas::Atlas;
use crate::csv::Table;
use crate::zipio;
use anyhow::{anyhow, Context, Result};
use kante_core::{LatLon, PosSource, QuayAccess};
use rustc_hash::{FxHashMap, FxHashSet};
use std::io::Read;
use std::path::Path;

/// What a registry knows of one boarding point.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Point<'a> {
    /// `None` when the registry has no coordinate of its own for it.
    pub pos: Option<LatLon>,
    /// What the registry calls it, as delivered: "7", "Gleis 7", "Bussteig A"; empty when it has no name.
    pub designation: &'a str,
    /// Degrees, -1 when unknown.
    pub compass: i16,
}

pub trait Registry: Sync {
    /// What a position taken from it is marked with (`Timetable::stop_source`).
    fn source(&self) -> PosSource;
    /// The boarding point with this id.
    fn point(&self, id: &str) -> Option<Point<'_>>;
    /// Getting from the platform into the vehicle.
    fn access(&self, _id: &str) -> QuayAccess {
        QuayAccess::Unknown
    }
    /// A station by its key (`Timetable::station_keys`): its name and where it is.
    fn station(&self, _key: &str) -> Option<(&str, Option<LatLon>)> {
        None
    }
    /// The boarding points of station `key` whose id ends in the field `last`, whatever lies between (a feed and
    /// the registry do not always agree on the area a quay is in: `de:11000:900003205::4` and
    /// `de:11000:900003205:2:4`).
    fn quays_named(&self, _key: &str, _last: &str) -> Vec<(&str, Point<'_>)> {
        Vec::new()
    }
    /// Whether station `key` has tracks (a quay it names as one): it is a train station also when the feed has
    /// no train that calls there.
    fn has_tracks(&self, _key: &str) -> bool {
        false
    }
    /// The town station `key` is in, as the registry writes it ("Frankfurt am Main").
    fn town(&self, _key: &str) -> Option<&str> {
        None
    }
    /// Whether its names of stations begin with the place they are in ("Wien Karlsplatz"; Austria's do, zHV's are
    /// the regions' own).
    fn names_say_place(&self) -> bool {
        false
    }
    /// The towns called `phrase` ([`crate::names::town_phrase`]: "frankfurt"): for each, the middle of its stops
    /// and how many it has.
    fn towns_named(&self, _phrase: &str) -> Vec<(LatLon, u32)> {
        Vec::new()
    }
    /// How many boarding points it holds.
    fn len(&self) -> usize;
}

/// A country without a registry.
pub struct NoRegistry;

impl Registry for NoRegistry {
    fn source(&self) -> PosSource {
        PosSource::Feed
    }
    fn point(&self, _id: &str) -> Option<Point<'_>> {
        None
    }
    fn len(&self) -> usize {
        0
    }
}

impl Registry for Atlas {
    fn source(&self) -> PosSource {
        PosSource::Atlas
    }
    fn point(&self, id: &str) -> Option<Point<'_>> {
        self.points.get(id).map(|p| Point { pos: p.pos, designation: p.designation.as_str(), compass: p.compass })
    }
    fn access(&self, id: &str) -> QuayAccess {
        self.access.get(id).copied().unwrap_or(QuayAccess::Unknown)
    }
    fn len(&self) -> usize {
        self.points.len()
    }
}

/// zHV, Germany's register of stops (*zentrales Haltestellenverzeichnis*): one `;`-separated file with decimal
/// commas; a row is a stop (`S`), an area (`A`) or a quay (`Q`), each with its DHID, its parent and a coordinate.
#[derive(Default)]
pub struct Zhv {
    /// Quays by DHID: where, and the name.
    quays: FxHashMap<String, (Option<LatLon>, String)>,
    /// Stops by DHID (the station key): name and where.
    stops: FxHashMap<String, (String, Option<LatLon>)>,
    /// Per stop: the DHIDs of its quays.
    of_stop: FxHashMap<String, Vec<String>>,
    /// The municipalities: name ([`crate::names::town_name`]), the middle of its stops, how many.
    towns: Vec<(String, LatLon, u32)>,
    /// Per stop: its municipality.
    town_of: FxHashMap<String, u32>,
    /// Municipalities by what they are called ([`crate::names::town_phrase`]).
    towns_by_phrase: FxHashMap<String, Vec<u32>>,
    /// Stops the register itself says trains call at (Austria's; zHV says it by a quay's name).
    tracks: FxHashSet<String>,
    /// What a position from it is marked with.
    source: PosSource,
}

/// The towns of a register while it is read: told apart by a code and the name, each with the sum of its stops'
/// places.
#[derive(Default)]
struct Towns {
    by: FxHashMap<(String, String), u32>,
    sums: Vec<(f64, f64, u32)>,
}

impl Towns {
    /// Stop `id` is in `town` ([`crate::names::town_name`]; nothing happens for an empty one).
    fn add(&mut self, z: &mut Zhv, id: &str, code: String, town: &str, pos: Option<LatLon>) {
        if town.is_empty() {
            return;
        }
        let i = *self.by.entry((code, town.to_string())).or_insert_with(|| {
            z.towns.push((town.to_string(), LatLon::NONE, 0));
            self.sums.push((0.0, 0.0, 0));
            z.towns.len() as u32 - 1
        });
        z.towns[i as usize].2 += 1;
        if let Some(p) = pos {
            let s = &mut self.sums[i as usize];
            *s = (s.0 + p.lat_deg(), s.1 + p.lon_deg(), s.2 + 1);
        }
        z.town_of.insert(id.to_string(), i);
    }

    fn finish(self, z: &mut Zhv) {
        for (i, s) in self.sums.iter().enumerate().filter(|(_, s)| s.2 > 0) {
            z.towns[i].1 = LatLon::from_deg(s.0 / s.2 as f64, s.1 / s.2 as f64);
            let phrase = crate::names::town_phrase(&z.towns[i].0);
            if !phrase.is_empty() {
                z.towns_by_phrase.entry(phrase).or_default().push(i as u32);
            }
        }
    }
}

/// "49,109014" (zHV writes decimal commas).
fn comma_f64(b: &[u8]) -> Option<f64> {
    let s = std::str::from_utf8(b).ok()?.trim();
    if s.is_empty() {
        return None;
    }
    s.replace(',', ".").parse().ok()
}

fn zhv_coord(lat: &[u8], lon: &[u8]) -> Option<LatLon> {
    let (lat, lon) = (comma_f64(lat)?, comma_f64(lon)?);
    if !(-90.0..=90.0).contains(&lat) || !(-180.0..=180.0).contains(&lon) || (lat == 0.0 && lon == 0.0) {
        return None;
    }
    Some(LatLon::from_deg(lat, lon))
}

impl Zhv {
    pub fn parse(buf: &[u8]) -> Result<Zhv> {
        let mut t = Table::new("zHV", buf, b';')?;
        let (c_type, c_id, c_name) = (t.col("Type")?, t.col("DHID")?, t.col("Name")?);
        let (c_lat, c_lon) = (t.col("Latitude")?, t.col("Longitude")?);
        // (the municipality: its name, and its code, which tells two towns of one name apart)
        let (c_town, c_code) = (t.col("Municipality").ok(), t.col("MunicipalityCode").ok());
        let mut z = Zhv { source: PosSource::ZhvQuay, ..Default::default() };
        let mut towns = Towns::default();
        while t.next() {
            let id = t.text(c_id);
            if id.is_empty() {
                continue;
            }
            let pos = zhv_coord(t.get(c_lat), t.get(c_lon));
            match t.get(c_type) {
                b"Q" => {
                    let (key, _) = kante_core::station_key_of(&id, 0);
                    if !key.is_empty() {
                        z.of_stop.entry(key).or_default().push(id.clone());
                    }
                    z.quays.insert(id, (pos, t.text(c_name).trim().to_string()));
                }
                b"S" => {
                    let town = c_town.map(|c| t.text(c)).unwrap_or_default();
                    let town = crate::names::town_name(&town);
                    let code = c_code.map(|c| t.text(c).trim().to_string()).unwrap_or_default();
                    towns.add(&mut z, &id, code, town, pos);
                    z.stops.insert(id, (t.text(c_name).trim().to_string(), pos));
                }
                _ => {}
            }
        }
        towns.finish(&mut z);
        Ok(z)
    }

    /// Austria's register of stops (Mobilitätsverbünde Österreich, the data set "Haltestellen"): `haltestellen.csv`
    /// has a row a station (its IFOPT key, name, place and locality), `steige.csv` a row a quay (its IFOPT id, its
    /// place, and what calls there); `,`-separated, decimal points.
    ///
    /// Only the rows of Austria are taken. The register also lists what Austrian journeys reach abroad (27,000
    /// Swiss and 26,000 German stops among its 104,000), with names of its own ("Zürich Leimbach (|@ISchweiz|@i)"):
    /// those stops are their own countries' registries' to describe.
    ///
    /// The locality (`hst_gem_name`) is the name the stop's name begins with, not always the municipality (8,525
    /// of them, where Austria has some 2,100 municipalities): "Schüttdorf" for a stop in Zell am See. Two places of one
    /// name are told apart by the province in the key (`at:45:…`).
    ///
    /// A station has tracks where one of its quays is marked as a train's (`umst_vm`, a row of flags: the first is
    /// long-distance trains, the second regional ones).
    pub fn parse_at(stations: &[u8], quays: &[u8]) -> Result<Zhv> {
        let mut z = Zhv { source: PosSource::Feed, ..Default::default() };
        let mut towns = Towns::default();
        let mut t = Table::new("haltestellen.csv", stations, b',')?;
        let (c_id, c_name, c_town) = (t.col("hst_globid")?, t.col("hst_name")?, t.col("hst_gem_name")?);
        let (c_lon, c_lat) = (t.col("hst_x")?, t.col("hst_y")?);
        while t.next() {
            let id = t.text(c_id);
            if !id.starts_with("at:") {
                continue;
            }
            let pos = zhv_coord(t.get(c_lat), t.get(c_lon));
            let town = t.text(c_town);
            let province = id.split(':').nth(1).unwrap_or("").to_string();
            towns.add(&mut z, &id, province, crate::names::town_name(&town), pos);
            z.stops.insert(id, (t.text(c_name).trim().to_string(), pos));
        }
        towns.finish(&mut z);
        let mut t = Table::new("steige.csv", quays, b',')?;
        let (c_id, c_name, c_modes) = (t.col("stg_globid")?, t.col("stg_name")?, t.col("umst_vm").ok());
        let (c_lon, c_lat) = (t.col("stg_x")?, t.col("stg_y")?);
        while t.next() {
            let id = t.text(c_id);
            if !id.starts_with("at:") {
                continue;
            }
            let (key, _) = kante_core::station_key_of(&id, 0);
            if !key.is_empty() {
                if c_modes.is_some_and(|c| t.get(c).iter().take(2).any(|&b| b == b'1')) {
                    z.tracks.insert(key.clone());
                }
                z.of_stop.entry(key).or_default().push(id.clone());
            }
            z.quays.insert(id, (zhv_coord(t.get(c_lat), t.get(c_lon)), t.text(c_name).trim().to_string()));
        }
        Ok(z)
    }

    /// Austria's register's railway numbers (EVA) by station key, from its quays' `extids_obb`: ÖBB's numbers of a
    /// stop, which are the station's EVA only where they are a number of the station's own country (Salzburg Hbf's
    /// 8100002); the others are ÖBB's numbers of its bus stops (Wien Hbf's quays carry 1290401). A station whose
    /// quays give two numbers has none. `quays`: `steige.csv`.
    pub(crate) fn numbers_at(quays: &[u8]) -> Result<FxHashMap<String, u32>> {
        let mut t = Table::new("steige.csv", quays, b',')?;
        let (c_id, c_ext) = (t.col("stg_globid")?, t.col("extids_obb")?);
        let mut out: FxHashMap<String, u32> = FxHashMap::default();
        while t.next() {
            let id = t.text(c_id);
            let (key, country) = kante_core::station_key_of(&id, 0);
            for n in t.text(c_ext).split(|c: char| !c.is_ascii_digit()).filter_map(|s| s.parse::<u32>().ok()) {
                if !key.is_empty() && kante_core::uic_country(n) == country {
                    let e = out.entry(key.clone()).or_insert(n);
                    if *e != n {
                        *e = 0;
                    }
                }
            }
        }
        out.retain(|_, n| *n != 0);
        Ok(out)
    }

    /// Reads a register as published: zHV's archive (one `.csv` beside a description) or its `.csv`, or Austria's
    /// archive (`haltestellen.csv` and `steige.csv`).
    pub fn load(path: &Path) -> Result<Zhv> {
        let is_zip = path.extension().is_some_and(|e| e.eq_ignore_ascii_case("zip"));
        if !is_zip {
            let buf = std::fs::read(path).with_context(|| format!("read {}", path.display()))?;
            return Zhv::parse(&buf).with_context(|| format!("{}", path.display()));
        }
        let mut ar = zipio::open(path)?;
        let names: Vec<String> = ar.file_names().flatten().filter(|n| n.to_ascii_lowercase().ends_with(".csv")).map(|n| n.into_owned()).collect();
        let mut member = |name: &str| -> Result<Vec<u8>> {
            let mut f = ar.by_name(name).map_err(|e| anyhow!("{name}: {e}"))?;
            let mut buf = Vec::with_capacity((f.size() as usize).min(1 << 30) + 16);
            (&mut f).take(2 << 30).read_to_end(&mut buf).with_context(|| format!("{name}: decompression failed"))?;
            Ok(buf)
        };
        if names.iter().any(|n| n == "steige.csv") {
            let (stations, quays) = (member("haltestellen.csv")?, member("steige.csv")?);
            return Zhv::parse_at(&stations, &quays).with_context(|| format!("{}", path.display()));
        }
        let [name] = names.as_slice() else {
            return Err(anyhow!("{}: {} .csv members, one expected", path.display(), names.len()));
        };
        Zhv::parse(&member(name)?).with_context(|| format!("{}", path.display()))
    }
}

impl Registry for Zhv {
    fn source(&self) -> PosSource {
        self.source
    }
    fn point(&self, id: &str) -> Option<Point<'_>> {
        self.quays.get(id).map(|(pos, name)| Point { pos: *pos, designation: name.as_str(), compass: -1 })
    }
    fn station(&self, key: &str) -> Option<(&str, Option<LatLon>)> {
        self.stops.get(key).map(|(name, pos)| (name.as_str(), *pos))
    }
    fn quays_named(&self, key: &str, last: &str) -> Vec<(&str, Point<'_>)> {
        let Some(ids) = self.of_stop.get(key) else { return Vec::new() };
        ids.iter()
            .filter(|id| id.rsplit(':').next() == Some(last))
            .filter_map(|id| self.point(id).map(|p| (id.as_str(), p)))
            .collect()
    }
    fn has_tracks(&self, key: &str) -> bool {
        self.tracks.contains(key) || self.of_stop.get(key).is_some_and(|ids| ids.iter().any(|id| self.quays.get(id).is_some_and(|q| track_of(&q.1).is_some())))
    }
    fn names_say_place(&self) -> bool {
        // (Austria's register is the one whose positions are the feeds')
        self.source == PosSource::Feed
    }
    fn town(&self, key: &str) -> Option<&str> {
        self.town_of.get(key).map(|&i| self.towns[i as usize].0.as_str())
    }
    fn towns_named(&self, phrase: &str) -> Vec<(LatLon, u32)> {
        self.towns_by_phrase.get(phrase).map_or_else(Vec::new, |v| v.iter().map(|&i| (self.towns[i as usize].1, self.towns[i as usize].2)).collect())
    }
    fn len(&self) -> usize {
        self.quays.len()
    }
}

/// The sign text in what a registry or a feed calls a boarding point, where the name says it is one: "Gleis 7" and
/// "Bahnsteig Gleis 7" are "7", "Steig B" and "Bussteig B" are "B", "Gl. 1" is "1", "Pos. 11" is "11". `None` for
/// every other name ("Bus Nord", "alle Richtungen", a bare number, which may be a mast's): a label is never guessed.
pub fn sign_of(name: &str) -> Option<&str> {
    const WORDS: &[&str] = &["Gleis", "Gl.", "Gl", "Steig", "Bussteig", "Bstg.", "Bstg", "Pos.", "Position", "Bahnsteig"];
    let mut rest = name.trim();
    // "Bahnsteig Gleis 7", "S-Bahnsteig Gleis 2", "U Bahnsteig Gleis 1"
    for lead in ["S-Bahnsteig ", "U-Bahnsteig ", "U Bahnsteig ", "Bahnsteig "] {
        if let Some(r) = rest.strip_prefix(lead) {
            if r.starts_with("Gl") {
                rest = r;
            }
            break;
        }
    }
    let word = WORDS.iter().find(|w| rest.strip_prefix(**w).is_some_and(|r| r.starts_with(' ') || r.starts_with(|c: char| c.is_ascii_digit())))?;
    let sign = rest[word.len()..].trim();
    let ok = !sign.is_empty() && sign.len() <= 5 && sign.chars().all(|c| c.is_ascii_alphanumeric() || c == '/' || c == '+' || c == '-') && sign.chars().any(|c| c.is_ascii_digit() || c.is_ascii_uppercase());
    ok.then_some(sign)
}

/// [`sign_of`] for a track only ("Gleis 2", "Bahnsteig Gleis 2", "Gl. 2"): what a train's platform is called.
/// A feed's own code for it may be something else (Bavaria's is the track plus 50, "52"; "81" on Munich's
/// S-Bahn; "21" in Dortmund), so where the registry names the track, that is the label.
pub fn track_of(name: &str) -> Option<&str> {
    let sign = sign_of(name)?;
    let rest = name.trim();
    let rest = ["S-Bahnsteig ", "U-Bahnsteig ", "U Bahnsteig ", "Bahnsteig "].iter().find_map(|l| rest.strip_prefix(l)).unwrap_or(rest);
    rest.starts_with("Gl").then_some(sign)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tracks() {
        for (name, track) in [("Gleis 2", Some("2")), ("Bahnsteig Gleis 3a", Some("3a")), ("Gl. 1", Some("1")), ("Steig 2", None), ("Bussteig 4", None), ("Pos. 3", None), ("2", None), ("Bahnsteig 7+8", None)] {
            assert_eq!(track_of(name), track, "{name}");
        }
    }

    #[test]
    fn zhv_rows() {
        let csv = "\u{feff}\"SeqNo\";\"Type\";\"DHID\";\"Parent\";\"Name\";\"Latitude\";\"Longitude\"\r\n\
            \"0\";\"S\";\"de:04011:13927\";\"de:04011:13927\";\"Bremen Hbf\";\"53,083257\";\"8,813857\"\r\n\
            \"1\";\"A\";\"de:04011:13927:7\";\"de:04011:13927\";\"Bahnsteig 7+8\";\"53,083436\";\"8,813899\"\r\n\
            \"2\";\"Q\";\"de:04011:13927::7\";\"de:04011:13927:7\";\"Gleis 7\";\"53,083354\";\"8,813982\"\r\n\
            \"3\";\"Q\";\"de:04011:13927::8\";\"de:04011:13927:7\";\"Gleis 8\";\"\";\"\"\r\n";
        let z = Zhv::parse(csv.as_bytes()).unwrap();
        assert_eq!(z.len(), 2);
        let p = z.point("de:04011:13927::7").unwrap();
        assert_eq!(p.designation, "Gleis 7");
        assert!((p.pos.unwrap().lat_deg() - 53.083354).abs() < 1e-6);
        assert_eq!(z.point("de:04011:13927::8").unwrap().pos, None);
        assert_eq!(z.station("de:04011:13927").unwrap().0, "Bremen Hbf");
        assert_eq!(z.quays_named("de:04011:13927", "7").len(), 1);
        assert!(z.point("de:04011:13927:7").is_none(), "an area is no boarding point");
        assert!(z.has_tracks("de:04011:13927") && !z.has_tracks("de:04011:1"));
        // (a file without the municipality columns: no towns)
        assert_eq!((z.town("de:04011:13927"), z.towns_named("bremen").len()), (None, 0));
    }

    #[test]
    fn zhv_towns() {
        let csv = "\"Type\";\"DHID\";\"Parent\";\"Name\";\"Latitude\";\"Longitude\";\"MunicipalityCode\";\"Municipality\"\n\
            \"S\";\"de:08111:6115\";\"\";\"Hauptbahnhof\";\"48,784\";\"9,182\";\"08111000\";\"Stuttgart\"\n\
            \"S\";\"de:08111:6112\";\"\";\"Charlottenplatz\";\"48,776\";\"9,184\";\"08111000\";\"Stuttgart\"\n\
            \"S\";\"de:16054:1\";\"\";\"Gehlberg\";\"50,68\";\"10,79\";\"16054000\";\"Suhl, Stadt\"\n\
            \"S\";\"de:09162:6\";\"\";\"Hauptbahnhof\";\"48,14\";\"11,56\";\"09162000\";\"-\"\n\
            \"S\";\"de:01001:1\";\"\";\"Berg\";\"54,0\";\"9,0\";\"01001001\";\"Berg\"\n\
            \"S\";\"de:09188:1\";\"\";\"Berg\";\"47,97\";\"11,35\";\"09188113\";\"Berg\"\n";
        let z = Zhv::parse(csv.as_bytes()).unwrap();
        assert_eq!((z.town("de:08111:6115"), z.town("de:16054:1"), z.town("de:09162:6")), (Some("Stuttgart"), Some("Suhl"), None));
        let s = z.towns_named("stuttgart");
        assert_eq!((s.len(), s[0].1), (1, 2));
        assert!((s[0].0.lat_deg() - 48.78).abs() < 1e-3);
        // two towns of one name are two
        assert_eq!(z.towns_named("berg").len(), 2);
    }

    #[test]
    fn austrias_register() {
        let stations = "FID,hst_id,hst_name,hst_globid,hst_x,hst_y,hst_gem_name\n\
            a,1,Klagenfurt Hauptbahnhof,at:42:3642,14.3131359,46.6162086,Klagenfurt\n\
            b,2,\"Schüttdorf Tischlerhäusl\",at:45:54364,12.79,47.30,Schüttdorf\n\
            c,3,Schüttdorf Ort,at:44:9,14.0,48.2,Schüttdorf\n\
            d,4,Zürich Leimbach (|@ISchweiz|@i),ch:23026:6,8.5,47.3,Zürich\n";
        let quays = "FID,stg_name,stg_globid,stg_x,stg_y,umst_vm\n\
            a,Klagenfurt Hauptbahnhof,at:42:3642:0:1,14.3130191,46.6162518,00000001000000\n\
            b,Klagenfurt Hauptbahnhof,at:42:3642:0:3,14.3106655,46.6157273,01000000000000\n\
            c,Schüttdorf Tischlerhäusl,at:45:54364:0:1,12.79,47.30,00000001000000\n\
            d,Zürich Leimbach,ch:23026:6:0:1,8.5,47.3,01000000000000\n";
        let z = Zhv::parse_at(stations.as_bytes(), quays.as_bytes()).unwrap();
        assert_eq!((z.len(), z.source(), z.names_say_place()), (3, PosSource::Feed, true));
        assert_eq!(z.station("at:42:3642").unwrap().0, "Klagenfurt Hauptbahnhof");
        assert!(z.station("ch:23026:6").is_none() && z.point("ch:23026:6:0:1").is_none());
        let p = z.point("at:42:3642:0:3").unwrap().pos.unwrap();
        assert!((p.lat_deg() - 46.6157273).abs() < 1e-5 && (p.lon_deg() - 14.3106655).abs() < 1e-5);
        assert_eq!((z.has_tracks("at:42:3642"), z.has_tracks("at:45:54364")), (true, false));
        assert_eq!((z.town("at:42:3642"), z.town("at:45:54364"), z.town("ch:23026:6")), (Some("Klagenfurt"), Some("Schüttdorf"), None));
        // two places of one name in two provinces
        assert_eq!(z.towns_named(&crate::names::town_phrase("Schüttdorf")).len(), 2);
    }

    /// The register's railway numbers, as its quays give them (14 December 2026): Salzburg Hbf's 8100002; not Wien
    /// Hbf's 1290401 or 0904021 (ÖBB's numbers of its bus stops), not a number of another country, not a station
    /// whose quays give two.
    #[test]
    fn austrias_railway_numbers() {
        let quays = "FID,stg_id,stg_name,stg_globid,extids_obb,stg_x\n\
            a,1,Salzburg Hbf,at:45:50002:0:1,8100002,13.04\n\
            b,2,Salzburg Hbf,at:45:50002:0:3,8100002,13.04\n\
            c,3,Wien Hauptbahnhof,at:49:1349:0:1,1290401,16.37\n\
            d,4,Wien Hauptbahnhof,at:49:1349:0:8,0904021,16.37\n\
            e,5,Grenze,at:48:1:0:1,8000105,9.0\n\
            f,6,Zwei,at:48:466:0:1,8101950,9.0\n\
            g,7,Zwei,at:48:466:0:2,8101907,9.0\n\
            h,8,Ohne,at:48:7:0:1,,9.0\n";
        let m = Zhv::numbers_at(quays.as_bytes()).unwrap();
        assert_eq!(m.into_iter().collect::<Vec<_>>(), [("at:45:50002".to_string(), 8100002)]);
        assert!(Zhv::numbers_at(b"stg_globid\nat:1:2:0:1\n").is_err(), "without extids_obb");
    }

    #[test]
    fn signs() {
        for (name, sign) in [
            ("Gleis 7", Some("7")),
            ("Bahnsteig Gleis 12", Some("12")),
            ("S-Bahnsteig Gleis 2", Some("2")),
            ("Steig B", Some("B")),
            ("Bussteig 3", Some("3")),
            ("Gl. 1", Some("1")),
            ("Gl1", Some("1")),
            ("Gleis1", Some("1")),
            ("Pos. 11", Some("11")),
            ("Bstg. 1", Some("1")),
            ("Gleis 1+2", Some("1+2")),
            ("7", None),
            ("Bus Nord", None),
            ("alle Richtungen", None),
            ("Gleis", None),
            ("Steig stadtwärts", None),
            ("Bahnsteig 7+8", Some("7+8")),
            ("-", None),
        ] {
            assert_eq!(sign_of(name), sign, "{name}");
        }
    }
}
