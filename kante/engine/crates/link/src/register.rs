//! The official building address register (swisstopo "Amtliches
//! Gebäudeadressverzeichnis", `amtliches-gebaeudeadressverzeichnis_ch_2056.csv.zip`,
//! about 140 MB): one point per building address, placed by the register's
//! rules at the building's entrance. Used for the doors of buildings that
//! OpenStreetMap maps without one (most buildings in Zürich, Geneva and
//! Lausanne), and by the search index for every address with its postcode and
//! locality ([`for_each`]).
//!
//! Swiss, Austrian (BEV) and German state registers share [`Row`] behind [`Kind`] and [`for_each_of`], streaming one row at a time.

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

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind { Swiss, Bev, HkDe }

struct Spec { country: &'static str, format: &'static str, min: usize, lat: (f64, f64), lon: (f64, f64), err: &'static str }

impl Kind {
    const fn spec(self) -> Spec {
        match self {
            Kind::Swiss => Spec { country: "CH", format: "ch-register", min: MIN_ADDRESSES, lat: (0.0, 0.0), lon: (0.0, 0.0), err: "real addresses with coordinates in Switzerland; the file looks cut short or broken" },
            Kind::Bev => Spec { country: "AT", format: "at-bev", min: 2_000_000, lat: (46.3, 49.1), lon: (9.4, 17.2), err: "addresses with a number and coordinates in Austria; the file looks cut short or broken" },
            Kind::HkDe => Spec { country: "DE", format: "de-register", min: 50_000, lat: (47.2, 55.1), lon: (5.8, 15.1), err: "addresses with a number and coordinates in Germany; not a state's house coordinates, or cut short" },
        }
    }
    pub fn country(self) -> &'static str { self.spec().country }
    pub fn of_format(format: &str) -> Option<Kind> { [Kind::Swiss, Kind::Bev, Kind::HkDe].into_iter().find(|k| k.spec().format == format) }
}

impl Row<'_> {
    pub fn label(&self) -> String { format!("{} {}", self.street, self.number).trim().to_string() }
}

pub fn for_each_of(kind: Kind, path: &Path, bbox: Option<&BBox>, mut f: impl FnMut(&Row)) -> Result<usize> {
    if kind == Kind::Swiss { return for_each(path, bbox, f); }
    let file = std::fs::File::open(path).with_context(|| format!("open {}", path.display()))?;
    let mut z = zip::ZipArchive::new(file).with_context(|| format!("{} is not a zip file", path.display()))?;
    let mut keep = |r: &Row| if bbox.is_none_or(|b| b.contains(&r.pos)) { f(r) };
    let valid = match kind { Kind::Bev => read_bev(&mut z, &mut keep)?, Kind::HkDe => read_de_archive(&mut z, path, 0, &mut keep)?, Kind::Swiss => unreachable!() };
    let s = kind.spec();
    anyhow::ensure!(valid >= s.min, "{}: only {valid} {}", path.display(), s.err);
    Ok(valid)
}

pub fn read_of(kind: Kind, path: &Path, bbox: Option<&BBox>) -> Result<Vec<Address>> {
    let mut out = Vec::new();
    for_each_of(kind, path, bbox, |r| out.push(Address { pos: r.pos, label: r.label() }))?;
    Ok(out)
}

pub fn tile_of(kind: Kind, path: &Path, bbox: Option<&BBox>, tiles: &mut crate::register_tiles::RegisterTiles) -> Result<usize> {
    let (mark, before, mut failed) = (tiles.mark(), tiles.len(), None);
    let read = for_each_of(kind, path, bbox, |r| if failed.is_none() { failed = tiles.add(r.pos, &r.label()).err(); });
    if let Some(e) = failed.map(Err).unwrap_or(read.map(|_| ())).err() { tiles.rollback(&mark)?; return Err(e); }
    Ok(tiles.len() - before)
}

/// The file, or a folder's `.zip`s in name order; empty if missing.
pub fn files(path: &Path) -> Vec<std::path::PathBuf> {
    if path.is_dir() {
        let mut v: Vec<_> = std::fs::read_dir(path).into_iter().flatten().flatten().map(|e| e.path()).filter(|p| p.extension().is_some_and(|x| x.eq_ignore_ascii_case("zip"))).collect();
        v.sort();
        v
    } else if path.is_file() { vec![path.to_path_buf()] } else { Vec::new() }
}

fn each_line(r: &mut dyn BufRead, mut f: impl FnMut(&str) -> Result<()>) -> Result<()> {
    let mut buf = Vec::new();
    while r.read_until(b'\n', &mut buf)? > 0 {
        match std::str::from_utf8(&buf) {
            Ok(s) => f(s.trim_end_matches(['\r', '\n']))?,
            Err(_) => f(buf.iter().map(|&b| b as char).collect::<String>().trim_end_matches(['\r', '\n']))?,
        }
        buf.clear();
    }
    Ok(())
}

fn zip_names<R: Read + Seek>(z: &zip::ZipArchive<R>) -> Vec<String> {
    (0..z.len()).map(|i| z.name_for_index(i).and_then(|n| n.ok()).map(std::borrow::Cow::into_owned).unwrap_or_default()).collect()
}

fn in_spec(spec: Spec, pos: LatLon) -> bool { (spec.lat.0..spec.lat.1).contains(&pos.lat_deg()) && (spec.lon.0..spec.lon.1).contains(&pos.lon_deg()) }

