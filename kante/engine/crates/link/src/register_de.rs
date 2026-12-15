//! The German states' house coordinates ("Hauskoordinaten": one address point per building address), the zip as the
//! state publishes it (or as `scripts/fetch/de.sh` writes it from a state's web service), read in place. Which states
//! publish them openly, how, and what is read where they do not: `docs/regions.md`, "Germany".
//!
//! Four layouts:
//!
//! - **HK-DE text** (most states): one row an address, `;`-separated (Hesse: `,` with quotes), a header line or none.
//!   Its columns:
//!
//!   | 0 | 1 | 2 | 3 | 4 | 5–8 | 9 | 10 | 11 | 12 | 13 | 14 | 15 | 16 | 17 | 18 | 19 | 20 | 21 | … |
//!   |---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
//!   | NBA | object id | quality | state code | state | district, county (codes, names) | municipality code | municipality | Ortsteil code | Ortsteil | street code | street | number | addition | UTM zone | east | north | postcode | postal locality | … |
//!
//!   Quality A and B are official addresses; C, the cadastre's own numbers, are not read. Columns 20 on are there only
//!   where the state gives postal data (Berlin, Saxony, Schleswig-Holstein); NRW ends with
//!   a date there. The coordinates are ETRS89 / UTM in the zone column (32 or 33; an easting with the zone before it,
//!   as some states write it, is read too).
//! - **Bremen**: ALKIS building addresses as a shapefile (points, UTM 32), in a zip inside the zip; the fields `lan`,
//!   `stn`, `hnr`, `adz`, `plz`, `onm`.
//! - **Hamburg**: ALKIS addresses as GML (`fme:adressen` with `strname`, `hausnr`, `zusatz`, `plz`, `portsname` and a
//!   `gml:pos` in EPSG:25832), an element a line.
//! - **INSPIRE addresses** (AD 4.0 GML; Thuringia's file, Lower Saxony's WFS as `inspire_ad_wfs.py` keeps it, one
//!   GML or many in the zip): an `Address` has a position in ETRS89 / UTM 32 or 33, its number and the number's
//!   additions as locator designators, and points (`xlink:href`, `#id` or a URI ending in the id) at its street
//!   (`ThoroughfareName`), its administrative units (`AdminUnitName`, the state's key first in the id), and where
//!   given its place (`AddressAreaName`) and postcode (`PostalDescriptor`). These may come before or after the
//!   addresses, in the same file or another: the names are read first, the addresses in a second pass. The
//!   municipality is the address's lowest administrative unit; an address in two files (tiles overlap) is read once.
//!
//! The city states (Berlin, Hamburg, Bremen's two cities) list their boroughs as municipalities or none: their
//! municipality is the city.

use crate::register::Row;
use crate::register_at::each_line;
use anyhow::{bail, Context, Result};
use kante_core::geo::BBox;
use kante_core::proj::Crs;
use kante_core::swiss::split_csv;
use std::collections::{HashMap, HashSet};
use std::io::{BufRead, BufReader, Cursor, Read, Seek};
use std::path::Path;

/// The smallest state register (Bremen) has some 170 000 addresses: a file with fewer usable ones than this is not one.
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

