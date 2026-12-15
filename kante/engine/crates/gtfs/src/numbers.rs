//! The stations' railway numbers (EVA, IBNR: `8000105` for Frankfurt (Main) Hbf, `8103000` for Wien Hbf), which
//! ticket and timetable links take, into `Timetable::station_numbers` once the feeds are one timetable.
//!
//! They come from the station registries of the region table (`kante_core::region::Region::registries`) of the
//! formats below, in the table's order: the first that has a station's number gives it, and a number one station
//! has is given to no other. A Swiss station's number is in its id (its SLOID), so Switzerland lists none, and the
//! timetable of Switzerland alone has no numbers.
//!
//! - `netex-openstation`: DB InfraGO's OpenStation ([`crate::openstation`]), by station key (DHID);
//! - `mvo-stops`: Austria's stop register, its quays' `extids_obb` where they are railway numbers
//!   ([`crate::registry::Zhv::numbers_at`]), by station key;
//! - `wikidata-ibnr`: Wikidata's IBNR (P954) of the country's stations (`kante/scripts/wikidata.py ibnr`), by place
//!   and name ([`by_place`]).
//!
//! Every number is one of the station's own country (`kante_core::uic_country`: 80 Germany, 81 Austria).

use crate::join::stations::words;
use crate::{openstation, registry::Zhv, zipio};
use anyhow::{Context, Result};
use kante_core::{LatLon, Mode, StationIdx, Timetable};
use rustc_hash::FxHashMap;
use std::fmt;
use std::path::{Path, PathBuf};

/// An entry of Wikidata's is the station's when it is this close to it …
pub(crate) const PLACE_M: f32 = 300.0;

/// A source of railway numbers: a line of a region's registries.
#[derive(Clone, Debug)]
pub struct NumberSource {
    /// `Source::id`: "openstation", "ibnr".
    pub id: String,
    /// `Source::format`.
    pub format: &'static str,
    pub path: PathBuf,
    /// The region's countries: whose stations it numbers.
    pub countries: Vec<[u8; 2]>,
}

/// The formats this reads.
const FORMATS: [&str; 3] = ["netex-openstation", "mvo-stops", "wikidata-ibnr"];

/// The sources of `regions` under the data directory `data`, in the table's order, and a line for each that is not
/// there (none is required: the stations are then without numbers).
pub fn number_sources(data: &Path, regions: &[&kante_core::region::Region]) -> (Vec<NumberSource>, Vec<String>) {
    let (mut out, mut missing) = (Vec::new(), Vec::new());
    for r in regions {
        for s in r.registries.iter().filter(|s| FORMATS.contains(&s.format)) {
            let path = data.join(s.path);
            if !path.exists() {
                missing.push(format!("station numbers {} ({}): not at {}; its stations have none from it", s.id, r.id, s.path));
                continue;
            }
            let countries = r.countries.iter().filter(|c| c.len() == 2).map(|c| [c.as_bytes()[0], c.as_bytes()[1]]).collect();
            out.push(NumberSource { id: s.id.to_string(), format: s.format, path, countries });
        }
    }
    (out, missing)
}

/// An entry of Wikidata's: a station item's IBNR, where it is, and its name.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Entry {
    pub number: u32,
    pub pos: LatLon,
    pub name: String,
}

/// `ibnr.tsv` as `kante/scripts/wikidata.py ibnr` writes it: a header, then `qid`, `ibnr`, `lat`, `lon`, `name`,
/// tab-separated. A line that is not one is left out.
pub(crate) fn read_ibnr(text: &str) -> Vec<Entry> {
    let mut lines = text.lines();
    let Some(head) = lines.next() else { return Vec::new() };
    let cols: Vec<&str> = head.split('\t').collect();
    let col = |n: &str| cols.iter().position(|c| *c == n);
    let (Some(c_n), Some(c_lat), Some(c_lon), Some(c_name)) = (col("ibnr"), col("lat"), col("lon"), col("name")) else { return Vec::new() };
    lines
        .filter_map(|l| {
            let f: Vec<&str> = l.split('\t').collect();
            let number = f.get(c_n)?.parse::<u32>().ok()?;
            let (lat, lon) = (f.get(c_lat)?.parse::<f64>().ok()?, f.get(c_lon)?.parse::<f64>().ok()?);
            let name = f.get(c_name)?.trim();
            ((-90.0..=90.0).contains(&lat) && (-180.0..=180.0).contains(&lon) && !name.is_empty()).then(|| Entry { number, pos: LatLon::from_deg(lat, lon), name: name.to_string() })
        })
        .collect()
}