// ---- Austria: BEV relational tables (GEMEINDE / ORTSCHAFT / STRASSE / ADRESSE)

fn bev_csv<R: Read + Seek>(z: &mut zip::ZipArchive<R>, file: &str, need: &[&str], mut row: impl FnMut(&[usize], &[String])) -> Result<()> {
    let idx = zip_names(z).iter().position(|n| n.eq_ignore_ascii_case(file)).with_context(|| format!("no {file} in zip"))?;
    let mut r = BufReader::with_capacity(1 << 20, z.by_index(idx)?);
    let (mut cols, mut n, mut v): (Option<Vec<usize>>, usize, Vec<String>) = (None, 0, Vec::new());
    each_line(&mut r, |line| {
        if let Some(c) = &cols {
            split_csv(line, b';', &mut v);
            if v.len() == n { row(c, &v); }
        } else {
            split_csv(line.trim_start_matches('\u{feff}'), b';', &mut v);
            n = v.len();
            cols = Some(need.iter().map(|x| v.iter().position(|y| y.trim() == *x).with_context(|| format!("{file}: no column {x}"))).collect::<Result<_>>()?);
        }
        Ok(())
    })
}

fn read_bev<R: Read + Seek>(z: &mut zip::ZipArchive<R>, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let (mut gem, mut ort, mut str_t) = (FxHashMap::default(), FxHashMap::default(), FxHashMap::default());
    bev_csv(z, "GEMEINDE.csv", &["GKZ", "GEMEINDENAME"], |c, v| { gem.insert(v[c[0]].trim().to_string(), v[c[1]].trim().to_string()); })?;
    bev_csv(z, "ORTSCHAFT.csv", &["GKZ", "OKZ", "ORTSNAME"], |c, v| { ort.insert(format!("{}/{}", v[c[0]].trim(), v[c[1]].trim()), v[c[2]].trim().to_string()); })?;
    bev_csv(z, "STRASSE.csv", &["SKZ", "STRASSENNAME", "ZUSTELLORT"], |c, v| { str_t.insert(v[c[0]].trim().to_string(), (v[c[1]].trim().to_string(), v[c[2]].trim().to_string())); })?;
    let (mut valid, mut state) = (0usize, String::new());
    bev_csv(z, "ADRESSE.csv", &["GKZ", "OKZ", "PLZ", "SKZ", "HNR_ADR_ZUSAMMEN", "GNRADRESSE", "RW", "HW", "EPSG"], |c, v| {
        let number = v[c[4]].trim();
        let (Ok(e), Ok(n), Ok(code)) = (v[c[6]].trim().parse::<f64>(), v[c[7]].trim().parse::<f64>(), v[c[8]].trim().parse::<u32>()) else { return };
        if v[c[5]].trim() == "1" || number.is_empty() || !(31254..=31256).contains(&code) { return; }
        let pos = Crs::MgiGk(code).to_wgs84(e, n);
        if !in_spec(Kind::Bev.spec(), pos) { return; }
        valid += 1;
        let g = v[c[0]].trim();
        let municipality = gem.get(g).map_or("", String::as_str);
        let district = ort.get(&format!("{g}/{}", v[c[1]].trim())).map_or("", String::as_str);
        let (street, loc) = str_t.get(v[c[3]].trim()).map_or((district, ""), |(s, l)| (s.as_str(), l.as_str()));
        let locality = if !loc.is_empty() { loc } else if !district.is_empty() { district } else { municipality };
        state.clear();
        state.push_str("AT-");
        state.push_str(&g[..g.len().min(1)]);
        f(&Row { pos, street, number, postcode: v[c[2]].trim(), locality, municipality, canton: "", district, state: &state, country: "AT" });
    })?;
    Ok(valid)
}

// ---- Germany: HK-DE text, Bremen shapefile, Hamburg GML, INSPIRE AD 4.0 GML

const DE_STATES: [&str; 16] = ["DE-SH", "DE-HH", "DE-NI", "DE-HB", "DE-NW", "DE-HE", "DE-RP", "DE-BW", "DE-BY", "DE-SL", "DE-BE", "DE-BB", "DE-MV", "DE-SN", "DE-ST", "DE-TH"];

fn de_state(code: &str) -> Option<&'static str> {
    let [a, b] = code.as_bytes() else { return None };
    (a.is_ascii_digit() && b.is_ascii_digit()).then(|| DE_STATES.get(((a - b'0') * 10 + (b - b'0')).wrapping_sub(1) as usize).copied()).flatten()
}

struct DeAddr<'a> { state: &'static str, zone: u8, east: f64, north: f64, street: &'a str, hnr: &'a str, addition: &'a str, postcode: &'a str, municipality: &'a str, locality: &'a str, district: &'a str }

fn emit_de(a: &DeAddr, number: &mut String, f: &mut dyn FnMut(&Row)) -> bool {
    let e = if a.east > 10_000_000.0 { a.east - a.zone as f64 * 1_000_000.0 } else { a.east };
    let pos = Crs::EtrsUtm(a.zone).to_wgs84(e, a.north);
    let hnr = a.hnr.trim();
    if !in_spec(Kind::HkDe.spec(), pos) || hnr.is_empty() || a.street.trim().is_empty() { return false; }
    let add = a.addition.trim();
    number.clear();
    number.push_str(hnr);
    if add.starts_with(|c: char| c.is_ascii_digit() || c == '(') { number.push(if add.bytes().all(|b| b.is_ascii_digit()) { '/' } else { ' ' }); }
    number.push_str(add);
    let postcode = Some(a.postcode.trim()).filter(|s| s.len() == 5 && s.bytes().all(|b| b.is_ascii_digit())).unwrap_or("");
    let locality = Some(a.locality.trim()).filter(|s| !s.is_empty()).unwrap_or(a.municipality.trim());
    f(&Row { pos, street: a.street.trim(), number, postcode, locality, municipality: a.municipality.trim(), canton: "", district: a.district.trim(), state: a.state, country: "DE" });
    true
}

