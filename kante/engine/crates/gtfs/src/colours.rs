//! Line colours from outside a feed: the lists of the region table (`kante_core::region::ColourSource`), for the
//! lines a feed gives no colour of its own. One rule for every feed: a line keeps the colour its feed gives it
//! (`route_color`); else the first list of its feed that has it gives it one; else it has none, and the app shows it
//! as its kind (docs/line-colours.md).
//!
//! The formats, each with its key of a line:
//!
//! - `kante-colours`: Switzerland's list, made by `tools/build-line-colors.mts` (`tools/line-colors.tsv`). Rows are
//!   either packed per operator (`operator<TAB>number=RRGGBB[ TTTTTT][@place;place…][|…]…`) or one line per row
//!   (`operator<TAB>number<TAB>RRGGBB[ TTTTTT][<TAB>place;place…]`): the operator as the feed's `agency_name` writes
//!   it (case aside), the line's number as the app has always written it ([`refs`]), and, for an operator that has
//!   several lines of one number, the places each goes to (its rides' headsigns). Number `*`: the operator's other
//!   lines.
//! - `traewelling`: Träwelling's `line-colors.csv` (github.com/Traewelling/line-colors), keyed by DELFI's agency id
//!   (`delfiAgencyID`) and the line's name (`lineName`).
//! - `gtfs-routes`: another GTFS archive's `routes.txt`, keyed by the agency's name and the line's
//!   `route_short_name` (Wiener Linien's own feed, for the lines of Vienna in the Eastern Region's).
//!
//! A key two rows of one list give different colours is left out: the list does not say which.

use crate::csv::Table;
use crate::import::FeedData;
use crate::{zipio, ColourInput};
use anyhow::{bail, Context, Result};
use kante_core::Mode;
use rustc_hash::FxHashMap;

pub(crate) fn parse_rgb(s: &str) -> Option<[u8; 3]> {
    (s.len() == 6).then(|| u32::from_str_radix(s, 16).ok()).flatten().map(|v| [(v >> 16) as u8, (v >> 8) as u8, v as u8])
}

/// A feed's `route_color` and `route_text_color` as `Line::colors`. None where the feed gives no colour, or
/// only what GTFS takes for one that is not given (white with black text), or a colour nothing can be read on
/// (the text's own). A text colour without a line colour is none either.
pub(crate) fn colors_of(color: &[u8], text: &[u8]) -> [u8; 8] {
    let rgb = |b: &[u8]| std::str::from_utf8(b).ok().and_then(|s| parse_rgb(s.trim().trim_start_matches('#')));
    let Some(c) = rgb(color) else { return [0; 8] };
    let t = rgb(text).filter(|t| *t != c);
    if c == [255; 3] && t.is_none_or(|t| t == [0; 3]) {
        return [0; 8];
    }
    let mut out = [1, c[0], c[1], c[2], 0, 0, 0, 0];
    if let Some(t) = t {
        out[4..].copy_from_slice(&[1, t[0], t[1], t[2]]);
    }
    out
}

/// A line's number as the lists write it: "S 7" → "S7", "007" → "7".
pub(crate) fn ref_of(s: &str) -> String {
    let s: String = s.chars().filter(|c| !c.is_whitespace()).flat_map(char::to_uppercase).collect();
    // (the zeros in front that a digit follows: "0" and "0A" stay, "00A" is "0A")
    let zeros = s.len() - s.trim_start_matches('0').len();
    let cut = if s[zeros..].starts_with(|c: char| c.is_ascii_digit()) { zeros } else { zeros.saturating_sub(1) };
    s[cut..].to_string()
}

/// One line of an operator's in a `kante-colours` list: its colour and where it goes (empty: wherever).
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Alt {
    colors: [u8; 8],
    places: Vec<String>,
}

/// A list, read.
pub(crate) enum List {
    /// operator (lower case) → number (`*` the rest) → its lines
    Kante(FxHashMap<String, FxHashMap<String, Vec<Alt>>>),
    /// `(agency_id or lowercase agency_name, line ref) -> colour`.
    Map { by_id: bool, map: FxHashMap<(String, String), [u8; 8]> },
}

/// The colours of a key; a key with two is none.
fn keep(map: &mut FxHashMap<(String, String), Option<[u8; 8]>>, key: (String, String), c: [u8; 8]) {
    if c != [0; 8] && !key.1.is_empty() {
        map.entry(key).and_modify(|have| if *have != Some(c) { *have = None }).or_insert(Some(c));
    }
}
fn agreed(map: FxHashMap<(String, String), Option<[u8; 8]>>) -> FxHashMap<(String, String), [u8; 8]> {
    map.into_iter().filter_map(|(k, c)| c.map(|c| (k, c))).collect()
}

