//! Public and school holidays by area: the calendars of the regions' countries (OpenHolidays, `Region::calendar`) on
//! areas drawn from OpenStreetMap's boundaries (a German or Austrian state, a Swiss canton; a country without either,
//! Liechtenstein). The `holidays` step of the build makes `holidays.bin` ([`HOLIDAYS_SCHEMA`]); the server serves it
//! (GetHolidays: the app's opening hours) and asks it (an occupancy forecast by day type). How it is read:
//! docs/regions.md, "Public and school holidays".
//!
//! A day is a holiday in an area wholly ([`Kind::All`]) or in part of it ([`Kind::Part`]: in some of its
//! municipalities or districts, for some of its school types, or for half the day). A place has the areas of the grid
//! cell it is in (more than one along a border), and a day there is `All` only when it is in each of them.

use crate::time::{self, Date};
use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use std::path::Path;

pub const HOLIDAYS_SCHEMA: &str = "holidays-v1";

/// How much of an area (or of a place's areas) a day is a holiday in.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub enum Kind {
    #[default]
    None,
    Part,
    All,
}

/// Days `from` to `to` (both included), all of one kind (`Part` or `All`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Span {
    pub from: Date,
    pub to: Date,
    pub kind: Kind,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Area {
    /// ISO 3166-2 ("DE-BY", "AT-9", "CH-ZH"), or ISO 3166-1 for a country without states ("LI").
    pub code: String,
    /// Lowercase ISO 3166-1 alpha-2: "de".
    pub country: String,
    /// Its name as the calendar gives it, in the first language it has ("Bayern", "Zürich").
    pub name: String,
    /// Sorted, apart, each day once.
    pub public: Vec<Span>,
    pub school: Vec<Span>,
}

impl Area {
    pub fn public_on(&self, d: Date) -> Kind {
        kind_on(&self.public, d)
    }
    pub fn school_on(&self, d: Date) -> Kind {
        kind_on(&self.school, d)
    }
}

fn kind_on(spans: &[Span], d: Date) -> Kind {
    let i = spans.partition_point(|s| s.to < d);
    spans.get(i).filter(|s| s.from <= d).map_or(Kind::None, |s| s.kind)
}

/// Where the areas are: a grid of `step`-degree cells from (`west`, `south`), row by row from the south, each cell an
/// index into [`Holidays::sets`] (0: in no area: abroad, or a lake no area has).
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Grid {
    pub west: f64,
    pub south: f64,
    pub step: f64,
    pub cols: u32,
    pub rows: u32,
    pub cells: Vec<u16>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Holidays {
    pub areas: Vec<Area>,
    /// The areas a cell can be in, each an index into `areas`; `sets[0]` is none.
    pub sets: Vec<Vec<u16>>,
    pub grid: Grid,
    /// The first and the last day the calendars cover.
    pub first: Date,
    pub last: Date,
    /// What the calendars are (their source and version), for the build's log and the API.
    pub source: String,
}

impl Holidays {
    /// The areas at a place (none outside them all).
    pub fn areas_at(&self, lat: f64, lon: f64) -> &[u16] {
        let g = &self.grid;
        let (c, r) = ((lon - g.west) / g.step, (lat - g.south) / g.step);
        if !(c >= 0.0 && r >= 0.0 && (c as u32) < g.cols && (r as u32) < g.rows) {
            return &[];
        }
        let set = g.cells[r as usize * g.cols as usize + c as usize] as usize;
        self.sets.get(set).map_or(&[], Vec::as_slice)
    }

    /// Whether `d` is a public holiday at a place.
    pub fn public_at(&self, lat: f64, lon: f64, d: Date) -> Kind {
        combine(self.areas_at(lat, lon).iter().map(|&a| self.areas[a as usize].public_on(d)))
    }

    /// Whether `d` is in the school holidays at a place.
    pub fn school_at(&self, lat: f64, lon: f64, d: Date) -> Kind {
        combine(self.areas_at(lat, lon).iter().map(|&a| self.areas[a as usize].school_on(d)))
    }
}

/// The kind of a day at a place from its areas' kinds: `All` when it is `All` in each, `Part` when it is a holiday in
/// any (or in part of one), `None` when in none, or with no area.
pub fn combine(kinds: impl IntoIterator<Item = Kind>) -> Kind {
    let (mut any, mut all, mut n) = (false, true, 0);
    for k in kinds {
        n += 1;
        any |= k != Kind::None;
        all &= k == Kind::All;
    }
    match (n, any, all) {
        (0, _, _) => Kind::None,
        (_, _, true) => Kind::All,
        (_, true, _) => Kind::Part,
        _ => Kind::None,
    }
}

// ------------------------------------------------------------------ OpenHolidays

/// A country's calendar as OpenHolidays publishes it (`openpotato/openholidaysapi.data`, `src/<cc>/`: semicolon
/// files with a header; dates `YYYY-MM-DD`; names as `DE Bayern,EN Bavaria`).
#[derive(Clone, Debug, Default)]
pub struct Calendar {
    /// Lowercase: "de".
    pub country: String,
    /// The country's top subdivisions, those with an ISO 3166-2 code: (short code "BY", ISO code "DE-BY", name).
    pub states: Vec<(String, String, String)>,
    /// School types a state's school holidays can be for (short codes: "ZH-VS").
    pub groups: Vec<String>,
    pub days: Vec<CalendarDay>,
    /// Rows left out, their days not readable: "ch/holidays.school.zg.csv: <id> from \"2029-04-4\" …".
    pub skipped: Vec<String>,
}

/// A day as the calendar writes it: `YYYY-MM-DD`, and nothing else.
fn day(s: &str) -> Option<Date> {
    let b = s.as_bytes();
    let digits = |r: std::ops::Range<usize>| b[r].iter().all(u8::is_ascii_digit);
    (b.len() == 10 && b[4] == b'-' && b[7] == b'-' && digits(0..4) && digits(5..7) && digits(8..10)).then(|| time::parse_date(s)).flatten()
}

/// A line of a holidays file.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct CalendarDay {
    pub from: Date,
    pub to: Date,
    pub school: bool,
    /// Where it holds (short codes: a state "BY", or a part of one "BY-AU", "AG-BA-BE"); empty: the whole country.
    pub subdivisions: Vec<String>,
    /// For which school types (short codes); empty: all.
    pub groups: Vec<String>,
    /// For half the day only (tag `HalfDay`).
    pub half_day: bool,
    pub name: String,
}

