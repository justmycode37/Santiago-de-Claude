//! The official building address register (swisstopo "Amtliches
//! Gebäudeadressverzeichnis", `amtliches-gebaeudeadressverzeichnis_ch_2056.csv.zip`,
//! about 140 MB): one point per building address, placed by the register's
//! rules at the building's entrance. Used for the doors of buildings that
//! OpenStreetMap maps without one (most buildings in Zürich, Geneva and
//! Lausanne), and by the search index for every address with its postcode and
//! locality ([`for_each`]).
//!
//! Austria's and the German states' registers are read behind the same [`Row`] ([`Kind`], [`for_each_of`]): BEV's
//! Adressregister ([`crate::register_at`]) and the states' house coordinates ([`crate::register_de`]). Every reader
//! streams: a row at a time, handed to a closure; nothing of a whole country is held.

use anyhow::{bail, Context, Result};
use kante_core::geo::{BBox, LatLon};
pub use kante_core::swiss::lv95_to_wgs84;
use kante_core::swiss::{split_csv, LV95_E, LV95_N};
use std::io::{BufRead, BufReader};
use std::path::Path;

/// One real (not planned or retired) address.
#[derive(Clone, Debug)]
pub struct Address {
    pub pos: LatLon,
    /// "Bundesgasse 3"
    pub label: String,
}

/// One real address with all the register says of where it is.
#[derive(Clone, Copy, Debug)]
pub struct Row<'a> {
    pub pos: LatLon,
    /// "Bundesgasse"
    pub street: &'a str,
    /// "3", "3a", "31.1"
    pub number: &'a str,
    /// "3011"
    pub postcode: &'a str,
    /// The postal locality: "Bern", "Bodio TI"
    pub locality: &'a str,
    /// The municipality: "Bern", "Giornico"
    pub municipality: &'a str,
    /// The Swiss canton, "BE" (empty outside Switzerland, where [`Row::state`] says it).
    pub canton: &'a str,
    /// The part of the municipality the address is in, where the register says it: Berlin's Ortsteil "Prenzlauer
    /// Berg", Austria's Ortschaft "Kleinhöflein im Burgenland" (empty in Switzerland).
    pub district: &'a str,
    /// The state as ISO 3166-2: "CH-BE", "AT-9", "DE-NW".
    pub state: &'a str,
    /// "CH", "AT", "DE".
    pub country: &'static str,
}

/// The real addresses of the register (zipped CSV as published), within `bbox` if given.
pub fn read(zip_path: &Path, bbox: Option<&BBox>) -> Result<Vec<Address>> {
    let mut out = Vec::new();
    for_each(zip_path, bbox, |r| out.push(Address { pos: r.pos, label: r.label() }))?;
    Ok(out)
}

