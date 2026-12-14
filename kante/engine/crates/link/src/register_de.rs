//! The German states' house coordinates ("Hauskoordinaten", the AdV's HK-DE text: one address point per row,
//! `;`-separated, no header), the zip as published, read in place. The states that publish them openly with a
//! stable URL are listed in `docs/dach/data-sources.md` (section 5); read so far: North Rhine-Westphalia
//! (`gebref_EPSG25832_ASCII.zip`, 4.5 million rows, DL-DE Zero) and Berlin (`HKO_EPSG25833.zip`, 0.4 million rows,
//! DL-DE Zero). Their columns:
//!
//! | 0 | 1 | 2 | 3 | 4 | 5–8 | 9 | 10 | 11 | 12 | 13 | 14 | 15 | 16 | 17 | 18 | 19 | 20 |
//! |---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
//! | NBA | object id | quality | state code | state | district, county (codes, names) | municipality code | municipality | Ortsteil code | Ortsteil | street code | street | number | addition | UTM zone | east | north | NRW: date; Berlin: postcode, … , date |
//!
//! The coordinates are ETRS89 / UTM in the zone column (32 or 33; an easting with the zone before it, as some states
//! write it, is read too). The city states (Berlin, Hamburg) list their boroughs as municipalities: their
//! municipality is the city.

use crate::register::Row;
use crate::register_at::each_line;
use anyhow::{bail, Context, Result};
use kante_core::geo::BBox;
use kante_core::proj::Crs;
use kante_core::swiss::split_csv;
use std::io::{BufRead, BufReader};
use std::path::Path;

/// The smallest state register (Bremen) has some 100 000 addresses: a file with fewer usable ones than this is not one.
pub const MIN_ADDRESSES: usize = 50_000;

/// Germany with a margin.
const GERMANY: (std::ops::Range<f64>, std::ops::Range<f64>) = (47.2..55.1, 5.8..15.1);

/// ISO 3166-2 of a state's two-digit code (the first two of its municipalities' keys).
pub fn state_iso(code: &str) -> Option<&'static str> {
    Some(match code {
        "01" => "DE-SH",
        "02" => "DE-HH",
        "03" => "DE-NI",
        "04" => "DE-HB",
        "05" => "DE-NW",
        "06" => "DE-HE",
        "07" => "DE-RP",
        "08" => "DE-BW",
        "09" => "DE-BY",
        "10" => "DE-SL",
        "11" => "DE-BE",
        "12" => "DE-BB",
        "13" => "DE-MV",
        "14" => "DE-SN",
        "15" => "DE-ST",
        "16" => "DE-TH",
        _ => return None,
    })
}

/// One row read: what [`Row`] needs, borrowed from the fields.
fn row<'a>(v: &'a [String], number: &'a mut String) -> Option<(Row<'a>, ())> {
    if v.len() < 20 {
        return None;
    }
    let state = state_iso(v[3].trim())?;
    let zone: u8 = v[17].trim().parse().ok().filter(|z| (31..=33).contains(z))?;
    let (mut e, n) = (v[18].trim().replace(',', ".").parse::<f64>().ok()?, v[19].trim().replace(',', ".").parse::<f64>().ok()?);
    if e > 10_000_000.0 {
        // "32370279.838": the zone first
        e -= zone as f64 * 1_000_000.0;
    }
    let pos = Crs::EtrsUtm(zone).to_wgs84(e, n);
    if !(GERMANY.0.contains(&pos.lat_deg()) && GERMANY.1.contains(&pos.lon_deg())) {
        return None;
    }
    let hnr = v[15].trim();
    if hnr.is_empty() {
        return None;
    }
    number.clear();
    number.push_str(hnr);
    number.push_str(v[16].trim());
    let city_state = matches!(state, "DE-BE" | "DE-HH");
    let municipality = if city_state { v[4].trim() } else { v[10].trim() };
    // (Berlin's file goes on with the postcode)
    let postcode = v.get(20).map(|s| s.trim()).filter(|s| s.len() == 5 && s.bytes().all(|b| b.is_ascii_digit())).unwrap_or("");
    Some((Row { pos, street: v[14].trim(), number, postcode, locality: municipality, municipality, canton: "", district: v[12].trim(), state, country: "DE" }, ()))
}

