//! Official building address registers: one entrance point per building address for unmapped OSM doors and
//! the search index ([`for_each`], [`for_each_of`]). Every reader streams row-by-row without holding a country.
//! - **Switzerland** (`ch-register`, [`Kind::Swiss`]): swisstopo `amtliches-gebaeudeadressverzeichnis_ch_2056.csv.zip`
//!   (~140 MB), `;`-separated LV95 CSV.
//! - **Austria** (`at-bev`, [`Kind::Bev`]): BEV `Adresse_Relationale_Tabellen_Stichtagsdaten.zip` (CC BY 4.0, ~120 MB):
//!   `ADRESSE.csv` (`RW`/`HW` in MGI GK EPSG 31254–31256, `GKZ`/`OKZ`/`PLZ`/`SKZ`/`HNR_ADR_ZUSAMMEN`, skipping
//!   `GNRADRESSE = 1`), `STRASSE.csv` (`ZUSTELLORT`), `GEMEINDE.csv`, `ORTSCHAFT.csv` (fallback when streetless).
//! - **Germany** (`de-register`, [`Kind::HkDe`]): state house coordinates (`docs/regions.md`), four zip layouts:
//!   - **HK-DE text**: `;`-separated (Hesse: `,` quoted), optional header; cols 0..21 (NBA, oid, quality A/B vs C skipped,
//!     state code/name, district/county, municipality, Ortsteil, street, number, addition, UTM 32/33, east/north with
//!     optional zone prefix, optional postcode/postal locality).
//!   - **Bremen**: nested zip shapefile (UTM 32 points, fields `lan`, `stn`, `hnr`, `adz`, `plz`, `onm`).
//!   - **Hamburg**: ALKIS GML (`fme:adressen`: `strname`, `hausnr`, `zusatz`, `plz`, `portsname`, `gml:pos` EPSG:25832).
//!   - **INSPIRE AD 4.0 GML** (Thuringia, Lower Saxony WFS, 1+ files): two-pass (`ThoroughfareName`, `AdminUnitName`
//!     lowest order = municipality, `AddressAreaName`, `PostalDescriptor`), then deduplicated `Address` points in UTM 32/33.
//!   - City states (Berlin, Hamburg, Bremen) normalize their municipality to the city.

use anyhow::{bail, Context, Result};
use kante_core::geo::{BBox, LatLon};
use kante_core::proj::Crs;
pub use kante_core::swiss::lv95_to_wgs84;
use kante_core::swiss::{split_csv, LV95_E, LV95_N};
use quick_xml::{events::{BytesStart, Event}, Reader};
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

/// Which register a file is (`ch-register`, `at-bev`, `de-register`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind { Swiss, Bev, HkDe }

struct Spec { country: &'static str, min: usize, lat: (f64, f64), lon: (f64, f64), err: &'static str }

impl Kind {
    const fn spec(self) -> Spec {
        match self {
            Kind::Swiss => Spec { country: "CH", min: MIN_ADDRESSES, lat: (0.0, 0.0), lon: (0.0, 0.0), err: "real addresses with coordinates in Switzerland; the file looks cut short or broken" },
            // BEV's register has about 2.5 million addresses; Austria with a margin.
            Kind::Bev => Spec { country: "AT", min: 2_000_000, lat: (46.3, 49.1), lon: (9.4, 17.2), err: "addresses with a number and coordinates in Austria; the file looks cut short or broken" },
            // Smallest state register (Bremen) has ~170k addresses; Germany with a margin.
            Kind::HkDe => Spec { country: "DE", min: 50_000, lat: (47.2, 55.1), lon: (5.8, 15.1), err: "addresses with a number and coordinates in Germany; not a state's house coordinates, or cut short" },
        }
    }
    /// The country whose addresses it holds.
    pub fn country(self) -> &'static str { self.spec().country }
    /// The reader of a register line of the region table (`kante_core::region`'s `registers`, by its `format`).
    pub fn of_format(format: &str) -> Option<Kind> {
        match format { "ch-register" => Some(Kind::Swiss), "at-bev" => Some(Kind::Bev), "de-register" => Some(Kind::HkDe), _ => None }
    }
}

impl Row<'_> {
    /// What a door of the address says: "Bundesgasse 3" ([`Address::label`]).
    pub fn label(&self) -> String { format!("{} {}", self.street, self.number).trim().to_string() }
}

/// One real address of a register of `kind` in `path`, within `bbox` if given, handed to `f`; fails for too few usable rows.
pub fn for_each_of(kind: Kind, path: &Path, bbox: Option<&BBox>, mut f: impl FnMut(&Row)) -> Result<usize> {
    if kind == Kind::Swiss { return for_each(path, bbox, f); }
    let file = std::fs::File::open(path).with_context(|| format!("open {}", path.display()))?;
    let mut z = zip::ZipArchive::new(file).with_context(|| format!("{} is not a zip file", path.display()))?;
    let valid = match kind {
        Kind::Bev => read_bev(&mut z, path, bbox, &mut f)?,
        Kind::HkDe => read_de_archive(&mut z, path, 0, &mut |r| if bbox.is_none_or(|b| b.contains(&r.pos)) { f(r); })?,
        Kind::Swiss => unreachable!(),
    };
    let s = kind.spec();
    anyhow::ensure!(valid >= s.min, "{}: only {valid} {}", path.display(), s.err);
    Ok(valid)
}

/// [`read`] for any register.
pub fn read_of(kind: Kind, path: &Path, bbox: Option<&BBox>) -> Result<Vec<Address>> {
    let mut out = Vec::new();
    for_each_of(kind, path, bbox, |r| out.push(Address { pos: r.pos, label: r.label() }))?;
    Ok(out)
}

/// [`read_of`] into the doors' tiles as it reads ([`crate::register_tiles`]); rolls back on failure.
pub fn tile_of(kind: Kind, path: &Path, bbox: Option<&BBox>, tiles: &mut crate::register_tiles::RegisterTiles) -> Result<usize> {
    let (mark, before, mut failed) = (tiles.mark(), tiles.len(), None);
    let read = for_each_of(kind, path, bbox, |r| if failed.is_none() { failed = tiles.add(r.pos, &r.label()).err(); });
    if let Some(e) = failed.map(Err).unwrap_or(read.map(|_| ())).err() { tiles.rollback(&mark)?; return Err(e); }
    Ok(tiles.len() - before)
}

/// The files of a register line's path: the file, or a folder's zips in name order; empty if absent.
pub fn files(path: &Path) -> Vec<std::path::PathBuf> {
    if path.is_dir() {
        let mut v: Vec<_> = std::fs::read_dir(path).into_iter().flatten().flatten().map(|e| e.path()).filter(|p| p.extension().is_some_and(|x| x.eq_ignore_ascii_case("zip"))).collect();
        v.sort();
        v
    } else if path.is_file() { vec![path.to_path_buf()] } else { Vec::new() }
}