/// Every real address with a number and coordinates in Switzerland, within `bbox` if given, handed to `f`; fails
/// (after reading it all) for a file that is not the register: one with fewer than [`MIN_ADDRESSES`] such rows.
pub fn for_each(zip_path: &Path, bbox: Option<&BBox>, mut f: impl FnMut(&Row)) -> Result<usize> {
    let file = std::fs::File::open(zip_path).with_context(|| format!("open {}", zip_path.display()))?;
    let mut z = zip::ZipArchive::new(file).with_context(|| format!("{} is not a zip file", zip_path.display()))?;
    let name = (0..z.len()).filter_map(|i| z.by_index(i).ok().and_then(|e| e.name().ok().map(|n| n.to_string()))).find(|n| n.ends_with(".csv")).context("no .csv in the register's zip")?;
    let r = BufReader::with_capacity(1 << 20, z.by_name(&name)?);
    let mut lines = r.lines();
    let head = lines.next().context("empty register")??;
    let head = head.trim_start_matches('\u{feff}');
    let cols: Vec<&str> = head.split(';').collect();
    let col = |c: &str| cols.iter().position(|x| *x == c).with_context(|| format!("register: no column {c}"));
    let opt = |c: &str| cols.iter().position(|x| *x == c);
    let (status, number, east, north, street) = (col("ADR_STATUS")?, col("ADR_NUMBER")?, col("ADR_EASTING")?, col("ADR_NORTHING")?, col("STN_LABEL")?);
    // "3011 Bern"; the municipality and canton (older files and tests may lack them)
    let (zip_label, com, canton) = (opt("ZIP_LABEL"), opt("COM_NAME"), opt("COM_CANTON"));
    let mut valid = 0usize;
    let mut r: Vec<String> = Vec::with_capacity(cols.len());
    let mut state = String::new();
    for line in lines {
        let line = line?;
        // building names may hold quoted ";" and '"'
        split_csv(&line, b';', &mut r);
        if r.len() != cols.len() || r[status] != "real" || r[number].is_empty() {
            continue;
        }
        let (Ok(e), Ok(n)) = (r[east].trim().parse::<f64>(), r[north].trim().parse::<f64>()) else { continue };
        if !(LV95_E.contains(&e) && LV95_N.contains(&n)) {
            continue;
        }
        valid += 1;
        let pos = lv95_to_wgs84(e, n);
        if bbox.is_some_and(|b| !b.contains(&pos)) {
            continue;
        }
        let (postcode, locality) = zip_label.map_or(("", ""), |i| split_zip_label(&r[i]));
        let get = |i: Option<usize>| i.map_or("", |i| r[i].trim());
        state.clear();
        if !get(canton).is_empty() {
            state.push_str("CH-");
            state.push_str(get(canton));
        }
        f(&Row { pos, street: r[street].trim(), number: r[number].trim(), postcode, locality, municipality: get(com), canton: get(canton), district: "", state: &state, country: "CH" });
    }
    check_count(zip_path, valid)?;
    Ok(valid)
}

/// "3011 Bern" → ("3011", "Bern"); a label without a four-digit postcode first is all locality.
fn split_zip_label(s: &str) -> (&str, &str) {
    let s = s.trim();
    match s.split_once(' ') {
        Some((pc, loc)) if pc.len() == 4 && pc.bytes().all(|b| b.is_ascii_digit()) => (pc, loc.trim()),
        _ => ("", s),
    }
}

/// The register has about 3.2 million real addresses; one with fewer than this is not the register.
pub const MIN_ADDRESSES: usize = 1_000_000;

fn check_count(zip_path: &Path, valid: usize) -> Result<()> {
    if valid < MIN_ADDRESSES {
        bail!("{}: only {valid} real addresses with coordinates in Switzerland; the file looks cut short or broken", zip_path.display());
    }
    Ok(())
}

/// Which register a file is.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    /// swisstopo's (`raw/register/adr.csv.zip`).
    Swiss,
    /// BEV's Adressregister, the zip as published (`raw/register/at.zip`).
    Bev,
    /// A German state's house coordinates, the zip as published (`raw/register/de/<state>.zip`).
    HkDe,
}

impl Kind {
    /// The country whose addresses it holds.
    pub fn country(self) -> &'static str {
        match self {
            Kind::Swiss => "CH",
            Kind::Bev => "AT",
            Kind::HkDe => "DE",
        }
    }
}

/// Every real address of a register of `kind` in `path`, within `bbox` if given, handed to `f`; fails (after reading it
/// all) for a file that is not such a register (too few usable rows).
pub fn for_each_of(kind: Kind, path: &Path, bbox: Option<&BBox>, f: impl FnMut(&Row)) -> Result<usize> {
    match kind {
        Kind::Swiss => for_each(path, bbox, f),
        Kind::Bev => crate::register_at::for_each(path, bbox, f),
        Kind::HkDe => crate::register_de::for_each(path, bbox, f),
    }
}

/// [`read`] for any register.
pub fn read_of(kind: Kind, path: &Path, bbox: Option<&BBox>) -> Result<Vec<Address>> {
    let mut out = Vec::new();
    for_each_of(kind, path, bbox, |r| out.push(Address { pos: r.pos, label: r.label() }))?;
    Ok(out)
}

/// [`read_of`] into the doors' tiles as it reads ([`crate::register_tiles`]), not into a list: how many addresses;
/// nothing of a register that fails is kept.
pub fn tile_of(kind: Kind, path: &Path, bbox: Option<&BBox>, tiles: &mut crate::register_tiles::RegisterTiles) -> Result<usize> {
    let (mark, before) = (tiles.mark(), tiles.len());
    let mut failed = None;
    let read = for_each_of(kind, path, bbox, |r| {
        if failed.is_none() {
            failed = tiles.add(r.pos, &r.label()).err();
        }
    });
    if let Some(e) = failed.map(Err).unwrap_or(read.map(|_| ())).err() {
        tiles.rollback(&mark)?;
        return Err(e);
    }
    Ok(tiles.len() - before)
}

