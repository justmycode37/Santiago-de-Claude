//! Stop registries (Germany's zHV, Austria's MVO Haltestellen), quay sign parsing, and town-prefixed station names.
//!
//! **zHV** (Germany's *zentrales Haltestellenverzeichnis*): one `;`-separated CSV with decimal commas; rows are
//! stops (`S`), areas (`A`), or quays (`Q`).
//!
//! **Austria's stop register** (Mobilitätsverbünde Österreich "Haltestellen"): `haltestellen.csv` (stations) and
//! `steige.csv` (quays), `,`-separated with decimal points. Only Austrian rows (`at:`) are taken; foreign stops are
//! described by their own country's registry. Two places of one name are told apart by the province in the key
//! (`at:45:…`). A station has tracks where one of its quays has a train flag in `umst_vm` (positions 0–1).
//!
//! **Town-prefixed names** (`kante/docs/JOIN.md`, "Names and towns"): where a feed writes a station's name without
//! its town ("Hauptbahnhof" in Stuttgart), the shown name puts the town in front unless the name already says it
//! ([`says_town`]).

use crate::csv::Table;
use crate::zipio;
use anyhow::{anyhow, Context, Result};
use kante_core::{text::normalize, LatLon, PosSource};
use rustc_hash::{FxHashMap, FxHashSet};
use std::io::Read;
use std::path::Path;

/// A loaded stop registry (German zHV, Austrian MVO, or empty via [`Default`]).
pub(crate) struct Zhv {
    /// Quays by DHID/IFOPT id: coordinate and designation name.
    quays: FxHashMap<String, (Option<LatLon>, String)>,
    /// Stops by station key: name and coordinate.
    stops: FxHashMap<String, (String, Option<LatLon>)>,
    /// Per station key: the ids of its quays.
    of_stop: FxHashMap<String, Vec<String>>,
    /// Municipalities: name ([`town_name`]), mean coordinate of their stops, and stop count.
    towns: Vec<(String, LatLon, u32)>,
    /// Per station key: its municipality index in `towns`.
    town_of: FxHashMap<String, u32>,
    /// Municipalities by [`town_phrase`].
    towns_by_phrase: FxHashMap<String, Vec<u32>>,
    /// Station keys the registry explicitly marks as having train tracks (Austria's `umst_vm`).
    tracks: FxHashSet<String>,
    /// What a position taken from this registry is marked with.
    pub source: PosSource,
    /// Whether this registry's station names already put the place in front (Austria's register).
    pub names_say_place: bool,
}

impl Default for Zhv {
    fn default() -> Self {
        Self {
            quays: Default::default(),
            stops: Default::default(),
            of_stop: Default::default(),
            towns: Vec::new(),
            town_of: Default::default(),
            towns_by_phrase: Default::default(),
            tracks: Default::default(),
            source: PosSource::Feed,
            names_say_place: false,
        }
    }
}

struct Spec {
    file: &'static str,
    sep: u8,
    id: &'static str,
    name: &'static str,
    lat: &'static str,
    lon: &'static str,
    kind_col: Option<&'static str>,
    is_quay: bool,
    town: Option<&'static str>,
    code: Option<&'static str>,
    modes: Option<&'static str>,
    prefix: &'static str,
    /// The columns the file must have, checked first and in this order: a file lacking several is named by the first.
    required: &'static [&'static str],
}

const ZHV_SPEC: Spec = Spec {
    file: "zHV",
    sep: b';',
    id: "DHID",
    name: "Name",
    lat: "Latitude",
    lon: "Longitude",
    kind_col: Some("Type"),
    is_quay: false,
    town: Some("Municipality"),
    code: Some("MunicipalityCode"),
    modes: None,
    prefix: "",
    required: &["Type", "DHID", "Name", "Latitude", "Longitude"],
};

const AT_STOPS: Spec = Spec {
    file: "haltestellen.csv",
    sep: b',',
    id: "hst_globid",
    name: "hst_name",
    lat: "hst_y",
    lon: "hst_x",
    kind_col: None,
    is_quay: false,
    town: Some("hst_gem_name"),
    code: None,
    modes: None,
    prefix: "at:",
    required: &["hst_globid", "hst_name", "hst_gem_name", "hst_x", "hst_y"],
};

