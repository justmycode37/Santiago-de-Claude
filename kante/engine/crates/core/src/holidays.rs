//! Public and school holidays by administrative area (`holidays.bin`, [`HOLIDAYS_SCHEMA`]).

use crate::time::{self, Date};
use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use std::path::Path;

pub const HOLIDAYS_SCHEMA: &str = "holidays-v1";

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub enum Kind { #[default] None, Part, All }

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Span { pub from: Date, pub to: Date, pub kind: Kind }

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Area { pub code: String, pub country: String, pub name: String, pub public: Vec<Span>, pub school: Vec<Span> }

impl Area {
    pub fn public_on(&self, d: Date) -> Kind { kind_on(&self.public, d) }
    pub fn school_on(&self, d: Date) -> Kind { kind_on(&self.school, d) }
}

fn kind_on(spans: &[Span], d: Date) -> Kind {
    spans.get(spans.partition_point(|s| s.to < d)).filter(|s| s.from <= d).map_or(Kind::None, |s| s.kind)
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Grid { pub west: f64, pub south: f64, pub step: f64, pub cols: u32, pub rows: u32, pub cells: Vec<u16> }

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Holidays { pub areas: Vec<Area>, pub sets: Vec<Vec<u16>>, pub grid: Grid, pub first: Date, pub last: Date, pub source: String }

impl Holidays {
    pub fn areas_at(&self, lat: f64, lon: f64) -> &[u16] {
        let g = &self.grid;
        let (c, r) = ((lon - g.west) / g.step, (lat - g.south) / g.step);
        if !(c >= 0.0 && r >= 0.0 && (c as u32) < g.cols && (r as u32) < g.rows) { return &[]; }
        self.sets.get(g.cells[r as usize * g.cols as usize + c as usize] as usize).map_or(&[], Vec::as_slice)
    }
    pub fn public_at(&self, lat: f64, lon: f64, d: Date) -> Kind {
        combine(self.areas_at(lat, lon).iter().map(|&a| self.areas[a as usize].public_on(d)))
    }
    pub fn school_at(&self, lat: f64, lon: f64, d: Date) -> Kind {
        combine(self.areas_at(lat, lon).iter().map(|&a| self.areas[a as usize].school_on(d)))
    }
}

pub fn combine(kinds: impl IntoIterator<Item = Kind>) -> Kind {
    let (mut any, mut all, mut n) = (false, true, 0);
    for k in kinds { n += 1; any |= k != Kind::None; all &= k == Kind::All; }
    match (n, any, all) { (0, _, _) => Kind::None, (_, _, true) => Kind::All, (_, true, _) => Kind::Part, _ => Kind::None }
}

// ------------------------------------------------------------------ OpenHolidays

#[derive(Clone, Debug, Default)]
pub struct Calendar {
    pub country: String,
    pub states: Vec<(String, String, String)>,
    pub groups: Vec<String>,
    pub days: Vec<CalendarDay>,
    pub skipped: Vec<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct CalendarDay {
    pub from: Date, pub to: Date, pub school: bool,
    pub subdivisions: Vec<String>, pub groups: Vec<String>, pub half_day: bool, pub name: String,
}

fn day(s: &str) -> Option<Date> {
    let b = s.as_bytes();
    (b.len() == 10 && b[4] == b'-' && b[7] == b'-'
        && [0..4, 5..7, 8..10].into_iter().all(|r| b[r].iter().all(u8::is_ascii_digit)))
        .then(|| time::parse_date(s)).flatten()
}

/// Read a `;`-separated table with header into `(col, val)` pairs (shared with `fares.rs`).
pub(crate) fn read_table(path: &Path) -> Result<Vec<Vec<(String, String)>>> {
    let text = std::fs::read_to_string(path).with_context(|| format!("read {}", path.display()))?;
    let mut lines = text.trim_start_matches('\u{feff}').lines().filter(|l| !l.trim().is_empty());
    let Some(head) = lines.next() else { return Ok(Vec::new()) };
    let (mut names, mut cols) = (Vec::new(), Vec::new());
    crate::swiss::split_csv(head, b';', &mut names);
    Ok(lines.map(|l| {
        crate::swiss::split_csv(l, b';', &mut cols);
        names.iter().cloned().zip(cols.drain(..)).collect()
    }).collect())
}

pub(crate) fn field<'a>(row: &'a [(String, String)], name: &str) -> &'a str {
    row.iter().find(|(k, _)| k == name).map_or("", |(_, v)| v.trim())
}

fn list(s: &str) -> Vec<String> { s.split(',').map(str::trim).filter(|s| !s.is_empty()).map(str::to_string).collect() }

fn first_name(s: &str) -> String {
    let first = s.split(',').next().unwrap_or("").trim();
    let name = first.split_once(' ').map_or(first, |(lang, rest)| if lang.len() == 2 && lang.chars().all(|c| c.is_ascii_uppercase()) { rest } else { first });
    name.replace("%2C", ",")
}

pub fn read_calendar(dir: &Path, cc: &str) -> Result<Calendar> {
    let base = dir.join(cc);
    if !base.join("holidays").is_dir() { bail!("no calendar of {cc:?} in {}", dir.display()); }
    let mut cal = Calendar { country: cc.to_string(), ..Default::default() };
    if base.join("subdivisions.csv").exists() {
        for row in read_table(&base.join("subdivisions.csv"))? {
            let (short, iso) = (field(&row, "ShortName"), field(&row, "IsoCode"));
            if !iso.is_empty() && !short.is_empty() {
                cal.states.push((short.to_string(), iso.to_string(), first_name(field(&row, "Name"))));
            }
        }
    }
    if base.join("groups.csv").exists() {
        cal.groups = read_table(&base.join("groups.csv"))?.iter().map(|r| field(r, "ShortName").to_string()).filter(|s| !s.is_empty()).collect();
    }
    let mut files: Vec<_> = std::fs::read_dir(base.join("holidays"))?.filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.starts_with("holidays.") && n.ends_with(".csv"))).collect();
    files.sort();
    for f in files {
        let name = f.file_name().and_then(|n| n.to_str()).unwrap_or("");
        for row in read_table(&f)? {
            let school = match field(&row, "Type") { "Public" => false, "School" => true, _ => continue };
            let (start, end) = (field(&row, "StartDate"), field(&row, "EndDate"));
            let (Some(from), Some(to)) = (day(start), day(if end.is_empty() { start } else { end })) else {
                cal.skipped.push(format!("{cc}/{name}: {} from {start:?} to {end:?}: not a day", field(&row, "Id")));
                continue;
            };
            if to < from {
                cal.skipped.push(format!("{cc}/{name}: {} from {start} to {end}: ends before it starts", field(&row, "Id")));
                continue;
            }
            cal.days.push(CalendarDay {
                from, to, school, subdivisions: list(field(&row, "Subdivisions")), groups: list(field(&row, "Groups")),
                half_day: list(field(&row, "Tags")).iter().any(|t| t == "HalfDay"), name: first_name(field(&row, "Name")),
            });
        }
    }
    if cal.days.is_empty() { bail!("no holidays of {cc:?} in {}", base.display()); }
    Ok(cal)
}