impl Row<'_> {
    /// What a door of the address says: "Bundesgasse 3" ([`Address::label`]).
    pub fn label(&self) -> String {
        format!("{} {}", self.street, self.number).trim().to_string()
    }
}

impl Kind {
    /// The reader of a register line of the region table (`kante_core::region`'s `registers`, by its `format`).
    pub fn of_format(format: &str) -> Option<Kind> {
        match format {
            "ch-register" => Some(Kind::Swiss),
            "at-bev" => Some(Kind::Bev),
            "de-register" => Some(Kind::HkDe),
            _ => None,
        }
    }
}

/// The files of a register line's path: the file, or a folder's zips (a German state's each), in name order; none
/// where there is nothing (a region without a register has OpenStreetMap's doors and addresses only).
pub fn files(path: &Path) -> Vec<std::path::PathBuf> {
    if path.is_dir() {
        let mut v: Vec<std::path::PathBuf> =
            std::fs::read_dir(path).map(|rd| rd.flatten().map(|e| e.path()).filter(|p| p.extension().is_some_and(|x| x.eq_ignore_ascii_case("zip"))).collect()).unwrap_or_default();
        v.sort();
        v
    } else if path.is_file() {
        vec![path.to_path_buf()]
    } else {
        Vec::new()
    }
}

/// The first file of the zip at `path` whose name `want`s, streamed to `f` (with its name).
pub(crate) fn zip_text<T>(path: &Path, want: impl Fn(&str) -> bool, f: impl FnOnce(&str, &mut dyn BufRead) -> Result<T>) -> Result<T> {
    let file = std::fs::File::open(path).with_context(|| format!("open {}", path.display()))?;
    let mut z = zip::ZipArchive::new(file).with_context(|| format!("{} is not a zip file", path.display()))?;
    let name = (0..z.len()).filter_map(|i| z.by_index(i).ok().and_then(|e| e.name().ok().map(|n| n.to_string()))).find(|n| want(n)).with_context(|| format!("{}: no such file in the zip", path.display()))?;
    let mut r = BufReader::with_capacity(1 << 20, z.by_name(&name)?);
    f(&name, &mut r)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn a_register_with_the_right_header_but_no_usable_rows_is_refused() {
        let dir = std::env::temp_dir().join(format!("kante-register-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("adr.csv.zip");
        for body in ["", "real;3;x;y;Bahnhofstrasse\n", "real;3;2600000;1200000;Bahnhofstrasse\n"] {
            let f = std::fs::File::create(&path).unwrap();
            let mut z = zip::ZipWriter::new(f);
            z.start_file("adr.csv", zip::write::SimpleFileOptions::default()).unwrap();
            use std::io::Write;
            z.write_all(format!("ADR_STATUS;ADR_NUMBER;ADR_EASTING;ADR_NORTHING;STN_LABEL\n{body}").as_bytes()).unwrap();
            z.finish().unwrap();
            // nationally and for a box alike
            assert!(read(&path, None).is_err(), "{body:?}");
            assert!(read(&path, Some(&BBox::from_deg(46.0, 7.0, 47.0, 8.0))).is_err(), "{body:?}");
        }
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn rows_with_quoted_names_are_read_whole() {
        // a building name with ";" and '"' in it, as the register has them: the fields after it stay in their columns
        let row = "1;Via dei Grotti;5;\"Cascina; \"\"Grotto\"\"\";6743 Bodio TI;Giornico;TI;real;2713438.037;1137585.965";
        let mut r = Vec::new();
        split_csv(row, b';', &mut r);
        assert_eq!(r.len(), 10);
        assert_eq!(r[3], "Cascina; \"Grotto\"");
        assert_eq!(split_zip_label(&r[4]), ("6743", "Bodio TI"));
        assert_eq!(split_zip_label("Bern"), ("", "Bern"));
    }
}