const AT_QUAYS: Spec = Spec {
    file: "steige.csv",
    sep: b',',
    id: "stg_globid",
    name: "stg_name",
    lat: "stg_y",
    lon: "stg_x",
    kind_col: None,
    is_quay: true,
    town: None,
    code: None,
    modes: Some("umst_vm"),
    prefix: "at:",
    required: &["stg_globid", "stg_name", "stg_x", "stg_y"],
};

/// Towns accumulated while reading a register: distinguished by `(code, name)`, each with coordinate sums.
#[derive(Default)]
struct Towns {
    by: FxHashMap<(String, String), u32>,
    sums: Vec<(f64, f64, u32)>,
}

impl Towns {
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
            let phrase = town_phrase(&z.towns[i].0);
            if !phrase.is_empty() {
                z.towns_by_phrase.entry(phrase).or_default().push(i as u32);
            }
        }
    }
}

/// Parses a coordinate pair written with either decimal commas (zHV) or decimal points (AT); rejects `(0, 0)` and out-of-range values.
fn coord(lat: &[u8], lon: &[u8]) -> Option<LatLon> {
    let parse = |b: &[u8]| {
        let s = std::str::from_utf8(b).ok()?.trim();
        if s.is_empty() {
            return None;
        }
        s.replace(',', ".").parse::<f64>().ok()
    };
    let (lat, lon) = (parse(lat)?, parse(lon)?);
    if !(-90.0..=90.0).contains(&lat) || !(-180.0..=180.0).contains(&lon) || (lat == 0.0 && lon == 0.0) {
        return None;
    }
    Some(LatLon::from_deg(lat, lon))
}

impl Zhv {
    fn ingest(&mut self, towns: &mut Towns, buf: &[u8], sp: &Spec) -> Result<()> {
        let mut t = Table::new(sp.file, buf, sp.sep)?;
        for c in sp.required {
            t.col(c)?;
        }
        let c_id = t.col(sp.id)?;
        let c_name = t.col(sp.name)?;
        let c_lat = t.col(sp.lat)?;
        let c_lon = t.col(sp.lon)?;
        let c_kind = sp.kind_col.map(|c| t.col(c)).transpose()?;
        let c_town = match (sp.town, sp.kind_col) {
            (Some(c), None) => Some(t.col(c)?),
            (Some(c), Some(_)) => t.col(c).ok(),
            (None, _) => None,
        };
        let c_code = sp.code.and_then(|c| t.col(c).ok());
        let c_modes = sp.modes.and_then(|c| t.col(c).ok());
        while t.next() {
            let id = t.text(c_id);
            if id.is_empty() || !id.starts_with(sp.prefix) {
                continue;
            }
            let is_quay = match c_kind {
                Some(c) => match t.get(c) {
                    b"Q" => true,
                    b"S" => false,
                    _ => continue,
                },
                None => sp.is_quay,
            };
            let pos = coord(t.get(c_lat), t.get(c_lon));
            let name = t.text(c_name).trim().to_string();
            if is_quay {
                let (key, _) = kante_core::station_key_of(&id, 0);
                if !key.is_empty() {
                    if c_modes.is_some_and(|c| t.get(c).iter().take(2).any(|&b| b == b'1')) {
                        self.tracks.insert(key.clone());
                    }
                    self.of_stop.entry(key).or_default().push(id.clone());
                }
                self.quays.insert(id, (pos, name));
            } else {
                let town = c_town.map(|c| t.text(c)).unwrap_or_default();
                let code = match (c_code, sp.code) {
                    (Some(c), _) => t.text(c).trim().to_string(),
                    (None, Some(_)) => String::new(),
                    (None, None) => id.split(':').nth(1).unwrap_or("").to_string(),
                };
                towns.add(self, &id, code, town_name(&town), pos);
                self.stops.insert(id, (name, pos));
            }
        }
        Ok(())
    }

    pub fn parse(buf: &[u8]) -> Result<Zhv> {
        let mut z = Zhv { source: PosSource::ZhvQuay, ..Default::default() };
        let mut towns = Towns::default();
        z.ingest(&mut towns, buf, &ZHV_SPEC)?;
        towns.finish(&mut z);
        Ok(z)
    }

    pub fn parse_at(stations: &[u8], quays: &[u8]) -> Result<Zhv> {
        let mut z = Zhv { source: PosSource::Feed, names_say_place: true, ..Default::default() };
        let mut towns = Towns::default();
        z.ingest(&mut towns, stations, &AT_STOPS)?;
        towns.finish(&mut z);
        z.ingest(&mut Towns::default(), quays, &AT_QUAYS)?;
        Ok(z)
    }

