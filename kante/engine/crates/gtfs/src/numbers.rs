//! Populates `Timetable::station_numbers` with same-country railway EVA/IBNR numbers (`uic_country`: 80=DE, 81=AT)
//! in region-table priority order (first wins, unique per station): `netex-openstation` (DB InfraGO NeTEx by DHID),
//! `mvo-stops` (Austria `extids_obb` by IFOPT), and `wikidata-ibnr` (`ibnr.tsv` matched by place <= [`PLACE_M`] and name).

use crate::infra::{xml_attr, xml_walk, XmlEv};
use crate::join::stations::words;
use crate::{registry::{put_unique, Zhv}, zipio};
use anyhow::{Context, Result};
use kante_core::{LatLon, Mode, StationIdx, Timetable};
use rustc_hash::FxHashMap;
use std::fmt;
use std::io::BufRead;
use std::path::{Path, PathBuf};

pub(crate) const PLACE_M: f32 = 300.0;
const FORMATS: [&str; 3] = ["netex-openstation", "mvo-stops", "wikidata-ibnr"];

#[derive(Clone, Debug)]
pub struct NumberSource { pub id: String, pub format: &'static str, pub path: PathBuf, pub countries: Vec<[u8; 2]> }

/// Resolves optional station-number registries of `regions` under `data` in table order, plus notes for missing files.
pub fn number_sources(data: &Path, regions: &[&kante_core::region::Region]) -> (Vec<NumberSource>, Vec<String>) {
    let (mut out, mut missing) = (Vec::new(), Vec::new());
    for r in regions {
        for s in r.registries.iter().filter(|s| FORMATS.contains(&s.format)) {
            let path = data.join(s.path);
            if path.exists() {
                let countries = r.countries.iter().filter(|c| c.len() == 2).map(|c| [c.as_bytes()[0], c.as_bytes()[1]]).collect();
                out.push(NumberSource { id: s.id.into(), format: s.format, path, countries });
            } else {
                missing.push(format!("station numbers {} ({}): not at {}; its stations have none from it", s.id, r.id, s.path));
            }
        }
    }
    (out, missing)
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Entry { pub number: u32, pub pos: LatLon, pub name: String }

/// Parses `ibnr.tsv` (`qid`, `ibnr`, `lat`, `lon`, `name`), skipping malformed rows.
pub(crate) fn read_ibnr(text: &str) -> Vec<Entry> {
    let mut lines = text.lines();
    let cols: Vec<&str> = lines.next().unwrap_or("").split('\t').collect();
    let col = |n: &str| cols.iter().position(|c| *c == n);
    let (Some(c_n), Some(c_lat), Some(c_lon), Some(c_name)) = (col("ibnr"), col("lat"), col("lon"), col("name")) else { return Vec::new() };
    lines.filter_map(|l| {
        let f: Vec<&str> = l.split('\t').collect();
        let (number, lat, lon, name) = (f.get(c_n)?.parse().ok()?, f.get(c_lat)?.parse::<f64>().ok()?, f.get(c_lon)?.parse::<f64>().ok()?, f.get(c_name)?.trim());
        ((-90.0..=90.0).contains(&lat) && (-180.0..=180.0).contains(&lon) && !name.is_empty()).then(|| Entry { number, pos: LatLon::from_deg(lat, lon), name: name.into() })
    }).collect()
}

/// Parses DB InfraGO OpenStation NeTEx XML (`StopPlace` `id="dhid:…"` -> first own `keyList/KeyValue[Key=EVA]`; format changes 2027-04-01).
fn parse_openstation<R: BufRead>(r: R) -> Result<FxHashMap<String, u32>> {
    let (mut key, mut station, mut out) = (String::new(), None::<(usize, String, u32)>, FxHashMap::default());
    xml_walk(r, |path, ev| match ev {
        XmlEv::Start("StopPlace", e, false) if station.is_none() => {
            let k = xml_attr(e, "id").strip_prefix("dhid:").map(|v| kante_core::station_key_of(v, 0).0).unwrap_or_default();
            station = Some((path.len(), k, 0));
        }
        XmlEv::End(text) => {
            let n = path.len();
            if let Some((d, _, num)) = station.as_mut() {
                let own = n == *d + 4 && path[*d + 1] == "keyList" && path[*d + 2] == "KeyValue";
                if own && path[n - 1] == "Key" { key = text.trim().into(); }
                else if own && path[n - 1] == "Value" && key == "EVA" && *num == 0 { *num = text.trim().parse().unwrap_or(0); }
                else if n == *d + 3 && path[n - 1] == "KeyValue" { key.clear(); }
            }
            if station.as_ref().is_some_and(|s| s.0 + 1 == n) {
                let (_, k, num) = station.take().expect("checked");
                if !k.is_empty() && num != 0 { put_unique(&mut out, k, num); }
            }
        }
        _ => {}
    })?;
    out.retain(|_, n| *n != 0);
    Ok(out)
}

fn read_openstation(path: &Path) -> Result<FxHashMap<String, u32>> {
    let f = std::fs::File::open(path).with_context(|| format!("open {}", path.display()))?;
    parse_openstation(std::io::BufReader::with_capacity(1 << 16, flate2::read::MultiGzDecoder::new(f))).with_context(|| format!("{}", path.display()))
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct NumbersReport { pub given: Vec<(String, u64)>, pub with_tracks: Vec<([u8; 2], u64, u64)> }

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

fn has_tracks(tt: &Timetable, st: StationIdx) -> bool { tt.stations[st as usize].modes & (Mode::Rail.bit() | Mode::RackRail.bit()) != 0 }

/// Populates `tt.station_numbers` from `sources` in priority order (leaves it empty if none assigned).
pub fn apply(tt: &mut Timetable, sources: &[NumberSource]) -> Result<NumbersReport> {
    let (n, mut numbers, mut used, mut rep) = (tt.stations.len(), vec![0u32; tt.stations.len()], rustc_hash::FxHashSet::default(), NumbersReport::default());
    for s in sources {
        let (country_of, ours) = (|st: usize| tt.station_country.get(st).copied().unwrap_or_default(), |st: usize| s.countries.contains(&tt.station_country.get(st).copied().unwrap_or_default()));
        let found: Vec<(usize, u32)> = match s.format {
            "netex-openstation" | "mvo-stops" => {
                let by_key = if s.format == "mvo-stops" {
                    Zhv::numbers_at(&zipio::read_path(&s.path, "steige.csv")?).with_context(|| format!("{}", s.path.display()))?
                } else { read_openstation(&s.path)? };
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
            if numbers[st] == 0 && kante_core::uic_country(k) == country_of(st) && used.insert(k) { numbers[st] = k; given += 1; }
        }
        rep.given.push((s.id.clone(), given));
    }
    let mut countries: Vec<[u8; 2]> = sources.iter().flat_map(|s| s.countries.iter().copied()).collect();
    countries.dedup();
    for c in countries {
        let (mut all, mut have) = (0u64, 0u64);
        for st in (0..n).filter(|&st| tt.station_country.get(st) == Some(&c) && has_tracks(tt, st as StationIdx)) { all += 1; have += (numbers[st] != 0) as u64; }
        rep.with_tracks.push((c, all, have));
    }
    tt.station_numbers = if numbers.iter().any(|&k| k != 0) { numbers.into() } else { Default::default() };
    Ok(rep)
}

fn name_words(name: &str) -> Vec<String> { words(name).into_iter().filter(|w| w != "bf").collect() }
fn same_name(a: &[String], b: &[String]) -> bool {
    let (short, long) = if a.len() <= b.len() { (a, b) } else { (b, a) };
    !short.is_empty() && short.iter().all(|w| long.contains(w))
}

/// Matches Wikidata `entries` uniquely to `open` stations within [`PLACE_M`] and matching name words (nearest wins on conflict; tie drops).
pub(crate) fn by_place(tt: &Timetable, open: &[usize], entries: &[Entry]) -> Vec<(usize, u32)> {
    let mut by_lat: Vec<(i32, usize)> = open.iter().map(|&st| (tt.stations[st].pos.lat, st)).filter(|p| p.0 != i32::MIN).collect();
    by_lat.sort_unstable();
    let window = (PLACE_M as f64 / kante_core::geo::M_PER_DEG_LAT * 1e7).ceil() as i32 + 1;
    let names: FxHashMap<usize, Vec<String>> = by_lat.iter().map(|&(_, st)| (st, name_words(tt.station_name(st as StationIdx)))).collect();
    let mut got: FxHashMap<usize, (f32, u32)> = FxHashMap::default();
    for e in entries {
        let (lo, w) = (by_lat.partition_point(|p| p.0 < e.pos.lat.saturating_sub(window)), name_words(&e.name));
        let mut hits = by_lat[lo..].iter().take_while(|p| p.0 <= e.pos.lat.saturating_add(window)).map(|p| p.1).filter(|&st| tt.stations[st].pos.dist_m(&e.pos) <= PLACE_M && same_name(&names[&st], &w));
        let (Some(st), None) = (hits.next(), hits.next()) else { continue };
        let d = tt.stations[st].pos.dist_m(&e.pos);
        let g = got.entry(st).or_insert((d, e.number));
        if d < g.0 { *g = (d, e.number); } else if d == g.0 && g.1 != e.number { g.1 = 0; }
    }
    let mut out: Vec<(usize, u32)> = got.into_iter().filter(|g| g.1 .1 != 0).map(|(st, (_, k))| (st, k)).collect();
    out.sort_unstable();
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testutil::TempDir;
    use kante_core::Station;

    fn tt(stations: &[(&str, f64, f64, &[u8; 2], &str, bool)]) -> Timetable {
        let mut tt = Timetable::default();
        for (i, s) in stations.iter().enumerate() {
            tt.stations.push(Station { gtfs_id: 0, name: i as u32, pos: LatLon::from_deg(s.1, s.2), didok: 0, weight: 1, modes: if s.5 { Mode::Rail.bit() } else { Mode::Bus.bit() }, pad: 0 });
        }
        (tt.meta_strings, tt.station_country, tt.station_keys) = (stations.iter().map(|s| s.0).collect(), stations.iter().map(|s| *s.3).collect::<Vec<_>>().into(), stations.iter().map(|s| s.4).collect());
        tt
    }
    fn entry(number: u32, lat: f64, lon: f64, name: &str) -> Entry { Entry { number, pos: LatLon::from_deg(lat, lon), name: name.into() } }

    const DOC: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<PublicationDelivery xmlns="http://www.netex.org.uk/netex"><dataObjects><SiteFrame><stopPlaces>
  <StopPlace version="1" id="dhid:de:06412:10:EdB"><keyList><KeyValue><Key>NORMALIZED_ID_URI</Key><Value>https://id.vdv.de/dhid/de%3A06412%3A10%3AEdB</Value></KeyValue><KeyValue><Key>EVA</Key><Value>8000105</Value></KeyValue><KeyValue><Key>EVA</Key><Value>8098105</Value></KeyValue><KeyValue><Key>RIL</Key><Value>FF</Value></KeyValue></keyList><Name lang="de">Frankfurt (Main) Hbf<Text lang="de">Frankfurt (Main) Hbf</Text></Name><ParentSiteRef ref="dhid:de:06412:10" versionRef="any"/><quays><Quay version="0" id="dhid:de:06412:10:1:1"><keyList><KeyValue><Key>EVA</Key><Value>1234567</Value></KeyValue></keyList></Quay></quays></StopPlace>
  <StopPlace version="1" id="dhid:de:06633:201485:EdB"><keyList><KeyValue><Key>RIL</Key><Value>FAHN</Value></KeyValue><KeyValue><Key>EVA</Key><Value>8000530</Value></KeyValue></keyList></StopPlace>
  <StopPlace version="1" id="dbinfrago-temporary:63af3314"><keyList><KeyValue><Key>EVA</Key><Value>8000001</Value></KeyValue></keyList></StopPlace>
  <StopPlace version="1" id="dhid:de:05334:1:EdB"><keyList><KeyValue><Key>EVA</Key><Value>8000002</Value></KeyValue></keyList></StopPlace>
  <StopPlace version="1" id="dhid:de:05334:1:EdC"><keyList><KeyValue><Key>EVA</Key><Value>8000003</Value></KeyValue></keyList></StopPlace>
  <StopPlace version="1" id="dhid:de:08111:6115:EdB"><keyList><KeyValue><Key>RIL</Key><Value>TS</Value></KeyValue></keyList></StopPlace>
</stopPlaces></SiteFrame></dataObjects></PublicationDelivery>"#;

    #[test]
    fn openstation_ibnr_and_sources() {
        use std::io::Write;
        let m = parse_openstation(DOC.as_bytes()).unwrap();
        assert_eq!((m.get("de:06412:10"), m.get("de:06633:201485"), m.len()), (Some(&8000105), Some(&8000530), 2), "{m:?}");
        let dir = TempDir::new("numbers");
        let gz = dir.path().join("openstation.xml.gz");
        let mut enc = flate2::write::GzEncoder::new(std::fs::File::create(&gz).unwrap(), flate2::Compression::fast());
        enc.write_all(DOC.as_bytes()).unwrap(); enc.finish().unwrap();
        assert_eq!(read_openstation(&gz).unwrap().get("de:06412:10"), Some(&8000105));
        assert_eq!(read_ibnr("qid\tibnr\tlat\tlon\tname\nQ165368\t8103000\t48.185\t16.376\tWien Hauptbahnhof\nQ1\tx\t1\t2\tbad\nQ2\t8100002\t47.81\t13.04\t\n"), [entry(8103000, 48.185, 16.376, "Wien Hauptbahnhof")]);
        assert!(read_ibnr("").is_empty() && read_ibnr("qid\tother\n").is_empty());

        let t = tt(&[
            ("Wien Hbf", 48.1852, 16.3764, b"at", "at:49:1349", true), ("Linz/Donau Hbf", 48.2901, 14.2913, b"at", "at:44:2", true),
            ("Graz Hbf", 47.0727, 15.4176, b"at", "at:46:3", true), ("Ort Bahnhof", 47.5, 13.0, b"at", "at:45:4", true), ("Ort Bahnhof", 47.5005, 13.0, b"at", "at:45:5", true),
        ]);
        assert_eq!(by_place(&t, &[0, 1, 2, 3, 4], &[entry(8103000, 48.1850, 16.3770, "Wien Hauptbahnhof"), entry(8100013, 48.2903, 14.2918, "Linz Hauptbahnhof"), entry(8100173, 47.0827, 15.4176, "Graz Hauptbahnhof"), entry(8100999, 47.5002, 13.0, "Ort")]), [(0, 8103000), (1, 8100013)]);
        assert!(by_place(&t, &[0, 1, 2, 3, 4], &[entry(8100001, 48.1850, 16.3770, "Wien Meidling")]).is_empty());
        assert_eq!(by_place(&t, &[0], &[entry(8101590, 48.1860, 16.3750, "Wien Hauptbahnhof"), entry(8103000, 48.1850, 16.3778, "Wien Hauptbahnhof")]), [(0, 8103000)]);
        assert!(by_place(&t, &[0], &[entry(8103000, 48.185, 16.376, "Wien Hbf"), entry(8103001, 48.185, 16.376, "Wien Hauptbahnhof")]).is_empty());

        let wd = dir.write("ibnr.tsv", "qid\tibnr\tlat\tlon\tname\nQ1\t8000105\t50.107\t8.663\tFrankfurt (Main) Hauptbahnhof\nQ2\t8000999\t50.0\t8.0\tDorf\nQ3\t8500010\t52.0\t8.0\tGrenze\nQ4\t8000105\t51.0\t8.0\tAnders\n");
        let mut t2 = tt(&[
            ("Frankfurt (Main) Hbf", 50.107, 8.663, b"de", "de:06412:10", true), ("Dorf Bahnhof", 50.0, 8.0, b"de", "de:1:2", true),
            ("Dorf Busbahnhof", 50.0, 8.0005, b"de", "de:1:3", false), ("Grenze", 52.0, 8.0, b"de", "de:1:4", true),
            ("Anders", 51.0, 8.0, b"de", "de:1:5", true), ("Bern", 46.949, 7.439, b"ch", "ch:1:sloid:7000", true),
        ]);
        let rep = apply(&mut t2, &[NumberSource { id: "ibnr".into(), format: "wikidata-ibnr", path: wd, countries: vec![*b"de"] }]).unwrap();
        assert_eq!((t2.station_numbers.to_vec(), t2.station_number(0), t2.station_number(5), rep.given.clone(), rep.with_tracks.clone()), (vec![8000105, 8000999, 0, 0, 0, 0], 8000105, 0, vec![("ibnr".into(), 2)], vec![(*b"de", 4, 2)]));
        assert!(rep.to_string().contains("de: 2 of 4 stations with tracks have one, 2 none"), "{rep}");
        assert!(apply(&mut t2, &[]).unwrap().given.is_empty() && t2.station_numbers.is_empty());
        let (all, missing) = number_sources(Path::new("/nowhere"), &kante_core::region::parse("ch,de,at").unwrap());
        assert!(all.is_empty() && number_sources(Path::new("/nowhere"), &kante_core::region::parse("ch").unwrap()).1.is_empty());
        assert_eq!(missing.iter().map(|m| m.split(' ').nth(2).unwrap()).collect::<Vec<_>>(), ["openstation", "ibnr", "mvo-stops", "ibnr"]);
    }
}