/// One address of any layout, before it becomes a [`Row`].
struct Addr<'a> {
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
fn emit(a: &Addr, number: &mut String, f: &mut dyn FnMut(&Row)) -> bool {
    let mut e = a.east;
    if e > 10_000_000.0 {
        // "32370279.838": the zone first
        e -= a.zone as f64 * 1_000_000.0;
    }
    let pos = Crs::EtrsUtm(a.zone).to_wgs84(e, a.north);
    if !(GERMANY.0.contains(&pos.lat_deg()) && GERMANY.1.contains(&pos.lon_deg())) {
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
    f(&Row { pos, street: a.street.trim(), number, postcode, locality, municipality: a.municipality.trim(), canton: "", district: a.district.trim(), state: a.state, country: "DE" });
    true
}

/// One HK-DE text row as an [`Addr`].
fn text_row(v: &[String]) -> Option<Addr<'_>> {
    // quality C: a number the cadastre keeps for itself (a farmstead, a shed), not an address; Baden-Württemberg's are
    // eight digits made of the coordinates' last four (HK-DE's description, "Qualität C: katasterinterne Hausnummern")
    if v.len() < 20 || v[2].trim() == "C" {
        return None;
    }
    let state = state_iso(v[3].trim())?;
    let zone: u8 = v[17].trim().parse().ok().filter(|z| (31..=33).contains(z))?;
    let (east, north) = (v[18].trim().replace(',', ".").parse::<f64>().ok()?, v[19].trim().replace(',', ".").parse::<f64>().ok()?);
    let city_state = matches!(state, "DE-BE" | "DE-HH");
    let municipality = if city_state { &v[4] } else { &v[10] };
    let at = |i: usize| v.get(i).map(|s| s.as_str()).unwrap_or("");
    Some(Addr { state, zone, east, north, street: &v[14], hnr: &v[15], addition: &v[16], postcode: at(20), municipality, locality: at(21), district: &v[12] })
}

/// The separator of an HK-DE text: `;`, or `,` (Hesse) where a line has no `;` to speak of.
fn separator(line: &str) -> u8 {
    if line.matches(';').count() >= 10 {
        b';'
    } else {
        b','
    }
}