fn read_de_text(r: impl Read, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let (mut r, mut v, mut num, mut valid, mut sep) = (BufReader::with_capacity(1 << 20, r), Vec::new(), String::new(), 0usize, None);
    each_line(&mut r, |line| {
        split_csv(line, *sep.get_or_insert_with(|| if line.matches(';').count() >= 10 { b';' } else { b',' }), &mut v);
        if v.len() >= 20 && v[2].trim() != "C" {
            if let (Some(state), Some(zone), Ok(east), Ok(north)) = (de_state(v[3].trim()), v[17].trim().parse::<u8>().ok().filter(|z| (31..=33).contains(z)), v[18].trim().replace(',', ".").parse(), v[19].trim().replace(',', ".").parse()) {
                let at = |i: usize| v.get(i).map_or("", String::as_str);
                let municipality = if matches!(state, "DE-BE" | "DE-HH") { &v[4] } else { &v[10] };
                valid += emit_de(&DeAddr { state, zone, east, north, street: &v[14], hnr: &v[15], addition: &v[16], postcode: at(20), municipality, locality: at(21), district: &v[12] }, &mut num, f) as usize;
            }
        }
        Ok(())
    })?;
    Ok(valid)
}

fn read_de_shapefile<R: Read + Seek>(z: &mut zip::ZipArchive<R>, zone: u8, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let ns = zip_names(z);
    let find = |ext: &str| ns.iter().find(|n| n.to_ascii_lowercase().ends_with(ext)).cloned().with_context(|| format!("no {ext}"));
    let mut shp = Vec::new();
    z.by_name(&find(".shp")?)?.read_to_end(&mut shp)?;
    let (mut pts, mut i) = (Vec::new(), 100);
    while i + 8 <= shp.len() {
        let len = u32::from_be_bytes(shp[i + 4..i + 8].try_into()?) as usize * 2;
        let c = shp.get(i + 8..i + 8 + len).context("shp record cut short")?;
        let kind = i32::from_le_bytes(c.get(..4).context("shp record without a type")?.try_into()?);
        pts.push((kind == 1 && c.len() >= 20).then(|| (f64::from_le_bytes(c[4..12].try_into().unwrap()), f64::from_le_bytes(c[12..20].try_into().unwrap()))));
        i += 8 + len;
    }
    let (mut r, mut h) = (BufReader::with_capacity(1 << 20, z.by_name(&find(".dbf")?)?), [0u8; 32]);
    r.read_exact(&mut h)?;
    let (records, hlen, rlen) = (u32::from_le_bytes(h[4..8].try_into()?) as usize, u16::from_le_bytes(h[8..10].try_into()?) as usize, u16::from_le_bytes(h[10..12].try_into()?) as usize);
    let mut rest = vec![0u8; hlen.checked_sub(32).context("dbf header too short")?];
    r.read_exact(&mut rest)?;
    let (mut fields, mut off) = (Vec::new(), 1usize);
    for d in rest.chunks(32) {
        if d[0] == 0x0d || d.len() < 32 { break; }
        fields.push((String::from_utf8_lossy(&d[..11]).trim_end_matches('\0').to_ascii_lowercase(), off, d[16] as usize));
        off += d[16] as usize;
    }
    anyhow::ensure!(off <= rlen && records == pts.len(), "dbf layout mismatch ({} points, {records} rows)", pts.len());
    let fld = |n: &str| fields.iter().find(|(x, ..)| x == n).map(|&(_, o, w)| (o, w));
    let need = |n: &str| fld(n).with_context(|| format!("no field {n}"));
    let (lan, stn, hnr, adz, plz, onm, ott) = (need("lan")?, need("stn")?, need("hnr")?, need("adz")?, need("plz")?, need("onm")?, fld("ott"));
    let (mut rec, mut num, mut valid) = (vec![0u8; rlen], String::new(), 0usize);
    for p in pts {
        r.read_exact(&mut rec)?;
        let Some((east, north)) = p.filter(|_| rec[0] != b'*') else { continue };
        let s = |(o, w): (usize, usize)| std::str::from_utf8(&rec[o..o + w]).unwrap_or("").trim();
        let Some(state) = de_state(s(lan)) else { continue };
        valid += emit_de(&DeAddr { state, zone, east, north, street: s(stn), hnr: s(hnr), addition: s(adz), postcode: s(plz), municipality: s(onm), locality: s(onm), district: ott.map(s).filter(|d| d.bytes().any(|b| !b.is_ascii_digit())).unwrap_or("") }, &mut num, f) as usize;
    }
    Ok(valid)
}

// ---- Minimal streaming XML reader shared by Hamburg GML and INSPIRE AD 4.0 GML