pub fn areas_of(cal: &Calendar, first: Date, last: Date) -> Vec<Area> {
    let whole_country = cal.states.is_empty();
    let states = if whole_country { let cc = cal.country.to_uppercase(); vec![(cc.clone(), cc.clone(), cc)] } else { cal.states.clone() };
    let n = (last - first + 1).max(0) as usize;
    states.into_iter().map(|(short, iso, name)| {
        let groups: Vec<&String> = cal.groups.iter().filter(|g| g.strip_prefix(short.as_str()).is_some_and(|r| r.starts_with('-'))).collect();
        let (mut public, mut school, mut school_whole, mut school_groups) = (vec![Kind::None; n], vec![Kind::None; n], vec![false; n], vec![Vec::new(); n]);
        for d in &cal.days {
            let whole = whole_country || d.subdivisions.is_empty() || d.subdivisions.contains(&short);
            let part = !whole && d.subdivisions.iter().any(|s| s.strip_prefix(short.as_str()).is_some_and(|r| r.starts_with('-')));
            if (!whole && !part) || d.to < first || d.from > last { continue; }
            for i in (d.from.max(first) - first) as usize..=(d.to.min(last) - first) as usize {
                if !d.school { public[i] = public[i].max(if whole && !d.half_day { Kind::All } else { Kind::Part }); }
                else if !whole { school[i] = school[i].max(Kind::Part); }
                else if d.groups.is_empty() { school_whole[i] = true; }
                else { school_groups[i].extend(d.groups.iter().map(String::as_str)); }
            }
        }
        for i in 0..n {
            if school_whole[i] || (!groups.is_empty() && groups.iter().all(|g| school_groups[i].contains(&g.as_str()))) { school[i] = Kind::All; }
            else if !school_groups[i].is_empty() { school[i] = school[i].max(Kind::Part); }
        }
        Area { code: iso, country: cal.country.clone(), name, public: spans(&public, first), school: spans(&school, first) }
    }).collect()
}

