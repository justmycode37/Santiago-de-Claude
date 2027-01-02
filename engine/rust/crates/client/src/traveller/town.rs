//! A made-up valley with its timetable, and where its vehicles really are. The engine that answers on it is the one of the apps.
use crate::session::{Core, Fault, Source};
use crate::{base, pb, Answer, Engine};
use kante_answer::{file, overlay::Overlay, App};
use kante_core::{util::time, *};
use std::collections::BTreeMap;
use std::sync::Arc;

pub const RELEASE: &str = "00000000000000aa";
const DAY: time::Date = 20_816; // (29 December 2026)
/// Metres to the east and to the north.
pub type Spot = [f64; 2];
pub const HOME: Spot = [-250., 120.];
pub const GOAL: Spot = [23_200., 250.];

/// The tram from Dorf to Brugg, the train on from there beside it, and a slower bus over the hill all the way.
const STOPS: [(&str, Spot); 7] = [
    ("Dorf", [0., 0.]),
    ("Mühle", [1_500., 0.]),
    ("Brugg Tram", [3_000., 0.]),
    ("Brugg Gleis 3", [3_080., 60.]),
    ("Mitte", [13_000., 60.]),
    ("Stadt", [23_000., 60.]),
    ("Pass", [13_000., 3_000.]),
];
struct Route(&'static str, Mode, &'static [StopIdx], &'static [i32], i32, i32);
/// The name, the kind, its stops and the minutes to them, and when in the hour the first one leaves, and how often (min).
const ROUTES: [Route; 3] = [
    Route("T1", Mode::Tram, &[0, 1, 2], &[0, 3, 6], 0, 10),
    Route("IR", Mode::Rail, &[3, 4, 5], &[0, 8, 16], 12, 30),
    Route("B2", Mode::Bus, &[0, 2, 6, 5], &[0, 12, 32, 52], 12, 15),
];

/// Seconds since 1970, for a time of that day.
pub fn at(h: i64, m: i64) -> i64 {
    time::to_unix(DAY, (h * 3600 + m * 60) as i32)
}
pub fn place(p: Spot) -> [f64; 2] {
    let p = LatLon::from_xy(p[0] as f32, p[1] as f32);
    [p.lat as f64 * 1e-7, p.lon as f64 * 1e-7]
}
pub fn coord(p: [f64; 2]) -> pb::Coord {
    let p = LatLon::from_deg(p[0], p[1]);
    pb::Coord { lat_e7: p.lat, lon_e7: p.lon }
}
pub fn spot(p: [f64; 2]) -> Spot {
    let p = LatLon::from_deg(p[0], p[1]);
    let (o, e, n) = (LatLon::from_xy(0., 0.), LatLon::from_xy(1_000., 0.), LatLon::from_xy(0., 1_000.));
    let per = |a: i32, zero: i32, k: i32| f64::from(a - zero) / f64::from(k - zero) * 1_000.;
    [per(p.lon, o.lon, e.lon), per(p.lat, o.lat, n.lat)]
}
pub fn apart(a: Spot, b: Spot) -> f64 {
    (a[0] - b[0]).hypot(a[1] - b[1])
}
pub fn between(a: Spot, b: Spot, k: f64) -> Spot {
    [a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k]
}

fn timetable() -> Timetable {
    let mut tt = Timetable { start_date: DAY - 1, n_days: 3, service_words: 1, ..Default::default() };
    tt.strings.push(String::new());
    tt.agencies.push(Agency { gtfs_id: "a".into(), name: "A".into() });
    tt.service_bits.push(0b111);
    for (i, (name, p)) in STOPS.iter().enumerate() {
        let (pos, id) = (LatLon::from_xy(p[0] as f32, p[1] as f32), i as u32);
        tt.stations.push(Station {
            gtfs_id: name.to_string(),
            name: name.to_string(),
            pos,
            didok: 0,
            stops: vec![id],
            weight: 1,
            modes: 0,
        });
        tt.stops.push(Stop {
            gtfs_id: format!("{name}:0"),
            sloid: String::new(),
            station: id,
            pos,
            label: String::new(),
            sectors: String::new(),
            precision: Precision::Edge,
            compass: -1,
            access: QuayAccess::Unknown,
            modes: 0,
        });
    }
    let (mut times, mut by_stop) = (Vec::new(), vec![Vec::new(); STOPS.len()]);
    for (p, Route(name, mode, stops, minutes, first, every)) in ROUTES.iter().enumerate() {
        tt.lines.push(Line {
            gtfs_route_id: name.to_string(),
            name: name.to_string(),
            category: name.to_string(),
            mode: *mode,
            route_type: 0,
            agency: 0,
        });
        let starts: Vec<i32> = (6 * 60 + first..20 * 60).step_by(*every as usize).collect();
        tt.patterns.push(Pattern {
            line: p as u32,
            stops_off: tt.pattern_stops.len() as u32,
            n_stops: stops.len() as u16,
            trips_off: tt.trips.len() as u32,
            n_trips: starts.len() as u32,
        });
        tt.pattern_stops.extend(*stops);
        tt.pattern_flags.extend(&vec![0; stops.len()]);
        for (i, &s) in stops.iter().enumerate() {
            by_stop[s as usize].push((p as u32, i as u16));
            tt.stops[s as usize].modes |= mode.bit();
            tt.stations[s as usize].modes |= mode.bit();
        }
        for start in starts {
            tt.strings.push(format!("{name}-{start}"));
            let gtfs_id = tt.strings.len() as u32 - 1;
            tt.trips.push(Trip {
                pattern: p as u32,
                service: 0,
                headsign: 0,
                short_name: 0,
                gtfs_id,
                sjyid: 0,
                flags: 0,
                headway_s: 0,
                pad: 0,
            });
            times.extend(minutes.iter().flat_map(|m| [(start + m) * 60; 2]));
        }
    }
    tt.set_times(&times);
    tt.stop_pattern_off.push(0);
    for of in by_stop {
        tt.stop_patterns.extend(of);
        tt.stop_pattern_off.push(tt.stop_patterns.len() as u32);
    }
    tt
}

/// Between the tram's and the train's platform, both ways.
fn paths() -> Footpaths {
    let mut p = Footpaths { off: vec![0].into(), ..Default::default() };
    for s in 0..STOPS.len() as u32 {
        if let Some(to) = [(2, 3), (3, 2)].into_iter().find(|w| w.0 == s).map(|w| w.1) {
            p.edges.push(FootpathEdge { to, var_m: 100, fix_s: 20 });
        }
        p.off.push(p.edges.len() as u32);
    }
    p
}

impl Core for Engine {
    fn ask(&mut self, method: &str, request: &[u8], lines: bool) -> Result<Answer, Fault> {
        Engine::ask_with(self, method, request, lines).map_err(failed)
    }
    fn estimate(&mut self, request: &[u8], lines: bool) -> Result<Answer, Fault> {
        Engine::estimate(self, request, lines).map_err(failed)
    }
    fn add(&mut self, name: &str, data: Option<&[u8]>) -> Result<(), Fault> {
        Engine::add(self, name, data).map_err(failed)
    }
    fn live(&mut self, data: Option<&[u8]>, now_s: Option<i64>) -> Result<(), Fault> {
        Engine::live(self, data, now_s).map_err(failed)
    }
    fn give_up(&mut self) {
        Engine::give_up(self);
    }
    fn rest(&mut self) -> Result<(), Fault> {
        Engine::rest(self);
        Ok(())
    }
    fn is_over(&self) -> bool {
        Engine::is_over(self)
    }
}
fn failed(e: anyhow::Error) -> Fault {
    Fault::Failed(format!("{e:#}"))
}
pub struct Files;
impl Source for Files {
    type Core = Engine;
    fn open(&mut self, _: &str, base: Option<&[u8]>) -> Result<Option<Engine>, Fault> {
        base.map(|_| engine().map_err(failed)).transpose()
    }
    fn forget(&mut self, _: &str) {}
}
pub fn engine() -> anyhow::Result<Engine> {
    let tt = timetable();
    let map = base::Map {
        cells: Vec::new(),
        lifts: Default::default(),
        walk_bbox: BBox::empty(),
        walks_abroad: false,
        trips: tt.trips_fingerprint(),
        near: None,
        text: None,
    };
    let links = kante_answer::state::StopLinks {
        links: vec![crate::tests::no_link(); tt.stops.len()].into(),
        side_strings: Default::default(),
    };
    Engine::of(
        1,
        base::Base {
            indexes: Some((kante_raptor::Router::new(std::sync::Arc::new(tt.clone())).bounds(), Default::default())),
            map,
            tt,
            links,
            paths: paths(),
            shapes: Default::default(),
        },
    )
}

/// How late each trip is, or that it does not run, by its id.
#[derive(Clone, Copy, Default)]
pub struct Late {
    pub s: i32,
    pub cancelled: bool,
}
struct View(Vec<(time::Date, TripIdx, TripLive)>, i32);
impl LiveView for View {
    fn trip(&self, date: time::Date, trip: TripIdx) -> Option<&TripLive> {
        self.0.iter().find(|t| (t.0, t.1) == (date, trip)).map(|t| &t.2)
    }
    fn max_delay(&self) -> i32 {
        self.1
    }
    fn for_each_trip(&self, f: &mut dyn FnMut(time::Date, TripIdx, &TripLive)) -> bool {
        self.0.iter().for_each(|(d, t, l)| f(*d, *t, l));
        true
    }
}

pub struct Town {
    server: App,
    trips: u64,
    pub late: BTreeMap<String, Late>,
}
impl Town {
    pub fn new() -> Self {
        let tt = Arc::new(timetable());
        let trips = tt.trips_fingerprint();
        Self { server: App::new(tt.clone(), kante_raptor::Router::new(tt), true), trips, late: BTreeMap::new() }
    }
    fn trip(&self, id: &str) -> TripIdx {
        let tt = &self.server.tt;
        (0..tt.trips.len() as TripIdx).find(|&t| tt.trip_gtfs_id(t) == id).expect("a trip of the valley")
    }
    /// Its stops, and when it really is there (s).
    pub fn calls(&self, id: &str) -> Vec<(Spot, i64)> {
        let (tt, t) = (&self.server.tt, self.trip(id));
        let late = self.late.get(id).copied().unwrap_or_default();
        let stops = tt.pattern_stops(tt.trips[t as usize].pattern).iter();
        let when = |i| time::to_unix(DAY, tt.dep(t, i) + late.s);
        stops.enumerate().map(|(i, &s)| (STOPS[s as usize].1, when(i))).collect()
    }
    pub fn vehicle(&self, id: &str, now_s: f64) -> Spot {
        let calls = self.calls(id);
        let on = calls.windows(2).find(|w| now_s < w[1].1 as f64);
        on.map_or(calls[calls.len() - 1].0, |w| {
            between(w[0].0, w[1].0, ((now_s - w[0].1 as f64) / (w[1].1 - w[0].1) as f64).max(0.))
        })
    }
    /// Each of them that runs about now, for who gets on whatever comes.
    pub fn trips(&self) -> Vec<String> {
        let tt = &self.server.tt;
        (0..tt.trips.len() as TripIdx).map(|t| tt.trip_gtfs_id(t).into_owned()).collect()
    }
    /// What the server tells of all that is not as planned.
    pub fn feed(&self, now: i64) -> Vec<u8> {
        let of = |(id, late): (&String, &Late)| {
            let calls = self.calls(id);
            let mut l = TripLive::uniform(calls.len(), late.s);
            (l.updated_at, l.cancelled, l.sources) = (now, late.cancelled, SOURCE_SIRI_ET);
            (l.first_live, l.observed_kind) = (0, OBSERVED_DEP);
            l.observed_pos = calls.iter().rposition(|c| c.1 <= now).map_or(-1, |i| i as i16);
            (DAY, self.trip(id), l)
        };
        let most = self.late.values().map(|l| l.s).max().unwrap_or(0);
        {
            let mut live = self.server.live.write();
            live.view = Some(Arc::new(View(self.late.iter().map(of).collect(), most)));
            (live.siri_at, live.gtfs_at) = (Some(now), Some(now));
        }
        file::write_one(0, &Overlay::of(&self.server, self.trips)).unwrap()
    }
}
