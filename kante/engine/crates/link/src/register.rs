//! The official building address registers: one point per building address,
//! placed by the register's rules at the building's entrance. Used for the
//! doors of buildings that OpenStreetMap maps without one (most buildings in
//! Zürich, Geneva and Lausanne), and by the search index for every address
//! with its postcode and locality ([`for_each`], [`for_each_of`]). Every reader
//! streams: a row at a time, handed to a closure; nothing of a whole country is held.
//!
//! - **Switzerland** (`ch-register`, [`Kind::Swiss`]): swisstopo's "Amtliches
//!   Gebäudeadressverzeichnis" (`amtliches-gebaeudeadressverzeichnis_ch_2056.csv.zip`,
//!   about 140 MB), `;`-separated LV95 CSV.
//! - **Austria** (`at-bev`, [`Kind::Bev`]): BEV's "Adresse Relationale Tabellen –
//!   Stichtagsdaten" (CC BY 4.0;
//!   `https://data.bev.gv.at/download/Adressregister/Adresse_Relationale_Tabellen_Stichtagsdaten.zip`,
//!   some 120 MB, updated in April and October). The zip as published, read in place:
//!   - `ADRESSE.csv` (2.5 million rows, `;`-separated, quoted text): the address point
//!     (`RW`, `HW`) in MGI / Austria Gauss–Krüger West, Central or East as `EPSG` says
//!     per row (31254–31256), the municipality (`GKZ`), the Ortschaft (`OKZ`), the
//!     postcode (`PLZ`), the street (`SKZ`) and the house number as written
//!     (`HNR_ADR_ZUSAMMEN`: "4", "16-18", "1 - 3"); `GNRADRESSE = 1` marks an address
//!     by plot number ("GNR 1512"), left out.
//!   - `STRASSE.csv`: the street's name and its postal locality (`ZUSTELLORT`);
//!     `GEMEINDE.csv`, `ORTSCHAFT.csv`: names.
//!   An address without a street (villages addressed "Ortschaft number") is named by
//!   its Ortschaft, as its letters are.
//! - **Germany** (`de-register`, [`Kind::HkDe`]): the German states' house
//!   coordinates ("Hauskoordinaten": one address point per building address), the zip
//!   as the state publishes it (or as `scripts/fetch/de.sh` writes it from a state's
//!   web service), read in place. Which states publish them openly, how, and what is
//!   read where they do not: `docs/regions.md`, "Germany". Four layouts:
//!   - **HK-DE text** (most states): one row an address, `;`-separated (Hesse: `,`
//!     with quotes), a header line or none. Its columns:
//!
//!     | 0 | 1 | 2 | 3 | 4 | 5–8 | 9 | 10 | 11 | 12 | 13 | 14 | 15 | 16 | 17 | 18 | 19 | 20 | 21 | … |
//!     |---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
//!     | NBA | object id | quality | state code | state | district, county (codes, names) | municipality code | municipality | Ortsteil code | Ortsteil | street code | street | number | addition | UTM zone | east | north | postcode | postal locality | … |
//!
//!     Quality A and B are official addresses; C, the cadastre's own numbers, are
//!     not read. Columns 20 on are there only where the state gives postal data
//!     (Berlin, Saxony, Schleswig-Holstein); NRW ends with a date there. The
//!     coordinates are ETRS89 / UTM in the zone column (32 or 33; an easting with
//!     the zone before it, as some states write it, is read too).
//!   - **Bremen**: ALKIS building addresses as a shapefile (points, UTM 32), in a
//!     zip inside the zip; the fields `lan`, `stn`, `hnr`, `adz`, `plz`, `onm`.
//!   - **Hamburg**: ALKIS addresses as GML (`fme:adressen` with `strname`, `hausnr`,
//!     `zusatz`, `plz`, `portsname` and a `gml:pos` in EPSG:25832), an element a line.
//!   - **INSPIRE addresses** (AD 4.0 GML; Thuringia's file, Lower Saxony's WFS as
//!     `inspire_ad_wfs.py` keeps it, one GML or many in the zip): an `Address` has a
//!     position in ETRS89 / UTM 32 or 33, its number and the number's additions as
//!     locator designators, and points (`xlink:href`, `#id` or a URI ending in the id)
//!     at its street (`ThoroughfareName`), its administrative units (`AdminUnitName`,
//!     the state's key first in the id), and where given its place (`AddressAreaName`)
//!     and postcode (`PostalDescriptor`). These may come before or after the addresses,
//!     in the same file or another: the names are read first, the addresses in a second
//!     pass. The municipality is the address's lowest administrative unit; an address
//!     in two files (tiles overlap) is read once.
//!
//!   The city states (Berlin, Hamburg, Bremen's two cities) list their boroughs as
//!   municipalities or none: their municipality is the city.

use anyhow::{bail, Context, Result};
use kante_core::geo::{BBox, LatLon};
use kante_core::proj::Crs;
pub use kante_core::swiss::lv95_to_wgs84;
use kante_core::swiss::{split_csv, LV95_E, LV95_N};
use rustc_hash::{FxHashMap, FxHashSet};
use std::io::{BufRead, BufReader, Cursor, Read, Seek};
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

struct Spec {
    country: &'static str,
    min: usize,
    lat: (f64, f64),
    lon: (f64, f64),
    err: &'static str,
}

impl Kind {
    const fn spec(self) -> Spec {
        match self {
            Kind::Swiss => Spec {
                country: "CH",
                min: MIN_ADDRESSES,
                lat: (0.0, 0.0),
                lon: (0.0, 0.0),
                err: "real addresses with coordinates in Switzerland; the file looks cut short or broken",
            },
            Kind::Bev => Spec {
                country: "AT",
                // BEV's register has about 2.5 million addresses; a file with fewer usable ones than this is not it.
                min: 2_000_000,
                // Austria with a margin.
                lat: (46.3, 49.1),
                lon: (9.4, 17.2),
                err: "addresses with a number and coordinates in Austria; the file looks cut short or broken",
            },
            Kind::HkDe => Spec {
                country: "DE",
                // The smallest state register (Bremen) has some 170 000 addresses: a file with fewer usable ones than this is not one.
                min: 50_000,
                // Germany with a margin.
                lat: (47.2, 55.1),
                lon: (5.8, 15.1),
                err: "addresses with a number and coordinates in Germany; not a state's house coordinates, or cut short",
            },
        }
    }

    /// The country whose addresses it holds.
    pub fn country(self) -> &'static str {
        self.spec().country
    }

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

impl Row<'_> {
    /// What a door of the address says: "Bundesgasse 3" ([`Address::label`]).
    pub fn label(&self) -> String {
        format!("{} {}", self.street, self.number).trim().to_string()
    }
}

/// Every real address of a register of `kind` in `path`, within `bbox` if given, handed to `f`; fails (after reading
/// it all) for a file that is not such a register (too few usable rows).
pub fn for_each_of(kind: Kind, path: &Path, bbox: Option<&BBox>, mut f: impl FnMut(&Row)) -> Result<usize> {
    if kind == Kind::Swiss {
        return for_each(path, bbox, f);
    }
    let file = std::fs::File::open(path).with_context(|| format!("open {}", path.display()))?;
    let mut z = zip::ZipArchive::new(file).with_context(|| format!("{} is not a zip file", path.display()))?;
    let valid = match kind {
        Kind::Bev => read_bev(&mut z, path, bbox, &mut f)?,
        Kind::HkDe => {
            let mut keep = |r: &Row| {
                if bbox.is_none_or(|b| b.contains(&r.pos)) {
                    f(r);
                }
            };
            read_de_archive(&mut z, path, 0, &mut keep)?
        }
        Kind::Swiss => unreachable!(),
    };
    let s = kind.spec();
    if valid < s.min {
        bail!("{}: only {valid} {}", path.display(), s.err);
    }
    Ok(valid)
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

/// The files of a register line's path: the file, or a folder's zips (a German state's each), in name order; none
/// where there is nothing (a region without a register has OpenStreetMap's doors and addresses only).
pub fn files(path: &Path) -> Vec<std::path::PathBuf> {
    if path.is_dir() {
        let mut v: Vec<std::path::PathBuf> = std::fs::read_dir(path)
            .map(|rd| rd.flatten().map(|e| e.path()).filter(|p| p.extension().is_some_and(|x| x.eq_ignore_ascii_case("zip"))).collect())
            .unwrap_or_default();
        v.sort();
        v
    } else if path.is_file() {
        vec![path.to_path_buf()]
    } else {
        Vec::new()
    }
}

/// The lines of a text file, as UTF-8, a line that is not read as Latin-1.
fn each_line<R: BufRead>(r: &mut R, mut f: impl FnMut(&str) -> Result<()>) -> Result<()> {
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
                f(s.trim_end_matches(['\r', '\n']))?;
            }
        }
    }
}

