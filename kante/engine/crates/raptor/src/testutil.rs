//! Compact timetable builder and a live-data stub for tests.

use kante_core::geo::LatLon;
use kante_core::time::{Date, Secs};
use kante_core::timetable::{Guarantee, GuaranteeScope};
use kante_core::*;
use rustc_hash::FxHashMap;

pub const D0: Date = 20_000; // first service date of test timetables
pub const N_DAYS: u32 = 16;

/// `hm(8, 30)` = 08:30:00 as service-day seconds.
pub const fn hm(h: i32, m: i32) -> Secs {
    h * 3600 + m * 60
}

struct PTrip {
    id: usize,
    service: ServiceIdx,
    times: Vec<Secs>,
}

#[derive(Default)]
pub struct Builder {
    tt: Timetable,
    /// (line, stops, flags, of another feed than the region's own, trips)
    pats: Vec<(LineIdx, Vec<StopIdx>, Vec<u8>, bool, Vec<PTrip>)>,
    n_trips: usize,
    conts: Vec<(usize, usize, ServiceIdx)>,
    guars: Vec<(StopIdx, StopIdx, GSide, GSide)>,
}

/// One side of a guaranteed connection ([`Builder::guarantee`]): any vehicle, a line, or a trip (declaration id).
#[derive(Clone, Copy, Debug)]
pub enum GSide {
    Stop,
    Line(LineIdx),
    Trip(usize),
}

pub struct Built {
    pub tt: Timetable,
    /// Declaration id (as returned by `Builder::trip`) → TripIdx.
    pub trips: Vec<TripIdx>,
}

impl Builder {
    pub fn new() -> Self {
        let mut b = Builder::default();
        b.tt.start_date = D0;
        b.tt.n_days = N_DAYS;
        b.tt.service_words = 1;
        b.tt.strings.push(String::new());
        let aid = b.tt.push_meta_str("a");
        let aname = b.tt.push_meta_str("A");
        b.tt.agencies.push(Agency { gtfs_id: aid, name: aname });
        // service 0: every day
        b.tt.service_bits.push((1u64 << N_DAYS) - 1);
        b
    }

    /// Start the calendar on `date` instead of `D0`.
    pub fn starting(&mut self, date: Date) {
        self.tt.start_date = date;
    }

    /// A service running on the given day offsets from the first date (`D0`).
    pub fn service(&mut self, days: &[u32]) -> ServiceIdx {
        self.tt.service_bits.push(days.iter().fold(0, |m, d| m | 1u64 << d));
        self.tt.service_bits.len() as ServiceIdx - 1
    }

    /// A stop that is its own station, at planar metres (x, y).
    pub fn stop_at(&mut self, name: &str, x: f32, y: f32) -> StopIdx {
        let s = self.tt.stops.len() as StopIdx;
        let pos = LatLon::from_xy(x, y);
        let nid = self.tt.push_meta_str(name);
        self.tt.stations.push(Station { gtfs_id: nid, name: nid, pos, didok: 0, weight: 1, modes: 0, pad: 0 });
        self.tt.stops.push(Stop {
            gtfs_id: nid,
            sloid: 0,
            station: s,
            pos,
            label: 0,
            sectors: 0,
            compass: -1,
            modes: 0,
            precision: Precision::Edge,
            access: QuayAccess::Unknown,
            pad: [0; 2],
        });
        s
    }

    /// Stops 10 km apart on a line, far enough that nothing is walkable by accident.
    pub fn stop(&mut self, name: &str) -> StopIdx {
        let n = self.tt.stops.len() as f32;
        self.stop_at(name, n * 10_000.0, 0.0)
    }

    pub fn line(&mut self, name: &str, mode: Mode) -> LineIdx {
        let nid = self.tt.push_meta_str(name);
        self.tt.lines.push(Line { gtfs_route_id: nid, name: nid, category: 0, agency: 0, route_type: 0, mode, pad: 0 });
        self.tt.lines.len() as LineIdx - 1
    }

    pub fn pattern(&mut self, line: LineIdx, stops: &[StopIdx]) -> usize {
        self.pattern_flags(line, stops, &vec![0; stops.len()])
    }

    /// A pattern with these call flags. With an inland number among them its trips are of another feed ("delfi")
    /// than the region's own ("ch"), as the import numbers them; without, of the own feed.
    pub fn pattern_flags(&mut self, line: LineIdx, stops: &[StopIdx], flags: &[u8]) -> usize {
        let foreign = flags.iter().any(|&f| inland_of(f) != 0);
        self.pattern_of(line, stops, flags, foreign)
    }