fn spans(days: &[Kind], first: Date) -> Vec<Span> {
    let mut out: Vec<Span> = Vec::new();
    for (i, &k) in days.iter().enumerate() {
        if k == Kind::None { continue; }
        let d = first + i as Date;
        match out.last_mut() { Some(s) if s.to + 1 == d && s.kind == k => s.to = d, _ => out.push(Span { from: d, to: d, kind: k }) }
    }
    out
}

/// Rasterise up to 64 areas (`(area_idx, rings_lon_lat)`, even-odd holes) onto a grid at `samples × samples` per cell.
#[allow(clippy::type_complexity)]
pub fn rasterize(bounds: [f64; 4], step: f64, samples: u32, shapes: &[(u16, Vec<Vec<(f64, f64)>>)]) -> (Grid, Vec<Vec<u16>>) {
    let [west, south, east, north] = bounds;
    let (cols, rows, k) = (((east - west) / step).ceil().max(1.0) as u32, ((north - south) / step).ceil().max(1.0) as u32, samples.max(1));
    let (sx, sy, sub) = ((cols * k) as usize, (rows * k) as usize, step / k as f64);
    let mut masks = vec![0u64; cols as usize * rows as usize];
    for (area, rings) in shapes {
        assert!(*area < 64, "at most 64 areas");
        let (bit, mut crossings) = (1u64 << area, vec![Vec::new(); sy]);
        for ring in rings {
            for (i, &(x0, y0)) in ring.iter().enumerate() {
                let (x1, y1) = ring[(i + 1) % ring.len()];
                if y0 == y1 { continue; }
                let (lo, hi) = (y0.min(y1), y0.max(y1));
                let mut j = (((lo - south) / sub) - 0.5).ceil().max(0.0) as usize;
                while j < sy {
                    let y = south + (j as f64 + 0.5) * sub;
                    if y >= hi { break; }
                    if y >= lo { crossings[j].push(x0 + (y - y0) * (x1 - x0) / (y1 - y0)); }
                    j += 1;
                }
            }
        }
        for (j, xs) in crossings.iter_mut().enumerate() {
            if xs.is_empty() { continue; }
            xs.sort_by(f64::total_cmp);
            let row = j / k as usize;
            for &[x0, x1] in xs.as_chunks::<2>().0 {
                let a = (((x0 - west) / sub) - 0.5).ceil().max(0.0) as usize;
                let b = ((((x1 - west) / sub) - 0.5).ceil().max(0.0) as usize).min(sx);
                for i in a..b { masks[row * cols as usize + i / k as usize] |= bit; }
            }
        }
    }
    let (mut sets, mut index) = (vec![Vec::new()], rustc_hash::FxHashMap::default());
    index.insert(0u64, 0u16);
    let cells = masks.iter().map(|&m| *index.entry(m).or_insert_with(|| {
        sets.push((0..64u16).filter(|b| m & (1 << b) != 0).collect());
        (sets.len() - 1) as u16
    })).collect();
    (Grid { west, south, step, cols, rows, cells }, sets)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn d(s: &str) -> Date { time::parse_date(s).unwrap() }
    fn cal(tag: &str, cc: &str, files: &[(&str, &str)]) -> Calendar {
        let dir = std::env::temp_dir().join(format!("kante-holidays-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        for (name, text) in files {
            let p = dir.join(cc).join(name);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(p, text).unwrap();
        }
        let c = read_calendar(&dir, cc).unwrap();
        let _ = std::fs::remove_dir_all(&dir);
        c
    }

    #[test]
    fn calendars_states_groups_and_skips() {
        let c = cal("de", "de", &[
            ("subdivisions.csv", "\u{feff}Country;Code;IsoCode;ShortName;Category;Name;OfficialLanguages;Parent;Groups\nDE;DE-BY;DE-BY;BY;DE Bundesland;DE Bayern,EN Bavaria;DE;;\nDE;DE-SN;DE-SN;SN;DE Bundesland;DE Sachsen,EN Saxony;DE;;\nDE;DE-BY-AU;;BY-AU;DE Gemeinde;DE Augsburg;DE;;\n"),
            ("holidays/holidays.public.csv", "Id;Country;StartDate;EndDate;Type;RegionalScope;Tags;Name;Subdivisions\n1;DE;2026-10-03;;Public;National;;DE Tag der Deutschen Einheit;\n2;DE;2026-10-31;;Public;Regional;;DE Reformationstag;SN\n3;DE;2026-08-08;;Public;Local;;\"DE Friedensfest,EN Peace\";BY-AU\n4;DE;2026-01-02;;Optional;Regional;;DE Brückentag;BY\n"),
            ("holidays/holidays.school.by.csv", "Id;Country;StartDate;EndDate;Type;RegionalScope;Name;Subdivisions\n5;DE;2026-08-03;2026-09-14;School;Regional;DE Sommerferien;BY\n"),
        ]);
        assert_eq!(c.states.len(), 2);
        let a = areas_of(&c, d("2026-01-01"), d("2026-12-31"));
        let (by, sn) = (a.iter().find(|x| x.code == "DE-BY").unwrap(), a.iter().find(|x| x.code == "DE-SN").unwrap());
        assert_eq!((by.name.as_str(), by.country.as_str()), ("Bayern", "de"));
        assert_eq!((by.public_on(d("2026-10-03")), sn.public_on(d("2026-10-03")), by.public_on(d("2026-10-31")), sn.public_on(d("2026-10-31"))), (Kind::All, Kind::All, Kind::None, Kind::All));
        assert_eq!((by.public_on(d("2026-08-08")), by.public_on(d("2026-01-02")), sn.school_on(d("2026-08-10"))), (Kind::Part, Kind::None, Kind::None));
        assert_eq!((by.school_on(d("2026-08-03")), by.school_on(d("2026-09-14")), by.school_on(d("2026-09-15"))), (Kind::All, Kind::All, Kind::None));
        assert_eq!(by.school, [Span { from: d("2026-08-03"), to: d("2026-09-14"), kind: Kind::All }]);

        let ch = cal("ch", "ch", &[
            ("subdivisions.csv", "Country;Code;IsoCode;ShortName;Category;Name;OfficialLanguages;Parent\nCH;CH-ZH;CH-ZH;ZH;DE Kanton;DE Zürich;DE;\nCH;CH-SO;CH-SO;SO;DE Kanton;DE Solothurn;DE;\n"),
            ("groups.csv", "Country;Code;ShortName;Category;Name;OfficialLanguages\nCH;CH-ZH-VS;ZH-VS;x;y;DE\nCH;CH-ZH-MS;ZH-MS;x;y;DE\nCH;CH-ZH-BS;ZH-BS;x;y;DE\n"),
            ("holidays/holidays.public.csv", "Id;Country;StartDate;EndDate;Type;RegionalScope;Tags;Name;Subdivisions\n1;CH;2026-05-01;;Public;Local;HalfDay;DE Tag der Arbeit;SO-BB,SO-DE\n2;CH;2026-05-01;;Public;Regional;;DE Tag der Arbeit;ZH\n"),
            ("holidays/holidays.school.zh.csv", "Id;Country;StartDate;EndDate;Type;RegionalScope;Name;Subdivisions;Groups;Tags\n1;CH;2026-04-03;2026-04-06;School;Regional;DE Ostern;ZH;ZH-VS;\n2;CH;2026-04-03;2026-04-06;School;Regional;DE Ostern;ZH;ZH-BS,ZH-MS;\n3;CH;2026-07-13;2026-08-15;School;Regional;DE Sommerferien;ZH;ZH-VS;\n4;CH;2026-12-21;2027-01-02;School;Regional;DE Weihnachtsferien;ZH;;\n"),
        ]);
        let ca = areas_of(&ch, d("2026-01-01"), d("2026-12-31"));
        assert_eq!((ca[0].public_on(d("2026-05-01")), ca[1].public_on(d("2026-05-01")), ca[0].school_on(d("2026-04-04")), ca[0].school_on(d("2026-07-20")), ca[0].school_on(d("2026-12-31")), ca[1].school_on(d("2026-04-04"))), (Kind::All, Kind::Part, Kind::All, Kind::Part, Kind::All, Kind::None));

        let li = cal("li", "li", &[("holidays/holidays.public.csv", "Id;Country;StartDate;EndDate;Type;RegionalScope;Name;Comment\n1;LI;2026-08-15;;Public;National;DE Staatsfeiertag;\n2;LI;2029-04-4;2029-04-29;Public;National;DE Ein Tippfehler;\n3;LI;2026-05-02;2026-05-01;Public;National;DE Verkehrt;\n")]);
        assert_eq!(li.days.len(), 1);
        assert_eq!(li.skipped, ["li/holidays.public.csv: 2 from \"2029-04-4\" to \"2029-04-29\": not a day", "li/holidays.public.csv: 3 from 2026-05-02 to 2026-05-01: ends before it starts"]);
        let la = areas_of(&li, d("2026-01-01"), d("2026-12-31"));
        assert_eq!((la.len(), la[0].code.as_str(), la[0].public_on(d("2026-08-15"))), (1, "LI", Kind::All));
    }

    #[test]
    fn grid_rasterize_holes_and_borders() {
        let left = vec![vec![(0.0, 0.0), (1.05, 0.0), (1.05, 1.0), (0.0, 1.0)]];
        let right = vec![vec![(1.05, 0.0), (2.0, 0.0), (2.0, 1.0), (1.05, 1.0)], vec![(1.4, 0.4), (1.6, 0.4), (1.6, 0.6), (1.4, 0.6)]];
        let (grid, sets) = rasterize([0.0, 0.0, 2.0, 1.0], 0.1, 3, &[(0, left), (1, right)]);
        assert_eq!((grid.cols, grid.rows), (20, 10));
        let area = |code: &str, from: &str| Area { code: code.into(), public: vec![Span { from: d(from), to: d(from), kind: Kind::All }], ..Default::default() };
        let h = Holidays { areas: vec![area("L", "2026-01-01"), area("R", "2026-01-02")], sets, grid, ..Default::default() };
        assert_eq!((h.areas_at(0.55, 0.5), h.areas_at(0.5, 1.75), h.areas_at(0.55, 1.07), h.areas_at(0.55, 1.15)), (&[0][..], &[1][..], &[0, 1][..], &[1][..]));
        assert!(h.areas_at(0.5, 1.5).is_empty() && h.areas_at(0.5, 2.5).is_empty() && h.areas_at(-0.1, 0.5).is_empty());
        assert_eq!((h.public_at(0.55, 1.07, d("2026-01-01")), h.public_at(0.55, 0.55, d("2026-01-01")), h.public_at(0.55, 0.55, d("2026-01-02"))), (Kind::Part, Kind::All, Kind::None));
        assert_eq!((combine([Kind::All, Kind::None]), combine([Kind::All, Kind::All]), combine([])), (Kind::Part, Kind::All, Kind::None));
    }
}