/// The names of a zip's entries, in their order (one that cannot be read: empty).
fn zip_names<R: Read + Seek>(z: &zip::ZipArchive<R>) -> Vec<String> {
    (0..z.len()).map(|i| z.name_for_index(i).and_then(|n| n.ok()).map(std::borrow::Cow::into_owned).unwrap_or_default()).collect()
}

fn in_spec(spec: Spec, pos: LatLon) -> bool {
    (spec.lat.0..spec.lat.1).contains(&pos.lat_deg()) && (spec.lon.0..spec.lon.1).contains(&pos.lon_deg())
}

// ---- Austria: BEV relational tables (GEMEINDE / ORTSCHAFT / STRASSE / ADRESSE)

fn bev_col(cols: &[String], name: &str) -> Result<usize> {
    cols.iter().position(|c| c == name).with_context(|| format!("no column {name}"))
}

fn bev_csv<R: Read + Seek>(
    z: &mut zip::ZipArchive<R>,
    path: &Path,
    file: &str,
    need: &[&str],
    with_file_ctx: bool,
    mut row: impl FnMut(&[usize], &[String]),
) -> Result<()> {
    let idx = zip_names(z)
        .iter()
        .position(|n| n.eq_ignore_ascii_case(file))
        .with_context(|| format!("{}: no such file in the zip", path.display()))?;
    let mut r = BufReader::with_capacity(1 << 20, z.by_index(idx)?);
    let mut cols: Option<Vec<usize>> = None;
    let mut n_cols = 0usize;
    let mut v = Vec::new();
    each_line(&mut r, |line| {
        if let Some(c) = &cols {
            // (a farm's name may hold a quoted ";")
            split_csv(line, b';', &mut v);
            if v.len() == n_cols {
                row(c, &v);
            }
        } else {
            split_csv(line.trim_start_matches('\u{feff}'), b';', &mut v);
            let head: Vec<String> = v.iter().map(|c| c.trim().to_string()).collect();
            n_cols = head.len();
            let found: Result<Vec<usize>> = need.iter().map(|x| bev_col(&head, x)).collect();
            cols = Some(if with_file_ctx { found.with_context(|| file.to_string())? } else { found? });
        }
        Ok(())
    })
}

/// Every address of BEV's register (the zip at `path`) with a house number, within `bbox` if given, handed to `f`.
fn read_bev<R: Read + Seek>(z: &mut zip::ZipArchive<R>, path: &Path, bbox: Option<&BBox>, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let mut gem = FxHashMap::default();
    let mut ort = FxHashMap::default();
    let mut str_t = FxHashMap::default();
    bev_csv(z, path, "GEMEINDE.csv", &["GKZ", "GEMEINDENAME"], true, |c, v| {
        gem.insert(v[c[0]].trim().to_string(), v[c[1]].trim().to_string());
    })?;
    bev_csv(z, path, "ORTSCHAFT.csv", &["GKZ", "OKZ", "ORTSNAME"], true, |c, v| {
        ort.insert(format!("{}/{}", v[c[0]].trim(), v[c[1]].trim()), v[c[2]].trim().to_string());
    })?;
    bev_csv(z, path, "STRASSE.csv", &["SKZ", "STRASSENNAME", "ZUSTELLORT"], true, |c, v| {
        str_t.insert(v[c[0]].trim().to_string(), (v[c[1]].trim().to_string(), v[c[2]].trim().to_string()));
    })?;
    let mut valid = 0usize;
    let mut state = String::new();
    bev_csv(z, path, "ADRESSE.csv", &["GKZ", "OKZ", "PLZ", "SKZ", "HNR_ADR_ZUSAMMEN", "GNRADRESSE", "RW", "HW", "EPSG"], false, |c, v| {
        if v[c[5]].trim() == "1" {
            return;
        }
        let number = v[c[4]].trim();
        let (Ok(e), Ok(n), Ok(code)) = (v[c[6]].trim().parse::<f64>(), v[c[7]].trim().parse::<f64>(), v[c[8]].trim().parse::<u32>()) else {
            return;
        };
        if number.is_empty() || !(31254..=31256).contains(&code) {
            return;
        }
        let pos = Crs::MgiGk(code).to_wgs84(e, n);
        if !in_spec(Kind::Bev.spec(), pos) {
            return;
        }
        valid += 1;
        if bbox.is_some_and(|b| !b.contains(&pos)) {
            return;
        }
        let g = v[c[0]].trim();
        let municipality = gem.get(g).map_or("", String::as_str);
        let district = ort.get(&format!("{g}/{}", v[c[1]].trim())).map_or("", String::as_str);
        let (street, loc) = str_t.get(v[c[3]].trim()).map_or((district, ""), |(s, l)| (s.as_str(), l.as_str()));
        let locality = if !loc.is_empty() {
            loc
        } else if district.is_empty() {
            municipality
        } else {
            district
        };
        state.clear();
        state.push_str("AT-");
        if let Some(ch) = g.chars().next() {
            state.push(ch);
        }
        f(&Row { pos, street, number, postcode: v[c[2]].trim(), locality, municipality, canton: "", district, state: &state, country: "AT" });
    })?;
    Ok(valid)
}

// ---- Germany: HK-DE text, Bremen shapefile, Hamburg GML, INSPIRE AD 4.0 GML

const DE_STATES: [&str; 16] = [
    "DE-SH", "DE-HH", "DE-NI", "DE-HB", "DE-NW", "DE-HE", "DE-RP", "DE-BW",
    "DE-BY", "DE-SL", "DE-BE", "DE-BB", "DE-MV", "DE-SN", "DE-ST", "DE-TH",
];

/// ISO 3166-2 of a state's two-digit code (the first two of its municipalities' keys).
fn de_state(code: &str) -> Option<&'static str> {
    let [a, b] = code.as_bytes() else { return None };
    if !(a.is_ascii_digit() && b.is_ascii_digit()) {
        return None;
    }
    let idx = ((a - b'0') * 10 + (b - b'0')).checked_sub(1)?;
    DE_STATES.get(idx as usize).copied()
}

/// One German address of any layout, before it becomes a [`Row`].
struct DeAddr<'a> {
    state: &'static str,
    zone: u8,
    east: f64,
    north: f64,
    street: &'a str,
    hnr: &'a str,
    addition: &'a str,
    postcode: &'a str,
    municipality: &'a str,
    locality: &'a str,
    district: &'a str,
}

/// Hands `a` to `f` as a [`Row`] if it has a number and lies in Germany; whether it did.
fn emit_de(a: &DeAddr, number: &mut String, f: &mut dyn FnMut(&Row)) -> bool {
    let mut e = a.east;
    if e > 10_000_000.0 {
        // "32370279.838": the zone first
        e -= a.zone as f64 * 1_000_000.0;
    }
    let pos = Crs::EtrsUtm(a.zone).to_wgs84(e, a.north);
    if !in_spec(Kind::HkDe.spec(), pos) {
        return false;
    }
    let hnr = a.hnr.trim();
    if hnr.is_empty() || a.street.trim().is_empty() {
        return false;
    }
    // the addition after the number: a letter joined ("16a"), a sub-number after a slash ("13/1", Baden-Württemberg's
    // way of numbering the buildings behind one), a fraction or a bracket after a space ("32 1/2", "13 (134)")
    let addition = a.addition.trim();
    number.clear();
    number.push_str(hnr);
    if addition.starts_with(|c: char| c.is_ascii_digit() || c == '(') {
        number.push(if addition.bytes().all(|b| b.is_ascii_digit()) { '/' } else { ' ' });
    }
    number.push_str(addition);
    let postcode = Some(a.postcode.trim()).filter(|s| s.len() == 5 && s.bytes().all(|b| b.is_ascii_digit())).unwrap_or("");
    let locality = Some(a.locality.trim()).filter(|s| !s.is_empty()).unwrap_or(a.municipality.trim());
    f(&Row {
        pos,
        street: a.street.trim(),
        number,
        postcode,
        locality,
        municipality: a.municipality.trim(),
        canton: "",
        district: a.district.trim(),
        state: a.state,
        country: "DE",
    });
    true
}

