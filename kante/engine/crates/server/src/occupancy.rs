//! How full the trains are expected to be: opentransportdata.swiss's occupancy forecast ("Occupancy Forecast", JSON
//! variant; https://opentransportdata.swiss/en/cookbook/occupancy-forecast/), per class and per section between two
//! stops, for SBB, BLS, Thurbo, SOB and zb, today and about three months ahead.
//!
//! File: `<data>/occupancy/occupancy.zip`, the dataset's daily ZIP as published (`YYYY-MM-DD/operator-NN.json`, one
//! file per operating day and operator). Fetched by `kante/scripts/fetch-data.sh --occupancy` (daily on the hosted
//! engine: `deploy/refresh-data.sh`). Missing file: no forecast, and GetMeta does not list "occupancy". A changed
//! file is picked up within ten minutes; one that cannot be read leaves the forecast loaded before.
//!
//! A section is matched to the timetable's call by operator (the dataset's `operatorRef` is the timetable's
//! `agency_id`), train number, the station it leaves (UIC number) and the time it leaves. The dataset's operating
//! day is the day the train runs in Switzerland: a night train from abroad has its first sections on the day before
//! (`departureDayShift` -1), where the timetable has the whole trip on the day it set off, so the day before and
//! after are tried too.

use crate::state::App;
use kante_core::time::{self, Date, Secs, DAY};
use kante_core::TripIdx;
use parking_lot::RwLock;
use rustc_hash::FxHashMap;
use serde::Deserialize;
use std::io::Read;
use std::path::Path;
use std::sync::Arc;
use std::time::SystemTime;

/// The forecast's three levels, as the API has them (`OccupancyLevel`): 1 low, 2 medium, 3 high; 0 not known.
pub type Level = u8;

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
pub struct Forecast {
    /// (operator, operating day, train number) → its calls, `calls[off .. off + len]`.
    trains: FxHashMap<(u32, Date, u32), (u32, u32)>,
    calls: Vec<Call>,
    /// Days that have a forecast, first and last.
    pub days: Option<(Date, Date)>,
}