impl List {
    pub(crate) fn load(input: &ColourInput) -> Result<List> {
        let p = &input.path;
        if input.format == "gtfs-routes" {
            return List::gtfs_routes(p).with_context(|| format!("colours {}", input.id));
        }
        let bytes = std::fs::read(p).with_context(|| format!("colours {}: {}", input.id, p.display()))?;
        match input.format.as_str() {
            "kante-colours" => List::kante(&bytes),
            "traewelling" => List::traewelling(&bytes),
            other => bail!("colours {}: no reader of the format {other:?}", input.id),
        }
        .with_context(|| format!("colours {}", input.id))
    }

    fn kante(bytes: &[u8]) -> Result<List> {
        let mut out: FxHashMap<String, FxHashMap<String, Vec<Alt>>> = FxHashMap::default();
        let push_alt = |alts: &mut Vec<Alt>, colour: &str, places: &str, line_no: usize| -> Result<()> {
            // (as written: white is a colour here, Zürich's white buses', not GTFS's "none")
            let (bg, text) = colour.split_once(' ').map_or((colour, None), |(b, t)| (b, Some(t)));
            let (Some(c), Some(t)) = (parse_rgb(bg), text.map_or(Some(None), |t| parse_rgb(t).map(Some))) else {
                bail!("line {line_no}: no colour {colour:?}");
            };
            let mut colors = [1, c[0], c[1], c[2], 0, 0, 0, 0];
            if let Some(t) = t {
                colors[4..].copy_from_slice(&[1, t[0], t[1], t[2]]);
            }
            alts.push(Alt { colors, places: places.split(';').filter(|s| !s.is_empty()).map(str::to_string).collect() });
            Ok(())
        };
        for (n, line) in std::str::from_utf8(bytes)?.lines().enumerate() {
            if line.trim().is_empty() || line.starts_with('#') {
                continue;
            }
            let f: Vec<&str> = line.split('\t').collect();
            let by_num = out.entry(f[0].trim().to_lowercase()).or_default();
            if f.len() >= 2 && f[1].contains('=') {
                for item in &f[1..] {
                    let Some((num, spec)) = item.split_once('=') else { bail!("line {}: {line:?}", n + 1) };
                    let alts = by_num.entry(num.to_string()).or_default();
                    for alt in spec.split('|') {
                        let (col, pl) = alt.split_once('@').unwrap_or((alt, ""));
                        push_alt(alts, col, pl, n + 1)?;
                    }
                }
            } else if let (Some(&num), Some(&col)) = (f.get(1), f.get(2)) {
                push_alt(by_num.entry(num.to_string()).or_default(), col, f.get(3).copied().unwrap_or(""), n + 1)?;
            } else {
                bail!("line {}: {line:?}", n + 1);
            }
        }
        Ok(List::Kante(out))
    }

    fn traewelling(bytes: &[u8]) -> Result<List> {
        let mut t = Table::new("line-colors.csv", bytes, b',')?;
        let (c_agency, c_line, c_bg, c_fg) = (t.col("delfiAgencyID")?, t.col("lineName")?, t.col("backgroundColor")?, t.col("textColor")?);
        let mut map = FxHashMap::default();
        while t.next() {
            let agency = t.text(c_agency).trim().to_string();
            if !agency.is_empty() {
                keep(&mut map, (agency, ref_of(&t.text(c_line))), colors_of(t.get(c_bg), t.get(c_fg)));
            }
        }
        Ok(List::Map { by_id: true, map: agreed(map) })
    }

    fn gtfs_routes(path: &std::path::Path) -> Result<List> {
        let mut ar = zipio::open(path)?;
        let (agency, routes) = (zipio::read(&mut ar, "agency.txt")?, zipio::read(&mut ar, "routes.txt")?);
        let mut t = Table::new("agency.txt", &agency, b',')?;
        let (c_id, c_name) = (t.opt("agency_id"), t.col("agency_name")?);
        let mut names = FxHashMap::default();
        while t.next() {
            names.insert(t.text_opt(c_id), t.text(c_name).trim().to_lowercase());
        }
        let mut t = Table::new("routes.txt", &routes, b',')?;
        let (c_agency, c_short, c_color, c_text) = (t.opt("agency_id"), t.col("route_short_name")?, t.opt("route_color"), t.opt("route_text_color"));
        let mut map = FxHashMap::default();
        while t.next() {
            // (a feed of one agency may leave the route's agency out)
            let name = names.get(&t.text_opt(c_agency)).or_else(|| (names.len() == 1).then(|| names.values().next()).flatten());
            if let Some(name) = name {
                keep(&mut map, (name.clone(), ref_of(&t.text(c_short))), colors_of(t.get_opt(c_color), t.get_opt(c_text)));
            }
        }
        Ok(List::Map { by_id: false, map: agreed(map) })
    }
}