    /// A pattern of the region's own feed ("ch") with these call flags: inland numbers on it are those the import
    /// gives the own trips a traveller stays seated through with another feed's.
    pub fn own_pattern_flags(&mut self, line: LineIdx, stops: &[StopIdx], flags: &[u8]) -> usize {
        self.pattern_of(line, stops, flags, false)
    }

    fn pattern_of(&mut self, line: LineIdx, stops: &[StopIdx], flags: &[u8], foreign: bool) -> usize {
        assert_eq!(stops.len(), flags.len());
        self.pats.push((line, stops.to_vec(), flags.to_vec(), foreign, Vec::new()));
        self.pats.len() - 1
    }

    /// A trip with `(arr, dep)` per stop. Returns a declaration id for `Built::t`.
    pub fn trip_on(&mut self, pat: usize, service: ServiceIdx, times: &[(Secs, Secs)]) -> usize {
        assert_eq!(times.len(), self.pats[pat].1.len());
        let id = self.n_trips;
        self.n_trips += 1;
        self.pats[pat].4.push(PTrip { id, service, times: times.iter().flat_map(|&(a, d)| [a, d]).collect() });
        id
    }

    /// A daily trip calling at each stop at the given time (arr = dep).
    pub fn trip(&mut self, pat: usize, times: &[Secs]) -> usize {
        let t: Vec<_> = times.iter().map(|&t| (t, t)).collect();
        self.trip_on(pat, 0, &t)
    }

    /// Daily trips every `headway` from `first` (departure at the first stop)
    /// with the given offsets per stop; returns the declaration ids.
    pub fn trips_every(&mut self, pat: usize, first: Secs, headway: Secs, count: usize, offsets: &[Secs]) -> Vec<usize> {
        (0..count)
            .map(|i| {
                let t: Vec<_> = offsets.iter().map(|o| first + i as Secs * headway + o).collect();
                self.trip(pat, &t)
            })
            .collect()
    }

    pub fn continuation(&mut self, from: usize, to: usize, service: ServiceIdx) {
        self.conts.push((from, to, service));
    }

    /// A guaranteed connection (`transfers.txt` type 1) from `from_stop` to `to_stop`.
    pub fn guarantee(&mut self, from_stop: StopIdx, to_stop: StopIdx, from: GSide, to: GSide) {
        self.guars.push((from_stop, to_stop, from, to));
    }

    pub fn stop_change_secs(&mut self, stop: StopIdx, secs: u16) {
        let n = self.tt.stops.len();
        if self.tt.stop_change_secs.len() < n {
            self.tt.stop_change_secs.resize(n, 0);
        }
        self.tt.stop_change_secs[stop as usize] = secs;
    }

    pub fn build(mut self) -> Built {
        let mut map = vec![0; self.n_trips];
        let mut by_stop: Vec<Vec<StopPattern>> = vec![Vec::new(); self.tt.stops.len()];
        // Feeds where any call has an inland number: the region's own (1 in `region::ALL`: Switzerland's) and
        // another.
        if self.tt.feeds.is_empty() && self.pats.iter().any(|p| p.2.iter().any(|&f| inland_of(f) != 0)) {
            self.tt.feeds = vec![Feed { id: "ch".into(), ..Default::default() }, Feed { id: "delfi".into(), ..Default::default() }];
        }
        for (p, (line, stops, flags, foreign, mut trips)) in std::mem::take(&mut self.pats).into_iter().enumerate() {
            trips.sort_by_key(|t| t.times[1]);
            let tt = &mut self.tt;
            tt.patterns.push(Pattern {
                line,
                stops_off: tt.pattern_stops.len() as u32,
                trips_off: tt.trips.len() as u32,
                n_trips: trips.len() as u32,
                n_stops: stops.len() as u16,
                marks: if flags.iter().any(|&f| inland_of(f) != 0) { PATTERN_INLAND } else { 0 },
            });
            for (i, &s) in stops.iter().enumerate() {
                by_stop[s as usize].push(StopPattern::new(p as PatternIdx, i as u16));
                tt.stops[s as usize].modes |= tt.lines[line as usize].mode.bit();
            }
            tt.pattern_stops.extend(&stops);
            tt.pattern_flags.extend(&flags);
            for t in trips {
                map[t.id] = tt.trips.len() as TripIdx;
                tt.strings.push(format!("trip{}", t.id));
                tt.strings.push(format!("ch:1:sjyid:{}", t.id / 2));
                let n = tt.strings.len() as u32;
                tt.trips.push(Trip { pattern: p as PatternIdx, service: t.service, headsign: 0, short_name: 0, gtfs_id: n - 2, sjyid: n - 1, flags: 0, headway_s: 0, feed: foreign as FeedIdx });
                tt.times.extend(&t.times);
            }
        }
        let tt = &mut self.tt;
        tt.rebuild_station_stops();
        // (the trips' times, one after the other, as set_times takes them)
        let all = std::mem::take(&mut tt.times).to_vec();
        tt.set_times(&all);
        tt.stop_pattern_off.push(0);
        for l in by_stop {
            tt.stop_patterns.extend(l);
            tt.stop_pattern_off.push(tt.stop_patterns.len() as u32);
        }
        for &(a, b, service) in &self.conts {
            tt.continuations.push(Continuation { from: map[a], to: map[b], service });
        }
        tt.continuations.sort_by_key(|c| c.from);
        let side = |s: GSide| match s {
            GSide::Stop => (GuaranteeScope::Stop, NONE),
            GSide::Line(l) => (GuaranteeScope::Line, l),
            GSide::Trip(t) => (GuaranteeScope::Trip, map[t]),
        };
        let mut gs: Vec<Guarantee> = self
            .guars
            .iter()
            .map(|&(from_stop, to_stop, f, t)| {
                let ((from_scope, from), (to_scope, to)) = (side(f), side(t));
                Guarantee { from_stop, to_stop, from, to, from_scope, to_scope, pad: [0; 2] }
            })
            .collect();
        gs.sort_by_key(Guarantee::key);
        gs.dedup_by_key(|g| g.key());
        tt.guarantees = gs.into();
        Built { tt: self.tt, trips: map }
    }
}