/// One semicolon file with a header: its rows as (field name → value) lookups. Fields may be quoted ("…", `""` for a
/// quote).
pub(crate) fn read_table(path: &Path) -> Result<Vec<Vec<(String, String)>>> {
    let text = std::fs::read_to_string(path).with_context(|| format!("read {}", path.display()))?;
    let text = text.trim_start_matches('\u{feff}');
    let mut lines = text.lines().filter(|l| !l.trim().is_empty());
    let Some(head) = lines.next() else { return Ok(Vec::new()) };
    let names = split(head);
    Ok(lines.map(|l| names.iter().cloned().zip(split(l)).collect()).collect())
}

fn split(line: &str) -> Vec<String> {
    let (mut out, mut cur, mut quoted) = (Vec::new(), String::new(), false);
    let mut chars = line.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '"' if quoted && chars.peek() == Some(&'"') => {
                cur.push('"');
                chars.next();
            }
            '"' => quoted = !quoted,
            ';' if !quoted => out.push(std::mem::take(&mut cur)),
            c => cur.push(c),
        }
    }
    out.push(cur);
    out
}

pub(crate) fn field<'a>(row: &'a [(String, String)], name: &str) -> &'a str {
    row.iter().find(|(k, _)| k == name).map_or("", |(_, v)| v.trim())
}

fn list(s: &str) -> Vec<String> {
    s.split(',').map(str::trim).filter(|s| !s.is_empty()).map(str::to_string).collect()
}

/// "DE Bayern,EN Bavaria" → "Bayern" (the first language's); `%2C` is a comma in a name.
fn first_name(s: &str) -> String {
    let first = s.split(',').next().unwrap_or("").trim();
    let name = first.split_once(' ').map_or(first, |(lang, rest)| if lang.len() == 2 && lang.chars().all(|c| c.is_ascii_uppercase()) { rest } else { first });
    name.replace("%2C", ",")
}

