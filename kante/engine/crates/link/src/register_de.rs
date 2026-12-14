//! The German states' house coordinates ("Hauskoordinaten": one address point per building address), the zip as the
//! state publishes it (or as `scripts/fetch/de.sh` writes it from a state's web service), read in place. Which states
//! publish them openly, how, and what is read where they do not: `docs/dach/data-sources.md`, section 5.
//!
//! Three layouts:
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
//!
//! The city states (Berlin, Hamburg, Bremen's two cities) list their boroughs as municipalities or none: their
//! municipality is the city.

use crate::register::Row;
use crate::register_at::each_line;
use anyhow::{bail, Context, Result};
use kante_core::geo::BBox;
use kante_core::proj::Crs;
use kante_core::swiss::split_csv;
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
        let i = names.iter().position(|n| n.ends_with(".gml")).unwrap();
        return read_gml(z.by_index(i)?, f);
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
    bail!("{}: no house coordinates in the zip (a text file, a shapefile or GML)", path.display())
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
