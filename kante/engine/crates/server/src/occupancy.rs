//! How full trips are expected to be, from the region table's occupancy inputs (`Region::occupancy`): files the
//! running engine reads, each by its `format`, and reads again when it changes (looked at every ten minutes; one that
//! cannot be read leaves what was loaded from it before). A trip is asked only of its own region's inputs. Without
//! any, the region does not list "occupancy" in GetMeta.
//!
//! **`otd-occupancy`** (Switzerland): opentransportdata.swiss's occupancy forecast ("Occupancy Forecast", JSON
//! variant; https://opentransportdata.swiss/en/cookbook/occupancy-forecast/), per class and per section between two
//! stops, for SBB, BLS, Thurbo, SOB and zb, today and about three months ahead. The file is the dataset's daily ZIP as
//! published (`YYYY-MM-DD/operator-NN.json`, one file per operating day and operator), fetched by
//! `kante/scripts/fetch-data.sh --occupancy` (daily on the hosted engine: `deploy/refresh-data.sh`). A section is
//! matched to the timetable's call by operator (the dataset's `operatorRef` is the timetable's `agency_id`), train
//! number, the station it leaves (UIC number) and the time it leaves. The dataset's operating day is the day the train
//! runs in Switzerland: a night train from abroad has its first sections on the day before (`departureDayShift` -1),
//! where the timetable has the whole trip on the day it set off, so the day before and after are tried too.
//!
//! **`mvv-load`** (Germany): MVV's regional buses, how full each counted bus was between two stops over a year (a
//! folder: one `;`-separated CSV, Latin-1 as published, and `SOURCE`; `kante/scripts/fetch/de.sh`). A bus of the
//! timetable takes the load of the row of its line (`Linie`), the station it leaves (`Global ID`, as the timetable's
//! station key) and the day type, leaving within two minutes of it (`AbZeit Soll`), a row to the same next stop first.
//! The day type is the file's: `MFS` Monday to Friday in school time, `MFF` Monday to Friday in the school holidays,
//! `Sa`, and `So` for Sundays and public holidays, from the holidays at the station (`holidays.bin`; without it, or
//! where the station's area has a holiday in part of it only, the day has no type and the bus no load). The load's
//! four levels are 1, 2, 3 and 3 of the API's, in second class; rows without a load or a next stop are left out.

use crate::state::App;
use kante_core::holidays::{Holidays, Kind};
use kante_core::region::{self, Source};
use kante_core::time::{self, Date, Secs, DAY};
use kante_core::{Mode, TripIdx};
use parking_lot::RwLock;
use rustc_hash::FxHashMap;
use serde::Deserialize;
use std::io::Read;
use std::path::Path;
use std::sync::Arc;
use std::time::SystemTime;

/// The forecast's three levels, as the API has them (`OccupancyLevel`): 1 low, 2 medium, 3 high; 0 not known.
pub type Level = u8;

/// What is loaded: each input of the region table that could be read, with its region, in the table's order.
#[derive(Default)]
pub struct Forecast {
    pub inputs: Vec<Arc<Loaded>>,
}

pub struct Loaded {
    /// `Region::id`.
    pub region: &'static str,
    pub source: &'static Source,
    pub data: Data,
}

/// An input as its format reads it.
pub enum Data {
    Trains(Trains),
    Lines(Lines),
}

impl Forecast {
    /// A forecast is loaded (GetMeta's "occupancy").
    pub fn loaded(&self) -> bool {
        !self.inputs.is_empty()
    }
    /// Region `region` has a forecast loaded (its "occupancy").
    pub fn loaded_in(&self, region: &str) -> bool {
        self.inputs.iter().any(|l| l.region == region)
    }
    /// Input `source` of the region table, as loaded.
    pub fn input(&self, source: &Source) -> Option<&Loaded> {
        self.inputs.iter().find(|l| std::ptr::eq(l.source, source)).map(|l| &**l)
    }
}

// ------------------------------------------------------------------ trains (otd-occupancy)

/// A section's departure further than this from the timetable's is another call (or another train).
const SLACK_S: Secs = 20 * 60;

#[derive(Clone, Copy)]
struct Call {
    uic: u32,
    /// Seconds after the start of the dataset's operating day (past 86 400 after midnight, negative the day before).
    secs: Secs,
    first: Level,
    second: Level,
}

#[derive(Default)]
pub struct Trains {
    /// (operator, operating day, train number) → its calls, `calls[off .. off + len]`.
    trains: FxHashMap<(u32, Date, u32), (u32, u32)>,
    calls: Vec<Call>,
    /// Days that have a forecast, first and last.
    pub days: Option<(Date, Date)>,
}