/// Reads `<dir>/<cc>/`: `subdivisions.csv` and `groups.csv` where the country has them, and every
/// `holidays/holidays.*.csv`.
pub fn read_calendar(dir: &Path, cc: &str) -> Result<Calendar> {
    let base = dir.join(cc);
    if !base.join("holidays").is_dir() {
        bail!("no calendar of {cc:?} in {}", dir.display());
    }
    let mut cal = Calendar { country: cc.to_string(), ..Default::default() };
    let subs = base.join("subdivisions.csv");
    if subs.exists() {
        for row in read_table(&subs)? {
            let (short, iso) = (field(&row, "ShortName"), field(&row, "IsoCode"));
            if !iso.is_empty() && !short.is_empty() {
                cal.states.push((short.to_string(), iso.to_string(), first_name(field(&row, "Name"))));
            }
        }
    }
    let groups = base.join("groups.csv");
    if groups.exists() {
        cal.groups = read_table(&groups)?.iter().map(|r| field(r, "ShortName").to_string()).filter(|s| !s.is_empty()).collect();
    }
    let mut files: Vec<_> = std::fs::read_dir(base.join("holidays"))?
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.starts_with("holidays.") && n.ends_with(".csv")))
        .collect();
    files.sort();
    for f in files {
        for row in read_table(&f)? {
            let school = match field(&row, "Type") {
                "Public" => false,
                "School" => true,
                // (Optional, Bank and the like: days off for some, not holidays)
                _ => continue,
            };
            // a row whose days cannot be read is left out, and said (the build's log): the rest of the calendar holds
            let (start, end) = (field(&row, "StartDate"), field(&row, "EndDate"));
            let name = f.file_name().and_then(|n| n.to_str()).unwrap_or("");
            let (Some(from), Some(to)) = (day(start), if end.is_empty() { day(start) } else { day(end) }) else {
                cal.skipped.push(format!("{cc}/{name}: {} from {start:?} to {end:?}: not a day", field(&row, "Id")));
                continue;
            };
            if to < from {
                cal.skipped.push(format!("{cc}/{name}: {} from {start} to {end}: ends before it starts", field(&row, "Id")));
                continue;
            }
            cal.days.push(CalendarDay {
                from,
                to,
                school,
                subdivisions: list(field(&row, "Subdivisions")),
                groups: list(field(&row, "Groups")),
                half_day: list(field(&row, "Tags")).iter().any(|t| t == "HalfDay"),
                name: first_name(field(&row, "Name")),
            });
        }
    }
    if cal.days.is_empty() {
        bail!("no holidays of {cc:?} in {}", base.display());
    }
    Ok(cal)
}

/// The areas of a calendar, each with its days from `first` to `last`: one a state, or the country where it has none.
pub fn areas_of(cal: &Calendar, first: Date, last: Date) -> Vec<Area> {
    let states: Vec<(String, String, String)> = if cal.states.is_empty() {
        let cc = cal.country.to_uppercase();
        vec![(cc.clone(), cc.clone(), cc)]
    } else {
        cal.states.clone()
    };
    let whole_country = cal.states.is_empty();
    let n = (last - first + 1).max(0) as usize;
    states
        .into_iter()
        .map(|(short, iso, name)| {
            // the state's school types: a school day off is `All` when it is off for each of them
            let groups: Vec<&String> = cal.groups.iter().filter(|g| g.strip_prefix(short.as_str()).is_some_and(|r| r.starts_with('-'))).collect();
            let mut public = vec![Kind::None; n];
            let mut school = vec![Kind::None; n];
            // per day: off for every school type, and the school types off
            let mut school_whole = vec![false; n];
            let mut school_groups: Vec<Vec<&str>> = vec![Vec::new(); n];
            for d in &cal.days {
                // where it holds in this area: the whole of it, part of it, or not at all
                let whole = whole_country || d.subdivisions.is_empty() || d.subdivisions.iter().any(|s| *s == short);
                let part = !whole && d.subdivisions.iter().any(|s| s.strip_prefix(short.as_str()).is_some_and(|r| r.starts_with('-')));
                if (!whole && !part) || d.to < first || d.from > last {
                    continue;
                }
                for i in (d.from.max(first) - first) as usize..=(d.to.min(last) - first) as usize {
                    if !d.school {
                        let k = if whole && !d.half_day { Kind::All } else { Kind::Part };
                        public[i] = public[i].max(k);
                    } else if !whole {
                        school[i] = school[i].max(Kind::Part);
                    } else if d.groups.is_empty() {
                        school_whole[i] = true;
                    } else {
                        school_groups[i].extend(d.groups.iter().map(String::as_str));
                    }
                }
            }
            for i in 0..n {
                let all_groups = !groups.is_empty() && groups.iter().all(|g| school_groups[i].contains(&g.as_str()));
                if school_whole[i] || all_groups {
                    school[i] = Kind::All;
                } else if !school_groups[i].is_empty() {
                    school[i] = school[i].max(Kind::Part);
                }
            }
            Area { code: iso, country: cal.country.clone(), name, public: spans(&public, first), school: spans(&school, first) }
        })
        .collect()
}