/// The lines of a text file, as UTF-8, falling back per line to Latin-1.
fn each_line<R: BufRead>(r: &mut R, mut f: impl FnMut(&str) -> Result<()>) -> Result<()> {
    let mut buf = Vec::new();
    while { buf.clear(); r.read_until(b'\n', &mut buf)? > 0 } {
        let latin;
        let s = match std::str::from_utf8(&buf) { Ok(s) => s, Err(_) => { latin = buf.iter().map(|&b| b as char).collect::<String>(); &latin } };
        f(s.trim_end_matches(['\r', '\n']))?;
    }
    Ok(())
}

/// The names of a zip's entries in order (unreadable -> empty).
fn zip_names<R: Read + Seek>(z: &zip::ZipArchive<R>) -> Vec<String> {
    (0..z.len()).map(|i| z.name_for_index(i).and_then(|n| n.ok()).map(std::borrow::Cow::into_owned).unwrap_or_default()).collect()
}

fn in_spec(spec: Spec, pos: LatLon) -> bool { (spec.lat.0..spec.lat.1).contains(&pos.lat_deg()) && (spec.lon.0..spec.lon.1).contains(&pos.lon_deg()) }

// ---- Austria: BEV relational tables (GEMEINDE / ORTSCHAFT / STRASSE / ADRESSE)

fn bev_csv<R: Read + Seek>(z: &mut zip::ZipArchive<R>, path: &Path, file: &str, need: &[&str], with_file_ctx: bool, mut row: impl FnMut(&[usize], &[String])) -> Result<()> {
    let idx = zip_names(z).iter().position(|n| n.eq_ignore_ascii_case(file)).with_context(|| format!("{}: no such file in the zip", path.display()))?;
    let (mut r, mut cols, mut n_cols, mut v) = (BufReader::with_capacity(1 << 20, z.by_index(idx)?), None::<Vec<usize>>, 0usize, Vec::new());
    each_line(&mut r, |line| {
        if let Some(c) = &cols {
            split_csv(line, b';', &mut v); // a farm's name may hold a quoted ";"
            if v.len() == n_cols { row(c, &v); }
        } else {
            split_csv(line.trim_start_matches('\u{feff}'), b';', &mut v);
            let head: Vec<String> = v.iter().map(|c| c.trim().to_string()).collect();
            n_cols = head.len();
            let found: Result<Vec<usize>> = need.iter().map(|x| head.iter().position(|c| c == x).with_context(|| format!("no column {x}"))).collect();
            cols = Some(if with_file_ctx { found.with_context(|| file.to_string())? } else { found? });
        }
        Ok(())
    })
}

/// Every address of BEV's register (the zip at `path`) with a house number, within `bbox` if given, handed to `f`.
fn read_bev<R: Read + Seek>(z: &mut zip::ZipArchive<R>, path: &Path, bbox: Option<&BBox>, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let (mut gem, mut ort, mut str_t) = (FxHashMap::default(), FxHashMap::default(), FxHashMap::default());
    bev_csv(z, path, "GEMEINDE.csv", &["GKZ", "GEMEINDENAME"], true, |c, v| { gem.insert(v[c[0]].trim().to_string(), v[c[1]].trim().to_string()); })?;
    bev_csv(z, path, "ORTSCHAFT.csv", &["GKZ", "OKZ", "ORTSNAME"], true, |c, v| { ort.insert(format!("{}/{}", v[c[0]].trim(), v[c[1]].trim()), v[c[2]].trim().to_string()); })?;
    bev_csv(z, path, "STRASSE.csv", &["SKZ", "STRASSENNAME", "ZUSTELLORT"], true, |c, v| { str_t.insert(v[c[0]].trim().to_string(), (v[c[1]].trim().to_string(), v[c[2]].trim().to_string())); })?;
    let (mut valid, mut state) = (0usize, String::new());
    bev_csv(z, path, "ADRESSE.csv", &["GKZ", "OKZ", "PLZ", "SKZ", "HNR_ADR_ZUSAMMEN", "GNRADRESSE", "RW", "HW", "EPSG"], false, |c, v| {
        if v[c[5]].trim() == "1" { return; }
        let number = v[c[4]].trim();
        let (Ok(e), Ok(n), Ok(code)) = (v[c[6]].trim().parse::<f64>(), v[c[7]].trim().parse::<f64>(), v[c[8]].trim().parse::<u32>()) else { return };
        if number.is_empty() || !(31254..=31256).contains(&code) { return; }
        let pos = Crs::MgiGk(code).to_wgs84(e, n);
        if !in_spec(Kind::Bev.spec(), pos) { return; }
        valid += 1;
        if bbox.is_some_and(|b| !b.contains(&pos)) { return; }
        let g = v[c[0]].trim();
        let municipality = gem.get(g).map_or("", String::as_str);
        let district = ort.get(&format!("{g}/{}", v[c[1]].trim())).map_or("", String::as_str);
        let (street, loc) = str_t.get(v[c[3]].trim()).map_or((district, ""), |(s, l)| (s.as_str(), l.as_str()));
        let locality = if !loc.is_empty() { loc } else if district.is_empty() { municipality } else { district };
        state.clear();
        state.push_str("AT-");
        if let Some(ch) = g.chars().next() { state.push(ch); }
        f(&Row { pos, street, number, postcode: v[c[2]].trim(), locality, municipality, canton: "", district, state: &state, country: "AT" });
    })?;
    Ok(valid)
}

// ---- Germany: HK-DE text, Bremen shapefile, Hamburg GML, INSPIRE AD 4.0 GML

const DE_STATES: [&str; 16] = ["DE-SH", "DE-HH", "DE-NI", "DE-HB", "DE-NW", "DE-HE", "DE-RP", "DE-BW", "DE-BY", "DE-SL", "DE-BE", "DE-BB", "DE-MV", "DE-SN", "DE-ST", "DE-TH"];

/// ISO 3166-2 of a state's two-digit code (first two digits of its municipality keys).
fn de_state(code: &str) -> Option<&'static str> {
    let [a, b] = code.as_bytes() else { return None };
    (a.is_ascii_digit() && b.is_ascii_digit()).then(|| ((a - b'0') * 10 + (b - b'0')).checked_sub(1).and_then(|i| DE_STATES.get(i as usize).copied())).flatten()
}

/// One German address of any layout, before it becomes a [`Row`].
struct DeAddr<'a> { state: &'static str, zone: u8, east: f64, north: f64, street: &'a str, hnr: &'a str, addition: &'a str, postcode: &'a str, municipality: &'a str, locality: &'a str, district: &'a str }

/// Shared state for emitting German addresses from any state parser into `Row` callbacks.
struct DeEmitter<'a> { num: String, valid: usize, f: &'a mut dyn FnMut(&Row) }