impl Trains {
    /// The levels (first class, second class) of train `number` of `operator` leaving station `uic` on `date` at
    /// `secs` (the timetable's service day and time).
    pub fn at(&self, operator: u32, date: Date, number: u32, uic: u32, secs: Secs) -> Option<(Level, Level)> {
        let mut best: Option<(Secs, Call)> = None;
        for shift in [0, 1, -1] {
            let Some(&(off, len)) = self.trains.get(&(operator, date + shift, number)) else { continue };
            let want = secs - shift * DAY;
            for c in &self.calls[off as usize..(off + len) as usize] {
                let d = (c.secs - want).abs();
                if c.uic == uic && d <= SLACK_S && best.is_none_or(|(b, _)| d < b) {
                    best = Some((d, *c));
                }
            }
        }
        best.map(|(_, c)| (c.first, c.second)).filter(|&(a, b)| a != 0 || b != 0)
    }
}

pub type Shared = RwLock<Arc<Forecast>>;

impl App {
    /// The forecast for `trip` on `date` from the call at `pos` on, (first class, second class) (None: no forecast, a
    /// trip of a region without one, or the last stop).
    pub fn occupancy_at(&self, trip: TripIdx, date: Date, pos: usize) -> Option<(Level, Level)> {
        let tt = &self.tt;
        let region = tt.feed(tt.trip_feed(trip)).and_then(|f| region::of_feed(&f.id)).map(|(r, _)| r)?;
        if !region.features.contains(&region::feature::OCCUPANCY) {
            return None;
        }
        let f = self.occupancy.read().clone();
        f.inputs.iter().filter(|l| l.region == region.id).find_map(|l| match &l.data {
            Data::Trains(t) => self.train_at(t, trip, date, pos),
            Data::Lines(x) => self.bus_at(x, trip, date, pos),
        })
    }

    fn train_at(&self, f: &Trains, trip: TripIdx, date: Date, pos: usize) -> Option<(Level, Level)> {
        let tt = &self.tt;
        let t = &tt.trips[trip as usize];
        let stops = tt.pattern_stops(t.pattern);
        if pos + 1 >= stops.len() {
            return None;
        }
        let number = tt.str(t.short_name).parse::<u32>().ok()?;
        let agency = tt.trip_line(trip).agency;
        let operator = ((agency as usize) < tt.agencies.len()).then(|| tt.agency_gtfs_id(agency).parse::<u32>().ok()).flatten()?;
        let uic = tt.stations[tt.stops[stops[pos] as usize].station as usize].didok;
        if uic == 0 {
            return None;
        }
        f.at(operator, date, number, uic, tt.dep(trip, pos))
    }

    fn bus_at(&self, f: &Lines, trip: TripIdx, date: Date, pos: usize) -> Option<(Level, Level)> {
        let (tt, line) = (&self.tt, self.tt.trip_line(trip));
        if line.mode != Mode::Bus { return None; }
        let stops = tt.pattern_stops(tt.trips[trip as usize].pattern);
        let (here, next) = (tt.stops[*stops.get(pos)? as usize].station, tt.stops[*stops.get(pos + 1)? as usize].station);
        let at = tt.stations[here as usize].pos;
        let day = day_type(self.holidays.as_ref()?, at.lat_deg(), at.lon_deg(), date)?;
        f.at(tt.station_key(here), tt.meta_str(line.name), day, tt.dep(trip, pos), tt.station_key(next))
    }
}