enum Tok<'a> { Open(&'a str, &'a str, bool), Close(&'a str), Text(&'a str) }
fn xml_walk(r: impl Read, mut on: impl FnMut(Tok<'_>)) -> Result<()> {
    let (mut r, mut buf, mut in_tag) = (BufReader::with_capacity(1 << 20, r), Vec::new(), false);
    fn local(t: &str) -> &str { let n = t.split(|c: char| c.is_ascii_whitespace() || c == '/').next().unwrap_or(""); n.rsplit(':').next().unwrap_or(n) }
    loop {
        buf.clear();
        let delim = if in_tag { b'>' } else { b'<' };
        if r.read_until(delim, &mut buf)? == 0 { return Ok(()); }
        let tag = in_tag;
        in_tag = !tag;
        if buf.last() == Some(&delim) { buf.pop(); }
        if tag {
            if matches!(buf.first(), None | Some(b'?' | b'!')) { continue; }
            let s = std::str::from_utf8(&buf).context("GML not in UTF-8")?;
            on(if let Some(rest) = s.strip_prefix('/') { Tok::Close(local(rest)) } else { Tok::Open(local(s), s, s.ends_with('/')) });
        } else if buf.iter().any(|b| !b.is_ascii_whitespace()) {
            on(Tok::Text(std::str::from_utf8(&buf).context("GML not in UTF-8")?.trim()));
        }
    }
}

fn xml_attr<'a>(tag: &'a str, name: &str) -> Option<&'a str> {
    let mut from = 0;
    while let Some(i) = tag[from..].find(name) {
        let at = from + i;
        if tag[..at].ends_with(|c: char| c.is_ascii_whitespace()) {
            if let Some(rest) = tag[at + name.len()..].strip_prefix('=') {
                for q in ['"', '\''] { if let Some(v) = rest.strip_prefix(q) { return v.find(q).map(|j| &v[..j]); } }
            }
        }
        from = at + name.len();
    }
    None
}

fn xml_unescape(s: &str) -> std::borrow::Cow<'_, str> {
    if !s.contains('&') { return s.into(); }
    let (mut out, mut rest) = (String::with_capacity(s.len()), s);
    while let Some(i) = rest.find('&') {
        out.push_str(&rest[..i]);
        rest = &rest[i..];
        let end = rest.find(';').filter(|&e| e <= 10);
        let c = end.and_then(|e| match &rest[1..e] {
            "amp" => Some('&'), "lt" => Some('<'), "gt" => Some('>'), "quot" => Some('"'), "apos" => Some('\''),
            n if n.starts_with("#x") || n.starts_with("#X") => u32::from_str_radix(&n[2..], 16).ok().and_then(char::from_u32),
            n if n.starts_with('#') => n[1..].parse().ok().and_then(char::from_u32),
            _ => None,
        });
        if let (Some(c), Some(e)) = (c, end) { out.push(c); rest = &rest[e + 1..]; } else { out.push('&'); rest = &rest[1..]; }
    }
    out.push_str(rest);
    out.into()
}

fn fnv1a(id: &str) -> u64 { id.bytes().fold(0xcbf2_9ce4_8422_2325, |h, b| (h ^ b as u64).wrapping_mul(0x0000_0100_0000_01b3)) }
fn href_id(href: &str) -> &str { href.rsplit(['#', '/']).next().unwrap_or(href) }
fn parse_pos(s: &str) -> Option<(f64, f64)> { let mut it = s.split_whitespace().map(str::parse::<f64>); Some((it.next()?.ok()?, it.next()?.ok()?)) }

fn read_hh_gml(r: impl Read, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let (mut fs, mut pos, mut want, mut zone, mut num, mut valid) = ([String::new(), String::new(), String::new(), String::new(), String::new()], None, 0u8, 32u8, String::new(), 0usize);
    xml_walk(r, |t| {
        let w = std::mem::take(&mut want);
        match t {
            Tok::Open(local, tag, empty) => {
                if let Some(s) = xml_attr(tag, "srsName") { if s == "EPSG:25833" { zone = 33; } else if s == "EPSG:25832" { zone = 32; } }
                let idx = match local { "strname" => 1, "hausnr" => 2, "zusatz" => 3, "plz" => 4, "portsname" => 5, "pos" => 6, _ => 0 };
                if idx > 0 { if empty && idx <= 5 { fs[idx - 1].clear(); } else if !empty { want = idx as u8; } }
            }
            Tok::Text(s) if w == 6 => pos = parse_pos(s),
            Tok::Text(s) if (1..=5).contains(&w) => fs[w as usize - 1] = xml_unescape(s).into_owned(),
            Tok::Close("adressen") => {
                if let Some((east, north)) = pos.take() {
                    valid += emit_de(&DeAddr { state: "DE-HH", zone, east, north, street: &fs[0], hnr: &fs[1], addition: &fs[2], postcode: &fs[3], municipality: "Hamburg", locality: &fs[4], district: "" }, &mut num, f) as usize;
                }
                for s in &mut fs { s.clear(); }
            }
            _ => {}
        }
    })?;
    Ok(valid)
}