/// The kind of vehicle the app draws a line as (src/vehicle-kind.ts, `kindOfMode`).
#[derive(Clone, Copy, PartialEq, Eq)]
enum Kind { Train, Tram, Bus, Boat, Cable }

fn kind_of_mode(mode: Mode) -> Kind {
    match mode {
        Mode::Rail | Mode::RackRail => Kind::Train,
        Mode::Tram | Mode::Metro => Kind::Tram,
        Mode::Boat => Kind::Boat,
        Mode::Funicular | Mode::Cableway | Mode::Lift => Kind::Cable,
        _ => Kind::Bus,
    }
}

/// The kind a category stands for (src/line-colors.ts, `categoryMode`).
fn kind_of_category(c: &str) -> Kind {
    const TRAIN: &[&str] = &["IC", "ICE", "ICN", "IR", "IRE", "EC", "ECE", "ECM", "EN", "EXT", "NJ", "RE", "R", "RB", "RS", "REX", "CJX", "MEX", "S", "SN", "PE", "TGV", "RJ", "RJX", "GEX", "BEX", "VAE", "TER", "FLX", "WB", "D"];
    match c {
        _ if TRAIN.contains(&c) => Kind::Train,
        "T" | "TRAM" | "STR" | "M" | "U" => Kind::Tram,
        "BAT" | "FAE" | "BAV" | "FÄHRE" | "FAEHRE" | "SCH" => Kind::Boat,
        "FUN" | "PB" | "GB" | "SL" | "LB" | "ASC" => Kind::Cable,
        _ => Kind::Bus,
    }
}

/// The numbers a `kante-colours` list may have a line under, the first it has counting: its category with its
/// number ("S7"), then its number ("7"); none for a long-distance train and for one without a number, which take
/// their operator's colour. As the app had it (src/shown-line.ts `lineParts`, src/app/journey-steps.ts
/// `lineColor`), so that a line keeps the colour it was shown in.
pub(crate) fn refs(name: &str, category: &str, mode: Mode) -> Vec<String> {
    // (a cableway's, a funicular's or a lift's course number is no name: the engine does not give it, as
    // kante-server's `line_badge` says)
    let internal = matches!(mode, Mode::Funicular | Mode::Cableway | Mode::Lift) && name.len() >= 3 && name.chars().all(|c| c.is_ascii_digit());
    let name = if internal { "" } else { name };
    let (kind, up) = (kind_of_mode(mode), category.to_uppercase());
    let (cat, num): (String, String) = if kind_of_category(&up) != kind {
        let plain = match kind {
            Kind::Train => "R",
            Kind::Tram => "T",
            Kind::Bus => "B",
            Kind::Boat => "BAT",
            Kind::Cable => "FUN",
        };
        (plain.into(), name.into())
    } else if matches!(mode, Mode::Bus | Mode::Tram) {
        (up, name.into())
    } else if !up.is_empty() && name.to_uppercase().starts_with(&up) {
        let rest: String = name.chars().skip(up.chars().count()).collect();
        (up, rest.trim().to_string())
    } else {
        (up, name.into())
    };
    const LONG: &[&str] = &["IC", "ICE", "ICN", "EC", "ECE", "ECM", "IR", "RJ", "RJX", "TGV", "NJ", "EN", "PE", "GEX", "BEX", "VAE", "EXT", "FLX", "WB", "D"];
    if (kind_of_category(&cat) == Kind::Train && LONG.contains(&cat.as_str())) || !num.chars().any(|c| c.is_ascii_alphanumeric()) {
        return Vec::new();
    }
    vec![ref_of(&format!("{cat}{num}")), ref_of(&num)]
}

/// What a `kante-colours` list says of a line of an operator it has.
enum Pick<'a> { Colour([u8; 8]), ByPlace(&'a [Alt], [u8; 8]), None }