/// Footpaths from an explicit list of directed `(from, to, var_m, fix_s)`.
pub fn footpaths(n_stops: usize, list: &[(StopIdx, StopIdx, u16, u16)]) -> Footpaths {
    let mut l = list.to_vec();
    l.sort();
    let mut fp = Footpaths { off: vec![0; n_stops + 1].into(), ..Default::default() };
    for &(from, to, var_m, fix_s) in &l {
        fp.off[from as usize + 1] += 1;
        fp.edges.push(kante_core::FootpathEdge { to, var_m, fix_s });
    }
    for i in 0..n_stops {
        fp.off[i + 1] += fp.off[i];
    }
    fp
}

#[derive(Default)]
pub struct TestLive {
    pub map: FxHashMap<(Date, TripIdx), TripLive>,
    /// Per-pattern / per-stop delay bounds, once [`TestLive::index`] was called;
    /// without them the `LiveView` defaults apply (global `max_delay`).
    pub bounds: Option<DelayIndex>,
}

impl TestLive {
    /// Delay the whole trip by `secs` from position `from_pos` on.
    pub fn delay(&mut self, date: Date, trip: TripIdx, n_stops: usize, from_pos: usize, secs: i32) -> &mut Self {
        let l = self.map.entry((date, trip)).or_insert_with(|| TripLive::with_stops(n_stops));
        l.resize_stops(n_stops);
        for i in 0..n_stops {
            let d = if i >= from_pos { secs } else { 0 };
            l.set_arr_delay(i, d);
            l.set_dep_delay(i, d);
        }
        l.observed_pos = -1;
        self
    }
    pub fn cancel(&mut self, date: Date, trip: TripIdx) -> &mut Self {
        self.map.entry((date, trip)).or_default().cancelled = true;
        self
    }
    /// Compute per-date, per-pattern and per-stop delay bounds (call after the last change).
    pub fn index(&mut self, tt: &Timetable) -> &mut Self {
        self.bounds = Some(DelayIndex::build(Some(tt), self.map.iter().map(|(&(d, t), l)| (d, t, l))));
        self
    }
    pub fn skip(&mut self, date: Date, trip: TripIdx, _n_stops: usize, pos: usize) -> &mut Self {
        self.map.entry((date, trip)).or_default().set_skipped(pos, true);
        self
    }
}

impl LiveView for TestLive {
    fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive> {
        self.map.get(&(date, trip))
    }
    fn max_delay(&self) -> Secs {
        self.map.values().flat_map(|l| l.dep_delays()).max().unwrap_or(0).max(0)
    }
    fn for_each_trip(&self, f: &mut dyn FnMut(Date, TripIdx, &TripLive)) -> bool {
        for (&(d, t), l) in &self.map {
            f(d, t, l);
        }
        true
    }
    fn delay_bounds(&self, date: Date) -> DelayBounds<'_> {
        match &self.bounds {
            Some(b) => b.get(date),
            None => DelayBounds::max_only(self.max_delay()),
        }
    }
}

/// Only the required `LiveView` methods: the router looks back by the global
/// `max_delay` on every pattern and stop, as it did before per-pattern bounds.
pub struct GlobalOnly<'a>(pub &'a TestLive);

impl LiveView for GlobalOnly<'_> {
    fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive> {
        self.0.trip(date, trip)
    }
    fn max_delay(&self) -> Secs {
        self.0.max_delay()
    }
}
