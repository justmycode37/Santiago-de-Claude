//! Austria's address register: BEV's "Adresse Relationale Tabellen – Stichtagsdaten" (CC BY 4.0;
//! `https://data.bev.gv.at/download/Adressregister/Adresse_Relationale_Tabellen_Stichtagsdaten.zip`, some 120 MB,
//! updated in April and October). The zip as published, read in place:
//!
//! - `ADRESSE.csv` (2.5 million rows, `;`-separated, quoted text): the address point (`RW`, `HW`) in MGI / Austria
//!   Gauss–Krüger West, Central or East as `EPSG` says per row (31254–31256), the municipality (`GKZ`), the
//!   Ortschaft (`OKZ`), the postcode (`PLZ`), the street (`SKZ`) and the house number as written
//!   (`HNR_ADR_ZUSAMMEN`: "4", "16-18", "1 - 3"); `GNRADRESSE = 1` marks an address by plot number ("GNR 1512"),
//!   left out.
//! - `STRASSE.csv`: the street's name and its postal locality (`ZUSTELLORT`); `GEMEINDE.csv`, `ORTSCHAFT.csv`: names.
//!
//! An address without a street (villages addressed "Ortschaft number") is named by its Ortschaft, as its letters are.

use crate::register::{zip_text, Row};
use anyhow::{bail, Context, Result};
use kante_core::geo::BBox;
use kante_core::proj::Crs;
use kante_core::swiss::split_csv;
use rustc_hash::FxHashMap;
use std::io::BufRead;
use std::path::Path;

/// BEV's register has about 2.5 million addresses; a file with fewer usable ones than this is not it.
pub const MIN_ADDRESSES: usize = 2_000_000;

/// Austria with a margin.
const AUSTRIA: (std::ops::Range<f64>, std::ops::Range<f64>) = (46.3..49.1, 9.4..17.2);

/// The lines of a text file, as UTF-8 (BEV's are), a line that is not read as Latin-1.
pub(crate) fn each_line(r: &mut dyn BufRead, mut f: impl FnMut(&str) -> Result<()>) -> Result<()> {
    let mut buf = Vec::new();
    loop {
        buf.clear();
        if r.read_until(b'\n', &mut buf)? == 0 {
            return Ok(());
        }
        match std::str::from_utf8(&buf) {
            Ok(s) => f(s.trim_end_matches(['\r', '\n']))?,
            Err(_) => {
                let s: String = buf.iter().map(|&b| b as char).collect();
                f(s.trim_end_matches(['\r', '\n']))?
            }
        }
    }
}

/// The columns of a header line, by name.
pub(crate) fn columns(head: &str) -> Vec<String> {
    let mut v = Vec::new();
    split_csv(head.trim_start_matches('\u{feff}'), b';', &mut v);
    v.into_iter().map(|c| c.trim().to_string()).collect()
}

fn col(cols: &[String], name: &str) -> Result<usize> {
    cols.iter().position(|c| c == name).with_context(|| format!("no column {name}"))
}

/// A small table of the zip: `key` columns → `value` columns.
fn table(path: &Path, file: &str, key: &[&str], value: &[&str]) -> Result<FxHashMap<String, Vec<String>>> {
    zip_text(path, |n| n.eq_ignore_ascii_case(file), |_, r| {
        let mut out = FxHashMap::default();
        let mut cols: Option<(Vec<usize>, Vec<usize>, usize)> = None;
        let mut v = Vec::new();
        each_line(r, |line| {
            let Some((k, val, n)) = &cols else {
                let c = columns(line);
                let k = key.iter().map(|x| col(&c, x)).collect::<Result<Vec<_>>>().with_context(|| file.to_string())?;
                let val = value.iter().map(|x| col(&c, x)).collect::<Result<Vec<_>>>().with_context(|| file.to_string())?;
                cols = Some((k, val, c.len()));
                return Ok(());
            };
            split_csv(line, b';', &mut v);
            if v.len() != *n {
                return Ok(());
            }
            let key = k.iter().map(|&i| v[i].trim()).collect::<Vec<_>>().join("/");
            out.insert(key, val.iter().map(|&i| v[i].trim().to_string()).collect());
            Ok(())
        })?;
        Ok(out)
    })
}