fn pick<'a>(of: &'a FxHashMap<String, Vec<Alt>>, name: &str, category: &str, mode: Mode) -> Pick<'a> {
    let fallback = of.get("*").and_then(|v| v.first()).map(|a| a.colors);
    match refs(name, category, mode).iter().find_map(|r| of.get(r)) {
        Some(alts) if alts.iter().any(|a| !a.places.is_empty()) => Pick::ByPlace(alts, fallback.unwrap_or_default()),
        Some(alts) => alts.first().map_or(Pick::None, |a| Pick::Colour(a.colors)),
        None => fallback.map_or(Pick::None, Pick::Colour),
    }
}

/// The line of the number a ride to `headsign` is of: the one that goes where it goes (a train that divides goes to
/// both its ends); zeros for none.
fn by_place(alts: &[Alt], headsign: &str) -> [u8; 8] {
    let ends: Vec<&str> = headsign.split(" | ").collect();
    alts.iter().find(|a| a.places.iter().any(|p| ends.contains(&p.as_str()))).map(|a| a.colors).unwrap_or_default()
}

/// What the lists did for a feed's lines.
#[derive(Default, Debug)]
pub(crate) struct Counts {
    /// Lines a list gave a colour, by the list's id.
    pub listed: Vec<(String, u64)>,
    /// Lines whose rides a `kante-colours` list gives different colours by where they go: given their operator's.
    pub split: u64,
    /// Rides of a line given a colour that go where its list names no line (the operator's colour, or none, before).
    pub unlisted_rides: u64,
}