/// Every address of a state's house coordinates (the zip at `path`: its largest text file), within `bbox` if given,
/// handed to `f`.
pub fn for_each(path: &Path, bbox: Option<&BBox>, mut f: impl FnMut(&Row)) -> Result<usize> {
    let file = std::fs::File::open(path).with_context(|| format!("open {}", path.display()))?;
    let mut z = zip::ZipArchive::new(file).with_context(|| format!("{} is not a zip file", path.display()))?;
    // the addresses: the largest text file (beside them: counts, keys, notes)
    let mut best: Option<(u64, usize)> = None;
    for i in 0..z.len() {
        let e = z.by_index(i)?;
        let name = e.name().map(|n| n.to_ascii_lowercase()).unwrap_or_default();
        if (name.ends_with(".txt") || name.ends_with(".csv")) && best.is_none_or(|b| e.size() > b.0) {
            best = Some((e.size(), i));
        }
    }
    let (_, i) = best.with_context(|| format!("{}: no text file in the zip", path.display()))?;
    let mut r = BufReader::with_capacity(1 << 20, z.by_index(i)?);
    let mut v: Vec<String> = Vec::new();
    let mut number = String::new();
    let mut valid = 0usize;
    each_line(&mut r as &mut dyn BufRead, |line| {
        split_csv(line, b';', &mut v);
        if let Some((row, ())) = row(&v, &mut number) {
            valid += 1;
            if bbox.is_none_or(|b| b.contains(&row.pos)) {
                f(&row);
            }
        }
        Ok(())
    })?;
    if valid < MIN_ADDRESSES {
        bail!("{}: only {valid} addresses with a number and coordinates in Germany; not a state's house coordinates, or cut short", path.display());
    }
    Ok(valid)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    #[test]
    fn reads_nrw_and_berlin_rows() {
        // the first rows of NRW's and Berlin's files, and a broken one
        let nrw = "N;DENW01HK10000a4O;B;05;Nordrhein-Westfalen;9;Arnsberg;11;Bochum;000;Bochum;0000;;04176;Wilhelm-Leithe-Weg;76;a;32;370473.340;5703695.059;2026-10-01";
        let be = ";DEBE00YY2GG000L4;A;11;Berlin;0;;00;;002;Friedrichshain-Kreuzberg;0201;Friedrichshain;10633;Pauline-Staegemann-Straße;6;;33;392931.938;5820647.869;10249;;;;;2026-10-01";
        let zone_first = "N;DENW01HK10000a1o;A;05;Nordrhein-Westfalen;9;Arnsberg;11;Bochum;000;Bochum;0000;;04086;Obertor;50;;32;32370279.838;5705335.366;2026-10-01";
        let (mut v, mut nb) = (Vec::new(), String::new());
        split_csv(nrw, b';', &mut v);
        let (r, _) = row(&v, &mut nb).unwrap();
        assert_eq!((r.street, r.number, r.postcode, r.municipality, r.state), ("Wilhelm-Leithe-Weg", "76a", "", "Bochum", "DE-NW"));
        let mut nb2 = String::new();
        let mut v2 = Vec::new();
        split_csv(be, b';', &mut v2);
        let (r, _) = row(&v2, &mut nb2).unwrap();
        assert_eq!((r.street, r.number, r.postcode, r.municipality, r.district, r.state), ("Pauline-Staegemann-Straße", "6", "10249", "Berlin", "Friedrichshain", "DE-BE"));
        // EPSG:25833 as PROJ gives it (kante_core::proj's tests)
        assert!(r.pos.dist_m(&kante_core::LatLon::from_deg(52.525401438, 13.421796143)) < 0.05);
        let mut nb3 = String::new();
        let mut v3 = Vec::new();
        split_csv(zone_first, b';', &mut v3);
        let (r, _) = row(&v3, &mut nb3).unwrap();
        assert!(r.pos.dist_m(&kante_core::LatLon::from_deg(51.484274860, 7.131745305)) < 0.05);
        let mut v4 = Vec::new();
        split_csv("N;x;A;05;NRW;9;;11;;000;Bochum;0000;;1;Weg;;;32;370473.340;5703695.059", b';', &mut v4);
        assert!(row(&v4, &mut nb3).is_none(), "no number");

        // a zip: too few rows to be a state's register, but every row handed on
        let dir = std::env::temp_dir().join(format!("kante-hkde-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("be.zip");
        let mut z = zip::ZipWriter::new(std::fs::File::create(&path).unwrap());
        z.start_file("HKO/info-be.txt", zip::write::SimpleFileOptions::default()).unwrap();
        z.write_all(b"Land: BE\n").unwrap();
        z.start_file("HKO/adressen-be.txt", zip::write::SimpleFileOptions::default()).unwrap();
        z.write_all(format!("{be}\r\n{nrw}\r\n").as_bytes()).unwrap();
        z.finish().unwrap();
        let mut n = 0;
        assert!(for_each(&path, None, |_| n += 1).is_err());
        assert_eq!(n, 2);
        std::fs::remove_dir_all(&dir).ok();
    }
}