fn read_text(r: impl Read, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let mut r = BufReader::with_capacity(1 << 20, r);
    let (mut v, mut number, mut valid, mut sep) = (Vec::new(), String::new(), 0usize, None);
    each_line(&mut r as &mut dyn BufRead, |line| {
        let s = *sep.get_or_insert_with(|| separator(line));
        split_csv(line, s, &mut v);
        if let Some(a) = text_row(&v) {
            valid += emit(&a, &mut number, f) as usize;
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
fn read_shapefile<R: Read + Seek>(z: &mut zip::ZipArchive<R>, zone: u8, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let names = names(z);
    let name = |ext: &str| names.iter().find(|n| n.to_ascii_lowercase().ends_with(ext)).cloned();
    let (shp_name, dbf_name) = (name(".shp").context("no .shp")?, name(".dbf").context("no .dbf")?);
    let mut shp = Vec::new();
    z.by_name(&shp_name)?.read_to_end(&mut shp)?;
    // the points, in the records' order (a null shape: none)
    let mut points: Vec<Option<(f64, f64)>> = Vec::new();
    let mut i = 100;
    while i + 8 <= shp.len() {
        let len = u32::from_be_bytes(shp[i + 4..i + 8].try_into()?) as usize * 2;
        let c = shp.get(i + 8..i + 8 + len).context("shp record cut short")?;
        let kind = i32::from_le_bytes(c.get(..4).context("shp record without a type")?.try_into()?);
        points.push(if kind == 1 && c.len() >= 20 { Some((f64::from_le_bytes(c[4..12].try_into()?), f64::from_le_bytes(c[12..20].try_into()?))) } else { None });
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
    let (mut number, mut valid) = (String::new(), 0usize);
    for p in points {
        r.read_exact(&mut rec)?;
        let Some((east, north)) = p else { continue };
        if rec[0] == b'*' {
            continue;
        }
        let s = |(o, w): (usize, usize)| std::str::from_utf8(&rec[o..o + w]).unwrap_or("").trim();
        let Some(state) = state_iso(s(lan)) else { continue };
        let a = Addr { state, zone, east, north, street: s(stn), hnr: s(hnr), addition: s(adz), postcode: s(plz), municipality: s(onm), locality: s(onm), district: ott.map(s).filter(|d| d.bytes().any(|b| !b.is_ascii_digit())).unwrap_or("") };
        valid += emit(&a, &mut number, f) as usize;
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
fn read_gml(r: impl Read, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let mut r = BufReader::with_capacity(1 << 20, r);
    #[derive(Default)]
    struct A {
        street: String,
        hnr: String,
        addition: String,
        postcode: String,
        locality: String,
        pos: Option<(f64, f64)>,
    }
    let (mut a, mut number, mut valid, mut zone) = (A::default(), String::new(), 0usize, 32u8);
    each_line(&mut r as &mut dyn BufRead, |line| {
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
            let mut it = s.split_whitespace().map(str::parse::<f64>);
            a.pos = match (it.next(), it.next()) {
                (Some(Ok(e)), Some(Ok(n))) => Some((e, n)),
                _ => None,
            };
        } else if line.starts_with("</fme:adressen>") {
            if let Some((east, north)) = a.pos {
                let x = Addr { state: "DE-HH", zone, east, north, street: &a.street, hnr: &a.hnr, addition: &a.addition, postcode: &a.postcode, municipality: "Hamburg", locality: &a.locality, district: "" };
                valid += emit(&x, &mut number, f) as usize;
            }
            a = A::default();
        }
        Ok(())
    })?;
    Ok(valid)
}

/// A GML file a tag or a text at a time: as much XML as INSPIRE's addresses need (declarations, comments and processing
/// instructions skipped, a text of white space none), whether laid out an element a line or not.
struct Xml<R> {
    r: R,
    buf: Vec<u8>,
    in_tag: bool,
}

enum Tok<'a> {
    /// a start tag: its local name, the whole tag (its attributes), whether it closes itself (`<a/>`)
    Open(&'a str, &'a str, bool),
    /// an end tag's local name
    Close(&'a str),
    /// a text, trimmed, entities not decoded
    Text(&'a str),
}

impl<R: BufRead> Xml<R> {
    fn new(r: R) -> Self {
        Xml { r, buf: Vec::new(), in_tag: false }
    }

    fn next(&mut self) -> Result<Option<Tok<'_>>> {
        #[derive(Clone, Copy)]
        enum Kind {
            Open,
            Close,
            Text,
        }
        let kind = loop {
            self.buf.clear();
            let delim = if self.in_tag { b'>' } else { b'<' };
            if self.r.read_until(delim, &mut self.buf)? == 0 {
                return Ok(None);
            }
            let tag = self.in_tag;
            self.in_tag = !tag;
            if self.buf.last() == Some(&delim) {
                self.buf.pop();
            }
            if tag {
                match self.buf.first() {
                    None | Some(b'?' | b'!') => continue,
                    Some(b'/') => break Kind::Close,
                    _ => break Kind::Open,
                }
            } else if self.buf.iter().any(|b| !b.is_ascii_whitespace()) {
                break Kind::Text;
            }
        };
        let s = std::str::from_utf8(&self.buf).context("GML not in UTF-8")?;
        Ok(Some(match kind {
            Kind::Open => Tok::Open(local_name(s), s, s.ends_with('/')),
            Kind::Close => Tok::Close(local_name(&s[1..])),
            Kind::Text => Tok::Text(s.trim()),
        }))
    }
}

/// A tag's name without its namespace prefix ("ad:Address" and "Address": "Address").
fn local_name(tag: &str) -> &str {
    let name = tag.split(|c: char| c.is_ascii_whitespace() || c == '/').next().unwrap_or("");
    name.rsplit(':').next().unwrap_or(name)
}

/// An attribute's value in a tag, as written (`name="…"` or `name='…'`).
fn attr<'a>(tag: &'a str, name: &str) -> Option<&'a str> {
    let mut from = 0;
    while let Some(i) = tag[from..].find(name) {
        let at = from + i;
        if tag[..at].ends_with(|c: char| c.is_ascii_whitespace()) {
            let rest = &tag[at + name.len()..];
            for q in ['"', '\''] {
                if let Some(v) = rest.strip_prefix('=').and_then(|r| r.strip_prefix(q)) {
                    return v.find(q).map(|j| &v[..j]);
                }
            }
        }
        from = at + name.len();
    }
    None
}

/// A text with XML's entities decoded (the five named ones and numbers).
fn unescape(s: &str) -> std::borrow::Cow<'_, str> {
    if !s.contains('&') {
        return s.into();
    }
    let (mut out, mut rest) = (String::with_capacity(s.len()), s);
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
        match (c, end) {
            (Some(c), Some(e)) => {
                out.push(c);
                rest = &rest[e + 1..];
            }
            _ => {
                out.push('&');
                rest = &rest[1..];
            }
        }
    }
    out.push_str(rest);
    out.into()
}

/// An id as a number (FNV-1a), for the tables of names and of the addresses read.
fn id_hash(id: &str) -> u64 {
    id.bytes().fold(0xcbf2_9ce4_8422_2325, |h, b| (h ^ b as u64).wrapping_mul(0x0000_0100_0000_01b3))
}

/// The id a reference points at: after its `#`, or a URI's last part.
fn href_id(href: &str) -> &str {
    href.rsplit(['#', '/']).next().unwrap_or(href)
}

/// What INSPIRE addresses point at, by id: street names, administrative units (their level, 1 to 6, and name), places
/// and postcodes.
#[derive(Default)]
struct InspireNames {
    streets: HashMap<u64, String>,
    units: HashMap<u64, (u8, String)>,
    areas: HashMap<u64, String>,
    postcodes: HashMap<u64, String>,
}

#[derive(Clone, Copy, PartialEq)]
enum Named {
    Street,
    Unit,
    Area,
    Postcode,
}

fn named(local: &str) -> Option<Named> {
    Some(match local {
        "ThoroughfareName" => Named::Street,
        "AdminUnitName" => Named::Unit,
        "AddressAreaName" => Named::Area,
        "PostalDescriptor" => Named::Postcode,
        _ => return None,
    })
}

/// The first pass over a GML: the names of the features addresses point at.
fn inspire_names(r: impl Read, n: &mut InspireNames) -> Result<()> {
    let mut x = Xml::new(BufReader::with_capacity(1 << 20, r));
    let (mut feature, mut id, mut level, mut name, mut want) = (None, 0u64, 0u8, None::<String>, false);
    while let Some(t) = x.next()? {
        let wanted = std::mem::take(&mut want);
        match t {
            Tok::Open(local, tag, empty) => {
                if let (Some(k), Some(i)) = (named(local), attr(tag, "gml:id")) {
                    (feature, id, level, name) = (Some(k), id_hash(i), 0, None);
                    continue;
                }
                let Some(k) = feature else { continue };
                match local {
                    // ".../AdministrativeHierarchyLevel/6thOrder"
                    "level" => level = attr(tag, "xlink:href").map(|h| href_id(h).trim_end_matches(|c: char| !c.is_ascii_digit()).parse().unwrap_or(0)).unwrap_or(0),
                    "text" if k != Named::Postcode && name.is_none() && !empty => want = true,
                    "postCode" if k == Named::Postcode && name.is_none() && !empty => want = true,
                    _ => {}
                }
            }
            Tok::Text(s) if wanted => name = Some(unescape(s).into_owned()),
            Tok::Text(_) => {}
            Tok::Close(local) => {
                let Some(k) = feature.filter(|&k| named(local) == Some(k)) else { continue };
                if let Some(s) = name.take() {
                    match k {
                        Named::Street => n.streets.insert(id, s),
                        Named::Unit => n.units.insert(id, (level, s)).map(|u| u.1),
                        Named::Area => n.areas.insert(id, s),
                        Named::Postcode => n.postcodes.insert(id, s),
                    };
                }
                feature = None;
            }
        }
    }
    Ok(())
}

/// The second pass: the addresses, each handed to `f` once (`seen`: the ids read in this zip).
fn inspire_addresses(r: impl Read, n: &InspireNames, seen: &mut HashSet<u64>, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    #[derive(Default)]
    struct A {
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
    let mut x = Xml::new(BufReader::with_capacity(1 << 20, r));
    let (mut a, mut inside, mut want, mut zone, mut number, mut valid) = (A::default(), false, Want::Nothing, 0u8, String::new(), 0usize);
    while let Some(t) = x.next()? {
        let wanted = std::mem::replace(&mut want, Want::Nothing);
        match t {
            Tok::Open(local, tag, empty) => {
                // the CRS where it is named (the point, or the whole collection): ETRS89 / UTM 32 or 33, others not read
                if let Some(srs) = attr(tag, "srsName") {
                    zone = if srs.ends_with("25832") { 32 } else if srs.ends_with("25833") { 33 } else { 0 };
                }
                if local == "Address" {
                    if let Some(i) = attr(tag, "gml:id") {
                        (a, inside) = (A { id: id_hash(i), ..A::default() }, true);
                    }
                    continue;
                }
                if !inside || empty && local != "type" && local != "component" {
                    continue;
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
                    "type" if a.in_designator => a.kind = attr(tag, "xlink:href").map(href_id).unwrap_or("").to_string(),
                    "component" => {
                        let Some(target) = attr(tag, "xlink:href").map(href_id) else { continue };
                        let h = id_hash(target);
                        if n.streets.contains_key(&h) {
                            a.street = Some(h);
                        } else if n.units.contains_key(&h) {
                            // the AdV's ids: "AdminUnitName_<key>", the key's first two digits the state's
                            let key = target.rsplit('_').next().unwrap_or("");
                            a.units.push((h, key.get(..2).and_then(state_iso)));
                        } else if n.areas.contains_key(&h) {
                            a.area = Some(h);
                        } else if n.postcodes.contains_key(&h) {
                            a.postcode = Some(h);
                        }
                    }
                    _ => {}
                }
            }
            Tok::Text(s) => match wanted {
                Want::Pos => {
                    let mut it = s.split_whitespace().map(str::parse::<f64>);
                    if let (Some(Ok(east)), Some(Ok(north))) = (it.next(), it.next()) {
                        a.pos = Some((east, north));
                    }
                }
                Want::Designator => a.designator = unescape(s).into_owned(),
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
                let (Some((east, north)), true) = (a.pos, zone == 32 || zone == 33) else { continue };
                if !seen.insert(a.id) {
                    continue;
                }
                let Some(state) = a.units.iter().find_map(|u| u.1) else { continue };
                let municipality = a.units.iter().filter_map(|u| n.units.get(&u.0)).max_by_key(|u| u.0).map(|u| u.1.as_str()).unwrap_or("");
                fn name(m: &HashMap<u64, String>, h: Option<u64>) -> &str {
                    h.and_then(|h| m.get(&h)).map(String::as_str).unwrap_or("")
                }
                a.extension.push_str(&a.second);
                let addr = Addr {
                    state,
                    zone,
                    east,
                    north,
                    street: name(&n.streets, a.street),
                    hnr: &a.hnr,
                    addition: &a.extension,
                    postcode: name(&n.postcodes, a.postcode),
                    municipality,
                    locality: "",
                    district: name(&n.areas, a.area),
                };
                valid += emit(&addr, &mut number, f) as usize;
            }
            Tok::Close(_) => {}
        }
    }
    Ok(valid)
}

/// INSPIRE addresses in the zip's GML files (`members`): the names in all of them first, then the addresses.
fn read_inspire<R: Read + Seek>(z: &mut zip::ZipArchive<R>, members: &[usize], f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let mut names = InspireNames::default();
    for &i in members {
        inspire_names(z.by_index(i)?, &mut names)?;
    }
    let (mut seen, mut valid) = (HashSet::new(), 0);
    for &i in members {
        valid += inspire_addresses(z.by_index(i)?, &names, &mut seen, f)?;
    }
    Ok(valid)
}

/// The namespace that marks a GML as INSPIRE addresses.
const INSPIRE_AD: &[u8] = b"inspire.ec.europa.eu/schemas/ad/";

/// The names of a zip's entries, in their order (one that cannot be read: empty).
fn names<R: Read + Seek>(z: &zip::ZipArchive<R>) -> Vec<String> {
    (0..z.len()).map(|i| z.name_for_index(i).and_then(|n| n.ok()).map(|n| n.into_owned()).unwrap_or_default()).collect()
}

/// The UTM zone a shapefile's `.prj` names (32 where it says none).
fn prj_zone<R: Read + Seek>(z: &mut zip::ZipArchive<R>) -> u8 {
    let Some(i) = names(z).iter().position(|n| n.to_ascii_lowercase().ends_with(".prj")) else { return 32 };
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
fn read_archive<R: Read + Seek>(z: &mut zip::ZipArchive<R>, path: &Path, depth: u8, f: &mut dyn FnMut(&Row)) -> Result<usize> {
    let names: Vec<String> = names(z).into_iter().map(|n| n.to_ascii_lowercase()).collect();
    let has = |ext: &str| names.iter().any(|n| n.ends_with(ext));
    if has(".gml") {
        let gml: Vec<usize> = (0..names.len()).filter(|&i| names[i].ends_with(".gml")).collect();
        let mut head = Vec::new();
        z.by_index(gml[0])?.take(1 << 16).read_to_end(&mut head)?;
        if head.windows(INSPIRE_AD.len()).any(|w| w == INSPIRE_AD) {
            return read_inspire(z, &gml, f);
        }
        return read_gml(z.by_index(gml[0])?, f);
    }
    if has(".shp") && has(".dbf") {
        let zone = prj_zone(z);
        return read_shapefile(z, zone, f);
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
        return read_text(z.by_index(i)?, f);
    }
    if depth == 0 && has(".zip") {
        let i = names.iter().position(|n| n.ends_with(".zip")).unwrap();
        let mut inner = Vec::new();
        z.by_index(i)?.read_to_end(&mut inner)?;
        let mut z2 = zip::ZipArchive::new(Cursor::new(inner)).with_context(|| format!("{}: the zip in it is not one", path.display()))?;
        return read_archive(&mut z2, path, 1, f);
    }
    bail!("{}: no house coordinates in the zip (a text file, a shapefile, GML or INSPIRE addresses)", path.display())
}

/// Every address of a state's house coordinates (the zip at `path`), within `bbox` if given, handed to `f`.
pub fn for_each(path: &Path, bbox: Option<&BBox>, mut f: impl FnMut(&Row)) -> Result<usize> {
    let file = std::fs::File::open(path).with_context(|| format!("open {}", path.display()))?;
    let mut z = zip::ZipArchive::new(file).with_context(|| format!("{} is not a zip file", path.display()))?;
    let mut keep = |r: &Row| {
        if bbox.is_none_or(|b: &BBox| b.contains(&r.pos)) {
            f(r)
        }
    };
    let valid = read_archive(&mut z, path, 0, &mut keep)?;
    if valid < MIN_ADDRESSES {
        bail!("{}: only {valid} addresses with a number and coordinates in Germany; not a state's house coordinates, or cut short", path.display());
    }
    Ok(valid)
}

#[cfg(test)]
mod tests {
    use super::*;
    use kante_core::geo::LatLon;
    use std::io::Write;

    fn rows(text: &str) -> Vec<(String, String, String, String, String, String, String, LatLon)> {
        let mut out = Vec::new();
        read_text(text.as_bytes(), &mut |r: &Row| out.push((r.street.into(), r.number.into(), r.postcode.into(), r.municipality.into(), r.locality.into(), r.district.into(), r.state.into(), r.pos))).unwrap();
        out
    }

    #[test]
    fn reads_the_text_layouts() {
        // the first rows of NRW's, Berlin's, Saxony's and Hesse's files, a zone-first easting, and a row without number
        let nrw = "N;DENW01HK10000a4O;B;05;Nordrhein-Westfalen;9;Arnsberg;11;Bochum;000;Bochum;0000;;04176;Wilhelm-Leithe-Weg;76;a;32;370473.340;5703695.059;2026-10-01";
        let be = ";DEBE00YY2GG000L4;A;11;Berlin;0;;00;;002;Friedrichshain-Kreuzberg;0201;Friedrichshain;10633;Pauline-Staegemann-Straße;6;;33;392931.938;5820647.869;10249;;;;;2026-10-01";
        let zone_first = "N;DENW01HK10000a1o;A;05;Nordrhein-Westfalen;9;Arnsberg;11;Bochum;000;Bochum;0000;;04086;Obertor;50;;32;32370279.838;5705335.366;2026-10-01";
        let no_number = "N;x;A;05;NRW;9;;11;;000;Bochum;0000;;1;Weg;;;32;370473.340;5703695.059";
        let r = rows(&[nrw, be, zone_first, no_number].join("\r\n"));
        assert_eq!(r.len(), 3);
        assert_eq!((r[0].0.as_str(), r[0].1.as_str(), r[0].2.as_str(), r[0].3.as_str(), r[0].6.as_str()), ("Wilhelm-Leithe-Weg", "76a", "", "Bochum", "DE-NW"));
        assert_eq!((r[1].0.as_str(), r[1].2.as_str(), r[1].3.as_str(), r[1].5.as_str(), r[1].6.as_str()), ("Pauline-Staegemann-Straße", "10249", "Berlin", "Friedrichshain", "DE-BE"));
        // EPSG:25833 and 25832 as PROJ gives them (kante_core::proj's tests)
        assert!(r[1].7.dist_m(&LatLon::from_deg(52.525401438, 13.421796143)) < 0.05);
        assert!(r[2].7.dist_m(&LatLon::from_deg(51.484274860, 7.131745305)) < 0.05);

        // a header line; the postal locality where the state gives it
        let sn = "nba;oid;qua;landschl;land;regbezschl;regbez;kreisschl;kreis;gmdschl;gmd;ottschl;ott;strschl;str;hnr;adz;zone;ostwert;nordwert;postplz;postonm;postonmzus;postott\r\n\
                  N;DESNALK0133000dU;A;14;Freistaat Sachsen;5;NUTS 2-Region Chemnitz;11;Kreisfreie Stadt Chemnitz;000;Stadt Chemnitz;0010;Zentrum;01570;Straße der Nationen;112;;33;354330.303;5634651.954;09111;Chemnitz;Sachs;Zentrum";
        let r = rows(sn);
        assert_eq!(r.len(), 1);
        assert_eq!((r[0].2.as_str(), r[0].3.as_str(), r[0].4.as_str(), r[0].6.as_str()), ("09111", "Stadt Chemnitz", "Chemnitz", "DE-SN"));

        // Hesse: commas and quotes
        let he = "nba,oid,qua,landschl,land,regbezschl,regbez,kreissch,kreis,gmdschl,gmd,ottschl,ott,strschl,str,hnr,adz,zone,ostwert,nordwert\r\n\
                  N,DEHE06180000xaUk,A,\"06\",Hessen,\"6\",Kassel,\"11\",Kreisfreie Stadt Kassel,\"000\",Kassel,\"1530\",Kassel,\"00022\",Akazienweg,\"3\",A,\"32\",\"534215.816\",\"5685098.32\"";
        let r = rows(he);
        assert_eq!(r.len(), 1);
        assert_eq!((r[0].0.as_str(), r[0].1.as_str(), r[0].3.as_str(), r[0].6.as_str()), ("Akazienweg", "3A", "Kassel", "DE-HE"));
    }

    #[test]
    fn a_cadastres_own_number_is_no_address_and_a_numbered_addition_stays_apart() {
        // Baden-Württemberg's rows as published: quality C, the cadastre's own number for a building without an address
        // (here the easting's and northing's last four digits), and a number with its sub-number ("13/1")
        let bw = |qua: &str, street: &str, hnr: &str, adz: &str| format!("N;DEBWhk010007p60w;{qua};08;Baden-Württemberg;3;Freiburg;15;Breisgau-Hochschwarzwald;064;Kirchzarten;0000;;22928;{street};{hnr};{adz};32;423975.415;5313003.363;;;;;;2026-10-08");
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
        let numbers: Vec<String> = rows(&text).into_iter().map(|r| format!("{} {}", r.0, r.1)).collect();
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
        assert_eq!(read_gml(gml.as_bytes(), &mut |r: &Row| out.push((r.street.to_string(), r.number.to_string(), r.postcode.to_string(), r.municipality.to_string(), r.state.to_string()))).unwrap(), 2);
        assert_eq!(out[0], ("1. Hafenstraße".to_string(), "1".to_string(), "21079".to_string(), "Hamburg".to_string(), "DE-HH".to_string()));
        assert_eq!(out[1].0, "A & B");
        assert_eq!(out[1].1, "3b");
    }

    /// A zip of the given files, read as a register.
    fn read_zip(files: &[(&str, &str)]) -> (usize, Vec<(String, String, String, String, String, String, LatLon)>) {
        let mut w = zip::ZipWriter::new(Cursor::new(Vec::new()));
        for (name, body) in files {
            w.start_file(*name, zip::write::SimpleFileOptions::default()).unwrap();
            w.write_all(body.as_bytes()).unwrap();
        }
        let mut z = zip::ZipArchive::new(Cursor::new(w.finish().unwrap().into_inner())).unwrap();
        let mut out = Vec::new();
        let n = read_archive(&mut z, Path::new("x.zip"), 0, &mut |r: &Row| out.push((r.street.into(), r.number.into(), r.postcode.into(), r.municipality.into(), r.district.into(), r.state.into(), r.pos))).unwrap();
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
        let mut inner = zip::ZipWriter::new(Cursor::new(Vec::new()));
        let o = zip::write::SimpleFileOptions::default();
        inner.start_file("A.shp", o).unwrap();
        inner.write_all(&shp).unwrap();
        inner.start_file("A.dbf", o).unwrap();
        inner.write_all(&dbf).unwrap();
        inner.start_file("A.prj", o).unwrap();
        inner.write_all(b"PROJCS[\"ETRS_1989_UTM_Zone_32N\"]").unwrap();
        let inner = inner.finish().unwrap().into_inner();
        let mut outer = zip::ZipWriter::new(Cursor::new(Vec::new()));
        outer.start_file("GEBAEUDEADRESSEN_SHP_FHB_2026_08.zip", o).unwrap();
        outer.write_all(&inner).unwrap();
        let outer = outer.finish().unwrap().into_inner();
        let mut z = zip::ZipArchive::new(Cursor::new(outer)).unwrap();
        let mut out = Vec::new();
        let n = read_archive(&mut z, Path::new("hb.zip"), 0, &mut |r: &Row| out.push((r.street.to_string(), r.number.to_string(), r.postcode.to_string(), r.state.to_string(), r.pos))).unwrap();
        assert_eq!(n, 2);
        assert_eq!((out[0].0.as_str(), out[0].1.as_str(), out[0].2.as_str(), out[0].3.as_str()), ("Arster Heerstraße", "37c", "28279", "DE-HB"));
        assert!((out[0].4.lat_deg() - 53.03).abs() < 0.05 && (out[0].4.lon_deg() - 8.85).abs() < 0.05, "{:?}", out[0].4);
    }

    #[test]
    fn a_small_zip_is_not_a_register() {
        let dir = std::env::temp_dir().join(format!("kante-hkde-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("be.zip");
        let mut z = zip::ZipWriter::new(std::fs::File::create(&path).unwrap());
        z.start_file("HKO/info-be.txt", zip::write::SimpleFileOptions::default()).unwrap();
        z.write_all(b"Land: BE\n").unwrap();
        z.start_file("HKO/adressen-be.txt", zip::write::SimpleFileOptions::default()).unwrap();
        z.write_all(";DEBE00YY2GG000L4;A;11;Berlin;0;;00;;002;Friedrichshain-Kreuzberg;0201;Friedrichshain;10633;Pauline-Staegemann-Straße;6;;33;392931.938;5820647.869;10249;;;;;2026-10-01\r\n".as_bytes()).unwrap();
        z.finish().unwrap();
        let mut n = 0;
        assert!(for_each(&path, None, |_| n += 1).is_err());
        assert_eq!(n, 1);
        std::fs::remove_dir_all(&dir).ok();
    }
}