/// Days of one kind in a row as one span.
fn spans(days: &[Kind], first: Date) -> Vec<Span> {
    let mut out: Vec<Span> = Vec::new();
    for (i, &k) in days.iter().enumerate() {
        if k == Kind::None {
            continue;
        }
        let d = first + i as Date;
        match out.last_mut() {
            Some(s) if s.to + 1 == d && s.kind == k => s.to = d,
            _ => out.push(Span { from: d, to: d, kind: k }),
        }
    }
    out
}

// ------------------------------------------------------------------ the grid

/// The cells' areas: which of `shapes` (an area's index, and its rings as (longitude, latitude); rings inside rings
/// are holes, by the even-odd rule) each cell of the grid over `bounds` (west, south, east, north) holds, sampled at
/// `samples` × `samples` points a cell. At most 64 areas.
pub fn rasterize(bounds: [f64; 4], step: f64, samples: u32, shapes: &[(u16, Vec<Vec<(f64, f64)>>)]) -> (Grid, Vec<Vec<u16>>) {
    let [west, south, east, north] = bounds;
    let cols = ((east - west) / step).ceil().max(1.0) as u32;
    let rows = ((north - south) / step).ceil().max(1.0) as u32;
    let k = samples.max(1);
    let (sx, sy) = ((cols * k) as usize, (rows * k) as usize);
    let sub = step / k as f64;
    let mut masks = vec![0u64; cols as usize * rows as usize];
    for (area, rings) in shapes {
        assert!(*area < 64, "at most 64 areas");
        let bit = 1u64 << area;
        // every crossing of a sample row (its y at the sample's middle) by an edge, by row
        let mut crossings: Vec<Vec<f64>> = vec![Vec::new(); sy];
        for ring in rings {
            for (i, &(x0, y0)) in ring.iter().enumerate() {
                let (x1, y1) = ring[(i + 1) % ring.len()];
                if y0 == y1 {
                    continue;
                }
                let (lo, hi) = (y0.min(y1), y0.max(y1));
                // the sample rows whose y is in [lo, hi)
                let first = (((lo - south) / sub) - 0.5).ceil().max(0.0) as usize;
                let mut j = first;
                while j < sy {
                    let y = south + (j as f64 + 0.5) * sub;
                    if y >= hi {
                        break;
                    }
                    if y >= lo {
                        crossings[j].push(x0 + (y - y0) * (x1 - x0) / (y1 - y0));
                    }
                    j += 1;
                }
            }
        }
        for (j, xs) in crossings.iter_mut().enumerate() {
            if xs.is_empty() {
                continue;
            }
            xs.sort_by(f64::total_cmp);
            let row = j / k as usize;
            for pair in xs.chunks_exact(2) {
                // the sample columns whose x is in [pair[0], pair[1])
                let a = (((pair[0] - west) / sub) - 0.5).ceil().max(0.0) as usize;
                let b = ((((pair[1] - west) / sub) - 0.5).ceil().max(0.0) as usize).min(sx);
                for i in a..b {
                    masks[row * cols as usize + i / k as usize] |= bit;
                }
            }
        }
    }
    let mut sets: Vec<Vec<u16>> = vec![Vec::new()];
    let mut index: rustc_hash::FxHashMap<u64, u16> = rustc_hash::FxHashMap::default();
    index.insert(0, 0);
    let cells = masks
        .iter()
        .map(|&m| {
            *index.entry(m).or_insert_with(|| {
                sets.push((0..64u16).filter(|b| m & (1 << b) != 0).collect());
                (sets.len() - 1) as u16
            })
        })
        .collect();
    (Grid { west, south, step, cols, rows, cells }, sets)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn d(s: &str) -> Date {
        time::parse_date(s).unwrap()
    }

    fn calendar(dir: &Path, cc: &str, files: &[(&str, &str)]) -> Calendar {
        for (name, text) in files {
            let p = dir.join(cc).join(name);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(p, text).unwrap();
        }
        read_calendar(dir, cc).unwrap()
    }

    fn tmp(tag: &str) -> std::path::PathBuf {
        let p = std::env::temp_dir().join(format!("kante-holidays-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&p);
        p
    }

    #[test]
    fn a_state_has_its_own_days_and_part_of_a_state_is_part() {
        let dir = tmp("de");
        let cal = calendar(
            &dir,
            "de",
            &[
                ("subdivisions.csv", "\u{feff}Country;Code;IsoCode;ShortName;Category;Name;OfficialLanguages;Parent;Groups\nDE;DE-BY;DE-BY;BY;DE Bundesland;DE Bayern,EN Bavaria;DE;;\nDE;DE-SN;DE-SN;SN;DE Bundesland;DE Sachsen,EN Saxony;DE;;\nDE;DE-BY-AU;;BY-AU;DE Gemeinde;DE Augsburg;DE;;\n"),
                (
                    "holidays/holidays.public.csv",
                    "Id;Country;StartDate;EndDate;Type;RegionalScope;Tags;Name;Subdivisions\n1;DE;2026-10-03;;Public;National;;DE Tag der Deutschen Einheit;\n2;DE;2026-10-31;;Public;Regional;;DE Reformationstag;SN\n3;DE;2026-08-08;;Public;Local;;\"DE Friedensfest,EN Peace\";BY-AU\n4;DE;2026-01-02;;Optional;Regional;;DE Brückentag;BY\n",
                ),
                ("holidays/holidays.school.by.csv", "Id;Country;StartDate;EndDate;Type;RegionalScope;Name;Subdivisions\n5;DE;2026-08-03;2026-09-14;School;Regional;DE Sommerferien;BY\n"),
            ],
        );
        assert_eq!(cal.states.len(), 2, "Augsburg is no state");
        let areas = areas_of(&cal, d("2026-01-01"), d("2026-12-31"));
        let by = areas.iter().find(|a| a.code == "DE-BY").unwrap();
        let sn = areas.iter().find(|a| a.code == "DE-SN").unwrap();
        assert_eq!((by.name.as_str(), by.country.as_str()), ("Bayern", "de"));
        assert_eq!((by.public_on(d("2026-10-03")), sn.public_on(d("2026-10-03"))), (Kind::All, Kind::All));
        assert_eq!((by.public_on(d("2026-10-31")), sn.public_on(d("2026-10-31"))), (Kind::None, Kind::All));
        assert_eq!(by.public_on(d("2026-08-08")), Kind::Part, "Augsburg's day is in part of Bavaria");
        assert_eq!(by.public_on(d("2026-01-02")), Kind::None, "an optional day is no holiday");
        assert_eq!((by.school_on(d("2026-08-03")), by.school_on(d("2026-09-14")), by.school_on(d("2026-09-15"))), (Kind::All, Kind::All, Kind::None));
        assert_eq!(sn.school_on(d("2026-08-10")), Kind::None);
        assert_eq!(by.school, [Span { from: d("2026-08-03"), to: d("2026-09-14"), kind: Kind::All }]);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn school_types_and_half_days() {
        let dir = tmp("ch");
        let cal = calendar(
            &dir,
            "ch",
            &[
                ("subdivisions.csv", "Country;Code;IsoCode;ShortName;Category;Name;OfficialLanguages;Parent\nCH;CH-ZH;CH-ZH;ZH;DE Kanton;DE Zürich;DE;\nCH;CH-SO;CH-SO;SO;DE Kanton;DE Solothurn;DE;\n"),
                ("groups.csv", "Country;Code;ShortName;Category;Name;OfficialLanguages\nCH;CH-ZH-VS;ZH-VS;x;y;DE\nCH;CH-ZH-MS;ZH-MS;x;y;DE\nCH;CH-ZH-BS;ZH-BS;x;y;DE\n"),
                ("holidays/holidays.public.csv", "Id;Country;StartDate;EndDate;Type;RegionalScope;Tags;Name;Subdivisions\n1;CH;2026-05-01;;Public;Local;HalfDay;DE Tag der Arbeit;SO-BB,SO-DE\n2;CH;2026-05-01;;Public;Regional;;DE Tag der Arbeit;ZH\n"),
                (
                    "holidays/holidays.school.zh.csv",
                    "Id;Country;StartDate;EndDate;Type;RegionalScope;Name;Subdivisions;Groups;Tags\n1;CH;2026-04-03;2026-04-06;School;Regional;DE Ostern;ZH;ZH-VS;\n2;CH;2026-04-03;2026-04-06;School;Regional;DE Ostern;ZH;ZH-BS,ZH-MS;\n3;CH;2026-07-13;2026-08-15;School;Regional;DE Sommerferien;ZH;ZH-VS;\n4;CH;2026-12-21;2027-01-02;School;Regional;DE Weihnachtsferien;ZH;;\n",
                ),
            ],
        );
        let areas = areas_of(&cal, d("2026-01-01"), d("2026-12-31"));
        let (zh, so) = (&areas[0], &areas[1]);
        assert_eq!((zh.public_on(d("2026-05-01")), so.public_on(d("2026-05-01"))), (Kind::All, Kind::Part));
        assert_eq!(zh.school_on(d("2026-04-04")), Kind::All, "each school type is off");
        assert_eq!(zh.school_on(d("2026-07-20")), Kind::Part, "one school type is off");
        assert_eq!(zh.school_on(d("2026-12-31")), Kind::All, "the rows' last day is clamped to the range");
        assert_eq!(so.school_on(d("2026-04-04")), Kind::None);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_country_without_states_is_one_area() {
        let dir = tmp("li");
        let cal = calendar(
            &dir,
            "li",
            &[(
                "holidays/holidays.public.csv",
                "Id;Country;StartDate;EndDate;Type;RegionalScope;Name;Comment\n1;LI;2026-08-15;;Public;National;DE Staatsfeiertag;\n2;LI;2029-04-4;2029-04-29;Public;National;DE Ein Tippfehler;\n3;LI;2026-05-02;2026-05-01;Public;National;DE Verkehrt;\n",
            )],
        );
        assert_eq!(cal.days.len(), 1, "rows whose days cannot be read are left out");
        assert_eq!(cal.skipped, ["li/holidays.public.csv: 2 from \"2029-04-4\" to \"2029-04-29\": not a day", "li/holidays.public.csv: 3 from 2026-05-02 to 2026-05-01: ends before it starts"]);
        let areas = areas_of(&cal, d("2026-01-01"), d("2026-12-31"));
        assert_eq!((areas.len(), areas[0].code.as_str(), areas[0].public_on(d("2026-08-15"))), (1, "LI", Kind::All));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_place_is_in_its_areas_cells_and_a_border_cell_in_both() {
        // two areas side by side, the border at x = 1.05 (inside a cell), the right one with a square hole
        let left = vec![vec![(0.0, 0.0), (1.05, 0.0), (1.05, 1.0), (0.0, 1.0)]];
        let right = vec![vec![(1.05, 0.0), (2.0, 0.0), (2.0, 1.0), (1.05, 1.0)], vec![(1.4, 0.4), (1.6, 0.4), (1.6, 0.6), (1.4, 0.6)]];
        let (grid, sets) = rasterize([0.0, 0.0, 2.0, 1.0], 0.1, 3, &[(0, left), (1, right)]);
        assert_eq!((grid.cols, grid.rows), (20, 10));
        let mut h = Holidays { sets, grid, ..Default::default() };
        let area = |code: &str, from: &str, kind: Kind| Area { code: code.into(), public: vec![Span { from: d(from), to: d(from), kind }], ..Default::default() };
        h.areas = vec![area("L", "2026-01-01", Kind::All), area("R", "2026-01-02", Kind::All)];
        assert_eq!(h.areas_at(0.55, 0.5), [0]);
        assert_eq!(h.areas_at(0.5, 1.75), [1]);
        assert!(h.areas_at(0.5, 1.5).is_empty(), "the hole");
        assert!(h.areas_at(0.5, 2.5).is_empty() && h.areas_at(-0.1, 0.5).is_empty(), "outside the grid");
        // the cells the border crosses are in both: a day of one of them is a holiday there in part
        assert_eq!(h.areas_at(0.55, 1.07), [0, 1]);
        assert_eq!(h.public_at(0.55, 1.07, d("2026-01-01")), Kind::Part);
        assert_eq!(h.areas_at(0.55, 1.15), [1]);
        assert_eq!(h.public_at(0.55, 0.55, d("2026-01-01")), Kind::All);
        assert_eq!(h.public_at(0.55, 0.55, d("2026-01-02")), Kind::None);
        assert_eq!(combine([Kind::All, Kind::None]), Kind::Part);
        assert_eq!(combine([Kind::All, Kind::All]), Kind::All);
        assert_eq!(combine([]), Kind::None);
    }
}
