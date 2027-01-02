//! Trains that leave from or arrive at another platform than planned today.
use super::*;
use pb::leg::Kind;

const M: Secs = 60;
const H: Secs = 3600;

struct Live(FxHashMap<(Date, TripIdx), TripLive>);
impl LiveView for Live {
    fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive> {
        self.0.get(&(date, trip))
    }
    fn max_delay(&self) -> Secs {
        0
    }
    fn for_each_trip(&self, f: &mut dyn FnMut(Date, TripIdx, &TripLive)) -> bool {
        self.0.iter().for_each(|(&(d, t), l)| f(d, t, l));
        true
    }
}

/// A line, where it stops, and its trips by the minute they are there.
type Runs = (Mode, String, Vec<StopIdx>, Vec<Vec<Secs>>);
/// Stations of one or more platforms, and one line for each trip.
#[derive(Default)]
struct Net {
    tt: Timetable,
    names: Vec<String>,
    patterns: Vec<Runs>,
    walks: Vec<(StopIdx, StopIdx, u16)>,
}
impl Net {
    fn station(&mut self, id: &str, stops: &[(&str, f64, f64)]) -> StopIdx {
        let first = self.tt.stops.len() as u32;
        let st = self.tt.stations.len() as u32;
        for (label, lat, lon) in stops {
            self.tt.stops.push(Stop {
                gtfs_id: format!("{id}:{label}"),
                sloid: format!("{id}:{label}"),
                station: st,
                pos: LatLon::from_deg(*lat, *lon),
                label: (*label).into(),
                sectors: String::new(),
                precision: Precision::Edge,
                compass: -1,
                access: QuayAccess::Unknown,
                modes: Mode::Rail.bit(),
            });
        }
        self.tt.stations.push(Station {
            gtfs_id: id.into(),
            name: id.into(),
            pos: LatLon::from_deg(stops[0].1, stops[0].2),
            didok: 0,
            stops: (first..first + stops.len() as u32).collect(),
            weight: 1,
            modes: Mode::Rail.bit(),
        });
        first
    }
    /// One line; each of its trips by the minute it is at each stop.
    fn line(&mut self, mode: Mode, name: &str, stops: &[StopIdx], trips: &[&[Secs]]) {
        self.patterns.push((mode, name.into(), stops.to_vec(), trips.iter().map(|t| t.to_vec()).collect()));
    }
    fn walk(&mut self, a: StopIdx, b: StopIdx, m: u16) {
        self.walks.extend([(a, b, m), (b, a, m)]);
    }
    fn app(mut self, date: Date) -> App {
        let tt = &mut self.tt;
        (tt.start_date, tt.n_days, tt.service_words) = (date - 1, 4, 1);
        tt.service_bits = vec![u64::MAX].into();
        tt.agencies = vec![Agency { gtfs_id: "11".into(), name: "SBB".into() }];
        let (mut stops, mut trips, mut times) = (Vec::new(), Vec::new(), Vec::new());
        self.names.push(String::new());
        for (p, (mode, name, at, all)) in self.patterns.iter().enumerate() {
            tt.lines.push(Line {
                gtfs_route_id: name.clone(),
                name: name.clone(),
                category: name.clone(),
                mode: *mode,
                route_type: 100,
                agency: 0,
            });
            tt.patterns.push(Pattern {
                line: p as u32,
                stops_off: stops.len() as u32,
                n_stops: at.len() as u16,
                trips_off: trips.len() as u32,
                n_trips: all.len() as u32,
            });
            stops.extend(at);
            for (n, t) in all.iter().enumerate() {
                self.names.push(format!("{name}#{n}"));
                trips.push(Trip {
                    pattern: p as u32,
                    service: 0,
                    headsign: 0,
                    short_name: 0,
                    gtfs_id: self.names.len() as u32 - 1,
                    sjyid: 0,
                    flags: 0,
                    headway_s: 0,
                    pad: 0,
                });
                times.extend(t.iter().flat_map(|m| [m * M, m * M]));
            }
        }
        tt.strings = self.names.iter().map(String::as_str).collect();
        tt.pattern_flags = vec![0u8; stops.len()].into();
        let (mut off, mut of_stop) = (vec![0u32], Vec::new());
        for s in 0..tt.stops.len() as u32 {
            for (p, (_, _, at, _)) in self.patterns.iter().enumerate() {
                of_stop.extend(at.iter().enumerate().filter(|x| *x.1 == s).map(|x| (p as u32, x.0 as u16)));
            }
            off.push(of_stop.len() as u32);
        }
        (tt.pattern_stops, tt.trips) = (stops.into(), trips.into());
        (tt.stop_pattern_off, tt.stop_patterns) = (off.into(), of_stop);
        tt.set_times(&times);
        let (mut fo, mut fe) = (vec![0u32], Vec::new());
        for s in 0..tt.stops.len() as u32 {
            let mut row: Vec<_> = self.walks.iter().filter(|w| w.0 == s).map(|w| (w.1, w.2)).collect();
            row.sort_unstable();
            fe.extend(row.into_iter().map(|(to, var_m)| FootpathEdge { to, var_m, fix_s: 0 }));
            fo.push(fe.len() as u32);
        }
        let mut app = App::bare(self.tt);
        app.fp_normal = Footpaths { off: fo.into(), edges: fe.into(), ..Default::default() };
        app
    }
}