/// Every address of BEV's register (the zip at `path`) with a house number, within `bbox` if given, handed to `f`.
pub fn for_each(path: &Path, bbox: Option<&BBox>, mut f: impl FnMut(&Row)) -> Result<usize> {
    let gemeinde = table(path, "GEMEINDE.csv", &["GKZ"], &["GEMEINDENAME"])?;
    let ortschaft = table(path, "ORTSCHAFT.csv", &["GKZ", "OKZ"], &["ORTSNAME"])?;
    let strasse = table(path, "STRASSE.csv", &["SKZ"], &["STRASSENNAME", "ZUSTELLORT"])?;
    let none = Vec::new();
    let valid = zip_text(path, |n| n.eq_ignore_ascii_case("ADRESSE.csv"), |_, r| {
        let mut cols: Option<[usize; 10]> = None;
        let mut n_cols = 0;
        let mut v: Vec<String> = Vec::new();
        let mut valid = 0usize;
        let mut state = String::new();
        each_line(r, |line| {
            let Some([gkz, okz, plz, skz, hnr, gnr, rw, hw, epsg, _]) = cols else {
                let c = columns(line);
                n_cols = c.len();
                cols = Some([col(&c, "GKZ")?, col(&c, "OKZ")?, col(&c, "PLZ")?, col(&c, "SKZ")?, col(&c, "HNR_ADR_ZUSAMMEN")?, col(&c, "GNRADRESSE")?, col(&c, "RW")?, col(&c, "HW")?, col(&c, "EPSG")?, 0]);
                return Ok(());
            };
            // (a farm's name may hold a quoted ";")
            split_csv(line, b';', &mut v);
            if v.len() != n_cols || v[gnr].trim() == "1" {
                return Ok(());
            }
            let number = v[hnr].trim();
            let (Ok(e), Ok(n), Ok(code)) = (v[rw].trim().parse::<f64>(), v[hw].trim().parse::<f64>(), v[epsg].trim().parse::<u32>()) else { return Ok(()) };
            if number.is_empty() || !(31254..=31256).contains(&code) {
                return Ok(());
            }
            let pos = Crs::MgiGk(code).to_wgs84(e, n);
            if !(AUSTRIA.0.contains(&pos.lat_deg()) && AUSTRIA.1.contains(&pos.lon_deg())) {
                return Ok(());
            }
            valid += 1;
            if bbox.is_some_and(|b| !b.contains(&pos)) {
                return Ok(());
            }
            let g = v[gkz].trim();
            let municipality = gemeinde.get(g).map_or("", |x| x[0].as_str());
            let district = ortschaft.get(&format!("{g}/{}", v[okz].trim())).map_or("", |x| x[0].as_str());
            let st = strasse.get(v[skz].trim()).unwrap_or(&none);
            let street = st.first().map_or(district, |s| s.as_str());
            let locality = st.get(1).map(|s| s.as_str()).filter(|s| !s.is_empty()).unwrap_or(if district.is_empty() { municipality } else { district });
            state.clear();
            state.push_str("AT-");
            state.push_str(&g[..g.len().min(1)]);
            f(&Row { pos, street, number, postcode: v[plz].trim(), locality, municipality, canton: "", district, state: &state, country: "AT" });
            Ok(())
        })?;
        Ok(valid)
    })?;
    if valid < MIN_ADDRESSES {
        bail!("{}: only {valid} addresses with a number and coordinates in Austria; the file looks cut short or broken", path.display());
    }
    Ok(valid)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    /// A zip of BEV's tables, `adresse` the rows of ADRESSE.csv after its header.
    pub(crate) fn bev_zip(path: &Path, adresse: &str) {
        let mut z = zip::ZipWriter::new(std::fs::File::create(path).unwrap());
        let o = zip::write::SimpleFileOptions::default();
        let files = [
            ("GEMEINDE.csv", "\u{feff}GKZ;GEMEINDENAME\n\"10101\";\"Eisenstadt\"\n\"70101\";\"Innsbruck\"\n".to_string()),
            ("ORTSCHAFT.csv", "\u{feff}GKZ;OKZ;ORTSNAME\n\"10101\";\"00002\";\"Kleinhöflein im Burgenland\"\n\"70101\";\"00001\";\"Innsbruck\"\n".to_string()),
            ("STRASSE.csv", "\u{feff}SKZ;STRASSENNAME;STRASSENNAMENZUSATZ;SZUSADRBEST;GKZ;ZUSTELLORT;ZUSTELLORT_ID\n\"000002\";\"Untere Kirchberggasse\";\"\";0;\"10101\";\"Eisenstadt\";\"15650\"\n".to_string()),
            (
                "ADRESSE.csv",
                format!("\u{feff}ADRCD;GKZ;OKZ;PLZ;SKZ;ZAEHLSPRENGEL;HAUSNRTEXT;HAUSNRZAHL1;HAUSNRBUCHSTABE1;HAUSNRVERBINDUNG1;HAUSNRZAHL2;HAUSNRBUCHSTABE2;HAUSNRBEREICH;HNR_ADR_ZUSAMMEN;GNRADRESSE;HOFNAME;RW;HW;EPSG;QUELLADRESSE;BESTIMMUNGSART\n{adresse}"),
            ),
        ];
        for (name, body) in files {
            z.start_file(name, o).unwrap();
            z.write_all(body.as_bytes()).unwrap();
        }
        z.finish().unwrap();
    }

    #[test]
    fn reads_bev_rows() {
        let dir = std::env::temp_dir().join(format!("kante-bev-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("at.zip");
        let rows = [
            // a street address (its register's first row, Eisenstadt), a farm with a quoted ";" in its name, an
            // address by plot number (left out), one without a street (named by its Ortschaft)
            "\"7226068\";\"10101\";\"00002\";\"7000\";\"000002\";\"10101020\";\"\";5;\"\";\"\";;\"\";\"keine Angabe\";\"5\";0;\"\";12761.00;300090.18;31256;\"G\";\"Q\"",
            "\"7226069\";\"10101\";\"00002\";\"7000\";\"000002\";\"10101020\";\"\";7;\"\";\"\";;\"\";\"keine Angabe\";\"7\";0;\"Hof; \"\"Alt\"\"\";12781.98;300067.18;31256;\"P\";\"Z\"",
            "\"5152103\";\"10101\";\"00002\";\"7000\";\"000025\";\"10101004\";\"\";;\"\";\"\";;\"\";\"keine Angabe\";\"GNR 1512\";1;\"\";14994.18;303384.34;31256;\"G\";\"Q\"",
            "\"9000001\";\"70101\";\"00001\";\"6020\";\"\";\"70101000\";\"\";12;\"\";\"\";;\"\";\"keine Angabe\";\"12\";0;\"\";-70000.0;240000.0;31254;\"G\";\"Q\"",
        ];
        bev_zip(&path, &(rows.join("\n") + "\n"));
        let mut got = Vec::new();
        let r = for_each(&path, None, |r| got.push((r.street.to_string(), r.number.to_string(), r.postcode.to_string(), r.locality.to_string(), r.municipality.to_string(), r.district.to_string(), r.state.to_string(), r.pos)));
        // too few rows to be the register
        assert!(r.is_err());
        assert_eq!(got.len(), 3);
        assert_eq!((got[0].0.as_str(), got[0].1.as_str(), got[0].2.as_str(), got[0].3.as_str(), got[0].4.as_str()), ("Untere Kirchberggasse", "5", "7000", "Eisenstadt", "Eisenstadt"));
        assert_eq!((got[0].5.as_str(), got[0].6.as_str()), ("Kleinhöflein im Burgenland", "AT-1"));
        assert_eq!(got[1].1, "7");
        assert_eq!((got[2].0.as_str(), got[2].6.as_str()), ("Innsbruck", "AT-7"));
        // EPSG:31254 −70 000, 240 000 as PROJ gives it (kante_core::proj's tests)
        assert!(got[2].7.dist_m(&kante_core::LatLon::from_deg(47.295065934, 9.407537440)) < 0.05);
        std::fs::remove_dir_all(&dir).ok();
    }
}