fn read_de_text(r: impl Read, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let mut r = BufReader::with_capacity(1 << 20, r);
    let mut v = Vec::new();
    let mut num = String::new();
    let mut valid = 0usize;
    let mut sep = None;
    each_line(&mut r, |line| {
        // The separator of an HK-DE text: `;`, or `,` (Hesse) where a line has no `;` to speak of.
        let s = *sep.get_or_insert_with(|| if line.matches(';').count() >= 10 { b';' } else { b',' });
        split_csv(line, s, &mut v);
        // quality C: a number the cadastre keeps for itself (a farmstead, a shed), not an address; Baden-Württemberg's are
        // eight digits made of the coordinates' last four (HK-DE's description, "Qualität C: katasterinterne Hausnummern")
        if v.len() >= 20 && v[2].trim() != "C" {
            let state = de_state(v[3].trim());
            let zone = v[17].trim().parse::<u8>().ok().filter(|z| (31..=33).contains(z));
            let east = v[18].trim().replace(',', ".").parse::<f64>().ok();
            let north = v[19].trim().replace(',', ".").parse::<f64>().ok();
            if let (Some(state), Some(zone), Some(east), Some(north)) = (state, zone, east, north) {
                let municipality = if matches!(state, "DE-BE" | "DE-HH") { &v[4] } else { &v[10] };
                let at = |i: usize| v.get(i).map_or("", String::as_str);
                let a = DeAddr {
                    state,
                    zone,
                    east,
                    north,
                    street: &v[14],
                    hnr: &v[15],
                    addition: &v[16],
                    postcode: at(20),
                    municipality,
                    locality: at(21),
                    district: &v[12],
                };
                valid += emit_de(&a, &mut num, f) as usize;
            }
        }
        Ok(())
    })?;
    Ok(valid)
}

/// A dBASE table's fields: name (lower case), offset in the record, width.
struct Dbf {
    fields: Vec<(String, usize, usize)>,
    records: usize,
    record_len: usize,
}

fn dbf_header(r: &mut impl Read) -> Result<Dbf> {
    let mut h = [0u8; 32];
    r.read_exact(&mut h)?;
    let records = u32::from_le_bytes(h[4..8].try_into()?) as usize;
    let header_len = u16::from_le_bytes(h[8..10].try_into()?) as usize;
    let record_len = u16::from_le_bytes(h[10..12].try_into()?) as usize;
    let mut rest = vec![0u8; header_len.checked_sub(32).context("dbf header too short")?];
    r.read_exact(&mut rest)?;
    let (mut fields, mut off) = (Vec::new(), 1usize);
    for d in rest.chunks(32) {
        if d[0] == 0x0d || d.len() < 32 {
            break;
        }
        let name = String::from_utf8_lossy(&d[..11]).trim_end_matches('\0').to_ascii_lowercase();
        let width = d[16] as usize;
        fields.push((name, off, width));
        off += width;
    }
    if off > record_len {
        bail!("dbf fields wider than the record");
    }
    Ok(Dbf { fields, records, record_len })
}

/// Bremen's shapefile: the points (`.shp`, small) read first, then the table row by row beside them.
fn read_de_shapefile<R: Read + Seek>(z: &mut zip::ZipArchive<R>, zone: u8, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let ns = zip_names(z);
    let find = |ext: &str| ns.iter().find(|n| n.to_ascii_lowercase().ends_with(ext)).cloned();
    let (shp_name, dbf_name) = (find(".shp").context("no .shp")?, find(".dbf").context("no .dbf")?);
    let mut shp = Vec::new();
    z.by_name(&shp_name)?.read_to_end(&mut shp)?;
    // the points, in the records' order (a null shape: none)
    let mut points: Vec<Option<(f64, f64)>> = Vec::new();
    let mut i = 100;
    while i + 8 <= shp.len() {
        let len = u32::from_be_bytes(shp[i + 4..i + 8].try_into()?) as usize * 2;
        let c = shp.get(i + 8..i + 8 + len).context("shp record cut short")?;
        let kind = i32::from_le_bytes(c.get(..4).context("shp record without a type")?.try_into()?);
        points.push(if kind == 1 && c.len() >= 20 {
            Some((f64::from_le_bytes(c[4..12].try_into()?), f64::from_le_bytes(c[12..20].try_into()?)))
        } else {
            None
        });
        i += 8 + len;
    }
    drop(shp);
    let mut r = BufReader::with_capacity(1 << 20, z.by_name(&dbf_name)?);
    let dbf = dbf_header(&mut r)?;
    if dbf.records != points.len() {
        bail!("{} points but {} rows", points.len(), dbf.records);
    }
    let field = |n: &str| dbf.fields.iter().find(|(name, ..)| name == n).map(|&(_, o, w)| (o, w));
    let need = |n: &str| field(n).with_context(|| format!("no field {n}"));
    let (lan, stn, hnr, adz, plz, onm) = (need("lan")?, need("stn")?, need("hnr")?, need("adz")?, need("plz")?, need("onm")?);
    let ott = field("ott");
    let mut rec = vec![0u8; dbf.record_len];
    let mut num = String::new();
    let mut valid = 0usize;
    for p in points {
        r.read_exact(&mut rec)?;
        let Some((east, north)) = p else { continue };
        if rec[0] == b'*' {
            continue;
        }
        let s = |(o, w): (usize, usize)| std::str::from_utf8(&rec[o..o + w]).unwrap_or("").trim();
        let Some(state) = de_state(s(lan)) else { continue };
        let a = DeAddr {
            state,
            zone,
            east,
            north,
            street: s(stn),
            hnr: s(hnr),
            addition: s(adz),
            postcode: s(plz),
            municipality: s(onm),
            locality: s(onm),
            district: ott.map(s).filter(|d| d.bytes().any(|b| !b.is_ascii_digit())).unwrap_or(""),
        };
        valid += emit_de(&a, &mut num, f) as usize;
    }
    Ok(valid)
}

/// The text of `<tag>…</tag>` in `line`, entities decoded; `<tag/>` is empty.
fn element(line: &str, tag: &str) -> Option<String> {
    let open = format!("<{tag}>");
    if line.contains(&format!("<{tag}/>")) {
        return Some(String::new());
    }
    let from = line.find(&open)? + open.len();
    let to = from + line[from..].find("</")?;
    Some(line[from..to].replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"").replace("&apos;", "'").replace("&amp;", "&"))
}

/// Hamburg's GML: the elements of an `fme:adressen` gathered line by line, handed on at its end.
fn read_hh_gml(r: impl Read, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let mut r = BufReader::with_capacity(1 << 20, r);
    #[derive(Default)]
    struct HhAddr {
        street: String,
        hnr: String,
        addition: String,
        postcode: String,
        locality: String,
        pos: Option<(f64, f64)>,
    }
    let mut a = HhAddr::default();
    let mut num = String::new();
    let mut valid = 0usize;
    let mut zone = 32u8;
    each_line(&mut r, |line| {
        let line = line.trim();
        if line.contains("srsName=\"EPSG:25833\"") {
            zone = 33;
        } else if line.contains("srsName=\"EPSG:25832\"") {
            zone = 32;
        }
        if let Some(s) = element(line, "fme:strname") {
            a.street = s;
        } else if let Some(s) = element(line, "fme:hausnr") {
            a.hnr = s;
        } else if let Some(s) = element(line, "fme:zusatz") {
            a.addition = s;
        } else if let Some(s) = element(line, "fme:plz") {
            a.postcode = s;
        } else if let Some(s) = element(line, "fme:portsname") {
            a.locality = s;
        } else if let Some(s) = element(line, "gml:pos") {
            a.pos = parse_pos(&s);
        } else if line.starts_with("</fme:adressen>") {
            if let Some((east, north)) = a.pos {
                let x = DeAddr {
                    state: "DE-HH",
                    zone,
                    east,
                    north,
                    street: &a.street,
                    hnr: &a.hnr,
                    addition: &a.addition,
                    postcode: &a.postcode,
                    municipality: "Hamburg",
                    locality: &a.locality,
                    district: "",
                };
                valid += emit_de(&x, &mut num, f) as usize;
            }
            a = HhAddr::default();
        }
        Ok(())
    })?;
    Ok(valid)
}