impl<'a> DeEmitter<'a> {
    fn new(f: &'a mut dyn FnMut(&Row)) -> Self { Self { num: String::new(), valid: 0, f } }

    /// Hands `a` to the callback as a [`Row`] if it has a number and lies in Germany.
    fn emit(&mut self, a: &DeAddr) {
        // "32370279.838": the zone first
        let e = if a.east > 10_000_000.0 { a.east - a.zone as f64 * 1_000_000.0 } else { a.east };
        let pos = Crs::EtrsUtm(a.zone).to_wgs84(e, a.north);
        let (hnr, street) = (a.hnr.trim(), a.street.trim());
        if !in_spec(Kind::HkDe.spec(), pos) || hnr.is_empty() || street.is_empty() { return; }
        // Addition formatting: letter joined ("16a"), digits after slash ("13/1"), fraction/bracket after space ("32 1/2", "13 (134)")
        let addition = a.addition.trim();
        self.num.clear();
        self.num.push_str(hnr);
        if addition.starts_with(|c: char| c.is_ascii_digit() || c == '(') {
            self.num.push(if addition.bytes().all(|b| b.is_ascii_digit()) { '/' } else { ' ' });
        }
        self.num.push_str(addition);
        let postcode = Some(a.postcode.trim()).filter(|s| s.len() == 5 && s.bytes().all(|b| b.is_ascii_digit())).unwrap_or("");
        let (municipality, district) = (a.municipality.trim(), a.district.trim());
        let locality = Some(a.locality.trim()).filter(|s| !s.is_empty()).unwrap_or(municipality);
        (self.f)(&Row { pos, street, number: &self.num, postcode, locality, municipality, canton: "", district, state: a.state, country: "DE" });
        self.valid += 1;
    }
}

fn read_de_text(r: impl Read, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let (mut r, mut v, mut out, mut sep) = (BufReader::with_capacity(1 << 20, r), Vec::new(), DeEmitter::new(f), None);
    each_line(&mut r, |line| {
        // Separator: `;`, or `,` (Hesse) where a line has no `;` to speak of.
        let s = *sep.get_or_insert_with(|| if line.matches(';').count() >= 10 { b';' } else { b',' });
        split_csv(line, s, &mut v);
        // Quality C: cadastre-internal house numbers (not official addresses).
        if v.len() >= 20 && v[2].trim() != "C" {
            let (st, zn, e, n) = (de_state(v[3].trim()), v[17].trim().parse::<u8>().ok().filter(|z| (31..=33).contains(z)), v[18].trim().replace(',', ".").parse::<f64>().ok(), v[19].trim().replace(',', ".").parse::<f64>().ok());
            if let (Some(state), Some(zone), Some(east), Some(north)) = (st, zn, e, n) {
                let (municipality, at) = (if matches!(state, "DE-BE" | "DE-HH") { &v[4] } else { &v[10] }, |i: usize| v.get(i).map_or("", String::as_str));
                out.emit(&DeAddr { state, zone, east, north, street: &v[14], hnr: &v[15], addition: &v[16], postcode: at(20), municipality, locality: at(21), district: &v[12] });
            }
        }
        Ok(())
    })?;
    Ok(out.valid)
}

/// Bremen's shapefile: points (`.shp`, small) read first, then the dBASE table row by row beside them.
fn read_de_shapefile<R: Read + Seek>(z: &mut zip::ZipArchive<R>, zone: u8, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let ns = zip_names(z);
    let find = |ext: &str| ns.iter().find(|n| n.to_ascii_lowercase().ends_with(ext)).cloned();
    let (shp_name, dbf_name) = (find(".shp").context("no .shp")?, find(".dbf").context("no .dbf")?);
    let (mut shp, mut points, mut i) = (Vec::new(), Vec::new(), 100usize);
    z.by_name(&shp_name)?.read_to_end(&mut shp)?;
    while i + 8 <= shp.len() {
        let len = u32::from_be_bytes(shp[i + 4..i + 8].try_into()?) as usize * 2;
        let c = shp.get(i + 8..i + 8 + len).context("shp record cut short")?;
        let kind = i32::from_le_bytes(c.get(..4).context("shp record without a type")?.try_into()?);
        points.push((kind == 1 && c.len() >= 20).then(|| (f64::from_le_bytes(c[4..12].try_into().unwrap()), f64::from_le_bytes(c[12..20].try_into().unwrap()))));
        i += 8 + len;
    }
    drop(shp);
    let (mut r, mut h) = (BufReader::with_capacity(1 << 20, z.by_name(&dbf_name)?), [0u8; 32]);
    r.read_exact(&mut h)?;
    let (records, header_len, record_len) = (u32::from_le_bytes(h[4..8].try_into()?) as usize, u16::from_le_bytes(h[8..10].try_into()?) as usize, u16::from_le_bytes(h[10..12].try_into()?) as usize);
    let mut rest = vec![0u8; header_len.checked_sub(32).context("dbf header too short")?];
    r.read_exact(&mut rest)?;
    let (mut fields, mut off) = (Vec::new(), 1usize);
    for d in rest.chunks(32) {
        if d[0] == 0x0d || d.len() < 32 { break; }
        fields.push((String::from_utf8_lossy(&d[..11]).trim_end_matches('\0').to_ascii_lowercase(), off, d[16] as usize));
        off += d[16] as usize;
    }
    anyhow::ensure!(off <= record_len, "dbf fields wider than the record");
    anyhow::ensure!(records == points.len(), "{} points but {} rows", points.len(), records);
    let field = |n: &str| fields.iter().find(|(name, ..)| name == n).map(|&(_, o, w)| (o, w));
    let req = |n: &str| field(n).with_context(|| format!("no field {n}"));
    let (lan, stn, hnr, adz, plz, onm, ott) = (req("lan")?, req("stn")?, req("hnr")?, req("adz")?, req("plz")?, req("onm")?, field("ott"));
    let (mut rec, mut out) = (vec![0u8; record_len], DeEmitter::new(f));
    for p in points {
        r.read_exact(&mut rec)?;
        let Some((east, north)) = p else { continue };
        if rec[0] == b'*' { continue; }
        let s = |(o, w): (usize, usize)| std::str::from_utf8(&rec[o..o + w]).unwrap_or("").trim();
        let Some(state) = de_state(s(lan)) else { continue };
        out.emit(&DeAddr { state, zone, east, north, street: s(stn), hnr: s(hnr), addition: s(adz), postcode: s(plz), municipality: s(onm), locality: s(onm), district: ott.map(s).filter(|d| d.bytes().any(|b| !b.is_ascii_digit())).unwrap_or("") });
    }
    Ok(out.valid)
}

/// ETRS89 / UTM zone parsed from an `srsName` attribute (32 or 33, else 0).
fn parse_utm_zone(srs: &str) -> u8 { if srs.ends_with("25832") { 32 } else if srs.ends_with("25833") { 33 } else { 0 } }

// ---- Streaming XML reader (quick-xml) for Hamburg and INSPIRE AD 4.0 GML

enum XmlEv<'a> { Start(&'a str, &'a BytesStart<'a>), End(&'a str, &'a str) }
fn xml_attr<'a>(e: &'a BytesStart<'a>, name: &str) -> Option<std::borrow::Cow<'a, str>> { e.try_get_attribute(name).ok().flatten().map(|a| a.value) }