/// What the numbers step did.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct NumbersReport {
    /// Per source, in order: its id and how many stations it gave a number.
    pub given: Vec<(String, u64)>,
    /// Per country of a source: its stations with tracks (trains call there), and how many of them have a number.
    pub with_tracks: Vec<([u8; 2], u64, u64)>,
}

impl fmt::Display for NumbersReport {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let given: Vec<String> = self.given.iter().map(|(id, n)| format!("{n} from {id}")).collect();
        write!(f, "station numbers: {}", if given.is_empty() { "none".into() } else { given.join(", ") })?;
        for (c, all, have) in &self.with_tracks {
            write!(f, "; {}: {have} of {all} stations with tracks have one, {} none", String::from_utf8_lossy(c), all - have)?;
        }
        Ok(())
    }
}

/// Whether trains call at station `st`.
fn has_tracks(tt: &Timetable, st: StationIdx) -> bool {
    tt.stations[st as usize].modes & (Mode::Rail.bit() | Mode::RackRail.bit()) != 0
}

/// Gives the timetable's stations their numbers from `sources` (in their order); `Timetable::station_numbers` stays
/// empty where none has one.
pub fn apply(tt: &mut Timetable, sources: &[NumberSource]) -> Result<NumbersReport> {
    let n = tt.stations.len();
    let mut numbers = vec![0u32; n];
    let mut used: rustc_hash::FxHashSet<u32> = Default::default();
    let mut rep = NumbersReport::default();
    for s in sources {
        let country_of = |st: usize| tt.station_country.get(st).copied().unwrap_or_default();
        let ours = |st: usize| s.countries.contains(&country_of(st));
        let found: Vec<(usize, u32)> = match s.format {
            "netex-openstation" | "mvo-stops" => {
                let by_key = if s.format == "mvo-stops" {
                    Zhv::numbers_at(&zipio::read_path(&s.path, "steige.csv")?).with_context(|| format!("{}", s.path.display()))?
                } else {
                    openstation::read(&s.path)?
                };
                (0..n).filter(|&st| ours(st)).filter_map(|st| by_key.get(tt.station_key(st as StationIdx)).map(|&k| (st, k))).collect()
            }
            "wikidata-ibnr" => {
                let text = std::fs::read_to_string(&s.path).with_context(|| format!("read {}", s.path.display()))?;
                let open: Vec<usize> = (0..n).filter(|&st| ours(st) && numbers[st] == 0 && has_tracks(tt, st as StationIdx)).collect();
                by_place(tt, &open, &read_ibnr(&text))
            }
            other => anyhow::bail!("station numbers {}: no reader of the format {other:?}", s.id),
        };
        let mut given = 0;
        for (st, k) in found {
            if numbers[st] == 0 && kante_core::uic_country(k) == country_of(st) && used.insert(k) {
                numbers[st] = k;
                given += 1;
            }
        }
        rep.given.push((s.id.clone(), given));
    }
    let mut countries: Vec<[u8; 2]> = sources.iter().flat_map(|s| s.countries.iter().copied()).collect();
    countries.dedup();
    for c in countries {
        let tracks: Vec<usize> = (0..n).filter(|&st| tt.station_country.get(st) == Some(&c) && has_tracks(tt, st as StationIdx)).collect();
        rep.with_tracks.push((c, tracks.len() as u64, tracks.iter().filter(|&&st| numbers[st] != 0).count() as u64));
    }
    tt.station_numbers = if numbers.iter().any(|&k| k != 0) { numbers.into() } else { Default::default() };
    Ok(rep)
}

/// A name's words as two names are compared ([`words`]), without the word that says it is a station.
fn name_words(name: &str) -> Vec<String> {
    words(name).into_iter().filter(|w| w != "bf").collect()
}

/// Whether two names name one station: every word of the one with fewer is in the other ("Linz Hauptbahnhof" and
/// "Linz/Donau Hbf", "Wien Meidling" and "Wien Meidling Bahnhof").
fn same_name(a: &[String], b: &[String]) -> bool {
    let (short, long) = if a.len() <= b.len() { (a, b) } else { (b, a) };
    !short.is_empty() && short.iter().all(|w| long.contains(w))
}