fn day() -> Date {
    time::date_from_ymd(2027, 1, 5).unwrap()
}
fn st(id: &str) -> pb::PlaceRef {
    pb::PlaceRef { id: Some(format!("st:{id}")), ..Default::default() }
}
fn at(lat: f64, lon: f64) -> pb::PlaceRef {
    pb::PlaceRef {
        pos: Some(pb::Coord { lat_e7: (lat * 1e7) as i32, lon_e7: (lon * 1e7) as i32 }),
        ..Default::default()
    }
}
fn ask(app: &App, from: pb::PlaceRef, to: pb::PlaceRef, min: Secs, arrive_by: bool, c: pb::Choose) -> pb::PlanResponse {
    let req = pb::PlanRequest {
        start: Some(pb::plan_request::Start::From(from)),
        to: Some(to),
        time: Some(time::to_unix(day(), min * M) as u32),
        arrive_by,
        choose: Some(c),
        ..Default::default()
    };
    crate::answers::Plan::asked(app, req).map_err(|e| e.message).unwrap().whole(app).map_err(|e| e.message).unwrap()
}
/// "10:00 IC#0 IR#1 10:40", the best one with a star.
fn shown(r: &pb::PlanResponse) -> Vec<String> {
    let hm = |t: u32| {
        let s = (i64::from(t) - time::to_unix(day(), 0)) as Secs;
        format!("{:02}:{:02}", s / H, s / M % 60)
    };
    let best = r.choice.as_ref().and_then(|c| c.best.clone());
    r.journeys
        .iter()
        .map(|j| {
            let rides: Vec<_> = j
                .legs
                .iter()
                .filter_map(|l| match &l.kind {
                    Some(Kind::Ride(r)) => Some(r.trip_id.clone()),
                    _ => None,
                })
                .collect();
            let star = if best.as_ref() == Some(&j.id) { "*" } else { "" };
            let missed = if said::missed(j) { " MISSED" } else { "" };
            format!("{} {} {}{missed}{star}", hm(j.dep), rides.join(" "), hm(j.arr))
        })
        .collect()
}

/// Zürich: one arrives on 14 at 10:00. Across from it, on 13, leaves the IR to C at 10:02, and the S3 at 10:10. An EC leaves at 10:02 too,
/// but from 41/42: four minutes' walk.
const Z: &str = "Parentch:1:sloid:3000";
const FAR: &str = "41/42";
fn zurich(moved: &[(&str, usize, &str)], model: Option<crate::stations::Stations>) -> App {
    let mut n = Net::default();
    let a = n.station("A", &[("1", 47.00, 8.00)]);
    let z = n.station(Z, &[("14", 47.3791343, 8.5366826), ("13", 47.3790800, 8.5366500), (FAR, 47.3788266, 8.5387638)]);
    let c = n.station("C", &[("1", 47.50, 8.70)]);
    n.line(Mode::Rail, "IC1", &[a, z], &[&[540, 600]]);
    n.line(Mode::Rail, "IR2", &[z + 1, c], &[&[602, 630]]);
    n.line(Mode::Rail, "S3", &[z + 1, c], &[&[610, 645]]);
    n.line(Mode::Rail, "EC4", &[z + 2, c], &[&[602, 620]]);
    n.walk(z, z + 1, 20);
    n.walk(z, z + 2, 300);
    n.walk(z + 1, z + 2, 300);
    let mut app = n.app(day());
    app.stations = model;
    let mut live = FxHashMap::default();
    for &(trip, pos, to) in moved {
        let to = app.stop_by_id(&format!("{Z}:{to}")).unwrap();
        let mut l = TripLive::with_stops(2).with_quay(pos, to);
        l.first_live = 0;
        live.insert((day(), app.router.find_trip(trip).unwrap()), l);
    }
    app.live.write().view = Some(Arc::new(Live(live)));
    app
}
/// The walks of a journey: each ends and begins where the rides beside it do.
fn walks_fit(j: &pb::Journey) {
    let quay = |q: Option<&pb::Quay>| q.map(|q| q.id.clone());
    let at = |c: &Option<pb::StopCall>| quay(c.as_ref().unwrap().quay.as_ref());
    for two in j.legs.windows(2) {
        match (&two[0].kind, &two[1].kind) {
            (Some(Kind::Walk(w)), Some(Kind::Ride(r))) => {
                assert_eq!(quay(w.to.as_ref().unwrap().quay.as_ref()), at(&r.from))
            }
            (Some(Kind::Ride(r)), Some(Kind::Walk(w))) => {
                assert_eq!(quay(w.from.as_ref().unwrap().quay.as_ref()), at(&r.to))
            }
            _ => {}
        }
    }
}