// ------------------------------------------------------------------ the file

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct File {
    operator_ref: String,
    op_date: String,
    #[serde(default)]
    trains: Vec<Train>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Train {
    train_number: String,
    #[serde(default)]
    sections: Vec<Section>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Section {
    #[serde(default)]
    departure_day_shift: i32,
    departure_station_id: String,
    departure_time: String,
    #[serde(default)]
    expected_departure_occupancies: Vec<ClassLevel>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ClassLevel {
    fare_class: String,
    occupancy_level: String,
}

/// The profile's levels (SIRI's `OccupancyEnumeration`) as the API's three.
fn level(s: &str) -> Level {
    match s {
        "empty" | "manySeatsAvailable" => 1,
        "fewSeatsAvailable" => 2,
        "standingRoomOnly" | "crushedStandingRoomOnly" | "full" | "notAcceptingPassengers" => 3,
        _ => 0,
    }
}

/// Adds one operator's day to `out`.
fn add(out: &mut Trains, f: File) -> Option<()> {
    let operator = f.operator_ref.trim().parse::<u32>().ok()?;
    let date = time::parse_date(&f.op_date)?;
    for t in f.trains {
        let Ok(number) = t.train_number.trim().parse::<u32>() else { continue };
        let off = out.calls.len() as u32;
        for s in t.sections {
            let (Ok(uic), Some(hms)) = (s.departure_station_id.trim().parse::<u32>(), time::parse_hms(&s.departure_time)) else { continue };
            let (mut first, mut second) = (0, 0);
            for o in &s.expected_departure_occupancies {
                match o.fare_class.as_str() {
                    "firstClass" => first = level(&o.occupancy_level),
                    "secondClass" => second = level(&o.occupancy_level),
                    _ => {}
                }
            }
            if first != 0 || second != 0 {
                out.calls.push(Call { uic, secs: s.departure_day_shift * DAY + hms, first, second });
            }
        }
        let len = out.calls.len() as u32 - off;
        if len > 0 {
            out.trains.insert((operator, date, number), (off, len));
        }
    }
    out.days = Some(out.days.map_or((date, date), |(a, b)| (a.min(date), b.max(date))));
    Some(())
}

/// Reads the dataset's ZIP: the days from `from` to `to`. Fails when it is not a ZIP or has no day in that range
/// that can be read (so a broken download does not replace a good forecast).
fn read_trains(path: &Path, from: Date, to: Date) -> anyhow::Result<Trains> {
    let mut zip = zip::ZipArchive::new(std::io::BufReader::new(std::fs::File::open(path)?))?;
    let mut out = Trains::default();
    let mut buf = Vec::new();
    for i in 0..zip.len() {
        let mut e = zip.by_index(i)?;
        // "2026-12-09/operator-11.json": the day is in the name, so days outside the range are not even unpacked
        let Ok(name) = e.name().map(|n| n.to_string()) else { continue };
        let Some(day) = name.split('/').next().and_then(time::parse_date) else { continue };
        if !name.ends_with(".json") || day < from || day > to {
            continue;
        }
        buf.clear();
        e.read_to_end(&mut buf)?;
        match serde_json::from_slice::<File>(&buf) {
            Ok(f) => {
                if add(&mut out, f).is_none() {
                    eprintln!("occupancy: {name}: no operator or day");
                }
            }
            Err(e) => eprintln!("occupancy: {name}: {e}"),
        }
    }
    anyhow::ensure!(!out.trains.is_empty(), "no forecast for {} to {}", time::fmt_date(from), time::fmt_date(to));
    out.calls.shrink_to_fit();
    out.trains.shrink_to_fit();
    Ok(out)
}

// ------------------------------------------------------------------ lines (mvv-load)

/// The file's day types.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum DayType {
    /// "MFS": Monday to Friday in school time.
    SchoolDay,
    /// "MFF": Monday to Friday in the school holidays.
    HolidayWeekday,
    /// "Sa".
    Saturday,
    /// "So": Sundays and public holidays.
    Sunday,
}

/// The day type of `date` at a place, by its holidays; None where the place is in no area, or has a holiday in part
/// of its area that day.
pub fn day_type(h: &Holidays, lat: f64, lon: f64, date: Date) -> Option<DayType> {
    if h.areas_at(lat, lon).is_empty() {
        return None;
    }
    Some(match (time::weekday(date), h.public_at(lat, lon, date), h.school_at(lat, lon, date)) {
        (_, Kind::Part, _) => return None,
        (6, _, _) | (_, Kind::All, _) => DayType::Sunday,
        (5, _, _) => DayType::Saturday,
        (_, _, Kind::Part) => return None,
        (_, _, Kind::All) => DayType::HolidayWeekday,
        _ => DayType::SchoolDay,
    })
}

#[derive(Clone, Copy)]
struct Dep {
    /// Minutes after the service day's midnight.
    minute: i32,
    /// The next stop's station, an index into `Lines::stations`.
    next: u32,
    second: Level,
}

/// A file of loads by line, station, day type and time.
#[derive(Default)]
pub struct Lines {
    /// Station keys ("de:09184:2235") and lines ("210"), each once.
    stations: FxHashMap<String, u32>,
    lines: FxHashMap<String, u32>,
    /// (station, line, day type) → its departures, by time.
    deps: FxHashMap<(u32, u32, DayType), Vec<Dep>>,
    /// The file's `SOURCE`: what it is, its date, the day it was taken.
    pub source: String,
    pub rows: usize,
}

/// A row leaving further than this from the timetable's departure is another bus.
const SLACK_MIN: i32 = 2;

impl Lines {
    /// The levels of a bus of `line` leaving station `here` at `secs` (of its service day) of day type `day` for
    /// station `next`: of the rows within two minutes, one to the same next stop first, then the nearest.
    pub fn at(&self, here: &str, line: &str, day: DayType, secs: Secs, next: &str) -> Option<(Level, Level)> {
        let deps = self.deps.get(&(*self.stations.get(here)?, *self.lines.get(line)?, day))?;
        let next = self.stations.get(next).copied();
        let minute = secs.div_euclid(60);
        let from = deps.partition_point(|d| d.minute < minute - SLACK_MIN);
        deps[from..]
            .iter()
            .take_while(|d| d.minute <= minute + SLACK_MIN)
            .min_by_key(|d| (Some(d.next) != next, (d.minute - minute).abs()))
            .map(|d| (0, d.second))
    }
}

/// Reads a folder of format `mvv-load`.
fn read_lines(dir: &Path) -> anyhow::Result<Lines> {
    let mut files: Vec<_> = std::fs::read_dir(dir)?
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.extension().is_some_and(|x| x == "csv"))
        .collect();
    files.sort();
    let [file] = files.as_slice() else {
        anyhow::bail!("{}: one CSV file expected, {} found", dir.display(), files.len());
    };
    // Latin-1 as published (each byte its own character); UTF-8 where a year comes so
    let text = String::from_utf8(std::fs::read(file)?).unwrap_or_else(|e| e.into_bytes().iter().map(|&b| b as char).collect());
    let mut rows = text.lines().map(|l| l.split(';').map(|f| f.trim().trim_matches('"')).collect::<Vec<_>>());
    let head = rows.next().unwrap_or_default();
    let col = |name: &str| head.iter().position(|h| *h == name).ok_or_else(|| anyhow::anyhow!("{}: no column {name:?}", file.display()));
    let (c_day, c_line, c_time, c_here, c_next, c_load) = (col("Tagtyp")?, col("Linie")?, col("AbZeit Soll")?, col("Global ID")?, col("Nach_Global ID")?, col("Auslastung")?);
    let source = std::fs::read_to_string(dir.join("SOURCE")).map(|t| t.trim().to_string()).unwrap_or_default();
    let mut out = Lines { source, ..Default::default() };
    let intern = |map: &mut FxHashMap<String, u32>, s: String| -> u32 {
        let n = map.len() as u32;
        *map.entry(s).or_insert(n)
    };
    for r in rows {
        let field = |c: usize| r.get(c).copied().unwrap_or("");
        let day = match field(c_day) {
            "MFS" => DayType::SchoolDay,
            "MFF" => DayType::HolidayWeekday,
            "Sa" => DayType::Saturday,
            "So" => DayType::Sunday,
            _ => continue,
        };
        // "2,0": 1 to 4
        let load = field(c_load).split(',').next().and_then(|l| l.parse::<u8>().ok()).filter(|l| (1..=4).contains(l));
        let (here, next) = (kante_core::timetable::station_key_of(field(c_here), 0).0, kante_core::timetable::station_key_of(field(c_next), 0).0);
        // "07:45" (past 24 after midnight)
        let t = field(c_time);
        let minute = if t.matches(':').count() == 1 { time::parse_hms(&format!("{t}:00")) } else { time::parse_hms(t) }.map(|s| s / 60);
        let (line, Some(load), Some(minute)) = (field(c_line), load, minute) else { continue };
        if here.is_empty() || next.is_empty() || line.is_empty() {
            continue;
        }
        let key = (intern(&mut out.stations, here), intern(&mut out.lines, line.to_string()), day);
        let next = intern(&mut out.stations, next);
        out.deps.entry(key).or_default().push(Dep { minute, next, second: load.min(3) });
        out.rows += 1;
    }
    anyhow::ensure!(out.rows > 0, "{}: no row with a load", file.display());
    for v in out.deps.values_mut() {
        v.sort_by_key(|d| d.minute);
    }
    Ok(out)
}

// ------------------------------------------------------------------ loading

/// The occupancy inputs of the regions the timetable has feeds of.
fn inputs(app: &App) -> Vec<(&'static region::Region, &'static Source)> {
    region::ALL
        .iter()
        .copied()
        .filter(|r| r.features.contains(&region::feature::OCCUPANCY) && app.tt.feeds.iter().any(|f| r.feeds.iter().any(|s| s.id == f.id)))
        .flat_map(|r| r.occupancy.iter().map(move |s| (r, s)))
        .collect()
}

fn mtime(p: &Path) -> Option<SystemTime> {
    std::fs::metadata(p).and_then(|m| m.modified()).ok()
}

/// When an input last changed: its file's time, or a folder's newest file's.
fn changed(p: &Path) -> Option<SystemTime> {
    match std::fs::read_dir(p) {
        Ok(d) => d.filter_map(|e| e.ok().and_then(|e| mtime(&e.path()))).max(),
        Err(_) => mtime(p),
    }
}

/// Puts `data` in `app` as input `source` of `region`, in place of what was loaded from it.
pub fn put(app: &App, region: &'static region::Region, source: &'static Source, data: Data) {
    let mut now = app.occupancy.write();
    let mut inputs: Vec<Arc<Loaded>> = now.inputs.iter().filter(|l| !std::ptr::eq(l.source, source)).cloned().collect();
    inputs.push(Arc::new(Loaded { region: region.id, source, data }));
    inputs.sort_by_key(|l| region::ALL.iter().flat_map(|r| r.occupancy.iter()).position(|s| std::ptr::eq(s, l.source)));
    *now = Arc::new(Forecast { inputs });
}

/// Reads input `source` of `region` into `app`. One that cannot be read leaves what was loaded from it before.
fn load(app: &App, region: &'static region::Region, source: &'static Source) {
    let path = app.data_dir.join(source.path);
    let t0 = std::time::Instant::now();
    let data = match source.format {
        // from yesterday (a trip after midnight runs on yesterday's service day) to the timetable's end
        "otd-occupancy" => read_trains(&path, time::from_unix(crate::moment::now_unix()).0 - 1, app.tt.end_date()).map(Data::Trains),
        "mvv-load" => read_lines(&path).map(Data::Lines),
        other => Err(anyhow::anyhow!("no reader for format {other:?}")),
    };
    match data {
        Ok(data) => {
            let what = match &data {
                Data::Trains(f) => {
                    let (a, b) = f.days.unwrap_or_default();
                    format!("{} trains, {} sections, {} to {}", f.trains.len(), f.calls.len(), time::fmt_date(a), time::fmt_date(b))
                }
                Data::Lines(f) => format!("{} rows, {} stations, {} lines; {}", f.rows, f.stations.len(), f.lines.len(), f.source),
            };
            eprintln!("occupancy: {}: {what} ({:.1} s)", source.id, t0.elapsed().as_secs_f32());
            put(app, region, source, data);
        }
        Err(e) => eprintln!("occupancy: cannot read {}: {e}; keeping what there is", path.display()),
    }
}

/// Load the forecast once, now, as [`start`] does first (`kante features`: what GetMeta would list).
pub fn load_now(app: &App) {
    for (r, s) in inputs(app) {
        if app.data_dir.join(s.path).exists() {
            load(app, r, s);
        }
    }
}

/// Load the forecast now, and each input again whenever it changes.
pub fn start(app: Arc<App>) {
    let inputs = inputs(&app);
    if inputs.is_empty() {
        return;
    }
    std::thread::Builder::new()
        .name("occupancy".into())
        .spawn(move || {
            // when each was last read (one that cannot be read is not tried again until it changes, and what was
            // loaded from it before stays)
            let mut read_at = vec![None; inputs.len()];
            loop {
                for (i, &(r, s)) in inputs.iter().enumerate() {
                    if let Some(m) = changed(&app.data_dir.join(s.path)).filter(|&m| read_at[i] != Some(m)) {
                        read_at[i] = Some(m);
                        load(&app, r, s);
                    }
                }
                std::thread::sleep(std::time::Duration::from_secs(600));
            }
        })
        .expect("spawn occupancy thread");
}

#[cfg(test)]
mod tests {
    use super::*;

    fn day(json: &str) -> Trains {
        let mut f = Trains::default();
        add(&mut f, serde_json::from_str(json).unwrap()).unwrap();
        f
    }

    #[test]
    fn sections_match_by_station_and_time_across_midnight() {
        let f = day(
            r#"{"operatorRef":"11","opDate":"2026-12-10","trains":[
              {"trainNumber":"466","journeyRef":"null","sections":[
                {"departureDayShift":-1,"departureStationId":"8100003","departureTime":"21:40:00","expectedDepartureOccupancies":[{"fareClass":"firstClass","occupancyLevel":"unknown"},{"fareClass":"secondClass","occupancyLevel":"unknown"}]},
                {"departureDayShift":0,"departureStationId":"8509411","departureTime":"07:49:06","expectedDepartureOccupancies":[{"fareClass":"firstClass","occupancyLevel":"manySeatsAvailable"},{"fareClass":"secondClass","occupancyLevel":"standingRoomOnly"}]}]},
              {"trainNumber":"2509","sections":[
                {"departureDayShift":0,"departureStationId":"8507000","departureTime":"08:00:00","expectedDepartureOccupancies":[{"fareClass":"firstClass","occupancyLevel":"fewSeatsAvailable"},{"fareClass":"secondClass","occupancyLevel":"fewSeatsAvailable"}]},
                {"departureDayShift":1,"departureStationId":"8503000","departureTime":"00:10:00","expectedDepartureOccupancies":[{"fareClass":"secondClass","occupancyLevel":"manySeatsAvailable"}]}]}]}"#,
        );
        let d = time::parse_date("2026-12-10").unwrap();
        assert_eq!(f.at(11, d, 2509, 8507000, 8 * 3600), Some((2, 2)));
        // a minute off (the timetable's whole minutes) is the same call; another station or operator is not
        assert_eq!(f.at(11, d, 2509, 8507000, 8 * 3600 + 60), Some((2, 2)));
        assert_eq!(f.at(11, d, 2509, 8503000, 8 * 3600), None);
        assert_eq!(f.at(33, d, 2509, 8507000, 8 * 3600), None);
        // after midnight, on the same service day
        assert_eq!(f.at(11, d, 2509, 8503000, DAY + 600), Some((0, 1)));
        // a night train the timetable has on the day it set off: 07:49 in Buchs is 31:49 of the day before
        assert_eq!(f.at(11, d - 1, 466, 8509411, DAY + 7 * 3600 + 49 * 60), Some((1, 3)));
        // only unknown levels: none
        assert_eq!(f.at(11, d - 1, 466, 8100003, 21 * 3600 + 40 * 60), None);
        assert_eq!(f.days, Some((d, d)));
    }

    /// An `mvv-load` folder of these rows (after the file's header), Latin-1 as MVV publishes it.
    fn lines(rows: &[&str]) -> Lines {
        let dir = std::env::temp_dir().join(format!("kante-occ-{}-{}", std::process::id(), rows.len()));
        std::fs::create_dir_all(&dir).unwrap();
        let head = "Tagtyp;Jahreszeitschicht;Betriebszweig;Linie;Ergänzung;Richtung;AbZeit Soll;HstIndex;Hst;Global ID;HstName;AnZeit Soll;Nach_Hst;Nach_Global ID;Nach_HstName;Auslastung";
        let text: String = std::iter::once(head).chain(rows.iter().copied()).map(|l| format!("{l}\r\n")).collect();
        std::fs::write(dir.join("load.csv"), text.chars().map(|c| c as u32 as u8).collect::<Vec<u8>>()).unwrap();
        std::fs::write(dir.join("SOURCE"), "load.csv, as of 2026-03-01, retrieved 2026-12-15\n").unwrap();
        let l = read_lines(&dir).unwrap();
        std::fs::remove_dir_all(&dir).ok();
        l
    }

    const ROWS: &[&str] = &[
        "MFS;S;0;210;;1;07:45;1;2235;de:09184:2235;Ottobrunn, Jahnstraße;07:46;2236;de:09184:2236;Ottobrunn, Bahnhofstraße;2,0",
        "MFS;S;0;210;;1;07:46;2;2236;de:09184:2236;Ottobrunn, Bahnhofstraße;07:47;2189;de:09184:2189;Ottobrunn, Alte Landstraße;4,0",
        // the last stop, and a row without a load: left out
        "MFS;S;0;210;;1;07:52;5;1010;de:09162:1010;Neuperlach Süd;07:52;0;;;1,0",
        "MFS;S;0;210;;1;07:55;1;2235;de:09184:2235;Ottobrunn, Jahnstraße;07:56;2236;de:09184:2236;Ottobrunn, Bahnhofstraße;",
        "Sa;G;0;210;;1;07:45;1;2235;de:09184:2235;Ottobrunn, Jahnstraße;07:46;2236;de:09184:2236;Ottobrunn, Bahnhofstraße;1,0",
        // two a minute apart to different next stops; a "V" row with a quay's id (four fields)
        "MFS;S;0;210;;1;08:00;1;2235;de:09184:2235;Ottobrunn, Jahnstraße;08:01;9999;de:09184:9999;Elsewhere;3,0",
        "MFS;S;0;210;V;1;08:01;1;2235;de:09184:2235:1;Ottobrunn, Jahnstraße;08:02;2236;de:09184:2236;Ottobrunn, Bahnhofstraße;1,0",
    ];

    /// A bus takes the load of its line's row at the station it leaves, on its day type, within two minutes; one to
    /// the same next stop first. The four levels are three, in second class.
    #[test]
    fn bus_loads_by_line_station_day_type_and_time() {
        let l = lines(ROWS);
        assert_eq!((l.rows, l.source.as_str()), (5, "load.csv, as of 2026-03-01, retrieved 2026-12-15"));
        let (a, b, c) = ("de:09184:2235", "de:09184:2236", "de:09184:2189");
        for (here, line, dt, hm, next, want, msg) in [
            (a, "210", DayType::SchoolDay, (7, 45), b, Some((0, 2)), "exact"),
            (a, "210", DayType::SchoolDay, (7, 47), b, Some((0, 2)), "two minutes off"),
            (a, "210", DayType::SchoolDay, (7, 48), b, None, "three minutes off"),
            (b, "210", DayType::SchoolDay, (7, 46), c, Some((0, 3)), "level 4 is the API's 3"),
            (a, "210", DayType::Saturday, (7, 45), b, Some((0, 1)), "Saturday"),
            (a, "210", DayType::HolidayWeekday, (7, 45), b, None, "holiday weekday"),
            (a, "210", DayType::SchoolDay, (8, 0), b, Some((0, 1)), "the row to the same next stop first"),
            (a, "210", DayType::SchoolDay, (8, 0), "de:1:1", Some((0, 3)), "else the nearest"),
            (a, "211", DayType::SchoolDay, (7, 45), b, None, "other line"),
            ("de:09162:1010", "210", DayType::SchoolDay, (7, 52), b, None, "last stop left out"),
        ] {
            assert_eq!(l.at(here, line, dt, hm.0 * 3600 + hm.1 * 60, next), want, "{msg}");
        }
    }

    /// The file's day types from the holidays where the station is.
    #[test]
    fn day_types_from_the_holidays_at_the_station() {
        use kante_core::holidays::{Area, Grid, Span};
        let pd = |s: &str| time::parse_date(s).unwrap();
        let sp = |from: &str, to: &str, kind| Span { from: pd(from), to: pd(to), kind };
        let h = Holidays {
            areas: vec![Area { code: "DE-BY".into(), country: "de".into(), name: "Bayern".into(), public: vec![sp("2027-01-06", "2027-01-06", Kind::All), sp("2027-08-15", "2027-08-15", Kind::Part)], school: vec![sp("2027-02-08", "2027-02-12", Kind::All), sp("2027-03-01", "2027-03-01", Kind::Part)] }],
            sets: vec![vec![], vec![0]],
            grid: Grid { west: 11.0, south: 48.0, step: 0.5, cols: 2, rows: 1, cells: vec![1, 0] },
            first: pd("2027-01-01"), last: pd("2027-12-31"), source: String::new(),
        };
        let at = |d: &str| day_type(&h, 48.1, 11.2, pd(d));
        assert_eq!(at("2027-01-12"), Some(DayType::SchoolDay), "a Tuesday");
        assert_eq!(at("2027-02-09"), Some(DayType::HolidayWeekday));
        assert_eq!(at("2027-01-16"), Some(DayType::Saturday));
        assert_eq!(at("2027-01-17"), Some(DayType::Sunday));
        assert_eq!(at("2027-01-06"), Some(DayType::Sunday), "a public holiday on a Wednesday");
        // a holiday in part of the area, or no area: no day type
        assert_eq!(at("2027-03-01"), None);
        assert_eq!(at("2027-08-15"), None);
        assert_eq!(day_type(&h, 48.1, 11.7, pd("2027-01-12")), None);
    }

    #[test]
    fn occupancy_is_queried_only_of_the_trip_s_own_region() {
        use kante_core::holidays::{Area, Grid};
        let d = time::parse_date("2026-12-10").unwrap();
        let mut tb = crate::state::testutil::Tt::new(d - 1, 5, &["ch", "delfi", "oebb"]);
        let st0 = tb.station("st0", "Bern", 46.9488, 7.4391, 8507000, 0);
        let st1 = tb.station("st1", "Olten", 47.35, 7.90, 8500218, 0);
        let (s0, s1) = (tb.stop(st0, "s0", "", 46.9488, 7.4391, 0), tb.stop(st1, "s1", "", 47.35, 7.90, 0));
        for k in ["de:09184:2235", "de:09184:2236"] {
            tb.tt.station_keys.push(k);
        }
        // Agency 0: Swiss SBB "11"; Agency 1: colliding numeric "11" in DE; Agency 2: non-numeric "DB-Fernverkehr" in DE; Agency 3: "oebb:81" in AT
        let (a0, a1, a2, a3) = (tb.agency("11", "SBB"), tb.agency("11", "DE-11"), tb.agency("DB-Fernverkehr", "DB"), tb.agency("oebb:81", "OeBB"));
        let times = [8 * 3600, 8 * 3600, 8 * 3600 + 1800, 8 * 3600 + 1800];
        for (ag, nm, cat, mode, tid, sn, feed) in [
            (a0, "IC 1", "IC", Mode::Rail, "ch-t0", "2509", 0), (a1, "ICE 1", "ICE", Mode::Rail, "delfi:t1", "2509", 1),
            (a2, "ICE 2", "ICE", Mode::Rail, "delfi:t2", "2509", 1), (a3, "RJ 1", "RJ", Mode::Rail, "oebb:t3", "2509", 2),
            (a1, "210", "", Mode::Bus, "delfi:t4", "", 1),
        ] {
            let ln = tb.line(ag, nm, cat, mode);
            tb.trip(ln, &[s0, s1], &[], tid, sn, "Olten", &times, feed);
        }
        let mut app = App::bare(tb.finish());
        let f = day(r#"{"operatorRef":"11","opDate":"2026-12-10","trains":[{"trainNumber":"2509","sections":[{"departureDayShift":0,"departureStationId":"8507000","departureTime":"08:00:00","expectedDepartureOccupancies":[{"fareClass":"firstClass","occupancyLevel":"fewSeatsAvailable"},{"fareClass":"secondClass","occupancyLevel":"manySeatsAvailable"}]}]}]}"#);
        put(&app, &region::CH, &region::CH.occupancy[0], Data::Trains(f));
        assert_eq!(app.occupancy_at(0, d, 0), Some((2, 1)), "Swiss trip gets occupancy");
        assert_eq!(app.occupancy_at(1, d, 0), None, "German trip with colliding numeric agency 11 must not query Swiss occupancy");
        assert_eq!(app.occupancy_at(2, d, 0), None, "German trip with non-numeric agency returns None");
        assert_eq!(app.occupancy_at(3, d, 0), None, "Austrian trip must not query Swiss occupancy");
        assert_eq!(app.occupancy_at(4, d, 0), None, "a German bus without MVV's loads");
        let regions = |app: &App| crate::api::regions_of(&app.tt, &crate::api::features(app), Some(app));
        let has = |app: &App, id: &str| regions(app).iter().find(|r| r.id == id).is_some_and(|r| r.features.contains(&region::feature::OCCUPANCY));
        assert!(has(&app, "ch") && !has(&app, "de") && !has(&app, "at"));
        let credit = region::DE.occupancy[0].credit;
        assert!(!regions(&app).iter().any(|r| r.attribution.iter().any(|a| a.starts_with(credit))), "not credited while not loaded");

        // MVV's loads: its bus leaving at 08:00 (here at the stations of the test's timetable), on a school day by the
        // holidays where it leaves
        put(&app, &region::DE, &region::DE.occupancy[0], Data::Lines(lines(&ROWS[5..])));
        assert_eq!(app.occupancy_at(4, d, 0), None, "without the holidays, no day type");
        app.holidays = Some(Holidays { areas: vec![Area { code: "DE-BY".into(), country: "de".into(), name: "Bayern".into(), public: vec![], school: vec![] }], sets: vec![vec![], vec![0]], grid: Grid { west: 7.0, south: 46.0, step: 2.0, cols: 1, rows: 1, cells: vec![1] }, first: d - 30, last: d + 30, source: String::new() });
        assert_eq!(app.occupancy_at(4, d, 0), Some((0, 1)), "a German bus of MVV's line");
        assert_eq!(app.occupancy_at(4, d, 1), None, "not from its last stop");
        assert_eq!(app.occupancy_at(1, d, 0), None, "a German train: not a bus");
        assert_eq!(app.occupancy_at(0, d, 0), Some((2, 1)), "the Swiss trip still has its own");
        assert!(has(&app, "ch") && has(&app, "de") && !has(&app, "at"));
        let de = regions(&app).into_iter().find(|r| r.id == "de").unwrap();
        assert!(de.attribution.contains(&format!("{credit} (load.csv, as of 2026-03-01, retrieved 2026-12-15)")), "{:?}", de.attribution);
    }
}