// ---- Streaming XML reader for INSPIRE AD 4.0 GML

enum Tok<'a> {
    /// a start tag: its local name, the whole tag (its attributes), whether it closes itself (`<a/>`)
    Open(&'a str, &'a str, bool),
    /// an end tag's local name
    Close(&'a str),
    /// a text, trimmed, entities not decoded
    Text(&'a str),
}

/// A GML file a tag or a text at a time: as much XML as INSPIRE's addresses need (declarations, comments and processing
/// instructions skipped, a text of white space none), whether laid out an element a line or not.
fn xml_walk(r: impl Read, mut on: impl FnMut(Tok<'_>)) -> Result<()> {
    let mut r = BufReader::with_capacity(1 << 20, r);
    let mut buf = Vec::new();
    let mut in_tag = false;
    /// A tag's name without its namespace prefix ("ad:Address" and "Address": "Address").
    fn local(t: &str) -> &str {
        let n = t.split(|c: char| c.is_ascii_whitespace() || c == '/').next().unwrap_or("");
        n.rsplit(':').next().unwrap_or(n)
    }
    loop {
        buf.clear();
        let delim = if in_tag { b'>' } else { b'<' };
        if r.read_until(delim, &mut buf)? == 0 {
            return Ok(());
        }
        let tag = in_tag;
        in_tag = !tag;
        if buf.last() == Some(&delim) {
            buf.pop();
        }
        if tag {
            if matches!(buf.first(), None | Some(b'?' | b'!')) {
                continue;
            }
            let s = std::str::from_utf8(&buf).context("GML not in UTF-8")?;
            let tok = if let Some(rest) = s.strip_prefix('/') {
                Tok::Close(local(rest))
            } else {
                Tok::Open(local(s), s, s.ends_with('/'))
            };
            on(tok);
        } else if buf.iter().any(|b| !b.is_ascii_whitespace()) {
            let s = std::str::from_utf8(&buf).context("GML not in UTF-8")?;
            on(Tok::Text(s.trim()));
        }
    }
}

/// An attribute's value in a tag, as written (`name="…"` or `name='…'`).
fn xml_attr<'a>(tag: &'a str, name: &str) -> Option<&'a str> {
    let mut from = 0;
    while let Some(i) = tag[from..].find(name) {
        let at = from + i;
        if tag[..at].ends_with(|c: char| c.is_ascii_whitespace()) {
            if let Some(rest) = tag[at + name.len()..].strip_prefix('=') {
                for q in ['"', '\''] {
                    if let Some(v) = rest.strip_prefix(q) {
                        return v.find(q).map(|j| &v[..j]);
                    }
                }
            }
        }
        from = at + name.len();
    }
    None
}

/// A text with XML's entities decoded (the five named ones and numbers).
fn xml_unescape(s: &str) -> std::borrow::Cow<'_, str> {
    if !s.contains('&') {
        return s.into();
    }
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(i) = rest.find('&') {
        out.push_str(&rest[..i]);
        rest = &rest[i..];
        let end = rest.find(';').filter(|&e| e <= 10);
        let c = end.and_then(|e| match &rest[1..e] {
            "amp" => Some('&'),
            "lt" => Some('<'),
            "gt" => Some('>'),
            "quot" => Some('"'),
            "apos" => Some('\''),
            n if n.starts_with("#x") || n.starts_with("#X") => u32::from_str_radix(&n[2..], 16).ok().and_then(char::from_u32),
            n if n.starts_with('#') => n[1..].parse().ok().and_then(char::from_u32),
            _ => None,
        });
        if let (Some(c), Some(e)) = (c, end) {
            out.push(c);
            rest = &rest[e + 1..];
        } else {
            out.push('&');
            rest = &rest[1..];
        }
    }
    out.push_str(rest);
    out.into()
}

/// An id as a number (FNV-1a), for the tables of names and of the addresses read.
fn fnv1a(id: &str) -> u64 {
    id.bytes().fold(0xcbf2_9ce4_8422_2325, |h, b| (h ^ b as u64).wrapping_mul(0x0000_0100_0000_01b3))
}

/// The id a reference points at: after its `#`, or a URI's last part.
fn href_id(href: &str) -> &str {
    href.rsplit(['#', '/']).next().unwrap_or(href)
}

fn parse_pos(s: &str) -> Option<(f64, f64)> {
    let mut it = s.split_whitespace().map(str::parse::<f64>);
    Some((it.next()?.ok()?, it.next()?.ok()?))
}

/// What INSPIRE addresses point at, by id: street names, administrative units (their level, 1 to 6, and name), places
/// and postcodes.
#[derive(Default)]
struct InspireNames {
    streets: FxHashMap<u64, String>,
    units: FxHashMap<u64, (u8, String)>,
    areas: FxHashMap<u64, String>,
    postcodes: FxHashMap<u64, String>,
}

#[derive(Clone, Copy, PartialEq)]
enum InspireKind {
    Street,
    Unit,
    Area,
    Postcode,
}

fn inspire_kind(local: &str) -> Option<InspireKind> {
    Some(match local {
        "ThoroughfareName" => InspireKind::Street,
        "AdminUnitName" => InspireKind::Unit,
        "AddressAreaName" => InspireKind::Area,
        "PostalDescriptor" => InspireKind::Postcode,
        _ => return None,
    })
}