#[test]
fn a_change_is_planned_between_the_platforms_of_today() {
    const IR: &str = "09:00 IC1#0 IR2#0 10:30*";
    const S3: &str = "09:00 IC1#0 S3#0 10:45*";
    let mut models = Some(crate::stations::Stations::default());
    for model in [false, true] {
        for (moved, want) in [
            (&[][..], IR),
            (&[("IR2#0", 0, FAR)], S3),
            (&[("IC1#0", 1, FAR)], "09:00 IC1#0 EC4#0 10:20*"),
            (&[("IC1#0", 1, FAR), ("EC4#0", 0, "13")], S3),
            (&[("IC1#0", 1, FAR), ("IR2#0", 0, FAR), ("EC4#0", 0, "14")], IR),
            (&[("EC4#0", 0, "13")], "09:00 IC1#0 EC4#0 10:20*"),
        ] {
            let mut app = zurich(moved, models.take_if(|_| model));
            let r = ask(&app, st("A"), st("C"), 530, false, pb::Choose::default());
            assert_eq!(shown(&r), [want], "{moved:?}, model {model}");
            walks_fit(&r.journeys[0]);
            // Also the latest one that is there in time, and the trip one has open already: put together from its rides, or by its live times.
            let by = ask(&app, st("A"), st("C"), 646, true, pb::Choose::default());
            assert_eq!(shown(&by), [want], "arrive by, {moved:?}, model {model}");
            let j = &r.journeys[0];
            let named = |r: &pb::RideLeg| {
                let (from, to) = (r.from.as_ref().unwrap(), r.to.as_ref().unwrap());
                let id = |c: &pb::StopCall| c.quay.as_ref().unwrap().station_id.clone();
                format!("{}|{}|{}|{}", id(from), from.aimed_dep.unwrap(), id(to), r.line.as_ref().unwrap().name)
            };
            let rides: Vec<_> = j
                .legs
                .iter()
                .filter_map(|l| match &l.kind {
                    Some(Kind::Ride(r)) => Some(named(r)),
                    _ => None,
                })
                .collect();
            let wanted = Some(pb::Wanted { rides: rides.join(" ") });
            let again = ask(&app, st("A"), st("C"), 530, false, pb::Choose { wanted, ..Default::default() });
            assert!(again.choice.as_ref().unwrap().wanted.is_some());
            assert_eq!(again.journeys, r.journeys, "{moved:?}, model {model}");
            assert_eq!(said::held(&said::hold(j), &[]), j.said, "{moved:?}, model {model}");
            models = models.or(app.stations.take());
        }
    }
}

#[test]
fn the_walk_from_the_street_leads_to_the_platform_of_today() {
    for (moved, label) in [(&[][..], "13"), (&[("S3#0", 0, FAR)], FAR)] {
        let app = zurich(moved, None);
        let r = ask(&app, at(47.3770, 8.5375), st("C"), 590, false, pb::Choose::default());
        let s3 = |j: &&pb::Journey| matches!(&j.legs[1].kind, Some(Kind::Ride(r)) if r.trip_id == "S3#0");
        let j = r.journeys.iter().find(s3).unwrap_or_else(|| panic!("{:?}", shown(&r)));
        walks_fit(j);
        let Some(Kind::Walk(w)) = &j.legs[0].kind else { panic!() };
        assert_eq!(w.to.as_ref().unwrap().quay.as_ref().unwrap().label, label);
    }
}