/// The colour each line of `data` gets from the lists, in their order (zeros: none); a line its feed colours is
/// passed over.
pub(crate) fn line_colours(data: &FeedData, lists: &[(String, List)]) -> (Vec<[u8; 8]>, Counts) {
    let mut out = vec![[0u8; 8]; data.lines.len()];
    let mut counts = Counts { listed: lists.iter().map(|(id, _)| (id.clone(), 0)).collect(), ..Counts::default() };
    // lines whose colour is by where their rides go: (list, number) to settle from the trips
    let mut places: FxHashMap<usize, (usize, &[Alt], [u8; 8])> = FxHashMap::default();
    for (i, l) in data.lines.iter().enumerate().filter(|(_, l)| l.colors == [0; 8]) {
        let agency = &data.agencies[l.agency as usize];
        for (k, (_, list)) in lists.iter().enumerate() {
            let c = match list {
                List::Map { by_id, map } => {
                    let ag = if *by_id { agency.gtfs_id.clone() } else { agency.name.trim().to_lowercase() };
                    map.get(&(ag, ref_of(&l.name))).copied()
                }
                List::Kante(m) => match m.get(&agency.name.trim().to_lowercase()).map(|of| pick(of, &l.name, &l.category, l.mode)) {
                    Some(Pick::Colour(c)) => Some(c),
                    Some(Pick::ByPlace(alts, fallback)) => {
                        places.insert(i, (k, alts, fallback));
                        break;
                    }
                    _ => None,
                },
            };
            if let Some(c) = c {
                out[i] = c;
                counts.listed[k].1 += 1;
                break;
            }
        }
    }
    if places.is_empty() {
        return (out, counts);
    }
    // each ride of such a line: the line of the number it is of
    let mut rides: FxHashMap<usize, Vec<([u8; 8], u64)>> = FxHashMap::default();
    for t in &data.trip_rows {
        let Some((_, alts, _)) = places.get(&(t.route as usize)) else { continue };
        let c = by_place(alts, &t.headsign.text(&data.trips_buf));
        let seen = rides.entry(t.route as usize).or_default();
        match seen.iter_mut().find(|(have, _)| *have == c) {
            Some((_, n)) => *n += 1,
            None => seen.push((c, 1)),
        }
    }
    for (i, (k, _, fallback)) in places {
        let seen = rides.remove(&i).unwrap_or_default();
        let coloured: Vec<[u8; 8]> = seen.iter().filter(|(c, _)| *c != [0; 8]).map(|(c, _)| *c).collect();
        let c = match coloured.as_slice() {
            [one] => {
                counts.unlisted_rides += seen.iter().filter(|(c, _)| *c == [0; 8]).map(|(_, n)| n).sum::<u64>();
                *one
            }
            [] => fallback,
            _ => {
                counts.split += 1;
                fallback
            }
        };
        if c != [0; 8] {
            out[i] = c;
            counts.listed[k].1 += 1;
        }
    }
    (out, counts)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn numbers_as_the_app_wrote_them() {
        for (a, b) in [(" s 7", "S7"), ("007", "7"), ("0", "0"), ("0A", "0A"), ("00A", "0A"), ("000", "0")] {
            assert_eq!(ref_of(a), b);
        }
        // a train: its category and number, then its number; a long-distance one or one without a number: none
        assert_eq!(refs("S7", "S", Mode::Rail), ["S7", "7"]);
        assert!(refs("IC 8", "IC", Mode::Rail).is_empty());
        assert!(refs("IR56", "IR", Mode::Rail).is_empty());
        assert!(refs("RE", "RE", Mode::Rail).is_empty());
        // a bus or a tram keeps its whole name
        assert_eq!(refs("M5", "T", Mode::Tram), ["TM5", "M5"]);
        assert_eq!(refs("31", "B", Mode::Bus), ["B31", "31"]);
        // a category of another kind than the line's: the plain one of its kind ("FEX", a train)
        assert_eq!(refs("FEX", "FEX", Mode::Rail), ["RFEX", "FEX"]);
        assert_eq!(refs("M41", "M", Mode::Bus), ["BM41", "M41"]);
        // a cableway's course number is no number
        assert!(refs("2350", "PB", Mode::Cableway).is_empty());
        assert_eq!(refs("12", "PB", Mode::Cableway), ["PB12", "12"]);
    }

    #[test]
    fn lists_are_read() {
        let List::Kante(m) = List::kante(b"BLS AG (bls)\tS6\t0066B3\tLuzern;Langnau i.E.\nBLS AG (bls)\tS6\tE64C50\tBern\nafa bus ag\tM45\tFFFAD3 470934\n").unwrap() else {
            panic!()
        };
        let List::Kante(packed) = List::kante(b"BLS AG (bls)\tS6=0066B3@Luzern;Langnau i.E.|E64C50@Bern\nafa bus ag\tM45=FFFAD3 470934\n").unwrap() else {
            panic!()
        };
        assert_eq!(packed, m);
        assert_eq!(m["bls ag (bls)"]["S6"].len(), 2);
        assert_eq!(m["afa bus ag"]["M45"][0].colors, [1, 0xFF, 0xFA, 0xD3, 1, 0x47, 0x09, 0x34]);
        assert!(List::kante(b"x\t1\tnot a colour\n").is_err());
        assert!(List::kante(b"x\t1\tFFFFFF 12\n").is_err());
        let List::Kante(m) = List::kante(b"vbz\t31\tFFFFFF\n").unwrap() else { panic!() };
        assert_eq!(m["vbz"]["31"][0].colors, [1, 255, 255, 255, 0, 0, 0, 0]);
        let csv = b"shortOperatorName,lineName,hafasOperatorCode,hafasLineId,backgroundColor,textColor,borderColor,shape,wikidataQid,delfiAgencyID,delfiAgencyName\n\
            a,RE8,a,,#ffd700,#ffffff,,r,,11961,A\n\
            a,S 1,a,,#00ff00,,,r,,1,B\n\
            a,S1,a,,#ff0000,,,r,,1,B\n\
            a,U2,a,,#123456,,,r,,,C\n";
        let List::Map { by_id: true, map: m } = List::traewelling(csv).unwrap() else { panic!() };
        // two colours for one key, and a row without an agency: none
        assert_eq!(m.len(), 1);
        assert_eq!(m[&("11961".into(), "RE8".into())], [1, 0xFF, 0xD7, 0, 1, 255, 255, 255]);
    }

    #[test]
    fn colours() {
        assert_eq!(colors_of(b"73D700", b"FFFFFF"), [1, 0x73, 0xD7, 0x00, 1, 255, 255, 255]);
        assert_eq!(colors_of(b"#73d700", b""), [1, 0x73, 0xD7, 0x00, 0, 0, 0, 0]);
        // what GTFS takes for no colour, a text colour alone, and what is no colour
        assert_eq!(colors_of(b"FFFFFF", b"000000"), [0; 8]);
        assert_eq!(colors_of(b"FFFFFF", b""), [0; 8]);
        assert_eq!(colors_of(b"", b"FFFFFF"), [0; 8]);
        assert_eq!(colors_of(b"red", b"12345"), [0; 8]);
        // a white line with blue text is a colour; text of the line's own colour is none
        assert_eq!(colors_of(b"FFFFFF", b"0000FF"), [1, 255, 255, 255, 1, 0, 0, 255]);
        assert_eq!(colors_of(b"000000", b"000000"), [1, 0, 0, 0, 0, 0, 0, 0]);
    }

    /// Switzerland's list, which the app had as its own table: lines known by a colour, lines only the operators'
    /// plans have, lines an operator runs under one number, lines without one. (The hue is tested: the list is made
    /// again now and then, and a mapper may have picked another shade.)
    #[test]
    fn the_swiss_list() {
        let raw = std::fs::read(concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../tools/line-colors.tsv")).unwrap();
        let List::Kante(m) = List::kante(&raw).unwrap() else { panic!() };
        let swiss = |op: &str, name: &str, cat: &str, mode: Mode, to: &str| {
            let c = match m.get(&op.trim().to_lowercase()).map_or(Pick::None, |of| pick(of, name, cat, mode)) {
                Pick::Colour(c) => c,
                Pick::ByPlace(alts, fb) => Some(by_place(alts, to)).filter(|c| *c != [0; 8]).unwrap_or(fb),
                Pick::None => [0; 8],
            };
            if c[0] == 0 { String::new() } else { format!("{:02X}{:02X}{:02X}", c[1], c[2], c[3]) }
        };
        let hue = |hex: String| {
            let v: Vec<u8> = (0..3).map(|i| u8::from_str_radix(&hex[2 * i..2 * i + 2], 16).unwrap()).collect();
            let (r, g, b) = (v[0], v[1], v[2]);
            let (hi, lo) = (r.max(g).max(b), r.min(g).min(b));
            if hi - lo < 30 { if hi < 90 { "black" } else if lo > 200 { "white" } else { "grey" } }
            else if r > 200 && g > 150 && b < 110 { "yellow" }
            else if r > 180 && g < 90 && b < 90 { "red" }
            else if b > 150 && r < 80 { "blue" }
            else if r > 180 && b > 100 && g < 150 { "pink" }
            else { "other" }
        };
        const BERN: &str = "Städtische Verkehrsbetriebe Bern";
        const ZURICH: &str = "Verkehrsbetriebe Zürich INFO+";
        const SBB: &str = "Schweizerische Bundesbahnen SBB";
        let tram = |op: &str, n: &str| swiss(op, n, "T", Mode::Tram, "");
        let bus = |op: &str, n: &str| swiss(op, n, "B", Mode::Bus, "");
        assert_eq!([hue(tram(BERN, "9")), hue(tram(BERN, "6")), hue(tram(BERN, "7")), hue(tram(BERN, "8"))], ["yellow", "blue", "red", "pink"]);
        assert_eq!([hue(tram(ZURICH, "10")), hue(tram(ZURICH, "7"))], ["pink", "black"]);
        assert_ne!(tram(BERN, "9"), tram(ZURICH, "9"));
        assert_eq!(tram("  städtische verkehrsbetriebe BERN ", "09"), tram(BERN, "9"));
        assert_ne!(swiss("BLS AG (bls)", "S1", "S", Mode::Rail, ""), "");
        assert_eq!(hue(bus("PostAuto AG", "99999")), "yellow", "a PostAuto line the list does not name is yellow like the others");
        // lines only the operators' own plans have
        assert!(bus(BERN, "19") == bus(BERN, "20") && !bus(BERN, "19").is_empty());
        assert_eq!([hue(bus("Verkehrsbetriebe Luzern AG", "1")), hue(bus("Autolinee FART", "3"))], ["red", "yellow"]);
        assert!(!bus("STI Bus AG", "1").is_empty() && !bus("Bus und Service AG (Chur)", "3").is_empty());
        // the S3 of Zürich, of Basel and of Luzern; both ways of a line are the line; a train that divides is known by
        // either end; a ride that goes where none of them does has its operator's colour (SBB has none)
        let s3 = |to: &str| swiss(SBB, "S3", "S", Mode::Rail, to);
        assert!(s3("Wetzikon ZH") != s3("Laufen") && s3("Laufen") != s3("Brunnen") && s3("Brunnen") != s3("Wetzikon ZH"));
        assert!(s3("Wetzikon ZH") == s3("Bülach") && s3("Laufen") == s3("Olten") && s3("Nowhere | Laufen") == s3("Laufen"));
        assert_eq!((s3(""), s3("Nowhere")), (String::new(), String::new()));
        // lines without one: an unknown operator's, a known operator's unknown line, a long-distance train
        assert_eq!((bus("Nobody AG", "1"), tram(BERN, "999")), (String::new(), String::new()));
        assert_eq!(swiss(SBB, "IC 8", "IC", Mode::Rail, "Brig"), "");
    }
}