/// INSPIRE addresses in the zip's GML files (`members`): the names in all of them first, then the addresses.
fn read_inspire<R: Read + Seek>(z: &mut zip::ZipArchive<R>, members: &[usize], f: &mut dyn FnMut(&Row)) -> Result<usize> {
    // The first pass over a GML: the names of the features addresses point at.
    let mut names = InspireNames::default();
    for &mi in members {
        let mut feature: Option<InspireKind> = None;
        let mut id = 0u64;
        let mut level = 0u8;
        let mut name: Option<String> = None;
        let mut want = false;
        xml_walk(z.by_index(mi)?, |t| {
            let wanted = std::mem::take(&mut want);
            match t {
                Tok::Open(local, tag, empty) => {
                    if let (Some(k), Some(i)) = (inspire_kind(local), xml_attr(tag, "gml:id")) {
                        feature = Some(k);
                        id = fnv1a(i);
                        level = 0;
                        name = None;
                        return;
                    }
                    let Some(k) = feature else { return };
                    match local {
                        // ".../AdministrativeHierarchyLevel/6thOrder"
                        "level" => {
                            level = xml_attr(tag, "xlink:href")
                                .map(|h| href_id(h).trim_end_matches(|c: char| !c.is_ascii_digit()).parse().unwrap_or(0))
                                .unwrap_or(0);
                        }
                        "text" if k != InspireKind::Postcode && name.is_none() && !empty => want = true,
                        "postCode" if k == InspireKind::Postcode && name.is_none() && !empty => want = true,
                        _ => {}
                    }
                }
                Tok::Text(s) if wanted => name = Some(xml_unescape(s).into_owned()),
                Tok::Close(local) => {
                    let Some(k) = feature.filter(|&k| inspire_kind(local) == Some(k)) else { return };
                    if let Some(s) = name.take() {
                        match k {
                            InspireKind::Street => {
                                names.streets.insert(id, s);
                            }
                            InspireKind::Unit => {
                                names.units.insert(id, (level, s));
                            }
                            InspireKind::Area => {
                                names.areas.insert(id, s);
                            }
                            InspireKind::Postcode => {
                                names.postcodes.insert(id, s);
                            }
                        }
                    }
                    feature = None;
                }
                _ => {}
            }
        })?;
    }

    #[derive(Default)]
    struct InspireAddr {
        id: u64,
        pos: Option<(f64, f64)>,
        hnr: String,
        extension: String,
        second: String,
        street: Option<u64>,
        area: Option<u64>,
        postcode: Option<u64>,
        /// the units pointed at, with the state their key begins with
        units: Vec<(u64, Option<&'static str>)>,
        in_designator: bool,
        designator: String,
        kind: String,
    }
    #[derive(Clone, Copy, PartialEq)]
    enum Want {
        Nothing,
        Pos,
        Designator,
    }

    // The second pass: the addresses, each handed to `f` once (`seen`: the ids read in this zip).
    let mut seen = FxHashSet::default();
    let mut valid = 0usize;
    let mut num = String::new();
    for &mi in members {
        let mut a = InspireAddr::default();
        let mut inside = false;
        let mut want = Want::Nothing;
        let mut zone = 0u8;
        xml_walk(z.by_index(mi)?, |t| {
            let wanted = std::mem::replace(&mut want, Want::Nothing);
            match t {
                Tok::Open(local, tag, empty) => {
                    // the CRS where it is named (the point, or the whole collection): ETRS89 / UTM 32 or 33, others not read
                    if let Some(srs) = xml_attr(tag, "srsName") {
                        zone = if srs.ends_with("25832") {
                            32
                        } else if srs.ends_with("25833") {
                            33
                        } else {
                            0
                        };
                    }
                    if local == "Address" {
                        if let Some(i) = xml_attr(tag, "gml:id") {
                            a = InspireAddr { id: fnv1a(i), ..InspireAddr::default() };
                            inside = true;
                        }
                        return;
                    }
                    if !inside || (empty && local != "type" && local != "component") {
                        return;
                    }
                    match local {
                        "pos" if a.pos.is_none() => want = Want::Pos,
                        "LocatorDesignator" => {
                            a.in_designator = true;
                            a.designator.clear();
                            a.kind.clear();
                        }
                        "designator" if a.in_designator => want = Want::Designator,
                        // ".../LocatorDesignatorTypeValue/addressNumber"
                        "type" if a.in_designator => {
                            a.kind = xml_attr(tag, "xlink:href").map(href_id).unwrap_or("").to_string();
                        }
                        "component" => {
                            let Some(target) = xml_attr(tag, "xlink:href").map(href_id) else { return };
                            let h = fnv1a(target);
                            if names.streets.contains_key(&h) {
                                a.street = Some(h);
                            } else if names.units.contains_key(&h) {
                                // the AdV's ids: "AdminUnitName_<key>", the key's first two digits the state's
                                let key = target.rsplit('_').next().unwrap_or("");
                                a.units.push((h, key.get(..2).and_then(de_state)));
                            } else if names.areas.contains_key(&h) {
                                a.area = Some(h);
                            } else if names.postcodes.contains_key(&h) {
                                a.postcode = Some(h);
                            }
                        }
                        _ => {}
                    }
                }
                Tok::Text(s) => match wanted {
                    Want::Pos => a.pos = parse_pos(s),
                    Want::Designator => a.designator = xml_unescape(s).into_owned(),
                    Want::Nothing => {}
                },
                Tok::Close("LocatorDesignator") if inside => {
                    let d = std::mem::take(&mut a.designator);
                    match a.kind.as_str() {
                        "addressNumber" => a.hnr = d,
                        "addressNumberExtension" => a.extension = d,
                        "addressNumber2ndExtension" => a.second = d,
                        _ => {}
                    }
                    a.in_designator = false;
                }
                Tok::Close("Address") if inside => {
                    inside = false;
                    let (Some((east, north)), true) = (a.pos, zone == 32 || zone == 33) else { return };
                    if !seen.insert(a.id) {
                        return;
                    }
                    let Some(state) = a.units.iter().find_map(|u| u.1) else { return };
                    let municipality = a.units.iter().filter_map(|u| names.units.get(&u.0)).max_by_key(|u| u.0).map_or("", |u| u.1.as_str());
                    fn get(m: &FxHashMap<u64, String>, h: Option<u64>) -> &str {
                        h.and_then(|h| m.get(&h)).map_or("", String::as_str)
                    }
                    a.extension.push_str(&a.second);
                    let addr = DeAddr {
                        state,
                        zone,
                        east,
                        north,
                        street: get(&names.streets, a.street),
                        hnr: &a.hnr,
                        addition: &a.extension,
                        postcode: get(&names.postcodes, a.postcode),
                        municipality,
                        locality: "",
                        district: get(&names.areas, a.area),
                    };
                    valid += emit_de(&addr, &mut num, f) as usize;
                }
                Tok::Close(_) => {}
            }
        })?;
    }
    Ok(valid)
}

/// The UTM zone a shapefile's `.prj` names (32 where it says none or cannot be read).
fn prj_zone<R: Read + Seek>(z: &mut zip::ZipArchive<R>, ns: &[String]) -> u8 {
    let Some(i) = ns.iter().position(|n| n.ends_with(".prj")) else { return 32 };
    let mut s = String::new();
    if z.by_index(i).ok().and_then(|mut e| e.read_to_string(&mut s).ok()).is_none() {
        return 32;
    }
    if s.contains("Zone_33") || s.contains("zone 33") || s.contains("Zone 33") {
        33
    } else {
        32
    }
}

/// The addresses of a zip of any of the layouts (a zip in it is opened too).
fn read_de_archive<R: Read + Seek>(z: &mut zip::ZipArchive<R>, path: &Path, depth: u8, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let ns: Vec<String> = zip_names(z).into_iter().map(|n| n.to_ascii_lowercase()).collect();
    let has = |ext: &str| ns.iter().any(|n| n.ends_with(ext));
    if has(".gml") {
        let gml: Vec<usize> = (0..ns.len()).filter(|&i| ns[i].ends_with(".gml")).collect();
        let mut head = Vec::new();
        z.by_index(gml[0])?.take(1 << 16).read_to_end(&mut head)?;
        // The namespace that marks a GML as INSPIRE addresses.
        const INSPIRE: &[u8] = b"inspire.ec.europa.eu/schemas/ad/";
        if head.windows(INSPIRE.len()).any(|w| w == INSPIRE) {
            return read_inspire(z, &gml, f);
        }
        return read_hh_gml(z.by_index(gml[0])?, f);
    }
    if has(".shp") && has(".dbf") {
        let zone = prj_zone(z, &ns);
        return read_de_shapefile(z, zone, f);
    }
    // the addresses: the largest text file (beside them: counts, keys, notes)
    let mut best: Option<(u64, usize)> = None;
    for i in 0..z.len() {
        let e = z.by_index(i)?;
        let name = e.name().map(|n| n.to_ascii_lowercase()).unwrap_or_default();
        if (name.ends_with(".txt") || name.ends_with(".csv")) && best.is_none_or(|b| e.size() > b.0) {
            best = Some((e.size(), i));
        }
    }
    if let Some((_, i)) = best {
        return read_de_text(z.by_index(i)?, f);
    }
    if depth == 0 && has(".zip") {
        let i = ns.iter().position(|n| n.ends_with(".zip")).unwrap();
        let mut inner = Vec::new();
        z.by_index(i)?.read_to_end(&mut inner)?;
        let mut z2 = zip::ZipArchive::new(Cursor::new(inner)).with_context(|| format!("{}: the zip in it is not one", path.display()))?;
        return read_de_archive(&mut z2, path, 1, f);
    }
    bail!("{}: no house coordinates in the zip (a text file, a shapefile, GML or INSPIRE addresses)", path.display())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    #[test]
    fn a_register_with_the_right_header_but_no_usable_rows_is_refused() {
        let dir = std::env::temp_dir().join(format!("kante-register-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("adr.csv.zip");
        for body in ["", "real;3;x;y;Bahnhofstrasse\n", "real;3;2600000;1200000;Bahnhofstrasse\n"] {
            let f = std::fs::File::create(&path).unwrap();
            let mut z = zip::ZipWriter::new(f);
            z.start_file("adr.csv", zip::write::SimpleFileOptions::default()).unwrap();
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

    fn mk_zip(files: &[(&str, &[u8])]) -> Vec<u8> {
        let mut w = zip::ZipWriter::new(Cursor::new(Vec::new()));
        let o = zip::write::SimpleFileOptions::default();
        for (name, body) in files {
            w.start_file(*name, o).unwrap();
            w.write_all(body).unwrap();
        }
        w.finish().unwrap().into_inner()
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
        let adresse = format!(
            "\u{feff}ADRCD;GKZ;OKZ;PLZ;SKZ;ZAEHLSPRENGEL;HAUSNRTEXT;HAUSNRZAHL1;HAUSNRBUCHSTABE1;HAUSNRVERBINDUNG1;HAUSNRZAHL2;HAUSNRBUCHSTABE2;HAUSNRBEREICH;HNR_ADR_ZUSAMMEN;GNRADRESSE;HOFNAME;RW;HW;EPSG;QUELLADRESSE;BESTIMMUNGSART\n{}\n",
            rows.join("\n")
        );
        let bytes = mk_zip(&[
            ("GEMEINDE.csv", "\u{feff}GKZ;GEMEINDENAME\n\"10101\";\"Eisenstadt\"\n\"70101\";\"Innsbruck\"\n".as_bytes()),
            ("ORTSCHAFT.csv", "\u{feff}GKZ;OKZ;ORTSNAME\n\"10101\";\"00002\";\"Kleinhöflein im Burgenland\"\n\"70101\";\"00001\";\"Innsbruck\"\n".as_bytes()),
            ("STRASSE.csv", "\u{feff}SKZ;STRASSENNAME;STRASSENNAMENZUSATZ;SZUSADRBEST;GKZ;ZUSTELLORT;ZUSTELLORT_ID\n\"000002\";\"Untere Kirchberggasse\";\"\";0;\"10101\";\"Eisenstadt\";\"15650\"\n".as_bytes()),
            ("ADRESSE.csv", adresse.as_bytes()),
        ]);
        std::fs::write(&path, bytes).unwrap();
        let mut got = Vec::new();
        let r = for_each_of(Kind::Bev, &path, None, |r| {
            got.push((r.street.to_string(), r.number.to_string(), r.postcode.to_string(), r.locality.to_string(), r.municipality.to_string(), r.district.to_string(), r.state.to_string(), r.pos));
        });
        // too few rows to be the register
        assert!(r.is_err());
        assert_eq!(got.len(), 3);
        assert_eq!((got[0].0.as_str(), got[0].1.as_str(), got[0].2.as_str(), got[0].3.as_str(), got[0].4.as_str()), ("Untere Kirchberggasse", "5", "7000", "Eisenstadt", "Eisenstadt"));
        assert_eq!((got[0].5.as_str(), got[0].6.as_str()), ("Kleinhöflein im Burgenland", "AT-1"));
        assert_eq!(got[1].1, "7");
        assert_eq!((got[2].0.as_str(), got[2].6.as_str()), ("Innsbruck", "AT-7"));
        // EPSG:31254 −70 000, 240 000 as PROJ gives it (kante_core::proj's tests)
        assert!(got[2].7.dist_m(&LatLon::from_deg(47.295065934, 9.407537440)) < 0.05);
        std::fs::remove_dir_all(&dir).ok();
    }

    type DeOut = (String, String, String, String, String, String, String, LatLon);

    fn de_rows(text: &str) -> Vec<DeOut> {
        let mut out = Vec::new();
        read_de_text(text.as_bytes(), &mut |r: &Row| {
            out.push((r.street.into(), r.number.into(), r.postcode.into(), r.municipality.into(), r.locality.into(), r.district.into(), r.state.into(), r.pos));
        })
        .unwrap();
        out
    }

    #[test]
    fn reads_the_text_layouts() {
        // the first rows of NRW's, Berlin's, Saxony's and Hesse's files, a zone-first easting, and a row without number
        let nrw = "N;DENW01HK10000a4O;B;05;Nordrhein-Westfalen;9;Arnsberg;11;Bochum;000;Bochum;0000;;04176;Wilhelm-Leithe-Weg;76;a;32;370473.340;5703695.059;2026-10-01";
        let be = ";DEBE00YY2GG000L4;A;11;Berlin;0;;00;;002;Friedrichshain-Kreuzberg;0201;Friedrichshain;10633;Pauline-Staegemann-Straße;6;;33;392931.938;5820647.869;10249;;;;;2026-10-01";
        let zone_first = "N;DENW01HK10000a1o;A;05;Nordrhein-Westfalen;9;Arnsberg;11;Bochum;000;Bochum;0000;;04086;Obertor;50;;32;32370279.838;5705335.366;2026-10-01";
        let no_number = "N;x;A;05;NRW;9;;11;;000;Bochum;0000;;1;Weg;;;32;370473.340;5703695.059";
        let r = de_rows(&[nrw, be, zone_first, no_number].join("\r\n"));
        assert_eq!(r.len(), 3);
        assert_eq!((r[0].0.as_str(), r[0].1.as_str(), r[0].2.as_str(), r[0].3.as_str(), r[0].6.as_str()), ("Wilhelm-Leithe-Weg", "76a", "", "Bochum", "DE-NW"));
        assert_eq!((r[1].0.as_str(), r[1].2.as_str(), r[1].3.as_str(), r[1].5.as_str(), r[1].6.as_str()), ("Pauline-Staegemann-Straße", "10249", "Berlin", "Friedrichshain", "DE-BE"));
        // EPSG:25833 and 25832 as PROJ gives them (kante_core::proj's tests)
        assert!(r[1].7.dist_m(&LatLon::from_deg(52.525401438, 13.421796143)) < 0.05);
        assert!(r[2].7.dist_m(&LatLon::from_deg(51.484274860, 7.131745305)) < 0.05);

        // a header line; the postal locality where the state gives it
        let sn = "nba;oid;qua;landschl;land;regbezschl;regbez;kreisschl;kreis;gmdschl;gmd;ottschl;ott;strschl;str;hnr;adz;zone;ostwert;nordwert;postplz;postonm;postonmzus;postott\r\n\
                  N;DESNALK0133000dU;A;14;Freistaat Sachsen;5;NUTS 2-Region Chemnitz;11;Kreisfreie Stadt Chemnitz;000;Stadt Chemnitz;0010;Zentrum;01570;Straße der Nationen;112;;33;354330.303;5634651.954;09111;Chemnitz;Sachs;Zentrum";
        let r = de_rows(sn);
        assert_eq!(r.len(), 1);
        assert_eq!((r[0].2.as_str(), r[0].3.as_str(), r[0].4.as_str(), r[0].6.as_str()), ("09111", "Stadt Chemnitz", "Chemnitz", "DE-SN"));

        // Hesse: commas and quotes
        let he = "nba,oid,qua,landschl,land,regbezschl,regbez,kreissch,kreis,gmdschl,gmd,ottschl,ott,strschl,str,hnr,adz,zone,ostwert,nordwert\r\n\
                  N,DEHE06180000xaUk,A,\"06\",Hessen,\"6\",Kassel,\"11\",Kreisfreie Stadt Kassel,\"000\",Kassel,\"1530\",Kassel,\"00022\",Akazienweg,\"3\",A,\"32\",\"534215.816\",\"5685098.32\"";
        let r = de_rows(he);
        assert_eq!(r.len(), 1);
        assert_eq!((r[0].0.as_str(), r[0].1.as_str(), r[0].3.as_str(), r[0].6.as_str()), ("Akazienweg", "3A", "Kassel", "DE-HE"));
    }

    #[test]
    fn a_cadastres_own_number_is_no_address_and_a_numbered_addition_stays_apart() {
        // Baden-Württemberg's rows as published: quality C, the cadastre's own number for a building without an address
        // (here the easting's and northing's last four digits), and a number with its sub-number ("13/1")
        let bw = |qua: &str, street: &str, hnr: &str, adz: &str| {
            format!("N;DEBWhk010007p60w;{qua};08;Baden-Württemberg;3;Freiburg;15;Breisgau-Hochschwarzwald;064;Kirchzarten;0000;;22928;{street};{hnr};{adz};32;423975.415;5313003.363;;;;;;2026-10-08")
        };
        let text = [
            bw("C", "Keltenring", "39753003", ""),
            bw("C", "Keltenring", "4", ""),
            bw("A", "Keltenring", "14", ""),
            bw("A", "Eisinger Straße", "13", "1"),
            bw("A", "Am Grün", "32", "1/2"),
            bw("B", "Keltenring", "16", "a"),
            bw("A", "Strandstraße", "13", "(134)"),
            bw("A", "Jakobstraße", "156", "/158"),
        ]
        .join("\n");
        let numbers: Vec<String> = de_rows(&text).into_iter().map(|r| format!("{} {}", r.0, r.1)).collect();
        assert_eq!(numbers, ["Keltenring 14", "Eisinger Straße 13/1", "Am Grün 32 1/2", "Keltenring 16a", "Strandstraße 13 (134)", "Jakobstraße 156/158"]);
    }

    #[test]
    fn reads_hamburgs_gml() {
        let gml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<fme:FeatureCollection>\n<fme:featureMember>\n<fme:adressen gml:id=\"id1\">\n\
                   <fme:strasse>H0220</fme:strasse>\n<fme:strname>1. Hafenstraße</fme:strname>\n<fme:hausnr>1</fme:hausnr>\n<fme:zusatz/>\n\
                   <fme:plz>21079</fme:plz>\n<fme:portsname>Hamburg</fme:portsname>\n<gml:pointProperty>\n<gml:Point srsName=\"EPSG:25832\" srsDimension=\"2\">\n\
                   <gml:pos>564482.4610000001 5925077.720000001</gml:pos>\n</gml:Point>\n</gml:pointProperty>\n</fme:adressen>\n</fme:featureMember>\n\
                   <fme:featureMember>\n<fme:adressen gml:id=\"id2\">\n<fme:strname>A &amp; B</fme:strname>\n<fme:hausnr>3</fme:hausnr>\n<fme:zusatz>b</fme:zusatz>\n\
                   <fme:plz>20095</fme:plz>\n<gml:pos>566000 5934000</gml:pos>\n</fme:adressen>\n</fme:featureMember>\n</fme:FeatureCollection>\n";
        let mut out = Vec::new();
        assert_eq!(
            read_hh_gml(gml.as_bytes(), &mut |r: &Row| out.push((r.street.to_string(), r.number.to_string(), r.postcode.to_string(), r.municipality.to_string(), r.state.to_string()))).unwrap(),
            2
        );
        assert_eq!(out[0], ("1. Hafenstraße".to_string(), "1".to_string(), "21079".to_string(), "Hamburg".to_string(), "DE-HH".to_string()));
        assert_eq!(out[1].0, "A & B");
        assert_eq!(out[1].1, "3b");
    }

    type ZipRow = (String, String, String, String, String, String, LatLon);

    /// A zip of the given files, read as a register.
    fn read_zip(files: &[(&str, &str)]) -> (usize, Vec<ZipRow>) {
        let bytes = mk_zip(&files.iter().map(|&(n, b)| (n, b.as_bytes())).collect::<Vec<_>>());
        let mut z = zip::ZipArchive::new(Cursor::new(bytes)).unwrap();
        let mut out = Vec::new();
        let n = read_de_archive(&mut z, Path::new("x.zip"), 0, &mut |r: &Row| {
            out.push((r.street.into(), r.number.into(), r.postcode.into(), r.municipality.into(), r.district.into(), r.state.into(), r.pos));
        })
        .unwrap();
        (n, out)
    }

    /// An INSPIRE address: its id, CRS, position, number designators (value, type) and what it points at.
    fn inspire_address(prefix: &str, id: &str, srs: &str, pos: &str, designators: &[(&str, &str)], refs: &[String]) -> String {
        let p = prefix;
        let mut s = format!("<{p}Address gml:id=\"{id}\">\n<{p}position>\n<{p}GeographicPosition>\n<{p}geometry>\n<gml:Point gml:id=\"P_{id}\" srsName=\"{srs}\">\n<gml:pos>{pos}</gml:pos>\n</gml:Point>\n</{p}geometry>\n<{p}default>true</{p}default>\n</{p}GeographicPosition>\n</{p}position>\n<{p}locator>\n<{p}AddressLocator>\n");
        for (value, kind) in designators {
            s += &format!("<{p}designator>\n<{p}LocatorDesignator>\n<{p}designator>{value}</{p}designator>\n<{p}type xlink:href=\"http://inspire.ec.europa.eu/codelist/LocatorDesignatorTypeValue/{kind}\"></{p}type>\n</{p}LocatorDesignator>\n</{p}designator>\n");
        }
        s += &format!("<{p}level xlink:href=\"http://inspire.ec.europa.eu/codelist/LocatorLevelValue/siteLevel\"/>\n</{p}AddressLocator>\n</{p}locator>\n");
        for r in refs {
            s += &format!("<{p}component xlink:href=\"{r}\"/>\n");
        }
        s + &format!("</{p}Address>\n")
    }

    /// A named feature of INSPIRE addresses (a street, an administrative unit of a level, a place).
    fn inspire_name(prefix: &str, kind: &str, id: &str, name: &str, level: Option<&str>) -> String {
        let p = prefix;
        let level = level.map(|l| format!("<{p}level xlink:href=\"http://inspire.ec.europa.eu/codelist/AdministrativeHierarchyLevel/{l}\"/>\n")).unwrap_or_default();
        format!("<{p}{kind} gml:id=\"{id}\">\n<{p}inspireId><base:Identifier><base:localId>{kind}_DENI0001</base:localId></base:Identifier></{p}inspireId>\n<{p}name>\n<gn:GeographicalName>\n<gn:language>deu</gn:language>\n<gn:spelling>\n<gn:SpellingOfName>\n<gn:text>{name}</gn:text>\n<gn:script>Latn</gn:script>\n</gn:SpellingOfName>\n</gn:spelling>\n</gn:GeographicalName>\n</{p}name>\n{level}</{p}{kind}>\n")
    }

    const AD_HEAD: &str = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<base:SpatialDataSet xmlns:ad=\"http://inspire.ec.europa.eu/schemas/ad/4.0\" xmlns:base=\"http://inspire.ec.europa.eu/schemas/base/3.3\" xmlns:gml=\"http://www.opengis.net/gml/3.2\">\n";
    const WFS_HEAD: &str = "<?xml version='1.0' encoding='utf-8'?><wfs:FeatureCollection xmlns=\"http://inspire.ec.europa.eu/schemas/ad/4.0\" xmlns:wfs=\"http://www.opengis.net/wfs/2.0\" xmlns:gml=\"http://www.opengis.net/gml/3.2\">\n";

    #[test]
    fn reads_thuringias_inspire_addresses() {
        // as Thuringia's file has them: the addresses first, their names after, references within the file
        let refs: Vec<String> = ["AdminUnitName_16", "ThoroughfareName_1605100001001", "AdminUnitName_160", "AdminUnitName_16051", "AdminUnitName_16051000"].iter().map(|r| format!("#{r}")).collect();
        let epsg = "http://www.opengis.net/def/crs/EPSG/0/25832";
        let gml = [
            AD_HEAD.to_string(),
            inspire_address("ad:", "Address_1", epsg, "642331.705 5649942.648", &[("12", "addressNumber"), ("a", "addressNumberExtension")], &refs),
            inspire_address("ad:", "Address_2", epsg, "642400 5649900", &[], &refs),
            inspire_name("ad:", "AdminUnitName", "AdminUnitName_16", "Thüringen", Some("2ndOrder")),
            "<ad:AdminUnitName gml:id=\"AdminUnitName_160\"><ad:name><gn:GeographicalName><gn:spelling><gn:SpellingOfName><gn:text></gn:text></gn:SpellingOfName></gn:spelling></gn:GeographicalName></ad:name><ad:level xlink:href=\"http://inspire.ec.europa.eu/codelist/AdministrativeHierarchyLevel/3rdOrder\"></ad:level></ad:AdminUnitName>\n".to_string(),
            inspire_name("ad:", "AdminUnitName", "AdminUnitName_16051", "Kreisfreie Stadt Erfurt", Some("4thOrder")),
            inspire_name("ad:", "AdminUnitName", "AdminUnitName_16051000", "Erfurt", Some("6thOrder")),
            inspire_name("ad:", "ThoroughfareName", "ThoroughfareName_1605100001001", "Anger", None),
            "</base:SpatialDataSet>\n".to_string(),
        ]
        .concat();
        let (n, out) = read_zip(&[("hk_ad_2025_Q1_25832.gml", &gml)]);
        // the address without a number is none
        assert_eq!(n, 1);
        let r = &out[0];
        assert_eq!((r.0.as_str(), r.1.as_str(), r.2.as_str(), r.3.as_str(), r.4.as_str(), r.5.as_str()), ("Anger", "12a", "", "Erfurt", "", "DE-TH"));
        assert!((r.6.lat_deg() - 50.98).abs() < 0.05 && (r.6.lon_deg() - 11.03).abs() < 0.05, "{:?}", r.6);
    }

    #[test]
    fn reads_lower_saxonys_inspire_addresses_in_pieces() {
        // as inspire_ad_wfs.py keeps Lower Saxony's: tiles of addresses (an address on two tiles' edge in both), the
        // names in a piece of their own, after; no prefix, references by URI, the CRS's name in lower case
        let uri = |id: &str| format!("https://registry.gdi-de.org/id/de.ni.land.geobasisdaten.inspire.ad.alkis/{id}");
        let epsg = "http://www.opengis.net/def/crs/epsg/0/25832";
        let a = inspire_address(
            "",
            "Address_A",
            epsg,
            "550000 5800000",
            &[("7", "addressNumber"), ("1", "addressNumberExtension")],
            &["AdminUnitName_03241001", "ThoroughfareName_0324100100001", "AddressAreaName_0324100101", "PostalDescriptor_30159", "AdminUnitName_03"].map(uri),
        );
        let b = inspire_address("", "Address_B", epsg, "550100 5800100", &[("3", "addressNumber")], &["AdminUnitName_03", "AdminUnitName_03241001", "ThoroughfareName_0324100100002"].map(uri));
        let elsewhere = inspire_address("", "Address_C", "http://www.opengis.net/def/crs/EPSG/0/4258", "52.37 9.74", &[("5", "addressNumber")], &["AdminUnitName_03241001", "ThoroughfareName_0324100100002"].map(uri));
        let member = |s: &str| format!("<wfs:member>\n{s}</wfs:member>\n");
        let tile1 = [WFS_HEAD.to_string(), member(&a), "</wfs:FeatureCollection>\n".to_string()].concat();
        let tile2 = [WFS_HEAD.to_string(), member(&a), member(&b), member(&elsewhere), "</wfs:FeatureCollection>\n".to_string()].concat();
        let postal = "<PostalDescriptor gml:id=\"PostalDescriptor_30159\">\n<postName><gn:GeographicalName><gn:spelling><gn:SpellingOfName><gn:text>Hannover</gn:text></gn:SpellingOfName></gn:spelling></gn:GeographicalName></postName>\n<postCode>30159</postCode>\n</PostalDescriptor>\n";
        let names = [
            WFS_HEAD.to_string(),
            member(&inspire_name("", "AdminUnitName", "AdminUnitName_03", "Niedersachsen", Some("2ndOrder"))),
            member(&inspire_name("", "AdminUnitName", "AdminUnitName_03241001", "Hannover", Some("6thOrder"))),
            member(&inspire_name("", "ThoroughfareName", "ThoroughfareName_0324100100001", "Kröpcke", None)),
            member(&inspire_name("", "ThoroughfareName", "ThoroughfareName_0324100100002", "A &amp; B", None)),
            member(&inspire_name("", "AddressAreaName", "AddressAreaName_0324100101", "Mitte", None)),
            member(postal),
            "</wfs:FeatureCollection>\n".to_string(),
        ]
        .concat();
        let (n, out) = read_zip(&[("addresses-540000-5790000-10000.gml", &tile1), ("addresses-550000-5800000-10000.gml", &tile2), ("admin.gml", &names)]);
        assert_eq!(n, 2);
        let rows: Vec<_> = out.iter().map(|r| (r.0.as_str(), r.1.as_str(), r.2.as_str(), r.3.as_str(), r.4.as_str(), r.5.as_str())).collect();
        assert_eq!(rows, [("Kröpcke", "7/1", "30159", "Hannover", "Mitte", "DE-NI"), ("A & B", "3", "", "Hannover", "", "DE-NI")]);
        assert!((out[0].6.lat_deg() - 52.35).abs() < 0.05 && (out[0].6.lon_deg() - 9.73).abs() < 0.05, "{:?}", out[0].6);
    }

    /// A shapefile of points and its table, as Bremen's are written.
    fn shapefile(rows: &[(&str, &str, &str, &str, &str, f64, f64)]) -> (Vec<u8>, Vec<u8>) {
        let mut shp = vec![0u8; 100];
        for (i, r) in rows.iter().enumerate() {
            shp.extend_from_slice(&(i as u32 + 1).to_be_bytes());
            shp.extend_from_slice(&10u32.to_be_bytes());
            shp.extend_from_slice(&1i32.to_le_bytes());
            shp.extend_from_slice(&r.5.to_le_bytes());
            shp.extend_from_slice(&r.6.to_le_bytes());
        }
        let fields = [("lan", 2), ("stn", 40), ("hnr", 6), ("adz", 4), ("plz", 5), ("onm", 20)];
        let record_len = 1 + fields.iter().map(|f| f.1).sum::<usize>();
        let header_len = 32 + 32 * fields.len() + 1;
        let mut dbf = vec![0u8; 32];
        dbf[0] = 3;
        dbf[4..8].copy_from_slice(&(rows.len() as u32).to_le_bytes());
        dbf[8..10].copy_from_slice(&(header_len as u16).to_le_bytes());
        dbf[10..12].copy_from_slice(&(record_len as u16).to_le_bytes());
        for (name, w) in fields {
            let mut d = [0u8; 32];
            d[..name.len()].copy_from_slice(name.as_bytes());
            d[11] = b'C';
            d[16] = w as u8;
            dbf.extend_from_slice(&d);
        }
        dbf.push(0x0d);
        for r in rows {
            dbf.push(b' ');
            for (v, (_, w)) in [r.0, r.1, r.2, r.3, r.4, "Bremen"].iter().zip(fields) {
                let mut cell = v.as_bytes().to_vec();
                cell.resize(w, b' ');
                dbf.extend_from_slice(&cell);
            }
        }
        (shp, dbf)
    }

    #[test]
    fn reads_bremens_shapefile_in_a_zip_in_a_zip() {
        let (shp, dbf) = shapefile(&[("04", "Arster Heerstraße", "37", "c", "28279", 489618.714, 5875613.918), ("04", "Am Markt", "1", "", "28195", 487000.0, 5882000.0)]);
        let inner = mk_zip(&[("A.shp", &shp), ("A.dbf", &dbf), ("A.prj", b"PROJCS[\"ETRS_1989_UTM_Zone_32N\"]")]);
        let outer = mk_zip(&[("GEBAEUDEADRESSEN_SHP_FHB_2026_08.zip", &inner)]);
        let mut z = zip::ZipArchive::new(Cursor::new(outer)).unwrap();
        let mut out = Vec::new();
        let n = read_de_archive(&mut z, Path::new("hb.zip"), 0, &mut |r: &Row| {
            out.push((r.street.to_string(), r.number.to_string(), r.postcode.to_string(), r.state.to_string(), r.pos));
        })
        .unwrap();
        assert_eq!(n, 2);
        assert_eq!((out[0].0.as_str(), out[0].1.as_str(), out[0].2.as_str(), out[0].3.as_str()), ("Arster Heerstraße", "37c", "28279", "DE-HB"));
        assert!((out[0].4.lat_deg() - 53.03).abs() < 0.05 && (out[0].4.lon_deg() - 8.85).abs() < 0.05, "{:?}", out[0].4);
    }

    #[test]
    fn a_small_zip_is_not_a_register() {
        let dir = std::env::temp_dir().join(format!("kante-hkde-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("be.zip");
        let bytes = mk_zip(&[
            ("HKO/info-be.txt", b"Land: BE\n"),
            ("HKO/adressen-be.txt", ";DEBE00YY2GG000L4;A;11;Berlin;0;;00;;002;Friedrichshain-Kreuzberg;0201;Friedrichshain;10633;Pauline-Staegemann-Straße;6;;33;392931.938;5820647.869;10249;;;;;2026-10-01\r\n".as_bytes()),
        ]);
        std::fs::write(&path, bytes).unwrap();
        let mut n = 0;
        assert!(for_each_of(Kind::HkDe, &path, None, |_| n += 1).is_err());
        assert_eq!(n, 1);
        std::fs::remove_dir_all(&dir).ok();
    }
}
