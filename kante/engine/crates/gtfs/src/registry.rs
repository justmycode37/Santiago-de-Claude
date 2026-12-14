//! A country's registry of stops and boarding points, as the importer asks it: ATLAS for Switzerland
//! ([`crate::atlas::Atlas`]), zHV for Germany ([`Zhv`]). A feed names a boarding point by the registry's id
//! (`Stop::sloid`: SLOID, DHID), and the registry says where it is and what its sign reads.
//!
//! Austria has none: its feeds carry their platforms themselves ([`NoRegistry`]).

use crate::atlas::Atlas;
use crate::csv::Table;
use crate::zipio;
use anyhow::{anyhow, Context, Result};
use kante_core::{LatLon, PosSource, QuayAccess};
use rustc_hash::FxHashMap;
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
        let mut z = Zhv::default();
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
                    z.stops.insert(id, (t.text(c_name).trim().to_string(), pos));
                }
                _ => {}
            }
        }
        Ok(z)
    }

    /// Reads the archive as published (one `.csv` beside a description), or the `.csv` itself.
    pub fn load(path: &Path) -> Result<Zhv> {
        let is_zip = path.extension().is_some_and(|e| e.eq_ignore_ascii_case("zip"));
        let buf = if is_zip {
            let mut ar = zipio::open(path)?;
            let names: Vec<String> = ar.file_names().flatten().filter(|n| n.to_ascii_lowercase().ends_with(".csv")).map(|n| n.into_owned()).collect();
            let [name] = names.as_slice() else {
                return Err(anyhow!("{}: {} .csv members, one expected", path.display(), names.len()));
            };
            let mut f = ar.by_name(name).map_err(|e| anyhow!("{name}: {e}"))?;
            let mut buf = Vec::with_capacity((f.size() as usize).min(1 << 30) + 16);
            (&mut f).take(2 << 30).read_to_end(&mut buf).with_context(|| format!("{name}: decompression failed"))?;
            buf
        } else {
            std::fs::read(path).with_context(|| format!("read {}", path.display()))?
        };
        Zhv::parse(&buf).with_context(|| format!("{}", path.display()))
    }
}

impl Registry for Zhv {
    fn source(&self) -> PosSource {
        PosSource::ZhvQuay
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
        self.of_stop.get(key).is_some_and(|ids| ids.iter().any(|id| self.quays.get(id).is_some_and(|q| track_of(&q.1).is_some())))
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