/// Wikidata's entries to stations `open` (by index into `tt.stations`): an entry is a station's when it is within
/// [`PLACE_M`] of it and names it, and of no other such station. Where entries with different numbers are one
/// station's, the nearest gives it (Wikidata has Vienna's S-Bahn station Südtiroler Platz, 8101590, under the name
/// "Wien Hauptbahnhof" too, 128 m from the station, whose own item, 8103000, is 102 m from it); two as near give
/// none.
pub(crate) fn by_place(tt: &Timetable, open: &[usize], entries: &[Entry]) -> Vec<(usize, u32)> {
    // the open stations by latitude, to look at only those within the distance
    let mut by_lat: Vec<(i32, usize)> = open.iter().map(|&st| (tt.stations[st].pos.lat, st)).filter(|p| p.0 != i32::MIN).collect();
    by_lat.sort_unstable();
    let window = (PLACE_M as f64 / kante_core::geo::M_PER_DEG_LAT * 1e7).ceil() as i32 + 1;
    let names: FxHashMap<usize, Vec<String>> = by_lat.iter().map(|&(_, st)| (st, name_words(tt.station_name(st as StationIdx)))).collect();
    let mut got: FxHashMap<usize, (f32, u32)> = FxHashMap::default();
    for e in entries {
        let lo = by_lat.partition_point(|p| p.0 < e.pos.lat.saturating_sub(window));
        let words = name_words(&e.name);
        let mut hits = by_lat[lo..].iter().take_while(|p| p.0 <= e.pos.lat.saturating_add(window)).map(|p| p.1).filter(|&st| tt.stations[st].pos.dist_m(&e.pos) <= PLACE_M && same_name(&names[&st], &words));
        let (Some(st), None) = (hits.next(), hits.next()) else { continue };
        let d = tt.stations[st].pos.dist_m(&e.pos);
        let g = got.entry(st).or_insert((d, e.number));
        if d < g.0 {
            *g = (d, e.number);
        } else if d == g.0 && g.1 != e.number {
            g.1 = 0;
        }
    }
    let mut out: Vec<(usize, u32)> = got.into_iter().filter(|g| g.1 .1 != 0).map(|(st, (_, k))| (st, k)).collect();
    out.sort_unstable();
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use kante_core::Station;

    /// A timetable of these stations: name, place, country, key, trains call there.
    fn tt(stations: &[(&str, f64, f64, &[u8; 2], &str, bool)]) -> Timetable {
        let mut tt = Timetable::default();
        let mut strs: Vec<&str> = Vec::new();
        for (i, s) in stations.iter().enumerate() {
            strs.push(s.0);
            let modes = if s.5 { Mode::Rail.bit() } else { Mode::Bus.bit() };
            tt.stations.push(Station { gtfs_id: 0, name: i as u32, pos: LatLon::from_deg(s.1, s.2), didok: 0, weight: 1, modes, pad: 0 });
        }
        tt.meta_strings = strs.into_iter().collect();
        tt.station_country = stations.iter().map(|s| *s.3).collect::<Vec<_>>().into();
        tt.station_keys = stations.iter().map(|s| s.4).collect();
        tt
    }

    fn entry(number: u32, lat: f64, lon: f64, name: &str) -> Entry {
        Entry { number, pos: LatLon::from_deg(lat, lon), name: name.into() }
    }

    #[test]
    fn reads_the_tsv_as_the_script_writes_it() {
        let text = "qid\tibnr\tlat\tlon\tname\nQ165368\t8103000\t48.185\t16.376\tWien Hauptbahnhof\nQ1\tx\t1\t2\tbad\nQ2\t8100002\t47.81\t13.04\t\n";
        assert_eq!(read_ibnr(text), [entry(8103000, 48.185, 16.376, "Wien Hauptbahnhof")]);
        assert!(read_ibnr("").is_empty() && read_ibnr("qid\tother\n").is_empty());
    }

    /// By place and name: the station with tracks that names it and is close; not one that is too far, of another
    /// name, or one of two that would both fit.
    #[test]
    fn wikidata_by_place_and_name() {
        let t = tt(&[
            ("Wien Hbf", 48.1852, 16.3764, b"at", "at:49:1349", true),
            ("Linz/Donau Hbf", 48.2901, 14.2913, b"at", "at:44:2", true),
            ("Graz Hbf", 47.0727, 15.4176, b"at", "at:46:3", true),
            ("Ort Bahnhof", 47.5, 13.0, b"at", "at:45:4", true),
            ("Ort Bahnhof", 47.5005, 13.0, b"at", "at:45:5", true),
        ]);
        let open = [0, 1, 2, 3, 4];
        let got = by_place(&t, &open, &[
            entry(8103000, 48.1850, 16.3770, "Wien Hauptbahnhof"),
            entry(8100013, 48.2903, 14.2918, "Linz Hauptbahnhof"),
            // 1.1 km off
            entry(8100173, 47.0827, 15.4176, "Graz Hauptbahnhof"),
            // two stations fit
            entry(8100999, 47.5002, 13.0, "Ort"),
        ]);
        assert_eq!(got, [(0, 8103000), (1, 8100013)]);
        // another name at the place
        assert!(by_place(&t, &open, &[entry(8100001, 48.1850, 16.3770, "Wien Meidling")]).is_empty());
        // two entries, two numbers, one station: the nearer's (as Wikidata has Wien Hbf); none when as near
        let both = [entry(8101590, 48.1860, 16.3750, "Wien Hauptbahnhof"), entry(8103000, 48.1850, 16.3778, "Wien Hauptbahnhof")];
        assert_eq!(by_place(&t, &[0], &both), [(0, 8103000)]);
        assert!(by_place(&t, &[0], &[entry(8103000, 48.185, 16.376, "Wien Hbf"), entry(8103001, 48.185, 16.376, "Wien Hauptbahnhof")]).is_empty());
    }

    /// The sources in order, the first giving a station its number; a number of another country, a number given
    /// already and a station of another country are left out; without numbers the timetable has none.
    #[test]
    fn sources_in_order() {
        let dir = std::env::temp_dir().join(format!("kante-numbers-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let wd = dir.join("ibnr.tsv");
        std::fs::write(&wd, "qid\tibnr\tlat\tlon\tname\nQ1\t8000105\t50.107\t8.663\tFrankfurt (Main) Hauptbahnhof\nQ2\t8000999\t50.0\t8.0\tDorf\nQ3\t8500010\t52.0\t8.0\tGrenze\nQ4\t8000105\t51.0\t8.0\tAnders\n").unwrap();
        let mut t = tt(&[
            ("Frankfurt (Main) Hbf", 50.107, 8.663, b"de", "de:06412:10", true),
            ("Dorf Bahnhof", 50.0, 8.0, b"de", "de:1:2", true),
            ("Dorf Busbahnhof", 50.0, 8.0005, b"de", "de:1:3", false),
            ("Grenze", 52.0, 8.0, b"de", "de:1:4", true),
            ("Anders", 51.0, 8.0, b"de", "de:1:5", true),
            ("Bern", 46.949, 7.439, b"ch", "ch:1:sloid:7000", true),
        ]);
        let src = |id: &str, format: &'static str, path: &Path| NumberSource { id: id.into(), format, path: path.into(), countries: vec![*b"de"] };
        let mut rep = apply(&mut t, &[src("ibnr", "wikidata-ibnr", &wd)]).unwrap();
        assert_eq!(t.station_numbers.to_vec(), [8000105, 8000999, 0, 0, 0, 0]);
        assert_eq!((t.station_number(0), t.station_number(5)), (8000105, 0));
        assert_eq!(rep.given, [("ibnr".to_string(), 2)]);
        assert_eq!(rep.with_tracks, [(*b"de", 4, 2)]);
        assert!(rep.to_string().contains("de: 2 of 4 stations with tracks have one, 2 none"), "{rep}");
        rep = apply(&mut t, &[]).unwrap();
        assert!(t.station_numbers.is_empty() && rep.given.is_empty());
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// The region table's sources of numbers: Germany's and Austria's, in order; none of Switzerland's.
    #[test]
    fn the_tables_sources() {
        use kante_core::region;
        let (all, missing) = number_sources(Path::new("/nowhere"), &region::parse("ch,de,at").unwrap());
        assert!(all.is_empty());
        let ids: Vec<&str> = missing.iter().map(|m| m.split(' ').nth(2).unwrap()).collect();
        assert_eq!(ids, ["openstation", "ibnr", "mvo-stops", "ibnr"]);
        assert!(number_sources(Path::new("/nowhere"), &region::parse("ch").unwrap()).1.is_empty());
    }
}