    /// Austria's register's railway numbers (EVA) by station key, from `steige.csv`'s `extids_obb`:
    /// only numbers of the station's own country (`kante_core::uic_country`); a station whose quays give two
    /// different numbers has none.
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

    pub fn point(&self, id: &str) -> Option<(Option<LatLon>, &str)> {
        self.quays.get(id).map(|(pos, name)| (*pos, name.as_str()))
    }

    pub fn station(&self, key: &str) -> Option<(&str, Option<LatLon>)> {
        self.stops.get(key).map(|(name, pos)| (name.as_str(), *pos))
    }

    pub fn quays_named(&self, key: &str, last: &str) -> Vec<(Option<LatLon>, &str)> {
        let Some(ids) = self.of_stop.get(key) else { return Vec::new() };
        ids.iter().filter(|id| id.rsplit(':').next() == Some(last)).filter_map(|id| self.point(id)).collect()
    }

    pub fn has_tracks(&self, key: &str) -> bool {
        self.tracks.contains(key) || self.of_stop.get(key).is_some_and(|ids| ids.iter().any(|id| self.quays.get(id).is_some_and(|q| track_of(&q.1).is_some())))
    }

    pub fn town(&self, key: &str) -> Option<&str> {
        self.town_of.get(key).map(|&i| self.towns[i as usize].0.as_str())
    }

    pub fn towns_named(&self, phrase: &str) -> Vec<(LatLon, u32)> {
        self.towns_by_phrase.get(phrase).map_or_else(Vec::new, |v| v.iter().map(|&i| (self.towns[i as usize].1, self.towns[i as usize].2)).collect())
    }

    pub fn len(&self) -> usize {
        self.quays.len()
    }
}

fn strip_track_lead(name: &str) -> &str {
    let rest = name.trim();
    ["S-Bahnsteig ", "U-Bahnsteig ", "U Bahnsteig ", "Bahnsteig "]
        .iter()
        .find_map(|l| rest.strip_prefix(l))
        .filter(|r| r.starts_with("Gl"))
        .unwrap_or(rest)
}

/// The sign text in what a registry or feed calls a boarding point, where the name explicitly says it is one:
/// "Gleis 7" / "Bahnsteig Gleis 7" -> "7", "Steig B" / "Bussteig B" -> "B", "Gl. 1" -> "1", "Pos. 11" -> "11".
/// `None` for any other name (including bare numbers): a label is never guessed.
pub(crate) fn sign_of(name: &str) -> Option<&str> {
    const WORDS: &[&str] = &["Gleis", "Gl.", "Gl", "Steig", "Bussteig", "Bstg.", "Bstg", "Pos.", "Position", "Bahnsteig"];
    let rest = strip_track_lead(name);
    let word = WORDS.iter().find(|w| rest.strip_prefix(**w).is_some_and(|r| r.starts_with(' ') || r.starts_with(|c: char| c.is_ascii_digit())))?;
    let sign = rest[word.len()..].trim();
    let ok = !sign.is_empty()
        && sign.len() <= 5
        && sign.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '/' | '+' | '-'))
        && sign.chars().any(|c| c.is_ascii_digit() || c.is_ascii_uppercase());
    ok.then_some(sign)
}

/// [`sign_of`] for a railway track only ("Gleis 2", "Bahnsteig Gleis 2", "Gl. 2").
/// Where the registry names the track, that overrides feed-specific platform codes.
pub(crate) fn track_of(name: &str) -> Option<&str> {
    sign_of(name).filter(|_| strip_track_lead(name).starts_with("Gl"))
}

// ---- Town names and town-prefixed station names

/// Words after which a town's name is no longer its core: "Frankfurt *am* Main", "Neustadt *an der* Weinstraße".
const SMALL: &[&str] = &["am", "an", "auf", "bei", "im", "in", "ob", "vor", "vorm", "zu", "zum", "zur", "unter", "über", "a", "b", "i", "v", "d"];
/// A name beginning with another town's name says a town when that town's stops lie within this distance …
const OTHER_TOWN_M: f32 = 10_000.0;
/// … or this distance for a town with at least [`BIG_TOWN`] stops.
const BIG_TOWN_M: f32 = 20_000.0;
const BIG_TOWN: u32 = 100;