fn read_inspire<R: Read + Seek>(z: &mut zip::ZipArchive<R>, members: &[usize], f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let (mut streets, mut units, mut areas, mut postcodes) = (FxHashMap::default(), FxHashMap::default(), FxHashMap::default(), FxHashMap::default());
    let kind_of = |l: &str| match l { "ThoroughfareName" => 1u8, "AdminUnitName" => 2, "AddressAreaName" => 3, "PostalDescriptor" => 4, _ => 0 };
    for &mi in members {
        let (mut fk, mut id, mut level, mut name, mut want) = (0u8, 0u64, 0u8, None::<String>, false);
        xml_walk(z.by_index(mi)?, |t| {
            let wanted = std::mem::take(&mut want);
            match t {
                Tok::Open(local, tag, empty) => {
                    let k = kind_of(local);
                    if k > 0 { if let Some(i) = xml_attr(tag, "gml:id") { (fk, id, level, name) = (k, fnv1a(i), 0, None); return; } }
                    if fk == 0 { return; }
                    match local {
                        "level" => level = xml_attr(tag, "xlink:href").and_then(|h| href_id(h).trim_end_matches(|c: char| !c.is_ascii_digit()).parse().ok()).unwrap_or(0),
                        "text" if fk != 4 && name.is_none() && !empty => want = true,
                        "postCode" if fk == 4 && name.is_none() && !empty => want = true,
                        _ => {}
                    }
                }
                Tok::Text(s) if wanted => name = Some(xml_unescape(s).into_owned()),
                Tok::Close(local) if fk > 0 && kind_of(local) == fk => {
                    if let Some(s) = name.take() {
                        match fk { 1 => { streets.insert(id, s); } 2 => { units.insert(id, (level, s)); } 3 => { areas.insert(id, s); } _ => { postcodes.insert(id, s); } }
                    }
                    fk = 0;
                }
                _ => {}
            }
        })?;
    }
    let (mut seen, mut valid, mut num) = (FxHashSet::default(), 0usize, String::new());
    for &mi in members {
        let (mut inside, mut id, mut pos, mut zone, mut want, mut in_d) = (false, 0u64, None, 0u8, 0u8, false);
        let (mut hnr, mut ext, mut ext2, mut desig, mut dkind) = (String::new(), String::new(), String::new(), String::new(), String::new());
        let (mut street, mut area, mut pc, mut a_units) = (None, None, None, Vec::new());
        xml_walk(z.by_index(mi)?, |t| {
            let w = std::mem::take(&mut want);
            match t {
                Tok::Open(local, tag, empty) => {
                    if let Some(srs) = xml_attr(tag, "srsName") { zone = if srs.ends_with("25832") { 32 } else if srs.ends_with("25833") { 33 } else { 0 }; }
                    if local == "Address" {
                        if let Some(i) = xml_attr(tag, "gml:id") {
                            (inside, id, pos, street, area, pc, in_d) = (true, fnv1a(i), None, None, None, None, false);
                            hnr.clear(); ext.clear(); ext2.clear(); a_units.clear();
                        }
                        return;
                    }
                    if !inside || empty && !matches!(local, "type" | "component") { return; }
                    match local {
                        "pos" if pos.is_none() => want = 1,
                        "LocatorDesignator" => { in_d = true; desig.clear(); dkind.clear(); }
                        "designator" if in_d => want = 2,
                        "type" if in_d => dkind = xml_attr(tag, "xlink:href").map(href_id).unwrap_or("").to_string(),
                        "component" => if let Some(target) = xml_attr(tag, "xlink:href").map(href_id) {
                            let h = fnv1a(target);
                            if streets.contains_key(&h) { street = Some(h); }
                            else if units.contains_key(&h) { a_units.push((h, target.rsplit('_').next().and_then(|k| k.get(..2)).and_then(de_state))); }
                            else if areas.contains_key(&h) { area = Some(h); }
                            else if postcodes.contains_key(&h) { pc = Some(h); }
                        },
                        _ => {}
                    }
                }
                Tok::Text(s) if w == 1 => pos = parse_pos(s),
                Tok::Text(s) if w == 2 => desig = xml_unescape(s).into_owned(),
                Tok::Close("LocatorDesignator") if inside => {
                    let d = std::mem::take(&mut desig);
                    match dkind.as_str() { "addressNumber" => hnr = d, "addressNumberExtension" => ext = d, "addressNumber2ndExtension" => ext2 = d, _ => {} }
                    in_d = false;
                }
                Tok::Close("Address") if inside => {
                    inside = false;
                    let (Some((east, north)), true) = (pos, zone == 32 || zone == 33) else { return };
                    if !seen.insert(id) { return; }
                    let Some(state) = a_units.iter().find_map(|u| u.1) else { return };
                    let municipality = a_units.iter().filter_map(|u| units.get(&u.0)).max_by_key(|u| u.0).map_or("", |u| u.1.as_str());
                    fn get(m: &FxHashMap<u64, String>, h: Option<u64>) -> &str { h.and_then(|h| m.get(&h)).map_or("", String::as_str) }
                    ext.push_str(&ext2);
                    valid += emit_de(&DeAddr { state, zone, east, north, street: get(&streets, street), hnr: &hnr, addition: &ext, postcode: get(&postcodes, pc), municipality, locality: "", district: get(&areas, area) }, &mut num, f) as usize;
                }
                _ => {}
            }
        })?;
    }
    Ok(valid)
}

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
    if has(".shp") && has(".dbf") {
        let mut prj = String::new();
        if let Some(i) = ns.iter().position(|n| n.ends_with(".prj")) { let _ = z.by_index(i).map(|mut e| e.read_to_string(&mut prj)); }
        return read_de_shapefile(z, if prj.contains("Zone_33") || prj.contains("zone 33") || prj.contains("Zone 33") { 33 } else { 32 }, f);
    }
    if let Some((_, i)) = (0..z.len()).filter_map(|i| z.by_index(i).ok().filter(|e| e.name().is_ok_and(|n| { let n = n.to_ascii_lowercase(); n.ends_with(".txt") || n.ends_with(".csv") })).map(|e| (e.size(), i))).max_by_key(|&(sz, i)| (sz, std::cmp::Reverse(i))) {
        return read_de_text(z.by_index(i)?, f);
    }
    if depth == 0 && has(".zip") {
        let mut inner = Vec::new();
        z.by_index(ns.iter().position(|n| n.ends_with(".zip")).unwrap())?.read_to_end(&mut inner)?;
        return read_de_archive(&mut zip::ZipArchive::new(Cursor::new(inner)).with_context(|| format!("{}: the zip in it is not one", path.display()))?, path, 1, f);
    }
    bail!("{}: no house coordinates in the zip (a text file, a shapefile, GML or INSPIRE addresses)", path.display())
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

    fn mk_zip(files: &[(&str, &[u8])]) -> Vec<u8> {
        let mut w = zip::ZipWriter::new(Cursor::new(Vec::new()));
        for (name, body) in files {
            w.start_file(*name, zip::write::SimpleFileOptions::default()).unwrap();
            std::io::Write::write_all(&mut w, body).unwrap();
        }
        w.finish().unwrap().into_inner()
    }

    #[test]
    fn reads_bev_and_de_layouts() {
        type Out = (String, String, String, String, String, String, String, LatLon);
        let push = |v: &mut Vec<Out>, r: &Row| v.push((r.street.into(), r.number.into(), r.postcode.into(), r.municipality.into(), r.locality.into(), r.district.into(), r.state.into(), r.pos));
        let dir = std::env::temp_dir().join(format!("kante-reg-all-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();

        // BEV (AT): street, quoted ";" farm name, plot skipped, Ortschaft fallback, min-count error
        let at_p = dir.join("at.zip");
        std::fs::write(&at_p, mk_zip(&[
            ("GEMEINDE.csv", "\u{feff}GKZ;GEMEINDENAME\n\"10101\";\"Eisenstadt\"\n\"70101\";\"Innsbruck\"\n".as_bytes()),
            ("ORTSCHAFT.csv", "\u{feff}GKZ;OKZ;ORTSNAME\n\"10101\";\"00002\";\"Kleinhöflein im Burgenland\"\n\"70101\";\"00001\";\"Innsbruck\"\n".as_bytes()),
            ("STRASSE.csv", "\u{feff}SKZ;STRASSENNAME;ZUSTELLORT\n\"000002\";\"Untere Kirchberggasse\";\"Eisenstadt\"\n".as_bytes()),
            ("ADRESSE.csv", "\u{feff}GKZ;OKZ;PLZ;SKZ;HNR_ADR_ZUSAMMEN;GNRADRESSE;HOFNAME;RW;HW;EPSG\n\"10101\";\"00002\";\"7000\";\"000002\";\"5\";0;\"\";12761.00;300090.18;31256\n\"10101\";\"00002\";\"7000\";\"000002\";\"7\";0;\"Hof; \"\"Alt\"\"\";12781.98;300067.18;31256\n\"10101\";\"00002\";\"7000\";\"000025\";\"GNR 1512\";1;\"\";14994.18;303384.34;31256\n\"70101\";\"00001\";\"6020\";\"\";\"12\";0;\"\";-70000.0;240000.0;31254\n".as_bytes()),
        ])).unwrap();
        let mut got = Vec::new();
        assert!(for_each_of(Kind::Bev, &at_p, None, |r| push(&mut got, r)).is_err() && got.len() == 3);
        assert_eq!((got[0].0.as_str(), got[0].1.as_str(), got[0].2.as_str(), got[0].3.as_str(), got[0].4.as_str(), got[0].5.as_str(), got[0].6.as_str()), ("Untere Kirchberggasse", "5", "7000", "Eisenstadt", "Eisenstadt", "Kleinhöflein im Burgenland", "AT-1"));
        assert_eq!((got[1].1.as_str(), got[2].0.as_str(), got[2].6.as_str()), ("7", "Innsbruck", "AT-7"));
        assert!(got[2].7.dist_m(&LatLon::from_deg(47.295065934, 9.407537440)) < 0.05);

        // HK-DE text: NRW, Berlin, zone-first, Saxony, Hesse commas, BW quality C & additions
        let de_rows = |t: &str| { let mut o = Vec::new(); read_de_text(t.as_bytes(), &mut |r| push(&mut o, r)).unwrap(); o };
        let r = de_rows("N;x;B;05;NRW;9;A;11;B;000;Bochum;0000;;1;Wilhelm-Leithe-Weg;76;a;32;370473.340;5703695.059;2026-10-01\r\n;x;A;11;Berlin;0;;00;;002;FK;0201;Friedrichshain;1;Pauline-Staegemann-Straße;6;;33;392931.938;5820647.869;10249\r\nN;x;A;05;NRW;9;A;11;B;000;Bochum;0000;;1;Obertor;50;;32;32370279.838;5705335.366\r\nN;x;A;05;NRW;9;;11;;000;B;0000;;1;Weg;;;32;370473.340;5703695.059");
        assert_eq!((r.len(), r[0].0.as_str(), r[0].1.as_str(), r[0].2.as_str(), r[0].6.as_str()), (3, "Wilhelm-Leithe-Weg", "76a", "", "DE-NW"));
        assert_eq!((r[1].2.as_str(), r[1].3.as_str(), r[1].5.as_str(), r[1].6.as_str()), ("10249", "Berlin", "Friedrichshain", "DE-BE"));
        assert!(r[1].7.dist_m(&LatLon::from_deg(52.525401438, 13.421796143)) < 0.05 && r[2].7.dist_m(&LatLon::from_deg(51.484274860, 7.131745305)) < 0.05);
        let sn = de_rows("nba;oid;qua;landschl;land;a;b;c;d;e;gmd;f;ott;g;str;hnr;adz;zone;ostwert;nordwert;postplz;postonm\r\nN;x;A;14;Sachsen;5;C;11;C;000;Stadt Chemnitz;0010;Z;1;Str;112;;33;354330.303;5634651.954;09111;Chemnitz");
        assert_eq!((sn[0].2.as_str(), sn[0].3.as_str(), sn[0].4.as_str(), sn[0].6.as_str()), ("09111", "Stadt Chemnitz", "Chemnitz", "DE-SN"));
        let he = de_rows("a,b,c,d,e,f,g,h,i,j,k,l,m,n,o,p,q,r,s,t\r\nN,x,A,\"06\",Hessen,\"6\",K,\"11\",K,\"000\",Kassel,\"1\",K,\"1\",Akazienweg,\"3\",A,\"32\",\"534215.816\",\"5685098.32\"");
        assert_eq!((he[0].0.as_str(), he[0].1.as_str(), he[0].3.as_str(), he[0].6.as_str()), ("Akazienweg", "3A", "Kassel", "DE-HE"));
        let bw = |q, s, h, a| format!("N;x;{q};08;BW;3;F;15;B;064;K;0000;;1;{s};{h};{a};32;423975.415;5313003.363");
        let bw_got: Vec<_> = de_rows(&[bw("C", "K", "39753003", ""), bw("A", "K", "14", ""), bw("A", "E", "13", "1"), bw("A", "A", "32", "1/2"), bw("B", "K", "16", "a"), bw("A", "S", "13", "(134)"), bw("A", "J", "156", "/158")].join("\n")).into_iter().map(|x| format!("{} {}", x.0, x.1)).collect();
        assert_eq!(bw_got, ["K 14", "E 13/1", "A 32 1/2", "K 16a", "S 13 (134)", "J 156/158"]);

        // Hamburg GML, INSPIRE (Thuringia + multi-tile Lower Saxony), Bremen nested shapefile, min-count check
        let mut hho = Vec::new();
        assert_eq!(read_hh_gml(b"<fme:FC><fme:adressen><fme:strname>1. Hafenstra\xc3\x9fe</fme:strname><fme:hausnr>1</fme:hausnr><fme:zusatz/><fme:plz>21079</fme:plz><fme:portsname>Hamburg</fme:portsname><gml:Point srsName=\"EPSG:25832\"><gml:pos>564482.461 5925077.72</gml:pos></gml:Point></fme:adressen><fme:adressen><fme:strname>A &amp; B</fme:strname><fme:hausnr>3</fme:hausnr><fme:zusatz>b</fme:zusatz><fme:plz>20095</fme:plz><gml:pos>566000 5934000</gml:pos></fme:adressen></fme:FC>".as_slice(), &mut |r| push(&mut hho, r)).unwrap(), 2);
        assert_eq!((hho[0].0.as_str(), hho[0].1.as_str(), hho[1].0.as_str(), hho[1].1.as_str(), hho[0].6.as_str()), ("1. Hafenstraße", "1", "A & B", "3b", "DE-HH"));

        let read_de_z = |fs: &[(&str, &[u8])]| { let (mut z, mut o) = (zip::ZipArchive::new(Cursor::new(mk_zip(fs))).unwrap(), Vec::new()); (read_de_archive(&mut z, Path::new("x.zip"), 0, &mut |r| push(&mut o, r)).unwrap(), o) };
        let hd = "<D xmlns:ad=\"http://inspire.ec.europa.eu/schemas/ad/4.0\">";
        let th = format!("{hd}<ad:Address gml:id=\"A1\"><gml:Point srsName=\"EPSG/0/25832\"><gml:pos>642331.705 5649942.648</gml:pos></gml:Point><ad:LocatorDesignator><ad:designator>12</ad:designator><ad:type xlink:href=\"#addressNumber\"/></ad:LocatorDesignator><ad:LocatorDesignator><ad:designator>a</ad:designator><ad:type xlink:href=\"#addressNumberExtension\"/></ad:LocatorDesignator><ad:component xlink:href=\"#AdminUnitName_16\"/><ad:component xlink:href=\"#AdminUnitName_16051000\"/><ad:component xlink:href=\"#T1\"/></ad:Address><ad:Address gml:id=\"A2\"><gml:pos>642400 5649900</gml:pos><ad:component xlink:href=\"#AdminUnitName_16\"/></ad:Address><ad:AdminUnitName gml:id=\"AdminUnitName_16\"><gn:text>Thüringen</gn:text><ad:level xlink:href=\"#2ndOrder\"/></ad:AdminUnitName><ad:AdminUnitName gml:id=\"AdminUnitName_16051000\"><gn:text>Erfurt</gn:text><ad:level xlink:href=\"#6thOrder\"/></ad:AdminUnitName><ad:ThoroughfareName gml:id=\"T1\"><gn:text>Anger</gn:text></ad:ThoroughfareName></D>");
        let (n, o) = read_de_z(&[("th.gml", th.as_bytes())]);
        assert_eq!((n, o[0].0.as_str(), o[0].1.as_str(), o[0].3.as_str(), o[0].6.as_str()), (1, "Anger", "12a", "Erfurt", "DE-TH"));

        let ni_a = "<Address gml:id=\"A\"><gml:Point srsName=\"epsg/0/25832\"><gml:pos>550000 5800000</gml:pos></gml:Point><LocatorDesignator><designator>7</designator><type xlink:href=\"x/addressNumber\"/></LocatorDesignator><LocatorDesignator><designator>1</designator><type xlink:href=\"x/addressNumberExtension\"/></LocatorDesignator><component xlink:href=\"x/AdminUnitName_03\"/><component xlink:href=\"x/AdminUnitName_03241001\"/><component xlink:href=\"x/T1\"/><component xlink:href=\"x/Ar1\"/><component xlink:href=\"x/P1\"/></Address>";
        let ni_b = "<Address gml:id=\"B\"><gml:pos>550100 5800100</gml:pos><LocatorDesignator><designator>3</designator><type xlink:href=\"x/addressNumber\"/></LocatorDesignator><component xlink:href=\"x/AdminUnitName_03\"/><component xlink:href=\"x/AdminUnitName_03241001\"/><component xlink:href=\"x/T2\"/></Address><Address gml:id=\"C\"><gml:Point srsName=\"EPSG/0/4258\"><gml:pos>52.37 9.74</gml:pos></gml:Point><LocatorDesignator><designator>5</designator><type xlink:href=\"x/addressNumber\"/></LocatorDesignator><component xlink:href=\"x/AdminUnitName_03241001\"/><component xlink:href=\"x/T2\"/></Address>";
        let ni_n = format!("{hd}<AdminUnitName gml:id=\"AdminUnitName_03\"><gn:text>NI</gn:text><level xlink:href=\"x/2ndOrder\"/></AdminUnitName><AdminUnitName gml:id=\"AdminUnitName_03241001\"><gn:text>Hannover</gn:text><level xlink:href=\"x/6thOrder\"/></AdminUnitName><ThoroughfareName gml:id=\"T1\"><gn:text>Kröpcke</gn:text></ThoroughfareName><ThoroughfareName gml:id=\"T2\"><gn:text>A &amp; B</gn:text></ThoroughfareName><AddressAreaName gml:id=\"Ar1\"><gn:text>Mitte</gn:text></AddressAreaName><PostalDescriptor gml:id=\"P1\"><postCode>30159</postCode></PostalDescriptor></D>");
        let (n, o) = read_de_z(&[("t1.gml", format!("{hd}{ni_a}</D>").as_bytes()), ("t2.gml", format!("{hd}{ni_a}{ni_b}</D>").as_bytes()), ("n.gml", ni_n.as_bytes())]);
        assert_eq!((n, o[0].0.as_str(), o[0].1.as_str(), o[0].2.as_str(), o[0].3.as_str(), o[0].5.as_str(), o[0].6.as_str(), o[1].0.as_str()), (2, "Kröpcke", "7/1", "30159", "Hannover", "Mitte", "DE-NI", "A & B"));

        let (mut shp, fields) = (vec![0u8; 100], [("lan", 2), ("stn", 40), ("hnr", 6), ("adz", 4), ("plz", 5), ("onm", 20)]);
        for (i, (x, y)) in [(489618.714f64, 5875613.918f64), (487000.0, 5882000.0)].into_iter().enumerate() { shp.extend((i as u32 + 1).to_be_bytes()); shp.extend(10u32.to_be_bytes()); shp.extend(1i32.to_le_bytes()); shp.extend(x.to_le_bytes()); shp.extend(y.to_le_bytes()); }
        let mut dbf = vec![0u8; 32];
        dbf[0] = 3; dbf[4..8].copy_from_slice(&2u32.to_le_bytes()); dbf[8..10].copy_from_slice(&((33 + 32 * fields.len()) as u16).to_le_bytes()); dbf[10..12].copy_from_slice(&78u16.to_le_bytes());
        for (name, w) in fields { let mut d = [0u8; 32]; d[..name.len()].copy_from_slice(name.as_bytes()); d[11] = b'C'; d[16] = w as u8; dbf.extend(d); }
        dbf.push(0x0d);
        for row in [["04", "Arster Heerstraße", "37", "c", "28279", "Bremen"], ["04", "Am Markt", "1", "", "28195", "Bremen"]] { dbf.push(b' '); for (v, (_, w)) in row.iter().zip(fields) { let mut c = v.as_bytes().to_vec(); c.resize(w, b' '); dbf.extend(c); } }
        let inner = mk_zip(&[("A.shp", &shp), ("A.dbf", &dbf), ("A.prj", b"ETRS_1989_UTM_Zone_32N")]);
        let (n, o) = read_de_z(&[("inner.zip", &inner)]);
        assert_eq!((n, o[0].0.as_str(), o[0].1.as_str(), o[0].2.as_str(), o[0].6.as_str()), (2, "Arster Heerstraße", "37c", "28279", "DE-HB"));

        let de_p = dir.join("be.zip");
        std::fs::write(&de_p, mk_zip(&[("info.txt", b"Land: BE\n"), ("adr.txt", ";x;A;11;Berlin;0;;00;;002;FK;0201;F;1;Str;6;;33;392931.938;5820647.869;10249\r\n".as_bytes())])).unwrap();
        let mut cnt = 0;
        assert!(for_each_of(Kind::HkDe, &de_p, None, |_| cnt += 1).is_err() && cnt == 1);
        std::fs::remove_dir_all(&dir).ok();
    }
}