/// Streams a GML file via `quick-xml`, yielding `Start(local, tag)` and `End(local, trimmed_text)` with entities decoded.
fn xml_walk(r: impl Read, mut on: impl FnMut(XmlEv<'_>)) -> Result<()> {
    let mut reader = Reader::from_reader(BufReader::with_capacity(1 << 20, r));
    reader.config_mut().check_end_names = false;
    let (mut buf, mut text) = (Vec::with_capacity(4096), String::with_capacity(128));
    loop {
        match reader.read_event_into(&mut buf).with_context(|| format!("GML XML error at byte {}", reader.buffer_position()))? {
            Event::Start(e) => { on(XmlEv::Start(e.local_name().as_ref(), &e)); text.clear(); }
            Event::Empty(e) => { let l = e.local_name(); on(XmlEv::Start(l.as_ref(), &e)); on(XmlEv::End(l.as_ref(), "")); text.clear(); }
            Event::Text(t) => text.push_str(&t),
            Event::CData(c) => text.push_str(&c),
            Event::GeneralRef(r) => if let Ok(Some(ch)) = r.resolve_char_ref() { text.push(ch); } else if let Some(s) = quick_xml::escape::resolve_xml_entity(&r) { text.push_str(s); } else { text.push('&'); text.push_str(&r); text.push(';'); }
            Event::End(e) => { on(XmlEv::End(e.local_name().as_ref(), text.trim())); text.clear(); }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }
    Ok(())
}

/// Hamburg's GML: streams `fme:adressen` features through the shared XML reader.
fn read_hh_gml(r: impl Read, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    const TAGS: [&str; 6] = ["strname", "hausnr", "zusatz", "plz", "portsname", "pos"];
    let (mut vals, mut zone, mut out): ([String; 6], u8, DeEmitter) = (std::array::from_fn(|_| String::new()), 32, DeEmitter::new(f));
    xml_walk(r, |ev| match ev {
        XmlEv::Start(_, e) => if let Some(z) = xml_attr(e, "srsName").map(|s| parse_utm_zone(&s)).filter(|&z| z != 0) { zone = z; }
        XmlEv::End("adressen", _) => {
            if let Some((east, north)) = parse_pos(&vals[5]) {
                out.emit(&DeAddr { state: "DE-HH", zone, east, north, street: &vals[0], hnr: &vals[1], addition: &vals[2], postcode: &vals[3], municipality: "Hamburg", locality: &vals[4], district: "" });
            }
            vals.iter_mut().for_each(String::clear);
        }
        XmlEv::End(local, s) => if let Some(i) = TAGS.iter().position(|&n| n == local) { vals[i].clear(); vals[i].push_str(s); }
    })?;
    Ok(out.valid)
}

/// An id as a number (FNV-1a), for name and deduplication tables.
fn fnv1a(id: &str) -> u64 { id.bytes().fold(0xcbf2_9ce4_8422_2325, |h, b| (h ^ b as u64).wrapping_mul(0x0000_0100_0000_01b3)) }
/// The id a reference points at: after `#`, or a URI's last segment.
fn href_id(href: &str) -> &str { href.rsplit(['#', '/']).next().unwrap_or(href) }
fn parse_pos(s: &str) -> Option<(f64, f64)> { let mut it = s.split_whitespace().map(str::parse::<f64>); Some((it.next()?.ok()?, it.next()?.ok()?)) }
fn inspire_kind(local: &str) -> Option<usize> { ["ThoroughfareName", "AddressAreaName", "PostalDescriptor", "AdminUnitName"].iter().position(|&n| n == local) }

/// INSPIRE addresses in the zip's GML files (`members`): names in all files first, then deduplicated addresses.
fn read_inspire<R: Read + Seek>(z: &mut zip::ZipArchive<R>, members: &[usize], f: &mut dyn FnMut(&Row)) -> Result<usize> {
    // Pass 1: referenced names (street/place/postcode in text[0..3], admin units with hierarchy level in units).
    let (mut text, mut units): ([FxHashMap<_, _>; 3], FxHashMap<u64, (u8, String)>) = Default::default();
    for &mi in members {
        let (mut feature, mut id, mut level, mut name) = (None::<usize>, 0u64, 0u8, None::<String>);
        xml_walk(z.by_index(mi)?, |ev| match ev {
            XmlEv::Start(local, e) => {
                if let (Some(k), Some(i)) = (inspire_kind(local), xml_attr(e, "gml:id")) { (feature, id, level, name) = (Some(k), fnv1a(&i), 0, None); }
                // ".../AdministrativeHierarchyLevel/6thOrder"
                else if feature.is_some() && local == "level" { level = xml_attr(e, "xlink:href").and_then(|h| href_id(&h).trim_end_matches(|c: char| !c.is_ascii_digit()).parse().ok()).unwrap_or(0); }
            }
            XmlEv::End(local, s) => if let Some(k) = feature {
                if inspire_kind(local) == Some(k) {
                    if let Some(v) = name.take() { if k == 3 { units.insert(id, (level, v)); } else { text[k].insert(id, v); } }
                    feature = None;
                } else if name.is_none() && !s.is_empty() && ((k != 2 && local == "text") || (k == 2 && local == "postCode")) { name = Some(s.to_string()); }
            },
        })?;
    }
    #[derive(Default)]
    struct Addr { id: u64, pos: Option<(f64, f64)>, desig: [String; 3], refs: [Option<u64>; 3], units: Vec<(u64, Option<&'static str>)>, in_desig: bool, cur: String, slot: Option<usize> }
    let get = |k: usize, h: Option<u64>| h.and_then(|h| text[k].get(&h)).map_or("", String::as_str);
    // Pass 2: addresses, each emitted once (`seen` deduplicates overlapping tiles).
    let (mut seen, mut out) = (FxHashSet::default(), DeEmitter::new(f));
    for &mi in members {
        let (mut a, mut inside, mut zone) = (Addr::default(), false, 0u8);
        xml_walk(z.by_index(mi)?, |ev| match ev {
            XmlEv::Start(local, e) => {
                if let Some(srs) = xml_attr(e, "srsName") { zone = parse_utm_zone(&srs); } // ETRS89 / UTM 32 or 33 only
                if local == "Address" { if let Some(i) = xml_attr(e, "gml:id") { (a, inside) = (Addr { id: fnv1a(&i), ..Default::default() }, true); } return; }
                if !inside { return; }
                match local {
                    "LocatorDesignator" => (a.in_desig, a.cur, a.slot) = (true, String::new(), None),
                    "type" if a.in_desig => a.slot = xml_attr(e, "xlink:href").and_then(|h| ["addressNumber", "addressNumberExtension", "addressNumber2ndExtension"].iter().position(|&n| n == href_id(&h))),
                    "component" => if let Some(href) = xml_attr(e, "xlink:href") {
                        let (target, h) = (href_id(&href), fnv1a(href_id(&href)));
                        if let Some(k) = (0..3).find(|&k| text[k].contains_key(&h)) { a.refs[k] = Some(h); }
                        // AdV ids: "AdminUnitName_<key>", first two digits = state code
                        else if units.contains_key(&h) { a.units.push((h, target.rsplit('_').next().unwrap_or("").get(..2).and_then(de_state))); }
                    },
                    _ => {}
                }
            }
            XmlEv::End(local, s) if inside => match local {
                "pos" if a.pos.is_none() => a.pos = parse_pos(s),
                "designator" if a.in_desig => a.cur = s.to_string(),
                "LocatorDesignator" => { if let Some(slot) = a.slot.take() { a.desig[slot] = std::mem::take(&mut a.cur); } a.in_desig = false; }
                "Address" => {
                    inside = false;
                    let (Some((east, north)), true) = (a.pos, zone == 32 || zone == 33) else { return };
                    if !seen.insert(a.id) { return; }
                    let Some(state) = a.units.iter().find_map(|u| u.1) else { return };
                    let municipality = a.units.iter().filter_map(|u| units.get(&u.0)).max_by_key(|u| u.0).map_or("", |u| u.1.as_str());
                    let addition = format!("{}{}", a.desig[1], a.desig[2]);
                    out.emit(&DeAddr { state, zone, east, north, street: get(0, a.refs[0]), hnr: &a.desig[0], addition: &addition, postcode: get(2, a.refs[2]), municipality, locality: "", district: get(1, a.refs[1]) });
                }
                _ => {}
            },
            XmlEv::End(..) => {}
        })?;
    }
    Ok(out.valid)
}

/// The UTM zone a shapefile's `.prj` names (32 where absent or unreadable).
fn prj_zone<R: Read + Seek>(z: &mut zip::ZipArchive<R>, ns: &[String]) -> u8 {
    let mut s = String::new();
    let ok = ns.iter().position(|n| n.ends_with(".prj")).and_then(|i| z.by_index(i).ok()?.read_to_string(&mut s).ok()).is_some();
    if ok && (s.contains("Zone_33") || s.contains("zone 33") || s.contains("Zone 33")) { 33 } else { 32 }
}

/// The addresses of a zip of any German layout (opens one nested zip if present).
fn read_de_archive<R: Read + Seek>(z: &mut zip::ZipArchive<R>, path: &Path, depth: u8, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let ns: Vec<String> = zip_names(z).into_iter().map(|n| n.to_ascii_lowercase()).collect();
    let has = |ext: &str| ns.iter().any(|n| n.ends_with(ext));
    if has(".gml") {
        let gml: Vec<usize> = (0..ns.len()).filter(|&i| ns[i].ends_with(".gml")).collect();
        let mut head = Vec::new();
        z.by_index(gml[0])?.take(1 << 16).read_to_end(&mut head)?;
        const INSPIRE: &[u8] = b"inspire.ec.europa.eu/schemas/ad/";
        return if head.windows(INSPIRE.len()).any(|w| w == INSPIRE) { read_inspire(z, &gml, f) } else { read_hh_gml(z.by_index(gml[0])?, f) };
    }
    if has(".shp") && has(".dbf") { let zone = prj_zone(z, &ns); return read_de_shapefile(z, zone, f); }
    // Addresses live in the largest text file (beside counts, keys, notes)
    let mut best: Option<(u64, usize)> = None;
    for i in 0..z.len() {
        let e = z.by_index(i)?;
        let name = e.name().map(|n| n.to_ascii_lowercase()).unwrap_or_default();
        if (name.ends_with(".txt") || name.ends_with(".csv")) && best.is_none_or(|b| e.size() > b.0) { best = Some((e.size(), i)); }
    }
    if let Some((_, i)) = best { return read_de_text(z.by_index(i)?, f); }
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
        let (mut w, o) = (zip::ZipWriter::new(Cursor::new(Vec::new())), zip::write::SimpleFileOptions::default());
        for (name, body) in files { w.start_file(*name, o).unwrap(); w.write_all(body).unwrap(); }
        w.finish().unwrap().into_inner()
    }

    fn with_zip_file(tag: &str, files: &[(&str, &[u8])], f: impl FnOnce(&Path)) {
        let dir = std::env::temp_dir().join(format!("kante-reg-{tag}-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("reg.zip");
        std::fs::write(&path, mk_zip(files)).unwrap();
        f(&path);
        std::fs::remove_dir_all(&dir).ok();
    }

    struct Got { f: [String; 7], pos: LatLon }
    impl Got { fn fields(&self) -> [&str; 7] { self.f.each_ref().map(String::as_str) } }
    impl From<&Row<'_>> for Got { fn from(r: &Row<'_>) -> Self { Self { f: [r.street, r.number, r.postcode, r.locality, r.municipality, r.district, r.state].map(str::to_string), pos: r.pos } } }
    fn de_rows(text: &str) -> Vec<Got> { let mut out = Vec::new(); read_de_text(text.as_bytes(), &mut |r: &Row| out.push(r.into())).unwrap(); out }
    /// A zip of the given files, read as a German register.
    fn read_zip(files: &[(&str, &[u8])]) -> (usize, Vec<Got>) {
        let (mut z, mut out) = (zip::ZipArchive::new(Cursor::new(mk_zip(files))).unwrap(), Vec::new());
        (read_de_archive(&mut z, Path::new("x.zip"), 0, &mut |r: &Row| out.push(r.into())).unwrap(), out)
    }

    #[test]
    fn reads_bev_rows() {
        // street address (Eisenstadt), farm with quoted ";", plot number (skipped), streetless (named by Ortschaft)
        let adr = concat!(
            "\u{feff}ADRCD;GKZ;OKZ;PLZ;SKZ;ZAEHLSPRENGEL;HAUSNRTEXT;HAUSNRZAHL1;HAUSNRBUCHSTABE1;HAUSNRVERBINDUNG1;HAUSNRZAHL2;HAUSNRBUCHSTABE2;HAUSNRBEREICH;HNR_ADR_ZUSAMMEN;GNRADRESSE;HOFNAME;RW;HW;EPSG;QUELLADRESSE;BESTIMMUNGSART\n",
            "\"7226068\";\"10101\";\"00002\";\"7000\";\"000002\";\"10101020\";\"\";5;\"\";\"\";;\"\";\"keine Angabe\";\"5\";0;\"\";12761.00;300090.18;31256;\"G\";\"Q\"\n",
            "\"7226069\";\"10101\";\"00002\";\"7000\";\"000002\";\"10101020\";\"\";7;\"\";\"\";;\"\";\"keine Angabe\";\"7\";0;\"Hof; \"\"Alt\"\"\";12781.98;300067.18;31256;\"P\";\"Z\"\n",
            "\"5152103\";\"10101\";\"00002\";\"7000\";\"000025\";\"10101004\";\"\";;\"\";\"\";;\"\";\"keine Angabe\";\"GNR 1512\";1;\"\";14994.18;303384.34;31256;\"G\";\"Q\"\n",
            "\"9000001\";\"70101\";\"00001\";\"6020\";\"\";\"70101000\";\"\";12;\"\";\"\";;\"\";\"keine Angabe\";\"12\";0;\"\";-70000.0;240000.0;31254;\"G\";\"Q\"\n",
        );
        let files = [
            ("GEMEINDE.csv", "\u{feff}GKZ;GEMEINDENAME\n\"10101\";\"Eisenstadt\"\n\"70101\";\"Innsbruck\"\n".as_bytes()),
            ("ORTSCHAFT.csv", "\u{feff}GKZ;OKZ;ORTSNAME\n\"10101\";\"00002\";\"Kleinhöflein im Burgenland\"\n\"70101\";\"00001\";\"Innsbruck\"\n".as_bytes()),
            ("STRASSE.csv", "\u{feff}SKZ;STRASSENNAME;STRASSENNAMENZUSATZ;SZUSADRBEST;GKZ;ZUSTELLORT;ZUSTELLORT_ID\n\"000002\";\"Untere Kirchberggasse\";\"\";0;\"10101\";\"Eisenstadt\";\"15650\"\n".as_bytes()),
            ("ADRESSE.csv", adr.as_bytes()),
        ];
        with_zip_file("bev", &files, |path| {
            let mut got: Vec<Got> = Vec::new();
            assert!(for_each_of(Kind::Bev, path, None, |r| got.push(r.into())).is_err()); // too few rows
            assert_eq!(got.len(), 3);
            assert_eq!(got[0].fields(), ["Untere Kirchberggasse", "5", "7000", "Eisenstadt", "Eisenstadt", "Kleinhöflein im Burgenland", "AT-1"]);
            assert_eq!(got[1].f[1], "7");
            assert_eq!((got[2].f[0].as_str(), got[2].f[6].as_str()), ("Innsbruck", "AT-7"));
            // EPSG:31254 −70 000, 240 000 as PROJ gives it
            assert!(got[2].pos.dist_m(&LatLon::from_deg(47.295065934, 9.407537440)) < 0.05);
        });
    }

    #[test]
    fn reads_the_text_layouts() {
        // NRW, Berlin, zone-first easting, row without number, Saxony header + postal locality, Hesse comma+quotes
        let r = de_rows(concat!(
            "N;DENW01HK10000a4O;B;05;Nordrhein-Westfalen;9;Arnsberg;11;Bochum;000;Bochum;0000;;04176;Wilhelm-Leithe-Weg;76;a;32;370473.340;5703695.059;2026-10-01\r\n",
            ";DEBE00YY2GG000L4;A;11;Berlin;0;;00;;002;Friedrichshain-Kreuzberg;0201;Friedrichshain;10633;Pauline-Staegemann-Straße;6;;33;392931.938;5820647.869;10249;;;;;2026-10-01\r\n",
            "N;DENW01HK10000a1o;A;05;Nordrhein-Westfalen;9;Arnsberg;11;Bochum;000;Bochum;0000;;04086;Obertor;50;;32;32370279.838;5705335.366;2026-10-01\r\n",
            "N;x;A;05;NRW;9;;11;;000;Bochum;0000;;1;Weg;;;32;370473.340;5703695.059",
        ));
        assert_eq!(r.len(), 3);
        assert_eq!(r[0].fields(), ["Wilhelm-Leithe-Weg", "76a", "", "Bochum", "Bochum", "", "DE-NW"]);
        assert_eq!(r[1].fields(), ["Pauline-Staegemann-Straße", "6", "10249", "Berlin", "Berlin", "Friedrichshain", "DE-BE"]);
        assert!(r[1].pos.dist_m(&LatLon::from_deg(52.525401438, 13.421796143)) < 0.05);
        assert!(r[2].pos.dist_m(&LatLon::from_deg(51.484274860, 7.131745305)) < 0.05);
        let sn = de_rows("nba;oid;qua;landschl;land;regbezschl;regbez;kreisschl;kreis;gmdschl;gmd;ottschl;ott;strschl;str;hnr;adz;zone;ostwert;nordwert;postplz;postonm;postonmzus;postott\r\nN;DESNALK0133000dU;A;14;Freistaat Sachsen;5;NUTS 2-Region Chemnitz;11;Kreisfreie Stadt Chemnitz;000;Stadt Chemnitz;0010;Zentrum;01570;Straße der Nationen;112;;33;354330.303;5634651.954;09111;Chemnitz;Sachs;Zentrum");
        assert_eq!((sn.len(), sn[0].fields()), (1, ["Straße der Nationen", "112", "09111", "Chemnitz", "Stadt Chemnitz", "Zentrum", "DE-SN"]));
        let he = de_rows("nba,oid,qua,landschl,land,regbezschl,regbez,kreissch,kreis,gmdschl,gmd,ottschl,ott,strschl,str,hnr,adz,zone,ostwert,nordwert\r\nN,DEHE06180000xaUk,A,\"06\",Hessen,\"6\",Kassel,\"11\",Kreisfreie Stadt Kassel,\"000\",Kassel,\"1530\",Kassel,\"00022\",Akazienweg,\"3\",A,\"32\",\"534215.816\",\"5685098.32\"");
        assert_eq!((he.len(), he[0].fields()), (1, ["Akazienweg", "3A", "", "Kassel", "Kassel", "Kassel", "DE-HE"]));
    }

    #[test]
    fn a_cadastres_own_number_is_no_address_and_a_numbered_addition_stays_apart() {
        // Quality C cadastre-internal numbers are skipped; numbered additions get "/" or space.
        let cases = [("C", "Keltenring", "39753003", ""), ("C", "Keltenring", "4", ""), ("A", "Keltenring", "14", ""), ("A", "Eisinger Straße", "13", "1"), ("A", "Am Grün", "32", "1/2"), ("B", "Keltenring", "16", "a"), ("A", "Strandstraße", "13", "(134)"), ("A", "Jakobstraße", "156", "/158")];
        let text: String = cases.iter().map(|(q, s, n, a)| format!("N;DEBWhk010007p60w;{q};08;Baden-Württemberg;3;Freiburg;15;Breisgau-Hochschwarzwald;064;Kirchzarten;0000;;22928;{s};{n};{a};32;423975.415;5313003.363;;;;;;2026-10-08\n")).collect();
        let numbers: Vec<String> = de_rows(&text).into_iter().map(|r| format!("{} {}", r.f[0], r.f[1])).collect();
        assert_eq!(numbers, ["Keltenring 14", "Eisinger Straße 13/1", "Am Grün 32 1/2", "Keltenring 16a", "Strandstraße 13 (134)", "Jakobstraße 156/158"]);
    }

    #[test]
    fn reads_hamburgs_gml() {
        let gml = concat!(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?><fme:FeatureCollection>",
            "<fme:featureMember><fme:adressen gml:id=\"id1\"><fme:strasse>H0220</fme:strasse><fme:strname>1. Hafenstraße</fme:strname><fme:hausnr>1</fme:hausnr><fme:zusatz/><fme:plz>21079</fme:plz><fme:portsname>Hamburg</fme:portsname><gml:pointProperty><gml:Point srsName=\"EPSG:25832\" srsDimension=\"2\"><gml:pos>564482.4610000001 5925077.720000001</gml:pos></gml:Point></gml:pointProperty></fme:adressen></fme:featureMember>",
            "<fme:featureMember><fme:adressen gml:id=\"id2\"><fme:strname>A &amp; B</fme:strname><fme:hausnr>3</fme:hausnr><fme:zusatz>b</fme:zusatz><fme:plz>20095</fme:plz><gml:pos>566000 5934000</gml:pos></fme:adressen></fme:featureMember></fme:FeatureCollection>",
        );
        let mut out: Vec<Got> = Vec::new();
        assert_eq!(read_hh_gml(gml.as_bytes(), &mut |r: &Row| out.push(r.into())).unwrap(), 2);
        assert_eq!(out[0].fields(), ["1. Hafenstraße", "1", "21079", "Hamburg", "Hamburg", "", "DE-HH"]);
        assert_eq!((out[1].f[0].as_str(), out[1].f[1].as_str()), ("A & B", "3b"));
    }

    /// INSPIRE address XML helper (id, CRS, position, locator designators, component refs).
    fn inspire_address(p: &str, id: &str, srs: &str, pos: &str, designators: &[(&str, &str)], refs: &[String]) -> String {
        let mut s = format!("<{p}Address gml:id=\"{id}\"><{p}position><{p}GeographicPosition><{p}geometry><gml:Point gml:id=\"P_{id}\" srsName=\"{srs}\"><gml:pos>{pos}</gml:pos></gml:Point></{p}geometry><{p}default>true</{p}default></{p}GeographicPosition></{p}position><{p}locator><{p}AddressLocator>");
        for (v, k) in designators { s += &format!("<{p}designator><{p}LocatorDesignator><{p}designator>{v}</{p}designator><{p}type xlink:href=\"http://inspire.ec.europa.eu/codelist/LocatorDesignatorTypeValue/{k}\"></{p}type></{p}LocatorDesignator></{p}designator>"); }
        s += &format!("<{p}level xlink:href=\"http://inspire.ec.europa.eu/codelist/LocatorLevelValue/siteLevel\"/></{p}AddressLocator></{p}locator>");
        for r in refs { s += &format!("<{p}component xlink:href=\"{r}\"/>"); }
        s + &format!("</{p}Address>\n")
    }

    /// Named INSPIRE feature helper (street, admin unit, address area).
    fn inspire_name(p: &str, kind: &str, id: &str, name: &str, level: Option<&str>) -> String {
        let lv = level.map(|l| format!("<{p}level xlink:href=\"http://inspire.ec.europa.eu/codelist/AdministrativeHierarchyLevel/{l}\"/>")).unwrap_or_default();
        format!("<{p}{kind} gml:id=\"{id}\"><{p}inspireId><base:Identifier><base:localId>{kind}_DENI0001</base:localId></base:Identifier></{p}inspireId><{p}name><gn:GeographicalName><gn:language>deu</gn:language><gn:spelling><gn:SpellingOfName><gn:text>{name}</gn:text><gn:script>Latn</gn:script></gn:SpellingOfName></gn:spelling></gn:GeographicalName></{p}name>{lv}</{p}{kind}>\n")
    }

    #[test]
    fn reads_inspire_addresses_single_and_tiled() {
        // Thuringia: addresses first, names after, `#id` refs within one file
        let (refs, epsg): (Vec<_>, _) = (["AdminUnitName_16", "ThoroughfareName_1605100001001", "AdminUnitName_160", "AdminUnitName_16051", "AdminUnitName_16051000"].iter().map(|r| format!("#{r}")).collect(), "http://www.opengis.net/def/crs/EPSG/0/25832");
        let th_names: String = [("AdminUnitName", "AdminUnitName_16", "Thüringen", Some("2ndOrder")), ("AdminUnitName", "AdminUnitName_160", "", Some("3rdOrder")), ("AdminUnitName", "AdminUnitName_16051", "Kreisfreie Stadt Erfurt", Some("4thOrder")), ("AdminUnitName", "AdminUnitName_16051000", "Erfurt", Some("6thOrder")), ("ThoroughfareName", "ThoroughfareName_1605100001001", "Anger", None)].iter().map(|&(k, i, n, l)| inspire_name("ad:", k, i, n, l)).collect();
        let gml = format!("<?xml version=\"1.0\" encoding=\"UTF-8\"?><base:SpatialDataSet xmlns:ad=\"http://inspire.ec.europa.eu/schemas/ad/4.0\" xmlns:base=\"http://inspire.ec.europa.eu/schemas/base/3.3\" xmlns:gml=\"http://www.opengis.net/gml/3.2\">\n{}{}{th_names}</base:SpatialDataSet>\n", inspire_address("ad:", "Address_1", epsg, "642331.705 5649942.648", &[("12", "addressNumber"), ("a", "addressNumberExtension")], &refs), inspire_address("ad:", "Address_2", epsg, "642400 5649900", &[], &refs));
        let (n, out) = read_zip(&[("hk_ad_2025_Q1_25832.gml", gml.as_bytes())]);
        assert_eq!((n, out[0].fields()), (1, ["Anger", "12a", "", "Erfurt", "Erfurt", "", "DE-TH"]));
        assert!((out[0].pos.lat_deg() - 50.98).abs() < 0.05 && (out[0].pos.lon_deg() - 11.03).abs() < 0.05, "{:?}", out[0].pos);

        // Lower Saxony WFS: overlapping tiles, separate names file, URI refs, lowercase epsg, non-UTM skipped
        let (uri, epsg_lo) = (|id: &str| format!("https://registry.gdi-de.org/id/de.ni.land.geobasisdaten.inspire.ad.alkis/{id}"), "http://www.opengis.net/def/crs/epsg/0/25832");
        let a = inspire_address("", "Address_A", epsg_lo, "550000 5800000", &[("7", "addressNumber"), ("1", "addressNumberExtension")], &["AdminUnitName_03241001", "ThoroughfareName_0324100100001", "AddressAreaName_0324100101", "PostalDescriptor_30159", "AdminUnitName_03"].map(uri));
        let b = inspire_address("", "Address_B", epsg_lo, "550100 5800100", &[("3", "addressNumber")], &["AdminUnitName_03", "AdminUnitName_03241001", "ThoroughfareName_0324100100002"].map(uri));
        let elsewhere = inspire_address("", "Address_C", "http://www.opengis.net/def/crs/EPSG/0/4258", "52.37 9.74", &[("5", "addressNumber")], &["AdminUnitName_03241001", "ThoroughfareName_0324100100002"].map(uri));
        let wrap = |items: &[&str]| format!("<?xml version='1.0' encoding='utf-8'?><wfs:FeatureCollection xmlns=\"http://inspire.ec.europa.eu/schemas/ad/4.0\" xmlns:wfs=\"http://www.opengis.net/wfs/2.0\" xmlns:gml=\"http://www.opengis.net/gml/3.2\">\n{}</wfs:FeatureCollection>\n", items.iter().map(|s| format!("<wfs:member>{s}</wfs:member>")).collect::<String>());
        let ni_names: Vec<String> = [("AdminUnitName", "AdminUnitName_03", "Niedersachsen", Some("2ndOrder")), ("AdminUnitName", "AdminUnitName_03241001", "Hannover", Some("6thOrder")), ("ThoroughfareName", "ThoroughfareName_0324100100001", "Kröpcke", None), ("ThoroughfareName", "ThoroughfareName_0324100100002", "A &amp; B", None), ("AddressAreaName", "AddressAreaName_0324100101", "Mitte", None)].iter().map(|&(k, i, n, l)| inspire_name("", k, i, n, l)).collect();
        let mut ni_refs: Vec<&str> = ni_names.iter().map(String::as_str).collect();
        ni_refs.push("<PostalDescriptor gml:id=\"PostalDescriptor_30159\"><postName><gn:GeographicalName><gn:spelling><gn:SpellingOfName><gn:text>Hannover</gn:text></gn:SpellingOfName></gn:spelling></gn:GeographicalName></postName><postCode>30159</postCode></PostalDescriptor>");
        let (tile1, tile2, names) = (wrap(&[&a]), wrap(&[&a, &b, &elsewhere]), wrap(&ni_refs));
        let (n, out) = read_zip(&[("addresses-540000-5790000-10000.gml", tile1.as_bytes()), ("addresses-550000-5800000-10000.gml", tile2.as_bytes()), ("admin.gml", names.as_bytes())]);
        assert_eq!((n, out.iter().map(Got::fields).collect::<Vec<_>>()), (2, vec![["Kröpcke", "7/1", "30159", "Hannover", "Hannover", "Mitte", "DE-NI"], ["A & B", "3", "", "Hannover", "Hannover", "", "DE-NI"]]));
        assert!((out[0].pos.lat_deg() - 52.35).abs() < 0.05 && (out[0].pos.lon_deg() - 9.73).abs() < 0.05, "{:?}", out[0].pos);
    }

    /// Minimal shapefile + dBASE builder matching Bremen's layout.
    fn shapefile(rows: &[(&str, &str, &str, &str, &str, f64, f64)]) -> (Vec<u8>, Vec<u8>) {
        let (mut shp, fields) = (vec![0u8; 100], [("lan", 2), ("stn", 40), ("hnr", 6), ("adz", 4), ("plz", 5), ("onm", 20)]);
        for (i, r) in rows.iter().enumerate() {
            for b in [&(i as u32 + 1).to_be_bytes()[..], &10u32.to_be_bytes(), &1i32.to_le_bytes(), &r.5.to_le_bytes(), &r.6.to_le_bytes()] { shp.extend(b); }
        }
        let (rec_len, hdr_len, mut dbf) = (1 + fields.iter().map(|f| f.1).sum::<usize>(), 33 + 32 * fields.len(), vec![0u8; 32]);
        dbf[0] = 3;
        dbf[4..8].copy_from_slice(&(rows.len() as u32).to_le_bytes());
        dbf[8..10].copy_from_slice(&(hdr_len as u16).to_le_bytes());
        dbf[10..12].copy_from_slice(&(rec_len as u16).to_le_bytes());
        for (name, w) in fields { let mut d = [0u8; 32]; d[..name.len()].copy_from_slice(name.as_bytes()); (d[11], d[16]) = (b'C', w as u8); dbf.extend(d); }
        dbf.push(0x0d);
        for r in rows {
            dbf.push(b' ');
            for (v, (_, w)) in [r.0, r.1, r.2, r.3, r.4, "Bremen"].iter().zip(fields) { let mut c = v.as_bytes().to_vec(); c.resize(w, b' '); dbf.extend(c); }
        }
        (shp, dbf)
    }

    #[test]
    fn reads_bremens_shapefile_and_rejects_small_zip() {
        let (shp, dbf) = shapefile(&[("04", "Arster Heerstraße", "37", "c", "28279", 489618.714, 5875613.918), ("04", "Am Markt", "1", "", "28195", 487000.0, 5882000.0)]);
        let inner = mk_zip(&[("A.shp", &shp), ("A.dbf", &dbf), ("A.prj", b"PROJCS[\"ETRS_1989_UTM_Zone_32N\"]")]);
        let (n, out) = read_zip(&[("GEBAEUDEADRESSEN_SHP_FHB_2026_08.zip", &inner)]);
        assert_eq!((n, out[0].fields()), (2, ["Arster Heerstraße", "37c", "28279", "Bremen", "Bremen", "", "DE-HB"]));
        assert!((out[0].pos.lat_deg() - 53.03).abs() < 0.05 && (out[0].pos.lon_deg() - 8.85).abs() < 0.05, "{:?}", out[0].pos);
        // a zip with too few rows is refused as a register
        let small = [("HKO/info-be.txt", b"Land: BE\n".as_slice()), ("HKO/adressen-be.txt", ";DEBE00YY2GG000L4;A;11;Berlin;0;;00;;002;Friedrichshain-Kreuzberg;0201;Friedrichshain;10633;Pauline-Staegemann-Straße;6;;33;392931.938;5820647.869;10249;;;;;2026-10-01\r\n".as_bytes())];
        with_zip_file("hkde", &small, |path| {
            let mut n = 0;
            assert!(for_each_of(Kind::HkDe, path, None, |_| n += 1).is_err());
            assert_eq!(n, 1);
        });
    }
}