/// The town of a station as the registry writes it, without what follows a comma: "Suhl, Stadt" -> "Suhl"; "-" -> "".
pub(crate) fn town_name(municipality: &str) -> &str {
    let t = municipality.split(',').next().unwrap_or("").trim();
    if t.chars().any(char::is_alphabetic) {
        t
    } else {
        ""
    }
}

/// Core words of a town's name ("Frankfurt am Main" -> ["Frankfurt"], "Ellwangen (Jagst)" -> ["Ellwangen"]).
fn core(town: &str) -> Vec<String> {
    let t = town.split(',').next().unwrap_or("");
    let mut plain = String::with_capacity(t.len());
    let mut depth = 0i32;
    for c in t.chars() {
        match c {
            '(' => depth += 1,
            ')' => depth = (depth - 1).max(0),
            c if depth == 0 => plain.push(c),
            _ => plain.push(' '),
        }
    }
    let mut out = Vec::new();
    for tok in plain.split('/').next().unwrap_or("").split_whitespace() {
        let low = tok.to_lowercase();
        let abbreviation = low.ends_with('.') && low.chars().count() <= 5 && low != "st.";
        if !out.is_empty() && (SMALL.contains(&low.as_str()) || abbreviation) {
            break;
        }
        out.push(tok.to_string());
    }
    out
}

/// Normalized form for matching towns in station names (`normalize`, with `"sankt"` -> `"st"`).
fn plain(s: &str) -> String {
    normalize(s).split(' ').filter(|w| !w.is_empty()).map(|w| if w == "sankt" { "st" } else { w }).collect::<Vec<_>>().join(" ")
}

/// Lookup phrase for [`Zhv::towns_named`]: [`core`] passed through [`plain`].
pub(crate) fn town_phrase(town: &str) -> String {
    plain(&core(town).join(" "))
}

fn has_words(padded: &str, words: &str) -> bool {
    !words.is_empty() && padded.contains(&format!(" {words} "))
}

fn is_subseq(a: &str, b: &str) -> bool {
    let mut it = b.chars();
    a.chars().all(|c| it.any(|x| x == c))
}

/// Whether `name` already says which town it is in (whole words, multi-word last word / hyphen part >= 5 chars,
/// dot abbreviation or leading `XX-` code, or leading nearby town name).
pub(crate) fn says_town(name: &str, town: &str, at: LatLon, reg: &Zhv) -> bool {
    let core = core(town);
    let phrase = plain(&core.join(" "));
    if phrase.is_empty() {
        return true;
    }
    let n = format!(" {} ", plain(name));
    if has_words(&n, &phrase) {
        return true;
    }
    let words: Vec<&str> = phrase.split(' ').collect();
    let parts: Vec<String> = if core.iter().any(|t| t.contains('-')) {
        core.iter().flat_map(|t| t.split('-')).map(plain).filter(|p| !p.is_empty()).collect()
    } else {
        Vec::new()
    };
    let long = |w: &str| w.chars().count() >= 5;
    if words.len() > 1 && long(words[words.len() - 1]) && has_words(&n, words[words.len() - 1]) {
        return true;
    }
    if parts.iter().any(|p| long(p) && has_words(&n, p)) {
        return true;
    }
    let all: Vec<&str> = words.iter().copied().chain(parts.iter().map(String::as_str)).collect();
    let chars: Vec<(usize, char)> = name.char_indices().collect();
    let mut i = 0;
    while i < chars.len() {
        if !chars[i].1.is_alphabetic() {
            i += 1;
            continue;
        }
        let from = i;
        while i < chars.len() && chars[i].1.is_alphabetic() {
            i += 1;
        }
        let stop = chars.get(i).map(|c| c.1);
        let run = &name[chars[from].0..chars.get(i).map_or(name.len(), |c| c.0)];
        let a = plain(run);
        let len = i - from;
        if stop == Some('.') && len >= 3 {
            let first = from == 0;
            if all.iter().any(|w| long(w) && a.len() < w.len() && (w.starts_with(&a) || (first && a.chars().next() == w.chars().next() && is_subseq(&a, w)))) {
                return true;
            }
        }
        if from == 0 && stop == Some('-') && (2..=3).contains(&len) && chars[0].1.is_uppercase() && chars.get(i + 1).is_some_and(|c| c.1.is_uppercase()) {
            let joined: String = phrase.chars().filter(|&c| c != ' ').collect();
            if a.chars().next() == joined.chars().next() && is_subseq(&a, &joined) {
                return true;
            }
        }
    }
    if !at.is_none() {
        let w: Vec<&str> = n.split(' ').filter(|w| !w.is_empty()).collect();
        for k in (1..=3usize.min(w.len())).rev() {
            let towns = reg.towns_named(&w[..k].join(" "));
            if !towns.is_empty() {
                return towns.iter().any(|&(middle, stops)| {
                    let d = middle.dist_m(&at);
                    d <= OTHER_TOWN_M || (d <= BIG_TOWN_M && stops >= BIG_TOWN)
                });
            }
        }
    }
    false
}