impl Forecast {
    /// A forecast is loaded (GetMeta's "occupancy").
    pub fn loaded(&self) -> bool {
        !self.trains.is_empty()
    }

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
    /// The forecast for `trip` on `date` from the call at `pos` on (None: no forecast, a trip of a feed whose region
    /// has none, or the last stop).
    pub fn occupancy_at(&self, trip: TripIdx, date: Date, pos: usize) -> Option<(Level, Level)> {
        if !self.feed_has(self.tt.trip_feed(trip), kante_core::region::feature::OCCUPANCY) {
            return None;
        }
        let f = self.occupancy.read().clone();
        if !f.loaded() {
            return None;
        }
        let tt = &self.tt;
        let t = &tt.trips[trip as usize];
        let stops = tt.pattern_stops(t.pattern);
        if pos + 1 >= stops.len() {
            return None;
        }
        let number = tt.str(t.short_name).parse::<u32>().ok()?;
        let agency = tt.trip_line(trip).agency;
        if (agency as usize) >= tt.agencies.len() {
            return None;
        }
        let operator = tt.agency_gtfs_id(agency).parse::<u32>().ok()?;
        let uic = tt.stations[tt.stops[stops[pos] as usize].station as usize].didok;
        if uic == 0 {
            return None;
        }
        f.at(operator, date, number, uic, tt.dep(trip, pos))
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
fn add(out: &mut Forecast, f: File) -> Option<()> {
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
fn read(path: &Path, from: Date, to: Date) -> anyhow::Result<Forecast> {
    let mut zip = zip::ZipArchive::new(std::io::BufReader::new(std::fs::File::open(path)?))?;
    let mut out = Forecast::default();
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
    anyhow::ensure!(out.loaded(), "no forecast for {} to {}", time::fmt_date(from), time::fmt_date(to));
    out.calls.shrink_to_fit();
    out.trains.shrink_to_fit();
    Ok(out)
}

fn mtime(p: &Path) -> Option<SystemTime> {
    std::fs::metadata(p).and_then(|m| m.modified()).ok()
}

fn path_of(app: &App) -> std::path::PathBuf {
    app.data_dir.join("occupancy").join("occupancy.zip")
}

/// Read the forecast into `app`, from yesterday (a trip after midnight runs on yesterday's service day) to the
/// timetable's end. One that cannot be read leaves the forecast loaded before.
fn load(app: &App, path: &Path) {
    let today = time::from_unix(crate::moment::now_unix()).0;
    let t0 = std::time::Instant::now();
    match read(path, today - 1, app.tt.end_date()) {
        Ok(f) => {
            let (a, b) = f.days.unwrap_or_default();
            eprintln!(
                "occupancy: {} trains, {} sections, {} to {} ({:.1} s)",
                f.trains.len(),
                f.calls.len(),
                time::fmt_date(a),
                time::fmt_date(b),
                t0.elapsed().as_secs_f32()
            );
            *app.occupancy.write() = Arc::new(f);
        }
        Err(e) => eprintln!("occupancy: cannot read {}: {e}; keeping the forecast there is", path.display()),
    }
}

/// Load the forecast once, now, as [`start`] does first (`kante features`: what GetMeta would list).
pub fn load_now(app: &App) {
    if !app.any_feed_has(kante_core::region::feature::OCCUPANCY) {
        return;
    }
    let path = path_of(app);
    if path.exists() {
        load(app, &path);
    }
}

/// Load the forecast now, and again whenever the file changes.
pub fn start(app: Arc<App>) {
    if !app.any_feed_has(kante_core::region::feature::OCCUPANCY) {
        return;
    }
    let path = path_of(&app);
    std::thread::Builder::new()
        .name("occupancy".into())
        .spawn(move || {
            // the file's modification time when it was last read (a file that cannot be read is not tried again
            // until it changes, and the forecast loaded before stays)
            let mut read_at: Option<SystemTime> = None;
            loop {
                if let Some(m) = mtime(&path).filter(|&m| read_at != Some(m)) {
                    read_at = Some(m);
                    load(&app, &path);
                }
                std::thread::sleep(std::time::Duration::from_secs(600));
            }
        })
        .expect("spawn occupancy thread");
}

#[cfg(test)]
mod tests {
    use super::*;

    fn day(json: &str) -> Forecast {
        let mut f = Forecast::default();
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

    #[test]
    fn occupancy_is_queried_only_for_swiss_feed_trips() {
        use kante_core::flat::Strs;
        use kante_core::geo::LatLon;
        use kante_core::*;
        let d = time::parse_date("2026-12-10").unwrap();
        let mut tt = Timetable { start_date: d - 1, n_days: 5, ..Default::default() };
        tt.feeds = vec![
            Feed { id: "ch".into(), name: "CH".into(), start_date: d - 1, end_date: d + 3, ..Default::default() },
            Feed { id: "delfi".into(), name: "DE".into(), start_date: d - 1, end_date: d + 3, ..Default::default() },
            Feed { id: "oebb".into(), name: "AT".into(), start_date: d - 1, end_date: d + 3, ..Default::default() },
        ];
        let mut ms = Strs::new();
        ms.push("");
        let mut push_meta = |s: &str| -> u32 {
            let i = ms.len() as u32;
            ms.push(s);
            i
        };
        let mut ts = Strs::new();
        ts.push("");
        let mut push_str = |s: &str| -> u32 {
            let i = ts.len() as u32;
            ts.push(s);
            i
        };
        tt.stations = vec![
            Station { gtfs_id: push_meta("st0"), name: push_meta("Bern"), pos: LatLon::from_deg(46.9488, 7.4391), didok: 8507000, weight: 1, modes: Mode::Rail.bit(), pad: 0 },
            Station { gtfs_id: push_meta("st1"), name: push_meta("Olten"), pos: LatLon::from_deg(47.35, 7.90), didok: 8500218, weight: 1, modes: Mode::Rail.bit(), pad: 0 },
        ]
        .into();
        tt.stops = vec![
            Stop { gtfs_id: push_meta("s0"), sloid: 0, station: 0, pos: LatLon::from_deg(46.9488, 7.4391), label: 0, sectors: 0, compass: -1, modes: Mode::Rail.bit(), precision: Precision::Edge, access: QuayAccess::Unknown, pad: [0; 2] },
            Stop { gtfs_id: push_meta("s1"), sloid: 0, station: 1, pos: LatLon::from_deg(47.35, 7.90), label: 0, sectors: 0, compass: -1, modes: Mode::Rail.bit(), precision: Precision::Edge, access: QuayAccess::Unknown, pad: [0; 2] },
        ]
        .into();
        tt.station_stops_off = vec![0u32, 1, 2].into();
        tt.station_stops = vec![0u32, 1].into();
        // Agency 0: Swiss SBB "11"; Agency 1: colliding numeric "11" in DE; Agency 2: non-numeric "DB-Fernverkehr" in DE; Agency 3: "oebb:81" in AT
        tt.agencies = vec![
            Agency { gtfs_id: push_meta("11"), name: push_meta("SBB") },
            Agency { gtfs_id: push_meta("11"), name: push_meta("DE-11") },
            Agency { gtfs_id: push_meta("DB-Fernverkehr"), name: push_meta("DB") },
            Agency { gtfs_id: push_meta("oebb:81"), name: push_meta("OeBB") },
        ]
        .into();
        tt.lines = vec![
            Line { gtfs_route_id: push_meta("L0"), agency: 0, name: push_meta("IC 1"), category: push_meta("IC"), route_type: 100, mode: Mode::Rail, pad: 0 },
            Line { gtfs_route_id: push_meta("L1"), agency: 1, name: push_meta("ICE 1"), category: push_meta("ICE"), route_type: 100, mode: Mode::Rail, pad: 0 },
            Line { gtfs_route_id: push_meta("L2"), agency: 2, name: push_meta("ICE 2"), category: push_meta("ICE"), route_type: 100, mode: Mode::Rail, pad: 0 },
            Line { gtfs_route_id: push_meta("L3"), agency: 3, name: push_meta("RJ 1"), category: push_meta("RJ"), route_type: 100, mode: Mode::Rail, pad: 0 },
        ]
        .into();
        tt.service_bits = vec![u64::MAX].into();
        tt.patterns = vec![
            Pattern { line: 0, stops_off: 0, n_stops: 2, trips_off: 0, n_trips: 1, marks: 0 },
            Pattern { line: 1, stops_off: 2, n_stops: 2, trips_off: 1, n_trips: 1, marks: 0 },
            Pattern { line: 2, stops_off: 4, n_stops: 2, trips_off: 2, n_trips: 1, marks: 0 },
            Pattern { line: 3, stops_off: 6, n_stops: 2, trips_off: 3, n_trips: 1, marks: 0 },
        ]
        .into();
        tt.pattern_stops = vec![0u32, 1, 0, 1, 0, 1, 0, 1].into();
        tt.pattern_flags = vec![0u8; 8].into();
        tt.stop_pattern_off = vec![0u32, 4, 8].into();
        tt.stop_patterns = vec![
            StopPattern { pattern: 0, pos: 0, pad: 0 },
            StopPattern { pattern: 1, pos: 0, pad: 0 },
            StopPattern { pattern: 2, pos: 0, pad: 0 },
            StopPattern { pattern: 3, pos: 0, pad: 0 },
            StopPattern { pattern: 0, pos: 1, pad: 0 },
            StopPattern { pattern: 1, pos: 1, pad: 0 },
            StopPattern { pattern: 2, pos: 1, pad: 0 },
            StopPattern { pattern: 3, pos: 1, pad: 0 },
        ]
        .into();
        let dep = 8 * 3600;
        let arr = 8 * 3600 + 1800;
        tt.times = vec![0, 0, arr - dep, arr - dep].into();
        tt.trip_times = vec![TripTimes { off: 0, start: dep }; 4].into();
        tt.trips = vec![
            Trip { pattern: 0, service: 0, headsign: push_str("Olten"), short_name: push_str("2509"), gtfs_id: push_str("ch-t0"), sjyid: 0, flags: 0, feed: 0, headway_s: 0 },
            Trip { pattern: 1, service: 0, headsign: push_str("Olten"), short_name: push_str("2509"), gtfs_id: push_str("delfi:t1"), sjyid: 0, flags: 0, feed: 1, headway_s: 0 },
            Trip { pattern: 2, service: 0, headsign: push_str("Olten"), short_name: push_str("2509"), gtfs_id: push_str("delfi:t2"), sjyid: 0, flags: 0, feed: 1, headway_s: 0 },
            Trip { pattern: 3, service: 0, headsign: push_str("Olten"), short_name: push_str("2509"), gtfs_id: push_str("oebb:t3"), sjyid: 0, flags: 0, feed: 2, headway_s: 0 },
        ]
        .into();
        tt.meta_strings = ms;
        tt.strings = ts;

        let app = App::bare(tt);
        let f = day(
            r#"{"operatorRef":"11","opDate":"2026-12-10","trains":[
              {"trainNumber":"2509","sections":[
                {"departureDayShift":0,"departureStationId":"8507000","departureTime":"08:00:00","expectedDepartureOccupancies":[{"fareClass":"firstClass","occupancyLevel":"fewSeatsAvailable"},{"fareClass":"secondClass","occupancyLevel":"manySeatsAvailable"}]}]}]}"#,
        );
        *app.occupancy.write() = Arc::new(f);

        assert_eq!(app.occupancy_at(0, d, 0), Some((2, 1)), "Swiss trip gets occupancy");
        assert_eq!(app.occupancy_at(1, d, 0), None, "German trip with colliding numeric agency 11 must not query Swiss occupancy");
        assert_eq!(app.occupancy_at(2, d, 0), None, "German trip with non-numeric agency returns None");
        assert_eq!(app.occupancy_at(3, d, 0), None, "Austrian trip must not query Swiss occupancy");
    }
}