/// Station name to display when the feed's name omits `town` (`None`: keep as written).
/// When `registered` (from a registry whose names put the place in front) already says the town, prefer it over `"{town} {name}"`.
pub(crate) fn shown_name(name: &str, town: &str, at: LatLon, reg: &Zhv, registered: Option<&str>) -> Option<String> {
    if town.is_empty() || name.is_empty() || says_town(name, town, at, reg) {
        return None;
    }
    match registered.map(str::trim) {
        Some(r) if !r.is_empty() && r != name && says_town(r, town, at, reg) => Some(r.to_string()),
        _ => Some(format!("{town} {name}")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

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

    #[test]
    fn tracks() {
        for (name, track) in [
            ("Gleis 2", Some("2")),
            ("Bahnsteig Gleis 3a", Some("3a")),
            ("Gl. 1", Some("1")),
            ("Steig 2", None),
            ("Bussteig 4", None),
            ("Pos. 3", None),
            ("2", None),
            ("Bahnsteig 7+8", None),
        ] {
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
        assert_eq!(p.1, "Gleis 7");
        assert!((p.0.unwrap().lat_deg() - 53.083354).abs() < 1e-6);
        assert_eq!(z.point("de:04011:13927::8").unwrap().0, None);
        assert_eq!(z.station("de:04011:13927").unwrap().0, "Bremen Hbf");
        assert_eq!(z.quays_named("de:04011:13927", "7").len(), 1);
        assert!(z.point("de:04011:13927:7").is_none(), "an area is no boarding point");
        assert!(z.has_tracks("de:04011:13927") && !z.has_tracks("de:04011:1"));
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
        assert_eq!((z.len(), z.source, z.names_say_place), (3, PosSource::Feed, true));
        assert_eq!(z.station("at:42:3642").unwrap().0, "Klagenfurt Hauptbahnhof");
        assert!(z.station("ch:23026:6").is_none() && z.point("ch:23026:6:0:1").is_none());
        let p = z.point("at:42:3642:0:3").unwrap().0.unwrap();
        assert!((p.lat_deg() - 46.6157273).abs() < 1e-5 && (p.lon_deg() - 14.3106655).abs() < 1e-5);
        assert_eq!((z.has_tracks("at:42:3642"), z.has_tracks("at:45:54364")), (true, false));
        assert_eq!((z.town("at:42:3642"), z.town("at:45:54364"), z.town("ch:23026:6")), (Some("Klagenfurt"), Some("Schüttdorf"), None));
        assert_eq!(z.towns_named(&town_phrase("Schüttdorf")).len(), 2);
    }

    #[test]
    fn austrias_railway_numbers() {
        let nums = "FID,stg_id,stg_name,stg_globid,extids_obb,stg_x\n\
            a,1,Salzburg Hbf,at:45:50002:0:1,8100002,13.04\n\
            b,2,Salzburg Hbf,at:45:50002:0:3,8100002,13.04\n\
            c,3,Wien Hauptbahnhof,at:49:1349:0:1,1290401,16.37\n\
            d,4,Wien Hauptbahnhof,at:49:1349:0:8,0904021,16.37\n\
            e,5,Grenze,at:48:1:0:1,8000105,9.0\n\
            f,6,Zwei,at:48:466:0:1,8101950,9.0\n\
            g,7,Zwei,at:48:466:0:2,8101907,9.0\n\
            h,8,Ohne,at:48:7:0:1,,9.0\n";
        assert_eq!(Zhv::numbers_at(nums.as_bytes()).unwrap().into_iter().collect::<Vec<_>>(), [("at:45:50002".to_string(), 8100002)]);
        assert!(Zhv::numbers_at(b"stg_globid\nat:1:2:0:1\n").is_err(), "without extids_obb");
    }

    #[test]
    fn cores() {
        for (town, c) in [
            ("Frankfurt am Main", "frankfurt"),
            ("Bad Homburg v. d. Höhe", "bad homburg"),
            ("Neumarkt i.d. OPf.", "neumarkt"),
            ("Schöneck/Vogtl.", "schoneck"),
            ("Ellwangen (Jagst)", "ellwangen"),
            ("Hohe Börde", "hohe borde"),
            ("Villingen-Schwenningen", "villingen schwenningen"),
            ("Leinefelde-Worbis, Stadt", "leinefelde worbis"),
            ("St. Georgen im Schwarzwald", "st georgen"),
            ("Sankt Augustin", "st augustin"),
            ("Rottenburg a.d. Laaber", "rottenburg"),
        ] {
            assert_eq!(town_phrase(town), c, "{town}");
        }
        assert_eq!((town_name("Suhl, Stadt"), town_name("-"), town_name(" Stuttgart ")), ("Suhl", "", "Stuttgart"));
    }

    #[test]
    fn the_town_in_a_name() {
        let mut reg = Zhv::default();
        for (i, (ph, lat, lon, n)) in [("gottingen", 51.53, 9.93, 291), ("berlin", 51.40, 9.93, 3148), ("berg", 51.38, 9.93, 12), ("berg", 48.0, 11.0, 30)].into_iter().enumerate() {
            reg.towns.push((ph.into(), LatLon::from_deg(lat, lon), n));
            reg.towns_by_phrase.entry(ph.into()).or_default().push(i as u32);
        }
        let at = LatLon::from_deg(51.53, 9.90);
        for (name, town, says) in [
            ("Hauptbahnhof", "Stuttgart", false),
            ("Stuttgart-Vaihingen", "Stuttgart", true),
            ("Stuttgarter Straße", "Stuttgart", false),
            ("Frankfurt (Main) Hbf", "Frankfurt am Main", true),
            ("Am Main", "Frankfurt am Main", false),
            ("Homburg Bahnhof", "Bad Homburg v. d. Höhe", true),
            ("Schwenningen Bahnhof", "Villingen-Schwenningen", true),
            ("Bergstraße", "Berg", false),
            ("Sindelf. Mercedes-Benz Hst. D", "Sindelfingen", true),
            ("Riedhof (b. Seubersd.)", "Seubersdorf i.d. OPf.", true),
            ("Lüd., Brügge", "Lüdenscheid", true),
            ("MA-Friedrichsfeld, Südbahnhof", "Mannheim", true),
            ("RW-Wiedenbrück, Hellingrottstraße", "Rheda-Wiedenbrück", true),
            ("S-Bahnhof", "Stuttgart", false),
            ("E-Werk", "Erlangen", false),
            ("Abzw. Gewerbegebiet", "Abtsgmünd", false),
            ("Kirchohsen, Hauptstraße", "Emmerthal", false),
            ("St. Georgen Bahnhof", "Sankt Georgen im Schwarzwald", true),
            ("Göttingen Siekanger", "Rosdorf", true),
            ("Berlin, Lichtenrader Chaussee", "Rosdorf", true),
            ("Berg, Siedlung", "Rosdorf", false),
        ] {
            assert_eq!(says_town(name, town, at, &reg), says, "{name} in {town}");
        }
        let empty = Zhv::default();
        for (name, town, registered, want) in [
            ("Hauptbahnhof", "Stuttgart", None, Some("Stuttgart Hauptbahnhof")),
            ("Karlsplatz", "Wien", None, Some("Wien Karlsplatz")),
            ("Wien Hbf", "Wien", None, None),
            ("Dorf", "", None, None),
            ("Altlenzing Starzing", "Alt-Lenzing", Some("Alt-Lenzing Starzing"), Some("Alt-Lenzing Starzing")),
            ("Aßmayergasse", "Wien", Some("Wien Aßmayergasse"), Some("Wien Aßmayergasse")),
            ("Aßmayergasse", "Wien", Some("Aßmayergasse"), Some("Wien Aßmayergasse")),
            ("Wien Karlsplatz", "Wien", Some("Wien Karlsplatz U"), None),
        ] {
            assert_eq!(shown_name(name, town, at, &empty, registered).as_deref(), want);
        }
    }
}
